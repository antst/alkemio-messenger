// SPDX-License-Identifier: EUPL-1.2
import assert from 'node:assert/strict';
import * as Y from 'yjs';
import { elementToYMap, getFreedrawOutlinePoints, writeAppState, writeAssetLocators } from '@excalidraw-yjs/element/headless';
import { generateKeyBetween } from 'fractional-indexing';

export const assetId = '0123456789abcdef0123456789abcdef01234567';
export const storageId = '00000000-0000-4000-8000-000000000022';

export function viewerBoard() {
  const doc = new Y.Doc();
  doc.clientID = 1106;
  const items = [
    ['frame', 'frame', { x: 10, y: 10, width: 340, height: 245, name: 'Board & frame' }],
    ['rect', 'rectangle', { x: 24, y: 42, width: 66, height: 52, roundness: { type: 3 },
      frameId: 'frame', roughness: 1, fillStyle: 'hachure', backgroundColor: '#ffc9c9',
      boundElements: [{ id: 'label-z', type: 'text' }, { id: 'label', type: 'text' }], customData: { future: [1, null, true] } }],
    ['label', 'text', { x: 23, y: 38, width: 46, height: 31, fontFamily: 2, fontSize: 12, text: 'Frame\nlabel',
      containerId: 'rect', frameId: 'frame', textAlign: 'center', verticalAlign: 'middle' }],
    ['label-z', 'text', { x: 23, y: 38, containerId: 'rect', text: 'Duplicate text', fontSize: 12 }],
    ['diamond', 'diamond', { x: 104, y: 32, width: 78, height: 56, roughness: 2, roundness: { type: 2 },
      backgroundColor: '#b2f2bb', fillStyle: 'cross-hatch', angle: 0.1 }],
    ['ellipse', 'ellipse', { x: 198, y: 37, width: 64, height: 48, roughness: 0, strokeStyle: 'dashed',
      backgroundColor: '#a5d8ff', fillStyle: 'solid', opacity: 60 }],
    ['line', 'line', { x: 15, y: 118, width: 90, height: 14, points: [[0, 0], [30, 14], [90, 0]], roughness: 1, strokeStyle: 'dotted' }],
    ['arrow-straight', 'arrow', { x: 120, y: 118, width: 75, height: 33, points: [[0, 0], [75, 33]], startArrowhead: 'dot', endArrowhead: 'triangle_outline' }],
    ['arrow-curve', 'arrow', { x: 212, y: 115, width: 83, height: 44, points: [[0, 0], [22, 38], [49, 44], [83, 5]],
      roundness: { type: 2 }, startArrowhead: 'diamond', endArrowhead: 'cardinality_zero_or_many' }],
    ['arrow-elbow', 'arrow', { x: 21, y: 175, width: 70, height: 29, elbowed: true,
      points: [[0, 0], [25, 0], [25, 29], [70, 29]], roundness: { type: 3 }, endArrowhead: 'arrow' }],
    ['free', 'freedraw', { x: 122, y: 172, width: 61, height: 30, points: [[0, 12], [12, 0], [26, 4], [40, 30], [61, 7]],
      pressures: [0.2, 0.7, 0.75, 0.8, 0.35], simulatePressure: false }],
    ['image', 'image', { x: 306, y: 202, width: 72, height: 54, frameId: 'frame', fileId: assetId, status: 'saved',
      crop: { x: 20, y: 10, width: 60, height: 50, naturalWidth: 100, naturalHeight: 100 }, scale: [-1, 1] }],
    ['image-pending', 'image', { x: 232, y: 195, width: 46, height: 32, status: 'pending', fileId: assetId }],
    ['magic', 'magicframe', { x: 394, y: 10, width: 156, height: 245, name: 'Magic' }],
    ['embed', 'embeddable', { x: 405, y: 35, width: 120, height: 73, frameId: 'magic', link: 'https://example.test/' }],
    ['iframe', 'iframe', { x: 405, y: 131, width: 120, height: 80, frameId: 'magic' }],
    ['removed', 'rectangle', { isDeleted: true, x: 9000, updated: 1700000000000 }],
  ];
  doc.transact(() => {
    let index = null;
    for (const [id, type, fields] of items) {
      index = generateKeyBetween(index, null);
      doc.getMap('elements').set(id, elementToYMap({ id, type, index, x: 0, y: 0, width: 20, height: 20, angle: 0,
        strokeWidth: 2, strokeColor: '#202124', roughness: 0, seed: 163, opacity: 100, isDeleted: false, ...fields }));
      if (fields.isDeleted) doc.getMap('elementDeletions').set(id, fields.updated);
    }
    writeAssetLocators(doc.getMap('files'), { [assetId]: storageId });
    writeAppState(doc.getMap('appState'), { name: 'Viewer fixture', viewBackgroundColor: '#f8f9fa' });
    doc.getMap('appState').set('futureState', { unknown: [1, false] });
  });
  return doc;
}

// Independent fixed-vector writer using Node's numeric and UTF-8 primitives.
const scalar = n => { const b = Buffer.alloc(8); b.writeDoubleLE(n); return b; };
const length = n => { const b = Buffer.alloc(4); b.writeUInt32LE(n); return b; };
const utf8 = s => { const b = Buffer.from(s); return Buffer.concat([length(b.length), b]); };
export const akdlVector = () => Buffer.concat([
  Buffer.from([65, 75, 68, 76, 1, 0, 1, 1, 2]), scalar(0), scalar(2), Buffer.from([3]), scalar(2), scalar(4),
  Buffer.from([4]), ...[1, 2, 3, 4].map(scalar), Buffer.from([5]), ...[1, 2, 3, 4, 5, 6].map(scalar),
  Buffer.from([6, 7, 1, 2, 3, 255, 8, 4, 5, 6, 200]), scalar(2), Buffer.from([1, 2]), length(2), scalar(3), scalar(5), scalar(1),
  Buffer.from([9, 2, 0]), scalar(12), Buffer.from([8, 10, 12, 255]), ...[2, 9, 80].map(scalar), Buffer.from([1]), utf8('Hi ☕'),
  Buffer.from([10]), utf8('fixture'), ...[0, 0, 50, 40, 0.25, 0, 0.5, 1].map(scalar), Buffer.from([2, 11, 2]),
  ...[1, 2, 3, 4].map(scalar), utf8('Embed'),
]);

export const akdlPatternVector = () => Buffer.concat([
  Buffer.from([65, 75, 68, 76, 2, 0, 1, 0, 2]), scalar(1), scalar(2),
  Buffer.from([3]), scalar(21), scalar(2), Buffer.from([3]), scalar(1), scalar(22),
  Buffer.from([6, 12, 12, 34, 56, 128]), ...[8, Math.PI / 4, 1, 4, 5].map(scalar), Buffer.from([1]),
]);

export function verifyDisplayList(frame) {
  assert.equal(frame.full, true);
  assert.equal(frame.frames.length, 2);
  assert.equal(frame.upserts.length, 15);
  for (const item of frame.upserts) {
    const buffer = Buffer.from(item.ops);
    assert.deepEqual([...buffer.subarray(0, 4)], [65, 75, 68, 76]);
    const version = buffer.readUInt16LE(4);
    assert.ok(version === 1 || version === 2);
    let pos = 6;
    const numbers = count => {
      for (let i = 0; i < count; i++, pos += 8) assert.ok(Number.isFinite(buffer.readDoubleLE(pos)));
    };
    const sizedText = () => { const n = buffer.readUInt32LE(pos); pos += 4 + n; };
    const tags = [];
    const outline = [];
    while (pos < buffer.length) {
      const op = buffer[pos++]; tags.push(op);
      switch (op) {
        case 1: pos += 1; break;
        case 2: case 3: numbers(2); break;
        case 4:
          outline.push([buffer.readDoubleLE(pos), buffer.readDoubleLE(pos + 8)]);
          numbers(4); break;
        case 5: numbers(6); break;
        case 6: break;
        case 7: pos += 4; break;
        case 8: {
          pos += 4; numbers(1); pos += 2;
          const count = buffer.readUInt32LE(pos); pos += 4; numbers(count + 1); break;
        }
        case 9: pos += 2; numbers(1); pos += 4; numbers(3); pos += 1; sizedText(); break;
        case 10: sizedText(); numbers(8); pos += 1; break;
        case 11: pos += 1; numbers(4); sizedText(); break;
        case 12:
          assert.equal(version, 2);
          pos += 4; numbers(5); assert.ok(buffer[pos++] <= 1); break;
        default: assert.fail(`unknown AKDL op ${op}`);
      }
      assert.ok(pos <= buffer.length);
    }
    assert.equal(version, tags.includes(12) ? 2 : 1);
    if (item.id === 'rect') assert.equal(tags.filter(tag => tag === 12).length, 1);
    if (item.id === 'diamond') assert.equal(tags.filter(tag => tag === 12).length, 2);
    if (item.id === 'image') assert.deepEqual(tags, [10]);
    if (item.id === 'arrow-curve') assert.ok(tags.includes(5));
    if (item.id === 'arrow-elbow') assert.ok(tags.includes(4));
    if (item.id === 'free') {
      const expected = getFreedrawOutlinePoints({ points: [[0, 12], [12, 0], [26, 4], [40, 30], [61, 7]],
        pressures: [0.2, 0.7, 0.75, 0.8, 0.35], simulatePressure: false, strokeWidth: 2 });
      assert.equal(outline.length, expected.length);
      outline.forEach(([x, y], i) => {
        assert.ok(Math.abs(x - expected[i][0]) < 1e-9, `freehand x at ${i}`);
        assert.ok(Math.abs(y - expected[i][1]) < 1e-9, `freehand y at ${i}`);
      });
    }
  }
}
