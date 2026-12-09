export function validReplayCamera(values) {
  if (!Array.isArray(values) || values.length !== 10 ||
      !values.every(value => Number.isFinite(value) && Math.abs(value) <= 1e6) ||
      values[9] < .25 || values[9] > 4) return false;
  const [x, y, z, tx, ty, tz, ux, uy, uz] = values;
  const dx = x - tx, dy = y - ty, dz = z - tz;
  const crossX = dy * uz - dz * uy;
  const crossY = dz * ux - dx * uz;
  const crossZ = dx * uy - dy * ux;
  return crossX * crossX + crossY * crossY + crossZ * crossZ >= 1e-12;
}

export function captureReplayCamera(camera, target) {
  if (!camera || !target) return null;
  const values = [...camera.position.toArray(), ...target.toArray(), ...camera.up.toArray(), camera.zoom];
  return validReplayCamera(values) ? values : null;
}

export function applyReplayCamera(viewer, values) {
  const { camera, controls } = viewer;
  if (!controls || !validReplayCamera(values)) return false;
  camera.position.fromArray(values);
  controls.target.fromArray(values, 3);
  camera.up.fromArray(values, 6).normalize();
  camera.zoom = values[9];
  controls.update();
  camera.updateProjectionMatrix();
  viewer.forceRenderNextFrame();
  return true;
}

export function matchesReplayCamera(expected, drawn) {
  if (!validReplayCamera(expected) || !validReplayCamera(drawn)) return false;
  const expectedUp = Math.hypot(...expected.slice(6, 9));
  const drawnUp = Math.hypot(...drawn.slice(6, 9));
  return expected.every((value, index) => {
    if (index >= 6 && index < 9) {
      return Math.abs(value / expectedUp - drawn[index] / drawnUp) < .0001;
    }
    return Math.abs(value - drawn[index]) < .0001;
  });
}
