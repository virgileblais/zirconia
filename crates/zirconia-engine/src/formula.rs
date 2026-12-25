//! A bounded expression evaluator. Formulas never execute user code or access
//! the filesystem. A1 is the first data cell (the header is not a data row).
use regex::Regex;
use std::collections::HashMap;
use std::sync::LazyLock;
type Number = Result<f64, &'static str>;

pub fn column_name(mut n: usize) -> String {
    let mut name = String::new();
    loop {
        name.insert(0, (b'A' + (n % 26) as u8) as char);
        if n < 26 {
            break;
        }
        n = n / 26 - 1;
    }
    name
}

pub fn column_number(name: &str) -> Option<usize> {
    name.bytes()
        .try_fold(0usize, |n, c| {
            if !c.is_ascii_alphabetic() {
                return None;
            }
            n.checked_mul(26)?
                .checked_add((c.to_ascii_uppercase() - b'A' + 1) as usize)
        })?
        .checked_sub(1)
}

// Match ranges as a unit. Deleting an endpoint can then shrink a range,
// whereas a direct reference to a deleted cell must become an error.
static REF: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(concat!(
        r"(?i)(\$?)([A-Z]+)(\$?)([1-9][0-9]*)\b",
        r"(?:\s*:\s*(\$?)([A-Z]+)(\$?)([1-9][0-9]*)\b)?"
    ))
    .unwrap()
});

#[derive(Clone, Copy)]
pub enum Axis {
    Row,
    Column,
}

#[derive(Clone, Copy)]
pub enum Change {
    Shift(isize),
    Insert(usize),
    Delete(usize),
    Move(Movement),
}

/// The destination is the final zero-based position, after removal.
#[derive(Clone, Copy)]
pub struct Movement {
    pub from: usize,
    pub to: usize,
}

impl Movement {
    pub fn index(self, i: usize) -> usize {
        if i == self.from {
            self.to
        } else if i > self.from && i <= self.to {
            i - 1
        } else if i >= self.to && i < self.from {
            i + 1
        } else {
            i
        }
    }

    // A contiguous range can split in two when an item moves into or
    // out of it. Emit both rectangles as native function arguments so a
    // moved row is neither dropped from a sum nor counted twice.
    fn ranges(self, lo: usize, hi: usize) -> Vec<(usize, usize)> {
        let a = self.index(lo);
        let b = self.index(hi);
        if lo >= hi {
            return vec![(a, b)];
        }
        if (lo..=hi).contains(&self.from) {
            if self.to < lo {
                vec![(self.to, self.to), (lo + 1, hi)]
            } else if self.to > hi {
                vec![(lo, hi - 1), (self.to, self.to)]
            } else {
                vec![(lo, hi)]
            }
        } else if a < self.to && self.to < b {
            vec![(a, self.to - 1), (self.to + 1, b)]
        } else {
            vec![(a, b)]
        }
    }
}

#[derive(Clone, Copy)]
struct Cell {
    row: usize,
    col: usize,
    lock_row: bool,
    lock_col: bool,
}

impl Cell {
    fn parse(m: &regex::Captures<'_>, start: usize) -> Option<Self> {
        Some(Self {
            col: column_number(&m[start + 1])?,
            row: m[start + 3].parse::<usize>().ok()?.checked_sub(1)?,
            lock_col: !m[start].is_empty(),
            lock_row: !m[start + 2].is_empty(),
        })
    }
    fn coordinate(&self, axis: Axis) -> usize {
        match axis {
            Axis::Row => self.row,
            Axis::Column => self.col,
        }
    }
    fn at(mut self, axis: Axis, index: usize) -> Self {
        match axis {
            Axis::Row => self.row = index,
            Axis::Column => self.col = index,
        }
        self
    }
    fn adjust(mut self, axis: Axis, change: Change, other: Option<Cell>) -> Option<Self> {
        let (pos, locked) = match axis {
            Axis::Row => (&mut self.row, self.lock_row),
            Axis::Column => (&mut self.col, self.lock_col),
        };
        *pos = match change {
            Change::Move(movement) => movement.index(*pos),
            Change::Shift(delta) if !locked => pos.checked_add_signed(delta)?,
            Change::Insert(index) if *pos >= index => pos.checked_add(1)?,
            Change::Delete(index) if *pos > index => *pos - 1,
            Change::Delete(index) if *pos == index => match other?.coordinate(axis).cmp(&index) {
                std::cmp::Ordering::Less => pos.checked_sub(1)?,
                std::cmp::Ordering::Greater => *pos,
                std::cmp::Ordering::Equal => return None,
            },
            _ => *pos,
        };
        self.row.checked_add(1)?;
        Some(self)
    }
    fn label(self) -> String {
        let fixed = |value| if value { "$" } else { "" };
        format!(
            "{}{}{}{}",
            fixed(self.lock_col),
            column_name(self.col),
            fixed(self.lock_row),
            self.row + 1
        )
    }
}

pub fn adjusted(value: &str, axis: Axis, change: Change) -> String {
    if !value.starts_with('=') || matches!(change, Change::Shift(0)) {
        return value.to_string();
    }
    REF.replace_all(value, |m: &regex::Captures<'_>| {
        let replace = || -> Option<String> {
            let first = Cell::parse(m, 1)?;
            let last = if m.get(5).is_some() {
                Some(Cell::parse(m, 5)?)
            } else {
                None
            };
            if let (Change::Move(movement), Some(end)) = (change, last) {
                let ranges = movement.ranges(first.coordinate(axis), end.coordinate(axis));
                let mut parts = Vec::with_capacity(ranges.len());
                for (a, b) in ranges {
                    parts.push(format!(
                        "{}:{}",
                        first.at(axis, a).label(),
                        end.at(axis, b).label()
                    ));
                }
                return Some(parts.join(","));
            }
            let left = first.adjust(axis, change, last)?;
            let mut result = left.label();
            if let Some(end) = last {
                result.push(':');
                result.push_str(&end.adjust(axis, change, Some(first))?.label());
            }
            Some(result)
        };
        replace().unwrap_or_else(|| "#REF!".to_owned())
    })
    .into_owned()
}

pub fn shifted(value: &str, delta: isize) -> String {
    adjusted(value, Axis::Row, Change::Shift(delta))
}

/// Moving a rectangular selection carries direct references and ranges
/// entirely inside it, including absolute references. Leave a larger range
/// spanning the selection anchored to its original boundaries.
pub fn moved_cells(
    value: &str,
    [top, left, bottom, right]: [usize; 4],
    row: usize,
    col: usize,
) -> String {
    REF.replace_all(value, |m: &regex::Captures<'_>| {
        let relocate = |start| {
            let mut cell = Cell::parse(m, start)?;
            if !(top..=bottom).contains(&cell.row) || !(left..=right).contains(&cell.col) {
                return None;
            }
            cell.row = row + (cell.row - top);
            cell.col = col + (cell.col - left);
            Some(cell.label())
        };
        match (relocate(1), m.get(5)) {
            (Some(first), None) => first,
            (Some(first), Some(_)) => {
                relocate(5).map_or_else(|| m[0].to_owned(), |last| format!("{first}:{last}"))
            }
            _ => m[0].to_owned(),
        }
    })
    .into_owned()
}

#[derive(Clone, Copy)]
enum State {
    Empty,
    Busy,
    Value(Number),
}

struct Calc<'a> {
    rows: &'a [Vec<String>],
    names: Option<&'a HashMap<&'a str, usize>>,
    cache: Vec<Vec<State>>,
    steps: usize,
}

impl Calc<'_> {
    fn cell(&mut self, row: usize, col: usize, depth: u16) -> Number {
        if depth > 96 {
            return Err("#DEPTH!");
        }
        match self.cache.get(row).and_then(|r| r.get(col)) {
            Some(State::Busy) => return Err("#CYCLE!"),
            Some(State::Value(n)) => return *n,
            None => return Err("#REF!"),
            Some(State::Empty) => (),
        }
        self.cache[row][col] = State::Busy;
        let s = self.rows[row][col].trim();
        let result = if let Some(expr) = s.strip_prefix('=') {
            let mut reader = Reader {
                source: expr.as_bytes(),
                i: 0,
                calc: self,
            };
            reader.expr(0, depth + 1).and_then(|n| {
                if reader.peek().is_none() {
                    Ok(n)
                } else {
                    Err("#SYNTAX!")
                }
            })
        } else if s.is_empty() {
            Ok(0.0)
        } else {
            s.parse().map_err(|_| "#VALUE!")
        };
        let result = result.and_then(|n| if n.is_finite() { Ok(n) } else { Err("#NUM!") });
        self.cache[row][col] = State::Value(result);
        result
    }
}

struct Reader<'a, 'b, 'c> {
    source: &'a [u8],
    i: usize,
    calc: &'b mut Calc<'c>,
}

impl Reader<'_, '_, '_> {
    fn peek(&mut self) -> Option<u8> {
        while self.source.get(self.i).is_some_and(u8::is_ascii_whitespace) {
            self.i += 1;
        }
        self.source.get(self.i).copied()
    }
    fn eat(&mut self, c: u8) -> bool {
        if self.peek() == Some(c) {
            self.i += 1;
            true
        } else {
            false
        }
    }
    fn take(&mut self, matches: impl Fn(u8) -> bool) -> &str {
        let a = self.i;
        while self.source.get(self.i).is_some_and(|c| matches(*c)) {
            self.i += 1;
        }
        std::str::from_utf8(&self.source[a..self.i]).unwrap_or_default()
    }
    fn reference(&mut self) -> Option<(usize, usize)> {
        self.eat(b'$');
        let col = column_number(self.take(|c| c.is_ascii_alphabetic()))?;
        self.eat(b'$');
        let row = self
            .take(|c| c.is_ascii_digit())
            .parse::<usize>()
            .ok()?
            .checked_sub(1)?;
        Some((row, col))
    }
    fn number(&mut self) -> Number {
        let first = self.i;
        self.take(|c| c.is_ascii_digit() || c == b'.');
        if matches!(self.source.get(self.i), Some(b'e' | b'E')) {
            self.i += 1;
            if matches!(self.source.get(self.i), Some(b'-' | b'+')) {
                self.i += 1;
            }
            self.take(|c| c.is_ascii_digit());
        }
        std::str::from_utf8(&self.source[first..self.i])
            .ok()
            .and_then(|s| s.parse().ok())
            .ok_or("#SYNTAX!")
    }
    // IF must avoid evaluating unused references or arithmetic, including a
    // division by zero the condition was written to prevent.
    fn skip_branch(&mut self, delimiter: u8) -> Result<(), &'static str> {
        let start = self.i;
        let mut level = 0usize;
        while let Some(&c) = self.source.get(self.i) {
            self.i += 1;
            match c {
                b'(' => level += 1,
                b')' if level > 0 => level -= 1,
                b',' | b')' if level == 0 => {
                    return if c == delimiter
                        && self.source[start..self.i - 1]
                            .iter()
                            .any(|b| !b.is_ascii_whitespace())
                    {
                        Ok(())
                    } else {
                        Err("#SYNTAX!")
                    };
                }
                _ => (),
            }
        }
        Err("#SYNTAX!")
    }
    fn conditional(&mut self, depth: u16) -> Number {
        let condition = self.expr(0, depth + 1)?;
        if !self.eat(b',') {
            return Err("#SYNTAX!");
        }
        if condition != 0.0 {
            let result = self.expr(0, depth + 1)?;
            if !self.eat(b',') {
                return Err("#SYNTAX!");
            }
            self.skip_branch(b')')?;
            Ok(result)
        } else {
            self.skip_branch(b',')?;
            let result = self.expr(0, depth + 1)?;
            if !self.eat(b')') {
                return Err("#SYNTAX!");
            }
            Ok(result)
        }
    }
    fn function(&mut self, name: &str, depth: u16) -> Number {
        if name == "IF" {
            return self.conditional(depth);
        }
        let mut args = Vec::new();
        loop {
            let start = self.i;
            if self.calc.names.is_none()
                && let Some((r1, c1)) = self.reference()
                && self.eat(b':')
            {
                let (r2, c2) = self.reference().ok_or("#REF!")?;
                if r1 > r2
                    || c1 > c2
                    || r2 >= self.calc.rows.len()
                    || c2 >= self.calc.rows[r2].len()
                {
                    return Err("#REF!");
                }
                for r in r1..=r2 {
                    for c in c1..=c2 {
                        if self.calc.steps == 0 {
                            return Err("#LIMIT!");
                        }
                        self.calc.steps -= 1;
                        if self.calc.rows[r][c].trim().is_empty() {
                            continue;
                        }
                        match self.calc.cell(r, c, depth + 1) {
                            Err("#VALUE!") if !self.calc.rows[r][c].starts_with('=') => (),
                            n => args.push(n?),
                        }
                    }
                }
            } else {
                self.i = start;
                args.push(self.expr(0, depth + 1)?);
            }
            if self.eat(b')') {
                break;
            }
            if !self.eat(b',') {
                return Err("#SYNTAX!");
            }
        }
        match name {
            "SUM" => Ok(args.iter().sum()),
            "MIN" => args.into_iter().reduce(f64::min).ok_or("#VALUE!"),
            "MAX" => args.into_iter().reduce(f64::max).ok_or("#VALUE!"),
            "COUNT" => Ok(args.len() as f64),
            "AVERAGE" | "AVG" if !args.is_empty() => {
                Ok(args.iter().sum::<f64>() / args.len() as f64)
            }
            "ROUND" if (1..=2).contains(&args.len()) => {
                let factor = 10.0f64
                    .powi(args.get(1).copied().unwrap_or_default().clamp(-12.0, 12.0) as i32);
                Ok((args[0] * factor).round() / factor)
            }
            "ABS" if args.len() == 1 => Ok(args[0].abs()),
            "SQRT" if args.len() == 1 => Ok(args[0].sqrt()),
            "SIN" if args.len() == 1 => Ok(args[0].sin()),
            "COS" if args.len() == 1 => Ok(args[0].cos()),
            "TAN" if args.len() == 1 => Ok(args[0].tan()),
            "LOG" | "LOG10" if args.len() == 1 => Ok(args[0].log10()),
            "LN" if args.len() == 1 => Ok(args[0].ln()),
            "EXP" if args.len() == 1 => Ok(args[0].exp()),
            "FLOOR" if args.len() == 1 => Ok(args[0].floor()),
            "CEIL" if args.len() == 1 => Ok(args[0].ceil()),
            "POW" | "POWER" if args.len() == 2 => Ok(args[0].powf(args[1])),
            _ => Err("#NAME?"),
        }
    }
    fn expr(&mut self, precedence: u8, depth: u16) -> Number {
        if depth > 96 {
            return Err("#DEPTH!");
        }
        if self.calc.steps == 0 {
            return Err("#LIMIT!");
        }
        self.calc.steps -= 1;
        let mut left = match self.peek() {
            Some(b'(') => {
                self.i += 1;
                let n = self.expr(0, depth + 1)?;
                if !self.eat(b')') {
                    return Err("#SYNTAX!");
                }
                n
            }
            Some(b'-' | b'+') => {
                let sign = self.source[self.i];
                self.i += 1;
                let n = self.expr(4, depth + 1)?;
                if sign == b'-' { -n } else { n }
            }
            Some(b'0'..=b'9' | b'.') => self.number()?,
            Some(b'a'..=b'z' | b'A'..=b'Z' | b'_' | 128..=255) if self.calc.names.is_some() => {
                let start = self.i;
                self.take(|c| c.is_ascii_alphanumeric() || c == b'_' || !c.is_ascii());
                let name =
                    std::str::from_utf8(&self.source[start..self.i]).map_err(|_| "#NAME?")?;
                if self.eat(b'(') {
                    self.function(&name.to_ascii_uppercase(), depth)?
                } else if let Some(&r) = self.calc.names.and_then(|vars| vars.get(name)) {
                    self.calc.cell(r, 0, depth + 1)?
                } else {
                    match name {
                        "pi" | "PI" | "π" => std::f64::consts::PI,
                        "e" => std::f64::consts::E,
                        _ => return Err("#NAME?"),
                    }
                }
            }
            Some(b'a'..=b'z' | b'A'..=b'Z' | b'$') => {
                let start = self.i;
                let name = self.take(|c| c.is_ascii_alphabetic()).to_ascii_uppercase();
                if self.eat(b'(') {
                    self.function(&name, depth)?
                } else {
                    self.i = start;
                    let (row, col) = self.reference().ok_or("#REF!")?;
                    self.calc.cell(row, col, depth + 1)?
                }
            }
            Some(b'#') => return Err("#REF!"),
            _ => return Err("#SYNTAX!"),
        };
        loop {
            if self.eat(b'%') {
                left /= 100.;
                continue;
            }
            let Some(op) = self.peek() else {
                break;
            };
            let level = match op {
                b'<' | b'>' | b'=' | b'!' => 1,
                b'+' | b'-' => 2,
                b'*' | b'/' => 3,
                b'^' => 4,
                _ => break,
            };
            if level < precedence {
                break;
            }
            self.i += 1;
            let eq = level == 1 && self.eat(b'=');
            let neq = op == b'<' && !eq && self.eat(b'>');
            let right = self.expr(if op == b'^' { level } else { level + 1 }, depth + 1)?;
            left = match op {
                b'+' => left + right,
                b'-' => left - right,
                b'*' => left * right,
                b'/' if right == 0.0 => return Err("#DIV/0!"),
                b'/' => left / right,
                b'^' => left.powf(right),
                b'=' => (left == right) as i32 as f64,
                b'!' | b'<' if neq || op == b'!' && eq => (left != right) as i32 as f64,
                b'>' => (left > right || eq && left == right) as i32 as f64,
                b'<' => (left < right || eq && left == right) as i32 as f64,
                _ => return Err("#SYNTAX!"),
            };
        }
        Ok(left)
    }
}

fn display(n: f64) -> String {
    if n == 0.0 {
        "0".into()
    } else if n.abs() < 1e-9 || n.abs() > 1e14 {
        format!("{n:e}")
    } else {
        format!("{n:.10}")
            .trim_end_matches('0')
            .trim_end_matches('.')
            .to_owned()
    }
}

/// Each note owns an independent set of bindings. Resolve on demand to
/// support forward references and share the cycle/step limits with sheets.
pub(crate) fn note_values(
    expressions: &[&str],
    names: &HashMap<&str, usize>,
) -> Vec<Option<String>> {
    let rows: Vec<_> = expressions
        .iter()
        .map(|s| {
            let expr = s
                .replace('×', "*")
                .replace('÷', "/")
                .replace('−', "-")
                .replace('√', "sqrt");
            vec![format!("={expr}")]
        })
        .collect();
    let mut calc = Calc {
        rows: &rows,
        names: Some(names),
        cache: vec![vec![State::Empty]; rows.len()],
        steps: 250_000,
    };
    (0..rows.len())
        .map(|r| calc.cell(r, 0, 0).ok().map(display))
        .collect()
}

pub fn evaluate(rows: &[Vec<String>]) -> Vec<Vec<String>> {
    let mut calc = Calc {
        rows,
        names: None,
        cache: rows
            .iter()
            .map(|row| vec![State::Empty; row.len()])
            .collect(),
        steps: 2_000_000,
    };
    rows.iter()
        .enumerate()
        .map(|(r, row)| {
            row.iter()
                .enumerate()
                .map(|(c, raw)| {
                    if !raw.trim_start().starts_with('=') {
                        return raw.clone();
                    }
                    match calc.cell(r, c, 0) {
                        Ok(n) => display(n),
                        Err(msg) => msg.into(),
                    }
                })
                .collect()
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn math_names_are_scoped_and_bounded() {
        let names = HashMap::from([("x", 0), ("speed", 1), ("time_2", 2), ("循环", 3)]);
        let inputs = [
            "speed * time_2",
            "12.5",
            "8",
            "循环 + 1",
            "x÷2",
            "sin(π/2)",
            "√(9)×3",
            "1e3 − 900",
            "x/0",
            "missing+1",
            "log10(1000)",
            "2^3^2",
            "IF(x>0,x,1/0)",
        ];
        let results = note_values(&inputs, &names);
        assert_eq!(
            results
                .iter()
                .map(|s| s.as_deref().unwrap_or("?"))
                .collect::<Vec<_>>(),
            [
                "100", "12.5", "8", "?", "50", "1", "9", "100", "?", "?", "3", "512", "100"
            ]
        );
        assert_eq!(
            note_values(&["x", "1", "speed"], &HashMap::new()),
            [None, Some("1".into()), None]
        );
    }
    #[test]
    fn formula_dependencies_errors() {
        let rows = [
            ["3", "4", "=SQRT(A1^2 + B1^2)", "=IF(C1>=5,10,0)", "=E1"],
            ["=AVERAGE(A1:B1)", "=C2", "=B2", "=A1/0", "=ROUND(1/6,2)"],
            ["=SUM(A1:A2,2*3)", "=50%*4", "=A5", "=SUM(A1:E1)", "=2^3^2"],
        ]
        .map(|row| row.map(String::from).to_vec());
        let values = evaluate(&rows);
        assert_eq!(values[0], ["3", "4", "5", "10", "#CYCLE!"]);
        assert_eq!(values[1], ["3.5", "#CYCLE!", "#CYCLE!", "#DIV/0!", "0.17"]);
        assert_eq!(values[2], ["12.5", "2", "#REF!", "#CYCLE!", "512"]);
    }
    #[test]
    fn conditional_evaluates_only_the_selected_branch() {
        let rows = [[
            "0",
            "=IF(A1=0,0,42/A1)",
            "=IF(A1>0,SUM(B1:C1,1),IF(1,8,1/0))+1",
            "=IF(0,1)",
        ]]
        .map(|r| r.map(String::from).to_vec());
        assert_eq!(evaluate(&rows)[0], ["0", "0", "9", "#SYNTAX!"]);
    }

    #[test]
    fn structural_edits_move_locked_cells_and_shrink_ranges() {
        assert_eq!(
            adjusted("=A1+$A$2+A3+SUM(A1:A3)", Axis::Row, Change::Delete(1)),
            "=A1+#REF!+A2+SUM(A1:A2)"
        );
        assert_eq!(
            adjusted("=SUM($A$1:C4)+B1", Axis::Column, Change::Delete(0)),
            "=SUM($A$1:B4)+A1"
        );
        assert_eq!(
            adjusted("=SUM(A2:A5)+A5", Axis::Row, Change::Delete(4)),
            "=SUM(A2:A4)+#REF!"
        );
        assert_eq!(
            adjusted("=SUM(A1:B1)+$C$2", Axis::Column, Change::Insert(1)),
            "=SUM(A1:C1)+$D$2"
        );
        assert_eq!(
            adjusted("=SUM(A1:B1)+$C$2", Axis::Column, Change::Shift(1)),
            "=SUM(B1:C1)+$C$2"
        );
    }

    #[test]
    fn moving_any_interval_preserves_exact_range_membership() {
        for from in 0..7 {
            for to in 0..7 {
                let movement = Movement { from, to };
                let mut order: Vec<_> = (0..7).collect();
                let item = order.remove(from);
                order.insert(to, item);
                for lo in 0..7 {
                    for hi in lo..7 {
                        let wanted: Vec<_> = order
                            .iter()
                            .enumerate()
                            .filter_map(|(i, n)| (lo..=hi).contains(n).then_some(i))
                            .collect();
                        let got: Vec<_> = movement
                            .ranges(lo, hi)
                            .into_iter()
                            .flat_map(|(a, b)| a..=b)
                            .collect();
                        assert_eq!(got, wanted, "{from} -> {to}, {lo}..={hi}");
                    }
                }
            }
        }
    }

    #[test]
    fn refs() {
        for i in 0..1000 {
            assert_eq!(column_number(&column_name(i)), Some(i));
        }
        assert_eq!(
            shifted("=SUM(A2:B3)+$B7+C$2+$D$4", 2),
            "=SUM(A4:B5)+$B9+C$2+$D$4"
        );
    }
}
