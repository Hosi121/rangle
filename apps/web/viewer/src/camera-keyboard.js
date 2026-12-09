import { Quaternion, Spherical, Vector3 } from 'three';

const angleStep = Math.PI / 36;
const yUp = new Vector3(0, 1, 0);
const orbitAngles = new Map([
  ['left', [-angleStep, 0]],
  ['right', [angleStep, 0]],
  ['up', [0, -angleStep]],
  ['down', [0, angleStep]],
]);

export function attachKeyboardOrbit(viewer, onOrbit) {
  const canvas = viewer.renderer.domElement;
  canvas.tabIndex = 0;
  canvas.setAttribute('role', 'region');
  canvas.setAttribute('aria-label', '自由視点の3D映像。矢印キーで視点を回転');
  canvas.setAttribute('aria-keyshortcuts', 'ArrowLeft ArrowRight ArrowUp ArrowDown');

  const offset = new Vector3(), up = new Vector3();
  const toYUp = new Quaternion(), spherical = new Spherical();
  const controls = viewer.controls;
  const original = new Vector3(), current = new Vector3();
  const direction = out => out.copy(viewer.camera.position).sub(controls.target).normalize();
  const threshold = Math.cos(Math.PI / 360);
  let tracking = Boolean(onOrbit && controls?.addEventListener);
  const start = () => direction(original);
  const end = () => original.set(0, 0, 0);
  const stop = () => {
    if (!tracking) return;
    tracking = false;
    controls.removeEventListener('start', start);
    controls.removeEventListener('change', detect);
    controls.removeEventListener('end', end);
  };
  const detectFrom = baseline => {
    if (!tracking || !baseline.lengthSq() || !direction(current).lengthSq() ||
        baseline.dot(current) >= threshold) return;
    stop();
    onOrbit();
  };
  const detect = () => detectFrom(original);
  const tracksOrbit = tracking;
  if (tracking) {
    controls.addEventListener('start', start);
    controls.addEventListener('change', detect);
    controls.addEventListener('end', end);
  }
  const bridgeOriginal = new Vector3();
  const rotate = (theta, phi) => {
    const { camera, controls } = viewer;
    if (!controls?.enabled || !controls.enableRotate) return false;

    toYUp.setFromUnitVectors(up.copy(camera.up).normalize(), yUp);
    offset.copy(camera.position).sub(controls.target).applyQuaternion(toYUp);
    spherical.setFromVector3(offset);
    spherical.theta += theta;
    spherical.phi = Math.max(controls.minPolarAngle,
      Math.min(controls.maxPolarAngle, spherical.phi + phi));
    spherical.makeSafe();
    offset.setFromSpherical(spherical).applyQuaternion(toYUp.invert());
    if (tracking && !bridgeOriginal.lengthSq()) direction(bridgeOriginal);
    camera.position.copy(controls.target).add(offset);
    controls.update();
    viewer.forceRenderNextFrame();
    detectFrom(bridgeOriginal);
    return true;
  };
  const orbit = direction => {
    const angles = orbitAngles.get(direction);
    return angles ? rotate(...angles) : false;
  };
  const orbitFromDrag = (dx, dy) => {
    const height = viewer.controls?.domElement?.clientHeight ?? canvas.clientHeight;
    if (!(height > 0) || !Number.isFinite(dx) || !Number.isFinite(dy) || (!dx && !dy)) {
      return false;
    }
    const scale = -2 * Math.PI * (viewer.controls?.rotateSpeed ?? 1) / height;
    const limit = delta => Math.max(-height, Math.min(height, delta));
    return rotate(limit(dx) * scale, limit(dy) * scale);
  };
  const onKeyDown = event => {
    if (!event.key.startsWith('Arrow') || event.defaultPrevented ||
        event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
    if (!orbit(event.key.slice(5).toLowerCase())) return;
    event.preventDefault();
    // The viewer also registers window-level arrows for pan and camera roll.
    event.stopPropagation();
  };
  canvas.addEventListener('keydown', onKeyDown);
  return {
    orbit, orbitFromDrag, tracksOrbit,
    stopTrackingInput() { end(); bridgeOriginal.set(0, 0, 0); },
    dispose() { stop(); canvas.removeEventListener('keydown', onKeyDown); },
  };
}
