//! Note calculations are plain Markdown. A small comment after a result
//! distinguishes a Tab-accepted calculation from a hand-written equality.
use std::collections::HashMap;
use std::ops::Range;

const MARKER: &str = "<!--calc-->";

fn identifier(s: &str) -> bool {
    let mut chars = s.chars();
    s.len() <= 128
        && chars.next().is_some_and(|c| c == '_' || c.is_alphabetic())
        && chars.all(|c| c == '_' || c.is_alphanumeric())
}

fn body(mut line: &str) -> &str {
    line = line.trim();
    while let Some(quoted) = line.strip_prefix("> ") {
        line = quoted.trim_start();
    }
    let numbered = line.trim_start_matches(|c: char| c.is_ascii_digit());
    if numbered.len() < line.len()
        && let Some(rest) = numbered
            .strip_prefix(". ")
            .or_else(|| numbered.strip_prefix(") "))
    {
        line = rest;
    }
    for prefix in ["- ", "+ ", "* ", "[ ] ", "[x] ", "[X] "] {
        if let Some(rest) = line.strip_prefix(prefix) {
            line = rest.trim_start();
        }
    }
    line.rsplit([':', ';']).next().unwrap_or(line).trim()
}

struct Output {
    equation: usize,
    marker: Option<usize>,
    row: usize,
}

/// Resolve bindings across the whole file, including uses before a definition.
/// One expression per line keeps ordinary Markdown and list markers unambiguous.
pub fn annotate(
    text: &str,
    allowed: impl Fn(usize) -> bool,
    mut span: impl FnMut(&'static str, usize, usize, &str),
) -> Vec<Range<usize>> {
    if !text.contains('=') {
        return Vec::new();
    }
    let mut expressions = Vec::new();
    let mut ranges = Vec::new();
    let mut names = HashMap::new();
    let mut outputs = Vec::new();
    let mut offset = 0;
    for line in text.split_inclusive('\n') {
        let base = offset;
        offset += line.len();
        if !line.contains('=') || line.len() > 4096 {
            continue;
        }
        let line = line.trim_end();
        let marker = line.find(MARKER);
        let before = &line[..marker.unwrap_or(line.len())];
        let Some((lhs, result)) = before.rsplit_once('=') else {
            continue;
        };
        if lhs.ends_with(['=', '!', '<', '>', '\\']) || !allowed(base + lhs.len()) {
            continue;
        }
        let managed =
            marker.is_some() && (result == "?" || result.parse::<f64>().is_ok_and(f64::is_finite));
        if marker.is_some() && !managed {
            continue;
        }
        let suggests = result.is_empty() && !managed;
        let raw = if managed || suggests { lhs } else { before };
        let input = body(raw);
        let (name, expression) = if let Some((name, expr)) = input.split_once('=')
            && identifier(name.trim())
            && !expr.starts_with('=')
        {
            (Some(name.trim()), expr.trim())
        } else {
            if !managed && !suggests {
                continue;
            }
            (None, input)
        };
        if expression.is_empty() && !managed {
            continue;
        }
        let row = expressions.len();
        if let Some(name) = name {
            names.insert(name, row);
        }
        expressions.push(expression);
        let end = base + raw.trim_end().len();
        ranges.push((end - input.len()..end, managed));
        if suggests || managed {
            outputs.push(Output {
                equation: base + lhs.len(),
                marker: marker.map(|i| base + i),
                row,
            });
        }
    }
    if expressions.is_empty() {
        return Vec::new();
    }
    let values = crate::formula::note_values(&expressions, &names);
    for out in outputs {
        let value = values[out.row].as_deref();
        if let Some(marker) = out.marker {
            // A broken dependency must not leave a plausible stale answer.
            span("mathResult", out.equation + 1, marker, value.unwrap_or("?"));
            span("mathMarker", marker, marker + MARKER.len(), "");
        } else if let Some(answer) = value {
            span("mathSuggestion", out.equation, out.equation + 1, answer);
        }
    }
    ranges
        .into_iter()
        .zip(values)
        .filter_map(|((range, managed), value)| (managed || value.is_some()).then_some(range))
        .collect()
}

#[cfg(test)]
mod tests {
    use crate::markdown::parse;

    fn results(text: &str) -> Vec<String> {
        parse(text)
            .spans
            .into_iter()
            .filter(|s| matches!(s.kind, "mathResult" | "mathSuggestion"))
            .map(|s| s.arg)
            .collect()
    }

    #[test]
    fn expressions_variables_and_accepted_results() {
        let note = "🏁\n- Distance: speed * time=96<!--calc--> km\nspeed = x*2\nx=6\ntime=8\nspeed=\n12*8=\navg(2, 6)=\n";
        assert_eq!(results(note), ["96", "12", "96", "4"]);
        assert_eq!(
            results(&note.replace("x=6", "x=60")),
            ["960", "120", "96", "4"]
        );
        let text = "x=5\nspeed=x+3=8<!--calc-->\nspeed/2=\n2. rate: speed*2=\n> - [ ] 5%*80=\n";
        assert_eq!(results(text), ["8", "4", "16", "4"]);
        assert_eq!(
            results("a=b+1\nb=a+1\na=\nb=5<!--calc-->\n3/0=\n(2+3=\n"),
            ["?"]
        );
        assert_eq!(results("x*8=\n"), Vec::<String>::new());
        assert_eq!(results("a=2\na=3\na * a=\n"), ["9"]);
    }

    #[test]
    fn arithmetic_operators_cannot_open_cross_line_emphasis() {
        let doc = parse("speed*8=48<!--calc-->\nspeed=2*x\nx=3\n2^3^2=\n\n*Still italic* and x^2^");
        assert_eq!(doc.spans.iter().filter(|s| s.kind == "italic").count(), 1);
        assert_eq!(doc.spans.iter().filter(|s| s.kind == "sup").count(), 1);
        assert!(!doc.spans.iter().any(|s| s.kind == "hide" && s.start < 40));
    }

    #[test]
    fn markdown_literals_and_manual_answers_are_untouched() {
        let text = "---\nspeed=20\n---\n~~~js\nx=4\n2*3=\n~~~\n1+1=2\n12*8=99\nx=\nspeed=\n==marked==\n\x605+3=\x60\n\\=\n\n| x | y |\n|---|---|\n| x=10 | 6+3= |\n\n3+4=\n";
        assert_eq!(results(text), ["7"]);
        let text = "📏: 6*7=42<!--calc-->\r\n📐: 7*7=\r\n";
        let utf16: Vec<_> = text.encode_utf16().collect();
        let doc = parse(text);
        let slice = |kind| {
            let s = doc.spans.iter().find(|s| s.kind == kind).unwrap();
            String::from_utf16(&utf16[s.start..s.end]).unwrap()
        };
        assert_eq!(slice("mathResult"), "42");
        assert_eq!(slice("mathMarker"), "<!--calc-->");
        assert_eq!(slice("mathSuggestion"), "=");
    }
}
