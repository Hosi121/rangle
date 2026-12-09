import assert from 'node:assert/strict';
import test from 'node:test';
import { PerspectiveCamera, Vector3 } from 'three';
import { captureReplayCamera } from '../src/replay-camera.js';
import { replayFraming } from '../src/replay-framing.js';

test('wide framing keeps the camera pose, adapts to resize, and restores zoom', t => {
  let resize;
  let disconnected = false;
  const previousObserver = globalThis.ResizeObserver;
  globalThis.ResizeObserver = class {
    constructor(callback) { resize = callback; }
    observe() {}
    disconnect() { disconnected = true; }
  };
  t.after(() => { globalThis.ResizeObserver = previousObserver; });

  const root = { clientWidth: 390, clientHeight: 844 };
  const camera = new PerspectiveCamera(45, 390 / 844);
  camera.position.set(.32, .4, 1.1);
  camera.zoom = 1.4;
  const target = new Vector3(.13, .33, -.21);
  camera.lookAt(target);
  const original = captureReplayCamera(camera, target);
  const notifications = [];
  let rendered = 0;
  const framing = replayFraming({
    camera, rootElement: root, forceRenderNextFrame: () => rendered++,
  }, { width: 1920, height: 1080 }, message => notifications.push(message.wide));
  framing.publish();
  framing.set(true);
  assert.deepEqual(notifications, [false, true]);
  const wide = captureReplayCamera(camera, target);
  assert.deepEqual(wide.slice(0, 9), original.slice(0, 9));
  assert.ok(Math.abs(wide[9] - (390 / 844) / (1920 / 1080)) < 1e-10);

  root.clientWidth = 320;
  resize();
  assert.equal(camera.zoom, .25);
  framing.set(false);
  assert.deepEqual(captureReplayCamera(camera, target), original);
  root.clientWidth = 1500;
  resize();
  assert.deepEqual(notifications, [false, true, false, null]);
  framing.set(true);
  assert.equal(camera.zoom, 1.4);
  assert.equal(rendered, 3);
  framing.dispose();
  assert.equal(disconnected, true);
});
