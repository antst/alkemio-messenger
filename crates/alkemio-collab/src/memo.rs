// SPDX-License-Identifier: EUPL-1.2

mod flow;
mod markdown;
mod schema;

use std::borrow::Cow;
use std::sync::{
    Arc,
    atomic::{AtomicU64, Ordering},
};

use alkemio_domain::{
    DomainResult, MemoChanges, MemoCommand, MemoMark, MemoMarkKind, MemoNodeKind, MemoPoint,
    MemoSelection, MemoSnapshot,
};
use yrs::types::{Attrs, text::YChange};
use yrs::{
    Any, Assoc, Doc, IndexedSequence, Out, ReadTxn, StickyIndex, Subscription, Text, Transact,
    UndoManager, Update, Xml, XmlElementPrelim, XmlElementRef, XmlFragment, XmlFragmentRef, XmlOut,
    XmlTextPrelim, XmlTextRef,
};

use yrs::updates::decoder::Decode;

use crate::{LOCAL, REMOTE, full_update, new_doc, protocol};

use MemoNodeKind::{CodeBlock, Heading, Paragraph, Text as TextNode};

pub struct Memo {
    pub(crate) doc: Doc,
    root: XmlFragmentRef,
    history: UndoManager,
    revision: Arc<AtomicU64>,
    _content_changes: Subscription,
}

impl Default for Memo {
    fn default() -> Self {
        Self::new(new_doc())
    }
}

impl Memo {
    fn new(doc: Doc) -> Self {
        let root = doc.get_or_insert_xml_fragment("default");
        let mut history = UndoManager::new(&doc, &root);
        history.include_origin(LOCAL);
        let revision = Arc::new(AtomicU64::new(0));
        let content_changes = {
            let revision = revision.clone();
            let root = XmlOut::Fragment(root.clone()).as_ptr();
            doc.observe_after_transaction(move |tx| {
                if tx.changed_parent_types().contains(&root) {
                    revision.fetch_add(1, Ordering::Relaxed);
                }
            })
            .expect("a new memo has no open transaction")
        };
        Self {
            doc,
            root,
            history,
            revision,
            _content_changes: content_changes,
        }
    }

    pub fn apply(&mut self, bytes: &[u8]) -> DomainResult<()> {
        self.apply_remote(bytes).map(|_| ())
    }

    /// Reports integrated changes in any Yjs root for snapshot persistence.
    pub(crate) fn apply_remote(&self, bytes: &[u8]) -> DomainResult<bool> {
        let update = Update::decode_v1(bytes).map_err(protocol)?;
        let mut tx = self.doc.transact_mut_with(REMOTE);
        tx.apply_update(update).map_err(protocol)?;
        tx.commit();
        Ok(tx.before_state() != tx.after_state() || !tx.delete_set().is_empty())
    }

    pub fn encode(&self) -> Vec<u8> {
        full_update(&self.doc)
    }

    pub(crate) fn revision(&self) -> u64 {
        self.revision.load(Ordering::Relaxed)
    }

    #[cfg(feature = "net")]
    pub(crate) fn advance_revision(&mut self, previous: u64) {
        self.revision.store(previous + 1, Ordering::Relaxed);
    }

    pub fn snapshot(&self) -> MemoSnapshot {
        MemoSnapshot {
            revision: self.revision(),
            segments: flow::project(&self.root, &self.doc.transact()),
            collaborators: Vec::new(),
            can_undo: self.history.can_undo(),
            can_redo: self.history.can_redo(),
        }
    }

    pub fn changes(&self, previous: &MemoSnapshot) -> MemoChanges {
        diff(previous, self.snapshot())
    }

    pub fn markdown(&self) -> String {
        markdown::export(&self.snapshot().segments)
    }

    pub(crate) fn require_revision(&self, revision: u64) -> DomainResult<()> {
        if self.revision() == revision {
            Ok(())
        } else {
            Err(alkemio_domain::DomainError::Unavailable(
                "memo revision changed, pull current document".into(),
            ))
        }
    }

    pub fn command(&mut self, base_revision: u64, command: MemoCommand) -> DomainResult<()> {
        self.require_revision(base_revision)?;
        match command {
            MemoCommand::Undo => {
                if !self.history.undo_blocking() {
                    return Ok(());
                }
            }
            MemoCommand::Redo => {
                if !self.history.redo_blocking() {
                    return Ok(());
                }
            }
            MemoCommand::Splice {
                parent,
                index,
                delete,
                nodes,
            } => {
                let parent_depth = parent.len();
                let nodes = schema::parse_nodes(nodes, parent_depth)?;
                self.history.reset();
                let mut tx = self.doc.transact_mut_with(LOCAL);
                let element = if parent.is_empty() {
                    None
                } else {
                    Some(
                        self.element(&tx, &parent)
                            .ok_or_else(|| protocol("invalid memo parent path"))?,
                    )
                };
                let parent = element.as_ref().map_or_else(
                    || self.root.clone(),
                    |element| XmlFragmentRef::from(XmlOut::Element(element.clone()).as_ptr()),
                );
                let end = index
                    .checked_add(delete)
                    .filter(|end| *end <= parent.len(&tx))
                    .ok_or_else(|| protocol("invalid memo splice range"))?;
                let mut kinds: Vec<_> = parent
                    .children(&tx)
                    .map(|child| match child {
                        XmlOut::Element(node) => schema::kind(node.tag()),
                        XmlOut::Text(_) => TextNode,
                        _ => MemoNodeKind::Unsupported,
                    })
                    .collect();
                kinds.splice(index as usize..end as usize, nodes.iter().map(|n| n.kind));
                let at_root = element.is_none();
                let trailing = at_root && kinds.last() != Some(&Paragraph);
                if trailing {
                    kinds.push(Paragraph);
                }
                schema::validate_children(
                    element.as_ref().map(|el| schema::kind(el.tag())),
                    &kinds,
                )?;
                for child in parent
                    .children(&tx)
                    .skip(index as usize)
                    .take(delete as usize)
                {
                    schema::check_subtree_depth(child, &tx, parent_depth + 1)?;
                }
                parent.remove_range(&mut tx, index, delete);
                for (i, node) in nodes.iter().enumerate() {
                    schema::insert(&parent, &mut tx, index + i as u32, node);
                }
                if trailing {
                    let len = parent.len(&tx);
                    schema::insert(&parent, &mut tx, len, &schema::Node::paragraph());
                }
            }
            MemoCommand::Replace { range, text } => self.replace(range, &text)?,
            MemoCommand::Format {
                range,
                mark,
                enabled,
            } => self.format(range, &mark, enabled)?,
            MemoCommand::Split { point } => self.split(&point)?,
        }
        Ok(())
    }

    fn element(&self, tx: &impl ReadTxn, path: &[u32]) -> Option<XmlElementRef> {
        let (&first, rest) = path.split_first()?;
        let mut node = self.root.get(tx, first)?.into_xml_element()?;
        for &index in rest {
            node = node.get(tx, index)?.into_xml_element()?;
        }
        Some(node)
    }

    fn location(&self, tx: &impl ReadTxn, range: &MemoSelection) -> DomainResult<Location> {
        let start = range.anchor.offset.min(range.head.offset);
        let end = range.anchor.offset.max(range.head.offset);
        let invalid = || protocol("memo edit range must be within one editable paragraph");
        if range.anchor.segment != range.head.segment || range.anchor.cell != range.head.cell {
            return Err(invalid());
        }
        if self.root.len(tx) == 0
            && range.anchor.segment == 0
            && range.anchor.cell.is_none()
            && end == 0
        {
            return Ok(Location {
                element: None,
                path: Vec::new(),
                kind: Paragraph,
                start: 0,
                end: 0,
            });
        }
        let segments = flow::project(&self.root, tx);
        let para = flow::paragraph(&segments, &range.anchor).ok_or_else(invalid)?;
        if !matches!(para.kind, Paragraph | Heading | CodeBlock)
            || start < para.start
            || end > para.end
        {
            return Err(invalid());
        }
        let element = self.element(tx, &para.path).ok_or_else(invalid)?;
        Ok(Location {
            element: Some(element),
            path: para.path.clone(),
            kind: para.kind,
            start: start - para.start,
            end: end - para.start,
        })
    }

    fn replace(&self, range: MemoSelection, text: &str) -> DomainResult<()> {
        let mut tx = self.doc.transact_mut_with(LOCAL);
        let at = self.location(&tx, &range)?;
        let text = if at.kind == CodeBlock {
            schema::normalize_code_text(text)
        } else {
            Cow::Borrowed(text)
        };
        let text = text.as_ref();
        if text.contains(['\r', '\u{fffc}'])
            || at.kind != CodeBlock && text.contains(['\n', '\u{2028}'])
        {
            return Err(protocol("memo line breaks require a structural edit"));
        }
        if at.start == at.end && text.is_empty() {
            return Ok(());
        }
        let el = at.element.unwrap_or_else(|| {
            schema::insert_xml(&self.root, &mut tx, 0, XmlElementPrelim::empty("paragraph"))
        });
        let spans = spans(&el, &tx);
        if let Some(span) = spans
            .iter()
            .find(|s| s.text.is_some() && s.start <= at.start && at.end <= s.end)
        {
            let target = span.text.as_ref().unwrap();
            let start = at.start - span.start;
            let end = at.end - span.start;
            let original = schema::text_value(target, &tx)?;
            byte_offset(&original, start)?;
            byte_offset(&original, end)?;
            if start == 0 && end == utf16_len(&original) && text.is_empty() {
                el.remove(&mut tx, span.index);
            } else {
                // Inherit exactly the format at the leading edge before deleting the selection.
                let mut offset = 0;
                let attrs = target
                    .diff(&tx, YChange::identity)
                    .into_iter()
                    .find_map(|d| {
                        let len = match d.insert {
                            Out::Any(Any::String(s)) => utf16_len(&s),
                            _ => 1,
                        };
                        offset += len;
                        (start <= offset).then_some(d.attributes.unwrap_or_default())
                    })
                    .unwrap_or_default();
                if end > start {
                    target.remove_range(&mut tx, start, end - start);
                }
                if !text.is_empty() {
                    target.insert_with_attributes(&mut tx, start, text, *attrs);
                }
            }
            return Ok(());
        }
        if at.start == at.end {
            let index = spans
                .iter()
                .find(|span| span.start == at.start)
                .map_or(el.len(&tx), |span| span.index);
            schema::insert_xml(&el, &mut tx, index, XmlTextPrelim::new(text));
            return Ok(());
        }
        replace_inline(&mut tx, &el, &spans, at.start, at.end, text)
    }

    fn format(&mut self, range: MemoSelection, mark: &MemoMark, enabled: bool) -> DomainResult<()> {
        let attrs = schema::mark_attrs(mark, enabled)?;
        self.history.reset();
        let mut tx = self.doc.transact_mut_with(LOCAL);
        let at = self.location(&tx, &range)?;
        if at.start == at.end {
            return Ok(());
        }
        if at.kind == CodeBlock {
            return Err(protocol("memo code blocks cannot contain formatting"));
        }
        let Some(el) = at.element else { return Ok(()) };
        let mut changes = Vec::new();
        for span in spans(&el, &tx) {
            let start = at.start.max(span.start);
            let end = at.end.min(span.end);
            if start >= end {
                continue;
            }
            if let Some(text) = span.text {
                let start = start - span.start;
                let end = end - span.start;
                let original = schema::text_value(&text, &tx)?;
                byte_offset(&original, start)?;
                byte_offset(&original, end)?;
                let mut offset = 0;
                for change in text.diff(&tx, YChange::identity) {
                    let Out::Any(Any::String(value)) = change.insert else {
                        return Err(protocol("memo contains an unsupported embedded text value"));
                    };
                    let run_start = offset;
                    offset += utf16_len(&value);
                    let from = start.max(run_start);
                    let to = end.min(offset);
                    if from >= to {
                        continue;
                    }
                    let existing = change.attributes.as_deref();
                    let code = existing
                        .and_then(|m| m.get("code"))
                        .is_some_and(|v| matches!(v, Any::Map(_)));
                    if enabled && mark.kind != MemoMarkKind::Code && code {
                        continue;
                    }
                    let mut formats = Attrs::from([attrs.clone()]);
                    if enabled
                        && mark.kind == MemoMarkKind::Code
                        && let Some(existing) = existing
                    {
                        formats.extend(
                            existing
                                .keys()
                                .filter(|key| key.as_ref() != "code")
                                .map(|key| (key.clone(), Any::Null)),
                        );
                    }
                    if existing.and_then(|m| m.get(&attrs.0)).unwrap_or(&Any::Null) == &attrs.1
                        && formats.len() == 1
                    {
                        continue;
                    }
                    changes.push((text.clone(), from, to - from, formats));
                }
            }
        }
        for (text, start, len, formats) in changes {
            text.format(&mut tx, start, len, formats);
        }
        Ok(())
    }

    fn split(&mut self, point: &MemoPoint) -> DomainResult<()> {
        self.history.reset();
        let mut tx = self.doc.transact_mut_with(LOCAL);
        let range = MemoSelection {
            anchor: point.clone(),
            head: point.clone(),
        };
        let at = self.location(&tx, &range)?;
        let Some(el) = at.element else {
            schema::insert_xml(&self.root, &mut tx, 0, XmlElementPrelim::empty("paragraph"));
            schema::insert_xml(&self.root, &mut tx, 1, XmlElementPrelim::empty("paragraph"));
            return Ok(());
        };
        if at.kind == CodeBlock {
            drop(tx);
            return self.replace(range, "\n");
        }
        let (&index, parent_path) = at.path.split_last().unwrap();
        let parent_node = el.parent().ok_or_else(|| protocol("no memo parent"))?;
        let parent = XmlFragmentRef::from(parent_node.as_ptr());
        let next = spans(&el, &tx);
        if at.kind == Heading && at.start == 0 && next.last().is_some_and(|span| span.end > 0) {
            // Keep the original heading and its Yjs anchors at the start of the right block.
            schema::insert_xml(
                &parent,
                &mut tx,
                index,
                XmlElementPrelim::empty("paragraph"),
            );
            return Ok(());
        }
        let first = next.iter().find(|span| at.start < span.end);
        let mut suffix = Vec::new();
        if let Some(first) = first {
            for span in &next[first.index as usize..] {
                if let Some(text) = &span.text {
                    let runs = text_suffix(text, &tx, at.start.saturating_sub(span.start))?;
                    append_inline_text(&mut suffix, runs);
                } else {
                    let atom = supported_atom(&el, &tx, span.index)?;
                    let attrs = atom
                        .attributes(&tx)
                        .map(|(key, value)| match value {
                            Out::Any(value) => Ok((key.to_owned(), value)),
                            _ => Err(protocol("unsupported memo attachment attributes")),
                        })
                        .collect::<DomainResult<_>>()?;
                    suffix.push(Inline::Atom(atom.tag().clone(), attrs));
                }
            }
        }

        // Enter at the end of a list item's final paragraph makes a new list
        // item. Nested content before the split stays anchored to its original item.
        let heading_tail = at.kind == Heading && first.is_some();
        let heading_attrs = if heading_tail {
            el.attributes(&tx)
                .filter_map(|(key, value)| match value {
                    Out::Any(value) => Some((key.to_owned(), value)),
                    _ => None,
                })
                .collect::<Vec<_>>()
        } else {
            Vec::new()
        };
        let after = if at.kind == Paragraph
            && index + 1 == parent.len(&tx)
            && matches!(&parent_node, XmlOut::Element(el) if schema::kind(el.tag()) == MemoNodeKind::ListItem)
            && let Some((&item_index, list_path)) = parent_path.split_last()
            && let Some(list) = self.element(&tx, list_path)
            && matches!(
                schema::kind(list.tag()),
                MemoNodeKind::BulletList | MemoNodeKind::OrderedList
            ) {
            let item = schema::insert_xml(
                &list,
                &mut tx,
                item_index + 1,
                XmlElementPrelim::empty("listItem"),
            );
            schema::insert_xml(&item, &mut tx, 0, XmlElementPrelim::empty("paragraph"))
        } else {
            let tag = if heading_tail { "heading" } else { "paragraph" };
            schema::insert_xml(&parent, &mut tx, index + 1, XmlElementPrelim::empty(tag))
        };
        for (key, value) in heading_attrs {
            after.insert_attribute(&mut tx, key, value);
        }
        for (i, child) in suffix.into_iter().enumerate() {
            match child {
                Inline::Text(runs) => {
                    let text =
                        schema::insert_xml(&after, &mut tx, i as u32, XmlTextPrelim::new(""));
                    insert_runs(&text, &mut tx, 0, runs);
                }
                Inline::Atom(tag, attrs) => {
                    let atom =
                        schema::insert_xml(&after, &mut tx, i as u32, XmlElementPrelim::empty(tag));
                    for (key, value) in attrs {
                        atom.insert_attribute(&mut tx, key, value);
                    }
                }
            }
        }
        if let Some(first) = first {
            let keep = at.start > first.start;
            if keep && let Some(text) = &first.text {
                text.remove_range(&mut tx, at.start - first.start, first.end - at.start);
            }
            let cut = first.index + u32::from(keep);
            let len = el.len(&tx);
            el.remove_range(&mut tx, cut, len - cut);
        }
        Ok(())
    }

    #[cfg(feature = "net")]
    pub(crate) fn selection_boundary(&mut self) {
        self.history.reset();
    }

    pub fn relative_position(&self, point: &MemoPoint) -> Option<StickyIndex> {
        let tx = self.doc.transact();
        let segments = flow::project(&self.root, &tx);
        let p = flow::paragraph(&segments, point)?;
        let el = self.element(&tx, &p.path)?;
        let index = point.offset - p.start;
        let spans = spans(&el, &tx);
        for span in &spans {
            if let Some(text) = &span.text
                && (span.start..=span.end).contains(&index)
            {
                return text
                    .sticky_index(&tx, index - span.start, Assoc::After)
                    .or_else(|| Some(StickyIndex::from_type(&tx, text, Assoc::After)));
            }
        }
        let child = spans
            .iter()
            .find(|span| span.start == index)
            .map_or(el.len(&tx), |span| span.index);
        el.sticky_index(&tx, child, Assoc::After)
            .or_else(|| Some(StickyIndex::from_type(&tx, &el, Assoc::After)))
    }

    pub fn resolve_position(&self, relative: &StickyIndex) -> Option<MemoPoint> {
        let tx = self.doc.transact();
        let target = relative.get_offset(&tx)?;
        let segments = flow::project(&self.root, &tx);
        for (segment, value) in segments.iter().enumerate() {
            for (cell, paragraph) in flow::paragraphs(value) {
                let Some(el) = self.element(&tx, &paragraph.path) else {
                    continue;
                };
                let spans = spans(&el, &tx);
                let offset = if target.branch == XmlOut::Element(el).as_ptr() {
                    spans
                        .get(target.index as usize)
                        .map_or(paragraph.end - paragraph.start, |span| span.start)
                } else if let Some(span) = spans.iter().find(|span| {
                    span.text
                        .as_ref()
                        .is_some_and(|text| XmlOut::Text(text.clone()).as_ptr() == target.branch)
                }) {
                    span.start + target.index.min(span.end - span.start)
                } else {
                    continue;
                };
                return Some(MemoPoint {
                    segment: segment as u32,
                    cell,
                    offset: paragraph.start + offset,
                });
            }
        }
        if target.branch == XmlOut::Fragment(self.root.clone()).as_ptr() {
            let (cell, p) = if target.index == 0 {
                flow::paragraphs(segments.first()?).next()?
            } else {
                flow::paragraphs(segments.last()?).last()?
            };
            let at_start = target.index == 0;
            return Some(MemoPoint {
                segment: if at_start {
                    0
                } else {
                    segments.len() as u32 - 1
                },
                cell,
                offset: if at_start { p.start } else { p.end },
            });
        }
        None
    }
}

pub use flow::diff;

struct Location {
    element: Option<XmlElementRef>,
    path: Vec<u32>,
    kind: MemoNodeKind,
    start: u32,
    end: u32,
}

struct Span {
    start: u32,
    end: u32,
    index: u32,
    text: Option<XmlTextRef>,
}

fn spans(node: &XmlElementRef, tx: &impl ReadTxn) -> Vec<Span> {
    let mut start = 0;
    node.children(tx)
        .enumerate()
        .map(|(index, child)| {
            let text = child.into_xml_text();
            let len = text.as_ref().map_or(1, |t| t.len(tx));
            let span = Span {
                start,
                end: start + len,
                index: index as u32,
                text,
            };
            start += len;
            span
        })
        .collect()
}

enum Inline {
    Text(Vec<(String, Attrs)>),
    Atom(std::sync::Arc<str>, Vec<(String, Any)>),
}

fn append_inline_text(suffix: &mut Vec<Inline>, mut text: Vec<(String, Attrs)>) {
    if text.is_empty() {
        return;
    }
    if let Some(Inline::Text(previous)) = suffix.last_mut() {
        previous.append(&mut text);
    } else {
        suffix.push(Inline::Text(text));
    }
}

fn supported_atom(
    el: &XmlElementRef,
    tx: &impl ReadTxn,
    index: u32,
) -> DomainResult<XmlElementRef> {
    el.get(tx, index)
        .and_then(XmlOut::into_xml_element)
        .filter(|atom| {
            matches!(
                schema::kind(atom.tag()),
                MemoNodeKind::Image | MemoNodeKind::HardBreak
            ) && atom.len(tx) == 0
        })
        .ok_or_else(|| protocol("the selection contains an unsupported memo attachment"))
}

fn text_suffix(
    text: &XmlTextRef,
    tx: &impl ReadTxn,
    start: u32,
) -> DomainResult<Vec<(String, Attrs)>> {
    let mut offset = 0;
    let mut suffix = Vec::new();
    for run in text.diff(tx, YChange::identity) {
        let Out::Any(Any::String(value)) = run.insert else {
            return Err(protocol(
                "the selection contains an unsupported memo text value",
            ));
        };
        let len = utf16_len(&value);
        if offset + len > start {
            let byte = byte_offset(&value, start.saturating_sub(offset))?;
            suffix.push((
                value[byte..].to_owned(),
                *run.attributes.unwrap_or_default(),
            ));
        }
        offset += len;
    }
    Ok(suffix)
}

fn insert_runs(
    text: &XmlTextRef,
    tx: &mut yrs::TransactionMut<'_>,
    mut offset: u32,
    runs: Vec<(String, Attrs)>,
) {
    for (value, attrs) in runs {
        text.insert_with_attributes(tx, offset, &value, attrs);
        offset += utf16_len(&value);
    }
}

fn replace_inline(
    tx: &mut yrs::TransactionMut<'_>,
    el: &XmlElementRef,
    spans: &[Span],
    start: u32,
    end: u32,
    replacement: &str,
) -> DomainResult<()> {
    for span in spans
        .iter()
        .filter(|span| span.text.is_none() && span.start < end && start < span.end)
    {
        supported_atom(el, tx, span.index)?;
    }
    let left = spans
        .iter()
        .find(|span| span.text.is_some() && (span.start..=span.end).contains(&start));
    let right = spans
        .iter()
        .rev()
        .find(|span| span.text.is_some() && (span.start..=span.end).contains(&end));
    let from = spans
        .iter()
        .find(|span| span.end > start)
        .map_or(el.len(tx), |span| span.index);
    let to = spans
        .iter()
        .find(|span| span.start >= end)
        .map_or(el.len(tx), |span| span.index);
    if let Some(left) = left {
        let text = left.text.as_ref().unwrap();
        let offset = start - left.start;
        let original = schema::text_value(text, tx)?;
        byte_offset(&original, offset)?;
        let mut runs = if replacement.is_empty() {
            Vec::new()
        } else {
            vec![(replacement.into(), Attrs::new())]
        };
        if let Some(right) = right {
            runs.extend(text_suffix(
                right.text.as_ref().unwrap(),
                tx,
                end - right.start,
            )?);
        }
        let keep = offset > 0 || !runs.is_empty();
        let from = left.index + u32::from(keep);
        let to = right.map_or(to, |span| span.index + 1);
        if keep {
            if left.end > start {
                text.remove_range(tx, offset, left.end - start);
            }
            insert_runs(text, tx, offset, runs);
        }
        el.remove_range(tx, from, to - from);
    } else if let Some(right) = right {
        let text = right.text.as_ref().unwrap();
        let original = schema::text_value(text, tx)?;
        let count = end - right.start;
        byte_offset(&original, count)?;
        let keep = end < right.end || !replacement.is_empty();
        if keep {
            if count > 0 {
                text.remove_range(tx, 0, count);
            }
            if !replacement.is_empty() {
                text.insert_with_attributes(tx, 0, replacement, Attrs::new());
            }
        }
        el.remove_range(tx, from, right.index + u32::from(!keep) - from);
    } else {
        el.remove_range(tx, from, to - from);
        if !replacement.is_empty() {
            schema::insert_xml(el, tx, from, XmlTextPrelim::new(replacement));
        }
    }
    Ok(())
}

fn utf16_len(text: &str) -> u32 {
    text.encode_utf16().count() as u32
}

fn byte_offset(text: &str, unit: u32) -> DomainResult<usize> {
    let mut offset = 0;
    for (index, ch) in text.char_indices() {
        if unit == offset {
            return Ok(index);
        }
        offset += ch.len_utf16() as u32;
        if offset > unit {
            break;
        }
    }
    if offset == unit {
        return Ok(text.len());
    }
    Err(protocol("offset is not a UTF-16 character boundary"))
}
