import { Vector3 } from 'three';

const replayZoom = 1.65;

/** Aim at the authored play in world space so it remains the orbit center. */
export function replayFocusControl(viewer, coordinates, { upperFrame = 0 } = {}) {
  const point = new Vector3(...coordinates);
  let wide;
  return focused => {
    const { camera, controls } = viewer;
    if (!controls || (focused && !controls.enabled) || focused === Boolean(wide)) return false;
    if (focused) {
      const distance = camera.position.distanceTo(point);
      if (!Number.isFinite(distance)) return false;
      wide = { position: camera.position.clone(), target: controls.target.clone(),
        up: camera.up.clone(), zoom: camera.zoom };
      if (distance <= camera.near) {
        camera.position.copy(point).sub(camera.getWorldDirection(new Vector3())
          .multiplyScalar(Math.max(camera.near * 2, wide.position.distanceTo(wide.target))));
      }
      controls.target.copy(point);
      if (upperFrame) {
        const offset = distance * Math.tan(camera.fov * Math.PI / 360) * upperFrame / replayZoom;
        controls.target.addScaledVector(camera.up.clone().normalize(), -offset);
      }
      camera.zoom = replayZoom;
    } else {
      camera.position.copy(wide.position);
      controls.target.copy(wide.target);
      camera.up.copy(wide.up);
      camera.zoom = wide.zoom;
      wide = undefined;
    }
    controls.update();
    camera.updateProjectionMatrix();
    viewer.forceRenderNextFrame();
    return true;
  };
}

/** A timed focus applies to one displayed, paused frame. */
export function timedReplayFocus(viewer, track, notify) {
  let frameRate, frame, toggle, focused = false;
  let previousAvailable = false, previousFocused = false;
  function publish() {
    const available = Boolean(toggle);
    if (available === previousAvailable && focused === previousFocused) return;
    previousAvailable = available;
    previousFocused = focused;
    notify({ type: 'replayFocusState', available, focused });
  }
  function changeFrame(next, keepCamera = false) {
    if (frame === next) return;
    if (focused && !keepCamera) toggle(false);
    focused = false;
    frame = next;
    const point = track.positions[next - track.firstFrame];
    toggle = point ? replayFocusControl(viewer, point, { upperFrame: .55 }) : undefined;
    publish();
  }
  return {
    reset() { changeFrame(undefined); },
    set(next) {
      if (!toggle?.(next)) return;
      focused = next;
      publish();
    },
    update(message) {
      if (message.type === 'loading' || message.type === 'error') {
        changeFrame(undefined, message.resumeMotion === true);
      } else if (message.type === 'ready') {
        frameRate = message.frameRate;
        changeFrame(message.playing ? undefined : message.frame);
      } else if (message.type === 'playback' && frameRate) {
        changeFrame(message.playing ? undefined : Math.round(message.positionSeconds * frameRate));
      }
    },
  };
}
