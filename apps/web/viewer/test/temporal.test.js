import test from 'node:test';
import assert from 'node:assert/strict';
import { Vector3 } from 'three';
import { SplatBuffer, SplatParser } from '@mkkellogg/gaussian-splats-3d';
import { prepareTemporal } from '../src/temporal-format.js';
import { opacityByte, TemporalSorter } from '../src/temporal-sort.js';
import { PlaybackClock } from '../src/playback-clock.js';
import { attachPlaybackGestures } from '../src/playback-gestures.js';
import { parseManifest } from '../src/session.js';

function fixture() {
  const data = new ArrayBuffer(32 + 3 * 56), h = new DataView(data);
  new Uint8Array(data).set(new TextEncoder().encode('RANGL4D1'));
  h.setUint32(8, 3, true); h.setUint32(12, 56, true); h.setUint32(16, 20, true);
  h.setFloat32(20, 25, true); h.setFloat32(24, .76, true);
  [9, -9, 1].forEach((x, i) => {
    const offset = 32 + i * 56;
    new Float32Array(data, offset, 6).set([x, 0, -2, .01, .01, .01]);
    new Uint8Array(data, offset + 24, 8).set([200, 100, 50, 255, 255, 128, 128, 128]);
    new Float32Array(data, offset + 32, 6).set([i, 0, 0, i / 2, .2, .5]);
  });
  return data;
}

test('canonical IDs survive preparation even when their opacity at t=0 is zero', () => {
  const model = prepareTemporal(fixture()), buffer = new SplatBuffer(model.buffer), point = new Vector3();
  assert.equal(buffer.getSplatCount(), 3);
  for (const [i, x] of [9, -9, 1].entries()) {
    buffer.getSplatCenter(i, point);
    assert.equal(point.x, x);
    assert.equal(model.motion[i * 9], x);
    assert.equal(model.texture[i * 8], i);
  }
  assert.equal(opacityByte(model.motion[26], 0, model.motion[24], model.motion[25]), 0);
  assert.equal(opacityByte(model.motion[26], 1, model.motion[24], model.motion[25]), 128);
});

test('direct temporal writes match the pinned SDK parser including zero rotation and alpha', () => {
  const input = new Uint8Array(fixture());
  const raw = new Uint8Array(3 * 32);
  for (const [index, rotation] of [[0, 128, 255, 7], [128, 128, 128, 128], [0, 0, 0, 0]].entries()) {
    const start = 32 + index * 56;
    input[start + 27] = index;
    input.set(rotation, start + 28);
    raw.set(input.subarray(start, start + 32), index * 32);
    raw[index * 32 + 27] = 255;
  }
  const expected = SplatBuffer.preallocateUncompressed(3, 0);
  SplatParser.parseToUncompressedSplatBufferSection(0, 2, raw.buffer, 0,
    expected.splatBuffer.bufferData, expected.splatBufferDataOffsetBytes);
  assert.deepEqual(new Uint8Array(prepareTemporal(input.buffer).buffer), new Uint8Array(expected.splatBuffer.bufferData));
});

test('model size, timeline and finite primitive checks happen before use', () => {
  for (const mutate of [
    b => new DataView(b).setUint32(8, 1000000, true),
    b => new DataView(b).setFloat32(24, 5, true),
    b => new DataView(b).setFloat32(32, NaN, true),
    b => new DataView(b).setFloat32(32 + 48, 0, true),
    b => new DataView(b).setFloat32(32 + 52, 2, true),
  ]) {
    const bytes = fixture(); mutate(bytes);
    assert.throws(() => prepareTemporal(bytes));
  }
});

test('depth order follows moving centres and primitives can appear after frame zero', () => {
  const sorter = new TemporalSorter(new Float32Array([
    0, 0, -2, 0, 0, 2, .5, 1, 1,
    0, 0, -2, 0, 0, -2, .5, 1, 1,
    0, 0, -5, 0, 0, 0, 1, .02, 1,
  ]));
  const view = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1];
  let result = sorter.sort(0, view);
  assert.deepEqual(Array.from(result.indexes.slice(0, result.active)), [0, 1]);
  result = sorter.sort(1, view);
  assert.deepEqual(Array.from(result.indexes.slice(0, result.active)), [2, 1, 0]);
  result = sorter.sort(.5, view);
  assert.deepEqual(Array.from(result.indexes.slice(0, result.active)), [0, 1]);
  assert.equal(opacityByte(Math.fround(.5 / 255), 0, 0, 1), 0);
  assert.equal(opacityByte(Math.fround(1.5 / 255), 0, 0, 1), 2);
});

test('opacity bounds keep exactly the primitives whose quantized opacity is nonzero', () => {
  const peaks = [0, .5 / 255, .500001 / 255, 1 / 64 - 1e-8, 1 / 64, .2, 1];
  const ratios = [-12, -4.000001, -4, -3.999999, -2.000001, -2, -1.999999, 0,
    1.999999, 2, 2.000001, 3.999999, 4, 4.000001, 12];
  const motion = new Float32Array(peaks.length * ratios.length * 9);
  let index = 0;
  for (const peak of peaks) {
    for (const ratio of ratios) motion.set([0, 0, 0, 0, 0, 0, -ratio, 1, peak], index++ * 9);
  }
  const sorter = new TemporalSorter(motion);
  const view = new Float32Array(16);
  for (const time of [0, 0, 0, .1, 1.75, -1.75, 0]) {
    const expected = [];
    for (let i = 0; i < index; i++) {
      const offset = i * 9;
      if (opacityByte(motion[offset + 8], Math.fround(time), motion[offset + 6], motion[offset + 7]) >= 1) {
        expected.push(i);
      }
    }
    const sorted = sorter.sort(time, view);
    assert.deepEqual([...sorted.indexes.subarray(0, sorted.active)], expected);
  }
});

test('rotating a paused sample matches a fresh sort before and after seeking', () => {
  const { motion } = prepareTemporal(fixture());
  const sorter = new TemporalSorter(motion);
  for (const time of [.4, .2, .4]) {
    for (const angle of [0, .5, -1, .7]) {
      const view = new Float32Array(16);
      view[2] = Math.sin(angle);
      view[10] = Math.cos(angle);
      const cached = sorter.sort(time, view);
      const fresh = new TemporalSorter(motion).sort(time, view);
      assert.equal(cached.active, fresh.active);
      assert.deepEqual(cached.indexes.slice(0, cached.active), fresh.indexes.slice(0, fresh.active));
    }
  }
});

test('identical depth digits skip scattering without losing stable source order', () => {
  const sorter = new TemporalSorter(new Float32Array([
    0, 0, 3, 0, 0, 0, .5, 1, 1,
    0, 0, -2, 0, 0, 0, .5, 1, 1,
    0, 0, 3, 0, 0, 0, .5, 1, 1,
    0, 0, -2, 0, 0, 0, .5, 1, 1,
  ]));
  const output = new Uint32Array(4);
  const view = new Float32Array(16);
  view[10] = 1;
  assert.equal(sorter.sort(.5, view, output).indexes, output);
  assert.deepEqual([...output], [1, 3, 0, 2]);
  view[10] = 0;
  assert.equal(sorter.sort(.5, view, output).active, 4);
  assert.deepEqual([...output], [0, 1, 2, 3]);
  view[10] = -1;
  assert.equal(sorter.sort(.5, view, output).active, 4);
  assert.deepEqual([...output], [0, 2, 1, 3]);
  assert.equal(sorter.sort(20, view, output).active, 0);
});

test('playback loops at source cadence, seeks precisely, and excludes hidden time', () => {
  let now = 0;
  const clock = new PlaybackClock(20, 25, () => now);
  clock.toggle(); now = 400;
  assert.equal(clock.value(), .4);
  clock.suspend(true); now = 10000;
  assert.equal(clock.value(), .4);
  clock.suspend(false); now += 100;
  assert.equal(clock.value(), .5);
  clock.seek(.76); now += 20;
  assert.equal(clock.value(), .76);
  now += 40;
  assert.ok(Math.abs(clock.value() - .02) < 1e-9);
  clock.toggle(); now += 1000;
  assert.ok(Math.abs(clock.value() - .02) < 1e-9);
});

test('double click and touch double tap toggle once; dragging and pinch do not', () => {
  const element = new EventTarget(); let count = 0, now = 0;
  const release = attachPlaybackGestures(element, () => count++, () => now);
  const emit = (type, extra = {}) => {
    const event = new Event(type, { cancelable: true });
    Object.assign(event, { pointerId: 1, pointerType: 'touch', clientX: 10, clientY: 10, ...extra });
    element.dispatchEvent(event);
  };
  emit('dblclick'); assert.equal(count, 1);
  emit('pointerdown'); emit('pointerup'); now = 100;
  emit('pointerdown'); emit('pointerup'); emit('dblclick'); assert.equal(count, 2);
  now = 1000; emit('pointerdown'); emit('pointerup', { clientX: 100 });
  now += 100; emit('pointerdown'); emit('pointerup'); assert.equal(count, 2);
  emit('pointerdown'); emit('pointerdown', { pointerId: 2 });
  emit('pointerup', { pointerId: 2 }); emit('pointerup'); assert.equal(count, 2);
  release(); emit('dblclick'); assert.equal(count, 2);
});

test('temporal manifest resolves its model independently of legacy snapshot URLs', () => {
  const input = { version: 1, frameRate: 25, frameCount: 20, temporal: { url: 'model.rgs' },
    camera: { position: [0, 0, 2], lookAt: [0, 0, 0], up: [0, 1, 0], fovYDegrees: 50 },
    attribution: { label: 'Example', source: 'https://example.test', license: 'Test' } };
  const source = 'https://example.test/clip/scene.json';
  assert.equal(parseManifest(input, source).temporal.url, 'https://example.test/clip/model.rgs');
  for (const change of [{ frameCount: 1 }, { temporal: { url: 'file:///x.rgs' } },
    { temporal: { url: 'frame.splat' } }]) assert.throws(() => parseManifest({ ...input, ...change }, source));
});
