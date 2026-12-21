// SPDX-License-Identifier: EUPL-1.2

use alkemio_domain::{MemoFlow, MemoListLevel, MemoMarkKind, MemoNodeKind, MemoRun, MemoSegment};

use super::schema::{allowed_image_source, allowed_link};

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
            if list.is_none() || !previous_list || !paragraph.show_marker {
                out.push('\n');
            }
        }
        let mut prefix = "> ".repeat(paragraph.quote_depth as usize);
        if let Some((level, ancestors)) = paragraph.list.split_last() {
            for ancestor in ancestors {
                prefix.push_str(&" ".repeat(marker(ancestor).len().max(4)));
            }
            let marker = marker(level);
            if paragraph.show_marker {
                prefix.push_str(&marker);
            } else {
                prefix.push_str(&" ".repeat(marker.len().max(4)));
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
            _ => {
                let mut line_start = true;
                paragraph
                    .runs
                    .iter()
                    .map(|run| {
                        render_run(
                            run,
                            paragraph.kind == MemoNodeKind::Heading,
                            &mut line_start,
                        )
                    })
                    .collect()
            }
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

fn marker(level: &MemoListLevel) -> String {
    match level.kind {
        MemoNodeKind::OrderedList => {
            format!("{}. ", i64::from(level.start) + i64::from(level.index))
        }
        MemoNodeKind::TaskList if level.checked == Some(true) => "- [x] ".into(),
        MemoNodeKind::TaskList => "- [ ] ".into(),
        _ => "- ".into(),
    }
}

fn render_run(run: &MemoRun, heading: bool, line_start: &mut bool) -> String {
    if let Some(attachment) = run.attachment {
        *line_start = false;
        return match attachment {
            MemoNodeKind::Image => {
                let label = escape(
                    run.attributes.alt.as_deref().unwrap_or_default(),
                    &mut false,
                );
                match run
                    .attributes
                    .src
                    .as_deref()
                    .filter(|src| allowed_image_source(src))
                {
                    Some(src) => format!("![{label}](<{}>)", destination(src)),
                    None if !label.is_empty() => label,
                    None => "[Image]".into(),
                }
            }
            MemoNodeKind::Embed => match run
                .attributes
                .src
                .as_deref()
                .filter(|src| allowed_link(src))
            {
                Some(src) => format!("[Embedded content](<{}>)", destination(src)),
                None => "[Embedded content]".into(),
            },
            _ => "[Unsupported content]".into(),
        };
    }
    let mut text =
        escape(&run.text, line_start).replace('\u{2028}', if heading { "<br>" } else { "  \n" });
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
            MemoMarkKind::Link => match mark.href.as_deref().filter(|href| allowed_link(href)) {
                Some(href) => format!("[{text}](<{}>)", destination(href)),
                None => text,
            },
        };
    }
    text
}

fn destination(value: &str) -> String {
    value
        .replace(['\n', '\r'], "")
        .replace('\\', "%5C")
        .replace('<', "%3C")
        .replace('>', "%3E")
        .replace('&', "&amp;")
        .replace(' ', "%20")
}

fn escape(text: &str, line_start: &mut bool) -> String {
    let mut escaped = String::new();
    for ch in text.chars() {
        match ch {
            ' ' if *line_start => escaped.push_str("&#32;"),
            '\t' if *line_start => escaped.push_str("&#9;"),
            '\u{2028}' => {
                escaped.push(ch);
                *line_start = true;
            }
            _ => {
                if "\\\x60*_{}[]<>()#+-.!~=&".contains(ch) {
                    escaped.push('\\');
                }
                escaped.push(ch);
                *line_start = false;
            }
        }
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

#[cfg(test)]
mod tests {
    use crate::memo::Memo;
    use yrs::{
        Any, Doc, ReadTxn, Text, Transact, Xml, XmlElementPrelim, XmlFragment, XmlTextPrelim,
    };

    #[test]
    fn markdown_keeps_list_paragraphs_and_heading_breaks_and_filters_destinations() {
        let doc = Doc::new();
        let root = doc.get_or_insert_xml_fragment("default");
        {
            let tx = &mut doc.transact_mut();
            let heading = root.push_back(tx, XmlElementPrelim::empty("heading"));
            heading.insert_attribute(tx, "level", 2);
            heading.push_back(tx, XmlTextPrelim::new("One"));
            heading.push_back(tx, XmlElementPrelim::empty("hardBreak"));
            heading.push_back(tx, XmlTextPrelim::new("Two"));
            let bullet = root.push_back(tx, XmlElementPrelim::empty("bulletList"));
            let item = bullet.push_back(tx, XmlElementPrelim::empty("listItem"));
            item.push_back(tx, XmlElementPrelim::empty("paragraph"))
                .push_back(tx, XmlTextPrelim::new("First"));
            item.push_back(tx, XmlElementPrelim::empty("paragraph"))
                .push_back(tx, XmlTextPrelim::new("Second"));
            let para = root.push_back(tx, XmlElementPrelim::empty("paragraph"));
            let text = para.push_back(tx, XmlTextPrelim::new(""));
            text.insert_with_attributes(
                tx,
                0,
                "    1) literal",
                [(
                    "link".into(),
                    Any::from_json(r#"{"href":"javascript:fixture"}"#).unwrap(),
                )]
                .into(),
            );
            let image = para.push_back(tx, XmlElementPrelim::empty("image"));
            image.insert_attribute(tx, "src", "data:image/svg+xml,fixture");
            image.insert_attribute(tx, "alt", "Image label");
        }
        let mut memo = Memo::default();
        memo.apply(
            &doc.transact()
                .encode_state_as_update_v1(&Default::default()),
        )
        .unwrap();
        let markdown = memo.markdown();
        assert!(markdown.starts_with("## One<br>Two\n\n- First\n\n    Second\n\n"));
        assert!(markdown.contains("&#32;&#32;&#32;&#32;1\\) literalImage label"));
        assert!(!markdown.contains("javascript:"));
        assert!(!markdown.contains("data:image"));
    }
}
