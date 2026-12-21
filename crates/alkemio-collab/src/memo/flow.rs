// SPDX-License-Identifier: EUPL-1.2

use alkemio_domain::{
    MemoCell, MemoChanges, MemoFlow, MemoListLevel, MemoNodeKind, MemoParagraph, MemoPatch,
    MemoPoint, MemoRun, MemoSegment, MemoSnapshot,
};
use yrs::{ReadTxn, XmlFragment, XmlFragmentRef, XmlOut};

use super::{schema, utf16_len};

use MemoNodeKind::*;

pub fn project(root: &XmlFragmentRef, tx: &impl ReadTxn) -> Vec<MemoSegment> {
    let mut segments = Vec::new();
    let mut flow = MemoFlow::default();
    for (index, node) in root.children(tx).enumerate() {
        let path = vec![index as u32];
        if let XmlOut::Element(table) = &node
            && schema::kind(table.tag()) == Table
        {
            if !flow.paragraphs.is_empty() {
                segments.push(MemoSegment::Flow {
                    flow: std::mem::take(&mut flow),
                });
            }
            let mut cells = Vec::new();
            for (row, child) in table.children(tx).enumerate() {
                let XmlOut::Element(row_node) = child else {
                    continue;
                };
                for (column, child) in row_node.children(tx).enumerate() {
                    let XmlOut::Element(cell) = child else {
                        continue;
                    };
                    let cell_path = vec![index as u32, row as u32, column as u32];
                    let mut cell_flow = MemoFlow::default();
                    for (i, node) in cell.children(tx).enumerate() {
                        block(
                            node,
                            &[&cell_path[..], &[i as u32]].concat(),
                            0,
                            &[],
                            &mut false,
                            &mut cell_flow,
                            tx,
                        );
                    }
                    cells.push(MemoCell {
                        path: cell_path,
                        row: row as u32,
                        column: column as u32,
                        header: schema::kind(cell.tag()) == TableHeader,
                        attributes: schema::read_attrs(&cell, tx),
                        flow: cell_flow,
                    });
                }
            }
            segments.push(MemoSegment::Table { path, cells });
        } else {
            block(node, &path, 0, &[], &mut false, &mut flow, tx);
        }
    }
    if !flow.paragraphs.is_empty() {
        segments.push(MemoSegment::Flow { flow });
    }
    segments
}

fn block(
    node: XmlOut,
    path: &[u32],
    quote: u32,
    list: &[MemoListLevel],
    marker: &mut bool,
    flow: &mut MemoFlow,
    tx: &impl ReadTxn,
) {
    if path.len() > schema::MAX_XML_DEPTH {
        append(
            flow,
            path,
            Unsupported,
            Default::default(),
            vec![attachment(Unsupported, Default::default())],
            quote,
            list,
            marker,
        );
        return;
    }
    let XmlOut::Element(node) = node else {
        append(
            flow,
            path,
            Unsupported,
            Default::default(),
            vec![attachment(Unsupported, Default::default())],
            quote,
            list,
            marker,
        );
        return;
    };
    let kind = schema::kind(node.tag());
    let attrs = schema::read_attrs(&node, tx);
    let at = |i| [path, &[i as u32]].concat();
    match kind {
        BulletList | OrderedList | TaskList => {
            for (i, child) in node.children(tx).enumerate() {
                let checked = if let XmlOut::Element(item) = &child {
                    schema::read_attrs(item, tx).checked
                } else {
                    None
                };
                let mut nesting = list.to_vec();
                nesting.push(MemoListLevel {
                    kind,
                    index: i as u32,
                    start: attrs.start.unwrap_or(1),
                    checked,
                });
                block(child, &at(i), quote, &nesting, &mut true, flow, tx);
            }
        }
        Blockquote | ListItem | TaskItem => {
            for (i, child) in node.children(tx).enumerate() {
                block(
                    child,
                    &at(i),
                    quote + u32::from(kind == Blockquote),
                    list,
                    marker,
                    flow,
                    tx,
                );
            }
        }
        Paragraph | Heading | CodeBlock => {
            let mut runs = Vec::new();
            for child in node.children(tx) {
                match child {
                    XmlOut::Text(text) => {
                        for mut run in schema::text_runs(&text, tx) {
                            run.text = run.text.replace('\n', "\u{2028}");
                            runs.push(run);
                        }
                    }
                    XmlOut::Element(el) if schema::kind(el.tag()) == HardBreak => {
                        runs.push(MemoRun {
                            text: "\u{2028}".into(),
                            marks: vec![],
                            attachment: None,
                            attributes: Default::default(),
                        });
                    }
                    XmlOut::Element(el) => {
                        let kind = if schema::kind(el.tag()) == Image {
                            Image
                        } else {
                            Unsupported
                        };
                        runs.push(attachment(kind, schema::read_attrs(&el, tx)));
                    }
                    _ => runs.push(attachment(Unsupported, Default::default())),
                }
            }
            append(flow, path, kind, attrs, runs, quote, list, marker);
        }
        Divider | Embed => append(
            flow,
            path,
            kind,
            attrs.clone(),
            vec![attachment(kind, attrs)],
            quote,
            list,
            marker,
        ),
        _ => append(
            flow,
            path,
            Unsupported,
            attrs,
            vec![attachment(Unsupported, Default::default())],
            quote,
            list,
            marker,
        ),
    }
}

fn attachment(kind: MemoNodeKind, attributes: alkemio_domain::MemoAttributes) -> MemoRun {
    MemoRun {
        text: "\u{fffc}".into(),
        marks: vec![],
        attachment: Some(kind),
        attributes,
    }
}

#[allow(clippy::too_many_arguments)]
fn append(
    flow: &mut MemoFlow,
    path: &[u32],
    kind: MemoNodeKind,
    attributes: alkemio_domain::MemoAttributes,
    runs: Vec<MemoRun>,
    quote_depth: u32,
    list: &[MemoListLevel],
    marker: &mut bool,
) {
    let start = flow.paragraphs.last().map_or(0, |p| p.end + 1);
    let mut end = start;
    for run in &runs {
        flow.text.push_str(&run.text);
        end += utf16_len(&run.text);
    }
    flow.text.push('\n');
    flow.paragraphs.push(MemoParagraph {
        path: path.into(),
        kind,
        attributes,
        start,
        end,
        quote_depth,
        runs,
        list: list.into(),
        show_marker: std::mem::take(marker),
    });
}

pub fn paragraphs(segment: &MemoSegment) -> impl Iterator<Item = (Option<u32>, &MemoParagraph)> {
    let (flow, cells) = match segment {
        MemoSegment::Flow { flow } => (Some(flow), &[][..]),
        MemoSegment::Table { cells, .. } => (None, cells.as_slice()),
    };
    flow.into_iter()
        .flat_map(|flow| flow.paragraphs.iter().map(|p| (None, p)))
        .chain(cells.iter().enumerate().flat_map(|(i, cell)| {
            cell.flow
                .paragraphs
                .iter()
                .map(move |p| (Some(i as u32), p))
        }))
}

pub fn paragraph<'a>(segments: &'a [MemoSegment], point: &MemoPoint) -> Option<&'a MemoParagraph> {
    paragraphs(segments.get(point.segment as usize)?)
        .find(|(cell, p)| *cell == point.cell && (p.start..=p.end).contains(&point.offset))
        .map(|(_, p)| p)
}

pub fn diff(previous: &MemoSnapshot, current: MemoSnapshot) -> MemoChanges {
    let before = &previous.segments;
    let after = &current.segments;
    let prefix = before.iter().zip(after).take_while(|(a, b)| a == b).count();
    let suffix = before[prefix..]
        .iter()
        .rev()
        .zip(after[prefix..].iter().rev())
        .take_while(|(a, b)| a == b)
        .count();
    let mut patches = Vec::new();
    let previous_segments = &before[prefix..before.len() - suffix];
    let segments = &after[prefix..after.len() - suffix];
    let same_structure = previous_segments.len() == segments.len()
        && previous_segments
            .iter()
            .zip(segments)
            .enumerate()
            .all(|(index, (a, b))| segment_patches((prefix + index) as u32, a, b, &mut patches));
    if !same_structure {
        patches.clear();
        patches.push(MemoPatch::ReplaceSegments {
            start: prefix as u32,
            delete: previous_segments.len() as u32,
            segments: segments.to_vec(),
        });
    }
    if previous.collaborators != current.collaborators {
        patches.push(MemoPatch::Collaborators {
            collaborators: current.collaborators,
        });
    }
    MemoChanges {
        revision: current.revision,
        patches,
        can_undo: current.can_undo,
        can_redo: current.can_redo,
    }
}

fn segment_patches(
    index: u32,
    before: &MemoSegment,
    after: &MemoSegment,
    patches: &mut Vec<MemoPatch>,
) -> bool {
    match (before, after) {
        (MemoSegment::Flow { flow: a }, MemoSegment::Flow { flow: b }) => {
            patch_flow(index, None, a, b, patches)
        }
        (
            MemoSegment::Table {
                path: a_path,
                cells: a,
            },
            MemoSegment::Table {
                path: b_path,
                cells: b,
            },
        ) => {
            a_path == b_path
                && a.len() == b.len()
                && a.iter().zip(b).enumerate().all(|(cell, (a, b))| {
                    a.path == b.path
                        && a.row == b.row
                        && a.column == b.column
                        && a.header == b.header
                        && a.attributes == b.attributes
                        && patch_flow(index, Some(cell as u32), &a.flow, &b.flow, patches)
                })
        }
        _ => false,
    }
}

fn patch_flow(
    segment: u32,
    cell: Option<u32>,
    a: &MemoFlow,
    b: &MemoFlow,
    patches: &mut Vec<MemoPatch>,
) -> bool {
    if a.paragraphs.len() != b.paragraphs.len() {
        return false;
    }
    for (index, (a, b)) in a.paragraphs.iter().zip(&b.paragraphs).enumerate() {
        if a.path != b.path {
            return false;
        }
        if a.kind != b.kind
            || a.attributes != b.attributes
            || a.runs != b.runs
            || a.list != b.list
            || a.show_marker != b.show_marker
            || a.quote_depth != b.quote_depth
        {
            patches.push(MemoPatch::ReplaceParagraph {
                segment,
                cell,
                paragraph: index as u32,
                value: Box::new(b.clone()),
            });
        }
    }
    true
}
