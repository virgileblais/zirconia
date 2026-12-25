//! The editor and folder preview share one matcher. Only the current range
//! and optional edit cross the bridge. Coordinates count UTF-16 code units.
use crate::vault::Result;
use regex::{Captures, Regex, RegexBuilder};
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Default, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
enum Mode {
    #[default]
    Text,
    Regex,
    Glob,
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Options {
    pattern: String,
    include: String,
    exclude: String,
    pub(crate) after_path: String,
    mode: Mode,
    case_sensitive: bool,
    whole_word: bool,
    cursor: usize,
    index: Option<usize>,
    replacement: Option<String>,
    all: bool,
}

#[derive(Debug, Default, Serialize)]
pub struct Found {
    count: usize,
    index: usize,
    start: usize,
    end: usize,
    replacement: Option<String>,
}

/// Text glob wildcards capture and stay on one line. Path globs use '/'
/// as the separator. A leading **/ can also match zero directories.
fn glob(pattern: &str, path: bool) -> Result<String> {
    let mut out = String::new();
    let mut chars = pattern.chars().peekable();
    while let Some(ch) = chars.next() {
        match ch {
            '*' => {
                let recursive = chars.next_if_eq(&'*').is_some();
                while chars.next_if_eq(&'*').is_some() {}
                out.push_str(if !path {
                    r"([^\r\n]*)"
                } else if recursive && chars.next_if_eq(&'/').is_some() {
                    "(?:.*/)?"
                } else if recursive {
                    ".*"
                } else {
                    "[^/]*"
                });
            }
            '?' => out.push_str(if path { "[^/]" } else { r"([^\r\n])" }),
            '[' => {
                let mut set = String::from("[");
                if chars.next_if_eq(&'!').is_some() || chars.next_if_eq(&'^').is_some() {
                    set.push('^');
                }
                loop {
                    let Some(c) = chars.next() else {
                        return Err("Close the glob character class with ].".into());
                    };
                    if c == ']' {
                        break;
                    }
                    if matches!(c, '[' | '\\' | '&' | '^' | '~') {
                        set.push('\\');
                    }
                    set.push(c);
                }
                if path {
                    out.push_str(&format!("[{set}]&&[^/]]"));
                } else {
                    out.push_str(&format!(r"([{set}]&&[^\r\n]])"));
                }
            }
            '\\' => {
                let escaped = chars
                    .next()
                    .ok_or("Enter a character after the backslash.")?;
                out.push_str(&regex::escape(&escaped.to_string()));
            }
            c => out.push_str(&regex::escape(&c.to_string())),
        }
    }
    Ok(out)
}

struct Matcher {
    regex: Regex,
    mode: Mode,
}
impl Matcher {
    fn new(opts: &Options) -> Result<Self> {
        if opts.pattern.is_empty() {
            return Err("Enter a search pattern.".into());
        }
        if opts.pattern.len() > 16384 {
            return Err("Search pattern is too long.".into());
        }
        let mut pattern = match opts.mode {
            Mode::Text => regex::escape(&opts.pattern),
            Mode::Glob => glob(&opts.pattern, false)?,
            Mode::Regex => opts.pattern.clone(),
        };
        if opts.whole_word {
            pattern = format!(r"\b(?:{pattern})\b");
        }
        let regex = RegexBuilder::new(&pattern)
            .case_insensitive(!opts.case_sensitive)
            .multi_line(true)
            .size_limit(4 * 1024 * 1024)
            .build()
            .map_err(|e| {
                format!(
                    "Invalid pattern. {}",
                    e.to_string()
                        .lines()
                        .last()
                        .unwrap_or("Check the expression.")
                )
            })?;
        Ok(Self {
            regex,
            mode: opts.mode,
        })
    }
    fn template(&self, value: &str) -> Result<Vec<Piece>> {
        if self.mode == Mode::Text {
            return Ok(vec![Piece::Text(value.to_owned())]);
        }
        let mut pieces = Vec::new();
        let mut plain = String::new();
        let mut chars = value.chars().peekable();
        while let Some(ch) = chars.next() {
            match ch {
                '\\' => match chars.next() {
                    Some('n') => plain.push('\n'),
                    Some('t') => plain.push('\t'),
                    Some(c @ ('\\' | '$')) => plain.push(c),
                    Some(other) => {
                        plain.push('\\');
                        plain.push(other);
                    }
                    None => plain.push('\\'),
                },
                '$' if chars.next_if_eq(&'$').is_some() => plain.push('$'),
                '$' => {
                    let braces = chars.next_if_eq(&'{').is_some();
                    let mut name = String::new();
                    let numeric = chars.peek().is_some_and(char::is_ascii_digit);
                    while let Some(c) = chars.next_if(|c| {
                        if numeric {
                            c.is_ascii_digit()
                        } else {
                            c.is_alphanumeric() || *c == '_'
                        }
                    }) {
                        name.push(c);
                    }
                    if braces && chars.next_if_eq(&'}').is_none() {
                        return Err("Unclosed capture reference.".into());
                    }
                    if name.is_empty() && !braces {
                        plain.push('$');
                        continue;
                    }
                    let id = name
                        .parse::<usize>()
                        .ok()
                        .filter(|i| *i < self.regex.captures_len())
                        .or_else(|| self.regex.capture_names().position(|v| v == Some(&name)))
                        .ok_or_else(|| {
                            format!("Unknown capture “{name}”. Use $$ for a literal dollar.")
                        })?;
                    if !plain.is_empty() {
                        pieces.push(Piece::Text(std::mem::take(&mut plain)));
                    }
                    pieces.push(Piece::Group(id));
                }
                _ => plain.push(ch),
            }
        }
        if !plain.is_empty() {
            pieces.push(Piece::Text(plain));
        }
        Ok(pieces)
    }
}

/// A mask without a slash applies to basenames at any depth. A slash
/// anchors it to the open folder. Do not treat masks as regular expressions.
fn masks(value: &str) -> Result<Option<Regex>> {
    if value.len() > 4096 {
        return Err("The file filter is too long.".into());
    }
    let mut patterns = Vec::new();
    let mut escaped = false;
    let mut in_class = false;
    for mask in value
        .split(|c| {
            if escaped {
                escaped = false;
                return false;
            }
            match c {
                '\\' => escaped = true,
                '[' => in_class = true,
                ']' => in_class = false,
                ',' if !in_class => return true,
                _ => (),
            }
            false
        })
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        let prefix = if mask.contains('/') { "" } else { "(?:.*/)?" };
        let base = mask
            .strip_prefix("./")
            .or_else(|| mask.strip_prefix('/'))
            .unwrap_or(mask);
        let suffix = if base.ends_with('/') { ".*" } else { "" };
        patterns.push(format!("{prefix}{}{suffix}", glob(base, true)?));
    }
    if patterns.is_empty() {
        return Ok(None);
    }
    Ok(Some(
        RegexBuilder::new(&format!(r"\A(?:{})\z", patterns.join("|")))
            .case_insensitive(true)
            .dot_matches_new_line(true)
            .size_limit(2 * 1024 * 1024)
            .build()
            .map_err(|_| "Check the file glob, including any [a-z] ranges.")?,
    ))
}

pub struct FolderPattern {
    include: Option<Regex>,
    exclude: Option<Regex>,
    matcher: Matcher,
}

impl FolderPattern {
    pub fn new(options: Options) -> Result<Self> {
        let matcher = Matcher::new(&options)?;
        if let Some(value) = &options.replacement {
            matcher.template(value)?;
        }
        Ok(Self {
            include: masks(&options.include)?,
            exclude: masks(&options.exclude)?,
            matcher,
        })
    }
    pub fn accepts(&self, path: &str) -> bool {
        self.include.as_ref().is_none_or(|r| r.is_match(path))
            && self.exclude.as_ref().is_none_or(|r| !r.is_match(path))
    }
    pub fn matches(&self, body: &str) -> bool {
        // Swift presents a uniform LF source even in UTF-16 Windows files.
        let normalized;
        let body = if body.contains('\r') {
            normalized = body.replace("\r\n", "\n").replace('\r', "\n");
            &normalized
        } else {
            body
        };
        if self.matcher.mode == Mode::Glob {
            self.matcher.regex.find_iter(body).any(|m| !m.is_empty())
        } else {
            self.matcher.regex.is_match(body)
        }
    }
}

enum Piece {
    Text(String),
    Group(usize),
}

fn expand(out: &mut String, pieces: &[Piece], captures: &Captures<'_>, max: usize) -> Result<()> {
    for piece in pieces {
        let part = match piece {
            Piece::Text(text) => text.as_str(),
            Piece::Group(i) => captures.get(*i).map_or("", |m| m.as_str()),
        };
        if out.len().saturating_add(part.len()) > max {
            return Err("The replacement would be too large.".into());
        }
        out.push_str(part);
    }
    Ok(())
}

pub fn find(text: &str, options: Options) -> Result<Found> {
    let matcher = Matcher::new(&options)?;
    let pieces = options
        .replacement
        .as_deref()
        .map(|s| matcher.template(s))
        .transpose()?;
    let mut result = Found::default();
    let mut first = None;
    let mut last = 0;
    let mut chosen = None;
    let mut cursor = 0;
    let mut output = String::new();
    let limit = text.len().saturating_add(32 * 1024 * 1024);
    if options.all
        && let Some(template) = &pieces
    {
        for captures in matcher.regex.captures_iter(text) {
            let m = captures.get(0).expect("regex always captures group zero");
            if matcher.mode == Mode::Glob && m.is_empty() {
                continue;
            }
            if first.is_some() {
                output.push_str(&text[last..m.start()]);
            }
            first.get_or_insert(m.range());
            expand(&mut output, template, &captures, limit)?;
            last = m.end();
            result.count += 1;
        }
        if let Some(range) = &first {
            chosen = Some(range.start..last);
        }
        result.replacement = Some(output);
    } else {
        for m in matcher.regex.find_iter(text) {
            if matcher.mode == Mode::Glob && m.is_empty() {
                continue;
            }
            first.get_or_insert(m.range());
            if chosen.is_none() {
                let select = if let Some(i) = options.index {
                    i == result.count
                } else {
                    cursor += text[last..m.start()].encode_utf16().count();
                    last = m.start();
                    cursor >= options.cursor
                };
                if select {
                    chosen = Some(m.range());
                    result.index = result.count;
                }
            }
            result.count += 1;
        }
        if chosen.is_none() {
            chosen = first;
        }
        if let (Some(template), Some(range)) = (&pieces, &chosen) {
            let captures = matcher
                .regex
                .captures_at(text, range.start)
                .ok_or("The match changed.")?;
            expand(&mut output, template, &captures, limit)?;
            result.replacement = Some(output);
        }
    }
    if let Some(range) = chosen {
        result.start = text[..range.start].encode_utf16().count();
        result.end = result.start + text[range].encode_utf16().count();
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn replace(text: &str, mode: Mode, pattern: &str, replacement: &str) -> Result<String> {
        let result = find(
            text,
            Options {
                mode,
                pattern: pattern.into(),
                replacement: Some(replacement.into()),
                all: true,
                ..Options::default()
            },
        )?;
        let mut units: Vec<u16> = text.encode_utf16().collect();
        units.splice(
            result.start..result.end,
            result.replacement.unwrap().encode_utf16(),
        );
        Ok(String::from_utf16(&units)?)
    }

    #[test]
    fn unicode_offsets_case_words_and_index() -> Result<()> {
        let input = "💎 one ONE stones one";
        let query = || Options {
            pattern: "one".into(),
            whole_word: true,
            cursor: 4,
            ..Default::default()
        };
        let hit = find(input, query())?;
        assert_eq!((hit.count, hit.index, hit.start, hit.end), (3, 1, 7, 10));
        let hit = find(
            input,
            Options {
                index: Some(0),
                case_sensitive: true,
                ..query()
            },
        )?;
        assert_eq!((hit.count, hit.index, hit.start, hit.end), (2, 0, 3, 6));
        let hit = find(
            input,
            Options {
                cursor: input.len(),
                ..query()
            },
        )?;
        assert_eq!(hit.index, 0);
        let res = replace("x.x.x", Mode::Text, ".", "$1")?;
        assert_eq!(res, "x$1x$1x");
        Ok(())
    }

    #[test]
    fn replace_captures_and_zero_width_matches() -> Result<()> {
        let pattern = r"(?P<key>\w+)=(\d+)";
        assert_eq!(
            replace("💎 a=1 b=2!", Mode::Regex, pattern, r"$2 ${key} $$")?,
            "💎 1 a $ 2 b $!"
        );
        assert_eq!(replace("💎\ntext", Mode::Regex, "^", "- ")?, "- 💎\n- text");
        assert_eq!(
            replace("1 2", Mode::Regex, r"\d", r"[$0]\n")?,
            "[1]\n [2]\n"
        );
        assert_eq!(
            replace(&"a".repeat(40000), Mode::Text, "a", "b")?,
            "b".repeat(40000)
        );
        assert!(replace("ab", Mode::Regex, "a", "$2").is_err());
        assert!(replace("ab", Mode::Regex, "(", "").is_err());
        Ok(())
    }

    #[test]
    fn text_globs_capture_one_line_and_escape_metacharacters() -> Result<()> {
        assert_eq!(
            replace("A.xy\nB.💎z", Mode::Glob, "?.*", "$2:$1")?,
            "xy:A\n💎z:B"
        );
        assert_eq!(
            replace("ab1 ab2 ab9", Mode::Glob, "ab[1-3]", "$1")?,
            "1 2 ab9"
        );
        assert_eq!(replace("*x *z", Mode::Glob, r"\*[!x]", "ok")?, "*x ok");
        assert_eq!(replace("line\n\nline", Mode::Glob, "*", "ok")?, "ok\n\nok");
        assert!(replace("a", Mode::Glob, "[", "").is_err());
        Ok(())
    }
}
