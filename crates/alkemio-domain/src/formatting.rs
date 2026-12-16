use serde::{Deserialize, Serialize};

use crate::MessageBody;

/// Safe, platform-independent rich block AST for rendering chat messages across all native shells.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum RichBlock {
    Paragraph {
        spans: Vec<InlineSpan>,
    },
    CodeBlock {
        language: Option<String>,
        code: String,
    },
}

/// Inline text or code span inside a [`RichBlock::Paragraph`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum InlineSpan {
    Text(String),
    Code(String),
}

/// Converts Markdown inline code (`` `...` ``) and fenced code blocks (```` ```lang ... ``` ````
/// or ```` ~~~lang ... ~~~ ````) into safe Matrix `org.matrix.custom.html`.
///
/// Returns `None` when the input contains no code spans or fenced code blocks so plain text
/// messages stay compact on the wire without redundant `format`/`formatted_body` fields.
pub fn format_message_markdown(plain: &str) -> Option<String> {
    let blocks = parse_markdown_blocks(plain);
    let has_code = blocks.iter().any(|block| match block {
        RichBlock::CodeBlock { .. } => true,
        RichBlock::Paragraph { spans } => spans.iter().any(|s| matches!(s, InlineSpan::Code(_))),
    });
    if !has_code {
        return None;
    }

    let mut html = String::new();
    for block in blocks {
        match block {
            RichBlock::Paragraph { spans } => {
                html.push_str("<p>");
                for span in spans {
                    match span {
                        InlineSpan::Text(t) => push_escaped_text_with_br(&mut html, &t),
                        InlineSpan::Code(c) => {
                            html.push_str("<code>");
                            push_escaped_html(&mut html, &c);
                            html.push_str("</code>");
                        }
                    }
                }
                html.push_str("</p>");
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

/// Parses a [`MessageBody`] into safe [`RichBlock`]s for native UI rendering.
///
/// - When `body.html` is present AND contains at least one code span (`<code>`) or fenced
///   code block (`<pre>`), extracts `<pre><code class="language-...">` blocks and inline
///   `<code>` spans while safely stripping unsupported/unsafe HTML tags and decoding entities.
/// - When `body.html` is absent OR contains no code markup (e.g. an HTML `<a href="...">`
///   link whose full URL only appears in `body.plain`), falls back to parsing Markdown
///   fences/backticks in `body.plain` so non-code formatted content is never discarded.
pub fn parse_message_blocks(body: &MessageBody) -> Vec<RichBlock> {
    if let Some(html) = body.html.as_deref().filter(|s| !s.trim().is_empty())
        && let Some(blocks) = parse_matrix_html_blocks(html)
        && has_code_markup(&blocks)
    {
        return blocks;
    }
    parse_markdown_blocks(&body.plain)
}

fn has_code_markup(blocks: &[RichBlock]) -> bool {
    blocks.iter().any(|block| match block {
        RichBlock::CodeBlock { .. } => true,
        RichBlock::Paragraph { spans } => spans.iter().any(|s| matches!(s, InlineSpan::Code(_))),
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

// ---- Markdown Parser (Fenced Code Blocks + Inline Backticks) ----

fn parse_markdown_blocks(input: &str) -> Vec<RichBlock> {
    let normalized = input.replace("\r\n", "\n").replace('\r', "\n");
    let lines: Vec<&str> = normalized.split('\n').collect();

    // Precompute suffix maximum closing-fence lengths in O(N) so unmatched opening fences
    // fail in O(1), while matched fences jump `i = end + 1`, guaranteeing strict O(N) time.
    let mut max_close_backtick = vec![0usize; lines.len()];
    let mut max_close_tilde = vec![0usize; lines.len()];
    let mut suffix_bt = 0usize;
    let mut suffix_tl = 0usize;
    for idx in (0..lines.len()).rev() {
        max_close_backtick[idx] = suffix_bt;
        max_close_tilde[idx] = suffix_tl;
        if let Some((ch, len)) = parse_fence_close_len(lines[idx]) {
            if ch == '`' {
                suffix_bt = suffix_bt.max(len);
            } else {
                suffix_tl = suffix_tl.max(len);
            }
        }
    }

    let mut blocks = Vec::new();
    let mut prose_lines: Vec<&str> = Vec::new();
    let mut i = 0;

    while i < lines.len() {
        if let Some((fence_char, fence_len, lang)) = parse_fence_open(lines[i]) {
            let max_after = if fence_char == '`' {
                max_close_backtick[i]
            } else {
                max_close_tilde[i]
            };
            if fence_len <= max_after {
                let mut close_idx = None;
                let mut j = i + 1;
                while j < lines.len() {
                    if is_fence_close(lines[j], fence_char, fence_len) {
                        close_idx = Some(j);
                        break;
                    }
                    j += 1;
                }
                if let Some(end) = close_idx {
                    flush_prose_lines(&mut blocks, &mut prose_lines);
                    let code = lines[i + 1..end].join("\n");
                    blocks.push(RichBlock::CodeBlock {
                        language: lang,
                        code,
                    });
                    i = end + 1;
                    continue;
                }
            }
        }
        prose_lines.push(lines[i]);
        i += 1;
    }

    flush_prose_lines(&mut blocks, &mut prose_lines);
    blocks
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

fn flush_prose_lines(blocks: &mut Vec<RichBlock>, prose_lines: &mut Vec<&str>) {
    if prose_lines.is_empty() {
        return;
    }
    // Trim blank separator lines adjacent to fenced code blocks in O(N) via slice bounds
    // (never `Vec::remove(0)` in a loop, which would be O(N^2) on large blank prefixes).
    let Some(first) = prose_lines.iter().position(|l| !l.is_empty()) else {
        prose_lines.clear();
        return;
    };
    let last = prose_lines
        .iter()
        .rposition(|l| !l.is_empty())
        .unwrap_or(first);
    let joined = prose_lines[first..=last].join("\n");
    prose_lines.clear();
    let spans = parse_inline_code(&joined);
    if !spans.is_empty() {
        blocks.push(RichBlock::Paragraph { spans });
    }
}

fn parse_inline_code(text: &str) -> Vec<InlineSpan> {
    if !text.contains('`') {
        return if text.is_empty() {
            Vec::new()
        } else {
            vec![InlineSpan::Text(text.to_string())]
        };
    }

    // Index all backtick runs by length in one O(N) pass so matching runs never rescan the
    // suffix on unmatched backticks.
    let bytes = text.as_bytes();
    let mut runs_by_len: std::collections::HashMap<usize, Vec<(usize, usize)>> =
        std::collections::HashMap::new();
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
    let mut run_cursors: std::collections::HashMap<usize, usize> = std::collections::HashMap::new();

    let mut spans: Vec<InlineSpan> = Vec::new();
    let mut text_buf = String::new();
    let mut i = 0;

    while i < bytes.len() {
        if bytes[i] == b'`' {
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
                // CommonMark §6.1: strip one leading + trailing space if both present and non-all-space.
                let code = if raw_code.len() >= 2
                    && raw_code.starts_with(' ')
                    && raw_code.ends_with(' ')
                    && raw_code.bytes().any(|b| b != b' ')
                {
                    &raw_code[1..raw_code.len() - 1]
                } else {
                    raw_code
                };
                if !code.is_empty() {
                    if !text_buf.is_empty() {
                        push_text_span(&mut spans, std::mem::take(&mut text_buf));
                    }
                    spans.push(InlineSpan::Code(code.to_string()));
                    i = close_end;
                    continue;
                }
            }

            // Unmatched backticks stay literal text.
            text_buf.push_str(&text[start..i]);
        } else {
            let ch = text[i..].chars().next().unwrap();
            text_buf.push(ch);
            i += ch.len_utf8();
        }
    }

    if !text_buf.is_empty() {
        push_text_span(&mut spans, text_buf);
    }
    spans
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

fn parse_matrix_html_blocks(html: &str) -> Option<Vec<RichBlock>> {
    let mut blocks: Vec<RichBlock> = Vec::new();
    let mut cur_spans: Vec<InlineSpan> = Vec::new();
    let mut in_pre = false;
    let mut in_inline_code = false;
    let mut pre_lang: Option<String> = None;
    let mut pre_buf = String::new();
    let mut inline_code_buf = String::new();
    let mut skip_tag_depth: usize = 0;
    // Active `<a href="...">` state: `(safe_href, collected_visible_label)` so mixed
    // code + link HTML messages never lose link URLs when rendered. If an anchor carries a
    // destination we cannot reliably parse/preserve, return `None` to fall back to `plain`.
    let mut active_link: Option<(String, String)> = None;

    let mut rest = html;
    while !rest.is_empty() {
        if let Some(lt_pos) = rest.find('<') {
            if lt_pos > 0 && skip_tag_depth == 0 {
                let decoded = decode_html_entities(&rest[..lt_pos]);
                if in_pre {
                    pre_buf.push_str(&decoded);
                } else if in_inline_code {
                    if let Some((_, ref mut label)) = active_link {
                        label.push_str(&decoded);
                    }
                    inline_code_buf.push_str(&decoded);
                } else {
                    if let Some((_, ref mut label)) = active_link {
                        label.push_str(&decoded);
                    }
                    push_text_span(&mut cur_spans, decoded);
                }
            }

            let after_lt = &rest[lt_pos + 1..];
            // Handle HTML comments (`<!-- ... -->`) BEFORE tag attribute scanning so quotes
            // or apostrophes inside comments (e.g. `<!-- don't show -->`) never break parsing.
            if let Some(comment_rest) = after_lt.strip_prefix("!--") {
                if let Some(end_pos) = comment_rest.find("-->") {
                    rest = &comment_rest[end_pos + 3..];
                } else {
                    break;
                }
                continue;
            }
            let Some(gt_pos) = find_html_tag_end(after_lt) else {
                // Malformed unclosed `<`: treat literally if not skipping.
                if skip_tag_depth == 0 {
                    let decoded = decode_html_entities(&rest[lt_pos..]);
                    if in_pre {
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
            // Preserve the complete unstripped `tag_body` (without `.trim_end_matches('/')`)
            // so unquoted attribute values like `href=https://alkem.io/` keep their trailing `/`.
            let tag_body = raw_tag.trim_start_matches('/').trim();
            let tag_name = tag_body
                .split(|c: char| c.is_ascii_whitespace() || c == '/')
                .next()
                .unwrap_or("")
                .to_ascii_lowercase();

            // Completely ignore dangerous tags and their inner text (`<script>`, `<style>`).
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
                "pre" => {
                    if !is_closing {
                        flush_html_paragraph(&mut blocks, &mut cur_spans);
                        in_pre = true;
                        pre_lang = extract_language_class(tag_body);
                        pre_buf.clear();
                    } else if in_pre {
                        let code = pre_buf.strip_suffix('\n').unwrap_or(&pre_buf).to_string();
                        blocks.push(RichBlock::CodeBlock {
                            language: pre_lang.take(),
                            code,
                        });
                        pre_buf.clear();
                        in_pre = false;
                    }
                }
                "code" => {
                    if in_pre {
                        if !is_closing && pre_lang.is_none() {
                            pre_lang = extract_language_class(tag_body);
                        }
                    } else if !is_closing {
                        in_inline_code = true;
                        inline_code_buf.clear();
                    } else if in_inline_code {
                        if !inline_code_buf.is_empty() {
                            cur_spans.push(InlineSpan::Code(std::mem::take(&mut inline_code_buf)));
                        }
                        in_inline_code = false;
                    }
                }
                "br" => {
                    if in_pre {
                        pre_buf.push('\n');
                    } else if in_inline_code {
                        inline_code_buf.push('\n');
                    } else {
                        push_text_span(&mut cur_spans, "\n".to_string());
                    }
                }
                "a" => {
                    if !in_pre {
                        if !is_closing {
                            match parse_anchor_href(tag_body) {
                                AnchorHref::Safe(href) => {
                                    active_link = Some((href, String::new()));
                                }
                                AnchorHref::None => {}
                                AnchorHref::Unpreservable => {
                                    // Anchor had an unreadable or non-http/https href; fall back
                                    // to `body.plain` so we never silently drop or mangle a link.
                                    return None;
                                }
                            }
                        } else if let Some((href, label)) = active_link.take() {
                            let trimmed_label = label.trim();
                            if trimmed_label != href {
                                let suffix = if trimmed_label.is_empty() {
                                    href
                                } else {
                                    format!(" ({href})")
                                };
                                if !cur_spans.is_empty() {
                                    push_text_span(&mut cur_spans, suffix);
                                } else if let Some(RichBlock::Paragraph { spans }) =
                                    blocks.last_mut()
                                {
                                    push_text_span(spans, suffix);
                                } else {
                                    push_text_span(&mut cur_spans, suffix);
                                }
                            }
                        }
                    }
                }
                "p" | "div" | "blockquote" | "li" | "h1" | "h2" | "h3" | "h4" | "h5" | "h6" => {
                    if !in_pre {
                        flush_html_paragraph(&mut blocks, &mut cur_spans);
                    }
                }
                _ => {
                    // Other safe formatting tags (`b`, `strong`, `i`, `em`, `a`, `span`, etc.)
                    // fall through cleanly to their inner text without injecting raw markup.
                }
            }
        } else {
            if skip_tag_depth == 0 {
                let decoded = decode_html_entities(rest);
                if in_pre {
                    pre_buf.push_str(&decoded);
                } else if in_inline_code {
                    inline_code_buf.push_str(&decoded);
                } else {
                    push_text_span(&mut cur_spans, decoded);
                }
            }
            break;
        }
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
    flush_html_paragraph(&mut blocks, &mut cur_spans);
    Some(blocks)
}

/// Finds the closing `>` of an HTML tag while ignoring `>` inside single- or double-quoted
/// attribute values (HTML5 attribute-value tokenization).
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

fn flush_html_paragraph(blocks: &mut Vec<RichBlock>, spans: &mut Vec<InlineSpan>) {
    if spans.is_empty() {
        return;
    }
    let non_whitespace = spans.iter().any(|s| match s {
        InlineSpan::Text(t) => !t.trim().is_empty(),
        InlineSpan::Code(c) => !c.is_empty(),
    });
    if non_whitespace {
        blocks.push(RichBlock::Paragraph {
            spans: std::mem::take(spans),
        });
    } else {
        spans.clear();
    }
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

enum AnchorHref {
    Safe(String),
    None,
    Unpreservable,
}

/// Parses HTML tag attributes respecting tag/attribute boundaries, whitespace around `=`,
/// and quoted values, so `data-href="..."` or text inside another attribute never masquerades
/// as `href`.
fn parse_anchor_href(tag_body: &str) -> AnchorHref {
    // Skip tag name (`a`).
    let mut rest = tag_body.trim_start();
    let name_end = rest
        .find(|c: char| c.is_ascii_whitespace() || c == '/')
        .unwrap_or(rest.len());
    rest = &rest[name_end..];

    let mut found_href: Option<String> = None;
    let mut saw_malformed_href = false;

    while !rest.is_empty() {
        rest = rest.trim_start();
        if rest.is_empty() || rest.starts_with('/') {
            break;
        }
        // Parse attribute name up to whitespace, `=`, or `/`.
        let attr_end = rest
            .find(|c: char| c.is_ascii_whitespace() || c == '=' || c == '/')
            .unwrap_or(rest.len());
        if attr_end == 0 {
            // Unexpected punctuation inside tag; stop cleanly.
            break;
        }
        let attr_name = &rest[..attr_end];
        rest = rest[attr_end..].trim_start();

        let attr_value = if let Some(after_eq) = rest.strip_prefix('=') {
            let after_eq = after_eq.trim_start();
            if let Some(after_q) = after_eq.strip_prefix('"') {
                if let Some(close_q) = after_q.find('"') {
                    let val = &after_q[..close_q];
                    rest = &after_q[close_q + 1..];
                    Some(val)
                } else {
                    if attr_name.eq_ignore_ascii_case("href") {
                        saw_malformed_href = true;
                    }
                    break;
                }
            } else if let Some(after_q) = after_eq.strip_prefix('\'') {
                if let Some(close_q) = after_q.find('\'') {
                    let val = &after_q[..close_q];
                    rest = &after_q[close_q + 1..];
                    Some(val)
                } else {
                    if attr_name.eq_ignore_ascii_case("href") {
                        saw_malformed_href = true;
                    }
                    break;
                }
            } else {
                let val_end = after_eq
                    .find(|c: char| c.is_ascii_whitespace() || c == '>')
                    .unwrap_or(after_eq.len());
                let val = &after_eq[..val_end];
                rest = &after_eq[val_end..];
                Some(val)
            }
        } else {
            None
        };

        if attr_name.eq_ignore_ascii_case("href") {
            match attr_value {
                Some(raw) if !raw.trim().is_empty() => {
                    found_href = Some(decode_html_entities(raw.trim()));
                }
                _ => {
                    saw_malformed_href = true;
                }
            }
        }
    }

    if saw_malformed_href {
        return AnchorHref::Unpreservable;
    }
    let Some(href) = found_href else {
        return AnchorHref::None;
    };
    let lower = href.to_ascii_lowercase();
    if lower.starts_with("https://") || lower.starts_with("http://") || lower.starts_with("mailto:")
    {
        AnchorHref::Safe(href)
    } else {
        AnchorHref::Unpreservable
    }
}

fn decode_html_entities(input: &str) -> String {
    if !input.contains('&') {
        return input.to_string();
    }
    let mut out = String::with_capacity(input.len());
    let mut rest = input;
    while let Some(amp) = rest.find('&') {
        out.push_str(&rest[..amp]);
        let after = &rest[amp + 1..];
        // Bound the semicolon search window BEFORE scanning so pathological input with many
        // `&` characters and no nearby `;` remains strictly O(N) instead of O(N^2).
        let window = &after.as_bytes()[..after.len().min(13)];
        if let Some(semi) = window.iter().position(|&b| b == b';').filter(|&p| p > 0) {
            let entity = &after[..semi];
            let decoded = match entity {
                "lt" => Some('<'),
                "gt" => Some('>'),
                "amp" => Some('&'),
                "quot" => Some('"'),
                "apos" => Some('\''),
                "nbsp" => Some(' '),
                s if s.starts_with("#x") || s.starts_with("#X") => u32::from_str_radix(&s[2..], 16)
                    .ok()
                    .and_then(char::from_u32),
                s if s.starts_with('#') => s[1..].parse::<u32>().ok().and_then(char::from_u32),
                _ => None,
            };
            if let Some(ch) = decoded {
                out.push(ch);
                rest = &after[semi + 1..];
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
    fn plain_text_without_code_omits_html() {
        assert_eq!(format_message_markdown("Hello world!\nLine 2"), None);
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
    fn plain_text_fallback_renders_fenced_blocks_when_html_is_absent() {
        let body = MessageBody {
            plain: "Check:\n```go\nfmt.Println(42)\n```".into(),
            html: None,
            mentions: Mentions::default(),
        };
        let blocks = parse_message_blocks(&body);
        assert_eq!(
            blocks,
            vec![
                RichBlock::Paragraph {
                    spans: vec![InlineSpan::Text("Check:".into())],
                },
                RichBlock::CodeBlock {
                    language: Some("go".into()),
                    code: "fmt.Println(42)".into(),
                },
            ]
        );
    }

    #[test]
    fn non_code_html_preserves_plain_body_links_instead_of_dropping_urls() {
        let body = MessageBody {
            plain: "Visit Alkemio (https://alkem.io) today".into(),
            html: Some("<p>Visit <a href=\"https://alkem.io\">Alkemio</a> today</p>".into()),
            mentions: Mentions::default(),
        };
        let blocks = parse_message_blocks(&body);
        assert_eq!(
            blocks,
            vec![RichBlock::Paragraph {
                spans: vec![InlineSpan::Text(
                    "Visit Alkemio (https://alkem.io) today".into()
                )],
            }]
        );
    }

    #[test]
    fn entity_decoding_stays_linear_on_repeated_ampersands_without_semicolons() {
        let pathological = "&".repeat(50_000);
        let html = format!("<p><code>{pathological}</code></p>");
        let body = MessageBody {
            plain: pathological.clone(),
            html: Some(html),
            mentions: Mentions::default(),
        };
        let started = std::time::Instant::now();
        let blocks = parse_message_blocks(&body);
        assert!(
            started.elapsed() < std::time::Duration::from_secs(1),
            "entity decoding took too long: {:?}",
            started.elapsed()
        );
        assert_eq!(
            blocks,
            vec![RichBlock::Paragraph {
                spans: vec![InlineSpan::Code(pathological)],
            }]
        );
    }

    #[test]
    fn mixed_code_and_link_html_parses_exact_href_attribute_and_falls_back_when_unreadable() {
        // `data-href` must NOT masquerade as `href`, `>` inside a quoted attribute must NOT
        // truncate the tag, whitespace around `=` MUST parse, and unquoted trailing `/` MUST
        // be preserved!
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
                    InlineSpan::Text(
                        " and read the docs (https://alkem.io/docs/) or https://alkem.io?a=1&b=2"
                            .into()
                    ),
                ],
            }]
        );

        // Anchor with an unpreservable/unreadable href falls back cleanly to `body.plain`!
        let fallback_body = MessageBody {
            plain: "Run `make ci` and see custom://target".into(),
            html: Some(
                "<p>Run <code>make ci</code> and see <a href=\"custom://target\">target</a></p>"
                    .into(),
            ),
            mentions: Mentions::default(),
        };
        let fallback_blocks = parse_message_blocks(&fallback_body);
        assert_eq!(
            fallback_blocks,
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("Run ".into()),
                    InlineSpan::Code("make ci".into()),
                    InlineSpan::Text(" and see custom://target".into()),
                ],
            }]
        );

        // HTML comments containing apostrophes/quotes must be stripped cleanly without
        // breaking subsequent code spans.
        let comment_body = MessageBody {
            plain: "fallback".into(),
            html: Some("<code>one</code><!-- don't show --><code>two</code>".into()),
            mentions: Mentions::default(),
        };
        let comment_blocks = parse_message_blocks(&comment_body);
        assert_eq!(
            comment_blocks,
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Code("one".into()),
                    InlineSpan::Code("two".into())
                ],
            }]
        );

        // Block elements nested inside an anchor preserve BOTH code styling AND the HTML-only
        // link destination across paragraph flushes even when `body.plain` omits both!
        let block_in_link = MessageBody {
            plain: "Run make ci. Docs".into(),
            html: Some(
                "<code>make ci</code><a href=\"https://alkem.io/docs\"><div>Docs</div></a>".into(),
            ),
            mentions: Mentions::default(),
        };
        let block_link_blocks = parse_message_blocks(&block_in_link);
        assert_eq!(
            block_link_blocks,
            vec![
                RichBlock::Paragraph {
                    spans: vec![InlineSpan::Code("make ci".into())],
                },
                RichBlock::Paragraph {
                    spans: vec![InlineSpan::Text("Docs (https://alkem.io/docs)".into())],
                },
            ]
        );

        // Prefix-matching visible URLs (`docs-old` vs `docs`) must NOT suppress the real href!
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
                    InlineSpan::Text(" https://alkem.io/docs-old (https://alkem.io/docs)".into()),
                ],
            }]
        );
    }

    #[test]
    fn unmatched_fences_backticks_and_leading_blank_lines_stay_linear_on_large_inputs() {
        let many_fences = "```rust\n".repeat(5_000);
        let started = std::time::Instant::now();
        let fence_blocks = parse_message_blocks(&MessageBody {
            plain: many_fences,
            html: None,
            mentions: Mentions::default(),
        });
        assert!(
            started.elapsed() < std::time::Duration::from_secs(1),
            "unmatched fence parsing took too long: {:?}",
            started.elapsed()
        );
        assert_eq!(fence_blocks.len(), 1);

        let many_ticks = "`x ".repeat(5_000);
        let started2 = std::time::Instant::now();
        let tick_blocks = parse_message_blocks(&MessageBody {
            plain: many_ticks,
            html: None,
            mentions: Mentions::default(),
        });
        assert!(
            started2.elapsed() < std::time::Duration::from_secs(1),
            "inline backtick parsing took too long: {:?}",
            started2.elapsed()
        );
        assert_eq!(tick_blocks.len(), 1);

        let many_blanks = format!("{}hello `world`", "\n".repeat(50_000));
        let started3 = std::time::Instant::now();
        let blank_blocks = parse_message_blocks(&MessageBody {
            plain: many_blanks,
            html: None,
            mentions: Mentions::default(),
        });
        assert!(
            started3.elapsed() < std::time::Duration::from_secs(1),
            "leading blank line trimming took too long: {:?}",
            started3.elapsed()
        );
        assert_eq!(
            blank_blocks,
            vec![RichBlock::Paragraph {
                spans: vec![
                    InlineSpan::Text("hello ".into()),
                    InlineSpan::Code("world".into()),
                ],
            }]
        );
    }
}
