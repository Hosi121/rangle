const minimumZoom = .25; // The lower bound in shared replay links.

/** Change the projection scale without moving the camera or orbit center. */
export function replayFraming(viewer, intrinsics, notify) {
  const { camera, rootElement } = viewer;
  const sourceAspect = intrinsics.width / intrinsics.height;
  let previousZoom;
  let reported;
  const fitZoom = () => {
    const width = rootElement.clientWidth;
    const height = rootElement.clientHeight;
    if (!(width > 0 && height > 0)) return 1;
    return Math.max(minimumZoom, Math.min(1, width / height / sourceAspect));
  };
  const canWiden = () => fitZoom() < Math.min(1, camera.zoom) - .02;
  const publish = () => {
    const state = previousZoom !== undefined ? true : canWiden() ? false : null;
    if (state === reported) return;
    reported = state;
    notify({ type: 'replayFramingState', wide: state });
  };
  const apply = zoom => {
    camera.zoom = zoom;
    camera.updateProjectionMatrix();
    viewer.forceRenderNextFrame();
  };
  const set = wide => {
    if (wide && previousZoom === undefined && canWiden()) {
      previousZoom = camera.zoom;
      apply(fitZoom());
    } else if (!wide && previousZoom !== undefined) {
      const zoom = previousZoom;
      previousZoom = undefined;
      apply(zoom);
    }
    publish();
  };
  const observer = new ResizeObserver(() => {
    if (previousZoom !== undefined) {
      const next = Math.min(previousZoom, fitZoom());
      if (camera.zoom !== next) apply(next);
    }
    publish();
  });
  observer.observe(rootElement);
  return { set, publish, dispose: () => observer.disconnect() };
}
