// SPDX-License-Identifier: EUPL-1.2

use std::borrow::Cow;
use std::collections::HashMap;
use std::sync::Arc;

use alkemio_domain::{
    DomainResult, MemoAttributes, MemoMark, MemoMarkKind, MemoNode, MemoNodeKind, MemoRun,
};
use url::Url;
use yrs::types::Attrs;
use yrs::{
    Any, Out, ReadTxn, Text, TransactionMut, Xml, XmlElementPrelim, XmlElementRef, XmlFragment,
    XmlFragmentRef, XmlOut, XmlTextPrelim, XmlTextRef,
};

use super::utf16_len;
use crate::protocol;

use MemoNodeKind::*;

pub fn normalize_code_text(text: &str) -> Cow<'_, str> {
    if text.contains(['\u{2028}', '\r']) {
        Cow::Owned(text.replace("\r\n", "\n").replace(['\u{2028}', '\r'], "\n"))
    } else {
        Cow::Borrowed(text)
    }
}

pub fn name(kind: MemoNodeKind) -> &'static str {
    match kind {
        Paragraph => "paragraph",
        Heading => "heading",
        CodeBlock => "codeBlock",
        Blockquote => "blockquote",
        BulletList => "bulletList",
        OrderedList => "orderedList",
        ListItem => "listItem",
        TaskList => "taskList",
        TaskItem => "taskItem",
        Divider => "horizontalRule",
        Table => "table",
        TableRow => "tableRow",
        TableCell => "tableCell",
        TableHeader => "tableHeader",
        Image => "image",
        HardBreak => "hardBreak",
        Embed => "iframe",
        Text => "text",
        Unsupported => "unsupported",
    }
}

pub fn kind(tag: &str) -> MemoNodeKind {
    match tag {
        "paragraph" => Paragraph,
        "heading" => Heading,
        "codeBlock" => CodeBlock,
        "blockquote" => Blockquote,
        "bulletList" => BulletList,
        "orderedList" => OrderedList,
        "listItem" => ListItem,
        "taskList" => TaskList,
        "taskItem" => TaskItem,
        "horizontalRule" => Divider,
        "table" => Table,
        "tableRow" => TableRow,
        "tableCell" => TableCell,
        "tableHeader" => TableHeader,
        "image" => Image,
        "hardBreak" => HardBreak,
        "iframe" => Embed,
        _ => Unsupported,
    }
}

const MARKS: [(MemoMarkKind, &str); 7] = [
    (MemoMarkKind::Link, "link"),
    (MemoMarkKind::Bold, "bold"),
    (MemoMarkKind::Italic, "italic"),
    (MemoMarkKind::Strike, "strike"),
    (MemoMarkKind::Underline, "underline"),
    (MemoMarkKind::Code, "code"),
    (MemoMarkKind::Highlight, "highlight"),
];

pub fn mark_attrs(mark: &MemoMark, enabled: bool) -> DomainResult<(Arc<str>, Any)> {
    let name = MARKS.iter().find(|(kind, _)| *kind == mark.kind).unwrap().1;
    let mut attrs = HashMap::new();
    if enabled && mark.kind == MemoMarkKind::Link {
        let href = mark
            .href
            .as_deref()
            .ok_or_else(|| protocol("link requires an address"))?;
        if !allowed_link(href) {
            return Err(protocol("unsupported memo link address or scheme"));
        }
        attrs.extend([
            ("href".into(), Any::from(href)),
            ("target".into(), Any::from("_blank")),
            ("rel".into(), Any::from("noopener noreferrer nofollow")),
            ("class".into(), Any::Null),
        ]);
    } else if mark.kind != MemoMarkKind::Link && mark.href.is_some() {
        return Err(protocol("mark does not accept a link address"));
    }
    Ok((
        name.into(),
        if enabled {
            Any::Map(Arc::new(attrs))
        } else {
            Any::Null
        },
    ))
}

pub fn allowed_link(value: &str) -> bool {
    !value.contains(['\\', '\r', '\n', '\t'])
        && Url::parse(value).is_ok_and(|url| {
            matches!(
                url.scheme(),
                "http"
                    | "https"
                    | "ftp"
                    | "ftps"
                    | "mailto"
                    | "tel"
                    | "callto"
                    | "sms"
                    | "cid"
                    | "xmpp"
            )
        })
}

pub fn allowed_image_source(value: &str) -> bool {
    !value.contains(['\\', '\r', '\n'])
        && (value.starts_with("/api/files/")
            || Url::parse(value).is_ok_and(|url| matches!(url.scheme(), "http" | "https")))
}

pub fn read_marks(attrs: Option<&Attrs>) -> Vec<MemoMark> {
    let Some(attrs) = attrs else {
        return Vec::new();
    };
    MARKS
        .iter()
        .filter_map(|(kind, name)| {
            let Any::Map(map) = attrs.get(*name)? else {
                return None;
            };
            let href = if *kind == MemoMarkKind::Link {
                match map.get("href")? {
                    Any::String(value) => Some(value.to_string()),
                    _ => return None,
                }
            } else {
                None
            };
            Some(MemoMark { kind: *kind, href })
        })
        .collect()
}

pub fn read_attrs(node: &XmlElementRef, tx: &impl ReadTxn) -> MemoAttributes {
    let attr = |key| match node.get_attribute(tx, key) {
        Some(Out::Any(value)) => Some(value),
        _ => None,
    };
    let string = |key| match attr(key)? {
        Any::String(value) => Some(value.to_string()),
        _ => None,
    };
    let number = |key| attr(key).and_then(|v| i32::try_from(v).ok());
    let positive = |key| number(key).and_then(|n| u32::try_from(n).ok());
    MemoAttributes {
        level: positive("level"),
        start: number("start"),
        checked: attr("checked").and_then(|v| bool::try_from(v).ok()),
        language: string("language"),
        src: string("src"),
        alt: string("alt"),
        title: string("title"),
        width: positive("width"),
        height: positive("height"),
        colspan: positive("colspan"),
        rowspan: positive("rowspan"),
        colwidth: match attr("colwidth") {
            Some(Any::Array(values)) => values
                .iter()
                .filter_map(|v| u32::try_from(v.clone()).ok())
                .collect(),
            _ => Vec::new(),
        },
    }
}

pub fn text_runs(xml: &XmlTextRef, tx: &impl ReadTxn) -> Vec<MemoRun> {
    xml.diff(tx, yrs::types::text::YChange::identity)
        .into_iter()
        .map(|diff| {
            let (text, attachment) = match diff.insert {
                Out::Any(Any::String(value)) => (value.to_string(), None),
                _ => ("\u{fffc}".into(), Some(Unsupported)),
            };
            MemoRun {
                text,
                attachment,
                marks: read_marks(diff.attributes.as_deref()),
                attributes: MemoAttributes::default(),
            }
        })
        .collect()
}

pub fn text_value(xml: &XmlTextRef, tx: &impl ReadTxn) -> DomainResult<String> {
    let runs = text_runs(xml, tx);
    if runs.iter().any(|run| run.attachment.is_some()) {
        return Err(protocol("memo contains an unsupported embedded text value"));
    }
    Ok(runs.into_iter().map(|run| run.text).collect())
}

/// Content expressions from the deployed TipTap 3.11 extensions.
pub fn validate_children(
    parent: Option<MemoNodeKind>,
    children: &[MemoNodeKind],
) -> DomainResult<()> {
    let all = |allowed: &[MemoNodeKind]| children.iter().all(|kind| allowed.contains(kind));
    let blocks = |kind: &MemoNodeKind| {
        matches!(
            kind,
            Paragraph
                | Heading
                | CodeBlock
                | Blockquote
                | BulletList
                | OrderedList
                | TaskList
                | Divider
                | Table
                | Embed
                | Unsupported
        )
    };
    let valid = match parent {
        None | Some(Blockquote | TableCell | TableHeader) => {
            !children.is_empty() && children.iter().all(blocks)
        }
        Some(ListItem) => children.first() == Some(&Paragraph) && children.iter().all(blocks),
        Some(Paragraph | Heading) => {
            all(&[Text, Image, HardBreak, Unsupported])
                && !children.windows(2).any(|pair| pair == [Text, Text])
        }
        Some(CodeBlock) => children.is_empty() || children == [Text],
        Some(BulletList | OrderedList) => !children.is_empty() && all(&[ListItem]),
        Some(Table) => !children.is_empty() && all(&[TableRow]),
        Some(TableRow) => !children.is_empty() && all(&[TableCell, TableHeader]),
        Some(Text | Divider | Image | HardBreak) => children.is_empty(),
        Some(TaskList | TaskItem | Embed | Unsupported) => false,
    };
    if valid {
        Ok(())
    } else {
        Err(protocol("edit would create invalid memo block content"))
    }
}

/// The command format is already a flat preorder stream. Validate it without
/// building a recursive tree, including when a malformed paste is discarded.
pub fn validate_nodes(nodes: &mut [MemoNode]) -> DomainResult<Vec<MemoNodeKind>> {
    let mut ancestors: Vec<usize> = Vec::new();
    let mut children = vec![Vec::new(); nodes.len()];
    let mut root_kinds = Vec::new();
    for index in 0..nodes.len() {
        let depth = nodes[index].depth as usize;
        ancestors.truncate(depth);
        if ancestors.len() != depth {
            return Err(protocol("invalid memo node depth"));
        }
        if let Some(&parent) = ancestors.last() {
            children[parent].push(index);
            if nodes[parent].kind == CodeBlock {
                for run in &mut nodes[index].runs {
                    run.text = normalize_code_text(&run.text).into_owned();
                }
            }
        } else {
            root_kinds.push(nodes[index].kind);
        }
        ancestors.push(index);
    }
    for (node, children) in nodes.iter().zip(children) {
        validate_node(node, &children, nodes)?;
    }
    Ok(root_kinds)
}

fn validate_node(node: &MemoNode, children: &[usize], nodes: &[MemoNode]) -> DomainResult<()> {
    if matches!(node.kind, Unsupported | Embed | TaskList | TaskItem) {
        return Err(protocol(
            "the shared memo schema does not support creating this node",
        ));
    }
    let kinds: Vec<_> = children.iter().map(|&child| nodes[child].kind).collect();
    validate_children(Some(node.kind), &kinds)?;
    let child_runs = || children.iter().flat_map(|&child| &nodes[child].runs);
    if node.kind == Text {
        if node.runs.is_empty()
            || node.runs.iter().any(|run| {
                run.attachment.is_some()
                    || run.text.is_empty()
                    || run.attributes != MemoAttributes::default()
            })
        {
            return Err(protocol("memo text requires nonempty text runs"));
        }
        for run in &node.runs {
            if run.marks.len() > 1 && run.marks.iter().any(|mark| mark.kind == MemoMarkKind::Code) {
                return Err(protocol("memo inline code excludes other marks"));
            }
            let mut used = Vec::new();
            for mark in &run.marks {
                if used.contains(&mark.kind) {
                    return Err(protocol("duplicate memo mark"));
                }
                mark_attrs(mark, true)?;
                used.push(mark.kind);
            }
        }
    } else if !node.runs.is_empty() {
        return Err(protocol("only text nodes carry text runs"));
    }
    if node.kind == CodeBlock && child_runs().any(|run| !run.marks.is_empty()) {
        return Err(protocol("memo code blocks cannot contain formatting"));
    }
    if node.kind != CodeBlock
        && child_runs().any(|run| run.text.contains(['\n', '\r', '\u{2028}', '\u{fffc}']))
    {
        return Err(protocol(
            "memo line breaks and attachments require inline nodes",
        ));
    }
    let a = &node.attributes;
    if node.kind == Heading && !matches!(a.level, Some(1..=6)) {
        return Err(protocol("memo heading level must be 1 through 6"));
    }
    if node.kind == Image {
        let Some(src) = a.src.as_deref() else {
            return Err(protocol("memo image requires a source"));
        };
        // server-go's memo image contract allows bounded file references and HTTP(S) sources.
        if src.len() > 2048 || !allowed_image_source(src) {
            return Err(protocol("invalid memo image source"));
        }
    }
    if matches!(node.kind, TableCell | TableHeader)
        && (a.colspan == Some(0)
            || a.rowspan == Some(0)
            || !a.colwidth.is_empty()
                && (a.colwidth.contains(&0) || a.colwidth.len() != a.colspan.unwrap_or(1) as usize))
    {
        return Err(protocol("invalid table cell spans"));
    }
    Ok(())
}

/// Yrs 0.26 XML insertion at zero leaves both origins unset, so peers can
/// order the new node after the existing root content by client ID. Use the
/// same branch's indexed sequence to capture the right origin explicitly.
pub fn insert_xml<V: yrs::types::xml::XmlPrelim>(
    parent: &impl XmlFragment,
    tx: &mut TransactionMut<'_>,
    index: u32,
    value: V,
) -> V::Return {
    use yrs::Array;
    let fragment = yrs::XmlFragmentRef::from(yrs::branch::BranchPtr::from(parent.as_ref()));
    let sequence: &yrs::ArrayRef = fragment.as_ref();
    sequence.insert(tx, index, value)
}

pub fn insert_nodes(
    parent: &XmlFragmentRef,
    tx: &mut TransactionMut<'_>,
    mut index: u32,
    nodes: &[MemoNode],
) {
    let mut ancestors: Vec<XmlFragmentRef> = Vec::new();
    for node in nodes {
        ancestors.truncate(node.depth as usize);
        let (parent, at) = if let Some(parent) = ancestors.last() {
            (parent, parent.len(tx))
        } else {
            let at = index;
            index += 1;
            (parent, at)
        };
        if let Some(element) = insert_node(parent, tx, at, node) {
            ancestors.push(XmlFragmentRef::from(XmlOut::Element(element).as_ptr()));
        }
    }
}

/// Empty descendant elements before removing their parents. This keeps local
/// XML deletion in one transaction without recursively deleting XML children.
pub fn remove_nodes(parent: &XmlFragmentRef, tx: &mut TransactionMut<'_>, index: u32, count: u32) {
    let fragment = |node| match node {
        XmlOut::Element(el) => Some(XmlFragmentRef::from(XmlOut::Element(el).as_ptr())),
        XmlOut::Fragment(fragment) => Some(fragment),
        _ => None,
    };
    let mut descendants: Vec<_> = parent
        .children(tx)
        .skip(index as usize)
        .take(count as usize)
        .filter_map(fragment)
        .collect();
    let mut next = 0;
    while next < descendants.len() {
        let children = descendants[next].children(tx);
        descendants.extend(children.filter_map(fragment));
        next += 1;
    }
    for node in descendants.into_iter().rev() {
        node.remove_range(tx, 0, node.len(tx));
    }
    parent.remove_range(tx, index, count);
}

fn insert_node(
    parent: &impl XmlFragment,
    tx: &mut TransactionMut<'_>,
    index: u32,
    node: &MemoNode,
) -> Option<XmlElementRef> {
    if node.kind == Text {
        let text = insert_xml(parent, tx, index, XmlTextPrelim::new(""));
        let mut offset = 0;
        for run in &node.runs {
            let attrs = run
                .marks
                .iter()
                .map(|mark| mark_attrs(mark, true).expect("validated marks"))
                .collect();
            text.insert_with_attributes(tx, offset, &run.text, attrs);
            offset += utf16_len(&run.text);
        }
        return None;
    }
    let el = insert_xml(parent, tx, index, XmlElementPrelim::empty(name(node.kind)));
    let a = &node.attributes;
    let attrs: Vec<(&str, Any)> = match node.kind {
        Heading => vec![("level", Any::Number(f64::from(a.level.unwrap())))],
        OrderedList => vec![("start", Any::Number(f64::from(a.start.unwrap_or(1))))],
        CodeBlock => a
            .language
            .iter()
            .map(|s| ("language", Any::from(s.as_str())))
            .collect(),
        TableCell | TableHeader => {
            let mut pairs = vec![
                ("colspan", Any::Number(f64::from(a.colspan.unwrap_or(1)))),
                ("rowspan", Any::Number(f64::from(a.rowspan.unwrap_or(1)))),
            ];
            if !a.colwidth.is_empty() {
                pairs.push((
                    "colwidth",
                    Any::Array(
                        a.colwidth
                            .iter()
                            .copied()
                            .map(f64::from)
                            .map(Any::Number)
                            .collect(),
                    ),
                ));
            }
            pairs
        }
        Image => {
            let mut pairs = vec![("src", Any::from(a.src.as_deref().unwrap()))];
            pairs.extend(
                [("alt", &a.alt), ("title", &a.title)]
                    .into_iter()
                    .filter_map(|(key, value)| Some((key, Any::from(value.as_deref()?)))),
            );
            pairs.extend(
                [("width", a.width), ("height", a.height)]
                    .into_iter()
                    .filter_map(|(key, value)| Some((key, Any::Number(f64::from(value?))))),
            );
            pairs
        }
        _ => Vec::new(),
    };
    for (key, value) in attrs {
        el.insert_attribute(tx, key, value);
    }
    Some(el)
}
