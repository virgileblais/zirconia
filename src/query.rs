//! Folder search operators. SQL and FTS syntax are generated here, never
//! taken from a note. Every user value crosses SQLite as a bound parameter.
use crate::vault::{Entry, Result};
use regex::RegexBuilder;
use rusqlite::{Connection, functions::FunctionFlags, params_from_iter};
use std::collections::VecDeque;

// FTS5's snippet() scores windows around every match. A one-letter prefix in
// a large file can spend seconds on just one preview. Keep FTS matching and
// ranking, but take one short excerpt around the first hit in large bodies.
pub(super) fn preview<'a>(
    c: &Connection,
    terms: impl Iterator<Item = &'a str>,
) -> Result<&'static str> {
    let pattern = terms.map(regex::escape).collect::<Vec<_>>().join("|");
    let matcher = RegexBuilder::new(&pattern).case_insensitive(true).build()?;
    c.create_scalar_function(
        "z_excerpt",
        1,
        FunctionFlags::SQLITE_UTF8 | FunctionFlags::SQLITE_DETERMINISTIC,
        move |ctx| {
            let text = ctx.get_raw(0).as_str()?;
            let hit = matcher.find(text).map_or(0, |m| m.start());
            let start = text[..hit]
                .char_indices()
                .rev()
                .nth(47)
                .map_or(0, |(i, _)| i);
            let mut excerpt = String::new();
            if start > 0 {
                excerpt.push_str("… ");
            }
            let mut chars = text[start..].chars();
            excerpt.extend(chars.by_ref().take(192));
            if chars.next().is_some() {
                excerpt.push_str(" …");
            }
            Ok(excerpt)
        },
    )?;
    Ok(
        "CASE WHEN f.size <= 32768 THEN snippet(search,1,char(1),char(2),' … ',18)
        ELSE z_excerpt(search.body) END",
    )
}

pub fn has_operators(q: &str) -> bool {
    q.contains(['"', '“', '”'])
        || q.split_whitespace().any(|word| {
            let token = word.trim_matches(['(', ')']);
            matches!(token, "AND" | "OR" | "NOT")
                || token.split_once(':').is_some_and(|(key, _)| {
                    key.eq_ignore_ascii_case("before") || key.eq_ignore_ascii_case("after")
                })
        })
}

/// A user may have typed several nonadjacent prefixes or a query expression.
/// Navigate to a word from the actual hit, never to the query syntax. Short
/// SQLite snippets mark it directly. Large excerpts contain plain text.
pub(super) fn preview_entry<'a>(
    path: String,
    marked: String,
    mut terms: impl Iterator<Item = &'a str>,
) -> Entry {
    let target = marked
        .split_once('\u{1}')
        .and_then(|(_, s)| s.split_once('\u{2}'))
        .map(|(s, _)| s.to_owned())
        .or_else(|| {
            let lower = marked.to_lowercase();
            terms
                .find(|word| lower.contains(&word.to_lowercase()))
                .map(str::to_owned)
        })
        .unwrap_or_default();
    Entry {
        path,
        snippet: marked
            .replace(['\u{1}', '\u{2}'], "")
            .replace(['\r', '\n'], " "),
        target,
        ..Default::default()
    }
}

#[derive(Debug, PartialEq)]
enum Token {
    And,
    Or,
    Not,
    Open,
    Close,
    Word(String),
    Phrase(String),
}

fn tokenize(input: &str) -> Result<VecDeque<Token>> {
    if input.len() > 4096 {
        return Err("Search text is too long.".into());
    }
    let mut chars = input.chars().peekable();
    let mut tokens = VecDeque::new();
    while let Some(c) = chars.next() {
        let token = match c {
            c if c.is_whitespace() => continue,
            '(' => Token::Open,
            ')' => Token::Close,
            '"' | '“' => {
                let mut quoted = String::new();
                loop {
                    match chars.next() {
                        None => return Err("Close the quoted phrase.".into()),
                        Some('"') if c == '"' => break,
                        Some('”') if c == '“' => break,
                        Some('\\') if chars.peek() == Some(&'"') => {
                            chars.next();
                            quoted.push('"');
                        }
                        Some(c) => quoted.push(c),
                    }
                }
                if quoted.trim().is_empty() {
                    return Err("Enter a phrase inside the quotes.".into());
                }
                Token::Phrase(quoted)
            }
            c => {
                let mut word = c.to_string();
                while let Some(ch) =
                    chars.next_if(|v| !v.is_whitespace() && !matches!(v, '(' | ')' | '"'))
                {
                    word.push(ch);
                }
                match word.as_str() {
                    "AND" => Token::And,
                    "OR" => Token::Or,
                    "NOT" => Token::Not,
                    _ => Token::Word(word),
                }
            }
        };
        if tokens.len() >= 64 {
            return Err("Use fewer search terms.".into());
        }
        tokens.push_back(token);
    }
    Ok(tokens)
}

fn date(s: &str) -> Result<String> {
    const HINT: &str = "Use a real date in MM-DD-YYYY format.";
    let b = s.as_bytes();
    if b.len() != 10
        || b[2] != b'-'
        || b[5] != b'-'
        || b.iter()
            .enumerate()
            .any(|(i, c)| i != 2 && i != 5 && !c.is_ascii_digit())
    {
        return Err(HINT.into());
    }
    let month = s[..2].parse::<usize>()?;
    let day = s[3..5].parse::<usize>()?;
    let year = s[6..].parse::<usize>()?;
    let leap = year.is_multiple_of(4) && (!year.is_multiple_of(100) || year.is_multiple_of(400));
    let days = [
        0,
        31,
        28 + usize::from(leap),
        31,
        30,
        31,
        30,
        31,
        31,
        30,
        31,
        30,
        31,
    ];
    if year == 0 || month > 12 || day == 0 || day > days[month] {
        return Err(HINT.into());
    }
    Ok(format!("{year:04}-{month:02}-{day:02}"))
}

// Keep expressions in FTS5 whenever possible. A single MATCH can handle
// conjunction, prefix matching, disjunction, phrases, and binary NOT. Only
// mixed disjunctions and stand-alone negatives need row-id set operations.
#[derive(Default)]
struct Condition {
    required: Vec<String>,
    excluded: Vec<String>,
    checks: Vec<String>,
    filters: Vec<String>,
}
impl Condition {
    fn filter(sql: String) -> Self {
        Self {
            filters: vec![sql],
            ..Self::default()
        }
    }
    fn matches(pattern: String) -> Self {
        Self {
            required: vec![pattern],
            ..Self::default()
        }
    }
    fn and(&mut self, other: Self) {
        self.required.extend(other.required);
        self.excluded.extend(other.excluded);
        self.checks.extend(other.checks);
        self.filters.extend(other.filters);
    }
    fn pattern(&self) -> Option<String> {
        if self.required.is_empty() {
            return None;
        }
        let include = self.required.join(" AND ");
        if self.excluded.is_empty() {
            return Some(format!("({include})"));
        }
        Some(format!(
            "(({include}) NOT ({}))",
            self.excluded.join(" OR ")
        ))
    }
    fn bare(&self) -> Option<String> {
        if self.checks.is_empty() && self.filters.is_empty() {
            self.pattern()
        } else {
            None
        }
    }
}

struct Query {
    tokens: VecDeque<Token>,
    values: Vec<String>,
    highlights: Vec<String>,
    contents_only: bool,
}
impl Query {
    fn bind(&mut self, s: String) -> String {
        self.values.push(s);
        format!("?{}", self.values.len())
    }
    fn membership(&mut self, mut parts: Condition) -> String {
        if let Some(pattern) = parts.pattern() {
            let pattern = self.bind(pattern);
            let checks = parts.checks.concat();
            parts.filters.push(format!(
                "f.id IN (SELECT rowid FROM search WHERE search MATCH {pattern}{checks})"
            ));
        } else if !parts.excluded.is_empty() {
            let pattern = self.bind(parts.excluded.join(" OR "));
            parts.filters.push(format!(
                "f.id NOT IN (SELECT rowid FROM search WHERE search MATCH {pattern})"
            ));
        }
        format!("({})", parts.filters.join(" AND "))
    }
    fn expression(&mut self, negated: bool) -> Result<Condition> {
        let mut result = self.conjunction(negated)?;
        while self.tokens.front() == Some(&Token::Or) {
            self.tokens.pop_front();
            let rhs = self.conjunction(negated)?;
            result = match (result.bare(), rhs.bare()) {
                (Some(a), Some(b)) => Condition::matches(format!("({a} OR {b})")),
                _ => Condition::filter(format!(
                    "({} OR {})",
                    self.membership(result),
                    self.membership(rhs)
                )),
            }
        }
        Ok(result)
    }
    fn conjunction(&mut self, negated: bool) -> Result<Condition> {
        let mut result = self.unary(negated)?;
        while !matches!(self.tokens.front(), None | Some(Token::Or | Token::Close)) {
            if self.tokens.front() == Some(&Token::And) {
                self.tokens.pop_front();
            }
            result.and(self.unary(negated)?);
        }
        Ok(result)
    }
    fn unary(&mut self, negated: bool) -> Result<Condition> {
        match self.tokens.pop_front() {
            Some(Token::Not) => {
                let inner = self.unary(!negated)?;
                if let Some(pattern) = inner.bare() {
                    return Ok(Condition {
                        excluded: vec![pattern],
                        ..Condition::default()
                    });
                }
                Ok(Condition::filter(format!("NOT {}", self.membership(inner))))
            }
            Some(Token::Open) => {
                let result = self.expression(negated)?;
                if self.tokens.pop_front() != Some(Token::Close) {
                    return Err("Close the search group.".into());
                }
                Ok(result)
            }
            Some(Token::Phrase(s)) => self.text(s, true, negated),
            Some(Token::Word(s)) => {
                let lower = s.to_lowercase();
                if let Some(d) = lower.strip_prefix("before:") {
                    let dt = self.bind(date(d)?);
                    return Ok(Condition::filter(format!(
                        "f.changed < unixepoch({dt}, 'utc') * 1000000000"
                    )));
                }
                if let Some(d) = lower.strip_prefix("after:") {
                    // Add a calendar day before converting local midnight to
                    // UTC. A day with a time change is not always 24 hours.
                    let dt = self.bind(date(d)?);
                    return Ok(Condition::filter(format!(
                        "f.changed >= unixepoch({dt}, '+1 day', 'utc') * 1000000000"
                    )));
                }
                if let Some(tag) = lower
                    .strip_prefix("tag:")
                    .or_else(|| lower.strip_prefix('#'))
                    && !tag.is_empty()
                {
                    let value = self.bind(tag.trim_start_matches('#').to_owned());
                    return Ok(Condition::filter(format!(
                        "f.id IN (SELECT source FROM properties WHERE key='' AND value={value})"
                    )));
                }
                self.text(s, false, negated)
            }
            _ => Err("Expected a word, phrase or filter.".into()),
        }
    }
    fn text(&mut self, value: String, exact: bool, negated: bool) -> Result<Condition> {
        let terms: Vec<_> = value
            .split(|c: char| !c.is_alphanumeric())
            .filter(|t| !t.is_empty())
            .collect();
        if terms.len() > 64 {
            return Err("Use fewer words in this phrase.".into());
        }
        if !negated {
            self.highlights.push(value.clone());
        }
        if terms.is_empty() {
            let literal = self.bind(value);
            let body = format!("f.id IN (SELECT rowid FROM search WHERE instr(body,{literal})>0)");
            return Ok(Condition::filter(if self.contents_only {
                body
            } else {
                format!("(instr(f.path,{literal})>0 OR {body})")
            }));
        }
        let pattern = if exact {
            format!("\"{}\"", value.replace('"', "\"\""))
        } else {
            terms
                .iter()
                .map(|term| format!("\"{term}\"*"))
                .collect::<Vec<_>>()
                .join(" AND ")
        };
        let column = if self.contents_only { "body : " } else { "" };
        let mut condition = Condition::matches(format!("{column}({pattern})"));
        if exact {
            // FTS tokenization folds accents and drops punctuation. Confirm
            // the literal on hits only. SQLite's built-in lower is ASCII.
            let lower = if value.is_ascii() { "lower" } else { "z_lower" };
            let literal = self.bind(value.to_lowercase());
            let body = format!("instr({lower}(search.body),{literal})>0");
            condition.checks.push(if self.contents_only {
                format!(" AND {body}")
            } else {
                format!(" AND (instr({lower}(search.path),{literal})>0 OR {body})")
            });
        }
        Ok(condition)
    }
}

pub fn search(
    c: &Connection,
    input: &str,
    limit: usize,
    contents_only: bool,
) -> Result<Vec<Entry>> {
    let mut query = Query {
        tokens: tokenize(input)?,
        values: vec![],
        highlights: vec![],
        contents_only,
    };
    let filter = query.expression(false)?;
    if !query.tokens.is_empty() {
        return Err("Unexpected closing parenthesis.".into());
    }
    let sql = if let Some(pattern) = filter.pattern() {
        let preview = preview(c, query.highlights.iter().map(String::as_str))?;
        let argument = query.bind(pattern);
        let mut checks = filter.checks.concat();
        for item in filter.filters {
            checks.push_str(" AND ");
            checks.push_str(&item);
        }
        // CROSS JOIN fixes the loop order. Read hits from one FTS cursor,
        // testing each hit's metadata until the requested page is full.
        format!(
            "SELECT f.path,{preview}
            FROM search CROSS JOIN files f ON f.id=search.rowid
            WHERE search MATCH {argument}{checks} LIMIT {limit}"
        )
    } else {
        let predicate = query.membership(filter);
        let body = if query.highlights.is_empty() {
            "''"
        } else {
            "coalesce((SELECT substr(body,1,256) FROM search WHERE rowid=f.id),'')"
        };
        format!(
            "SELECT f.path,{body} FROM files f WHERE {predicate} ORDER BY f.changed DESC,f.path LIMIT {limit}"
        )
    };
    if !input.is_ascii() {
        c.create_scalar_function(
            "z_lower",
            1,
            FunctionFlags::SQLITE_UTF8 | FunctionFlags::SQLITE_DETERMINISTIC,
            |ctx| ctx.get::<String>(0).map(|s| s.to_lowercase()),
        )?;
    }
    let mut stmt = c.prepare(&sql)?;
    let entries = stmt.query_map(params_from_iter(&query.values), |row| {
        Ok(preview_entry(
            row.get(0)?,
            row.get(1)?,
            query.highlights.iter().map(String::as_str),
        ))
    })?;
    Ok(entries.collect::<rusqlite::Result<_>>()?)
}
