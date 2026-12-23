//! Folder search operators. SQL and FTS syntax are generated here, never
//! taken from a note. Every user value crosses SQLite as a bound parameter.
use crate::vault::{Entry, Result};
use rusqlite::{Connection, params_from_iter};
use std::{collections::VecDeque, fmt::Write};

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

struct Query {
    tokens: VecDeque<Token>,
    values: Vec<String>,
    highlights: Vec<String>,
}
impl Query {
    fn bind(&mut self, s: String) -> String {
        self.values.push(s);
        format!("?{}", self.values.len())
    }
    fn expression(&mut self, negated: bool) -> Result<String> {
        let mut sql = self.conjunction(negated)?;
        while self.tokens.front() == Some(&Token::Or) {
            self.tokens.pop_front();
            let rhs = self.conjunction(negated)?;
            write!(sql, " OR {rhs}")?;
        }
        Ok(format!("({sql})"))
    }
    fn conjunction(&mut self, negated: bool) -> Result<String> {
        let mut sql = self.unary(negated)?;
        while !matches!(self.tokens.front(), None | Some(Token::Or | Token::Close)) {
            if self.tokens.front() == Some(&Token::And) {
                self.tokens.pop_front();
            }
            let rhs = self.unary(negated)?;
            write!(sql, " AND {rhs}")?;
        }
        Ok(sql)
    }
    fn unary(&mut self, negated: bool) -> Result<String> {
        match self.tokens.pop_front() {
            Some(Token::Not) => Ok(format!("NOT ({})", self.unary(!negated)?)),
            Some(Token::Open) => {
                let sql = self.expression(negated)?;
                if self.tokens.pop_front() != Some(Token::Close) {
                    return Err("Close the search group.".into());
                }
                Ok(sql)
            }
            Some(Token::Phrase(s)) => self.text(s, true, negated),
            Some(Token::Word(s)) => {
                let lower = s.to_lowercase();
                if let Some(d) = lower.strip_prefix("before:") {
                    let dt = self.bind(date(d)?);
                    return Ok(format!("f.changed < unixepoch({dt}, 'utc') * 1000000000"));
                }
                if let Some(d) = lower.strip_prefix("after:") {
                    // Add a calendar day before converting local midnight to
                    // UTC. A day with a time change is not always 24 hours.
                    let dt = self.bind(date(d)?);
                    return Ok(format!(
                        "f.changed >= unixepoch({dt}, '+1 day', 'utc') * 1000000000"
                    ));
                }
                if let Some(tag) = lower
                    .strip_prefix("tag:")
                    .or_else(|| lower.strip_prefix('#'))
                    && !tag.is_empty()
                {
                    let value = self.bind(tag.trim_start_matches('#').to_owned());
                    return Ok(format!(
                        "f.id IN (SELECT source FROM properties WHERE key='' AND value={value})"
                    ));
                }
                self.text(s, false, negated)
            }
            _ => Err("Expected a word, phrase or filter.".into()),
        }
    }
    fn text(&mut self, value: String, exact: bool, negated: bool) -> Result<String> {
        let terms: Vec<_> = value
            .split(|c: char| !c.is_alphanumeric())
            .filter(|t| !t.is_empty())
            .collect();
        if terms.len() > 64 {
            return Err("Use fewer words in this phrase.".into());
        }
        if terms.is_empty() {
            let literal = self.bind(value);
            return Ok(format!(
                "(instr(f.path,{literal})>0 OR f.id IN (SELECT rowid FROM search WHERE instr(body,{literal})>0))"
            ));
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
        if !negated {
            self.highlights.push(format!("({pattern})"));
        }
        let fts = self.bind(pattern);
        // Quoted ASCII punctuation and whitespace are significant even where
        // unicode61 splits two different strings into the same token sequence.
        let literal_check = if exact && value.is_ascii() {
            let literal = self.bind(value.to_lowercase());
            format!(" AND (instr(lower(path),{literal})>0 OR instr(lower(body),{literal})>0)")
        } else {
            String::new()
        };
        Ok(format!(
            "f.id IN (SELECT rowid FROM search WHERE search MATCH {fts}{literal_check})"
        ))
    }
}

pub fn search(c: &Connection, input: &str, limit: usize) -> Result<Vec<Entry>> {
    let mut query = Query {
        tokens: tokenize(input)?,
        values: vec![],
        highlights: vec![],
    };
    let filter = query.expression(false)?;
    if !query.tokens.is_empty() {
        return Err("Unexpected closing parenthesis.".into());
    }
    let preview = if query.highlights.is_empty() {
        "''".to_owned()
    } else {
        let pattern = query.bind(query.highlights.join(" OR "));
        format!(
            "coalesce((SELECT snippet(search,1,char(1),char(2),' … ',18) FROM search
                WHERE rowid=f.id AND search MATCH {pattern}), '')"
        )
    };
    let sql = format!(
        "SELECT f.path, {preview} FROM files f WHERE {filter}
        ORDER BY f.changed DESC, f.path LIMIT {limit}"
    );
    let mut stmt = c.prepare(&sql)?;
    let entries = stmt.query_map(params_from_iter(&query.values), |row| {
        let marked: String = row.get(1)?;
        let target = marked
            .split_once('\u{1}')
            .and_then(|(_, s)| s.split_once('\u{2}'))
            .map(|(s, _)| s.to_owned())
            .unwrap_or_default();
        Ok(Entry {
            path: row.get(0)?,
            snippet: marked
                .replace(['\u{1}', '\u{2}'], "")
                .replace(['\r', '\n'], " "),
            target,
            ..Default::default()
        })
    })?;
    Ok(entries.collect::<rusqlite::Result<_>>()?)
}
