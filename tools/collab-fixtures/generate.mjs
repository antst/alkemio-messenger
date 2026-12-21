// SPDX-License-Identifier: EUPL-1.2
import assert from 'node:assert/strict';
import { readFileSync, writeFileSync } from 'node:fs';
import * as Y from 'yjs';
import * as encoding from 'lib0/encoding';
import * as sync from 'y-protocols/sync';
import * as awareness from 'y-protocols/awareness';
import { splitBlock } from '@tiptap/pm/commands';
import { EditorState, TextSelection } from '@tiptap/pm/state';
import { getSchema } from '@tiptap/core';
import StarterKit from '@tiptap/starter-kit';
import Image from '@tiptap/extension-image';
import Link from '@tiptap/extension-link';
import Highlight from '@tiptap/extension-highlight';
import { Table } from '@tiptap/extension-table';
import { TableRow } from '@tiptap/extension-table-row';
import { TableCell } from '@tiptap/extension-table-cell';
import { TableHeader } from '@tiptap/extension-table-header';
import TaskList from '@tiptap/extension-task-list';
import TaskItem from '@tiptap/extension-task-item';
import { initProseMirrorDoc, prosemirrorJSONToYXmlFragment } from '@tiptap/y-tiptap';
import { addElementsToFrame, decodeSnapshot, elementToYMap, updateElbowArrowPoints, validateElbowPoints, updateFrameMembershipOfSelectedElements, writeAssetLocators, writeAppState, writeChangedKeys, yMapToElement } from '@excalidraw-yjs/element/headless';
import { generateKeyBetween } from 'fractional-indexing';

import { akdlPatternVector, akdlVector, viewerBoard, verifyDisplayList } from './board-viewer.mjs';

const extensions = [
  StarterKit.configure({ link: false, undoRedo: false }), Image.configure({ inline: true }),
  Link.configure({ openOnClick: false }), Highlight, Table, TableRow, TableCell, TableHeader,
];
const schema = getSchema(extensions);
const para = (...content) => ({ type: 'paragraph', content });
const text = (value, marks) => ({ type: 'text', text: value, marks });
const cell = (type, value) => ({ type, content: [para(text(value))] });
const memo = new Y.Doc();
memo.clientID = 1101;
const fragment = memo.getXmlFragment("default");
prosemirrorJSONToYXmlFragment(schema, {
  type: 'doc',
  content: [
    { type: 'heading', attrs: { level: 2 }, content: [text('Collaboration')] },
    para(text('A😀B', [{ type: 'bold' }]), { type: 'hardBreak' },
      { type: 'image', attrs: { src: '/api/files/00000000-0000-4000-8000-000000000001', alt: 'Sample' } },
      text('Alkemio', [{ type: 'link', attrs: { href: 'https://example.test/' } }])),
    { type: 'orderedList', attrs: { start: 4 }, content: [{ type: 'listItem', content: [para(text('Four'))] }] },
    { type: 'blockquote', content: [para(text('Quoted'))] },
    { type: 'codeBlock', attrs: { language: 'rust' }, content: [text('one\ntwo')] },
    { type: 'table', content: [{ type: 'tableRow', content: [cell('tableHeader', 'Key'), cell('tableCell', 'Value')] }] },
    para(),
  ],
}, fragment);
const relative = Y.createRelativePositionFromTypeIndex(fragment.get(1).get(0), 3);
const board = new Y.Doc();
board.clientID = 1102;
const boardSnapshot = {
  elements: [
    { id: 'rect', index: 'a0', type: 'rectangle', x: 1, y: 2, isDeleted: false,
      boundElements: [{ id: 'caption', type: 'text' }], customData: { future: [1, null, true] }, futureFlag: 'retain' },
    { id: 'caption', index: 'a1', type: 'text', text: 'Sample', containerId: 'rect', isDeleted: false },
    { id: 'old', index: 'a2', type: 'rectangle', updated: 1700000000000, isDeleted: true },
  ],
  assets: { '0123456789abcdef0123456789abcdef01234567': '00000000-0000-4000-8000-000000000002' },
  appState: { viewBackgroundColor: '#ffffff', name: 'Sample board' },
};
board.transact(() => {
  for (const element of boardSnapshot.elements) {
    board.getMap('elements').set(element.id, elementToYMap(element));
    if (element.isDeleted) board.getMap('elementDeletions').set(element.id, element.updated);
  }
  writeAssetLocators(board.getMap('files'), boardSnapshot.assets);
  writeAppState(board.getMap('appState'), boardSnapshot.appState);
  board.getMap('appState').set('futureState', { unknown: [1, false] });
});
function fork(doc, id) {
  const result = new Y.Doc();
  Y.applyUpdate(result, Y.encodeStateAsUpdate(doc));
  result.clientID = id;
  return result;
}
const memoPeer = fork(memo, 1103);
memoPeer.getXmlFragment('default').get(0).get(0).insert(13, ' web');
const boardPeer = fork(board, 1104);
boardPeer.transact(() => {
  writeChangedKeys(boardPeer.getMap('elements').get('rect'), { y: 29 }, new Set(['y']));
});

const out = new URL('../../crates/alkemio-collab/tests/fixtures/', import.meta.url);
const save = (name, data) => writeFileSync(new URL(name, out), data);
if (process.argv[2] === '--verify-rust') {
  const receive = (name) => {
    const doc = new Y.Doc();
    Y.applyUpdate(doc, readFileSync(new URL(name, `file://${process.argv[3]}/`)));
    return doc;
  };
  const doc = receive('memo-rust.v1');
  const root = doc.getXmlFragment('default');
  const before = Y.encodeStateAsUpdate(doc);
  const pm = initProseMirrorDoc(root, schema).doc;
  pm.check();
  assert.deepEqual(Y.encodeStateAsUpdate(doc), before, 'TipTap modified the Yjs tree');
  assert.match(pm.textContent, /Collaboration web/);
  assert.match(pm.textContent, /Rust/);
  const replacementDoc = (file) => {
    const ydoc = receive(file);
    const before = Y.encodeStateAsUpdate(ydoc);
    const actual = initProseMirrorDoc(ydoc.getXmlFragment('default'), schema).doc;
    actual.check();
    assert.deepEqual(Y.encodeStateAsUpdate(ydoc), before, `${file} required a TipTap repair`);
    return actual;
  };
  const source = initProseMirrorDoc(memo.getXmlFragment('default'), schema).doc;
  for (const [position, file] of [[1, 'heading-start.v1'], [7, 'heading-middle.v1'], [14, 'heading-end.v1']]) {
    const state = EditorState.create({ doc: source, selection: TextSelection.create(source, position) });
    let expected;
    assert.equal(splitBlock(state, tr => { expected = tr.doc; }), true);
    const actual = initProseMirrorDoc(receive(file).getXmlFragment('default'), schema).doc;
    actual.check();
    assert.deepEqual(actual.toJSON(), expected.toJSON());
    assert.deepEqual(replacementDoc(`replace-${file}`).toJSON(), expected.toJSON());
  }
  for (const file of ['replace-backspace.v1', 'replace-delete.v1']) {
    const joined = replacementDoc(file);
    assert.equal(joined.childCount, 1);
    const paragraph = joined.firstChild;
    assert.equal(paragraph.child(0).text, 'alpha');
    assert.deepEqual(paragraph.child(0).marks.map(mark => mark.type.name), ['bold']);
    assert.equal(paragraph.child(1).text, 'beta');
    assert.deepEqual(paragraph.child(1).marks.map(mark => mark.type.name), ['italic']);
    assert.equal(paragraph.child(2).type.name, 'hardBreak');
    assert.equal(paragraph.child(3).type.name, 'image');
    assert.equal(paragraph.child(3).attrs.alt, 'Attachment');
    assert.equal(paragraph.child(4).text, 'gamma');
  }
  for (const [file, text] of [
    ['replace-partial-two.v1', ['!leddle', 'right']],
    ['replace-partial-three.v1', ['!leXght']],
    ['replace-partial-paste.v1', ['!lea', 'b', 'cght']],
    ['replace-paste-empty.v1', ['a', 'b', 'c']],
    ['replace-paste-paragraph.v1', ['prea', 'b', 'cpost']],
  ]) {
    const replaced = replacementDoc(file);
    const blocks = [];
    replaced.forEach(block => blocks.push([block.type.name, block.textContent]));
    assert.deepEqual(blocks, text.map(line => ['paragraph', line]), file);
  }
  const headingPaste = replacementDoc('replace-paste-heading.v1');
  for (const [index, text] of ['prea', 'b', 'cpost'].entries()) {
    const heading = headingPaste.child(index);
    assert.equal(heading.type.name, 'heading');
    assert.equal(heading.attrs.level, 3);
    assert.equal(heading.textContent, text);
  }
  const list = replacementDoc('replace-list-retained.v1').child(1);
  assert.equal(list.type.name, 'bulletList');
  assert.equal(list.firstChild.child(0).type.name, 'paragraph');
  assert.equal(list.firstChild.child(1).textContent, 'keep');
  for (const kind of ['paragraph', 'heading']) {
    const block = replacementDoc(`replace-break-${kind}.v1`).firstChild;
    assert.equal(block.type.name, kind);
    assert.equal(block.childCount, 5);
    for (const [index, text] of [[0, 'ab'], [2, 'x'], [4, 'cd']]) {
      assert.equal(block.child(index).text, text);
      assert.deepEqual(block.child(index).marks.map(mark => mark.type.name), ['bold']);
    }
    assert.equal(block.child(1).type.name, 'hardBreak');
    assert.equal(block.child(3).type.name, 'hardBreak');
  }
  const code = replacementDoc('replace-break-code.v1').firstChild;
  assert.equal(code.type.name, 'codeBlock');
  assert.equal(code.textContent, 'ab\ncd');
  const edited = receive('memo-edits.v1').getXmlFragment('default');
  const level = edited.get(0).getAttribute('level');
  const start = edited.get(2).getAttribute('start');
  const cellAttrs = edited.get(5).get(0).get(1).getAttributes();
  assert.equal(level, 4);
  assert.equal(start, -2);
  assert.equal(cellAttrs.colspan, 1);
  assert.equal(cellAttrs.rowspan, 1);
  assert.deepEqual(cellAttrs.colwidth, [120]);
  const editedPM = initProseMirrorDoc(edited, schema).doc;
  editedPM.check();
  assert.equal(editedPM.child(4).textContent, 'alpha\nbeta\ngamma');
  assert.match(editedPM.child(5).textContent, /Cell updated/);
  const marks = initProseMirrorDoc(receive('memo-marks.v1').getXmlFragment('default'), schema).doc;
  marks.check();
  assert.deepEqual(marks.firstChild.lastChild.marks.map(mark => mark.type.name), ['code']);
  const boardDoc = receive('board-rust.v1');
  const rect = yMapToElement(boardDoc.getMap('elements').get('rect'));
  assert.equal(rect.futureFlag, 'retain');
  assert.equal(rect.x, 42);
  assert.equal(rect.y, 29);
  assert.deepEqual(rect.boundElements, [{ id: 'caption', type: 'text' }]);
  assert.equal(boardDoc.getMap('elements').get('native').get('isDeleted'), true);
  assert.deepEqual(boardDoc.getMap('appState').toJSON(), board.getMap('appState').toJSON());

  const hydrated = decodeSnapshot(Y.encodeStateAsUpdateV2(boardDoc)).elements;
  for (const id of ['rect', 'native']) {
    const liveElement = hydrated.find(element => element.id === id);
    assert.equal(boardDoc.getMap('elements').get(id).has('version'), false);
    assert.equal(boardDoc.getMap('elements').get(id).has('versionNonce'), false);
    assert.equal(typeof liveElement.version, 'number');
    assert.equal(typeof liveElement.versionNonce, 'number');
  }
  assert.equal(hydrated.find(element => element.id === 'native').updated, 1700000000000);

  // Rust authored these updates through pointer gestures and typed commands.
  // Read the same four-root document through the pinned web materializer.
  const authored = receive('board-editor.v1');
  const nativeScene = decodeSnapshot(Y.encodeStateAsUpdateV2(authored)).elements;
  const rawScene = authored.getMap('elements');
  assert.equal(nativeScene.length, rawScene.size);
  assert.deepEqual(nativeScene.map(el => el.type).sort(),
    ['arrow', 'arrow', 'arrow', 'diamond', 'ellipse', 'frame', 'freedraw', 'image', 'line', 'rectangle', 'text', 'text']);
  const byId = new Map(nativeScene.map(el => [el.id, el]));
  const sceneJson = JSON.parse(readFileSync(new URL('board-editor.json', `file://${process.argv[3]}/`)));
  assert.equal(sceneJson.type, 'excalidraw');
  assert.equal(sceneJson.version, 2);
  assert.equal(sceneJson.elements.length, nativeScene.length);
  assert.deepEqual(sceneJson.elements.map(el => el.id), nativeScene.map(el => el.id));
  for (const element of nativeScene) {
    const raw = rawScene.get(element.id);
    assert.ok(raw instanceof Y.Map);
    assert.ok(raw.get('boundElements') instanceof Y.Map);
    assert.equal(element.isDeleted, false);
    assert.equal(typeof element.version, 'number');
    assert.equal(typeof element.versionNonce, 'number');
    const exported = sceneJson.elements.find(el => el.id === element.id);
    for (const k of ['type', 'index', 'groupIds', 'x', 'y', 'width', 'height', 'points', 'strokeStyle', 'fillStyle', 'strokeColor', 'backgroundColor', 'roundness', 'text', 'fileId', 'frameId']) {
      assert.deepEqual(exported[k], element[k], `${element.type} ${k}`);
    }
    if (element.type === 'arrow') {
      for (const binding of [element.startBinding, element.endBinding]) {
        assert.ok(byId.get(binding.elementId).boundElements.some(b => b.id === element.id && b.type === 'arrow'));
        assert.equal(binding.mode, 'orbit');
        assert.equal(binding.fixedPoint.length, 2);
        assert.ok(binding.fixedPoint.every(Number.isFinite));
      }
      if (element.elbowed) {
        assert.ok(element.points.length > 2);
        assert.equal(element.fixedSegments, null);
        assert.ok(element.points.slice(1).every(([x,y],i) =>
          x === element.points[i][0] || y === element.points[i][1]));
      }
    }
    if (element.type === 'text' && element.containerId) {
      const parent = byId.get(element.containerId);
      assert.ok(element.index > parent.index);
      assert.ok(parent.boundElements.some(b => b.id === element.id && b.type === 'text'));
      assert.equal(element.verticalAlign, 'middle');
    }
    if (element.type === 'freedraw') {
      assert.equal(element.simulatePressure, false);
      assert.deepEqual(element.points, [[0,0],[20,10],[30,20]]);
      assert.deepEqual(element.pressures, [0.4,0.4,0.4]);
      assert.equal(byId.get(element.frameId).type, 'frame');
    }
  }
  const nativeImage = nativeScene.find(el => el.type === 'image');
  assert.equal(authored.getMap('files').get(nativeImage.fileId), '00000000-0000-0000-0000-000000000022');
  for (const [action,deleted] of [['deleted',true],['undone',false],['redone',true]]) {
    const board = receive(`board-editor-${action}.v1`);
    const elements = decodeSnapshot(Y.encodeStateAsUpdateV2(board)).elements;
    assert.equal(elements.length, nativeScene.length);
    assert.equal(elements.find(el => el.id === nativeImage.id).isDeleted,deleted);
    assert.equal(board.getMap('elementDeletions').has(nativeImage.id),deleted);
  }

  const editedElements = (fixture) =>
    decodeSnapshot(Y.encodeStateAsUpdateV2(receive(`board-editor-${fixture}.v1`))).elements;
  const beforeDrop = editedElements('frame-exit');
  const inside = editedElements('frame-enter');
  const movedShape = inside.find(el => el.type === 'rectangle');
  const movedLabel = inside.find(el => el.type === 'text');
  const enclosingFrame = inside.find(el => el.type === 'frame');
  const draggedOut = beforeDrop.find(el => el.id === movedShape.id);
  assert.equal(draggedOut.frameId, null);
  assert.equal(beforeDrop.find(el => el.id === movedLabel.id).frameId, null);

  // Replay the web helpers with the same final geometry and pre-drop
  // memberships. The app supplies the frame under the drop pointer.
  const exitOnWeb = beforeDrop.map(el => ({...el, frameId:
    [movedShape.id, movedLabel.id].includes(el.id) ? enclosingFrame.id : el.frameId}));
  const selected = new Set([movedShape.id]);
  updateFrameMembershipOfSelectedElements(exitOnWeb, {
    selectedElementIds: {[movedShape.id]: true},
    selectedElementsAreBeingDragged: true,
    frameToHighlight: null,
  }, {scene: {getSelectedElements: ({elements}) => elements.filter(el => selected.has(el.id))}});
  assert.equal(exitOnWeb.find(el => el.id === movedShape.id).frameId, draggedOut.frameId);
  assert.equal(exitOnWeb.find(el => el.id === movedLabel.id).frameId, null);

  const enterOnWeb = inside.map(el => ({...el, frameId: null}));
  const enterSorted = addElementsToFrame(
    enterOnWeb, enterOnWeb.filter(el => selected.has(el.id)), enclosingFrame,
  );
  for (const id of [movedShape.id, movedLabel.id]) {
    assert.equal(inside.find(el => el.id === id).frameId, enclosingFrame.id);
    assert.equal(enterSorted.find(el => el.id === id).frameId, enclosingFrame.id);
  }
  assert.deepEqual(inside.map(el => el.id), enterSorted.map(el => el.id));

  const detached = editedElements('arrow-detached');
  const detachedArrow = detached.find(el => el.type === 'arrow');
  assert.equal(detachedArrow.startBinding, null);
  assert.equal(detachedArrow.endBinding, null);
  assert.ok(detached.every(el => !el.boundElements?.some(b => b.id === detachedArrow.id)));
  const rebound = editedElements('arrow-rebound');
  const reboundArrow = rebound.find(el => el.id === detachedArrow.id);
  assert.ok(reboundArrow.startBinding && reboundArrow.endBinding);
  assert.notEqual(reboundArrow.startBinding.elementId,reboundArrow.endBinding.elementId);
  for (const rect of rebound.filter(el => el.type === 'rectangle')) {
    const expected = [reboundArrow.startBinding.elementId,reboundArrow.endBinding.elementId].includes(rect.id);
    assert.equal(rect.boundElements?.some(b => b.id === reboundArrow.id && b.type === 'arrow') ?? false, expected);
  }

  // The actual web element package validates the route and normalizes its
  // segment indices. Compare world coordinates because the arrow origin
  // changes when the native editor moves its start endpoint.
  const checkPinnedElbow = (name) => {
    const elements = editedElements(name);
    const arrow = elements.find(el => el.type === 'arrow');
    assert.equal(arrow.elbowed, true);
    assert.ok(validateElbowPoints(arrow.points));
    assert.equal(arrow.fixedSegments.length, 1);
    const check = ({points, fixedSegments, x, y}) => {
      const pin = fixedSegments[0];
      assert.ok(pin.index > 1 && pin.index < points.length - 1);
      assert.deepEqual(points.slice(pin.index - 1,pin.index + 1), [pin.start,pin.end]);
      return [pin.start,pin.end].map(([u,v]) => [x+u,y+v]);
    };
    const pinned = check(arrow);
    const replay = updateElbowArrowPoints(arrow,new Map(elements.map(el=>[el.id,el])),{});
    assert.ok(validateElbowPoints(replay.points ?? arrow.points));
    assert.deepEqual(check({...arrow,...replay}),pinned);
    for (const binding of [arrow.startBinding,arrow.endBinding].filter(Boolean)) {
      const target = elements.find(el=>el.id===binding.elementId);
      assert.ok(target.boundElements.some(link=>link.id===arrow.id&&link.type==='arrow'));
    }
    return pinned;
  };
  assert.deepEqual(checkPinnedElbow('elbow-pinned'),checkPinnedElbow('elbow-edited'));
  const editedCrop=editedElements('crop-edited').find(el=>el.type==='image');
  assert.deepEqual(editedCrop.crop,{x:10,y:15,width:40,height:30,naturalWidth:100,naturalHeight:60});

  const viewer = receive('board-viewer-rust.v1');
  const canonical = viewerBoard();
  for (const root of ['elements', 'elementDeletions', 'files', 'appState']) {
    assert.deepEqual(viewer.getMap(root).toJSON(), canonical.getMap(root).toJSON());
  }
  assert.deepEqual(Y.encodeStateVector(viewer), Y.encodeStateVector(canonical));
  const file = (name) => readFileSync(new URL(name, `file://${process.argv[3]}/`));
  verifyDisplayList(JSON.parse(file('board-viewer-frame.json')));
  assert.deepEqual(file('akdl-rust.v1'), akdlVector());
  assert.deepEqual(file('akdl-pattern-rust.v2'), akdlPatternVector());
  assert.match(file('board-viewer-rust.svg').toString(), /<clipPath/);
  assert.match(file('board-viewer-rust.pdf').toString(), /^%PDF-1\.4/);

  // Confirm why the native write guard is needed against this exact web stack.
  const malformed = new Y.Doc().getXmlFragment('default');
  malformed.push([new Y.XmlElement('fixtureUnknownNode')]);
  initProseMirrorDoc(malformed, schema);
  assert.equal(malformed.length, 0, 'TipTap should remove the unsupported Yjs node');
} else {
  const taskDocument = new Y.Doc();
  taskDocument.clientID = 1105;
  prosemirrorJSONToYXmlFragment(getSchema([...extensions, TaskList, TaskItem]), {
    type: 'doc',
    content: [{ type: 'taskList', content: [
      { type: 'taskItem', attrs: { checked: true }, content: [para(text('Done'))] },
    ] }, para()],
  }, taskDocument.getXmlFragment('default'));
  save('memo-task.v1', Y.encodeStateAsUpdate(taskDocument));
  save('memo.v1', Y.encodeStateAsUpdate(memo));
  save('board.v1', Y.encodeStateAsUpdate(board));
  save('board-viewer.v1', Y.encodeStateAsUpdate(viewerBoard()));
  save('akdl.v1', akdlVector());
  save('akdl-pattern.v2', akdlPatternVector());
  save('memo-peer.v1', Y.encodeStateAsUpdate(memoPeer, Y.encodeStateVector(memo)));
  save('board-peer.v1', Y.encodeStateAsUpdate(boardPeer, Y.encodeStateVector(board)));
  save('cursor.json', JSON.stringify(relative) + '\n');
  const encoder = (type, fn) => {
    const e = encoding.createEncoder();
    encoding.writeVarUint(e, type);
    fn(e);
    return Array.from(encoding.toUint8Array(e));
  };
  const peer = new awareness.Awareness(memo);
  peer.setLocalState({ user: { name: 'Web peer', color: '#112233' }, cursor: { anchor: relative, head: relative } });
  save('wire.json', JSON.stringify({
    step1: encoder(0, e => sync.writeSyncStep1(e, memo)),
    step2: encoder(0, e => sync.writeSyncStep2(e, memo)),
    emptyStep2: encoder(0, e => sync.writeSyncStep2(e, new Y.Doc())),
    update: encoder(0, e => sync.writeUpdate(e, Y.encodeStateAsUpdate(memo))),
    awareness: encoder(1, e => encoding.writeVarUint8Array(e, awareness.encodeAwarenessUpdate(peer, [memo.clientID]))),
    heartbeat: encoder(5, e => encoding.writeVarString(e, '123-1')),
  }) + '\n');
  peer.destroy();
  const pairs = [[null, null], [null, 'a0'], ['a0', 'a1'], ['a0', 'a0V'], ['Zz', 'a0'], ['az', null], ['b00', 'b01'], ['Z0', 'Z1']];
  save('indices.json', JSON.stringify(pairs.map(([a, b]) => [a, b, generateKeyBetween(a, b)])) + '\n');
}
