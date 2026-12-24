//! Pipe tables stay readable in any Markdown editor. Rules live in adjacent
//! HTML comments so they travel with the file even without a Zirconia index.
use crate::formula::{
    Axis, Change, Movement, adjusted, column_name, column_number, evaluate, shifted,
};
use serde::{Deserialize, Serialize};
use std::cmp::Ordering;

/// Only tables with named rows carry an extra Markdown column. This marker
/// keeps the first *data* column at A for formulas, links and formatting.
pub(crate) const ROW_HEADERS: &str = "<!-- zirconia:row-headers -->";

#[derive(Debug, Default, Deserialize)]
#[serde(default)]
pub struct Edit {
    pub action: String,
    pub row: usize,
    pub col: usize,
    pub target: Option<usize>,
    pub area: Option<[usize; 4]>,
    pub value: String,
    pub op: String,
    pub color: String,
}

#[derive(Debug, Serialize)]
pub struct Rule {
    col: usize,
    op: String,
    threshold: f64,
    color: String,
}

impl Rule {
    fn new(col: usize, op: &str, n: &str, color: &str) -> Result<Self, String> {
        if !matches!(op, ">" | "<" | ">=" | "<=" | "=" | "!=") {
            return Err("Unknown comparison".into());
        }
        if color.is_empty() || !color.chars().all(|c| c.is_ascii_alphanumeric() || c == '#') {
            return Err("Invalid color".into());
        }
        let threshold = n
            .parse::<f64>()
            .ok()
            .filter(|n| n.is_finite())
            .ok_or("Enter a number for the threshold")?;
        Ok(Self {
            col,
            op: op.to_owned(),
            threshold,
            color: color.to_owned(),
        })
    }
    fn matches(&self, s: &str) -> bool {
        let Ok(n) = s.parse::<f64>() else {
            return false;
        };
        match self.op.as_str() {
            ">" => n > self.threshold,
            "<" => n < self.threshold,
            ">=" => n >= self.threshold,
            "<=" => n <= self.threshold,
            "!=" => n != self.threshold,
            _ => n == self.threshold,
        }
    }
}

#[derive(Serialize, Debug)]
pub struct Sheet {
    pub source: String,
    pub headers: Vec<String>,
    #[serde(rename = "rowTitles")]
    pub row_titles: Vec<String>,
    pub rows: Vec<Vec<String>>,
    pub values: Vec<Vec<String>>,
    pub colors: Vec<Vec<String>>,
    pub rules: Vec<Rule>,
    pub alignment: Vec<String>,
}

fn split(line: &str) -> Vec<String> {
    let line = line.trim();
    let line = line.strip_prefix('|').unwrap_or(line);
    let mut fields = vec![];
    let mut s = String::new();
    let mut chars = line.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '\\' if matches!(chars.peek(), Some('|' | '\\')) => s.push(chars.next().unwrap()),
            '|' => {
                fields.push(s.trim().to_string());
                s.clear();
            }
            _ => s.push(c),
        }
    }
    if !s.is_empty() || !line.ends_with('|') {
        fields.push(s.trim().to_string());
    }
    fields
}
fn line_of(title: Option<&String>, fields: &[String]) -> String {
    let cells = title
        .into_iter()
        .chain(fields)
        .map(|s| s.replace('\\', "\\\\").replace('|', "\\|"))
        .collect::<Vec<_>>();
    format!("| {} |", cells.join(" | "))
}

fn compare(a: &str, b: &str) -> Ordering {
    if let (Ok(x), Ok(y)) = (a.parse::<f64>(), b.parse::<f64>()) {
        x.total_cmp(&y)
    } else if a.parse::<f64>().is_ok() {
        Ordering::Less
    } else if b.parse::<f64>().is_ok() {
        Ordering::Greater
    } else {
        a.to_lowercase().cmp(&b.to_lowercase())
    }
}

fn check_size(width: usize, rows: usize) -> Result<(), String> {
    if width > 256 || rows.saturating_add(1).saturating_mul(width) > 200_000 {
        return Err(
            "This table is too large for the interactive grid. Edit the source instead.".into(),
        );
    }
    Ok(())
}

fn adjust_formulas(rows: &mut [Vec<String>], axis: Axis, change: Change) {
    for cell in rows.iter_mut().flatten().filter(|s| s.starts_with('=')) {
        *cell = adjusted(cell, axis, change);
    }
}

fn move_item<T>(items: &mut Vec<T>, movement: Movement) {
    let item = items.remove(movement.from);
    items.insert(movement.to, item);
}

fn fill_value(previous: Option<&String>, source: &str) -> impl Fn(usize, Axis) -> String + use<> {
    let series = previous.and_then(|cell| {
        let first = cell.parse::<f64>().ok()?;
        let second = source.parse::<f64>().ok()?;
        Some((second, second - first))
    });
    let source = source.to_owned();
    move |delta, axis| {
        if let Some((start, step)) = series {
            let value = start + step * delta as f64;
            if value.is_finite() {
                return value.to_string();
            }
        }
        adjusted(&source, axis, Change::Shift(delta as isize))
    }
}

pub fn run(raw: &str, edit: Edit) -> Result<Sheet, String> {
    let mut lines = raw.lines();
    let mut headers = split(lines.next().ok_or("Missing header")?);
    let mut alignment = split(lines.next().ok_or("Missing table separator")?);
    let named = lines.clone().any(|line| line == ROW_HEADERS);
    let corner = if named && headers.len() >= 2 && alignment.len() == headers.len() {
        (headers.remove(0), alignment.remove(0))
    } else if named {
        return Err("A row header needs at least one data column".into());
    } else {
        ("Row".to_owned(), "---".to_owned())
    };
    let width = headers.len();
    if width == 0
        || width != alignment.len()
        || alignment.iter().any(|s| {
            let hyphens = s.trim_matches(':');
            hyphens.is_empty() || !hyphens.bytes().all(|c| c == b'-')
        })
    {
        return Err("Invalid Markdown table".into());
    }
    check_size(width, 0)?;
    let mut rows = vec![];
    let mut row_titles = vec![];
    let mut rules = vec![];
    for line in lines {
        if line == ROW_HEADERS {
            continue;
        }
        if let Some(format) = line
            .strip_prefix("<!-- zirconia:format ")
            .and_then(|l| l.strip_suffix("-->"))
        {
            let parts = format.split_whitespace().collect::<Vec<_>>();
            let [col, op, value, color] = &parts[..] else {
                return Err("Invalid formatting rule".into());
            };
            let col = column_number(col)
                .filter(|n| *n < width)
                .ok_or("Invalid rule column")?;
            rules.push(Rule::new(col, op, value, color)?);
        } else if !line.trim().is_empty() {
            let mut row = split(line);
            row_titles.push(if named && !row.is_empty() {
                row.remove(0)
            } else {
                String::new()
            });
            if row.len() > width {
                return Err(
                    "This row has extra cells. Edit it in the source to preserve them.".into(),
                );
            }
            row.resize(width, String::new());
            rows.push(row);
        }
        check_size(width, rows.len())?;
    }
    let Edit {
        action,
        row,
        col,
        target,
        area,
        value,
        op,
        color,
    } = edit;
    if col >= width {
        return Err("Column is out of bounds".into());
    }
    if action != "paste" && value.contains(['\r', '\n']) {
        return Err("Use one line per cell".into());
    }
    match action.as_str() {
        "" | "view" => (),
        "set" => rows.get_mut(row).ok_or("Invalid cell")?[col] = value,
        "header" => headers[col] = value,
        "clearCells" | "moveCells" => {
            let area @ [top, left, bottom, right] = area.ok_or("Select cells first")?;
            if top > bottom || left > right || bottom >= rows.len() || right >= width {
                return Err("Selection is outside the table".into());
            }
            if action == "clearCells" {
                for cells in &mut rows[top..=bottom] {
                    cells[left..=right].fill(String::new());
                }
            } else {
                let height = bottom - top + 1;
                let span = right - left + 1;
                if row > rows.len() - height || col > width - span {
                    return Err("Drop the selection inside the table".into());
                }
                // Capture the source before writing an overlapping destination.
                let mut moved = Vec::with_capacity(height * span);
                for cells in &mut rows[top..=bottom] {
                    moved.extend(cells[left..=right].iter_mut().map(std::mem::take));
                }
                for (i, value) in moved.into_iter().enumerate() {
                    rows[row + i / span][col + i % span] = value;
                }
                for cell in rows.iter_mut().flatten().filter(|s| s.starts_with('=')) {
                    *cell = crate::formula::moved_cells(cell, area, row, col);
                }
            }
        }
        "rowTitle" => *row_titles.get_mut(row).ok_or("Invalid row")? = value,
        "moveRow" => {
            let to = target.ok_or("Missing destination row")?;
            if row >= rows.len() || to >= rows.len() {
                return Err("Row is out of bounds".into());
            }
            let movement = Movement { from: row, to };
            move_item(&mut rows, movement);
            move_item(&mut row_titles, movement);
            adjust_formulas(&mut rows, Axis::Row, Change::Move(movement));
        }
        "moveColumn" => {
            let to = target
                .filter(|i| *i < width)
                .ok_or("Invalid destination column")?;
            let movement = Movement { from: col, to };
            move_item(&mut headers, movement);
            move_item(&mut alignment, movement);
            for cells in &mut rows {
                move_item(cells, movement);
            }
            for rule in &mut rules {
                rule.col = movement.index(rule.col);
            }
            adjust_formulas(&mut rows, Axis::Column, Change::Move(movement));
        }
        "sort" => {
            let values = evaluate(&rows);
            let mut indices = (0..rows.len()).collect::<Vec<_>>();
            indices.sort_by(|&a, &b| {
                let order = compare(&values[a][col], &values[b][col]);
                if value == "desc" {
                    order.reverse()
                } else {
                    order
                }
            });
            row_titles = indices
                .iter()
                .map(|&from| row_titles[from].clone())
                .collect();
            rows = indices
                .into_iter()
                .enumerate()
                .map(|(to, from)| {
                    rows[from]
                        .iter()
                        .map(|v| shifted(v, to as isize - from as isize))
                        .collect()
                })
                .collect();
        }
        "fill" => {
            let source = rows.get(row).ok_or("Select a cell to fill down")?[col].clone();
            let previous = row.checked_sub(1).map(|i| &rows[i][col]);
            let fill = fill_value(previous, &source);
            for (i, target) in rows.iter_mut().enumerate().skip(row + 1) {
                target[col] = fill(i - row, Axis::Row);
            }
        }
        "fillRight" => {
            let cells = rows.get_mut(row).ok_or("Select a cell to fill right")?;
            let source = cells[col].clone();
            let previous = col.checked_sub(1).map(|i| &cells[i]);
            let fill = fill_value(previous, &source);
            for (i, target) in cells.iter_mut().enumerate().skip(col + 1) {
                *target = fill(i - col, Axis::Column);
            }
        }
        "row" | "insertRow" => {
            let index = if action == "row" { rows.len() } else { row };
            if index > rows.len() {
                return Err("Row is out of bounds".into());
            }
            check_size(width, rows.len() + 1)?;
            if index < rows.len() {
                adjust_formulas(&mut rows, Axis::Row, Change::Insert(index));
            }
            rows.insert(index, vec![String::new(); width]);
            row_titles.insert(index, String::new());
        }
        "column" | "insertColumn" => {
            check_size(width + 1, rows.len())?;
            let index = if action == "column" { width } else { col };
            if index < width {
                adjust_formulas(&mut rows, Axis::Column, Change::Insert(index));
                for rule in rules.iter_mut().filter(|r| r.col >= index) {
                    rule.col += 1;
                }
            }
            headers.insert(
                index,
                if value.is_empty() {
                    column_name(index)
                } else {
                    value
                },
            );
            alignment.insert(index, "---".into());
            for r in &mut rows {
                r.insert(index, String::new());
            }
        }
        "deleteRow" if row < rows.len() => {
            rows.remove(row);
            row_titles.remove(row);
            adjust_formulas(&mut rows, Axis::Row, Change::Delete(row));
        }
        "deleteColumn" => {
            if width == 1 {
                return Err("The table needs at least one column".into());
            }
            headers.remove(col);
            alignment.remove(col);
            for r in &mut rows {
                r.remove(col);
            }
            adjust_formulas(&mut rows, Axis::Column, Change::Delete(col));
            rules.retain(|rule| rule.col != col);
            for rule in rules.iter_mut().filter(|r| r.col > col) {
                rule.col -= 1;
            }
        }
        "paste" => {
            // Clipboard tables use plain tab-separated values. Validate the
            // whole rectangle before growing the grid or changing any cell.
            if row > rows.len() || value.len() > 1_048_576 || value.contains('\0') {
                return Err("Paste a smaller selection into a valid cell".into());
            }
            let tsv = value.replace("\r\n", "\n").replace('\r', "\n");
            let tsv = if op.is_empty() {
                tsv.strip_suffix('\n').unwrap_or(&tsv)
            } else {
                &tsv
            };
            let header_rows = usize::from(op == "column");
            let header_cols = usize::from(op == "row");
            let height = tsv.split('\n').count() - header_rows;
            let columns = tsv
                .split('\n')
                .map(|line| line.split('\t').count())
                .max()
                .unwrap_or(1)
                - header_cols;
            let new_width = width.max(col + columns);
            let new_height = rows.len().max(row + height);
            check_size(new_width, new_height)?;
            if new_width > width {
                headers.extend((width..new_width).map(column_name));
                alignment.resize(new_width, "---".into());
                for r in &mut rows {
                    r.resize(new_width, String::new());
                }
            }
            rows.resize_with(new_height, || vec![String::new(); new_width]);
            row_titles.resize(new_height, String::new());
            for (r, line) in tsv.split('\n').enumerate() {
                for (c, field) in line.split('\t').enumerate() {
                    let value = field.trim().to_owned();
                    if r < header_rows {
                        headers[col + c] = value;
                    } else if c < header_cols {
                        row_titles[row + r] = value;
                    } else {
                        rows[row + r - header_rows][col + c - header_cols] = value;
                    }
                }
            }
        }
        "clear" => rules.retain(|r| r.col != col),
        "format" => rules.push(Rule::new(col, &op, &value, &color)?),
        _ => return Err("Invalid table action".into()),
    }
    let values = evaluate(&rows);
    let colors = values
        .iter()
        .map(|r| {
            r.iter()
                .enumerate()
                .map(|(c, s)| {
                    rules
                        .iter()
                        .rev()
                        .find(|rule| rule.col == c && rule.matches(s))
                        .map(|rule| rule.color.clone())
                        .unwrap_or_default()
                })
                .collect()
        })
        .collect();
    let source = if action.is_empty() || action == "view" {
        raw.to_owned()
    } else {
        let titled = named || row_titles.iter().any(|s| !s.is_empty());
        let serialize = |title: &String, cells: &[String]| line_of(titled.then_some(title), cells);
        let mut lines = vec![
            serialize(&corner.0, &headers),
            serialize(&corner.1, &alignment),
        ];
        lines.extend(
            rows.iter()
                .zip(&row_titles)
                .map(|(r, title)| serialize(title, r)),
        );
        if titled {
            lines.push(ROW_HEADERS.to_owned());
        }
        lines.extend(rules.iter().map(|r| {
            format!(
                "<!-- zirconia:format {} {} {} {} -->",
                column_name(r.col),
                r.op,
                r.threshold,
                r.color
            )
        }));
        lines.join("\n")
    };
    Ok(Sheet {
        source,
        headers,
        row_titles,
        rows,
        values,
        colors,
        rules,
        alignment,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    fn edit(source: &str, action: &str, row: usize, col: usize, value: &str) -> Sheet {
        run(
            source,
            Edit {
                action: action.into(),
                row,
                col,
                value: value.into(),
                ..Default::default()
            },
        )
        .unwrap()
    }

    #[test]
    fn rectangular_moves_and_header_pastes_are_atomic() {
        let raw = "| Name | Fee | Total |\n|---|---|---|\n| a | 5 | =B1*2 |\n| b | 6 | =$B$2*2 |\n| c | 7 | =SUM(B1:B2) |";
        let select = |action: &str, area, row, col| Edit {
            action: action.into(),
            area: Some(area),
            row,
            col,
            ..Default::default()
        };
        let moved = run(raw, select("moveCells", [0, 0, 1, 1], 1, 0)).unwrap();
        assert_eq!(moved.rows[0], ["", "", "=B2*2"]);
        assert_eq!(moved.rows[1], ["a", "5", "=$B$3*2"]);
        assert_eq!(moved.rows[2], ["b", "6", "=SUM(B2:B3)"]);
        assert_eq!(moved.values[2][2], "11");
        assert!(run(raw, select("moveCells", [0, 0, 1, 1], 2, 0)).is_err());
        assert!(run(raw, select("clearCells", [0, 1, 0, 4], 0, 0)).is_err());
        let cleared = run(raw, select("clearCells", [1, 1, 2, 2], 0, 0)).unwrap();
        assert_eq!(cleared.rows[2], ["c", "", ""]);
        let paste = |op: &str, value: &str| Edit {
            action: "paste".into(),
            op: op.into(),
            value: value.into(),
            ..Default::default()
        };
        let col = run(raw, paste("column", "Price\n8\n9\n")).unwrap();
        assert_eq!(col.headers[0], "Price");
        assert_eq!(col.rows.len(), 3);
        assert_eq!(col.rows[2][0], "");
        let row = run(raw, paste("row", "Breakfast\tMilk\t3\t=B1*5")).unwrap();
        assert_eq!(row.row_titles[0], "Breakfast");
        assert_eq!(row.values[0], ["Milk", "3", "15"]);
    }

    #[test]
    fn named_rows_keep_their_data_and_references() {
        let source = "| Value | Twice |\n|---|---|\n| 4 | =A1*2 |\n| 1 | =A2*2 |";
        let a = edit(source, "rowTitle", 0, 0, "Four | 四");
        assert!(a.source.contains("| Row | Value | Twice |"));
        assert!(a.source.contains(ROW_HEADERS));
        let b = edit(&a.source, "rowTitle", 1, 0, "One");
        let c = edit(&b.source, "sort", 0, 0, "");
        assert_eq!(c.row_titles, ["One", "Four | 四"]);
        assert_eq!(c.values[0], ["1", "2"]);
        assert_eq!(c.headers, ["Value", "Twice"]);
        let d = edit(&c.source, "insertRow", 1, 0, "");
        assert_eq!(d.row_titles, ["One", "", "Four | 四"]);
        let e = edit(&d.source, "deleteRow", 1, 0, "");
        assert_eq!(e.source, c.source);
        let f = run(
            &e.source,
            Edit {
                action: "moveRow".into(),
                target: Some(1),
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(f.row_titles, ["Four | 四", "One"]);
        assert_eq!(f.values[0][1], "8");
        assert_eq!(
            crate::markdown::parse(&f.source).blocks[0].end,
            f.source.encode_utf16().count()
        );
    }

    #[test]
    fn reordering_tracks_cells_and_column_attributes() {
        let raw = "| Name | Price | Twice | Total |\n| :--- | ---: | --- | :---: |\n| a | 5 | =B1*2 | =SUM(B1:B2) |\n| b | 9 | =$B$2*2 | =SUM(B1:B3) |\n| c | 7 | =B3*2 | =C1+C2 |\n<!-- zirconia:format B > 6 teal -->";
        let reorder = |text: &str, action: &str, from, to| {
            run(
                text,
                Edit {
                    action: action.into(),
                    row: from,
                    col: if action == "moveColumn" { from } else { 0 },
                    target: Some(to),
                    ..Default::default()
                },
            )
        };
        let moved = reorder(raw, "moveRow", 0, 2).unwrap();
        assert_eq!(moved.values[0], ["b", "9", "18", "21"]);
        assert_eq!(moved.rows[0][2], "=$B$1*2");
        assert_eq!(moved.rows[1][3], "=C3+C1");
        assert_eq!(moved.values[2][3], "14");
        assert_eq!(moved.rows[2][3], "=SUM(B1:B1,B3:B3)");
        let moved = reorder(&moved.source, "moveColumn", 1, 3).unwrap();
        assert_eq!(moved.headers, ["Name", "Twice", "Total", "Price"]);
        assert_eq!(moved.alignment, [":---", "---", ":---:", "---:"]);
        assert_eq!(moved.rows[0][1], "=$D$1*2");
        assert_eq!(moved.values[1], ["c", "14", "28", "7"]);
        assert_eq!(moved.colors[1][3], "teal");
        assert!(moved.source.contains("format D > 6 teal"));
        let back = reorder(&moved.source, "moveColumn", 3, 1).unwrap();
        assert_eq!(back.values[0], ["b", "9", "18", "21"]);
        assert_eq!(
            reorder(&back.source, "moveRow", 2, 0).unwrap().values,
            run(raw, Edit::default()).unwrap().values
        );
        assert!(reorder(raw, "moveRow", 3, 0).is_err());
        assert!(reorder(raw, "moveColumn", 0, 4).is_err());
    }

    #[test]
    fn paste_fill_and_structural_edits() {
        let start = "| Price | Count |\n| --- | --- |\n| 1 | 2 |";
        let pasted = edit(start, "paste", 0, 0, "4\t3\t=A1*B1\t\r\n2\t5\t=A2*B2\t\r\n");
        assert_eq!(pasted.values[1], ["2", "5", "10", ""]);
        let right = edit(&pasted.source, "fillRight", 0, 2, "");
        assert_eq!(right.rows[0][3], "=B1*C1");
        assert_eq!(right.values[0][3], "36");
        let ruled = format!("{}\n<!-- zirconia:format C >= 10 green -->", right.source);
        let col = edit(&ruled, "insertColumn", 0, 0, "Kind");
        assert_eq!(col.rows[0][3], "=B1*C1");
        assert_eq!(col.colors[0][3], "green");
        let back = edit(&col.source, "deleteColumn", 0, 0, "");
        assert_eq!(back.source, ruled);
        let inserted = edit(&ruled, "insertRow", 1, 0, "");
        assert_eq!(inserted.rows[2][2], "=A3*B3");
        let deleted = edit(&inserted.source, "deleteRow", 0, 0, "");
        assert_eq!(deleted.rows[1][2], "=A2*B2");
        assert_eq!(deleted.values[1][2], "10");
    }

    #[test]
    fn filling_numeric_progressions_and_limits() {
        let start = "| A | B | C | D |\n| --- | --- | --- | --- |\n| 1 | 3 | | |";
        assert_eq!(
            edit(start, "fillRight", 0, 1, "").rows[0],
            ["1", "3", "5", "7"]
        );
        let too_wide = Edit {
            action: "paste".into(),
            value: "\t".repeat(256),
            ..Default::default()
        };
        assert!(run(start, too_wide).is_err());
        let too_tall = Edit {
            action: "paste".into(),
            value: "\n".repeat(50_001),
            ..Default::default()
        };
        assert!(run(start, too_tall).is_err());
        let wide_header = format!("|{}|\n|{}|", "Header|".repeat(257), "---|".repeat(257));
        assert!(run(&wide_header, Edit::default()).is_err());
    }

    #[test]
    fn sort_fill_format_and_escape() {
        let s = "| Item | Qty | Cost | Total |\n|:---|---:|---:|---:|\n| A\\|B | 4 | 5 | =B1*C1 |\n| B | 1 | 3 | |\n| C | 12 | 3 | |";
        let filled = run(
            s,
            Edit {
                action: "fill".into(),
                col: 3,
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(filled.values[2][3], "36");
        assert_eq!(filled.rows[0][0], "A|B");
        let sorted = run(
            &filled.source,
            Edit {
                action: "sort".into(),
                col: 3,
                value: "desc".into(),
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(sorted.values[0][3], "36");
        assert_eq!(sorted.rows[0][3], "=B1*C1");
        let formatted = run(
            &sorted.source,
            Edit {
                action: "format".into(),
                col: 3,
                value: "20".into(),
                op: ">=".into(),
                color: "green".into(),
                ..Default::default()
            },
        )
        .unwrap();
        let reloaded = run(&formatted.source, Edit::default()).unwrap();
        assert_eq!(reloaded.colors[1][3], "green");
        assert_eq!(reloaded.colors[2][3], "");
        assert_eq!(reloaded.source, formatted.source);
        assert_eq!(reloaded.alignment, [":---", "---:", "---:", "---:"]);
    }
}
