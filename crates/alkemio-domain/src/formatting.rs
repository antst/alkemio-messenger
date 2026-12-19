use std::collections::HashMap;

use serde::{Deserialize, Serialize};

use crate::MessageBody;

/// Safe, platform-independent rich block AST for rendering chat messages across all native shells.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum RichBlock {
    Paragraph {
        spans: Vec<InlineSpan>,
    },
    Quote {
        spans: Vec<InlineSpan>,
    },
    BulletList {
        items: Vec<Vec<InlineSpan>>,
    },
    OrderedList {
        start: u32,
        items: Vec<Vec<InlineSpan>>,
    },
    CodeBlock {
        language: Option<String>,
        code: String,
    },
}

/// Safe, flat inline span inside a rich block (`Paragraph`, `Quote`, or list item).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum InlineSpan {
    Text(String),
    Bold(String),
    Italic(String),
    Underline(String),
    Strikethrough(String),
    Code(String),
    Spoiler(String),
    Link {
        label: String,
        url: String,
    },
    StyledLink {
        label: String,
        url: String,
        bold: bool,
        italic: bool,
        underline: bool,
        strikethrough: bool,
    },
}

/// Descriptor for injecting a standard Matrix HTML mention pill
/// (`<a href="https://matrix.to/#/@<uuid>:<server>">@Name</a>`) at an exact UTF-8 byte range
/// `[start_byte..end_byte)` of a message's plain text.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MentionRangeTarget {
    /// Inclusive UTF-8 byte start offset in `plain`.
    pub start_byte: usize,
    /// Exclusive UTF-8 byte end offset in `plain`.
    pub end_byte: usize,
    /// Validated `https://matrix.to/#/@<uuid>:<server>` URL.
    pub matrix_to_url: String,
}

/// Converts Markdown & safe inline markup (bold `**`, italic `*`, underline `<u>`,
/// strikethrough `~~`, inline code `` ` ``, spoiler `||`, links `[label](url)`, quotes `> `,
/// bullet/numbered lists, and fenced code blocks) into safe Matrix `org.matrix.custom.html`.
///
/// Returns `None` when the input contains only plain text (including bare URLs with no explicit
/// Markdown markup) so simple messages stay compact on the wire without redundant HTML fields.
pub fn format_message_markdown(plain: &str) -> Option<String> {
    format_message_markdown_with_mention_ranges(plain, &[])
}

/// Same as [`format_message_markdown`], additionally turning exact composer-bound UTF-8 byte
/// ranges `[start_byte..end_byte)` inside visible prose (`InlineSpan::Text` and
/// bold/italic/underline/strikethrough inner spans) into standard Matrix
/// `<a href="..."><slice></a>` links.
///
/// Markdown parsing always runs on the unmodified `plain` text FIRST so a mention or preserved
/// link range can never hide or alter a spoiler (`||`), inline code (`` ` ``), fence, link, or
/// formatting delimiter. Ranges that overlap any protected construct (or invalid/multiline/
/// overlapping ranges) are skipped without emitting a link.
pub fn format_message_markdown_with_mention_ranges(
    plain: &str,
    ranges: &[MentionRangeTarget],
) -> Option<String> {
    let parsed = parse_markdown_document_with_mentions(plain, ranges);
    if !parsed.has_explicit_markup {
        return None;
    }

    let mut html = String::new();
    for block in parsed.blocks {
        match block {
            RichBlock::Paragraph { spans } => {
                html.push_str("<p>");
                render_spans_html(&mut html, &spans);
                html.push_str("</p>");
            }
            RichBlock::Quote { spans } => {
                html.push_str("<blockquote><p>");
                render_spans_html(&mut html, &spans);
                html.push_str("</p></blockquote>");
            }
            RichBlock::BulletList { items } => {
                html.push_str("<ul>");
                for item in items {
                    html.push_str("<li>");
                    render_spans_html(&mut html, &item);
                    html.push_str("</li>");
                }
                html.push_str("</ul>");
            }
            RichBlock::OrderedList { start, items } => {
                if start == 1 {
                    html.push_str("<ol>");
                } else {
                    html.push_str(&format!("<ol start=\"{start}\">"));
                }
                for item in items {
                    html.push_str("<li>");
                    render_spans_html(&mut html, &item);
                    html.push_str("</li>");
                }
                html.push_str("</ol>");
            }
            RichBlock::CodeBlock { language, code } => {
                html.push_str("<pre><code");
                if let Some(lang) = language.as_deref().and_then(sanitize_language_tag) {
                    html.push_str(" class=\"language-");
                    html.push_str(&lang);
                    html.push('"');
                }
                html.push('>');
                push_escaped_html(&mut html, &code);
                html.push_str("</code></pre>");
            }
        }
    }
    Some(html)
}

/// Checks each UTF-8 byte range `[start_byte..end_byte)` in `plain` against the authoritative
/// Markdown parser and returns `true` iff the range lies strictly inside visible prose (outside
/// fenced code blocks, inline backtick code spans, `||spoiler||` spans, Markdown `[label](url)`
/// links, and partial substrings of bare `http://`/`https://` URLs; ranges that start at or before
/// a bare URL and end at or after its trimmed end — such as preserved HTTP(S) links with trailing
/// punctuation or multi-word labels starting with a URL — are allowed).
///
/// Bold/italic/underline/strikethrough inner text counts as visible prose; invalid, empty,
/// out-of-bounds, non-char-boundary, or multiline ranges return `false`.
pub fn check_markdown_prose_ranges(plain: &str, ranges: &[(usize, usize)]) -> Vec<bool> {
    if ranges.is_empty() {
        return Vec::new();
    }
    let (normalized, orig_to_norm) = normalize_newlines_with_offset_map(plain);
    let orig_newlines: Vec<usize> = plain
        .bytes()
        .enumerate()
        .filter_map(|(i, b)| matches!(b, b'\r' | b'\n').then_some(i))
        .collect();
    let mut prose_collector = ProseCollector::default();
    let _ = parse_markdown_document_normalized(&normalized, &[], Some(&mut prose_collector));

    let mut results = vec![false; ranges.len()];
    let mut valid_queries: Vec<(usize, usize, usize, usize)> = Vec::new();
    for (orig_idx, &(start_byte, end_byte)) in ranges.iter().enumerate() {
        if start_byte >= end_byte
            || end_byte > plain.len()
            || !plain.is_char_boundary(start_byte)
            || !plain.is_char_boundary(end_byte)
            || next_pos_at_or_after(&orig_newlines, start_byte).is_some_and(|p| p < end_byte)
        {
            continue;
        }
        let ns = orig_to_norm[start_byte];
        let ne = orig_to_norm[end_byte];
        let idx = prose_collector.intervals.partition_point(|&(s, _)| s <= ns);
        let Some(iv_idx) = idx.checked_sub(1) else {
            continue;
        };
        let (iv_s, iv_e) = prose_collector.intervals[iv_idx];
        if iv_s > ns || ne > iv_e {
            continue;
        }
        valid_queries.push((iv_idx, ns, ne, orig_idx));
    }

    let strictly_inside_url = |pos: usize| -> bool {
        let u_idx = prose_collector
            .bare_url_spans
            .partition_point(|&(s, _)| s < pos);
        u_idx > 0 && pos < prose_collector.bare_url_spans[u_idx - 1].1
    };

    // Sort valid queries to identify disjoint immediately-adjacent anchors that share a boundary
    // strictly inside a bare URL (e.g. `URL=https://example.com/docs` + `(more)`), while keeping
    // any overlapping queries strictly independent.
    valid_queries.sort_unstable_by_key(|&(iv_idx, ns, ne, orig_idx)| (iv_idx, ns, ne, orig_idx));
    let mut overlapped = vec![false; valid_queries.len()];
    let mut max_end_iv: Option<(usize, usize, usize)> = None; // (iv_idx, max_end, owner_pos)
    for (pos, &(iv_idx, ns, ne, _)) in valid_queries.iter().enumerate() {
        if let Some((prev_iv, prev_max_end, prev_owner)) = max_end_iv
            && prev_iv == iv_idx
        {
            if ns < prev_max_end {
                overlapped[pos] = true;
                overlapped[prev_owner] = true;
            }
            if ne > prev_max_end {
                max_end_iv = Some((iv_idx, ne, pos));
            }
        } else {
            max_end_iv = Some((iv_idx, ne, pos));
        }
    }

    let mut q = 0usize;
    while q < valid_queries.len() {
        let (iv_idx, ns, ne, orig_idx) = valid_queries[q];
        if overlapped[q] {
            results[orig_idx] = !strictly_inside_url(ns) && !strictly_inside_url(ne);
            q += 1;
            continue;
        }
        let mut chain_end = q + 1;
        let mut chain_ne = ne;
        while chain_end < valid_queries.len() {
            let (next_iv, next_ns, next_ne, _) = valid_queries[chain_end];
            if !overlapped[chain_end]
                && next_iv == iv_idx
                && next_ns == chain_ne
                && strictly_inside_url(next_ns)
            {
                chain_ne = next_ne;
                chain_end += 1;
            } else {
                break;
            }
        }
        let ok = !strictly_inside_url(ns) && !strictly_inside_url(chain_ne);
        for &(_, _, _, idx_out) in &valid_queries[q..chain_end] {
            results[idx_out] = ok;
        }
        q = chain_end;
    }

    results
}

/// Checks each UTF-8 byte range `[start_byte..end_byte)` in `plain` against the authoritative
/// Markdown parser and returns `true` iff the range matches an **exact** live Markdown
/// `[label](url)` link (including links inside styled spans such as `**[label](url)**`, and
/// strictly outside fenced code blocks, inline code, and `||spoilers||`).
pub fn check_markdown_link_ranges(plain: &str, ranges: &[(usize, usize)]) -> Vec<bool> {
    if ranges.is_empty() {
        return Vec::new();
    }
    let (normalized, orig_to_norm) = normalize_newlines_with_offset_map(plain);
    let orig_newlines: Vec<usize> = plain
        .bytes()
        .enumerate()
        .filter_map(|(i, b)| matches!(b, b'\r' | b'\n').then_some(i))
        .collect();
    let mut prose_collector = ProseCollector::default();
    let _ = parse_markdown_document_normalized(&normalized, &[], Some(&mut prose_collector));

    ranges
        .iter()
        .map(|&(start_byte, end_byte)| {
            if start_byte >= end_byte
                || end_byte > plain.len()
                || !plain.is_char_boundary(start_byte)
                || !plain.is_char_boundary(end_byte)
                || next_pos_at_or_after(&orig_newlines, start_byte).is_some_and(|p| p < end_byte)
            {
                return false;
            }
            let ns = orig_to_norm[start_byte];
            let ne = orig_to_norm[end_byte];
            let md_idx = prose_collector
                .markdown_link_spans
                .partition_point(|&(s, _)| s < ns);
            prose_collector
                .markdown_link_spans
                .get(md_idx)
                .is_some_and(|&(s, e)| s == ns && e == ne)
        })
        .collect()
}

fn render_spans_html(out: &mut String, spans: &[InlineSpan]) {
    for span in spans {
        render_span_html(out, span);
    }
}

fn render_span_html(out: &mut String, span: &InlineSpan) {
    match span {
        InlineSpan::Text(t) => push_escaped_text_with_br(out, t),
        InlineSpan::Bold(t) => {
            out.push_str("<strong>");
            push_escaped_text_with_br(out, t);
            out.push_str("</strong>");
        }
        InlineSpan::Italic(t) => {
            out.push_str("<em>");
            push_escaped_text_with_br(out, t);
            out.push_str("</em>");
        }
        InlineSpan::Underline(t) => {
            out.push_str("<u>");
            push_escaped_text_with_br(out, t);
            out.push_str("</u>");
        }
        InlineSpan::Strikethrough(t) => {
            out.push_str("<del>");
            push_escaped_text_with_br(out, t);
            out.push_str("</del>");
        }
        InlineSpan::Code(c) => {
            out.push_str("<code>");
            push_escaped_html(out, c);
            out.push_str("</code>");
        }
        InlineSpan::Spoiler(t) => {
            out.push_str("<span data-mx-spoiler>");
            push_escaped_text_with_br(out, t);
            out.push_str("</span>");
        }
        InlineSpan::Link { label, url } => {
            out.push_str("<a href=\"");
            push_escaped_html(out, url);
            out.push_str("\">");
            push_escaped_html(out, label);
            out.push_str("</a>");
        }
        InlineSpan::StyledLink {
            label,
            url,
            bold,
            italic,
            underline,
            strikethrough,
        } => {
            if *bold {
                out.push_str("<strong>");
            }
            if *italic {
                out.push_str("<em>");
            }
            if *underline {
                out.push_str("<u>");
            }
            if *strikethrough {
                out.push_str("<del>");
            }
            out.push_str("<a href=\"");
            push_escaped_html(out, url);
            out.push_str("\">");
            push_escaped_html(out, label);
            out.push_str("</a>");
            if *strikethrough {
                out.push_str("</del>");
            }
            if *underline {
                out.push_str("</u>");
            }
            if *italic {
                out.push_str("</em>");
            }
            if *bold {
                out.push_str("</strong>");
            }
        }
    }
}

/// Produces a single-line plain-text chat-list preview from a message's plain/HTML bodies,
/// masking any spoiler spans (`||secret||` or `<span data-mx-spoiler>`) so spoilers are
/// never revealed in the chat sidebar before the user clicks to reveal them.
pub fn format_preview_text(plain: &str, html: Option<&str>) -> Option<String> {
    let body = MessageBody {
        plain: plain.to_string(),
        html: html.map(str::to_string),
        mentions: crate::Mentions::default(),
    };
    let blocks = parse_message_blocks(&body);
    let mut rendered = String::new();
    for block in blocks {
        if !rendered.is_empty() {
            rendered.push(' ');
        }
        match block {
            RichBlock::Paragraph { spans } | RichBlock::Quote { spans } => {
                append_preview_spans(&mut rendered, &spans);
            }
            RichBlock::BulletList { items } | RichBlock::OrderedList { items, .. } => {
                for (idx, item) in items.iter().enumerate() {
                    if idx > 0 {
                        rendered.push_str(" · ");
                    }
                    append_preview_spans(&mut rendered, item);
                }
            }
            RichBlock::CodeBlock { code, .. } => {
                if let Some(first_line) = code.lines().map(str::trim).find(|l| !l.is_empty()) {
                    rendered.push_str(first_line);
                } else {
                    rendered.push_str("Code");
                }
            }
        }
    }
    rendered
        .lines()
        .map(str::trim)
        .find(|l| !l.is_empty())
        .map(str::to_string)
}

fn append_preview_spans(out: &mut String, spans: &[InlineSpan]) {
    for span in spans {
        match span {
            InlineSpan::Text(t)
            | InlineSpan::Bold(t)
            | InlineSpan::Italic(t)
            | InlineSpan::Underline(t)
            | InlineSpan::Strikethrough(t)
            | InlineSpan::Code(t) => out.push_str(t),
            InlineSpan::Spoiler(_) => out.push_str("████"),
            InlineSpan::Link { label, .. } | InlineSpan::StyledLink { label, .. } => {
                out.push_str(label)
            }
        }
    }
}

/// Parses a [`MessageBody`] into safe [`RichBlock`]s for native UI rendering.
///
/// - When `body.html` is present and parses cleanly into rich Matrix HTML blocks, extracts
///   formatted blocks & inline spans while safely stripping unsupported/unsafe HTML tags and
///   disallowed link schemes (rendering their inner text without discarding surrounding rich
///   elements such as `<span data-mx-spoiler>`).
/// - When `body.html` is absent, empty, or plain unformatted text, falls back to parsing Markdown
///   & auto-linked URLs in `body.plain`.
pub fn parse_message_blocks(body: &MessageBody) -> Vec<RichBlock> {
    if let Some(html) = body.html.as_deref().filter(|s| !s.trim().is_empty())
        && let Some(blocks) = parse_matrix_html_blocks(html)
        && has_rich_markup(&blocks)
    {
        return blocks;
    }
    parse_markdown_document(&body.plain).blocks
}

/// Parses a message's plain/HTML body for edit reconstruction, collapsing any inner styling runs
/// within each single HTML `<a>...</a>` element into one `InlineSpan::Link` so clients preserve
/// exact `<a>` element boundaries without heuristic span coalescing.
pub fn parse_message_blocks_for_edit(plain: &str, html: Option<&str>) -> Vec<RichBlock> {
    if let Some(raw_html) = html.filter(|s| !s.trim().is_empty())
        && let Some(blocks) = parse_matrix_html_blocks_inner(raw_html, true)
        && has_rich_markup(&blocks)
    {
        return blocks;
    }
    parse_markdown_document(plain).blocks
}

fn has_rich_markup(blocks: &[RichBlock]) -> bool {
    blocks.iter().any(|block| match block {
        RichBlock::CodeBlock { .. }
        | RichBlock::Quote { .. }
        | RichBlock::BulletList { .. }
        | RichBlock::OrderedList { .. } => true,
        RichBlock::Paragraph { spans } => spans.iter().any(|s| !matches!(s, InlineSpan::Text(_))),
    })
}

fn sanitize_language_tag(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    let clean: String = trimmed
        .chars()
        .take(32)
        .filter(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '-' | '+' | '.' | '#'))
        .collect();
    if clean.is_empty() { None } else { Some(clean) }
}

fn is_safe_link_url(url: &str) -> bool {
    let trimmed = url.trim();
    let bytes = trimmed.as_bytes();
    let has_safe_scheme = (bytes.len() > 8 && bytes[..8].eq_ignore_ascii_case(b"https://"))
        || (bytes.len() > 7 && bytes[..7].eq_ignore_ascii_case(b"http://"))
        || (bytes.len() > 7 && bytes[..7].eq_ignore_ascii_case(b"mailto:"));
    has_safe_scheme && !trimmed.chars().any(char::is_control)
}

fn push_escaped_html(out: &mut String, text: &str) {
    for ch in text.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            _ => out.push(ch),
        }
    }
}

fn push_escaped_text_with_br(out: &mut String, text: &str) {
    let normalized = text.replace("\r\n", "\n").replace('\r', "\n");
    for (idx, line) in normalized.split('\n').enumerate() {
        if idx > 0 {
            out.push_str("<br />");
        }
        push_escaped_html(out, line);
    }
}

// ---- O(N) Markdown Document & Inline Parser ----

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum HtmlStyle {
    Bold,
    Italic,
    Underline,
    Strikethrough,
}

impl HtmlStyle {
    fn into_span(self, text: String) -> InlineSpan {
        match self {
            Self::Bold => InlineSpan::Bold(text),
            Self::Italic => InlineSpan::Italic(text),
            Self::Underline => InlineSpan::Underline(text),
            Self::Strikethrough => InlineSpan::Strikethrough(text),
        }
    }

    fn into_styled_link(self, label: String, url: String) -> InlineSpan {
        InlineSpan::StyledLink {
            label,
            url,
            bold: matches!(self, Self::Bold),
            italic: matches!(self, Self::Italic),
            underline: matches!(self, Self::Underline),
            strikethrough: matches!(self, Self::Strikethrough),
        }
    }
}

#[derive(Default)]
struct ProseCollector {
    /// Sorted, disjoint normalized byte intervals of visible prose (outside code, spoilers,
    /// and Markdown links; includes contiguous plain-text runs and styled inner text).
    intervals: Vec<(usize, usize)>,
    /// Sorted, disjoint normalized `[url_start..trimmed_url_end)` spans for bare
    /// `http://`/`https://` URLs inside plain text. Ranges whose start OR end falls strictly
    /// inside `(url_start, trimmed_url_end)` are rejected (blocking mentions inside URLs and
    /// stale prefixes when a URL is extended, e.g. `https://example.com/docs/next`), while
    /// ranges covering a bare URL cleanly (e.g. `https://example.com/story!`,
    /// `https://example.com/docs:`, or `https://example.com/docs guide`) are allowed.
    bare_url_spans: Vec<(usize, usize)>,
    /// Sorted, disjoint normalized `[start..end)` spans of live Markdown `[label](url)` links
    /// strictly outside code/spoilers, allowing exact whole-link checks (`s == ns && e == ne`)
    /// while still rejecting substrings inside a link (e.g. `@room` inside `[@room](url)`).
    markdown_link_spans: Vec<(usize, usize)>,
}

struct ParsedMarkdown {
    blocks: Vec<RichBlock>,
    has_explicit_markup: bool,
}

fn parse_markdown_document(input: &str) -> ParsedMarkdown {
    parse_markdown_document_with_mentions(input, &[])
}

fn normalize_newlines_with_offset_map(input: &str) -> (String, Vec<usize>) {
    let bytes = input.as_bytes();
    let mut normalized = String::with_capacity(input.len());
    let mut orig_to_norm = vec![0usize; bytes.len() + 1];
    let mut i = 0usize;
    while i < bytes.len() {
        orig_to_norm[i] = normalized.len();
        if bytes[i] == b'\r' {
            normalized.push('\n');
            if i + 1 < bytes.len() && bytes[i + 1] == b'\n' {
                orig_to_norm[i + 1] = normalized.len();
                i += 2;
            } else {
                i += 1;
            }
        } else {
            let ch = input[i..].chars().next().unwrap();
            let len = ch.len_utf8();
            normalized.push(ch);
            for k in 1..len {
                orig_to_norm[i + k] = normalized.len();
            }
            i += len;
        }
    }
    orig_to_norm[bytes.len()] = normalized.len();
    (normalized, orig_to_norm)
}

fn normalize_with_mention_ranges<'a>(
    input: &str,
    ranges: &'a [MentionRangeTarget],
) -> (String, Vec<(usize, usize, &'a str)>) {
    if ranges.is_empty() {
        return (input.replace("\r\n", "\n").replace('\r', "\n"), Vec::new());
    }

    let orig_newlines: Vec<usize> = input
        .bytes()
        .enumerate()
        .filter_map(|(i, b)| matches!(b, b'\r' | b'\n').then_some(i))
        .collect();
    let mut valid: Vec<&MentionRangeTarget> = ranges
        .iter()
        .filter(|r| {
            r.start_byte < r.end_byte
                && r.end_byte <= input.len()
                && input.is_char_boundary(r.start_byte)
                && input.is_char_boundary(r.end_byte)
                && next_pos_at_or_after(&orig_newlines, r.start_byte)
                    .is_none_or(|p| p >= r.end_byte)
                && is_safe_link_url(r.matrix_to_url.trim())
        })
        .collect();
    valid.sort_by(|a, b| {
        a.start_byte
            .cmp(&b.start_byte)
            .then_with(|| b.end_byte.cmp(&a.end_byte))
    });
    let mut non_overlapping: Vec<&MentionRangeTarget> = Vec::with_capacity(valid.len());
    let mut last_end = 0usize;
    for r in valid {
        if r.start_byte < last_end {
            continue;
        }
        non_overlapping.push(r);
        last_end = r.end_byte;
    }

    let (normalized, orig_to_norm) = normalize_newlines_with_offset_map(input);

    let norm_mentions = non_overlapping
        .into_iter()
        .map(|r| {
            (
                orig_to_norm[r.start_byte],
                orig_to_norm[r.end_byte],
                r.matrix_to_url.trim(),
            )
        })
        .collect();
    (normalized, norm_mentions)
}

/// Maps sorted disjoint prose intervals in a `\n`-joined line buffer back to sorted disjoint
/// normalized-document byte intervals in strict O(lines + intervals) time.
fn append_joined_prose_intervals(
    lines: &[(usize, &str)],
    joined_intervals: &[(usize, usize)],
    out: &mut Vec<(usize, usize)>,
) {
    if lines.is_empty() || joined_intervals.is_empty() {
        return;
    }
    let mut line_idx = 0usize;
    let mut joined_line_start = 0usize;
    for &(js, je) in joined_intervals {
        if js >= je {
            continue;
        }
        while line_idx < lines.len() {
            let line_len = lines[line_idx].1.len();
            let joined_line_end = joined_line_start + line_len;
            if joined_line_end <= js {
                joined_line_start = joined_line_end + 1;
                line_idx += 1;
            } else {
                break;
            }
        }
        while line_idx < lines.len() && joined_line_start < je {
            let (norm_line_start, line_text) = lines[line_idx];
            let joined_line_end = joined_line_start + line_text.len();
            let ov_s = js.max(joined_line_start);
            let ov_e = je.min(joined_line_end);
            if ov_s < ov_e {
                out.push((
                    norm_line_start + (ov_s - joined_line_start),
                    norm_line_start + (ov_e - joined_line_start),
                ));
            }
            if joined_line_end <= je {
                joined_line_start = joined_line_end + 1;
                line_idx += 1;
            } else {
                break;
            }
        }
    }
}

fn split_lines_with_offsets(normalized: &str) -> Vec<(usize, &str)> {
    let mut out = Vec::new();
    let mut start = 0usize;
    for line in normalized.split('\n') {
        out.push((start, line));
        start += line.len() + 1;
    }
    out
}

fn project_lines_mentions<'a>(
    lines: &[(usize, &str)],
    norm_mentions: &[(usize, usize, &'a str)],
    m_cursor: &mut usize,
) -> (String, Vec<(usize, usize, &'a str)>) {
    let mut joined = String::new();
    let mut projected = Vec::new();
    for (idx, &(line_start, line_text)) in lines.iter().enumerate() {
        if idx > 0 {
            joined.push('\n');
        }
        let joined_line_start = joined.len();
        joined.push_str(line_text);
        let line_end = line_start + line_text.len();
        while *m_cursor < norm_mentions.len() && norm_mentions[*m_cursor].1 <= line_start {
            *m_cursor += 1;
        }
        while *m_cursor < norm_mentions.len() && norm_mentions[*m_cursor].0 < line_end {
            let (ms, me, url) = norm_mentions[*m_cursor];
            if ms >= line_start && me <= line_end {
                projected.push((
                    joined_line_start + (ms - line_start),
                    joined_line_start + (me - line_start),
                    url,
                ));
            }
            if me <= line_end {
                *m_cursor += 1;
            } else {
                break;
            }
        }
    }
    (joined, projected)
}

fn project_single_line_mentions<'a>(
    line_start: usize,
    line_len: usize,
    norm_mentions: &[(usize, usize, &'a str)],
    m_cursor: &mut usize,
) -> Vec<(usize, usize, &'a str)> {
    let line_end = line_start + line_len;
    while *m_cursor < norm_mentions.len() && norm_mentions[*m_cursor].1 <= line_start {
        *m_cursor += 1;
    }
    let mut projected = Vec::new();
    while *m_cursor < norm_mentions.len() && norm_mentions[*m_cursor].0 < line_end {
        let (ms, me, url) = norm_mentions[*m_cursor];
        if ms >= line_start && me <= line_end {
            projected.push((ms - line_start, me - line_start, url));
        }
        if me <= line_end {
            *m_cursor += 1;
        } else {
            break;
        }
    }
    projected
}

fn parse_markdown_document_with_mentions(
    input: &str,
    ranges: &[MentionRangeTarget],
) -> ParsedMarkdown {
    let (normalized, norm_mentions) = normalize_with_mention_ranges(input, ranges);
    parse_markdown_document_normalized(&normalized, &norm_mentions, None)
}

fn parse_markdown_document_normalized(
    normalized: &str,
    norm_mentions: &[(usize, usize, &str)],
    mut prose_out: Option<&mut ProseCollector>,
) -> ParsedMarkdown {
    let lines = split_lines_with_offsets(normalized);

    // Precompute suffix maximum closing-fence lengths in O(N) so unmatched opening fences
    // fail in O(1), while matched fences jump `i = end + 1`, guaranteeing strict O(N) time.
    let mut max_close_backtick = vec![0usize; lines.len()];
    let mut max_close_tilde = vec![0usize; lines.len()];
    let mut suffix_bt = 0usize;
    let mut suffix_tl = 0usize;
    for idx in (0..lines.len()).rev() {
        max_close_backtick[idx] = suffix_bt;
        max_close_tilde[idx] = suffix_tl;
        if let Some((ch, len)) = parse_fence_close_len(lines[idx].1) {
            if ch == '`' {
                suffix_bt = suffix_bt.max(len);
            } else {
                suffix_tl = suffix_tl.max(len);
            }
        }
    }

    let mut blocks = Vec::new();
    let mut prose_lines: Vec<(usize, &str)> = Vec::new();
    let mut has_explicit_markup = false;
    let mut norm_mention_cursor = 0usize;
    let mut i = 0;

    while i < lines.len() {
        let (line_start, line) = lines[i];

        // 1. Fenced code block (``` or ~~~)
        if let Some((fence_char, fence_len, lang)) = parse_fence_open(line) {
            let max_after = if fence_char == '`' {
                max_close_backtick[i]
            } else {
                max_close_tilde[i]
            };
            if fence_len <= max_after {
                let mut close_idx = None;
                let mut j = i + 1;
                while j < lines.len() {
                    if is_fence_close(lines[j].1, fence_char, fence_len) {
                        close_idx = Some(j);
                        break;
                    }
                    j += 1;
                }
                if let Some(end) = close_idx {
                    flush_prose_lines(
                        &mut blocks,
                        &mut prose_lines,
                        norm_mentions,
                        &mut norm_mention_cursor,
                        &mut has_explicit_markup,
                        prose_out.as_deref_mut(),
                    );
                    let code = lines[i + 1..end]
                        .iter()
                        .map(|&(_, l)| l)
                        .collect::<Vec<_>>()
                        .join("\n");
                    blocks.push(RichBlock::CodeBlock {
                        language: lang,
                        code,
                    });
                    has_explicit_markup = true;
                    i = end + 1;
                    continue;
                }
            }
        }

        // 2. Blockquote (`> text` or `>`)
        if strip_blockquote_prefix_with_offset(line).is_some() {
            flush_prose_lines(
                &mut blocks,
                &mut prose_lines,
                norm_mentions,
                &mut norm_mention_cursor,
                &mut has_explicit_markup,
                prose_out.as_deref_mut(),
            );
            let mut quote_lines: Vec<(usize, &str)> = Vec::new();
            while i < lines.len() {
                if let Some((delta, q)) = strip_blockquote_prefix_with_offset(lines[i].1) {
                    quote_lines.push((lines[i].0 + delta, q));
                    i += 1;
                } else {
                    break;
                }
            }
            let (joined, quote_mentions) =
                project_lines_mentions(&quote_lines, norm_mentions, &mut norm_mention_cursor);
            let mut quote_prose = prose_out.as_ref().map(|_| ProseCollector::default());
            let (spans, _) =
                parse_inline_markdown_with_mentions(&joined, &quote_mentions, quote_prose.as_mut());
            if let (Some(out), Some(qp)) = (prose_out.as_deref_mut(), quote_prose.as_ref()) {
                append_joined_prose_intervals(&quote_lines, &qp.intervals, &mut out.intervals);
                append_joined_prose_intervals(
                    &quote_lines,
                    &qp.bare_url_spans,
                    &mut out.bare_url_spans,
                );
                append_joined_prose_intervals(
                    &quote_lines,
                    &qp.markdown_link_spans,
                    &mut out.markdown_link_spans,
                );
            }
            if !spans.is_empty() {
                blocks.push(RichBlock::Quote { spans });
                has_explicit_markup = true;
            }
            continue;
        }

        // 3. Bullet list (`- item` or `* item`)
        if strip_bullet_prefix_with_offset(line).is_some() {
            flush_prose_lines(
                &mut blocks,
                &mut prose_lines,
                norm_mentions,
                &mut norm_mention_cursor,
                &mut has_explicit_markup,
                prose_out.as_deref_mut(),
            );
            let mut items = Vec::new();
            while i < lines.len() {
                if let Some((delta, item_text)) = strip_bullet_prefix_with_offset(lines[i].1) {
                    let norm_item_start = lines[i].0 + delta;
                    let item_mentions = project_single_line_mentions(
                        norm_item_start,
                        item_text.len(),
                        norm_mentions,
                        &mut norm_mention_cursor,
                    );
                    let mut item_prose = prose_out.as_ref().map(|_| ProseCollector::default());
                    let (spans, _) = parse_inline_markdown_with_mentions(
                        item_text,
                        &item_mentions,
                        item_prose.as_mut(),
                    );
                    if let (Some(out), Some(ip)) = (prose_out.as_deref_mut(), item_prose) {
                        for (s, e) in ip.intervals {
                            out.intervals
                                .push((norm_item_start + s, norm_item_start + e));
                        }
                        for (s, e) in ip.bare_url_spans {
                            out.bare_url_spans
                                .push((norm_item_start + s, norm_item_start + e));
                        }
                        for (s, e) in ip.markdown_link_spans {
                            out.markdown_link_spans
                                .push((norm_item_start + s, norm_item_start + e));
                        }
                    }
                    if !spans.is_empty() {
                        items.push(spans);
                    }
                    i += 1;
                } else {
                    break;
                }
            }
            if !items.is_empty() {
                blocks.push(RichBlock::BulletList { items });
                has_explicit_markup = true;
            }
            continue;
        }

        // 4. Ordered list (`1. item`, `2. item`)
        if let Some((start_num, _, _)) = strip_ordered_prefix_with_offset(line) {
            flush_prose_lines(
                &mut blocks,
                &mut prose_lines,
                norm_mentions,
                &mut norm_mention_cursor,
                &mut has_explicit_markup,
                prose_out.as_deref_mut(),
            );
            let mut items = Vec::new();
            while i < lines.len() {
                if let Some((_, delta, item_text)) = strip_ordered_prefix_with_offset(lines[i].1) {
                    let norm_item_start = lines[i].0 + delta;
                    let item_mentions = project_single_line_mentions(
                        norm_item_start,
                        item_text.len(),
                        norm_mentions,
                        &mut norm_mention_cursor,
                    );
                    let mut item_prose = prose_out.as_ref().map(|_| ProseCollector::default());
                    let (spans, _) = parse_inline_markdown_with_mentions(
                        item_text,
                        &item_mentions,
                        item_prose.as_mut(),
                    );
                    if let (Some(out), Some(ip)) = (prose_out.as_deref_mut(), item_prose) {
                        for (s, e) in ip.intervals {
                            out.intervals
                                .push((norm_item_start + s, norm_item_start + e));
                        }
                        for (s, e) in ip.bare_url_spans {
                            out.bare_url_spans
                                .push((norm_item_start + s, norm_item_start + e));
                        }
                        for (s, e) in ip.markdown_link_spans {
                            out.markdown_link_spans
                                .push((norm_item_start + s, norm_item_start + e));
                        }
                    }
                    if !spans.is_empty() {
                        items.push(spans);
                    }
                    i += 1;
                } else {
                    break;
                }
            }
            if !items.is_empty() {
                blocks.push(RichBlock::OrderedList {
                    start: start_num,
                    items,
                });
                has_explicit_markup = true;
            }
            continue;
        }

        prose_lines.push((line_start, line));
        i += 1;
    }

    flush_prose_lines(
        &mut blocks,
        &mut prose_lines,
        norm_mentions,
        &mut norm_mention_cursor,
        &mut has_explicit_markup,
        prose_out,
    );
    ParsedMarkdown {
        blocks,
        has_explicit_markup,
    }
}

fn strip_blockquote_prefix_with_offset(line: &str) -> Option<(usize, &str)> {
    let trimmed = line.trim_start_matches(' ');
    let leading = line.len() - trimmed.len();
    if leading > 3 {
        return None;
    }
    let after = trimmed.strip_prefix('>')?;
    if let Some(rest) = after.strip_prefix(' ') {
        Some((leading + 2, rest))
    } else {
        Some((leading + 1, after))
    }
}

fn strip_bullet_prefix_with_offset(line: &str) -> Option<(usize, &str)> {
    let trimmed = line.trim_start_matches(' ');
    let leading = line.len() - trimmed.len();
    if leading > 3 {
        return None;
    }
    if let Some(rest) = trimmed
        .strip_prefix("- ")
        .or_else(|| trimmed.strip_prefix("* "))
        && !rest.trim().is_empty()
    {
        return Some((leading + 2, rest));
    }
    None
}

fn strip_ordered_prefix_with_offset(line: &str) -> Option<(u32, usize, &str)> {
    let trimmed = line.trim_start_matches(' ');
    let leading = line.len() - trimmed.len();
    if leading > 3 {
        return None;
    }
    let digit_len = trimmed.bytes().take_while(|b| b.is_ascii_digit()).count();
    if digit_len == 0 || digit_len > 6 {
        return None;
    }
    let after_digits = &trimmed[digit_len..];
    let rest = after_digits.strip_prefix(". ")?;
    if rest.trim().is_empty() {
        return None;
    }
    let num: u32 = trimmed[..digit_len].parse().ok()?;
    Some((num, leading + digit_len + 2, rest))
}

fn parse_fence_close_len(line: &str) -> Option<(char, usize)> {
    let trimmed = line.trim_start_matches(' ');
    let leading_spaces = line.len() - trimmed.len();
    if leading_spaces > 3 {
        return None;
    }
    let first = trimmed.chars().next()?;
    if first != '`' && first != '~' {
        return None;
    }
    let count = trimmed.chars().take_while(|&c| c == first).count();
    if count >= 3 && trimmed[count..].trim().is_empty() {
        Some((first, count))
    } else {
        None
    }
}

fn parse_fence_open(line: &str) -> Option<(char, usize, Option<String>)> {
    let trimmed = line.trim_start_matches(' ');
    let leading_spaces = line.len() - trimmed.len();
    if leading_spaces > 3 {
        return None;
    }
    let first = trimmed.chars().next()?;
    if first != '`' && first != '~' {
        return None;
    }
    let fence_len = trimmed.chars().take_while(|&c| c == first).count();
    if fence_len < 3 {
        return None;
    }
    let info = trimmed[fence_len..].trim();
    // CommonMark: backtick info strings cannot contain backticks (prevents mistaking
    // inline triple-backtick code spans like ```code``` on one line for an opening fence).
    if first == '`' && info.contains('`') {
        return None;
    }
    let lang = info
        .split_whitespace()
        .next()
        .and_then(sanitize_language_tag);
    Some((first, fence_len, lang))
}

fn is_fence_close(line: &str, fence_char: char, min_len: usize) -> bool {
    let trimmed = line.trim_start_matches(' ');
    let leading_spaces = line.len() - trimmed.len();
    if leading_spaces > 3 {
        return false;
    }
    let count = trimmed.chars().take_while(|&c| c == fence_char).count();
    count >= min_len && trimmed[count..].trim().is_empty()
}

fn flush_prose_lines(
    blocks: &mut Vec<RichBlock>,
    prose_lines: &mut Vec<(usize, &str)>,
    norm_mentions: &[(usize, usize, &str)],
    norm_mention_cursor: &mut usize,
    has_explicit_markup: &mut bool,
    prose_out: Option<&mut ProseCollector>,
) {
    if prose_lines.is_empty() {
        return;
    }
    // Trim blank separator lines adjacent to fenced/block elements in O(N) via slice bounds.
    let Some(first) = prose_lines.iter().position(|&(_, l)| !l.is_empty()) else {
        prose_lines.clear();
        return;
    };
    let last = prose_lines
        .iter()
        .rposition(|&(_, l)| !l.is_empty())
        .unwrap_or(first);
    let active_lines = &prose_lines[first..=last];
    let (joined, prose_mentions) =
        project_lines_mentions(active_lines, norm_mentions, norm_mention_cursor);
    let mut joined_prose = prose_out.as_ref().map(|_| ProseCollector::default());
    let (spans, explicit) =
        parse_inline_markdown_with_mentions(&joined, &prose_mentions, joined_prose.as_mut());
    if let (Some(out), Some(jp)) = (prose_out, joined_prose.as_ref()) {
        append_joined_prose_intervals(active_lines, &jp.intervals, &mut out.intervals);
        append_joined_prose_intervals(active_lines, &jp.bare_url_spans, &mut out.bare_url_spans);
        append_joined_prose_intervals(
            active_lines,
            &jp.markdown_link_spans,
            &mut out.markdown_link_spans,
        );
    }
    prose_lines.clear();
    if explicit {
        *has_explicit_markup = true;
    }
    if !spans.is_empty() {
        blocks.push(RichBlock::Paragraph { spans });
    }
}

/// Strict O(N) inline parser following CommonMark Section 6.1 precedence (ADR-0010):
/// 1. Tokenizes matched backtick inline code spans first (`split_inline_code`), so backtick
///    code spans take strict precedence over all other inline delimiters (including `||`).
/// 2. Pairs `||spoiler||` delimiters strictly outside code spans across the token stream
///    (`pair_spoilers_across_tokens`), preserving and masking any code spans enclosed inside a
///    spoiler (`||secret `code`||`, `` ||prefix `a || b` suffix|| ``).
/// 3. Parses `**bold**`, `~~strike~~`, `<u>underline</u>`, `*italic*`, `[label](url)` links,
///    bare `http://` / `https://` auto-links, and exact composer-bound mention ranges in remaining
///    plain-text and styled prose segments using pre-indexed delimiter positions and monotonic
///    cursors (strict O(N)).
fn parse_inline_markdown_with_mentions(
    text: &str,
    mentions: &[(usize, usize, &str)],
    mut prose_out: Option<&mut ProseCollector>,
) -> (Vec<InlineSpan>, bool) {
    let tokens = split_inline_code(text);
    let primary_split = pair_spoilers_across_tokens(&tokens);
    let mut out: Vec<InlineSpan> = Vec::new();
    let mut has_explicit = false;
    let mut mention_cursor = 0usize;
    let mut quote_state = QuoteState::default();

    for (seg_idx, seg) in primary_split.iter().enumerate() {
        let next_is_opaque = seg_idx + 1 < primary_split.len();
        match seg {
            PrimarySegment::Code(c) => {
                has_explicit = true;
                quote_state.prev_char_alnum =
                    c.chars().next_back().is_some_and(|ch| ch.is_alphanumeric());
                out.push(InlineSpan::Code(c.clone()));
            }
            PrimarySegment::Spoiler(s) => {
                has_explicit = true;
                quote_state.prev_char_alnum =
                    s.chars().next_back().is_some_and(|ch| ch.is_alphanumeric());
                out.push(InlineSpan::Spoiler(s.clone()));
            }
            PrimarySegment::Text { start, text: raw } => {
                let (parsed, explicit) = parse_non_code_inline(
                    raw,
                    *start,
                    mentions,
                    &mut mention_cursor,
                    &mut quote_state,
                    next_is_opaque,
                    prose_out.as_deref_mut(),
                );
                if explicit {
                    has_explicit = true;
                }
                for span in parsed {
                    match span {
                        InlineSpan::Text(t) => push_text_span(&mut out, t),
                        other => out.push(other),
                    }
                }
            }
        }
    }
    (out, has_explicit)
}

enum InlineToken<'a> {
    Text { start: usize, text: &'a str },
    Code { raw: &'a str, code: String },
}

enum PrimarySegment<'a> {
    Text { start: usize, text: &'a str },
    Code(String),
    Spoiler(String),
}

/// Stage 1 (CommonMark Section 6.1): split `text` into literal text slices (with exact byte
/// start offsets) and matched backtick code spans in strict O(N) time.
fn split_inline_code(text: &str) -> Vec<InlineToken<'_>> {
    if text.is_empty() {
        return Vec::new();
    }
    if !text.contains('`') {
        return vec![InlineToken::Text { start: 0, text }];
    }

    let bytes = text.as_bytes();
    let mut runs_by_len: HashMap<usize, Vec<(usize, usize)>> = HashMap::new();
    let mut k = 0;
    while k < bytes.len() {
        if bytes[k] == b'`' {
            let start = k;
            while k < bytes.len() && bytes[k] == b'`' {
                k += 1;
            }
            runs_by_len.entry(k - start).or_default().push((start, k));
        } else {
            k += 1;
        }
    }

    let mut run_cursors: HashMap<usize, usize> = HashMap::new();
    let mut tokens: Vec<InlineToken<'_>> = Vec::new();
    let mut text_start = 0;
    let mut i = 0;

    while i < bytes.len() {
        // CommonMark §2.4: backslash escapes outside a code span prevent `\`-escaped
        // backticks from opening a code span (while `\\` keeps a following backtick active).
        if bytes[i] == b'\\' && i + 1 < bytes.len() && matches!(bytes[i + 1], b'\\' | b'`') {
            i += 2;
        } else if bytes[i] == b'`' {
            let start = i;
            while i < bytes.len() && bytes[i] == b'`' {
                i += 1;
            }
            let tick_count = i - start;

            let found = runs_by_len.get(&tick_count).and_then(|runs| {
                let cursor = run_cursors.entry(tick_count).or_insert(0);
                while *cursor < runs.len() && runs[*cursor].0 < i {
                    *cursor += 1;
                }
                runs.get(*cursor).copied()
            });

            if let Some((close_start, close_end)) = found {
                let raw_code = &text[i..close_start];
                // CommonMark §6.1: convert line endings inside inline code spans to spaces
                // before stripping a single pair of surrounding spaces.
                let normalized = if raw_code.contains('\n') {
                    std::borrow::Cow::Owned(raw_code.replace('\n', " "))
                } else {
                    std::borrow::Cow::Borrowed(raw_code)
                };
                let code = if normalized.len() >= 2
                    && normalized.starts_with(' ')
                    && normalized.ends_with(' ')
                    && normalized.bytes().any(|b| b != b' ')
                {
                    &normalized[1..normalized.len() - 1]
                } else {
                    normalized.as_ref()
                };
                if !code.is_empty() {
                    if start > text_start {
                        tokens.push(InlineToken::Text {
                            start: text_start,
                            text: &text[text_start..start],
                        });
                    }
                    tokens.push(InlineToken::Code {
                        raw: &text[start..close_end],
                        code: code.to_string(),
                    });
                    i = close_end;
                    text_start = close_end;
                }
            }
        } else {
            i += 1;
        }
    }

    if text_start < text.len() {
        tokens.push(InlineToken::Text {
            start: text_start,
            text: &text[text_start..],
        });
    }
    tokens
}

/// Stage 2 (ADR-0010): pair `||...||` spoiler delimiters strictly across `InlineToken::Text`
/// tokens in O(N) time, masking any enclosed `InlineToken::Code` spans inside the spoiler and
/// preserving exact byte offsets for every surviving plain-text slice.
fn pair_spoilers_across_tokens<'a>(tokens: &[InlineToken<'a>]) -> Vec<PrimarySegment<'a>> {
    let mut text_pipes: Vec<(usize, usize)> = Vec::new();
    for (tok_idx, tok) in tokens.iter().enumerate() {
        if let InlineToken::Text { text: s, .. } = tok {
            let bytes = s.as_bytes();
            let mut i = 0;
            while i < bytes.len() {
                if bytes[i] == b'\\' && i + 1 < bytes.len() && matches!(bytes[i + 1], b'\\' | b'|')
                {
                    i += 2;
                } else if i + 1 < bytes.len() && bytes[i] == b'|' && bytes[i + 1] == b'|' {
                    text_pipes.push((tok_idx, i));
                    i += 2;
                } else {
                    i += 1;
                }
            }
        }
    }

    if text_pipes.len() < 2 {
        return tokens
            .iter()
            .map(|tok| match tok {
                InlineToken::Text { start, text } => PrimarySegment::Text {
                    start: *start,
                    text,
                },
                InlineToken::Code { code, .. } => PrimarySegment::Code(code.clone()),
            })
            .collect();
    }

    let mut segments: Vec<PrimarySegment<'a>> = Vec::new();
    let mut pipe_cursor = 0;
    let mut tok_idx = 0;
    let mut byte_pos = 0;
    let mut seg_start = 0;

    while tok_idx < tokens.len() {
        match &tokens[tok_idx] {
            InlineToken::Code { code, .. } => {
                segments.push(PrimarySegment::Code(code.clone()));
                tok_idx += 1;
                byte_pos = 0;
                seg_start = 0;
            }
            InlineToken::Text {
                start: tok_start,
                text: s,
            } => {
                while pipe_cursor < text_pipes.len()
                    && text_pipes[pipe_cursor] < (tok_idx, byte_pos)
                {
                    pipe_cursor += 1;
                }
                let Some(&(pipe_tok, open_off)) = text_pipes.get(pipe_cursor) else {
                    if seg_start < s.len() {
                        segments.push(PrimarySegment::Text {
                            start: *tok_start + seg_start,
                            text: &s[seg_start..],
                        });
                    }
                    tok_idx += 1;
                    byte_pos = 0;
                    seg_start = 0;
                    continue;
                };
                if pipe_tok != tok_idx {
                    if seg_start < s.len() {
                        segments.push(PrimarySegment::Text {
                            start: *tok_start + seg_start,
                            text: &s[seg_start..],
                        });
                    }
                    tok_idx += 1;
                    byte_pos = 0;
                    seg_start = 0;
                    continue;
                }

                let Some(&(close_tok, close_off)) = text_pipes.get(pipe_cursor + 1) else {
                    // Unmatched trailing `||`: emit rest of this text token literally.
                    if seg_start < s.len() {
                        segments.push(PrimarySegment::Text {
                            start: *tok_start + seg_start,
                            text: &s[seg_start..],
                        });
                    }
                    tok_idx += 1;
                    byte_pos = 0;
                    seg_start = 0;
                    pipe_cursor += 1;
                    continue;
                };

                if close_tok == tok_idx && close_off == open_off + 2 {
                    // Empty `||||`: keep it contiguous inside the current literal text slice so
                    // it never skews the parity of subsequent `||...||` spoilers.
                    byte_pos = close_off + 2;
                    pipe_cursor += 2;
                    if byte_pos >= s.len() {
                        if seg_start < s.len() {
                            segments.push(PrimarySegment::Text {
                                start: *tok_start + seg_start,
                                text: &s[seg_start..],
                            });
                        }
                        tok_idx += 1;
                        byte_pos = 0;
                        seg_start = 0;
                    }
                    continue;
                }

                if open_off > seg_start {
                    segments.push(PrimarySegment::Text {
                        start: *tok_start + seg_start,
                        text: &s[seg_start..open_off],
                    });
                }

                let mut spoiler_buf = String::new();
                if close_tok == tok_idx {
                    spoiler_buf.push_str(&s[open_off + 2..close_off]);
                } else {
                    spoiler_buf.push_str(&s[open_off + 2..]);
                    for mid_tok in &tokens[(tok_idx + 1)..close_tok] {
                        match mid_tok {
                            InlineToken::Text { text: mid_s, .. } => spoiler_buf.push_str(mid_s),
                            InlineToken::Code { raw, .. } => spoiler_buf.push_str(raw),
                        }
                    }
                    if let InlineToken::Text { text: close_s, .. } = tokens[close_tok] {
                        spoiler_buf.push_str(&close_s[..close_off]);
                    }
                }

                segments.push(PrimarySegment::Spoiler(spoiler_buf));

                tok_idx = close_tok;
                byte_pos = close_off + 2;
                seg_start = byte_pos;
                pipe_cursor += 2;
                if let InlineToken::Text { text: close_s, .. } = tokens[tok_idx]
                    && byte_pos >= close_s.len()
                {
                    tok_idx += 1;
                    byte_pos = 0;
                    seg_start = 0;
                }
            }
        }
    }

    segments
}

/// Pre-indexed monotonic lookup for closing delimiters to guarantee O(N) worst-case runtime
/// even on adversarial inputs with thousands of unmatched `*`, `~`, `|`, `[`, or `<u>` tokens.
struct DelimiterIndex {
    double_star: Vec<usize>,
    single_star: Vec<usize>,
    double_tilde: Vec<usize>,
    close_u: Vec<usize>,
    close_bracket_open_paren: Vec<usize>,
    /// Balanced matching `)` byte offset for each `close_bracket_open_paren` opener (with zero
    /// whitespace/control chars in between), precomputed in O(N) via a paren stack.
    matching_close_paren: Vec<Option<usize>>,
    newlines: Vec<usize>,
    open_brackets: Vec<usize>,
    c_double_star: usize,
    c_single_star: usize,
    c_double_tilde: usize,
    c_close_u: usize,
    c_bracket_paren: usize,
    c_newlines_italic: usize,
    c_newlines_link: usize,
    c_open_brackets: usize,
}

fn is_backslash_escaped(bytes: &[u8], pos: usize) -> bool {
    let mut backslashes = 0usize;
    let mut k = pos;
    while k > 0 && bytes[k - 1] == b'\\' {
        backslashes += 1;
        k -= 1;
    }
    backslashes % 2 == 1
}

impl DelimiterIndex {
    fn build(text: &str) -> Self {
        let bytes = text.as_bytes();
        let mut idx = Self {
            double_star: Vec::new(),
            single_star: Vec::new(),
            double_tilde: Vec::new(),
            close_u: Vec::new(),
            close_bracket_open_paren: Vec::new(),
            matching_close_paren: Vec::new(),
            newlines: Vec::new(),
            open_brackets: Vec::new(),
            c_double_star: 0,
            c_single_star: 0,
            c_double_tilde: 0,
            c_close_u: 0,
            c_bracket_paren: 0,
            c_newlines_italic: 0,
            c_newlines_link: 0,
            c_open_brackets: 0,
        };
        // Pass 1: index link-relevant tokens (ignoring backslash-escaped `[` and `]`) and
        // precompute balanced matching `)` for every `](` opener within whitespace-free runs.
        let mut paren_stack: Vec<Option<usize>> = Vec::new();
        let mut pending_bp_idx: Option<usize> = None;
        for (i, ch) in text.char_indices() {
            if ch.is_whitespace() || ch.is_control() {
                paren_stack.clear();
                pending_bp_idx = None;
                if ch == '\n' {
                    idx.newlines.push(i);
                }
                continue;
            }
            match ch {
                '[' if !is_backslash_escaped(bytes, i) => idx.open_brackets.push(i),
                ']' if i + 1 < bytes.len()
                    && bytes[i + 1] == b'('
                    && !is_backslash_escaped(bytes, i) =>
                {
                    let bp_idx = idx.close_bracket_open_paren.len();
                    idx.close_bracket_open_paren.push(i);
                    idx.matching_close_paren.push(None);
                    pending_bp_idx = Some(bp_idx);
                }
                '(' if !is_backslash_escaped(bytes, i) => {
                    paren_stack.push(pending_bp_idx.take());
                }
                ')' if !is_backslash_escaped(bytes, i) => {
                    pending_bp_idx = None;
                    if let Some(Some(bp_idx)) = paren_stack.pop() {
                        idx.matching_close_paren[bp_idx] = Some(i);
                    }
                }
                _ => {
                    pending_bp_idx = None;
                }
            }
        }
        // Pass 2: precompute disjoint valid Markdown link spans in O(N) so inline style
        // delimiters inside `[label](url)` (e.g. `*[Docs](https://example.com/docs/*)*`)
        // cannot prematurely close an enclosing style span (CommonMark link precedence).
        let mut link_spans: Vec<(usize, usize)> = Vec::new();
        let mut lp = 0usize;
        while lp < bytes.len() {
            if bytes[lp] == b'['
                && let Some((_, _, link_end)) =
                    try_parse_markdown_link_at(text, &mut idx, lp, bytes.len())
            {
                link_spans.push((lp, link_end));
                lp = link_end;
                continue;
            }
            lp += 1;
        }
        idx.c_bracket_paren = 0;
        idx.c_newlines_link = 0;
        idx.c_open_brackets = 0;

        // Pass 3: index style delimiters outside valid Markdown link spans.
        let mut ls = 0usize;
        let mut i = 0;
        while i < bytes.len() {
            while ls < link_spans.len() && link_spans[ls].1 <= i {
                ls += 1;
            }
            if ls < link_spans.len() && i >= link_spans[ls].0 {
                i = link_spans[ls].1;
                continue;
            }
            match bytes[i] {
                b'*' => {
                    if i + 1 < bytes.len() && bytes[i + 1] == b'*' {
                        idx.double_star.push(i);
                        i += 2;
                        continue;
                    } else {
                        idx.single_star.push(i);
                    }
                }
                b'~' if i + 1 < bytes.len() && bytes[i + 1] == b'~' => {
                    idx.double_tilde.push(i);
                    i += 2;
                    continue;
                }
                b'<' if i + 4 <= bytes.len() && bytes[i..i + 4].eq_ignore_ascii_case(b"</u>") => {
                    idx.close_u.push(i);
                    i += 4;
                    continue;
                }
                _ => {}
            }
            i += 1;
        }
        idx
    }

    fn next_pos(positions: &[usize], cursor: &mut usize, min_offset: usize) -> Option<usize> {
        while *cursor < positions.len() && positions[*cursor] < min_offset {
            *cursor += 1;
        }
        positions.get(*cursor).copied()
    }

    /// Returns true in amortized O(1) if any pre-indexed position falls in `[start, end)`.
    fn any_in_range(positions: &[usize], cursor: &mut usize, start: usize, end: usize) -> bool {
        Self::next_pos(positions, cursor, start).is_some_and(|p| p < end)
    }
}

#[allow(clippy::too_many_arguments)]
fn parse_non_code_inline(
    text: &str,
    base_offset: usize,
    mentions: &[(usize, usize, &str)],
    mention_cursor: &mut usize,
    quote_state: &mut QuoteState,
    followed_by_inline: bool,
    mut prose_out: Option<&mut ProseCollector>,
) -> (Vec<InlineSpan>, bool) {
    let bytes = text.as_bytes();
    let mut index = DelimiterIndex::build(text);
    let mut spans: Vec<InlineSpan> = Vec::new();
    let mut plain_start = 0usize;
    let mut has_explicit = false;
    let mut i = 0;

    while i < bytes.len() {
        // 1. Bold: `**text**`
        if i + 2 <= bytes.len() && &bytes[i..i + 2] == b"**" {
            let content_start = i + 2;
            if let Some(close) = DelimiterIndex::next_pos(
                &index.double_star,
                &mut index.c_double_star,
                content_start,
            ) {
                let inner = &text[content_start..close];
                if !inner.is_empty() && !inner.starts_with(' ') && !inner.ends_with(' ') {
                    if i > plain_start {
                        push_autolinked_text_with_mentions(
                            &mut spans,
                            &text[plain_start..i],
                            base_offset + plain_start,
                            mentions,
                            mention_cursor,
                            &mut has_explicit,
                            quote_state,
                            true,
                            prose_out.as_deref_mut(),
                        );
                    }
                    push_styled_text_with_mentions(
                        &mut spans,
                        text,
                        content_start,
                        close,
                        base_offset,
                        HtmlStyle::Bold,
                        &mut index,
                        mentions,
                        mention_cursor,
                        quote_state,
                        prose_out.as_deref_mut(),
                    );
                    has_explicit = true;
                    i = close + 2;
                    plain_start = i;
                    continue;
                }
            }
            i += 2;
            continue;
        }

        // 2. Strikethrough: `~~text~~`
        if i + 2 <= bytes.len() && &bytes[i..i + 2] == b"~~" {
            let content_start = i + 2;
            if let Some(close) = DelimiterIndex::next_pos(
                &index.double_tilde,
                &mut index.c_double_tilde,
                content_start,
            ) {
                let inner = &text[content_start..close];
                if !inner.is_empty() && !inner.starts_with(' ') && !inner.ends_with(' ') {
                    if i > plain_start {
                        push_autolinked_text_with_mentions(
                            &mut spans,
                            &text[plain_start..i],
                            base_offset + plain_start,
                            mentions,
                            mention_cursor,
                            &mut has_explicit,
                            quote_state,
                            true,
                            prose_out.as_deref_mut(),
                        );
                    }
                    push_styled_text_with_mentions(
                        &mut spans,
                        text,
                        content_start,
                        close,
                        base_offset,
                        HtmlStyle::Strikethrough,
                        &mut index,
                        mentions,
                        mention_cursor,
                        quote_state,
                        prose_out.as_deref_mut(),
                    );
                    has_explicit = true;
                    i = close + 2;
                    plain_start = i;
                    continue;
                }
            }
            i += 2;
            continue;
        }

        // 3. Underline: `<u>text</u>`
        if i + 3 <= bytes.len() && bytes[i..i + 3].eq_ignore_ascii_case(b"<u>") {
            let content_start = i + 3;
            if let Some(close) =
                DelimiterIndex::next_pos(&index.close_u, &mut index.c_close_u, content_start)
            {
                let inner = &text[content_start..close];
                if !inner.is_empty() {
                    if i > plain_start {
                        push_autolinked_text_with_mentions(
                            &mut spans,
                            &text[plain_start..i],
                            base_offset + plain_start,
                            mentions,
                            mention_cursor,
                            &mut has_explicit,
                            quote_state,
                            true,
                            prose_out.as_deref_mut(),
                        );
                    }
                    push_styled_text_with_mentions(
                        &mut spans,
                        text,
                        content_start,
                        close,
                        base_offset,
                        HtmlStyle::Underline,
                        &mut index,
                        mentions,
                        mention_cursor,
                        quote_state,
                        prose_out.as_deref_mut(),
                    );
                    has_explicit = true;
                    i = close + 4;
                    plain_start = i;
                    continue;
                }
            }
            i += 3;
            continue;
        }

        // 5. Italic: `*text*` (single asterisk, not whitespace-padded, same line)
        if bytes[i] == b'*' {
            let content_start = i + 1;
            if let Some(close) = DelimiterIndex::next_pos(
                &index.single_star,
                &mut index.c_single_star,
                content_start,
            ) {
                let has_nl = DelimiterIndex::any_in_range(
                    &index.newlines,
                    &mut index.c_newlines_italic,
                    content_start,
                    close,
                );
                let inner = &text[content_start..close];
                if !inner.is_empty() && !inner.starts_with(' ') && !inner.ends_with(' ') && !has_nl
                {
                    if i > plain_start {
                        push_autolinked_text_with_mentions(
                            &mut spans,
                            &text[plain_start..i],
                            base_offset + plain_start,
                            mentions,
                            mention_cursor,
                            &mut has_explicit,
                            quote_state,
                            true,
                            prose_out.as_deref_mut(),
                        );
                    }
                    push_styled_text_with_mentions(
                        &mut spans,
                        text,
                        content_start,
                        close,
                        base_offset,
                        HtmlStyle::Italic,
                        &mut index,
                        mentions,
                        mention_cursor,
                        quote_state,
                        prose_out.as_deref_mut(),
                    );
                    has_explicit = true;
                    i = close + 1;
                    plain_start = i;
                    continue;
                }
            }
            i += 1;
            continue;
        }

        // 6. Markdown link: `[label](https://...)` (amortized O(1) range checks via DelimiterIndex)
        if bytes[i] == b'[' {
            if let Some((label, raw_url, link_end)) =
                try_parse_markdown_link_at(text, &mut index, i, bytes.len())
            {
                if i > plain_start {
                    push_autolinked_text_with_mentions(
                        &mut spans,
                        &text[plain_start..i],
                        base_offset + plain_start,
                        mentions,
                        mention_cursor,
                        &mut has_explicit,
                        quote_state,
                        true,
                        prose_out.as_deref_mut(),
                    );
                }
                if let Some(out) = prose_out.as_deref_mut() {
                    out.markdown_link_spans
                        .push((base_offset + i, base_offset + link_end));
                }
                let url = unescape_commonmark_ascii_punctuation(raw_url);
                quote_state.prev_char_alnum = label
                    .chars()
                    .next_back()
                    .is_some_and(|ch| ch.is_alphanumeric());
                spans.push(InlineSpan::Link {
                    label: format_anti_spoof_label(label, &url),
                    url,
                });
                has_explicit = true;
                i = link_end;
                plain_start = i;
                continue;
            }
            i += 1;
            continue;
        }

        let ch = text[i..].chars().next().unwrap();
        i += ch.len_utf8();
    }

    if plain_start < bytes.len() {
        push_autolinked_text_with_mentions(
            &mut spans,
            &text[plain_start..],
            base_offset + plain_start,
            mentions,
            mention_cursor,
            &mut has_explicit,
            quote_state,
            followed_by_inline,
            prose_out,
        );
    }
    (spans, has_explicit)
}

fn unescape_commonmark_ascii_punctuation(s: &str) -> String {
    if !s.contains('\\') {
        return s.to_string();
    }
    let mut out = String::with_capacity(s.len());
    let mut chars = s.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '\\'
            && let Some(&next) = chars.peek()
            && next.is_ascii_punctuation()
        {
            out.push(next);
            chars.next();
            continue;
        }
        out.push(c);
    }
    out
}

/// O(1) scheme check inspecting at most 16 leading bytes of `raw_url` (with CommonMark §2.4
/// ASCII-punctuation unescaping) so rejected Markdown link candidates never scan the full slice.
fn has_safe_unescaped_markdown_scheme(raw_url: &str) -> bool {
    let bytes = raw_url.as_bytes();
    let mut prefix = [0u8; 8];
    let mut len = 0usize;
    let mut i = 0usize;
    while i < bytes.len() && len < 8 {
        if bytes[i] == b'\\' && i + 1 < bytes.len() && bytes[i + 1].is_ascii_punctuation() {
            prefix[len] = bytes[i + 1];
            len += 1;
            i += 2;
        } else {
            prefix[len] = bytes[i];
            len += 1;
            i += 1;
        }
    }
    if len == 8 && prefix[..8].eq_ignore_ascii_case(b"https://") && i < bytes.len() {
        return true;
    }
    if len >= 7
        && (prefix[..7].eq_ignore_ascii_case(b"http://")
            || prefix[..7].eq_ignore_ascii_case(b"mailto:"))
        && (len > 7 || i < bytes.len())
    {
        return true;
    }
    false
}

fn try_parse_markdown_link_at<'a>(
    text: &'a str,
    index: &mut DelimiterIndex,
    open_bracket: usize,
    limit: usize,
) -> Option<(&'a str, &'a str, usize)> {
    if is_backslash_escaped(text.as_bytes(), open_bracket) {
        return None;
    }
    let label_start = open_bracket + 1;
    let bracket_pos = DelimiterIndex::next_pos(
        &index.close_bracket_open_paren,
        &mut index.c_bracket_paren,
        label_start,
    )?;
    if bracket_pos >= limit {
        return None;
    }
    let has_nl = DelimiterIndex::any_in_range(
        &index.newlines,
        &mut index.c_newlines_link,
        label_start,
        bracket_pos,
    );
    let has_nested_open = DelimiterIndex::any_in_range(
        &index.open_brackets,
        &mut index.c_open_brackets,
        label_start,
        bracket_pos,
    );
    let label = &text[label_start..bracket_pos];
    if label.is_empty() || has_nl || has_nested_open {
        return None;
    }
    let url_start = bracket_pos + 2;
    let paren_pos = index.matching_close_paren[index.c_bracket_paren]?;
    if paren_pos >= limit {
        return None;
    }
    let raw_url = &text[url_start..paren_pos];
    if !has_safe_unescaped_markdown_scheme(raw_url) {
        return None;
    }
    Some((label, raw_url, paren_pos + 1))
}

#[allow(clippy::too_many_arguments)]
fn push_styled_text_with_mentions(
    spans: &mut Vec<InlineSpan>,
    text: &str,
    content_start: usize,
    close: usize,
    base_offset: usize,
    style: HtmlStyle,
    index: &mut DelimiterIndex,
    mentions: &[(usize, usize, &str)],
    mention_cursor: &mut usize,
    quote_state: &mut QuoteState,
    mut prose_out: Option<&mut ProseCollector>,
) {
    let bytes = text.as_bytes();
    let mut seg_start = content_start;
    let mut j = content_start;
    while j < close {
        if bytes[j] == b'[' {
            if let Some((label, raw_url, link_end)) =
                try_parse_markdown_link_at(text, index, j, close)
            {
                if j > seg_start {
                    push_styled_plain_segment(
                        spans,
                        &text[seg_start..j],
                        base_offset + seg_start,
                        style,
                        mentions,
                        mention_cursor,
                        quote_state,
                        prose_out.as_deref_mut(),
                    );
                }
                if let Some(out) = prose_out.as_deref_mut() {
                    out.markdown_link_spans
                        .push((base_offset + j, base_offset + link_end));
                }
                let url = unescape_commonmark_ascii_punctuation(raw_url);
                quote_state.prev_char_alnum = label
                    .chars()
                    .next_back()
                    .is_some_and(|ch| ch.is_alphanumeric());
                spans.push(style.into_styled_link(format_anti_spoof_label(label, &url), url));
                j = link_end;
                seg_start = j;
                continue;
            }
            j += 1;
            continue;
        }
        let ch = text[j..close].chars().next().unwrap();
        j += ch.len_utf8();
    }
    if seg_start < close {
        push_styled_plain_segment(
            spans,
            &text[seg_start..close],
            base_offset + seg_start,
            style,
            mentions,
            mention_cursor,
            quote_state,
            prose_out,
        );
    }
}

#[allow(clippy::too_many_arguments)]
fn push_styled_plain_segment(
    spans: &mut Vec<InlineSpan>,
    inner: &str,
    inner_start: usize,
    style: HtmlStyle,
    mentions: &[(usize, usize, &str)],
    mention_cursor: &mut usize,
    quote_state: &mut QuoteState,
    prose_out: Option<&mut ProseCollector>,
) {
    // Always scan URL tokens inside styled text so quote-state propagation matches 100% between
    // rendering (`prose_out.is_none()`) and edit validation (`prose_out.is_some()`).
    let url_tokens = scan_url_tokens_with_quote(inner, quote_state, false);
    if let Some(out) = prose_out {
        out.intervals.push((inner_start, inner_start + inner.len()));
        for &(u_s, u_t, _) in &url_tokens {
            out.bare_url_spans
                .push((inner_start + u_s, inner_start + u_t));
        }
    }
    if mentions.is_empty() {
        spans.push(style.into_span(inner.to_string()));
        return;
    }
    let inner_end = inner_start + inner.len();
    while *mention_cursor < mentions.len() && mentions[*mention_cursor].1 <= inner_start {
        *mention_cursor += 1;
    }
    let strictly_inside_url = |rel: usize| -> bool {
        let u_idx = url_tokens.partition_point(|&(s, _, _)| s < rel);
        u_idx > 0 && rel < url_tokens[u_idx - 1].1
    };
    let mut local_cursor = 0usize;
    while *mention_cursor < mentions.len() && mentions[*mention_cursor].0 < inner_end {
        let (ms, me, _) = mentions[*mention_cursor];
        if ms >= inner_start && me <= inner_end {
            let chain_start_idx = *mention_cursor;
            let chain_rel_s = ms - inner_start;
            let mut chain_rel_e = me - inner_start;
            let mut chain_end_idx = chain_start_idx + 1;
            while chain_end_idx < mentions.len() {
                let (next_ms, next_me, _) = mentions[chain_end_idx];
                if next_ms >= inner_start
                    && next_me <= inner_end
                    && next_ms - inner_start == chain_rel_e
                    && strictly_inside_url(chain_rel_e)
                {
                    chain_rel_e = next_me - inner_start;
                    chain_end_idx += 1;
                } else {
                    break;
                }
            }
            if !strictly_inside_url(chain_rel_s) && !strictly_inside_url(chain_rel_e) {
                for &(c_ms, c_me, c_url) in &mentions[chain_start_idx..chain_end_idx] {
                    let rel_s = c_ms - inner_start;
                    let rel_e = c_me - inner_start;
                    if rel_s > local_cursor {
                        spans.push(style.into_span(inner[local_cursor..rel_s].to_string()));
                    }
                    spans.push(
                        style.into_styled_link(inner[rel_s..rel_e].to_string(), c_url.to_string()),
                    );
                    local_cursor = rel_e;
                }
            }
            *mention_cursor = chain_end_idx;
        } else if me <= inner_end {
            *mention_cursor += 1;
        } else {
            break;
        }
    }
    if local_cursor < inner.len() {
        spans.push(style.into_span(inner[local_cursor..].to_string()));
    }
}

fn push_autolinked_text(spans: &mut Vec<InlineSpan>, text: &str) {
    let mut cursor = 0usize;
    let mut unused = false;
    let mut quote_state = QuoteState::default();
    push_autolinked_text_with_mentions(
        spans,
        text,
        0,
        &[],
        &mut cursor,
        &mut unused,
        &mut quote_state,
        false,
        None,
    );
}

/// Auto-links bare `https://...` and `http://...` URLs and emits exact composer-bound mention /
/// preserved-link ranges strictly inside surviving plain-text runs in strict O(N + M).
///
/// A range `[ms..me)` inside `[base_offset..base_offset + text.len()]` is accepted iff neither
/// `ms` nor `me` falls strictly inside any `http://`, `https://`, or `mailto:` URL token's
/// `(url_start, trimmed_url_end)` — matching `check_markdown_prose_ranges` and
/// `push_styled_text_with_mentions` algebraically so preserved links with trailing punctuation
/// or multi-word labels keep their original `href`, while substrings inside URLs and stale
/// truncated prefixes on extended URLs (at the start or end of a label) are rejected.
#[allow(clippy::too_many_arguments)]
fn push_autolinked_text_with_mentions(
    spans: &mut Vec<InlineSpan>,
    text: &str,
    base_offset: usize,
    mentions: &[(usize, usize, &str)],
    mention_cursor: &mut usize,
    has_explicit: &mut bool,
    quote_state: &mut QuoteState,
    followed_by_inline: bool,
    mut prose_out: Option<&mut ProseCollector>,
) {
    if text.is_empty() {
        return;
    }
    if let Some(out) = prose_out.as_deref_mut() {
        out.intervals.push((base_offset, base_offset + text.len()));
    }

    // Pass 1: find all sorted, disjoint `http://`, `https://`, and `mailto:` URL tokens in O(N).
    let url_tokens = scan_url_tokens_with_quote(text, quote_state, followed_by_inline);
    let mut bare_http_urls: Vec<(usize, usize)> = Vec::new();
    for &(u_s, u_t, is_autolink_http) in &url_tokens {
        if let Some(out) = prose_out.as_deref_mut() {
            out.bare_url_spans
                .push((base_offset + u_s, base_offset + u_t));
        }
        if is_autolink_http {
            bare_http_urls.push((u_s, u_t));
        }
    }

    // Pass 2: merge surviving mentions/preserved-links and uncovered bare HTTP(S) URLs in O(N + M).
    let mut cursor = 0usize;
    let mut bu_idx = 0usize;

    if !mentions.is_empty() {
        let run_end = base_offset + text.len();
        while *mention_cursor < mentions.len() && mentions[*mention_cursor].1 <= base_offset {
            *mention_cursor += 1;
        }
        let strictly_inside_url = |rel: usize| -> bool {
            let u_idx = url_tokens.partition_point(|&(s, _, _)| s < rel);
            u_idx > 0 && rel < url_tokens[u_idx - 1].1
        };
        while *mention_cursor < mentions.len() && mentions[*mention_cursor].0 < run_end {
            let (ms, me, _) = mentions[*mention_cursor];
            if ms >= base_offset && me <= run_end {
                let chain_start_idx = *mention_cursor;
                let chain_rel_s = ms - base_offset;
                let mut chain_rel_e = me - base_offset;
                let mut chain_end_idx = chain_start_idx + 1;
                while chain_end_idx < mentions.len() {
                    let (next_ms, next_me, _) = mentions[chain_end_idx];
                    if next_ms >= base_offset
                        && next_me <= run_end
                        && next_ms - base_offset == chain_rel_e
                        && strictly_inside_url(chain_rel_e)
                    {
                        chain_rel_e = next_me - base_offset;
                        chain_end_idx += 1;
                    } else {
                        break;
                    }
                }
                if !strictly_inside_url(chain_rel_s) && !strictly_inside_url(chain_rel_e) {
                    while bu_idx < bare_http_urls.len() && bare_http_urls[bu_idx].1 <= chain_rel_s {
                        let (u_s, u_t) = bare_http_urls[bu_idx];
                        if u_s > cursor {
                            push_text_span(spans, text[cursor..u_s].to_string());
                        }
                        spans.push(InlineSpan::Link {
                            label: text[u_s..u_t].to_string(),
                            url: text[u_s..u_t].to_string(),
                        });
                        cursor = u_t;
                        bu_idx += 1;
                    }
                    for &(c_ms, c_me, c_url) in &mentions[chain_start_idx..chain_end_idx] {
                        let rel_s = c_ms - base_offset;
                        let rel_e = c_me - base_offset;
                        if rel_s > cursor {
                            push_text_span(spans, text[cursor..rel_s].to_string());
                        }
                        spans.push(InlineSpan::Link {
                            label: text[rel_s..rel_e].to_string(),
                            url: c_url.to_string(),
                        });
                        *has_explicit = true;
                        cursor = rel_e;
                    }
                    // Any bare HTTP(S) URL starting before `chain_rel_e` is completely covered
                    // because `strictly_inside_url(chain_rel_e)` is false (`u_t <= chain_rel_e`).
                    while bu_idx < bare_http_urls.len() && bare_http_urls[bu_idx].0 < chain_rel_e {
                        bu_idx += 1;
                    }
                }
                *mention_cursor = chain_end_idx;
            } else if me <= run_end {
                // Mention began before this plain-text run (e.g. overlapped a protected span): skip.
                *mention_cursor += 1;
            } else {
                // Mention extends past this plain-text run into a protected/formatted span: stop here.
                break;
            }
        }
    }

    for &(u_s, u_t) in &bare_http_urls[bu_idx..] {
        if u_s > cursor {
            push_text_span(spans, text[cursor..u_s].to_string());
        }
        spans.push(InlineSpan::Link {
            label: text[u_s..u_t].to_string(),
            url: text[u_s..u_t].to_string(),
        });
        cursor = u_t;
    }

    if cursor < text.len() {
        push_text_span(spans, text[cursor..].to_string());
    }
}

fn next_pos_at_or_after(positions: &[usize], offset: usize) -> Option<usize> {
    let idx = positions.partition_point(|&p| p < offset);
    positions.get(idx).copied()
}

#[derive(Default)]
struct QuoteState {
    in_single_quote: bool,
    /// Set when an open single quote may have been closed by an interior plural possessive
    /// (`parents' files`) so a subsequent `',https://...` URL list separator still splits cleanly
    /// while unambiguous closures (`'ok'`) do not affect later unquoted URLs.
    ambiguous_possessive_close: bool,
    /// Whether the last rendered character immediately preceding the current position (including
    /// across style boundaries such as `**O**'Connor`) was alphanumeric.
    prev_char_alnum: bool,
}

fn is_url_hard_delim(ch: char) -> bool {
    ch.is_whitespace() || ch.is_control() || matches!(ch, '<' | '>' | '"' | ')' | ']')
}

fn is_sep_before_url(rest: &str) -> bool {
    let Some('.' | ',' | ';' | ':' | '!' | '?') = rest.chars().next() else {
        return false;
    };
    let tail = &rest[1..];
    let sep_target = tail
        .strip_prefix('\'')
        .unwrap_or(tail)
        .trim_start_matches(['(', '[']);
    (sep_target.len() > 8 && sep_target.as_bytes()[..8].eq_ignore_ascii_case(b"https://"))
        || (sep_target.len() > 7
            && (sep_target.as_bytes()[..7].eq_ignore_ascii_case(b"http://")
                || sep_target.as_bytes()[..7].eq_ignore_ascii_case(b"mailto:")))
}

fn is_closing_punct_or_delim(rest: &str) -> bool {
    match rest.chars().next() {
        None => true,
        Some(n) if is_url_hard_delim(n) => true,
        Some('.' | ',' | ';' | ':' | '!' | '?') => {
            let tail = &rest[1..];
            tail.chars().next().is_none_or(is_url_hard_delim) || is_sep_before_url(rest)
        }
        Some(_) => false,
    }
}

fn is_closing_wrapper_boundary(after_close: &str) -> bool {
    is_closing_punct_or_delim(after_close)
        || (after_close.starts_with('\'') && is_closing_punct_or_delim(&after_close[1..]))
}

fn advance_single_quote_state(state: &mut QuoteState, slice: &str, followed_by_inline: bool) {
    let bytes = slice.as_bytes();
    for (k, ch) in slice.char_indices() {
        if ch == '\n' || ch == '\r' {
            state.in_single_quote = false;
            state.ambiguous_possessive_close = false;
            state.prev_char_alnum = false;
            continue;
        }
        if ch == '\'' {
            let next_ch = slice[k + 1..].chars().next();
            if !state.in_single_quote {
                // Ignore contractions/possessives (`don't`, `parents'`, `**O**'Connor`) and
                // 2-digit decade abbreviations (`'90s`, `'00s`) so they never falsely open a
                // single-quoted URL context, while still allowing quoted phrases starting with
                // numbers (`'2026 docs: https://...'`).
                let is_decade_abbrev = {
                    let ab = &bytes[k + 1..];
                    ab.len() >= 3
                        && ab[0].is_ascii_digit()
                        && ab[1].is_ascii_digit()
                        && ab[2].eq_ignore_ascii_case(&b's')
                        && slice[k + 4..]
                            .chars()
                            .next()
                            .is_none_or(|c| !c.is_alphanumeric())
                };
                let valid_open_next = match next_ch {
                    None => followed_by_inline,
                    Some(c) => !c.is_whitespace() && !c.is_control() && !is_decade_abbrev,
                };
                if !state.prev_char_alnum && valid_open_next {
                    state.in_single_quote = true;
                    state.ambiguous_possessive_close = false;
                }
            } else if !(next_ch.is_none() && followed_by_inline)
                && is_closing_punct_or_delim(&slice[k + 1..])
            {
                let looks_like_plural_possessive = k >= 2
                    && bytes[k - 1].eq_ignore_ascii_case(&b's')
                    && bytes[k - 2].is_ascii_alphabetic()
                    && next_ch.is_some_and(|c| c.is_whitespace());
                state.in_single_quote = false;
                state.ambiguous_possessive_close = looks_like_plural_possessive;
            }
            state.prev_char_alnum = false;
        } else {
            state.prev_char_alnum = ch.is_alphanumeric();
        }
    }
}

/// Scans `text` in strict O(N) for sorted, disjoint `(start, trimmed_end, is_autolink_http)` URL
/// tokens matching `http://`, `https://`, or `mailto:` (case-insensitive for boundary protection;
/// `is_autolink_http` is true only for lowercase `http://` / `https://` to preserve bare-URL
/// auto-linking semantics), while updating `quote_state` across inline prose segments.
fn scan_url_tokens_with_quote(
    text: &str,
    quote_state: &mut QuoteState,
    followed_by_inline: bool,
) -> Vec<(usize, usize, bool)> {
    let bytes = text.as_bytes();
    let mut out = Vec::new();
    let mut scan = 0usize;
    let mut q_cursor = 0usize;
    while scan < bytes.len() {
        let Some(rel_colon) = text[scan..].find(':') else {
            break;
        };
        let colon_pos = scan + rel_colon;
        let candidate = if colon_pos + 3 <= bytes.len()
            && &bytes[colon_pos..colon_pos + 3] == b"://"
        {
            if colon_pos >= 5 && bytes[colon_pos - 5..colon_pos].eq_ignore_ascii_case(b"https") {
                let exact_lower = &bytes[colon_pos - 5..colon_pos] == b"https";
                Some((colon_pos - 5, 8usize, exact_lower))
            } else if colon_pos >= 4
                && bytes[colon_pos - 4..colon_pos].eq_ignore_ascii_case(b"http")
            {
                let exact_lower = &bytes[colon_pos - 4..colon_pos] == b"http";
                Some((colon_pos - 4, 7usize, exact_lower))
            } else {
                None
            }
        } else if colon_pos >= 6 && bytes[colon_pos - 6..colon_pos].eq_ignore_ascii_case(b"mailto")
        {
            Some((colon_pos - 6, 7usize, false))
        } else {
            None
        };

        let Some((pos, scheme_len, is_autolink_http)) = candidate.filter(|&(p, _, _)| p >= scan)
        else {
            scan = colon_pos + 1;
            continue;
        };

        // Ensure URL is not glued to an ASCII alphanumeric prefix (e.g. `foohttps://...`),
        // while still allowing non-ASCII prefixes such as CJK text (`参照https://...`).
        let valid_boundary = pos == 0
            || !text[..pos]
                .chars()
                .next_back()
                .is_some_and(|c| c.is_ascii_alphanumeric());
        if !valid_boundary {
            scan = colon_pos + 1;
            continue;
        }

        if q_cursor < pos {
            advance_single_quote_state(quote_state, &text[q_cursor..pos], true);
        }

        let after = &text[pos..];
        let starts_after_paren = pos > 0 && bytes[pos - 1] == b'(';
        let starts_after_bracket = pos > 0 && bytes[pos - 1] == b'[';
        let starts_after_single_quote = {
            let mut k = pos;
            while k > 0 && matches!(bytes[k - 1], b'(' | b'[') {
                k -= 1;
            }
            k > 0 && bytes[k - 1] == b'\''
        };
        let in_quote = quote_state.in_single_quote || starts_after_single_quote;
        let allow_possessive_sep_close = quote_state.ambiguous_possessive_close;
        // Allow internal apostrophes and parens inside URLs & `mailto:` addresses (e.g.
        // `https://example.com/o'connor/next`, `https://example.com/?q=o';https://other.example/path`,
        // `https://example.com/files/parents'`, `See (https://example.com/a)b/next)`).
        // Terminate cleanly at:
        // - a matching `)` / `]` at depth 0 when preceded by `(` / `[` AND followed by a closing
        //   wrapper boundary (never mid-path like `)b/next)`), or
        // - a closing `'` when inside an opened single-quoted context (including across inline
        //   styles like `'See **chapter** (https://example.com/docs)'` and quoted phrases like
        //   `'See https://example.com/docs',https://other.example/path` or
        //   `'See parents' files at https://example.com/docs',https://other.example/path`),
        //   followed by a closing delimiter/punctuation boundary.
        let mut raw_end = after.len();
        let mut paren_depth = 0usize;
        let mut bracket_depth = 0usize;
        for (idx, c) in after.char_indices() {
            if c.is_whitespace() || c.is_control() || matches!(c, '<' | '>' | '"') {
                raw_end = idx;
                break;
            }
            if starts_after_paren {
                if c == '(' {
                    paren_depth += 1;
                } else if c == ')' {
                    if paren_depth == 0 {
                        if is_closing_wrapper_boundary(&after[idx + 1..]) {
                            raw_end = idx;
                            break;
                        }
                    } else {
                        paren_depth -= 1;
                    }
                }
            }
            if starts_after_bracket {
                if c == '[' {
                    bracket_depth += 1;
                } else if c == ']' {
                    if bracket_depth == 0 {
                        if is_closing_wrapper_boundary(&after[idx + 1..]) {
                            raw_end = idx;
                            break;
                        }
                    } else {
                        bracket_depth -= 1;
                    }
                }
            }
            if c == '\'' {
                let after_quote = &after[idx + 1..];
                if (in_quote && is_closing_punct_or_delim(after_quote))
                    || (allow_possessive_sep_close && is_sep_before_url(after_quote))
                {
                    raw_end = idx;
                    break;
                }
            }
        }
        let raw_url = &after[..raw_end];
        let trimmed_url = trim_trailing_url_punctuation(raw_url);
        if trimmed_url.len() > scheme_len && is_safe_link_url(trimmed_url) {
            let trimmed_end = pos + trimmed_url.len();
            out.push((pos, trimmed_end, is_autolink_http));
            quote_state.prev_char_alnum = trimmed_url
                .chars()
                .next_back()
                .is_some_and(|ch| ch.is_alphanumeric());
            scan = trimmed_end;
            q_cursor = trimmed_end;
        } else {
            quote_state.prev_char_alnum = raw_url
                .chars()
                .next_back()
                .is_some_and(|ch| ch.is_alphanumeric());
            scan = pos + raw_end;
            q_cursor = scan;
        }
    }
    if q_cursor < bytes.len() {
        advance_single_quote_state(quote_state, &text[q_cursor..], followed_by_inline);
    }
    out
}

/// Trims trailing sentence punctuation and unbalanced closing parens/brackets in strict O(L).
fn trim_trailing_url_punctuation(raw: &str) -> &str {
    let mut open_paren = 0usize;
    let mut close_paren = 0usize;
    let mut open_bracket = 0usize;
    let mut close_bracket = 0usize;
    for &b in raw.as_bytes() {
        match b {
            b'(' => open_paren += 1,
            b')' => close_paren += 1,
            b'[' => open_bracket += 1,
            b']' => close_bracket += 1,
            _ => {}
        }
    }

    let mut end = raw.len();
    while end > 0 {
        let ch = raw[..end].chars().next_back().unwrap();
        let strip = match ch {
            '.' | ',' | '!' | '?' | ';' | ':' => true,
            ')' if close_paren > open_paren => {
                close_paren -= 1;
                true
            }
            ']' if close_bracket > open_bracket => {
                close_bracket -= 1;
                true
            }
            _ => false,
        };
        if strip {
            end -= ch.len_utf8();
        } else {
            break;
        }
    }
    &raw[..end]
}

fn format_anti_spoof_label(label: &str, url: &str) -> String {
    let trimmed = label.trim();
    if trimmed.is_empty() {
        return url.to_string();
    }
    let lower = trimmed.to_ascii_lowercase();
    if (lower.starts_with("http://") || lower.starts_with("https://")) && trimmed != url {
        format!("{trimmed} ({url})")
    } else {
        trimmed.to_string()
    }
}

fn push_text_span(spans: &mut Vec<InlineSpan>, text: String) {
    if text.is_empty() {
        return;
    }
    if let Some(InlineSpan::Text(prev)) = spans.last_mut() {
        prev.push_str(&text);
    } else {
        spans.push(InlineSpan::Text(text));
    }
}

// ---- Matrix HTML (`org.matrix.custom.html`) Safe Parser ----

#[derive(Clone, Copy, PartialEq, Eq)]
enum ActiveStyle {
    Bold,
    Italic,
    Underline,
    Strikethrough,
}

impl ActiveStyle {
    fn index(self) -> usize {
        match self {
            Self::Bold => 0,
            Self::Italic => 1,
            Self::Underline => 2,
            Self::Strikethrough => 3,
        }
    }
}

#[derive(Clone, Copy, Default, PartialEq, Eq)]
struct LinkStyles {
    bold: bool,
    italic: bool,
    underline: bool,
    strikethrough: bool,
}

impl LinkStyles {
    fn from_depths(depths: &[usize; 4]) -> Self {
        Self {
            bold: depths[0] > 0,
            italic: depths[1] > 0,
            underline: depths[2] > 0,
            strikethrough: depths[3] > 0,
        }
    }

    fn any(self) -> bool {
        self.bold || self.italic || self.underline || self.strikethrough
    }

    fn into_span(self, label: String, url: String) -> InlineSpan {
        if self.any() {
            InlineSpan::StyledLink {
                label,
                url,
                bold: self.bold,
                italic: self.italic,
                underline: self.underline,
                strikethrough: self.strikethrough,
            }
        } else {
            InlineSpan::Link { label, url }
        }
    }
}

struct ActiveLink {
    href: String,
    outer_styles: LinkStyles,
    inner_style_depths: [usize; 4],
    segments: Vec<(String, LinkStyles)>,
    emitted_url: bool,
    had_spoiler: bool,
}

impl ActiveLink {
    fn new(href: String, outer_styles: LinkStyles) -> Self {
        Self {
            href,
            outer_styles,
            inner_style_depths: [0; 4],
            segments: Vec::new(),
            emitted_url: false,
            had_spoiler: false,
        }
    }

    fn current_styles(&self) -> LinkStyles {
        LinkStyles {
            bold: self.outer_styles.bold || self.inner_style_depths[0] > 0,
            italic: self.outer_styles.italic || self.inner_style_depths[1] > 0,
            underline: self.outer_styles.underline || self.inner_style_depths[2] > 0,
            strikethrough: self.outer_styles.strikethrough || self.inner_style_depths[3] > 0,
        }
    }

    fn push_text(&mut self, text: &str) {
        if text.is_empty() {
            return;
        }
        let styles = self.current_styles();
        if let Some((last_text, last_styles)) = self.segments.last_mut()
            && *last_styles == styles
        {
            last_text.push_str(text);
        } else {
            self.segments.push((text.to_string(), styles));
        }
    }

    fn flush_into(
        &mut self,
        cur_spans: &mut Vec<InlineSpan>,
        emit_empty_fallback: bool,
        collapse_anchor_styles: bool,
    ) {
        let mut segs = std::mem::take(&mut self.segments);
        if self.emitted_url {
            for (text, _) in segs {
                push_text_span(cur_spans, text);
            }
            return;
        }
        let mut start_idx = 0usize;
        while start_idx < segs.len() {
            let trimmed_start = segs[start_idx].0.trim_start();
            if trimmed_start.is_empty() {
                start_idx += 1;
            } else {
                if trimmed_start.len() != segs[start_idx].0.len() {
                    segs[start_idx].0 = trimmed_start.to_string();
                }
                break;
            }
        }
        let mut end_idx = segs.len();
        while end_idx > start_idx {
            let trimmed_end = segs[end_idx - 1].0.trim_end();
            if trimmed_end.is_empty() {
                end_idx -= 1;
            } else {
                if trimmed_end.len() != segs[end_idx - 1].0.len() {
                    segs[end_idx - 1].0 = trimmed_end.to_string();
                }
                break;
            }
        }
        if start_idx >= end_idx {
            if emit_empty_fallback && !self.had_spoiler {
                if collapse_anchor_styles {
                    cur_spans.push(InlineSpan::Link {
                        label: self.href.clone(),
                        url: self.href.clone(),
                    });
                } else {
                    cur_spans.push(
                        self.outer_styles
                            .into_span(self.href.clone(), self.href.clone()),
                    );
                }
                self.emitted_url = true;
            }
            return;
        }
        let active_segs = &mut segs[start_idx..end_idx];
        let full_label: String = active_segs.iter().map(|(t, _)| t.as_str()).collect();
        let lower = full_label.to_ascii_lowercase();
        let needs_anti_spoof = (lower.starts_with("http://") || lower.starts_with("https://"))
            && full_label != self.href;
        if collapse_anchor_styles {
            // For edit reconstruction, preserve the anchor's exact raw visible label (never
            // appending display-only anti-spoof ` ({href})` that could falsely bind text outside
            // the anchor), and split multi-line `<br>` anchors into per-line links so every line
            // passes single-line range validation across edits.
            if full_label.contains('\n') {
                for (line_idx, line) in full_label.split('\n').enumerate() {
                    if line_idx > 0 {
                        push_text_span(cur_spans, "\n".to_string());
                    }
                    let trimmed_line = line.trim();
                    if !trimmed_line.is_empty() {
                        cur_spans.push(InlineSpan::Link {
                            label: trimmed_line.to_string(),
                            url: self.href.clone(),
                        });
                    }
                }
            } else {
                cur_spans.push(InlineSpan::Link {
                    label: full_label,
                    url: self.href.clone(),
                });
            }
            self.emitted_url = true;
            return;
        }
        if needs_anti_spoof && let Some((last_text, _)) = active_segs.last_mut() {
            last_text.push_str(&format!(" ({})", self.href));
        }
        for (seg_text, seg_styles) in active_segs.iter_mut() {
            cur_spans.push(seg_styles.into_span(std::mem::take(seg_text), self.href.clone()));
        }
        self.emitted_url = true;
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum ActiveListKind {
    Bullet,
    Ordered(u32),
}

fn parse_matrix_html_blocks(html: &str) -> Option<Vec<RichBlock>> {
    parse_matrix_html_blocks_inner(html, false)
}

fn parse_matrix_html_blocks_inner(
    html: &str,
    collapse_anchor_styles: bool,
) -> Option<Vec<RichBlock>> {
    let mut blocks: Vec<RichBlock> = Vec::new();
    let mut cur_spans: Vec<InlineSpan> = Vec::new();
    let mut in_pre = false;
    let mut in_inline_code = false;
    let mut in_blockquote = false;
    let mut active_list: Option<(ActiveListKind, Vec<Vec<InlineSpan>>)> = None;
    let mut in_list_item = false;
    let mut outer_style_depths: [usize; 4] = [0; 4];
    let mut style_stack: Vec<ActiveStyle> = Vec::with_capacity(4);
    let mut active_style: Option<(ActiveStyle, String)> = None;
    // Track `<span data-mx-spoiler>` depth independently of `active_style` so nested
    // formatting (`<strong>`, `<em>`, `<code>`, `<a>`, nested `<span>`) never exposes
    // spoiler text before the user clicks to reveal it.
    let mut spoiler_depth: usize = 0;
    let mut spoiler_buf = String::new();
    let mut span_is_spoiler_stack: Vec<bool> = Vec::new();
    let mut pre_lang: Option<String> = None;
    let mut pre_buf = String::new();
    let mut inline_code_buf = String::new();
    let mut skip_tag_depth: usize = 0;
    let mut active_link: Option<ActiveLink> = None;

    let flush_current = |blocks: &mut Vec<RichBlock>,
                         cur_spans: &mut Vec<InlineSpan>,
                         in_blockquote: bool,
                         active_list: &mut Option<(ActiveListKind, Vec<Vec<InlineSpan>>)>,
                         in_list_item: bool| {
        if in_list_item {
            if let Some((_, items)) = active_list.as_mut()
                && spans_non_whitespace(cur_spans)
            {
                items.push(std::mem::take(cur_spans));
            } else {
                cur_spans.clear();
            }
            return;
        }
        if !spans_non_whitespace(cur_spans) {
            cur_spans.clear();
            return;
        }
        let taken = std::mem::take(cur_spans);
        if in_blockquote {
            blocks.push(RichBlock::Quote { spans: taken });
        } else {
            blocks.push(RichBlock::Paragraph { spans: taken });
        }
    };

    let flush_list =
        |blocks: &mut Vec<RichBlock>,
         active_list: &mut Option<(ActiveListKind, Vec<Vec<InlineSpan>>)>| {
            if let Some((kind, items)) = active_list.take()
                && !items.is_empty()
            {
                match kind {
                    ActiveListKind::Bullet => blocks.push(RichBlock::BulletList { items }),
                    ActiveListKind::Ordered(start) => {
                        blocks.push(RichBlock::OrderedList { start, items });
                    }
                }
            }
        };

    let flush_style = |cur_spans: &mut Vec<InlineSpan>,
                       active_style: &mut Option<(ActiveStyle, String)>| {
        if let Some((style, text)) = active_style.take()
            && !text.is_empty()
        {
            match style {
                ActiveStyle::Bold => cur_spans.push(InlineSpan::Bold(text)),
                ActiveStyle::Italic => cur_spans.push(InlineSpan::Italic(text)),
                ActiveStyle::Underline => cur_spans.push(InlineSpan::Underline(text)),
                ActiveStyle::Strikethrough => cur_spans.push(InlineSpan::Strikethrough(text)),
            }
        }
    };

    let flush_spoiler = |cur_spans: &mut Vec<InlineSpan>, spoiler_buf: &mut String| {
        if !spoiler_buf.is_empty() {
            cur_spans.push(InlineSpan::Spoiler(std::mem::take(spoiler_buf)));
        }
    };

    let mut rest = html;
    while !rest.is_empty() {
        if let Some(lt_pos) = rest.find('<') {
            if lt_pos > 0 && skip_tag_depth == 0 {
                let decoded = decode_html_entities(&rest[..lt_pos]);
                if spoiler_depth > 0 {
                    spoiler_buf.push_str(&decoded);
                } else if in_pre {
                    pre_buf.push_str(&decoded);
                } else if in_inline_code {
                    if let Some(ref mut link) = active_link {
                        link.push_text(&decoded);
                    }
                    inline_code_buf.push_str(&decoded);
                } else if let Some(ref mut link) = active_link {
                    link.push_text(&decoded);
                } else if let Some((_, ref mut buf)) = active_style {
                    buf.push_str(&decoded);
                } else {
                    push_autolinked_text(&mut cur_spans, &decoded);
                }
            }

            let after_lt = &rest[lt_pos + 1..];
            if let Some(comment_rest) = after_lt.strip_prefix("!--") {
                if let Some(end_pos) = comment_rest.find("-->") {
                    rest = &comment_rest[end_pos + 3..];
                } else {
                    break;
                }
                continue;
            }
            let Some(gt_pos) = find_html_tag_end(after_lt) else {
                if skip_tag_depth == 0 {
                    let decoded = decode_html_entities(&rest[lt_pos..]);
                    if spoiler_depth > 0 {
                        spoiler_buf.push_str(&decoded);
                    } else if in_pre {
                        pre_buf.push_str(&decoded);
                    } else if in_inline_code {
                        inline_code_buf.push_str(&decoded);
                    } else {
                        push_text_span(&mut cur_spans, decoded);
                    }
                }
                break;
            };

            let raw_tag = after_lt[..gt_pos].trim();
            rest = &after_lt[gt_pos + 1..];

            let is_closing = raw_tag.starts_with('/');
            let tag_body = raw_tag.trim_start_matches('/').trim();
            let tag_name = tag_body
                .split(|c: char| c.is_ascii_whitespace() || c == '/')
                .next()
                .unwrap_or("")
                .to_ascii_lowercase();

            if matches!(tag_name.as_str(), "script" | "style") {
                if is_closing {
                    skip_tag_depth = skip_tag_depth.saturating_sub(1);
                } else if !raw_tag.ends_with('/') {
                    skip_tag_depth += 1;
                }
                continue;
            }
            if skip_tag_depth > 0 {
                continue;
            }

            match tag_name.as_str() {
                "pre" if spoiler_depth == 0 => {
                    if !is_closing {
                        flush_style(&mut cur_spans, &mut active_style);
                        style_stack.clear();
                        outer_style_depths = [0; 4];
                        flush_current(
                            &mut blocks,
                            &mut cur_spans,
                            in_blockquote,
                            &mut active_list,
                            in_list_item,
                        );
                        flush_list(&mut blocks, &mut active_list);
                        in_list_item = false;
                        in_pre = true;
                        pre_lang = extract_language_class(tag_body);
                        pre_buf.clear();
                    } else if in_pre {
                        if !pre_buf.is_empty() {
                            let code = pre_buf.strip_suffix('\n').unwrap_or(&pre_buf).to_string();
                            blocks.push(RichBlock::CodeBlock {
                                language: pre_lang.take(),
                                code,
                            });
                            pre_buf.clear();
                        } else {
                            pre_lang = None;
                        }
                        in_pre = false;
                    }
                }
                "code" => {
                    if in_pre {
                        if !is_closing && pre_lang.is_none() {
                            pre_lang = extract_language_class(tag_body);
                        }
                    } else if spoiler_depth > 0 {
                        // Keep nested code text inside the enclosing spoiler span.
                    } else if !is_closing {
                        flush_style(&mut cur_spans, &mut active_style);
                        in_inline_code = true;
                        inline_code_buf.clear();
                    } else if in_inline_code {
                        if !inline_code_buf.is_empty() {
                            if active_link.is_none() {
                                cur_spans
                                    .push(InlineSpan::Code(std::mem::take(&mut inline_code_buf)));
                            } else {
                                inline_code_buf.clear();
                            }
                        }
                        in_inline_code = false;
                    }
                }
                "strong" | "b" | "em" | "i" | "u" | "del" | "s" | "strike"
                    if !in_pre && spoiler_depth == 0 && !in_inline_code =>
                {
                    let style = match tag_name.as_str() {
                        "strong" | "b" => ActiveStyle::Bold,
                        "em" | "i" => ActiveStyle::Italic,
                        "u" => ActiveStyle::Underline,
                        _ => ActiveStyle::Strikethrough,
                    };
                    if let Some(ref mut link) = active_link {
                        let s_idx = style.index();
                        if !is_closing {
                            link.inner_style_depths[s_idx] += 1;
                        } else {
                            link.inner_style_depths[s_idx] =
                                link.inner_style_depths[s_idx].saturating_sub(1);
                        }
                    } else if !is_closing {
                        flush_style(&mut cur_spans, &mut active_style);
                        let s_idx = style.index();
                        outer_style_depths[s_idx] += 1;
                        style_stack.push(style);
                        active_style = Some((style, String::new()));
                    } else {
                        flush_style(&mut cur_spans, &mut active_style);
                        let s_idx = style.index();
                        if outer_style_depths[s_idx] > 0 {
                            while let Some(popped) = style_stack.pop() {
                                let p_idx = popped.index();
                                outer_style_depths[p_idx] =
                                    outer_style_depths[p_idx].saturating_sub(1);
                                if popped == style {
                                    break;
                                }
                            }
                        }
                        if let Some(&top) = style_stack.last() {
                            active_style = Some((top, String::new()));
                        }
                    }
                }
                "span" => {
                    if !is_closing {
                        let is_spoiler = tag_body.to_ascii_lowercase().contains("data-mx-spoiler");
                        if !raw_tag.ends_with('/') {
                            span_is_spoiler_stack.push(is_spoiler);
                            if is_spoiler {
                                if spoiler_depth == 0 {
                                    if in_pre && !pre_buf.is_empty() {
                                        let code = pre_buf
                                            .strip_suffix('\n')
                                            .unwrap_or(&pre_buf)
                                            .to_string();
                                        blocks.push(RichBlock::CodeBlock {
                                            language: pre_lang.clone(),
                                            code,
                                        });
                                        pre_buf.clear();
                                    }
                                    flush_style(&mut cur_spans, &mut active_style);
                                    if in_inline_code && !inline_code_buf.is_empty() {
                                        if active_link.is_none() {
                                            cur_spans.push(InlineSpan::Code(std::mem::take(
                                                &mut inline_code_buf,
                                            )));
                                        } else {
                                            inline_code_buf.clear();
                                        }
                                    }
                                    if let Some(ref mut link) = active_link {
                                        link.had_spoiler = true;
                                        link.flush_into(
                                            &mut cur_spans,
                                            false,
                                            collapse_anchor_styles,
                                        );
                                    }
                                }
                                spoiler_depth += 1;
                            }
                        }
                    } else if let Some(was_spoiler) = span_is_spoiler_stack.pop()
                        && was_spoiler
                    {
                        spoiler_depth = spoiler_depth.saturating_sub(1);
                        if spoiler_depth == 0 {
                            flush_spoiler(&mut cur_spans, &mut spoiler_buf);
                            if in_pre {
                                flush_current(
                                    &mut blocks,
                                    &mut cur_spans,
                                    in_blockquote,
                                    &mut active_list,
                                    in_list_item,
                                );
                            }
                        }
                    }
                }
                "br" => {
                    if spoiler_depth > 0 {
                        spoiler_buf.push('\n');
                    } else if in_pre {
                        pre_buf.push('\n');
                    } else if in_inline_code {
                        inline_code_buf.push('\n');
                    } else if let Some(ref mut link) = active_link {
                        link.push_text("\n");
                    } else if let Some((_, ref mut buf)) = active_style {
                        buf.push('\n');
                    } else {
                        push_text_span(&mut cur_spans, "\n".to_string());
                    }
                }
                "a" => {
                    if !in_pre && spoiler_depth == 0 {
                        if !is_closing {
                            flush_style(&mut cur_spans, &mut active_style);
                            if let Some(href) = parse_anchor_href(tag_body) {
                                active_link = Some(ActiveLink::new(
                                    href,
                                    LinkStyles::from_depths(&outer_style_depths),
                                ));
                            }
                        } else if let Some(mut link) = active_link.take() {
                            link.flush_into(&mut cur_spans, true, collapse_anchor_styles);
                            if let Some(&top) = style_stack.last() {
                                active_style = Some((top, String::new()));
                            }
                        }
                    }
                }
                "blockquote" if !in_pre => {
                    flush_spoiler(&mut cur_spans, &mut spoiler_buf);
                    flush_style(&mut cur_spans, &mut active_style);
                    style_stack.clear();
                    outer_style_depths = [0; 4];
                    flush_current(
                        &mut blocks,
                        &mut cur_spans,
                        in_blockquote,
                        &mut active_list,
                        in_list_item,
                    );
                    in_blockquote = !is_closing;
                }
                "ul" if !in_pre => {
                    flush_spoiler(&mut cur_spans, &mut spoiler_buf);
                    flush_style(&mut cur_spans, &mut active_style);
                    style_stack.clear();
                    outer_style_depths = [0; 4];
                    flush_current(
                        &mut blocks,
                        &mut cur_spans,
                        in_blockquote,
                        &mut active_list,
                        in_list_item,
                    );
                    in_list_item = false;
                    if !is_closing {
                        flush_list(&mut blocks, &mut active_list);
                        active_list = Some((ActiveListKind::Bullet, Vec::new()));
                    } else {
                        flush_list(&mut blocks, &mut active_list);
                    }
                }
                "ol" if !in_pre => {
                    flush_spoiler(&mut cur_spans, &mut spoiler_buf);
                    flush_style(&mut cur_spans, &mut active_style);
                    style_stack.clear();
                    outer_style_depths = [0; 4];
                    flush_current(
                        &mut blocks,
                        &mut cur_spans,
                        in_blockquote,
                        &mut active_list,
                        in_list_item,
                    );
                    in_list_item = false;
                    if !is_closing {
                        flush_list(&mut blocks, &mut active_list);
                        let start = extract_ol_start(tag_body).unwrap_or(1);
                        active_list = Some((ActiveListKind::Ordered(start), Vec::new()));
                    } else {
                        flush_list(&mut blocks, &mut active_list);
                    }
                }
                "li" if !in_pre => {
                    flush_spoiler(&mut cur_spans, &mut spoiler_buf);
                    flush_style(&mut cur_spans, &mut active_style);
                    style_stack.clear();
                    outer_style_depths = [0; 4];
                    if !is_closing {
                        if in_list_item {
                            flush_current(
                                &mut blocks,
                                &mut cur_spans,
                                in_blockquote,
                                &mut active_list,
                                true,
                            );
                        }
                        if active_list.is_none() {
                            active_list = Some((ActiveListKind::Bullet, Vec::new()));
                        }
                        in_list_item = true;
                    } else {
                        flush_current(
                            &mut blocks,
                            &mut cur_spans,
                            in_blockquote,
                            &mut active_list,
                            true,
                        );
                        in_list_item = false;
                    }
                }
                "p" | "div" | "h1" | "h2" | "h3" | "h4" | "h5" | "h6" => {
                    if !in_pre && active_link.is_none() {
                        flush_spoiler(&mut cur_spans, &mut spoiler_buf);
                        flush_style(&mut cur_spans, &mut active_style);
                        style_stack.clear();
                        outer_style_depths = [0; 4];
                        flush_current(
                            &mut blocks,
                            &mut cur_spans,
                            in_blockquote,
                            &mut active_list,
                            in_list_item,
                        );
                    }
                }
                _ => {}
            }
        } else {
            if skip_tag_depth == 0 {
                let decoded = decode_html_entities(rest);
                if spoiler_depth > 0 {
                    spoiler_buf.push_str(&decoded);
                } else if in_pre {
                    pre_buf.push_str(&decoded);
                } else if in_inline_code {
                    inline_code_buf.push_str(&decoded);
                } else if let Some(ref mut link) = active_link {
                    link.push_text(&decoded);
                } else if let Some((_, ref mut buf)) = active_style {
                    buf.push_str(&decoded);
                } else {
                    push_autolinked_text(&mut cur_spans, &decoded);
                }
            }
            break;
        }
    }

    flush_spoiler(&mut cur_spans, &mut spoiler_buf);
    flush_style(&mut cur_spans, &mut active_style);
    if let Some(mut link) = active_link.take() {
        link.flush_into(&mut cur_spans, true, collapse_anchor_styles);
    }
    if in_inline_code && !inline_code_buf.is_empty() {
        cur_spans.push(InlineSpan::Code(inline_code_buf));
    }
    if in_pre && !pre_buf.is_empty() {
        blocks.push(RichBlock::CodeBlock {
            language: pre_lang.take(),
            code: pre_buf,
        });
    }
    flush_current(
        &mut blocks,
        &mut cur_spans,
        in_blockquote,
        &mut active_list,
        in_list_item,
    );
    flush_list(&mut blocks, &mut active_list);
    Some(blocks)
}

fn spans_non_whitespace(spans: &[InlineSpan]) -> bool {
    spans.iter().any(|s| match s {
        InlineSpan::Text(t)
        | InlineSpan::Bold(t)
        | InlineSpan::Italic(t)
        | InlineSpan::Underline(t)
        | InlineSpan::Strikethrough(t)
        | InlineSpan::Spoiler(t) => !t.trim().is_empty(),
        InlineSpan::Code(c) => !c.is_empty(),
        InlineSpan::Link { label, url } | InlineSpan::StyledLink { label, url, .. } => {
            !label.trim().is_empty() || !url.is_empty()
        }
    })
}

fn find_html_tag_end(s: &str) -> Option<usize> {
    let bytes = s.as_bytes();
    let mut quote: Option<u8> = None;
    for (idx, &b) in bytes.iter().enumerate() {
        match quote {
            Some(q) if b == q => quote = None,
            Some(_) => {}
            None if b == b'"' || b == b'\'' => quote = Some(b),
            None if b == b'>' => return Some(idx),
            None => {}
        }
    }
    None
}

fn extract_language_class(tag_body: &str) -> Option<String> {
    let lower = tag_body.to_ascii_lowercase();
    let idx = lower.find("language-")?;
    let after = &tag_body[idx + "language-".len()..];
    let raw: String = after
        .chars()
        .take_while(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '-' | '+' | '.' | '#'))
        .collect();
    sanitize_language_tag(&raw)
}

fn extract_ol_start(tag_body: &str) -> Option<u32> {
    let lower = tag_body.to_ascii_lowercase();
    let idx = lower.find("start")?;
    let after = tag_body[idx + 5..].trim_start();
    let after_eq = after.strip_prefix('=')?.trim_start();
    let trimmed = after_eq.trim_start_matches(['"', '\'']);
    let digits: String = trimmed.chars().take_while(|c| c.is_ascii_digit()).collect();
    digits.parse().ok()
}

fn parse_anchor_href(tag_body: &str) -> Option<String> {
    let mut rest = tag_body.trim_start();
    let name_end = rest
        .find(|c: char| c.is_ascii_whitespace() || c == '/')
        .unwrap_or(rest.len());
    rest = &rest[name_end..];

    let mut found_href: Option<String> = None;

    while !rest.is_empty() {
        rest = rest.trim_start();
        if rest.is_empty() || rest.starts_with('/') {
            break;
        }
        let attr_end = rest
            .find(|c: char| c.is_ascii_whitespace() || c == '=' || c == '/')
            .unwrap_or(rest.len());
        if attr_end == 0 {
            break;
        }
        let attr_name = &rest[..attr_end];
        rest = rest[attr_end..].trim_start();

        let attr_value = if let Some(after_eq) = rest.strip_prefix('=') {
            let after_eq = after_eq.trim_start();
            if let Some(q) = after_eq
                .as_bytes()
                .first()
                .copied()
                .filter(|&b| b == b'"' || b == b'\'')
            {
                let inner = &after_eq[1..];
                if let Some(close) = inner.find(q as char) {
                    let val = &inner[..close];
                    rest = &inner[close + 1..];
                    Some(val)
                } else {
                    rest = "";
                    None
                }
            } else {
                let val_end = after_eq
                    .find(|c: char| c.is_ascii_whitespace())
                    .unwrap_or(after_eq.len());
                let val = &after_eq[..val_end];
                rest = &after_eq[val_end..];
                Some(val)
            }
        } else {
            None
        };

        if attr_name.eq_ignore_ascii_case("href")
            && let Some(raw_val) = attr_value
        {
            let decoded = decode_html_entities(raw_val.trim());
            if is_safe_link_url(&decoded) {
                found_href = Some(decoded);
            }
        }
    }

    found_href
}

pub(crate) fn decode_html_entities(input: &str) -> String {
    if !input.contains('&') {
        return input.to_string();
    }
    let mut out = String::with_capacity(input.len());
    let mut rest = input;
    while let Some(amp) = rest.find('&') {
        out.push_str(&rest[..amp]);
        let after = &rest[amp + 1..];
        let mut max_len = after.len().min(12);
        while max_len > 0 && !after.is_char_boundary(max_len) {
            max_len -= 1;
        }
        let semi = after[..max_len].find(';');
        if let Some(semi_idx) = semi {
            let entity = &after[..semi_idx];
            let decoded_char = match entity {
                "lt" => Some('<'),
                "gt" => Some('>'),
                "amp" => Some('&'),
                "quot" => Some('"'),
                "apos" | "#39" | "#x27" | "#X27" => Some('\''),
                "nbsp" => Some(' '),
                "mdash" => Some('—'),
                "ndash" => Some('–'),
                "hellip" => Some('…'),
                "lsquo" => Some('‘'),
                "rsquo" => Some('’'),
                "ldquo" => Some('“'),
                "rdquo" => Some('”'),
                "middot" => Some('·'),
                "bull" => Some('•'),
                "copy" => Some('©'),
                _ if entity.starts_with("#x") || entity.starts_with("#X") => {
                    u32::from_str_radix(&entity[2..], 16)
                        .ok()
                        .and_then(char::from_u32)
                }
                _ if entity.starts_with('#') => {
                    entity[1..].parse::<u32>().ok().and_then(char::from_u32)
                }
                _ => None,
            };
            if let Some(ch) = decoded_char {
                out.push(ch);
                rest = &after[semi_idx + 1..];
                continue;
            }
        }
        out.push('&');
        rest = after;
    }
    out.push_str(rest);
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Mentions;

    #[test]
    fn plain_text_without_markup_omits_html() {
        assert_eq!(format_message_markdown("Hello world!\nLine 2"), None);
        assert_eq!(
            format_message_markdown("Check https://alkem.io today"),
            None
        );
    }

    #[test]
    fn formats_and_parses_inline_and_fenced_code_with_html_escaping() {
        let md = "Run `cargo test <all>` then:\n```rust\nfn main() {\n    println!(\"1 < 2 & 3 > 0\");\n}\n```\nDone!";
        let html = format_message_markdown(md).expect("expected formatted html");
        assert!(html.contains("<code>cargo test &lt;all&gt;</code>"));
        assert!(html.contains("<pre><code class=\"language-rust\">fn main() {\n    println!(&quot;1 &lt; 2 &amp; 3 &gt; 0&quot;);\n}</code></pre>"));

        let body = MessageBody {
            plain: md.into(),
            html: Some(html),
            mentions: Mentions::default(),
        };
        let blocks = parse_message_blocks(&body);
        assert_eq!(
            blocks,
            vec![
                RichBlock::Paragraph {
                    spans: vec![
                        InlineSpan::Text("Run ".into()),
                        InlineSpan::Code("cargo test <all>".into()),
                        InlineSpan::Text(" then:".into()),
                    ],
                },
                RichBlock::CodeBlock {
                    language: Some("rust".into()),
                    code: "fn main() {\n    println!(\"1 < 2 & 3 > 0\");\n}".into(),
                },
                RichBlock::Paragraph {
                    spans: vec![InlineSpan::Text("Done!".into())],
                },
            ]
        );
    }

    #[test]
    fn supports_full_telegram_markdown_and_matrix_html_roundtrip() {
        let md = "**Bold** *italic* <u>under</u> ~~strike~~ `code` ||secret|| [Alkemio](https://alkem.io)\n> Quoted line\n- Item A\n- Item B\n1. First\n2. Second";
        let html = format_message_markdown(md).expect("expected formatted html");
        assert!(html.contains("<strong>Bold</strong>"));
        assert!(html.contains("<em>italic</em>"));
        assert!(html.contains("<u>under</u>"));
        assert!(html.contains("<del>strike</del>"));
        assert!(html.contains("<code>code</code>"));
        assert!(html.contains("<span data-mx-spoiler>secret</span>"));
        assert!(html.contains("<a href=\"https://alkem.io\">Alkemio</a>"));
        assert!(html.contains("<blockquote><p>Quoted line</p></blockquote>"));
        assert!(html.contains("<ul><li>Item A</li><li>Item B</li></ul>"));
        assert!(html.contains("<ol><li>First</li><li>Second</li></ol>"));

        let body = MessageBody {
            plain: md.into(),
            html: Some(html),
            mentions: Mentions::default(),
        };
        let blocks = parse_message_blocks(&body);
        assert_eq!(
            blocks,
            vec![
                RichBlock::Paragraph {
                    spans: vec![
                        InlineSpan::Bold("Bold".into()),
                        InlineSpan::Text(" ".into()),
                        InlineSpan::Italic("italic".into()),
                        InlineSpan::Text(" ".into()),
                        InlineSpan::Underline("under".into()),
                        InlineSpan::Text(" ".into()),
                        InlineSpan::Strikethrough("strike".into()),
                        InlineSpan::Text(" ".into()),
                        InlineSpan::Code("code".into()),
                        InlineSpan::Text(" ".into()),
                        InlineSpan::Spoiler("secret".into()),
                        InlineSpan::Text(" ".into()),
                        InlineSpan::Link {
                            label: "Alkemio".into(),
                            url: "https://alkem.io".into(),
                        },
                    ],
                },
                RichBlock::Quote {
                    spans: vec![InlineSpan::Text("Quoted line".into())],
                },
                RichBlock::BulletList {
                    items: vec![
                        vec![InlineSpan::Text("Item A".into())],
                        vec![InlineSpan::Text("Item B".into())],
                    ],
                },
                RichBlock::OrderedList {
                    start: 1,
                    items: vec![
                        vec![InlineSpan::Text("First".into())],
                        vec![InlineSpan::Text("Second".into())],
                    ],
                },
            ]
        );
    }

    #[test]
    fn autolinks_bare_urls_and_rejects_javascript_links() {
        let blocks = parse_message_blocks(&MessageBody {
            plain: "See https://alkem.io/docs_(v2). Also [bad](javascript:alert(1))".into(),
            html: None,
            mentions: Mentions::default(),
        });
        assert_eq!(
            blocks,
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("See ".into()),
                    InlineSpan::Link {
                        label: "https://alkem.io/docs_(v2)".into(),
                        url: "https://alkem.io/docs_(v2)".into(),
                    },
                    InlineSpan::Text(". Also [bad](javascript:alert(1))".into()),
                ],
            }]
        );
    }

    #[test]
    fn supports_multi_backtick_inline_code_and_tilde_fences() {
        let md = "Use `` `backtick` `` in:\n~~~python\nprint('hi')\n~~~";
        let html = format_message_markdown(md).unwrap();
        assert!(html.contains("<code>`backtick`</code>"));
        assert!(html.contains("<pre><code class=\"language-python\">print('hi')</code></pre>"));
    }

    #[test]
    fn strips_unsafe_script_tags_and_sanitizes_language_class() {
        let body = MessageBody {
            plain: "fallback".into(),
            html: Some(
                "<p>Safe <script>alert('xss')</script><code>ok</code></p><pre><code class=\"language-rust&quot;onclick=bad\">let a = 1 &lt; 2;</code></pre>"
                    .into(),
            ),
            mentions: Mentions::default(),
        };
        let blocks = parse_message_blocks(&body);
        assert_eq!(
            blocks,
            vec![
                RichBlock::Paragraph {
                    spans: vec![
                        InlineSpan::Text("Safe ".into()),
                        InlineSpan::Code("ok".into()),
                    ],
                },
                RichBlock::CodeBlock {
                    language: Some("rust".into()),
                    code: "let a = 1 < 2;".into(),
                },
            ]
        );
    }

    #[test]
    fn html_links_parse_exact_href_prevent_spoofing_and_fallback_on_unsafe_scheme() {
        let body = MessageBody {
            plain: "Run `make ci` and read the docs (https://alkem.io/docs/)".into(),
            html: Some(
                "<p>Run <code>make ci</code> and read <a data-href=\"https://evil.example\" title=\"a > b href='https://fake.example'\" href = https://alkem.io/docs/>the docs</a> or <a href=\"https://alkem.io?a=1&amp;b=2\">https://alkem.io?a=1&amp;b=2</a></p>"
                    .into(),
            ),
            mentions: Mentions::default(),
        };
        let blocks = parse_message_blocks(&body);
        assert_eq!(
            blocks,
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("Run ".into()),
                    InlineSpan::Code("make ci".into()),
                    InlineSpan::Text(" and read ".into()),
                    InlineSpan::Link {
                        label: "the docs".into(),
                        url: "https://alkem.io/docs/".into(),
                    },
                    InlineSpan::Text(" or ".into()),
                    InlineSpan::Link {
                        label: "https://alkem.io?a=1&b=2".into(),
                        url: "https://alkem.io?a=1&b=2".into(),
                    },
                ],
            }]
        );

        // Unsupported/disallowed anchor href renders its inner text as ordinary text while
        // preserving surrounding rich Matrix HTML (including `<span data-mx-spoiler>`).
        let unsafe_scheme_body = MessageBody {
            plain: "Run `make ci` and see custom://target".into(),
            html: Some(
                "<p>Run <code>make ci</code> and see <a href=\"custom://target\">target</a></p>"
                    .into(),
            ),
            mentions: Mentions::default(),
        };
        let unsafe_scheme_blocks = parse_message_blocks(&unsafe_scheme_body);
        assert_eq!(
            unsafe_scheme_blocks,
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("Run ".into()),
                    InlineSpan::Code("make ci".into()),
                    InlineSpan::Text(" and see target".into()),
                ],
            }]
        );

        let spoiler_plus_ftp_link = MessageBody {
            plain: "secret download".into(),
            html: Some(
                "<p><span data-mx-spoiler>secret</span> <a href=\"ftp://files.example/a\">download</a></p>"
                    .into(),
            ),
            mentions: Mentions::default(),
        };
        assert_eq!(
            parse_message_blocks(&spoiler_plus_ftp_link),
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Spoiler("secret".into()),
                    InlineSpan::Text(" download".into()),
                ],
            }]
        );
        assert_eq!(
            format_preview_text(
                &spoiler_plus_ftp_link.plain,
                spoiler_plus_ftp_link.html.as_deref()
            )
            .as_deref(),
            Some("████ download")
        );

        let prefix_spoof_link = MessageBody {
            plain: "Run make ci https://alkem.io/docs-old".into(),
            html: Some(
                "<code>make ci</code> <a href=\"https://alkem.io/docs\">https://alkem.io/docs-old</a>"
                    .into(),
            ),
            mentions: Mentions::default(),
        };
        let prefix_spoof_blocks = parse_message_blocks(&prefix_spoof_link);
        assert_eq!(
            prefix_spoof_blocks,
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Code("make ci".into()),
                    InlineSpan::Text(" ".into()),
                    InlineSpan::Link {
                        label: "https://alkem.io/docs-old (https://alkem.io/docs)".into(),
                        url: "https://alkem.io/docs".into(),
                    },
                ],
            }]
        );
    }

    #[test]
    fn unmatched_delimiters_and_entities_stay_linear_on_large_inputs() {
        let adversarial = format!(
            "{}{}{}{}{}{}",
            "```rust\n".repeat(2_000),
            "`x ".repeat(2_000),
            "**a ".repeat(2_000),
            "*b ".repeat(2_000),
            "||c ".repeat(2_000),
            "[d ".repeat(2_000),
        );
        let started = std::time::Instant::now();
        let blocks = parse_message_blocks(&MessageBody {
            plain: adversarial,
            html: None,
            mentions: Mentions::default(),
        });
        assert!(
            started.elapsed() < std::time::Duration::from_secs(1),
            "adversarial markdown parsing took too long: {:?}",
            started.elapsed()
        );
        assert!(!blocks.is_empty());

        let pathological = "&".repeat(50_000);
        let started2 = std::time::Instant::now();
        let entity_blocks = parse_message_blocks(&MessageBody {
            plain: pathological.clone(),
            html: Some(format!("<p><code>{pathological}</code></p>")),
            mentions: Mentions::default(),
        });
        assert!(started2.elapsed() < std::time::Duration::from_secs(1));
        assert_eq!(
            entity_blocks,
            vec![RichBlock::Paragraph {
                spans: vec![InlineSpan::Code(pathological)],
            }]
        );
    }

    #[test]
    fn nested_html_spoilers_stay_hidden_and_previews_mask_spoilers() {
        let body = MessageBody {
            plain: "Reveal: hello bold code link inner done".into(),
            html: Some(
                "<p>Reveal: <span data-mx-spoiler>hello <strong>bold</strong> <code>code</code> <a href=\"https://alkem.io\">link</a> <span>inner</span></span> done</p>"
                    .into(),
            ),
            mentions: Mentions::default(),
        };
        let blocks = parse_message_blocks(&body);
        assert_eq!(
            blocks,
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("Reveal: ".into()),
                    InlineSpan::Spoiler("hello bold code link inner".into()),
                    InlineSpan::Text(" done".into()),
                ],
            }]
        );

        assert_eq!(
            format_preview_text(&body.plain, body.html.as_deref()).as_deref(),
            Some("Reveal: ████ done")
        );
        assert_eq!(
            format_preview_text("Watch out: ||Darth Vader is Luke's father||!", None).as_deref(),
            Some("Watch out: ████!")
        );

        // Markdown spoiler containing inline backtick code MUST keep the code hidden,
        // while inline backtick code containing `||` stays literal code!
        let md_spoiler_with_code = MessageBody {
            plain: "Check ||secret `token_123` here|| and `a || b || c`".into(),
            html: None,
            mentions: Mentions::default(),
        };
        assert_eq!(
            parse_message_blocks(&md_spoiler_with_code),
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("Check ".into()),
                    InlineSpan::Spoiler("secret `token_123` here".into()),
                    InlineSpan::Text(" and ".into()),
                    InlineSpan::Code("a || b || c".into()),
                ],
            }]
        );
        assert_eq!(
            format_preview_text(&md_spoiler_with_code.plain, None).as_deref(),
            Some("Check ████ and a || b || c")
        );

        // HTML `<span data-mx-spoiler>` nested inside `<a href="...">` MUST stay hidden AND
        // emit the anchor URL at most once so many fragments never multiply URL allocations!
        let link_spoiler = MessageBody {
            plain: "Open docs secret now".into(),
            html: Some(
                "<p><a href=\"https://alkem.io\">Open <span data-mx-spoiler>secret</span> now</a></p>"
                    .into(),
            ),
            mentions: Mentions::default(),
        };
        assert_eq!(
            parse_message_blocks(&link_spoiler),
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Link {
                        label: "Open".into(),
                        url: "https://alkem.io".into(),
                    },
                    InlineSpan::Spoiler("secret".into()),
                    InlineSpan::Text(" now".into()),
                ],
            }]
        );
        assert_eq!(
            format_preview_text(&link_spoiler.plain, link_spoiler.html.as_deref()).as_deref(),
            Some("Open████ now")
        );

        // Markdown spoiler containing inline backtick span with `||` inside MUST NOT close early!
        let md_pipes_in_code = MessageBody {
            plain: "Look: ||prefix `a || b` suffix|| done".into(),
            html: None,
            mentions: Mentions::default(),
        };
        assert_eq!(
            parse_message_blocks(&md_pipes_in_code),
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("Look: ".into()),
                    InlineSpan::Spoiler("prefix `a || b` suffix".into()),
                    InlineSpan::Text(" done".into()),
                ],
            }]
        );
        assert_eq!(
            format_preview_text(&md_pipes_in_code.plain, None).as_deref(),
            Some("Look: ████ done")
        );

        // ADR-0010 (CommonMark Section 6.1): matched backtick code spans always take precedence
        // over `||` spoiler delimiters (consistent with `**`, `*`, `~~`, and Discord/Element).
        let md_commonmark_code_precedence = MessageBody {
            plain: "||secret `literal|| then `public`".into(),
            html: None,
            mentions: Mentions::default(),
        };
        assert_eq!(
            parse_message_blocks(&md_commonmark_code_precedence),
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("||secret ".into()),
                    InlineSpan::Code("literal|| then ".into()),
                    InlineSpan::Text("public`".into()),
                ],
            }]
        );

        // CommonMark §2.4: backslash-escaped backticks outside code spans cannot open a code
        // span, so `||secret \`literal|| then `public`` keeps `secret` hidden; while `\\` before
        // a backtick keeps the code span active and `\` inside code stays literal (`foo\`).
        let md_escaped_tick_in_spoiler = MessageBody {
            plain: "||secret \\`literal|| then `public` and `foo\\`".into(),
            html: None,
            mentions: Mentions::default(),
        };
        assert_eq!(
            parse_message_blocks(&md_escaped_tick_in_spoiler),
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Spoiler("secret \\`literal".into()),
                    InlineSpan::Text(" then ".into()),
                    InlineSpan::Code("public".into()),
                    InlineSpan::Text(" and ".into()),
                    InlineSpan::Code("foo\\".into()),
                ],
            }]
        );
        assert_eq!(
            format_preview_text(&md_escaped_tick_in_spoiler.plain, None).as_deref(),
            Some("████ then public and foo\\")
        );

        let md_escaped_backslash_and_pipes = MessageBody {
            plain: "||prefix \\\\`a || b` suffix|| ||keep \\|| inside|| ||path\\\\||".into(),
            html: None,
            mentions: Mentions::default(),
        };
        assert_eq!(
            parse_message_blocks(&md_escaped_backslash_and_pipes),
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Spoiler("prefix \\\\`a || b` suffix".into()),
                    InlineSpan::Text(" ".into()),
                    InlineSpan::Spoiler("keep \\|| inside".into()),
                    InlineSpan::Text(" ".into()),
                    InlineSpan::Spoiler("path\\\\".into()),
                ],
            }]
        );

        // CommonMark §6.1: line endings inside inline code spans convert to spaces before
        // trimming a single pair of leading/trailing spaces.
        let md_multiline_inline_code = MessageBody {
            plain: "Run `foo\nbar` and `\nbaz\n`".into(),
            html: None,
            mentions: Mentions::default(),
        };
        assert_eq!(
            parse_message_blocks(&md_multiline_inline_code),
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("Run ".into()),
                    InlineSpan::Code("foo bar".into()),
                    InlineSpan::Text(" and ".into()),
                    InlineSpan::Code("baz".into()),
                ],
            }]
        );

        // Empty `||||` stays literal without skewing later spoilers; adjacent spoilers
        // `||x||||y||` both parse; unmatched trailing `||` preserves following inline code.
        let md_empty_and_adjacent_spoilers = MessageBody {
            plain: "a |||| b ||secret|| ||x||||y|| ||open `code`".into(),
            html: None,
            mentions: Mentions::default(),
        };
        assert_eq!(
            parse_message_blocks(&md_empty_and_adjacent_spoilers),
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("a |||| b ".into()),
                    InlineSpan::Spoiler("secret".into()),
                    InlineSpan::Text(" ".into()),
                    InlineSpan::Spoiler("x".into()),
                    InlineSpan::Spoiler("y".into()),
                    InlineSpan::Text(" ||open ".into()),
                    InlineSpan::Code("code".into()),
                ],
            }]
        );

        // Double-backtick inline code span containing BOTH a literal single backtick AND `||`
        // inside a `||...||` spoiler MUST stay hidden as one spoiler (matched-run boundaries)!
        let md_double_tick_code_in_spoiler = MessageBody {
            plain: "Check ||prefix ``a ` || b`` suffix|| done".into(),
            html: None,
            mentions: Mentions::default(),
        };
        assert_eq!(
            parse_message_blocks(&md_double_tick_code_in_spoiler),
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("Check ".into()),
                    InlineSpan::Spoiler("prefix ``a ` || b`` suffix".into()),
                    InlineSpan::Text(" done".into()),
                ],
            }]
        );
        assert_eq!(
            format_preview_text(&md_double_tick_code_in_spoiler.plain, None).as_deref(),
            Some("Check ████ done")
        );

        // Unrelated unmatched double-backtick run alongside a valid single-backtick code span
        // containing `||` inside a spoiler MUST NOT trigger fallback to the inner `||`!
        let md_unrelated_unmatched_tick_len = MessageBody {
            plain: "||prefix ``literal and `a || b` suffix||".into(),
            html: None,
            mentions: Mentions::default(),
        };
        assert_eq!(
            parse_message_blocks(&md_unrelated_unmatched_tick_len),
            vec![RichBlock::Paragraph {
                spans: vec![InlineSpan::Spoiler(
                    "prefix ``literal and `a || b` suffix".into()
                )],
            }]
        );
        assert_eq!(
            format_preview_text(&md_unrelated_unmatched_tick_len.plain, None).as_deref(),
            Some("████")
        );

        // Valid single-backtick code span containing `||` followed by a later literal single
        // backtick inside the same spoiler MUST keep the entire spoiler masked!
        let md_valid_code_then_literal_tick = MessageBody {
            plain: "||prefix `a || b` then `literal suffix||".into(),
            html: None,
            mentions: Mentions::default(),
        };
        assert_eq!(
            parse_message_blocks(&md_valid_code_then_literal_tick),
            vec![RichBlock::Paragraph {
                spans: vec![InlineSpan::Spoiler(
                    "prefix `a || b` then `literal suffix".into()
                )],
            }]
        );
        assert_eq!(
            format_preview_text(&md_valid_code_then_literal_tick.plain, None).as_deref(),
            Some("████")
        );

        // HTML `<span data-mx-spoiler>` inside `<pre>` AND `<pre>` inside `<span data-mx-spoiler>`
        // MUST keep spoiler text hidden in both parsed blocks and chat preview!
        let pre_spoiler = MessageBody {
            plain: "secret_token".into(),
            html: Some("<pre><code><span data-mx-spoiler>secret_token</span></code></pre>".into()),
            mentions: Mentions::default(),
        };
        assert_eq!(
            parse_message_blocks(&pre_spoiler),
            vec![RichBlock::Paragraph {
                spans: vec![InlineSpan::Spoiler("secret_token".into())],
            }]
        );
        assert_eq!(
            format_preview_text(&pre_spoiler.plain, pre_spoiler.html.as_deref()).as_deref(),
            Some("████")
        );

        let spoiler_around_pre = MessageBody {
            plain: "secret_block".into(),
            html: Some("<span data-mx-spoiler><pre><code>secret_block</code></pre></span>".into()),
            mentions: Mentions::default(),
        };
        assert_eq!(
            parse_message_blocks(&spoiler_around_pre),
            vec![RichBlock::Paragraph {
                spans: vec![InlineSpan::Spoiler("secret_block".into())],
            }]
        );
        assert_eq!(
            format_preview_text(
                &spoiler_around_pre.plain,
                spoiler_around_pre.html.as_deref()
            )
            .as_deref(),
            Some("████")
        );

        // One long anchor URL with 1,000 interleaved spoilers MUST clone `href` only once!
        let long_url = format!("https://alkem.io/{}", "a".repeat(2_000));
        let many_anchor_spoilers = format!(
            "<p><a href=\"{long_url}\">{}</a></p>",
            "x<span data-mx-spoiler>s</span>".repeat(1_000)
        );
        let parsed_anchor = parse_message_blocks(&MessageBody {
            plain: "fallback".into(),
            html: Some(many_anchor_spoilers),
            mentions: Mentions::default(),
        });
        let link_count = parsed_anchor
            .iter()
            .flat_map(|b| match b {
                RichBlock::Paragraph { spans } => spans.as_slice(),
                _ => &[],
            })
            .filter(|s| matches!(s, InlineSpan::Link { .. }))
            .count();
        assert_eq!(
            link_count, 1,
            "anchor URL must be emitted at most once across spoiler fragments"
        );
    }

    #[test]
    fn autolink_brackets_and_trailing_parens_stay_linear() {
        // 1. 10,000 `https://` URLs with zero `http://` occurrences
        let many_https = "https://alkem.io/x ".repeat(10_000);
        let t1 = std::time::Instant::now();
        let blocks1 = parse_message_blocks(&MessageBody {
            plain: many_https,
            html: None,
            mentions: Mentions::default(),
        });
        assert!(
            t1.elapsed() < std::time::Duration::from_secs(1),
            "10k https:// URLs took too long: {:?}",
            t1.elapsed()
        );
        assert!(!blocks1.is_empty());

        // 2. 10,000 `[` followed by `](https://a)`
        let many_brackets = format!("{}a](https://alkem.io)", "[".repeat(10_000));
        let t2 = std::time::Instant::now();
        let blocks2 = parse_message_blocks(&MessageBody {
            plain: many_brackets,
            html: None,
            mentions: Mentions::default(),
        });
        assert!(
            t2.elapsed() < std::time::Duration::from_secs(1),
            "10k open brackets took too long: {:?}",
            t2.elapsed()
        );
        assert!(!blocks2.is_empty());

        // 3. URL with 10,000 trailing `)`
        let many_parens = format!("https://alkem.io/page{}", ")".repeat(10_000));
        let t3 = std::time::Instant::now();
        let blocks3 = parse_message_blocks(&MessageBody {
            plain: many_parens,
            html: None,
            mentions: Mentions::default(),
        });
        assert!(
            t3.elapsed() < std::time::Duration::from_secs(1),
            "10k trailing parens took too long: {:?}",
            t3.elapsed()
        );
        assert_eq!(
            blocks3,
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Link {
                        label: "https://alkem.io/page".into(),
                        url: "https://alkem.io/page".into(),
                    },
                    InlineSpan::Text(")".repeat(10_000)),
                ],
            }]
        );

        // 4. 5,000 malformed Markdown link openers sharing one final `)` (whitespace / bad scheme)
        let many_malformed_links = format!("{})", "[a](https://x ".repeat(5_000));
        let t4 = std::time::Instant::now();
        let blocks4 = parse_message_blocks(&MessageBody {
            plain: many_malformed_links,
            html: None,
            mentions: Mentions::default(),
        });
        assert!(
            t4.elapsed() < std::time::Duration::from_secs(1),
            "5k malformed Markdown links took too long: {:?}",
            t4.elapsed()
        );
        assert!(!blocks4.is_empty());
    }

    #[test]
    fn format_message_markdown_with_mention_ranges_preserves_exact_occurrence_bindings() {
        let anna_url = "https://matrix.to/#/@11111111-1111-1111-1111-111111111111:alkem.io";
        let anna_smith_url = "https://matrix.to/#/@22222222-2222-2222-2222-222222222222:alkem.io";

        // Exact Finding #2 scenario: user selected `@Anna`, typed ` Smith` after it, AND separately
        // mentioned `@Anna Smith` later in the same message. Range-exact binding MUST link `@Anna`
        // to `anna_url` (leaving ` Smith` plain) and `@Anna Smith` to `anna_smith_url`.
        let plain = "@Anna Smith and @Anna Smith check https://alkem.io!";
        let second_start = plain.rfind("@Anna Smith").unwrap();
        let html = format_message_markdown_with_mention_ranges(
            plain,
            &[
                MentionRangeTarget {
                    start_byte: 0,
                    end_byte: "@Anna".len(),
                    matrix_to_url: anna_url.into(),
                },
                MentionRangeTarget {
                    start_byte: second_start,
                    end_byte: second_start + "@Anna Smith".len(),
                    matrix_to_url: anna_smith_url.into(),
                },
            ],
        )
        .expect("mention ranges should emit formatted_body");
        assert_eq!(
            html,
            format!(
                "<p><a href=\"{anna_url}\">@Anna</a> Smith and <a href=\"{anna_smith_url}\">@Anna Smith</a> check <a href=\"https://alkem.io\">https://alkem.io</a>!</p>"
            )
        );

        // Round-trips cleanly into InlineSpan::Link pills via parse_message_blocks.
        let blocks = parse_message_blocks(&MessageBody {
            plain: plain.into(),
            html: Some(html),
            mentions: Mentions::default(),
        });
        assert_eq!(
            blocks,
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Link {
                        label: "@Anna".into(),
                        url: anna_url.into(),
                    },
                    InlineSpan::Text(" Smith and ".into()),
                    InlineSpan::Link {
                        label: "@Anna Smith".into(),
                        url: anna_smith_url.into(),
                    },
                    InlineSpan::Text(" check ".into()),
                    InlineSpan::Link {
                        label: "https://alkem.io".into(),
                        url: "https://alkem.io".into(),
                    },
                    InlineSpan::Text("!".into()),
                ]
            }]
        );

        // Duplicate display names bound to two distinct users link each occurrence to its own actor!
        let dup_plain = "Hi @Alex and @Alex";
        let dup_second = dup_plain.rfind("@Alex").unwrap();
        let dup_html = format_message_markdown_with_mention_ranges(
            dup_plain,
            &[
                MentionRangeTarget {
                    start_byte: 3,
                    end_byte: 8,
                    matrix_to_url: anna_url.into(),
                },
                MentionRangeTarget {
                    start_byte: dup_second,
                    end_byte: dup_second + 5,
                    matrix_to_url: anna_smith_url.into(),
                },
            ],
        )
        .unwrap();
        assert_eq!(
            dup_html,
            format!(
                "<p>Hi <a href=\"{anna_url}\">@Alex</a> and <a href=\"{anna_smith_url}\">@Alex</a></p>"
            )
        );

        // Mentions inside inline code, spoilers, or fenced code blocks are restored verbatim (no link).
        let code_plain = "Code `@Anna` and ||@Anna|| with **bold**\n```\n@Anna\n```";
        let first_at = code_plain.find("@Anna").unwrap();
        let second_at = code_plain[first_at + 1..].find("@Anna").unwrap() + first_at + 1;
        let third_at = code_plain.rfind("@Anna").unwrap();
        let protected = format_message_markdown_with_mention_ranges(
            code_plain,
            &[
                MentionRangeTarget {
                    start_byte: first_at,
                    end_byte: first_at + 5,
                    matrix_to_url: anna_url.into(),
                },
                MentionRangeTarget {
                    start_byte: second_at,
                    end_byte: second_at + 5,
                    matrix_to_url: anna_url.into(),
                },
                MentionRangeTarget {
                    start_byte: third_at,
                    end_byte: third_at + 5,
                    matrix_to_url: anna_url.into(),
                },
            ],
        )
        .unwrap();
        assert!(
            !protected.contains("matrix.to"),
            "code spans, code blocks, and spoilers must never be rewritten into mention links: {protected}"
        );
        assert!(protected.contains("<code>@Anna</code>"));
        assert!(protected.contains("<span data-mx-spoiler>@Anna</span>"));
        assert!(protected.contains("<pre><code>@Anna</code></pre>"));

        // Finding #1 (Round 2): a mention range that includes a closing `||`, closing `` ` ``,
        // or closing `]` MUST NEVER hide Markdown delimiters or expose spoiler text!
        let spoiler_close_plain = "||secret @Anna||";
        let at_pos = spoiler_close_plain.find("@Anna||").unwrap();
        let spoiler_html = format_message_markdown_with_mention_ranges(
            spoiler_close_plain,
            &[MentionRangeTarget {
                start_byte: at_pos,
                end_byte: spoiler_close_plain.len(),
                matrix_to_url: anna_url.into(),
            }],
        )
        .unwrap();
        assert_eq!(
            spoiler_html,
            "<p><span data-mx-spoiler>secret @Anna</span></p>"
        );

        let code_close_plain = "`secret @Anna`";
        let code_at = code_close_plain.find("@Anna`").unwrap();
        let code_html = format_message_markdown_with_mention_ranges(
            code_close_plain,
            &[MentionRangeTarget {
                start_byte: code_at,
                end_byte: code_close_plain.len(),
                matrix_to_url: anna_url.into(),
            }],
        )
        .unwrap();
        assert_eq!(code_html, "<p><code>secret @Anna</code></p>");

        // CRLF line endings + quote + bullet list + ordered list preserve exact byte offsets.
        let structured = "> Hi @Anna\r\n- Ping @Anna Smith\r\n1. Also @Anna";
        let q_pos = structured.find("@Anna").unwrap();
        let b_pos = structured.find("@Anna Smith").unwrap();
        let o_pos = structured.rfind("@Anna").unwrap();
        let structured_html = format_message_markdown_with_mention_ranges(
            structured,
            &[
                MentionRangeTarget {
                    start_byte: q_pos,
                    end_byte: q_pos + 5,
                    matrix_to_url: anna_url.into(),
                },
                MentionRangeTarget {
                    start_byte: b_pos,
                    end_byte: b_pos + "@Anna Smith".len(),
                    matrix_to_url: anna_smith_url.into(),
                },
                MentionRangeTarget {
                    start_byte: o_pos,
                    end_byte: o_pos + 5,
                    matrix_to_url: anna_url.into(),
                },
            ],
        )
        .unwrap();
        assert_eq!(
            structured_html,
            format!(
                "<blockquote><p>Hi <a href=\"{anna_url}\">@Anna</a></p></blockquote><ul><li>Ping <a href=\"{anna_smith_url}\">@Anna Smith</a></li></ul><ol><li>Also <a href=\"{anna_url}\">@Anna</a></li></ol>"
            )
        );

        // Finding #3 (Round 3): 5,000-item bullet list with 1 mention per item MUST stay strictly O(N + M).
        let mut big_list = String::new();
        let mut big_ranges = Vec::with_capacity(5_000);
        for idx in 0..5_000 {
            if idx > 0 {
                big_list.push('\n');
            }
            big_list.push_str("- Ping ");
            let start = big_list.len();
            big_list.push_str("@Anna");
            let end = big_list.len();
            big_ranges.push(MentionRangeTarget {
                start_byte: start,
                end_byte: end,
                matrix_to_url: anna_url.into(),
            });
        }
        let t_list = std::time::Instant::now();
        let big_html = format_message_markdown_with_mention_ranges(&big_list, &big_ranges).unwrap();
        assert!(
            t_list.elapsed() < std::time::Duration::from_secs(1),
            "5k-item mention list took too long: {:?}",
            t_list.elapsed()
        );
        assert_eq!(big_html.matches(anna_url).count(), 5_000);
    }

    #[test]
    fn check_markdown_prose_ranges_excludes_code_spoilers_and_links() {
        let doc = concat!(
            "Plain @room and **@room** and *@room* and <u>@room</u> and ~~@room~~\r\n",
            "`@room` and `` @room `` and ||@room|| and [@room](https://example.com) and https://example.com/@room\r\n",
            "```\r\n",
            "@room inside fence\r\n",
            "```\r\n",
            "> Quoted @room\r\n",
            "- Bullet @room\r\n",
            "1. Ordered @room",
        );

        let mut ranges = Vec::new();
        let mut cursor = 0usize;
        while let Some(rel) = doc[cursor..].find("@room") {
            let start = cursor + rel;
            ranges.push((start, start + "@room".len()));
            cursor = start + "@room".len();
        }
        assert_eq!(ranges.len(), 14);
        assert_eq!(
            check_markdown_prose_ranges(doc, &ranges),
            vec![
                true,  // Plain @room
                true,  // **@room**
                true,  // *@room*
                true,  // <u>@room</u>
                true,  // ~~@room~~
                false, // `@room`
                false, // `` @room ``
                false, // ||@room||
                false, // [@room](https://example.com)
                false, // https://example.com/@room
                false, // fenced code block @room
                true,  // > Quoted @room
                true,  // - Bullet @room
                true,  // 1. Ordered @room
            ]
        );

        // Unsorted, duplicate, overlapping, out-of-bounds, non-boundary, and multiline checks.
        let utf8_doc = "Hi 👋 @room\nnext";
        let room_start = utf8_doc.find("@room").unwrap();
        let emoji_start = utf8_doc.find('👋').unwrap();
        assert_eq!(
            check_markdown_prose_ranges(
                utf8_doc,
                &[
                    (room_start, room_start + 5),       // valid
                    (0, utf8_doc.len()),                // multiline -> false
                    (room_start, room_start + 5),       // duplicate valid
                    (emoji_start + 1, emoji_start + 4), // non-char-boundary -> false
                    (room_start, room_start),           // empty -> false
                    (0, utf8_doc.len() + 10),           // out-of-bounds -> false
                    (0, 2),                             // unsorted earlier range -> true
                ]
            ),
            vec![true, false, true, false, false, false, true]
        );
    }

    #[test]
    fn format_message_markdown_with_mention_ranges_renders_links_inside_styled_prose() {
        let alex_url = "https://matrix.to/#/@11111111-1111-1111-1111-111111111111:alkem.io";
        let mail_url = "mailto:alice@example.com";
        let plain =
            "See **Hello Alex!**, *@Alex*, <u>Alex</u>, ~~Alex~~, and **mailto:alice@example.com**";
        let bold_alex = plain.find("Alex!").unwrap();
        let italic_alex = plain.find("@Alex").unwrap();
        let u_alex = plain.find("<u>Alex").unwrap() + 3;
        let strike_alex = plain.find("~~Alex").unwrap() + 2;
        let mail_start = plain.find("mailto:alice@example.com").unwrap();

        let ranges = vec![
            MentionRangeTarget {
                start_byte: bold_alex,
                end_byte: bold_alex + "Alex".len(),
                matrix_to_url: alex_url.into(),
            },
            MentionRangeTarget {
                start_byte: italic_alex,
                end_byte: italic_alex + "@Alex".len(),
                matrix_to_url: alex_url.into(),
            },
            MentionRangeTarget {
                start_byte: u_alex,
                end_byte: u_alex + "Alex".len(),
                matrix_to_url: alex_url.into(),
            },
            MentionRangeTarget {
                start_byte: strike_alex,
                end_byte: strike_alex + "Alex".len(),
                matrix_to_url: alex_url.into(),
            },
            MentionRangeTarget {
                start_byte: mail_start,
                end_byte: mail_start + mail_url.len(),
                matrix_to_url: mail_url.into(),
            },
        ];

        assert_eq!(
            check_markdown_prose_ranges(
                plain,
                &ranges
                    .iter()
                    .map(|r| (r.start_byte, r.end_byte))
                    .collect::<Vec<_>>()
            ),
            vec![true, true, true, true, true]
        );

        let html = format_message_markdown_with_mention_ranges(plain, &ranges).unwrap();
        assert_eq!(
            html,
            format!(
                "<p>See <strong>Hello </strong><strong><a href=\"{alex_url}\">Alex</a></strong><strong>!</strong>, <em><a href=\"{alex_url}\">@Alex</a></em>, <u><a href=\"{alex_url}\">Alex</a></u>, <del><a href=\"{alex_url}\">Alex</a></del>, and <strong><a href=\"{mail_url}\">{mail_url}</a></strong></p>"
            )
        );

        // Round-trips back into RichBlock StyledLink spans preserving bold/italic/underline/strike
        // on EVERY styled link as well as surrounding bold text.
        let blocks = parse_message_blocks(&MessageBody {
            plain: plain.into(),
            html: Some(html),
            mentions: crate::Mentions::default(),
        });
        assert_eq!(
            blocks,
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("See ".into()),
                    InlineSpan::Bold("Hello ".into()),
                    InlineSpan::StyledLink {
                        label: "Alex".into(),
                        url: alex_url.into(),
                        bold: true,
                        italic: false,
                        underline: false,
                        strikethrough: false,
                    },
                    InlineSpan::Bold("!".into()),
                    InlineSpan::Text(", ".into()),
                    InlineSpan::StyledLink {
                        label: "@Alex".into(),
                        url: alex_url.into(),
                        bold: false,
                        italic: true,
                        underline: false,
                        strikethrough: false,
                    },
                    InlineSpan::Text(", ".into()),
                    InlineSpan::StyledLink {
                        label: "Alex".into(),
                        url: alex_url.into(),
                        bold: false,
                        italic: false,
                        underline: true,
                        strikethrough: false,
                    },
                    InlineSpan::Text(", ".into()),
                    InlineSpan::StyledLink {
                        label: "Alex".into(),
                        url: alex_url.into(),
                        bold: false,
                        italic: false,
                        underline: false,
                        strikethrough: true,
                    },
                    InlineSpan::Text(", and ".into()),
                    InlineSpan::StyledLink {
                        label: mail_url.into(),
                        url: mail_url.into(),
                        bold: true,
                        italic: false,
                        underline: false,
                        strikethrough: false,
                    },
                ],
            }]
        );

        // Explicit preserved HTTP(S) link with trailing punctuation (`https://example.com/story!`)
        // keeps its exact destination instead of being truncated by bare-URL punctuation trimming,
        // while `@room` inside a bare URL stays excluded from prose checks.
        let punct_plain = "Read https://example.com/story! and https://example.com/@room";
        let story_start = punct_plain.find("https://example.com/story!").unwrap();
        let story_end = story_start + "https://example.com/story!".len();
        let room_in_url = punct_plain.find("@room").unwrap();
        assert_eq!(
            check_markdown_prose_ranges(
                punct_plain,
                &[
                    (story_start, story_end),
                    (room_in_url, room_in_url + "@room".len()),
                ]
            ),
            vec![true, false]
        );
        let punct_html = format_message_markdown_with_mention_ranges(
            punct_plain,
            &[MentionRangeTarget {
                start_byte: story_start,
                end_byte: story_end,
                matrix_to_url: "https://example.com/story!".into(),
            }],
        )
        .unwrap();
        assert_eq!(
            punct_html,
            "<p>Read <a href=\"https://example.com/story!\">https://example.com/story!</a> and <a href=\"https://example.com/@room\">https://example.com/@room</a></p>"
        );

        // Extending a URL label (`https://example.com/docs` -> `https://example.com/docs/next`)
        // MUST reject the stale prefix binding in both `check_markdown_prose_ranges` and
        // `format_message_markdown_with_mention_ranges` (while trailing sentence `.` still passes).
        let ext_plain = "See https://example.com/docs/next and https://example.com/docs.";
        let ext_start = ext_plain.find("https://example.com/docs/next").unwrap();
        let ext_prefix_end = ext_start + "https://example.com/docs".len();
        let dot_start = ext_plain.find("https://example.com/docs.").unwrap();
        let dot_end = dot_start + "https://example.com/docs".len();
        assert_eq!(
            check_markdown_prose_ranges(
                ext_plain,
                &[(ext_start, ext_prefix_end), (dot_start, dot_end)]
            ),
            vec![false, true]
        );
        let ext_html = format_message_markdown_with_mention_ranges(
            ext_plain,
            &[
                MentionRangeTarget {
                    start_byte: ext_start,
                    end_byte: ext_prefix_end,
                    matrix_to_url: "https://example.com/docs?lang=en".into(),
                },
                MentionRangeTarget {
                    start_byte: dot_start,
                    end_byte: dot_end,
                    matrix_to_url: "https://example.com/docs?lang=en".into(),
                },
            ],
        )
        .unwrap();
        assert_eq!(
            ext_html,
            "<p>See <a href=\"https://example.com/docs/next\">https://example.com/docs/next</a> and <a href=\"https://example.com/docs?lang=en\">https://example.com/docs</a>.</p>"
        );

        // Partial link styling (`<a href="...">Read <strong>this</strong> now</a>`) only styles
        // the `<strong>` segment instead of spreading bold across the entire label.
        let partial_blocks = parse_message_blocks(&MessageBody {
            plain: "Read this now".into(),
            html: Some(
                "<p><a href=\"https://example.com\">Read <strong>this</strong> now</a></p>".into(),
            ),
            mentions: crate::Mentions::default(),
        });
        assert_eq!(
            partial_blocks,
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Link {
                        label: "Read ".into(),
                        url: "https://example.com".into(),
                    },
                    InlineSpan::StyledLink {
                        label: "this".into(),
                        url: "https://example.com".into(),
                        bold: true,
                        italic: false,
                        underline: false,
                        strikethrough: false,
                    },
                    InlineSpan::Link {
                        label: " now".into(),
                        url: "https://example.com".into(),
                    },
                ],
            }]
        );

        // Single line with 2,500 bare URLs MUST run in strict O(N) without quadratic `\n` rescans.
        let many_urls = (0..2_500)
            .map(|i| format!("https://example.com/{i}"))
            .collect::<Vec<_>>()
            .join(" ");
        let t_urls = std::time::Instant::now();
        let prose_flags = check_markdown_prose_ranges(&many_urls, &[(0, 21)]);
        let parsed_urls = parse_message_blocks(&MessageBody {
            plain: many_urls,
            html: None,
            mentions: crate::Mentions::default(),
        });
        assert!(
            t_urls.elapsed() < std::time::Duration::from_secs(1),
            "2.5k single-line bare URLs took too long: {:?}",
            t_urls.elapsed()
        );
        assert_eq!(prose_flags, vec![true]);
        assert!(!parsed_urls.is_empty());

        // Exact whole-span Markdown link matches in `check_markdown_link_ranges` (both plain and
        // inside styled spans like `**[Alex](url)**`, NOT inside inline code, spoilers, or
        // substrings like `@room`), while `check_markdown_prose_ranges` keeps Markdown link syntax
        // excluded from plain prose.
        let md_doc = "See [Alex](https://matrix.to/#/@a:alkem.io) and `[Alex](https://matrix.to/#/@a:alkem.io)` and **[Alex](https://matrix.to/#/@a:alkem.io)** and ||[Alex](https://matrix.to/#/@a:alkem.io)|| and [@room](https://example.com)";
        let md_token = "[Alex](https://matrix.to/#/@a:alkem.io)";
        let live_md_start = md_doc.find(md_token).unwrap();
        let live_md_end = live_md_start + md_token.len();
        let code_md_start = md_doc[live_md_end..].find(md_token).unwrap() + live_md_end;
        let code_md_end = code_md_start + md_token.len();
        let bold_md_start = md_doc[code_md_end..].find(md_token).unwrap() + code_md_end;
        let bold_md_end = bold_md_start + md_token.len();
        let spoiler_md_start = md_doc[bold_md_end..].find(md_token).unwrap() + bold_md_end;
        let spoiler_md_end = spoiler_md_start + md_token.len();
        let room_sub_start = md_doc.find("@room").unwrap();
        assert_eq!(
            check_markdown_link_ranges(
                md_doc,
                &[
                    (live_md_start, live_md_end),
                    (code_md_start, code_md_end),
                    (bold_md_start, bold_md_end),
                    (spoiler_md_start, spoiler_md_end),
                    (room_sub_start, room_sub_start + "@room".len()),
                ]
            ),
            vec![true, false, true, false, false]
        );
        assert_eq!(
            check_markdown_prose_ranges(
                md_doc,
                &[
                    (live_md_start, live_md_end),
                    (bold_md_start, bold_md_end),
                    (room_sub_start, room_sub_start + "@room".len()),
                ]
            ),
            vec![false, false, false]
        );
        assert_eq!(
            format_message_markdown_with_mention_ranges(
                "**[Docs](https://example.com/docs)**!",
                &[]
            ),
            Some("<p><strong><a href=\"https://example.com/docs\">Docs</a></strong>!</p>".into())
        );
        assert_eq!(
            format_message_markdown_with_mention_ranges(
                "*[Docs](https://example.com/docs)* ~~[Docs](https://example.com/docs)~~ <u>[Docs](https://example.com/docs)</u>",
                &[]
            ),
            Some(
                "<p><em><a href=\"https://example.com/docs\">Docs</a></em> <del><a href=\"https://example.com/docs\">Docs</a></del> <u><a href=\"https://example.com/docs\">Docs</a></u></p>"
                    .into()
            )
        );
        // Backslash-escaped `\[` inside bold MUST NOT parse as a live Markdown link.
        let escaped_bold_md = "**\\[Docs](https://example.com/docs)**";
        let ebm_s = escaped_bold_md.find("[Docs]").unwrap();
        let ebm_e = ebm_s + "[Docs](https://example.com/docs)".len();
        assert_eq!(
            check_markdown_link_ranges(escaped_bold_md, &[(ebm_s, ebm_e)]),
            vec![false]
        );
        assert_eq!(
            format_message_markdown_with_mention_ranges(escaped_bold_md, &[]),
            Some("<p><strong>\\[Docs](https://example.com/docs)</strong></p>".into())
        );
        // Style delimiters inside a Markdown link destination (`*`, `**`, `~~`) MUST NOT
        // prematurely close an enclosing style span.
        let star_in_url = "*[Docs](https://example.com/docs/*)*";
        let siu_s = star_in_url.find("[Docs]").unwrap();
        let siu_e = siu_s + "[Docs](https://example.com/docs/*)".len();
        assert_eq!(
            check_markdown_link_ranges(star_in_url, &[(siu_s, siu_e)]),
            vec![true]
        );
        assert_eq!(
            format_message_markdown_with_mention_ranges(star_in_url, &[]),
            Some("<p><em><a href=\"https://example.com/docs/*\">Docs</a></em></p>".into())
        );
        assert_eq!(
            format_message_markdown_with_mention_ranges(
                "**[Docs](https://example.com/docs/**)** ~~[Docs](https://example.com/docs/~~)~~",
                &[]
            ),
            Some(
                "<p><strong><a href=\"https://example.com/docs/**\">Docs</a></strong> <del><a href=\"https://example.com/docs/~~\">Docs</a></del></p>"
                    .into()
            )
        );
        // Balanced parentheses inside a Markdown link destination MUST preserve link precedence
        // over enclosing style delimiters (`*[Docs](https://example.com/wiki/Name_(topic)/*)*`).
        let balanced_paren_italic = "*[Docs](https://example.com/wiki/Name_(topic)/*)*";
        let bpi_s = balanced_paren_italic.find("[Docs]").unwrap();
        let bpi_e = bpi_s + "[Docs](https://example.com/wiki/Name_(topic)/*)".len();
        assert_eq!(
            check_markdown_link_ranges(balanced_paren_italic, &[(bpi_s, bpi_e)]),
            vec![true]
        );
        assert_eq!(
            format_message_markdown_with_mention_ranges(balanced_paren_italic, &[]),
            Some(
                "<p><em><a href=\"https://example.com/wiki/Name_(topic)/*\">Docs</a></em></p>"
                    .into()
            )
        );
        // Backslash-escaped `\(` inside a Markdown link destination MUST NOT unbalance the paren
        // stack AND MUST unescape to `(` in the emitted `href` (CommonMark §2.4 / Example 495).
        let escaped_paren_italic = "*[Docs](https://example.com/a\\(b)*";
        let epi_s = escaped_paren_italic.find("[Docs]").unwrap();
        let epi_e = epi_s + "[Docs](https://example.com/a\\(b)".len();
        assert_eq!(
            check_markdown_link_ranges(escaped_paren_italic, &[(epi_s, epi_e)]),
            vec![true]
        );
        assert_eq!(
            format_message_markdown_with_mention_ranges(escaped_paren_italic, &[]),
            Some("<p><em><a href=\"https://example.com/a(b\">Docs</a></em></p>".into())
        );

        // Closing an inner style (`<strong><em><strong>x</strong>y</em></strong>`) restores `em`
        // for `y` instead of leaving `strong` on top of the stack.
        let nested_outer_blocks = parse_message_blocks(&MessageBody {
            plain: "xy".into(),
            html: Some("<p><strong><em><strong>x</strong>y</em></strong></p>".into()),
            mentions: crate::Mentions::default(),
        });
        assert_eq!(
            nested_outer_blocks,
            vec![RichBlock::Paragraph {
                spans: vec![InlineSpan::Bold("x".into()), InlineSpan::Italic("y".into())],
            }]
        );

        // Deeply nested style tags and thousands of leading styled whitespace runs inside an
        // anchor MUST run in strict O(N) time without `Vec::remove(0)` quadratic shifting.
        let mut nested_html = String::from("<p><a href=\"https://example.com\">");
        for i in 0..5_000 {
            if i % 2 == 0 {
                nested_html.push_str("<strong> </strong>");
            } else {
                nested_html.push_str("<em> </em>");
            }
        }
        for _ in 0..5_000 {
            nested_html.push_str("<strong>a");
        }
        for _ in 0..5_000 {
            nested_html.push_str("</strong>");
        }
        nested_html.push_str("</a></p>");
        let t_nested = std::time::Instant::now();
        let nested_blocks = parse_message_blocks(&MessageBody {
            plain: "a".repeat(5_000),
            html: Some(nested_html),
            mentions: crate::Mentions::default(),
        });
        assert!(
            t_nested.elapsed() < std::time::Duration::from_secs(1),
            "5k nested anchor styles + leading whitespace runs took too long: {:?}",
            t_nested.elapsed()
        );
        assert_eq!(nested_blocks.len(), 1);
    }

    #[test]
    fn preserved_multiword_url_prefixed_link_and_trailing_colon_preserve_href() {
        // Multi-word anchor label starting with a URL (`https://example.com/docs guide`) keeps
        // its original `href` on an unrelated edit, while stale truncated prefixes on extended
        // bare URLs are still rejected.
        let plain = "See https://example.com/docs guide and https://example.com/docs: today";
        let multi_start = plain.find("https://example.com/docs guide").unwrap();
        let multi_end = multi_start + "https://example.com/docs guide".len();
        let colon_start = plain.find("https://example.com/docs:").unwrap();
        let colon_end = colon_start + "https://example.com/docs".len();
        assert_eq!(
            check_markdown_prose_ranges(
                plain,
                &[(multi_start, multi_end), (colon_start, colon_end)]
            ),
            vec![true, true]
        );
        let html = format_message_markdown_with_mention_ranges(
            plain,
            &[
                MentionRangeTarget {
                    start_byte: multi_start,
                    end_byte: multi_end,
                    matrix_to_url: "https://target.example/real".into(),
                },
                MentionRangeTarget {
                    start_byte: colon_start,
                    end_byte: colon_end,
                    matrix_to_url: "https://target.example/colon".into(),
                },
            ],
        )
        .expect("html expected");
        assert_eq!(
            html,
            "<p>See <a href=\"https://target.example/real\">https://example.com/docs guide</a> and <a href=\"https://target.example/colon\">https://example.com/docs</a>: today</p>"
        );

        // Anti-spoof expanded label `https://example.com/docs (https://target.example/real)`
        // spanning two bare URLs also preserves its original destination cleanly.
        let spoof_plain = "Check https://example.com/docs (https://target.example/real) now";
        let spoof_start = spoof_plain.find("https://example.com/docs").unwrap();
        let spoof_end =
            spoof_start + "https://example.com/docs (https://target.example/real)".len();
        assert_eq!(
            check_markdown_prose_ranges(spoof_plain, &[(spoof_start, spoof_end)]),
            vec![true]
        );
        let spoof_html = format_message_markdown_with_mention_ranges(
            spoof_plain,
            &[MentionRangeTarget {
                start_byte: spoof_start,
                end_byte: spoof_end,
                matrix_to_url: "https://target.example/real".into(),
            }],
        )
        .expect("html expected");
        assert_eq!(
            spoof_html,
            "<p>Check <a href=\"https://target.example/real\">https://example.com/docs (https://target.example/real)</a> now</p>"
        );

        // Extending the URL in a multi-word prefix still rejects the stale truncated range.
        let extended = "See https://example.com/docs/next today";
        let ext_start = extended.find("See ").unwrap();
        let ext_stale_end = "See https://example.com/docs".len();
        assert_eq!(
            check_markdown_prose_ranges(extended, &[(ext_start, ext_stale_end)]),
            vec![false]
        );

        // Inline code containing `**` before a bold-wrapped URL MUST NOT confuse closing `**`
        // handling: Rust's CommonMark parser isolates the bold inner slice cleanly, accepting
        // `https://example.com/docs` and rejecting `https://example.com/docs` when extended to
        // `/next`, as well as rejecting `mailto:` extended with `?subject=Review`.
        let code_then_bold = "`**` **https://example.com/docs**";
        let cb_start = code_then_bold.find("https://example.com/docs").unwrap();
        let cb_end = cb_start + "https://example.com/docs".len();
        assert_eq!(
            check_markdown_prose_ranges(code_then_bold, &[(cb_start, cb_end)]),
            vec![true]
        );
        let cb_html = format_message_markdown_with_mention_ranges(
            code_then_bold,
            &[MentionRangeTarget {
                start_byte: cb_start,
                end_byte: cb_end,
                matrix_to_url: "https://target.example/bold".into(),
            }],
        )
        .expect("html expected");
        assert_eq!(
            cb_html,
            "<p><code>**</code> <strong><a href=\"https://target.example/bold\">https://example.com/docs</a></strong></p>"
        );

        let code_then_bold_ext = "`**` **https://example.com/docs/next**";
        let cbe_start = code_then_bold_ext.find("https://example.com/docs").unwrap();
        let cbe_end = cbe_start + "https://example.com/docs".len();
        assert_eq!(
            check_markdown_prose_ranges(code_then_bold_ext, &[(cbe_start, cbe_end)]),
            vec![false]
        );
        let cbe_html = format_message_markdown_with_mention_ranges(
            code_then_bold_ext,
            &[MentionRangeTarget {
                start_byte: cbe_start,
                end_byte: cbe_end,
                matrix_to_url: "https://target.example/bold".into(),
            }],
        )
        .expect("html expected");
        assert_eq!(
            cbe_html,
            "<p><code>**</code> <strong>https://example.com/docs/next</strong></p>"
        );

        let mailto_ext = "Email mailto:alice@example.com?subject=Review";
        let me_start = mailto_ext.find("mailto:alice@example.com").unwrap();
        let me_end = me_start + "mailto:alice@example.com".len();
        assert_eq!(
            check_markdown_prose_ranges(mailto_ext, &[(me_start, me_end)]),
            vec![false]
        );

        // Balanced vs unbalanced trailing `)`/`]` in `UrlTokenIndex` must match
        // `trim_trailing_url_punctuation` identically AND run in O(N + M log N) even with
        // thousands of overlapping URL-shaped ranges inside a single whitespace-free run.
        let parens_doc = "**https://example.com/a(b)) https://example.com/a(b)**";
        let p1_s = parens_doc.find("https://example.com/a(b))").unwrap();
        let p1_e = p1_s + "https://example.com/a(b)".len();
        let p2_s = parens_doc.rfind("https://example.com/a(b)").unwrap();
        let p2_trunc_e = p2_s + "https://example.com/a(b".len();
        assert_eq!(
            check_markdown_prose_ranges(parens_doc, &[(p1_s, p1_e), (p2_s, p2_trunc_e)]),
            vec![true, false]
        );

        let long_url = format!("**https://example.com/{}**", "a".repeat(20_000));
        let overlapping_queries: Vec<(usize, usize)> = (0..5_000).map(|k| (2, 22 + k)).collect();
        let t_url = std::time::Instant::now();
        let url_flags = check_markdown_prose_ranges(&long_url, &overlapping_queries);
        assert!(
            t_url.elapsed() < std::time::Duration::from_secs(1),
            "5k overlapping URL queries in 20k token took too long: {:?}",
            t_url.elapsed()
        );
        assert!(url_flags.iter().all(|&f| !f));

        // Extending a URL at the END of a multi-word styled link label (`**Guide https://example.com/docs/next**`)
        // MUST reject the stale `Guide https://example.com/docs` range in both prose check and rendering!
        let styled_tail_ext = "**Guide https://example.com/docs/next**";
        let ste_s = styled_tail_ext.find("Guide ").unwrap();
        let ste_stale_e = ste_s + "Guide https://example.com/docs".len();
        let ste_full_e = ste_s + "Guide https://example.com/docs/next".len();
        assert_eq!(
            check_markdown_prose_ranges(
                styled_tail_ext,
                &[(ste_s, ste_stale_e), (ste_s, ste_full_e)]
            ),
            vec![false, true]
        );
        let ste_html = format_message_markdown_with_mention_ranges(
            styled_tail_ext,
            &[MentionRangeTarget {
                start_byte: ste_s,
                end_byte: ste_stale_e,
                matrix_to_url: "https://target.example/stale".into(),
            }],
        )
        .expect("html expected");
        assert_eq!(
            ste_html,
            "<p><strong>Guide https://example.com/docs/next</strong></p>"
        );

        // Apostrophes inside `mailto:` AND HTTP(S) paths MUST allow internal `'`, reject stale
        // truncated prefixes when extended, and STILL terminate cleanly at a closing quote before
        // a following URL (`'mailto:o'connor@example.com',https://example.com/docs`).
        let apo_ext = "Email mailto:o'connor@example.com?subject=Review";
        let ae_s = apo_ext.find("mailto:").unwrap();
        let ae_stale_e = ae_s + "mailto:o'connor@example.com".len();
        let ae_full_e = apo_ext.len();
        assert_eq!(
            check_markdown_prose_ranges(apo_ext, &[(ae_s, ae_stale_e), (ae_s, ae_full_e)]),
            vec![false, true]
        );
        let http_apo_ext = "See https://example.com/o'connor/next";
        let hae_s = http_apo_ext.find("https://").unwrap();
        let hae_stale_e = hae_s + "https://example.com/o'connor".len();
        let hae_full_e = http_apo_ext.len();
        assert_eq!(
            check_markdown_prose_ranges(http_apo_ext, &[(hae_s, hae_stale_e), (hae_s, hae_full_e)]),
            vec![false, true]
        );
        let quoted_pair = "'mailto:o'connor@example.com',https://example.com/docs";
        let qp_mail_s = quoted_pair.find("mailto:").unwrap();
        let qp_mail_e = qp_mail_s + "mailto:o'connor@example.com".len();
        assert_eq!(
            check_markdown_prose_ranges(quoted_pair, &[(qp_mail_s, qp_mail_e)]),
            vec![true]
        );
        let qp_html = format_message_markdown_with_mention_ranges(
            quoted_pair,
            &[MentionRangeTarget {
                start_byte: qp_mail_s,
                end_byte: qp_mail_e,
                matrix_to_url: "mailto:o'connor@example.com".into(),
            }],
        )
        .expect("html expected");
        assert_eq!(
            qp_html,
            "<p>'<a href=\"mailto:o'connor@example.com\">mailto:o'connor@example.com</a>',<a href=\"https://example.com/docs\">https://example.com/docs</a></p>"
        );
        let apo_quoted = "Email 'mailto:o'connor@example.com'.";
        let aq_s = apo_quoted.find("mailto:").unwrap();
        let aq_e = aq_s + "mailto:o'connor@example.com".len();
        assert_eq!(
            check_markdown_prose_ranges(apo_quoted, &[(aq_s, aq_e)]),
            vec![true]
        );

        let quoted_http_apo = "'https://example.com/o'/next'";
        let qha_s = quoted_http_apo.find("https://").unwrap();
        let qha_stale_e = qha_s + "https://example.com/o'".len();
        let qha_full_e = qha_s + "https://example.com/o'/next".len();
        assert_eq!(
            check_markdown_prose_ranges(
                quoted_http_apo,
                &[(qha_s, qha_stale_e), (qha_s, qha_full_e)]
            ),
            vec![false, true]
        );

        // `parse_message_blocks_for_edit` collapses inner style runs inside ONE `<a>` into a
        // single `InlineSpan::Link`, while keeping two separate adjacent same-URL `<a>` elements
        // distinct (`URL=https://example.com/docs` + `(more)`).
        let collapsed_single = parse_message_blocks_for_edit(
            "https://example.com/o'/next",
            Some(
                "<a href=\"https://dest.example\">https://example.com/o<strong>'/next</strong></a>",
            ),
        );
        assert_eq!(
            collapsed_single,
            vec![RichBlock::Paragraph {
                spans: vec![InlineSpan::Link {
                    label: "https://example.com/o'/next".into(),
                    url: "https://dest.example".into(),
                }],
            }]
        );
        let distinct_adjacent = parse_message_blocks_for_edit(
            "URL=https://example.com/docs(more)",
            Some(
                "<a href=\"https://dest.example\">URL=https://example.com/docs</a><a href=\"https://dest.example\"><strong>(more)</strong></a>",
            ),
        );
        assert_eq!(
            distinct_adjacent,
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Link {
                        label: "URL=https://example.com/docs".into(),
                        url: "https://dest.example".into(),
                    },
                    InlineSpan::Link {
                        label: "(more)".into(),
                        url: "https://dest.example".into(),
                    },
                ],
            }]
        );
        // Adjacent anchors sharing a boundary inside a bare URL (`URL=https://example.com/docs` + `(more)`)
        // must BOTH validate and render with their original destinations on unrelated edits!
        let adj_plain = "URL=https://example.com/docs(more)!";
        assert_eq!(
            check_markdown_prose_ranges(adj_plain, &[(0, 28), (28, 34)]),
            vec![true, true]
        );
        let adj_html = format_message_markdown_with_mention_ranges(
            adj_plain,
            &[
                MentionRangeTarget {
                    start_byte: 0,
                    end_byte: 28,
                    matrix_to_url: "https://dest.example".into(),
                },
                MentionRangeTarget {
                    start_byte: 28,
                    end_byte: 34,
                    matrix_to_url: "https://dest.example".into(),
                },
            ],
        )
        .expect("html expected");
        assert_eq!(
            adj_html,
            "<p><a href=\"https://dest.example\">URL=https://example.com/docs</a><a href=\"https://dest.example\">(more)</a>!</p>"
        );
        // Multi-line `<br>` inside an anchor splits cleanly per line for edit reconstruction.
        let br_edit = parse_message_blocks_for_edit(
            "Read\nmore",
            Some("<a href=\"https://dest.example\">Read<br>more</a>"),
        );
        assert_eq!(
            br_edit,
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Link {
                        label: "Read".into(),
                        url: "https://dest.example".into(),
                    },
                    InlineSpan::Text("\n".into()),
                    InlineSpan::Link {
                        label: "more".into(),
                        url: "https://dest.example".into(),
                    },
                ],
            }]
        );
        // Apostrophe followed by `.pdf` or `;v=2` path parameter MUST NOT truncate at `'`.
        let quoted_ext_pdf = "'https://example.com/parents'.pdf'";
        let qep_s = quoted_ext_pdf.find("https://").unwrap();
        let qep_stale_e = qep_s + "https://example.com/parents'".len();
        let qep_full_e = qep_s + "https://example.com/parents'.pdf".len();
        assert_eq!(
            check_markdown_prose_ranges(
                quoted_ext_pdf,
                &[(qep_s, qep_stale_e), (qep_s, qep_full_e)]
            ),
            vec![false, true]
        );
        let semi_param = "https://example.com/name';v=2";
        let sp_stale_e = "https://example.com/name'".len();
        assert_eq!(
            check_markdown_prose_ranges(semi_param, &[(0, sp_stale_e), (0, semi_param.len())]),
            vec![false, true]
        );
        let query_after_quote = "https://example.com/name'?a=1";
        assert_eq!(
            check_markdown_prose_ranges(
                query_after_quote,
                &[(0, sp_stale_e), (0, query_after_quote.len())]
            ),
            vec![false, true]
        );
        let comma_quoted_pair = "'https://example.com/a','https://example.com/b'";
        let cqp_blocks = parse_message_blocks_for_edit(comma_quoted_pair, None);
        assert_eq!(
            cqp_blocks,
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("'".into()),
                    InlineSpan::Link {
                        label: "https://example.com/a".into(),
                        url: "https://example.com/a".into(),
                    },
                    InlineSpan::Text("','".into()),
                    InlineSpan::Link {
                        label: "https://example.com/b".into(),
                        url: "https://example.com/b".into(),
                    },
                    InlineSpan::Text("'".into()),
                ],
            }]
        );
        let semi_quoted_pair = "'https://example.com/a';'https://example.com/b'";
        let sqp_blocks = parse_message_blocks_for_edit(semi_quoted_pair, None);
        assert_eq!(
            sqp_blocks,
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("'".into()),
                    InlineSpan::Link {
                        label: "https://example.com/a".into(),
                        url: "https://example.com/a".into(),
                    },
                    InlineSpan::Text("';'".into()),
                    InlineSpan::Link {
                        label: "https://example.com/b".into(),
                        url: "https://example.com/b".into(),
                    },
                    InlineSpan::Text("'".into()),
                ],
            }]
        );
        let sqp_a_s = 1;
        let sqp_a_e = sqp_a_s + "https://example.com/a".len();
        let sqp_b_s = semi_quoted_pair.find("https://example.com/b").unwrap();
        let sqp_b_e = sqp_b_s + "https://example.com/b".len();
        assert_eq!(
            check_markdown_prose_ranges(
                semi_quoted_pair,
                &[(sqp_a_s, sqp_a_e), (sqp_b_s, sqp_b_e)]
            ),
            vec![true, true]
        );
        // Unquoted URL containing `';https://...` MUST stay a single URL (no opening `'`).
        let unquoted_semi_scheme = "https://example.com/?q=o';https://other.example/path";
        let uss_stale_e = "https://example.com/?q=o'".len();
        assert_eq!(
            check_markdown_prose_ranges(
                unquoted_semi_scheme,
                &[(0, uss_stale_e), (0, unquoted_semi_scheme.len())]
            ),
            vec![false, true]
        );
        assert_eq!(
            parse_message_blocks_for_edit(unquoted_semi_scheme, None),
            vec![RichBlock::Paragraph {
                spans: vec![InlineSpan::Link {
                    label: unquoted_semi_scheme.into(),
                    url: unquoted_semi_scheme.into(),
                }],
            }]
        );
        // Quoted URLs wrapped in parens (`'(https://example.com/docs)'`,
        // `'See (https://example.com/docs)'`, `'(https://example.com/a)';'(https://example.com/b)'`)
        // MUST strip trailing `)'` and link the clean URL.
        assert_eq!(
            parse_message_blocks_for_edit("'(https://example.com/docs)'", None),
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("'(".into()),
                    InlineSpan::Link {
                        label: "https://example.com/docs".into(),
                        url: "https://example.com/docs".into(),
                    },
                    InlineSpan::Text(")'".into()),
                ],
            }]
        );
        assert_eq!(
            parse_message_blocks_for_edit("'See (https://example.com/docs)'", None),
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("'See (".into()),
                    InlineSpan::Link {
                        label: "https://example.com/docs".into(),
                        url: "https://example.com/docs".into(),
                    },
                    InlineSpan::Text(")'".into()),
                ],
            }]
        );
        assert_eq!(
            parse_message_blocks_for_edit(
                "'(https://example.com/a)';'(https://example.com/b)'",
                None
            ),
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("'(".into()),
                    InlineSpan::Link {
                        label: "https://example.com/a".into(),
                        url: "https://example.com/a".into(),
                    },
                    InlineSpan::Text(")';'(".into()),
                    InlineSpan::Link {
                        label: "https://example.com/b".into(),
                        url: "https://example.com/b".into(),
                    },
                    InlineSpan::Text(")'".into()),
                ],
            }]
        );
        // Unquoted URLs ending in an apostrophe MUST preserve the trailing `'` (even after
        // prose contractions/elisions like `'90s`), while parenthesized URLs inside quoted
        // inline-formatted text (`'See **chapter** (https://example.com/docs)'`) terminate
        // cleanly at the matching `)`.
        assert_eq!(
            parse_message_blocks_for_edit("https://example.com/files/parents'", None),
            vec![RichBlock::Paragraph {
                spans: vec![InlineSpan::Link {
                    label: "https://example.com/files/parents'".into(),
                    url: "https://example.com/files/parents'".into(),
                }],
            }]
        );
        let nineties = "The '90s forecast: https://example.com/files/parents'";
        let n_url_s = nineties.find("https://").unwrap();
        let n_stale_e = n_url_s + "https://example.com/files/parents".len();
        assert_eq!(
            check_markdown_prose_ranges(
                nineties,
                &[(n_url_s, n_stale_e), (n_url_s, nineties.len())]
            ),
            vec![false, true]
        );
        assert_eq!(
            parse_message_blocks_for_edit(nineties, None),
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("The '90s forecast: ".into()),
                    InlineSpan::Link {
                        label: "https://example.com/files/parents'".into(),
                        url: "https://example.com/files/parents'".into(),
                    },
                ],
            }]
        );
        let bold_quoted_paren = "'See **chapter** (https://example.com/docs)'";
        let bqp_s = bold_quoted_paren.find("https://").unwrap();
        let bqp_e = bqp_s + "https://example.com/docs".len();
        assert_eq!(
            check_markdown_prose_ranges(bold_quoted_paren, &[(bqp_s, bqp_e)]),
            vec![true]
        );
        assert_eq!(
            format_message_markdown_with_mention_ranges(bold_quoted_paren, &[]),
            Some(
                "<p>'See <strong>chapter</strong> (<a href=\"https://example.com/docs\">https://example.com/docs</a>)'</p>"
                    .into()
            )
        );
        // Quoted phrase before `,https://...` MUST split cleanly into two links.
        let quoted_phrase_pair = "'See https://example.com/docs',https://other.example/path";
        let qpp_1_s = quoted_phrase_pair.find("https://example.com/docs").unwrap();
        let qpp_1_e = qpp_1_s + "https://example.com/docs".len();
        let qpp_2_s = quoted_phrase_pair
            .find("https://other.example/path")
            .unwrap();
        let qpp_2_e = qpp_2_s + "https://other.example/path".len();
        assert_eq!(
            check_markdown_prose_ranges(
                quoted_phrase_pair,
                &[(qpp_1_s, qpp_1_e), (qpp_2_s, qpp_2_e)]
            ),
            vec![true, true]
        );
        assert_eq!(
            parse_message_blocks_for_edit(quoted_phrase_pair, None),
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("'See ".into()),
                    InlineSpan::Link {
                        label: "https://example.com/docs".into(),
                        url: "https://example.com/docs".into(),
                    },
                    InlineSpan::Text("',".into()),
                    InlineSpan::Link {
                        label: "https://other.example/path".into(),
                        url: "https://other.example/path".into(),
                    },
                ],
            }]
        );
        // Interior `)` inside parenthesized URL (`See (https://example.com/a)b/next)`) MUST NOT
        // truncate at the first `)` — only the closing wrapper `)` at boundary trims.
        let interior_paren_url = "See (https://example.com/a)b/next)";
        let ipu_s = interior_paren_url.find("https://").unwrap();
        let ipu_stale_e = ipu_s + "https://example.com/a".len();
        let ipu_full_e = ipu_s + "https://example.com/a)b/next".len();
        assert_eq!(
            check_markdown_prose_ranges(
                interior_paren_url,
                &[(ipu_s, ipu_stale_e), (ipu_s, ipu_full_e)]
            ),
            vec![false, true]
        );
        assert_eq!(
            parse_message_blocks_for_edit(interior_paren_url, None),
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("See (".into()),
                    InlineSpan::Link {
                        label: "https://example.com/a)b/next".into(),
                        url: "https://example.com/a)b/next".into(),
                    },
                    InlineSpan::Text(")".into()),
                ],
            }]
        );
        // Apostrophe inside a bold URL MUST NOT open a prose single-quote context in rendering
        // (must match edit validation 100% on the following unquoted URL).
        let bold_apo_then_url = "**https://example.com/q='foo** https://example.com/files/parents'";
        let batu_s = bold_apo_then_url.rfind("https://").unwrap();
        let batu_stale_e = batu_s + "https://example.com/files/parents".len();
        assert_eq!(
            check_markdown_prose_ranges(
                bold_apo_then_url,
                &[(batu_s, batu_stale_e), (batu_s, bold_apo_then_url.len())]
            ),
            vec![false, true]
        );
        assert_eq!(
            format_message_markdown_with_mention_ranges(bold_apo_then_url, &[]),
            Some(
                "<p><strong>https://example.com/q='foo</strong> <a href=\"https://example.com/files/parents'\">https://example.com/files/parents'</a></p>"
                    .into()
            )
        );
        // Quoted phrases starting with digits (like `'2026 docs: ...'`) MUST still open a quote
        // and split from a following comma-separated URL cleanly.
        let year_quoted_pair = "'2026 docs: https://example.com/docs',https://other.example/path";
        let yqp_1_s = year_quoted_pair.find("https://example.com/docs").unwrap();
        let yqp_1_e = yqp_1_s + "https://example.com/docs".len();
        let yqp_2_s = year_quoted_pair.find("https://other.example/path").unwrap();
        let yqp_2_e = yqp_2_s + "https://other.example/path".len();
        assert_eq!(
            check_markdown_prose_ranges(
                year_quoted_pair,
                &[(yqp_1_s, yqp_1_e), (yqp_2_s, yqp_2_e)]
            ),
            vec![true, true]
        );
        assert_eq!(
            parse_message_blocks_for_edit(year_quoted_pair, None),
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("'2026 docs: ".into()),
                    InlineSpan::Link {
                        label: "https://example.com/docs".into(),
                        url: "https://example.com/docs".into(),
                    },
                    InlineSpan::Text("',".into()),
                    InlineSpan::Link {
                        label: "https://other.example/path".into(),
                        url: "https://other.example/path".into(),
                    },
                ],
            }]
        );
        // Inline formatting inside a name (`**O**'Connor`) MUST preserve `prev_char_alnum` across
        // the style boundary so the apostrophe does not open a single-quote context.
        let bold_oconnor = "**O**'Connor reports https://example.com/files/parents'";
        let bo_s = bold_oconnor.find("https://").unwrap();
        let bo_stale_e = bo_s + "https://example.com/files/parents".len();
        assert_eq!(
            check_markdown_prose_ranges(
                bold_oconnor,
                &[(bo_s, bo_stale_e), (bo_s, bold_oconnor.len())]
            ),
            vec![false, true]
        );
        assert_eq!(
            format_message_markdown_with_mention_ranges(bold_oconnor, &[]),
            Some(
                "<p><strong>O</strong>'Connor reports <a href=\"https://example.com/files/parents'\">https://example.com/files/parents'</a></p>"
                    .into()
            )
        );
        // Plural possessive (`parents' files`) inside quoted prose MUST still allow a subsequent
        // `',https://...` list separator to split into two links, while an unambiguous closed
        // quote (`'ok'`) MUST NOT split a later unquoted URL containing `';https://...`.
        let possessive_quoted_pair =
            "'See parents' files at https://example.com/docs',https://other.example/path";
        let pqp_1_s = possessive_quoted_pair
            .find("https://example.com/docs")
            .unwrap();
        let pqp_1_e = pqp_1_s + "https://example.com/docs".len();
        let pqp_2_s = possessive_quoted_pair
            .find("https://other.example/path")
            .unwrap();
        let pqp_2_e = pqp_2_s + "https://other.example/path".len();
        assert_eq!(
            check_markdown_prose_ranges(
                possessive_quoted_pair,
                &[(pqp_1_s, pqp_1_e), (pqp_2_s, pqp_2_e)]
            ),
            vec![true, true]
        );
        assert_eq!(
            parse_message_blocks_for_edit(possessive_quoted_pair, None),
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("'See parents' files at ".into()),
                    InlineSpan::Link {
                        label: "https://example.com/docs".into(),
                        url: "https://example.com/docs".into(),
                    },
                    InlineSpan::Text("',".into()),
                    InlineSpan::Link {
                        label: "https://other.example/path".into(),
                        url: "https://other.example/path".into(),
                    },
                ],
            }]
        );
        let closed_ok_then_semi =
            "He said 'ok' and https://example.com/?q=o';https://other.example/path";
        let cots_s = closed_ok_then_semi.find("https://example.com").unwrap();
        let cots_stale_e = cots_s + "https://example.com/?q=o'".len();
        assert_eq!(
            check_markdown_prose_ranges(
                closed_ok_then_semi,
                &[(cots_s, cots_stale_e), (cots_s, closed_ok_then_semi.len())]
            ),
            vec![false, true]
        );
        // Nested rejected Markdown link candidates MUST stay strictly O(N) (no full-slice
        // destination unescape on rejected candidates).
        let mut nested_rejected = String::with_capacity(16_000 * 6);
        for _ in 0..16_000 {
            nested_rejected.push_str("[a](x");
        }
        for _ in 0..16_000 {
            nested_rejected.push(')');
        }
        let t_rej = std::time::Instant::now();
        let _ = check_markdown_link_ranges(&nested_rejected, &[(0, 6)]);
        assert!(
            t_rej.elapsed() < std::time::Duration::from_secs(1),
            "nested rejected Markdown links must parse in strict O(N), took {:?}",
            t_rej.elapsed()
        );
        assert_eq!(
            parse_message_blocks_for_edit(
                "'https://example.com/parents'.pdf' and https://example.com/files/parents'",
                None
            ),
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("'".into()),
                    InlineSpan::Link {
                        label: "https://example.com/parents'.pdf".into(),
                        url: "https://example.com/parents'.pdf".into(),
                    },
                    InlineSpan::Text("' and ".into()),
                    InlineSpan::Link {
                        label: "https://example.com/files/parents'".into(),
                        url: "https://example.com/files/parents'".into(),
                    },
                ],
            }]
        );

        // Bare URLs immediately after non-ASCII / CJK text (`参照https://example.com/docs`)
        // MUST still auto-link cleanly.
        let cjk_blocks = parse_message_blocks(&MessageBody {
            plain: "参照https://example.com/docs".into(),
            html: None,
            mentions: crate::Mentions::default(),
        });
        assert_eq!(
            cjk_blocks,
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("参照".into()),
                    InlineSpan::Link {
                        label: "https://example.com/docs".into(),
                        url: "https://example.com/docs".into(),
                    },
                ],
            }]
        );
    }
}
