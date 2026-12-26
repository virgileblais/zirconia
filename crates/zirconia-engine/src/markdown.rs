//! Parse Markdown once and expose source ranges to TextKit. All offsets crossing
//! the native boundary count UTF-16 code units, and all ends are exclusive.
use pulldown_cmark::{CodeBlockKind, Event, HeadingLevel, LinkType, Options, Parser, Tag, TagEnd};
use regex::Regex;
use serde::Serialize;
use std::ops::Range;
use std::sync::LazyLock;

#[derive(Debug, Default, Serialize)]
pub struct Document {
    pub title: Option<String>,
    pub spans: Vec<Span>,
    pub blocks: Vec<Block>,
    pub headings: Vec<Heading>,
    pub links: Vec<Link>,
    pub fields: Vec<Field>,
}

/// Only a document-level heading can name a note. Consume the rendered text
/// events so links, emphasis, escapes and inline code contribute their labels.
#[derive(Default)]
struct FirstHeading {
    depth: usize,
    text: Option<String>,
    active: bool,
}

impl FirstHeading {
    fn push(&mut self, event: &Event<'_>) {
        if self.text.is_some() && !self.active {
            return;
        }
        match event {
            Event::Start(tag) => {
                if self.depth == 0
                    && matches!(
                        tag,
                        Tag::Heading {
                            level: HeadingLevel::H1,
                            ..
                        }
                    )
                {
                    self.active = true;
                    self.text = Some(String::new());
                }
                self.depth += 1;
            }
            Event::End(tag) => {
                self.depth = self.depth.saturating_sub(1);
                if matches!(tag, TagEnd::Heading(_)) {
                    self.active = false;
                }
            }
            Event::Text(s) | Event::Code(s) if self.active => {
                if let Some(text) = self.text.as_mut() {
                    text.push_str(s);
                }
            }
            Event::SoftBreak | Event::HardBreak if self.active => {
                if let Some(text) = self.text.as_mut() {
                    text.push(' ');
                }
            }
            _ => {}
        }
    }
    fn finish(self) -> Option<String> {
        let mut text = self.text?;
        if text.contains("==") {
            static MARK: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"==(.+?)==").unwrap());
            text = MARK
                .replace_all(&text, |cap: &regex::Captures| {
                    MARK_COLOR.replace(&cap[1], "").into_owned()
                })
                .into_owned();
        }
        Some(text.trim().to_string()).filter(|s| !s.is_empty())
    }
}

/// Raw mode can use just the title without allocating the full span map.
pub fn note_title(text: &str) -> Option<String> {
    let mut heading = FirstHeading::default();
    for (event, _) in events(text) {
        heading.push(&event);
        if heading.text.is_some() && !heading.active {
            break;
        }
    }
    heading.finish()
}

#[derive(Debug, Serialize)]
pub struct Span {
    pub start: usize,
    pub end: usize,
    pub kind: &'static str,
    pub arg: String,
}

#[derive(Debug, Serialize, Default)]
pub struct Block {
    pub start: usize,
    pub end: usize,
    pub kind: &'static str,
    pub target: String,
    pub label: String,
    pub icon: String,
    pub color: String,
    pub width: usize,
    pub height: usize,
}

#[derive(Debug, Serialize)]
pub struct Heading {
    pub start: usize,
    pub body: usize,
    pub end: usize,
    pub level: usize,
    pub title: String,
}

#[derive(Debug, Serialize)]
pub struct Link {
    pub start: usize,
    pub end: usize,
    pub target: String,
    pub label: String,
    pub embed: bool,
}

#[derive(Debug, Serialize)]
pub struct Field {
    pub complex: bool,
    pub key: String,
    pub value: String,
    pub start: usize,
    pub end: usize,
}

fn options() -> Options {
    Options::ENABLE_TABLES
        | Options::ENABLE_STRIKETHROUGH
        | Options::ENABLE_TASKLISTS
        | Options::ENABLE_SUBSCRIPT
        | Options::ENABLE_SUPERSCRIPT
        | Options::ENABLE_WIKILINKS
}

// pulldown-cmark recognizes YAML fences anywhere, including two ordinary
// horizontal rules around an entire section. Only the document prefix may
// contain metadata. Keep the rest in one parse for reference links and lists.
fn frontmatter_end(text: &str) -> Option<usize> {
    if !text.starts_with("---") {
        return None;
    }
    let mut lines = text.split_inclusive('\n');
    let first = lines.next()?;
    if first.trim_end() != "---" {
        return None;
    }
    let mut end = first.len();
    let mut property = false;
    for line in lines {
        end += line.len();
        let line = line.trim_end();
        if matches!(line, "---" | "...") {
            return property.then_some(end);
        }
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        if property && (line.starts_with([' ', '\t']) || line.starts_with("- ")) {
            continue;
        }
        // A colon in a URL or a time, or an equals sign in prose, cannot
        // turn an entire section between rules into invisible metadata.
        let mapping = line.split_once(':').is_some_and(|(key, value)| {
            !key.trim().is_empty()
                && !key.starts_with([' ', '\t', '-'])
                && (value.is_empty() || value.starts_with(char::is_whitespace))
        });
        // Existing notebooks also use assignment-style metadata (key=value).
        let assignment = line.split_once('=').is_some_and(|(key, value)| {
            !key.trim().is_empty()
                && !value.trim().is_empty()
                && key
                    .trim()
                    .chars()
                    .all(|c| c.is_alphanumeric() || matches!(c, '-' | '_' | '.'))
        });
        if !mapping && !assignment {
            return None;
        }
        property = true;
    }
    None
}

fn events(text: &str) -> impl Iterator<Item = (Event<'_>, Range<usize>)> {
    let offset = frontmatter_end(text).unwrap_or_default();
    let metadata = (offset > 0).then(|| {
        let kind = pulldown_cmark::MetadataBlockKind::YamlStyle;
        [
            (Event::Start(Tag::MetadataBlock(kind)), 0..offset),
            (Event::End(TagEnd::MetadataBlock(kind)), 0..offset),
        ]
    });
    let body = Parser::new_ext(&text[offset..], options())
        .into_offset_iter()
        .map(move |(event, range)| (event, range.start + offset..range.end + offset));
    metadata.into_iter().flatten().chain(body)
}

struct Positions(Vec<usize>);
impl Positions {
    fn new(s: &str) -> Self {
        if s.is_ascii() {
            return Self(Vec::new());
        }
        let mut offsets = vec![0; s.len() + 1];
        let mut utf16 = 0;
        for (i, c) in s.char_indices() {
            offsets[i] = utf16;
            utf16 += c.len_utf16();
        }
        offsets[s.len()] = utf16;
        Self(offsets)
    }
    fn at(&self, index: usize) -> usize {
        if self.0.is_empty() {
            index
        } else {
            self.0[index]
        }
    }
}

static SCRIPT: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\^([^\^\s]+)\^|~([^~\s]+)~").unwrap());
static MARK_COLOR: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^(yellow|blue|green|pink|purple|orange|#[0-9A-Fa-f]{6}):").unwrap()
});
static TAG: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?:^|\s)(#[\pL_][\pL\pN_/-]*)").unwrap());
static ID: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?m)(?:^|[ \t])(\^[\w-]+)[ \t]*\r?$").unwrap());
static CALLOUT: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^>\s*\[!([^\]|\n]+)(?:\|([^\]|\n]*))?(?:\|([^\]\n]*))?\]\s*(.*)$").unwrap()
});
static SIZE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?:^|\|)(\d{1,4})(?:x(\d{1,4}))?$").unwrap());

fn split_link<'a>(raw: &'a str, target: &'a str, ty: LinkType) -> (&'a str, &'a str, usize, usize) {
    let bang = usize::from(raw.starts_with('!'));
    if matches!(ty, LinkType::WikiLink { .. })
        && raw[bang..].starts_with("[[")
        && raw.ends_with("]]")
    {
        let inside = &raw[bang + 2..raw.len() - 2];
        let (dest, alias) = inside.split_once('|').unwrap_or((inside, ""));
        let label = if alias.is_empty() {
            dest.split_once("#^")
                .filter(|(file, id)| !file.is_empty() && !id.is_empty())
                .map_or(dest, |(file, _)| file)
        } else {
            alias
        };
        let before = bang + 2 + if alias.is_empty() { 0 } else { dest.len() + 1 };
        (dest.trim(), label, before, before + label.len())
    } else if raw.starts_with('<') && raw.ends_with('>') {
        (target, &raw[1..raw.len() - 1], 1, raw.len() - 1)
    } else if let Some(i) = raw
        .rfind("](")
        .or_else(|| raw.rfind("]["))
        .or_else(|| raw.rfind(']'))
        && i > bang
    {
        (target, &raw[bang + 1..i], bang + 1, i)
    } else {
        (target, raw, 0, raw.len())
    }
}

fn dest<'a>(url: &'a str, ty: LinkType, raw: &'a str) -> String {
    let path = split_link(raw, url, ty).0;
    if ty == LinkType::Email && !path.starts_with("mailto:") {
        return format!("mailto:{path}");
    }
    path.to_owned()
}

/// Build search metadata without the full span or UTF-16 map used by the
/// editor. An empty key denotes a tag, either inline or in front matter.
#[derive(Default)]
pub struct Catalog {
    pub links: Vec<String>,
    pub properties: Vec<(String, String)>,
}

pub fn catalog(text: &str) -> Catalog {
    let mut result = Catalog::default();
    let tagged = text.contains('#') && TAG.is_match(text);
    if !text.contains('[') && !tagged && !text.starts_with("---") {
        return result;
    }
    let mut skip_until = 0;
    for (event, r) in events(text) {
        if r.start < skip_until {
            continue;
        }
        match event {
            Event::Start(Tag::MetadataBlock(_)) if r.start == 0 => {
                skip_until = r.end;
                let metadata = &text[r];
                let mut doc = Document::default();
                read_fields(metadata, 0, &Positions::new(metadata), &mut doc);
                for field in doc.fields {
                    let key = field.key.to_lowercase();
                    if key == "tags" || key == "tag" {
                        for item in field.value.trim_matches(['[', ']']).split(',') {
                            let value = item
                                .trim()
                                .trim_matches(['\'', '"'])
                                .trim_start_matches('#');
                            if !value.is_empty() {
                                result.properties.push((String::new(), value.to_string()));
                            }
                        }
                    }
                    let value = field.value.trim_matches(['\'', '"']).to_string();
                    result.properties.push((key, value));
                }
            }
            Event::Start(Tag::CodeBlock(_)) => skip_until = r.end,
            Event::Start(
                Tag::Link {
                    dest_url,
                    link_type,
                    ..
                }
                | Tag::Image {
                    dest_url,
                    link_type,
                    ..
                },
            ) => {
                result
                    .links
                    .push(dest(&dest_url, link_type, &text[r.clone()]));
                skip_until = r.end;
            }
            Event::Text(_) if tagged => {
                for found in TAG.captures_iter(&text[r.clone()]) {
                    let tag = found.get(1).unwrap();
                    let start = r.start + tag.start();
                    if start == 0
                        || text[..start]
                            .chars()
                            .next_back()
                            .is_some_and(char::is_whitespace)
                    {
                        result
                            .properties
                            .push((String::new(), tag.as_str()[1..].to_string()));
                    }
                }
            }
            _ => (),
        }
    }
    result
}

fn read_fields(source: &str, from: usize, offsets: &Positions, doc: &mut Document) {
    let mut i = from;
    for line in source.split_inclusive('\n') {
        let trimmed = line.trim_end_matches(['\r', '\n']);
        if !line.starts_with([' ', '\t', '#', '-'])
            && let Some((name, value)) = trimmed.split_once(':')
            && !name.trim().is_empty()
        {
            doc.fields.push(Field {
                complex: false,
                key: name.trim().to_owned(),
                value: value.trim().to_owned(),
                start: offsets.at(i),
                end: offsets.at(i + trimmed.len()),
            });
        } else if !trimmed.trim().is_empty()
            && (line.starts_with([' ', '\t']) || line.starts_with("- "))
            && !line.trim_start().starts_with('#')
            && let Some(field) = doc.fields.last_mut()
        {
            field.complex = true;
            if let Some(part) = line.trim_start().strip_prefix("- ") {
                if !field.value.is_empty() {
                    field.value.push_str(", ");
                }
                field.value.push_str(part.trim());
            }
            field.end = offsets.at(i + trimmed.len());
        }
        i += line.len();
    }
}

fn callout(raw: &str) -> Option<Block> {
    let mut lines = raw.lines();
    let header = CALLOUT.captures(lines.next()?)?;
    let name = header.get(1)?.as_str().trim();
    let (default_icon, default_color) = match name.to_ascii_lowercase().as_str() {
        "warning" | "caution" => ("exclamationmark.triangle.fill", "orange"),
        "danger" | "error" => ("exclamationmark.octagon.fill", "red"),
        "tip" | "idea" => ("lightbulb.fill", "crystal"),
        "success" | "done" => ("checkmark.circle.fill", "green"),
        "question" => ("questionmark.circle.fill", "pink"),
        _ => ("info.circle.fill", "crystal"),
    };
    let attr = |i, default: &str| {
        header
            .get(i)
            .map(|m| m.as_str().trim())
            .filter(|x| !x.is_empty())
            .unwrap_or(default)
            .to_owned()
    };
    let body = lines
        .map(|l| l.trim_start().strip_prefix('>').unwrap_or(l).trim_start())
        .collect::<Vec<_>>()
        .join("\n");
    Some(Block {
        kind: "callout",
        label: attr(4, name),
        icon: attr(2, default_icon),
        color: attr(3, default_color),
        target: body,
        ..Default::default()
    })
}

fn trimmed_end(text: &str, r: &Range<usize>) -> usize {
    r.start + text[r.clone()].trim_end_matches(['\r', '\n']).len()
}

// Keep the two inline styles portable to other Markdown readers. Only
// recognize a single literal declaration, never interpret arbitrary HTML/CSS.
fn text_style(tag: &str) -> Option<(&'static str, &str)> {
    fn unquote(s: &str) -> Option<&str> {
        let q = s.chars().next().filter(|c| matches!(c, '"' | '\''))?;
        s.strip_prefix(q)?.strip_suffix(q)
    }
    let attr = tag.strip_prefix("<span")?.strip_suffix('>')?.trim();
    let css = unquote(
        attr.strip_prefix("style")?
            .trim_start()
            .strip_prefix('=')?
            .trim(),
    )?;
    let (name, value) = css.trim().trim_end_matches(';').split_once(':')?;
    let value = value.trim();
    match name.trim() {
        "color"
            if value.len() == 7
                && value.starts_with('#')
                && value[1..].bytes().all(|b| b.is_ascii_hexdigit()) =>
        {
            Some(("textColor", value))
        }
        "font-family" => {
            let face = unquote(value).unwrap_or(value).trim();
            (!face.is_empty()
                && face.len() <= 256
                && !face.contains([';', '<', '>', '"', '\\', '\n', '\r', '{', '}']))
            .then_some(("font", face))
        }
        _ => None,
    }
}

fn coverage(mut ranges: Vec<Range<usize>>) -> impl Fn(usize) -> bool {
    ranges.sort_unstable_by_key(|r| r.start);
    // Closing a nested span must not end the surrounding exclusion.
    let mut covered_end = 0;
    for range in &mut ranges {
        covered_end = covered_end.max(range.end);
        range.end = covered_end;
    }
    move |start| {
        let i = ranges.partition_point(|r| r.start <= start);
        i > 0 && start < ranges[i - 1].end
    }
}

pub fn parse(text: &str) -> Document {
    let pos = Positions::new(text);
    let mut doc = Document::default();
    let mut spans = Vec::new();
    let mut span = |kind, start, end, arg: &str| {
        if end > start {
            spans.push(Span {
                kind,
                start: pos.at(start),
                end: pos.at(end),
                arg: arg.to_owned(),
            });
        }
    };
    let mut excluded: Vec<Range<usize>> = vec![];
    let mut struck = Vec::new();
    let mut sections: Vec<usize> = vec![];
    let mut list_depth = 0;
    let mut open_spans = Vec::new();
    let mut underlines = Vec::new();
    let mut styles = Vec::new();
    let mut emphasis = Vec::new();
    let mut heading = FirstHeading::default();
    for (event, range) in events(text) {
        heading.push(&event);
        let a = range.start;
        let b = trimmed_end(text, &range);
        let raw = &text[a..b];
        let block = |kind, end| Block {
            kind,
            start: pos.at(a),
            end: pos.at(end),
            ..Default::default()
        };
        match event {
            Event::InlineHtml(_) if raw.eq_ignore_ascii_case("<u>") => {
                underlines.push((a, b));
                excluded.push(range);
            }
            Event::InlineHtml(_) if raw.eq_ignore_ascii_case("</u>") => {
                if let Some((start, body)) = underlines.pop()
                    && body < a
                {
                    styles.push((start, body, a, b, "underline", ""));
                }
                excluded.push(range);
            }
            Event::InlineHtml(_) if raw.starts_with("<span ") || raw == "<span>" => {
                // Even an unstyled span must consume its own closing tag.
                open_spans.push((a, b, text_style(raw)));
                excluded.push(range);
            }
            Event::InlineHtml(_) if raw == "</span>" => {
                if let Some((start, body, Some((kind, value)))) = open_spans.pop()
                    && body < a
                {
                    styles.push((start, body, a, b, kind, value));
                }
            }
            Event::Start(Tag::List(_)) => list_depth += 1,
            Event::End(TagEnd::List(_)) => list_depth -= 1,
            Event::Start(Tag::MetadataBlock(_)) if a == 0 => {
                let end = range.end;
                read_fields(&text[a..end], a, &pos, &mut doc);
                doc.blocks.push(block("meta", end));
                excluded.push(range);
            }
            Event::Start(Tag::Heading { level, .. }) => {
                let n = level as usize;
                let (prefix, title) = if let Some((body, underline)) = raw.rsplit_once('\n') {
                    // While editing a list, an empty child looks like a
                    // one-dash Setext underline to CommonMark. Keep its
                    // marker and parent stable through the first keystroke.
                    if list_depth > 0 && underline.trim() == "-" {
                        let marker = b - underline.trim_start().len();
                        span("bullet", marker, marker + 1, "");
                        continue;
                    }
                    // A Setext heading can span multiple lines. Only hide
                    // its underline, which may itself be exactly "==".
                    excluded.push(a + body.len()..b);
                    (0, body.trim_end_matches('\r'))
                } else {
                    let body = raw.trim_start_matches('#').trim_start();
                    let prefix = raw.len() - body.len();
                    let end = body.trim_end();
                    let trimmed = end.trim_end_matches('#');
                    // Preserve a literal final hash in headings like "C#".
                    let title = if trimmed.len() < end.len()
                        && (trimmed.is_empty() || trimmed.ends_with([' ', '\t']))
                    {
                        trimmed.trim_end()
                    } else {
                        end
                    };
                    (prefix, title)
                };
                span("heading", a, b, &n.to_string());
                span("hide", a, a + prefix, "");
                span("hide", a + prefix + title.len(), b, "");
                while let Some(&idx) = sections.last()
                    && doc.headings[idx].level >= n
                {
                    doc.headings[idx].end = pos.at(a);
                    sections.pop();
                }
                sections.push(doc.headings.len());
                doc.headings.push(Heading {
                    start: pos.at(a),
                    body: pos.at(range.end),
                    end: pos.at(text.len()),
                    level: n,
                    title: title.trim().to_owned(),
                });
            }
            Event::Start(Tag::CodeBlock(kind)) => {
                // Leave an unfinished fence editable while the user types.
                // A complete diagram is one source-mapped native block.
                if let CodeBlockKind::Fenced(ref info) = kind
                    && info
                        .split_whitespace()
                        .next()
                        .is_some_and(|s| s.eq_ignore_ascii_case("mermaid"))
                    && let (Some(first), Some(last)) = (raw.find('\n'), raw.rfind('\n'))
                {
                    let marker = raw.as_bytes()[0];
                    let opening = raw.bytes().take_while(|&ch| ch == marker).count();
                    let closing = raw[last + 1..].trim();
                    if opening >= 3
                        && closing.len() >= opening
                        && closing.bytes().all(|ch| ch == marker)
                    {
                        let mut diagram = block("mermaid", b);
                        diagram.target = raw[first + 1..last.max(first + 1)]
                            .trim_end_matches('\r')
                            .to_owned();
                        doc.blocks.push(diagram);
                        span("codeblock", a, b, "mermaid");
                        excluded.push(range);
                        continue;
                    }
                }
                let lang = match kind {
                    CodeBlockKind::Fenced(lang) => {
                        if let Some(first) = raw.find('\n') {
                            span("hide", a, a + first + 1, "");
                            if let Some(last) = raw.rfind('\n')
                                && last > first
                                && raw[last + 1..]
                                    .trim_start()
                                    .starts_with(if raw.starts_with('~') { "~~~" } else { "```" })
                            {
                                span("hide", a + last, b, "");
                            }
                        }
                        lang.to_string()
                    }
                    _ => String::new(),
                };
                span("codeblock", a, b, &lang);
                excluded.push(range);
            }
            Event::Start(Tag::Table(_)) => {
                let mut end = b;
                for line in text[range.end..].split_inclusive('\n') {
                    let line = line.trim_end_matches(['\r', '\n']);
                    if line != crate::sheet::ROW_HEADERS
                        && !(line.starts_with("<!-- zirconia:format ") && line.ends_with("-->"))
                    {
                        break;
                    }
                    let next = text[end..].trim_start_matches(['\r', '\n']);
                    end = text.len() - next.len() + line.len();
                }
                doc.blocks.push(block("table", end));
                excluded.push(a..end);
            }
            Event::Start(Tag::BlockQuote(_)) => {
                if let Some(mut callout) = callout(raw) {
                    callout.start = pos.at(a);
                    callout.end = pos.at(b);
                    doc.blocks.push(callout);
                } else {
                    span("quote", a, b, "");
                    let mut offset = a;
                    for line in raw.split_inclusive('\n') {
                        if line.starts_with('>') {
                            span(
                                "hide",
                                offset,
                                offset + if line.starts_with("> ") { 2 } else { 1 },
                                "",
                            );
                        }
                        offset += line.len();
                    }
                }
            }
            Event::Start(Tag::Item) => {
                // A tab can straddle the indentation consumed by the parent list.
                // In that case the item range begins before the actual marker.
                let item = raw.trim_start();
                if matches!(item.as_bytes(), [b'-' | b'+' | b'*', b' ' | b'\t', ..])
                    && !matches!(
                        &item.as_bytes()[2..],
                        [b'[', b' ' | b'x' | b'X', b']', b' ' | b'\t', ..]
                    )
                {
                    let marker = b - item.len();
                    span("bullet", marker, marker + 1, "");
                }
            }
            Event::TaskListMarker(done) => {
                let start = if a >= 2
                    && matches!(
                        &text.as_bytes()[a - 2..a],
                        [b'-' | b'+' | b'*', b' ' | b'\t']
                    ) {
                    a - 2
                } else {
                    a
                };
                span("task", start, b, if done { "1" } else { "0" });
                if done {
                    span(
                        "checked",
                        b,
                        b + text[b..].find('\n').unwrap_or(text.len() - b),
                        "",
                    );
                }
            }
            Event::Start(
                tag @ (Tag::Strong
                | Tag::Emphasis
                | Tag::Strikethrough
                | Tag::Subscript
                | Tag::Superscript),
            ) => {
                let (style, size) = match tag {
                    Tag::Strong => ("bold", 2),
                    Tag::Emphasis => ("italic", 1),
                    Tag::Strikethrough => ("strike", 2),
                    Tag::Subscript => ("sub", 1),
                    _ => ("sup", 1),
                };
                if b >= a + 2 * size {
                    emphasis.push((style, a, b, size));
                    if style == "strike" {
                        struck.push(range);
                    } else if matches!(style, "sub" | "sup") {
                        excluded.push(range);
                    }
                }
            }
            Event::Code(_) => {
                let size = raw.bytes().take_while(|&c| c == b'`').count();
                span("code", a, b, "");
                span("hide", a, a + size, "");
                span("hide", b - size, b, "");
                excluded.push(range);
            }
            Event::Start(tag @ (Tag::Link { .. } | Tag::Image { .. })) => {
                let embed = matches!(tag, Tag::Image { .. });
                let (Tag::Link {
                    dest_url,
                    link_type,
                    ..
                }
                | Tag::Image {
                    dest_url,
                    link_type,
                    ..
                }) = tag
                else {
                    unreachable!()
                };
                let target = dest(&dest_url, link_type, raw);
                let (_, label, left, right) = split_link(raw, &dest_url, link_type);
                if embed
                    && text[..a]
                        .chars()
                        .rev()
                        .take_while(|&c| c != '\n')
                        .all(char::is_whitespace)
                    && text[b..]
                        .chars()
                        .take_while(|&c| c != '\n')
                        .all(char::is_whitespace)
                {
                    let size = SIZE.captures(label);
                    let dim = |i| {
                        size.as_ref()
                            .and_then(|c| c.get(i))
                            .and_then(|m| m.as_str().parse().ok())
                            .unwrap_or(0)
                    };
                    doc.blocks.push(Block {
                        target: target.clone(),
                        label: label.to_string(),
                        width: dim(1),
                        height: dim(2),
                        ..block("embed", b)
                    });
                }
                span("link", a, b, &target);
                span("hide", a, a + left, "");
                span("hide", a + right, b, "");
                doc.links.push(Link {
                    start: pos.at(a),
                    end: pos.at(b),
                    target,
                    label: label.to_string(),
                    embed,
                });
            }
            Event::Rule => span("rule", a, b, ""),
            _ => (),
        }
    }
    // A highlight can be nested inside a strike. Continue to skip
    // calculations, script notation and tags in struck text.
    let excluded = coverage(excluded);
    let struck = coverage(struck);
    let allowed = |start| !excluded(start) && !struck(start);
    let arithmetic = crate::math::annotate(text, allowed, &mut span);
    let operator = |i| {
        let n = arithmetic.partition_point(|r| r.start <= i);
        n > 0 && arithmetic[n - 1].contains(&i)
    };
    // CommonMark can pair multiplication signs on entirely different lines.
    // Resolve the math first so neither operator disappears in Live view.
    for (style, a, b, size) in emphasis {
        if !operator(a) && !operator(b - size) {
            span(style, a, b, "");
            span("hide", a, a + size, "");
            span("hide", b - size, b, "");
        }
    }
    // Allow chemical and mathematical notation inside words, e.g. H~2~O.
    for found in SCRIPT.find_iter(text) {
        let (a, b) = (found.start(), found.end());
        let delimiter = text.as_bytes()[a];
        if !allowed(a)
            || operator(a)
            || operator(b - 1)
            || (a > 0 && [delimiter, b'\\'].contains(&text.as_bytes()[a - 1]))
            || text.as_bytes().get(b) == Some(&delimiter)
        {
            continue;
        }
        span(if delimiter == b'~' { "sub" } else { "sup" }, a, b, "");
        span("hide", a, a + 1, "");
        span("hide", b - 1, b, "");
    }
    // Pair delimiters across hard and soft line breaks. Ignore equals signs in
    // literal spans, escaped markers, and Setext heading underlines.
    let mut opening = None;
    for (i, _) in text.match_indices("==") {
        if excluded(i)
            || (i > 0 && matches!(text.as_bytes()[i - 1], b'=' | b'\\'))
            || text.as_bytes().get(i + 2) == Some(&b'=')
        {
            continue;
        }
        let Some(start) = opening.take() else {
            opening = Some(i);
            continue;
        };
        let inside = &text[start + 2..i];
        let color = MARK_COLOR.captures(inside);
        let (name, prefix) = color
            .as_ref()
            .map_or(("yellow", 0), |c| (&c[1], c[0].len()));
        if prefix < inside.len() {
            span("highlight", start, i + 2, name);
            span("hide", start, start + 2 + prefix, "");
            span("hide", i, i + 2, "");
        }
    }
    for pattern in [&*TAG, &*ID] {
        for m in pattern.captures_iter(text) {
            let found = m.get(1).unwrap();
            if allowed(found.start()) {
                span(
                    if found.as_str().starts_with('#') {
                        "tag"
                    } else {
                        "blockID"
                    },
                    found.start(),
                    found.end(),
                    found.as_str(),
                );
            }
        }
    }
    // Apply outer styles first so a local override wins inside a styled run.
    styles.sort_unstable_by_key(|s| s.0);
    for (a, body, close, b, kind, value) in styles {
        span(kind, a, b, value);
        span("hide", a, body, "");
        span("hide", close, b, "");
    }
    doc.spans = spans;
    doc.title = heading.finish();
    doc
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn inline_underline_keeps_offsets_and_ignores_literals() {
        let doc = parse("🪴 <u>**one**</u> and <U>two</U> \x60<u>literal</u>\x60 <u>unfinished");
        let marks: Vec<_> = doc.spans.iter().filter(|s| s.kind == "underline").collect();
        assert_eq!(marks.len(), 2);
        assert_eq!((marks[0].start, marks[0].end), (3, 17));
        assert!(doc.spans.iter().any(|s| s.kind == "bold"));
    }
    #[test]
    fn inline_text_styles_are_balanced_and_portable() {
        let s = "# <span style=\"color:#18ADf0\"><span style=\"font-family:'Avenir Next'\">**💎 Stone**</span></span>\n";
        let doc = parse(s);
        assert_eq!(doc.title.as_deref(), Some("💎 Stone"));
        let styles: Vec<_> = doc
            .spans
            .iter()
            .filter(|s| matches!(s.kind, "textColor" | "font"))
            .collect();
        assert_eq!(styles.len(), 2);
        assert_eq!(styles[0].arg, "#18ADf0");
        assert_eq!(styles[1].arg, "Avenir Next");
        assert!(styles[0].start < styles[1].start && styles[0].end > styles[1].end);
        assert_eq!(styles[0].end, s.trim_end().encode_utf16().count());
        assert!(doc.spans.iter().any(|s| s.kind == "bold"));
        for raw in [
            "<span style=\"color:#bad\">x</span>",
            "<span style=\"color:#fff000;display:none\">x</span>",
            "<span style=\"font-family:Georgia\">unclosed",
            "<span style=\"font-family:Georgia\"><span>one</span>",
            "    <span style=\"font-family:Georgia\">code</span>",
            "~~~\n<span style=\"font-family:Georgia\">code</span>\n~~~",
        ] {
            assert!(
                !parse(raw)
                    .spans
                    .iter()
                    .any(|s| matches!(s.kind, "textColor" | "font")),
                "{raw}"
            );
        }
    }
    #[test]
    fn horizontal_rules_inside_a_note_never_hide_markdown() {
        for prefix in [
            "",
            "---\nemoji: 🪨\n---\n",
            "---\r\nstatus: Open\r\n...\r\n",
        ] {
            let note =
                format!("{prefix}Intro\n\n---\n# Section\n- **Item** [[Note]] #blue\n\n---\nEnd");
            let doc = parse(&note);
            assert_eq!(note_title(&note).as_deref(), Some("Section"));
            assert_eq!(doc.title.as_deref(), Some("Section"));
            assert_eq!(doc.fields.len(), usize::from(!prefix.is_empty()));
            assert_eq!(doc.spans.iter().filter(|s| s.kind == "rule").count(), 2);
            assert!(doc.spans.iter().any(|s| s.kind == "bold"));
            assert_eq!(
                doc.headings[0].start,
                note[..note.find("# Section").unwrap()]
                    .encode_utf16()
                    .count()
            );
            let index = catalog(&note);
            assert_eq!(index.links, ["Note"]);
            assert!(
                index
                    .properties
                    .contains(&(String::new(), "blue".to_owned()))
            );
        }
        assert_eq!(parse("---\n## Section\n\n---\n").headings.len(), 1);
        for section in [
            "https://example.org/wiki?a=b",
            "# Calendar\n\nMeet at 12:30.",
            "Paragraph\n\nNote: text",
            "Important: read this\n\n- **One**\n- **Two**\n\nEnd",
        ] {
            let source = format!("---\n{section}\n\n---\n");
            let doc = parse(&source);
            assert!(!doc.blocks.iter().any(|b| b.kind == "meta"), "{section}");
            assert!(catalog(&source).properties.is_empty());
            assert_eq!(doc.spans.iter().filter(|s| s.kind == "rule").count(), 2);
        }
        let metadata = "---\n# comment\nname: Démo\ntags:\n- alpha\n- beta\n---\n# Title";
        assert_eq!(parse(metadata).fields.len(), 2);
        assert_eq!(note_title(metadata).as_deref(), Some("Title"));
    }
    #[test]
    fn note_name_uses_the_first_document_heading() {
        for (text, expected) in [
            (
                "---\ntitle: Other\n---\n> # Quote\n\n- # List\n\n~~~\n# Code\n~~~\n## Sub\n# **Bright** [light](a.md) &amp; `ice` ###\n# Last",
                Some("Bright light & ice"),
            ),
            ("Rose ==pink:quartz==\n============\n", Some("Rose quartz")),
            ("# C#\n", Some("C#")),
            ("#\n# Second\n", None),
            ("## Subtitle\n", None),
        ] {
            assert_eq!(parse(text).title.as_deref(), expected, "{text:?}");
            assert_eq!(note_title(text).as_deref(), expected, "{text:?}");
        }
    }
    #[test]
    fn structural_ranges_and_emoji() {
        let s = "---\ntags: [light, art]\n---\n# 💎 Optics\n\n*Hello* H~2~O and x^2^, ==pink:test==\n\n## Notes\n- [ ] Research [[Light scattering#Blue|color]]\n\n# End\n";
        let d = parse(s);
        assert_eq!(d.headings.len(), 3);
        assert_eq!(d.headings[0].end, d.headings[2].start);
        assert_eq!(d.fields[0].value, "[light, art]");
        assert_eq!(d.links[0].target, "Light scattering#Blue");
        assert_eq!(d.links[0].label, "color");
        assert_eq!(
            d.links[0].start,
            s[..s.find("[[").unwrap()].encode_utf16().count()
        );
        for kind in ["task", "sub", "sup", "italic", "highlight"] {
            assert!(d.spans.iter().any(|s| s.kind == kind), "{kind}: {d:?}");
        }
    }
    #[test]
    fn media_and_code() {
        let s = "![Photo|480x220](View.png)\n\n![[Field notes.m4a#t=31,47|510]]\n\n`[[hidden]] ==skip==`\n\n> [!tip|sun.max|#aceace] Tip of the day\n> Look here.\n";
        let d = parse(s);
        assert_eq!(d.blocks.len(), 3, "{d:?}");
        assert_eq!(d.blocks[0].height, 220);
        assert_eq!(d.blocks[1].width, 510);
        assert_eq!(d.blocks[2].icon, "sun.max");
        assert_eq!(d.blocks[2].target, "Look here.");
        assert!(!d.spans.iter().any(|s| s.kind == "highlight"));
        assert_eq!(catalog(s).links, ["View.png", "Field notes.m4a#t=31,47"]);
    }
    #[test]
    fn markup_ranges_are_scalar_boundaries() {
        for text in [
            "~é~ **🎸** ~~💎~~ ~~ab~~ ~sub~ ^sup^ H~2~O",
            "# Équation\n\nH~2~O and x^2^ ==blue:🎨== [🔗](file.pdf)",
            "~~~rs\nlet p = true;\n~~~",
            "最初の段落\n\n![[🎥.mov#t=1:02,1:15|480x200]]",
        ] {
            let doc = parse(text);
            let chars = text.encode_utf16().collect::<Vec<_>>();
            for span in doc.spans {
                assert!(span.end > span.start, "{span:?}");
                assert!(String::from_utf16(&chars[span.start..span.end]).is_ok());
            }
        }
        let d = parse("~下~ and ~~上~~");
        assert_eq!(d.spans.iter().filter(|s| s.kind == "sub").count(), 1);
        assert_eq!(d.spans.iter().filter(|s| s.kind == "strike").count(), 1);
    }
    #[test]
    fn nested_list_markers_keep_their_indentation() {
        let input = "- Root\n  - Child\n    + Grandchild\n\t\t* Deep\n  - [x] Done\n- Second\n\t- Tab\n\t\t- Another\n\n```txt\n  - literal\n```\n";
        let doc = parse(input);
        let markers: Vec<_> = doc
            .spans
            .iter()
            .filter(|s| s.kind == "bullet")
            .map(|s| s.start)
            .collect();
        let expected = [
            "- Root",
            "- Child",
            "+ Grandchild",
            "* Deep",
            "- Second",
            "- Tab",
            "- Another",
        ]
        .map(|label| input.find(label).unwrap());
        assert_eq!(markers, expected);
        assert_eq!(doc.spans.iter().filter(|s| s.kind == "task").count(), 1);
    }

    #[test]
    fn empty_nested_bullet_does_not_turn_its_parent_into_a_heading() {
        for line in [
            "- First level\n\t-",
            "- Item\n  - ",
            "1. Parent\n   - \n",
            "- 💎\n  - Child\n    - \n  - Next",
        ] {
            let doc = parse(line);
            assert!(doc.headings.is_empty(), "{line:?} {doc:?}");
            let markers: Vec<_> = doc
                .spans
                .iter()
                .filter(|s| s.kind == "bullet")
                .map(|s| s.start)
                .collect();
            let expected: Vec<_> = line
                .match_indices('-')
                .map(|(i, _)| line[..i].encode_utf16().count())
                .collect();
            assert_eq!(markers, expected, "{line:?}");
        }
        for line in ["Title\n-\n", "- Title\n  ---\n"] {
            assert_eq!(parse(line).headings.len(), 1, "{line:?}");
        }
    }

    #[test]
    fn heading_delimiters_stay_distinct_from_literal_hashes_and_highlights() {
        let source = "### C# ###\n\nTitle\nand subtitle\n==\n\n==green:color\nand light==\n";
        let doc = parse(source);
        assert_eq!(doc.headings[0].title, "C#");
        assert_eq!(doc.headings[1].title, "Title\nand subtitle");
        let marks: Vec<_> = doc.spans.iter().filter(|s| s.kind == "highlight").collect();
        assert_eq!(marks.len(), 1);
        assert_eq!(marks[0].arg, "green");
        assert_eq!(marks[0].start, source.find("==green").unwrap());
    }
    #[test]
    fn highlight_and_strike_nest_in_either_order_but_code_stays_literal() {
        let doc = parse("- ~~==blue:One==~~\n- ==pink:~~Two~~==\n- ~~`==literal==`~~");
        let colors: Vec<_> = doc
            .spans
            .iter()
            .filter(|s| s.kind == "highlight")
            .map(|s| s.arg.as_str())
            .collect();
        assert_eq!(colors, ["blue", "pink"]);
        assert_eq!(doc.spans.iter().filter(|s| s.kind == "strike").count(), 3);
    }
    #[test]
    fn highlights_can_include_line_breaks_and_equations() {
        let text = "==blue:First 💎\nsecond = two\n\nlast== then ==more\nwords==\n\n`==code==`\n";
        let doc = parse(text);
        let marks: Vec<_> = doc.spans.iter().filter(|s| s.kind == "highlight").collect();
        assert_eq!(marks.len(), 2);
        assert_eq!(marks[0].arg, "blue");
        assert_eq!(
            marks[0].end,
            "==blue:First 💎\nsecond = two\n\nlast=="
                .encode_utf16()
                .count()
        );
        assert_eq!(marks[1].arg, "yellow");
    }
    #[test]
    fn diagrams_need_a_complete_fence() {
        let text = "💎\n\n~~~~Mermaid\nflowchart LR\n  A-->B\n~~~~\n\n```mermaid\n```\n\n```mermaid\nunfinished\n";
        let doc = parse(text);
        assert_eq!(doc.blocks.len(), 2);
        assert_eq!(doc.blocks[0].kind, "mermaid");
        assert_eq!(doc.blocks[0].start, 4);
        assert_eq!(doc.blocks[0].target, "flowchart LR\n  A-->B");
        assert!(doc.blocks[1].target.is_empty());
    }

    #[test]
    fn table_includes_rules() {
        let s = "| Price |\n|---|\n| 17 |\n<!-- zirconia:format A > 10 green -->\n\nOK";
        let d = parse(s);
        assert_eq!(&s[..d.blocks[0].end], s.split("\n\n").next().unwrap());
    }
}
