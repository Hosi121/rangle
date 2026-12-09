import test from 'node:test';
import assert from 'node:assert/strict';
import { EventDispatcher, PerspectiveCamera, Vector3 } from 'three';
import { attachKeyboardOrbit } from '../src/camera-keyboard.js';
import { attachCameraIntrinsics } from '../src/camera-intrinsics.js';
import { replayFocusControl, timedReplayFocus } from '../src/replay-focus.js';

test('focused canvas arrows orbit the scene and leave Tab and modified keys available', () => {
  const canvas = new EventTarget();
  const attributes = new Map();
  canvas.setAttribute = (name, value) => attributes.set(name, value);
  const camera = new PerspectiveCamera();
  const center = new Vector3(1, 2, 3);
  camera.position.copy(center).add(new Vector3(0, -4, 0));
  camera.up.set(0, 0, 1);
  let redraws = 0;
  const controls = {
    target: center,
    enabled: true,
    enableRotate: true,
    minPolarAngle: Math.PI * .48,
    maxPolarAngle: Math.PI * .75,
    update: () => camera.lookAt(center),
  };
  const keyboard = attachKeyboardOrbit({
    camera, controls, renderer: { domElement: canvas },
    forceRenderNextFrame: () => redraws++,
  });
  const key = (keyName, modifiers) => {
    const event = new Event('keydown', { cancelable: true, bubbles: true });
    Object.assign(event, { key: keyName }, modifiers);
    canvas.dispatchEvent(event);
    return event.defaultPrevented;
  };

  assert.equal(canvas.tabIndex, 0);
  assert.match(attributes.get('aria-label'), /矢印キー/);
  assert.equal(key('Tab'), false);
  assert.equal(key('ArrowLeft', { shiftKey: true }), false);
  assert.equal(redraws, 0);

  assert.equal(key('ArrowLeft'), true);
  assert.ok(camera.position.x < center.x);
  assert.equal(keyboard.orbit('up'), true);
  const position = camera.position.clone().sub(center);
  assert.ok(Math.abs(position.length() - 4) < 1e-10);
  assert.ok(Math.abs(position.angleTo(camera.up) - controls.minPolarAngle) < 1e-10);
  assert.equal(keyboard.orbit('bad-direction'), false);
  assert.deepEqual(controls.target.toArray(), [1, 2, 3]);
  assert.equal(redraws, 2);

  keyboard.dispose();
  assert.equal(key('ArrowRight'), false);
  assert.equal(redraws, 2);
});

test('transferred drag follows native orbit direction and scales to the control height', () => {
  const canvas = new EventTarget();
  canvas.setAttribute = () => {};
  canvas.clientHeight = 320;
  const camera = new PerspectiveCamera();
  camera.position.set(0, 0, 5);
  const controls = {
    target: new Vector3(),
    domElement: { clientHeight: 720 },
    enabled: true,
    enableRotate: true,
    rotateSpeed: .5,
    minPolarAngle: .8,
    maxPolarAngle: 1.9,
    update: () => camera.lookAt(0, 0, 0),
  };
  let redraws = 0;
  const orbit = attachKeyboardOrbit({
    camera, controls, renderer: { domElement: canvas },
    forceRenderNextFrame: () => redraws++,
  });
  assert.equal(orbit.orbitFromDrag(0, 0), false);
  assert.equal(orbit.orbitFromDrag(NaN, 1), false);
  assert.equal(orbit.orbitFromDrag(360, 0), true);
  assert.ok(camera.position.distanceTo(new Vector3(-5, 0, 0)) < 1e-10);
  assert.equal(orbit.orbitFromDrag(0, 5000), true);
  assert.ok(Math.abs(camera.position.angleTo(camera.up) - controls.minPolarAngle) < 1e-10);
  controls.enabled = false;
  assert.equal(orbit.orbitFromDrag(20, 0), false);
  assert.equal(redraws, 2);
  orbit.dispose();
});

test('timed replay focuses the displayed global frame and clears on play or a segment switch', () => {
  const camera = new PerspectiveCamera();
  camera.position.set(1, 0, 3);
  const target = new Vector3();
  const viewer = { camera, controls: { enabled: true, target, update() { camera.lookAt(target); camera.updateMatrixWorld(); } },
    forceRenderNextFrame() {} };
  const states = [];
  const focus = timedReplayFocus(viewer, { firstFrame: 199, positions: [[.1, .2, .3], [.2, .1, .3]] },
    state => states.push([state.available, state.focused]));
  focus.update({ type: 'ready', frame: 198, frameRate: 25, playing: false });
  focus.set(true);
  assert.deepEqual(states, []);
  focus.update({ type: 'ready', frame: 199, frameRate: 25, playing: false });
  focus.set(true);
  assert.equal(target.x, .1);
  assert.ok(new Vector3(.1, .2, .3).project(camera).y > .4);
  focus.update({ type: 'loading', frame: 200 });
  assert.deepEqual(target.toArray(), [0, 0, 0]);
  focus.update({ type: 'ready', frame: 200, frameRate: 25, playing: false });
  focus.set(true);
  assert.equal(target.x, .2);
  assert.ok(new Vector3(.2, .1, .3).project(camera).y > .4);
  focus.update({ type: 'playback', positionSeconds: 8, playing: true });
  assert.deepEqual(target.toArray(), [0, 0, 0]);
  assert.deepEqual(states, [[true, false], [true, true], [false, false],
    [true, false], [true, true], [false, false]]);
});

test('resuming a paused share keeps the selected camera when ball focus was on', () => {
  const camera = new PerspectiveCamera();
  camera.position.set(1, 0, 3);
  const target = new Vector3();
  const viewer = { camera, controls: { enabled: true, target, update() { camera.lookAt(target); camera.updateMatrixWorld(); } },
    forceRenderNextFrame() {} };
  const states = [];
  const focus = timedReplayFocus(viewer, { firstFrame: 200, positions: [[.1, .2, .3]] },
    state => states.push([state.available, state.focused]));
  focus.update({ type: 'ready', frame: 200, frameRate: 25, playing: false });
  focus.set(true);
  const focusedTarget = target.clone(), zoom = camera.zoom;
  focus.update({ type: 'loading', frame: 200, resumeMotion: true });
  focus.update({ type: 'ready', frame: 200, frameRate: 25, playing: true });
  assert.deepEqual(states.at(-1), [false, false]);
  assert.ok(target.equals(focusedTarget));
  assert.equal(camera.zoom, zoom);
});

test('reports an actual angle change once, excluding restores, zoom and taps', () => {
  for (const input of ['native', 'keyboard', 'held']) {
    const canvas = new EventTarget();
    canvas.setAttribute = () => {};
    canvas.clientHeight = 720;
    const camera = new PerspectiveCamera();
    camera.position.set(0, 0, 5);
    const controls = Object.assign(new EventDispatcher(), {
      target: new Vector3(), enabled: true, enableRotate: true, rotateSpeed: .5,
      minPolarAngle: .1, maxPolarAngle: 2, update() { this.dispatchEvent({ type: 'change' }); },
    });
    const viewer = { camera, controls, renderer: { domElement: canvas }, forceRenderNextFrame() {} };
    let reports = 0;
    const orbit = attachKeyboardOrbit(viewer, () => reports++);
    assert.equal(orbit.tracksOrbit, true);
    camera.position.set(0, 1, 5);
    controls.update();
    controls.dispatchEvent({ type: 'start' });
    camera.position.multiplyScalar(1.4);
    controls.update();
    controls.dispatchEvent({ type: 'end' });
    controls.dispatchEvent({ type: 'start' });
    orbit.stopTrackingInput();
    camera.position.set(0, 0, 5);
    controls.update();
    assert.equal(reports, 0);
    if (input === 'native') {
      controls.dispatchEvent({ type: 'start' });
      camera.position.x = .003;
      controls.update();
      assert.equal(reports, 0);
      camera.position.x = .5;
      controls.update();
      controls.dispatchEvent({ type: 'end' });
    } else if (input === 'keyboard') {
      orbit.orbit('left');
    } else {
      orbit.orbitFromDrag(1, 0);
      assert.equal(reports, 0);
      orbit.orbitFromDrag(10, 0);
    }
    assert.equal(reports, 1, input);
    orbit.orbit('right');
    assert.equal(reports, 1, input);
    orbit.dispose();
  }
});

test('replay focus centers the world point while orbiting and restores the prior camera', () => {
  const canvas = new EventTarget();
  canvas.setAttribute = () => {};
  const camera = new PerspectiveCamera(24, 390 / 844, .01, 200);
  const original = new Vector3(0, 0, 5);
  camera.position.copy(original);
  const target = new Vector3(), ball = new Vector3(-.4, .15, 0);
  const controls = {
    target, enabled: true, enableRotate: true, minPolarAngle: 0, maxPolarAngle: Math.PI,
    update() { camera.lookAt(target); camera.updateMatrixWorld(); },
  };
  controls.update();
  attachCameraIntrinsics(camera, { width: 1920, height: 1080, fx: 2780, fy: 2812, cx: 960, cy: 540 });
  const matrix = camera.projectionMatrix.clone();
  const viewer = { camera, controls, renderer: { domElement: canvas }, forceRenderNextFrame() {} };
  const toggle = replayFocusControl(viewer, ball.toArray());
  const orbit = attachKeyboardOrbit(viewer);
  assert.ok(Math.abs(ball.clone().project(camera).x) > .5);
  assert.equal(toggle(true), true);
  assert.ok(target.equals(ball));
  assert.ok(Math.abs(camera.projectionMatrix.elements[0] / matrix.elements[0] - 1.65) < 1e-9);
  const centered = () => { const p = ball.clone().project(camera); return Math.hypot(p.x, p.y) < 1e-9; };
  assert.ok(centered());
  assert.equal(orbit.orbit('right'), true);
  assert.ok(centered());
  assert.equal(toggle(false), true);
  assert.ok(camera.position.equals(original));
  assert.ok(target.equals(new Vector3()));
  assert.ok(camera.projectionMatrix.equals(matrix));
  orbit.dispose();
});
