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
    if let Some(html) = body.html.as_deref().filter(|s| !s.trim().is_empty()) {
        let blocks = parse_matrix_html_blocks(html);
        if has_code_markup(&blocks) {
            return blocks;
        }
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
    let mut blocks = Vec::new();
    let mut prose_lines: Vec<&str> = Vec::new();
    let mut i = 0;

    while i < lines.len() {
        if let Some((fence_char, fence_len, lang)) = parse_fence_open(lines[i]) {
            // Find matching closing fence before committing to a code block so an unclosed
            // stray ``` stays readable prose instead of swallowing the rest of a message.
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
        prose_lines.push(lines[i]);
        i += 1;
    }

    flush_prose_lines(&mut blocks, &mut prose_lines);
    blocks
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
    // Trim blank separator lines adjacent to fenced code blocks while keeping internal newlines.
    while prose_lines.first().is_some_and(|l| l.is_empty()) {
        prose_lines.remove(0);
    }
    while prose_lines.last().is_some_and(|l| l.is_empty()) {
        prose_lines.pop();
    }
    if prose_lines.is_empty() {
        return;
    }
    let joined = prose_lines.join("\n");
    prose_lines.clear();
    let spans = parse_inline_code(&joined);
    if !spans.is_empty() {
        blocks.push(RichBlock::Paragraph { spans });
    }
}

fn parse_inline_code(text: &str) -> Vec<InlineSpan> {
    let bytes = text.as_bytes();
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

            // Search for an exact matching run of `tick_count` backticks.
            let mut found = None;
            let mut j = i;
            while j < bytes.len() {
                if bytes[j] == b'`' {
                    let close_start = j;
                    while j < bytes.len() && bytes[j] == b'`' {
                        j += 1;
                    }
                    if j - close_start == tick_count {
                        found = Some((close_start, j));
                        break;
                    }
                } else {
                    j += 1;
                }
            }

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

fn parse_matrix_html_blocks(html: &str) -> Vec<RichBlock> {
    let mut blocks: Vec<RichBlock> = Vec::new();
    let mut cur_spans: Vec<InlineSpan> = Vec::new();
    let mut in_pre = false;
    let mut in_inline_code = false;
    let mut pre_lang: Option<String> = None;
    let mut pre_buf = String::new();
    let mut inline_code_buf = String::new();
    let mut skip_tag_depth: usize = 0;

    let mut rest = html;
    while !rest.is_empty() {
        if let Some(lt_pos) = rest.find('<') {
            if lt_pos > 0 && skip_tag_depth == 0 {
                let decoded = decode_html_entities(&rest[..lt_pos]);
                if in_pre {
                    pre_buf.push_str(&decoded);
                } else if in_inline_code {
                    inline_code_buf.push_str(&decoded);
                } else {
                    push_text_span(&mut cur_spans, decoded);
                }
            }

            let after_lt = &rest[lt_pos + 1..];
            let Some(gt_pos) = after_lt.find('>') else {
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
            let tag_body = raw_tag.trim_start_matches('/').trim_end_matches('/').trim();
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
    blocks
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
}
