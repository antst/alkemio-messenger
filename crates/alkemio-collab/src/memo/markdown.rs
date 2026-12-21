// SPDX-License-Identifier: EUPL-1.2

use std::fmt::Write as _;

use alkemio_domain::{MemoFlow, MemoMarkKind, MemoNodeKind, MemoRun, MemoSegment};

pub fn export(segments: &[MemoSegment]) -> String {
    let mut rendered = Vec::new();
    for segment in segments {
        match segment {
            MemoSegment::Flow { flow: value } => rendered.push(flow(value)),
            MemoSegment::Table { cells, .. } => {
                let mut rows: Vec<Vec<String>> = Vec::new();
                for cell in cells {
                    rows.resize_with(rows.len().max(cell.row as usize + 1), Vec::new);
                    rows[cell.row as usize].push(
                        flow(&cell.flow)
                            .trim_end()
                            .replace('\n', "<br>")
                            .replace('|', "\\|"),
                    );
                }
                let columns = rows.iter().map(Vec::len).max().unwrap_or_default();
                if columns == 0 {
                    continue;
                }
                if !cells.iter().any(|cell| cell.row == 0 && cell.header) {
                    rows.insert(0, vec![String::new(); columns]);
                }
                rows.insert(1, vec!["---".into(); columns]);
                rendered.push(
                    rows.into_iter()
                        .map(|mut row| {
                            row.resize(columns, String::new());
                            format!("| {} |", row.join(" | "))
                        })
                        .collect::<Vec<_>>()
                        .join("\n"),
                );
            }
        }
    }
    let mut result = rendered.join("\n\n").trim_end().to_owned();
    if !result.is_empty() {
        result.push('\n');
    }
    result
}

fn flow(flow: &MemoFlow) -> String {
    let mut out = String::new();
    let mut previous_list = false;
    for paragraph in &flow.paragraphs {
        let list = paragraph.list.last();
        if !out.is_empty() {
            out.push('\n');
            if list.is_none() || !previous_list {
                out.push('\n');
            }
        }
        let mut prefix = "> ".repeat(paragraph.quote_depth as usize);
        if let Some(level) = list {
            prefix.push_str(&"    ".repeat(paragraph.list.len() - 1));
            if paragraph.show_marker {
                match level.kind {
                    MemoNodeKind::OrderedList => {
                        let _ = write!(
                            prefix,
                            "{}. ",
                            i64::from(level.start) + i64::from(level.index)
                        );
                    }
                    MemoNodeKind::TaskList => prefix.push_str(if level.checked == Some(true) {
                        "- [x] "
                    } else {
                        "- [ ] "
                    }),
                    _ => prefix.push_str("- "),
                }
            } else {
                prefix.push_str("    ");
            }
        }
        let mut text = match paragraph.kind {
            MemoNodeKind::CodeBlock => {
                let code = paragraph
                    .runs
                    .iter()
                    .map(|r| r.text.replace('\u{2028}', "\n"))
                    .collect::<String>();
                let fence = "`".repeat(3.max(longest_backtick_run(&code) + 1));
                let language = paragraph
                    .attributes
                    .language
                    .as_deref()
                    .unwrap_or_default()
                    .split(|c: char| c.is_whitespace() || c == '`')
                    .next()
                    .unwrap_or_default();
                format!("{fence}{language}\n{code}\n{fence}")
            }
            MemoNodeKind::Divider => "---".into(),
            _ => paragraph.runs.iter().map(render_run).collect::<String>(),
        };
        if paragraph.kind == MemoNodeKind::Heading {
            text = format!(
                "{} {text}",
                "#".repeat(paragraph.attributes.level.unwrap_or(1).clamp(1, 6) as usize)
            );
        }
        out.push_str(&prefix);
        let continuation = "> ".repeat(paragraph.quote_depth as usize)
            + &" ".repeat(
                prefix
                    .len()
                    .saturating_sub(paragraph.quote_depth as usize * 2),
            );
        out.push_str(&text.replace('\n', &format!("\n{continuation}")));
        previous_list = list.is_some();
    }
    out
}

fn render_run(run: &MemoRun) -> String {
    if run.attachment == Some(MemoNodeKind::Image) {
        return format!(
            "![{}](<{}>)",
            escape(run.attributes.alt.as_deref().unwrap_or_default()),
            destination(run.attributes.src.as_deref().unwrap_or_default())
        );
    }
    if run.attachment.is_some() {
        return match run.attachment {
            Some(MemoNodeKind::Embed) => run.attributes.src.as_ref().map_or_else(
                || "[Embedded content]".into(),
                |src| format!("[Embedded content](<{}>)", destination(src)),
            ),
            _ => "[Unsupported content]".into(),
        };
    }
    let mut text = escape(&run.text).replace('\u{2028}', "  \n");
    for mark in run.marks.iter().rev() {
        text = match mark.kind {
            MemoMarkKind::Bold => format!("**{text}**"),
            MemoMarkKind::Italic => format!("*{text}*"),
            MemoMarkKind::Strike => format!("~~{text}~~"),
            MemoMarkKind::Code => {
                let fence = "`".repeat(longest_backtick_run(&run.text) + 1);
                format!("{fence} {} {fence}", run.text)
            }
            MemoMarkKind::Underline => format!("<u>{text}</u>"),
            MemoMarkKind::Highlight => format!("=={text}=="),
            MemoMarkKind::Link => format!(
                "[{text}](<{}>)",
                destination(mark.href.as_deref().unwrap_or_default())
            ),
        };
    }
    text
}

fn destination(value: &str) -> String {
    value
        .replace(['\n', '\r'], "")
        .replace('<', "%3C")
        .replace('>', "%3E")
        .replace(' ', "%20")
}

fn escape(text: &str) -> String {
    let mut escaped = String::new();
    for ch in text.chars() {
        if "\\`*_{}[]<>#+-.!~=".contains(ch) {
            escaped.push('\\');
        }
        escaped.push(ch);
    }
    escaped
}

fn longest_backtick_run(text: &str) -> usize {
    let mut run = 0;
    let mut longest = 0;
    for ch in text.chars() {
        run = if ch == '`' { run + 1 } else { 0 };
        longest = longest.max(run);
    }
    longest
}
