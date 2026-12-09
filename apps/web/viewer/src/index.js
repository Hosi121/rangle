import { attachReferenceSampling } from './reference-sampling.js';
import { attachCameraIntrinsics } from './camera-intrinsics.js';
import { attachKeyboardOrbit } from './camera-keyboard.js';
import { replayFocusControl, timedReplayFocus } from './replay-focus.js';
import { replayFraming } from './replay-framing.js';
import { Viewer, SceneRevealMode, RenderMode } from '@mkkellogg/gaussian-splats-3d';
import { CHANNEL, SceneSession } from './session.js';
import { FrameLoader } from './frame-loader.js';

let session;
let cameraOrbit;
let cameraFocus;
let cameraFraming;
const motionNotice = document.getElementById('motion-notice');
const send = (message) => window.parent.postMessage(JSON.stringify({ channel: CHANNEL, ...message }), location.origin);
window.addEventListener('message', async (event) => {
  if (event.origin !== location.origin || event.source !== window.parent || typeof event.data !== 'string') return;
  let message;
  try { message = JSON.parse(event.data); } catch { return; }
  if (message.channel !== CHANNEL) return;
  if (message.type === 'dispose') {
    await session?.dispose();
    send({ type: 'disposed' });
  } else if (message.type === 'load' && !session) {
    session = new SceneSession({
      frameLoader: new FrameLoader(),
      notify: (message) => {
        cameraFocus?.update?.(message);
        if (message.type === 'ready') cameraFraming?.publish();
        if (motionNotice && (message.type === 'loading' || message.type === 'ready' || message.type === 'error')) {
          const text = message.resumeMotion ? '再生を読み込み中' :
            message.motionFailed ? '再生できませんでした。もう一度、再生を押してください。' : '';
          motionNotice.textContent = text;
          motionNotice.hidden = !text;
        }
        send(message);
      },
      createViewer: (camera) => {
        let viewport;
        if (camera.referenceImageWidth !== undefined) {
          const aspect = camera.referenceImageWidth / camera.referenceImageHeight;
          viewport = document.createElement('div');
          Object.assign(viewport.style, { position: 'absolute', inset: '0', margin: 'auto',
            width: `min(100vw, ${100 * aspect}vh)`, height: `min(100vh, ${100 / aspect}vw)` });
          document.body.append(viewport);
        }
        const viewer = new Viewer({
          rootElement: viewport,
          cameraUp: camera.up, initialCameraPosition: camera.position, initialCameraLookAt: camera.lookAt,
          sharedMemoryForWorkers: false, gpuAcceleratedSort: false,
          sphericalHarmonicsDegree: 0, sceneRevealMode: SceneRevealMode.Instant,
          renderMode: RenderMode.OnChange,
        });
        viewer.camera.fov = camera.fovYDegrees;
        const releaseIntrinsics = attachCameraIntrinsics(viewer.camera, camera.intrinsics);
        viewer.camera.updateProjectionMatrix();
        const releaseSampling = attachReferenceSampling(viewer, camera.referenceImageHeight);
        const framing = !message.live && message.transportIdentity && camera.intrinsics
          ? replayFraming(viewer, camera.intrinsics, send) : undefined;
        cameraFraming = framing;
        const orbit = cameraOrbit = attachKeyboardOrbit(viewer,
          message.live ? undefined : () => send({ type: 'cameraOrbited' }));
        if (orbit.tracksOrbit) send({ type: 'orbitTrackingAvailable' });
        const focus = message.live ? undefined :
          camera.replayFocusTrack ? timedReplayFocus(viewer, camera.replayFocusTrack, send) :
          camera.replayFocus ? { set: replayFocusControl(viewer, camera.replayFocus) } : undefined;
        cameraFocus = focus;
        if (focus && !camera.replayFocusTrack) send({ type: 'replayFocusAvailable' });
        const dispose = viewer.dispose.bind(viewer);
        viewer.dispose = () => {
          if (cameraOrbit === orbit) cameraOrbit = undefined;
          if (cameraFocus === focus) cameraFocus = undefined;
          if (cameraFraming === framing) cameraFraming = undefined;
          framing?.dispose();
          orbit.dispose();
          releaseSampling();
          releaseIntrinsics();
          try { return dispose(); } finally { viewport?.remove(); }
        };
        return viewer;
      },
    });
    await session.load(message.url, { live: message.live === true,
      origins: Array.isArray(message.origins) ? message.origins : [], sha256: message.sha256,
      deferFirstFrame: message.deferFirstFrame === true, previewUrl: message.previewUrl,
      mapping: message.mapping, replayStartup: message.replayStartup, transportIdentity: message.transportIdentity });
  } else if (message.type === 'cancelReplace') {
    session?.cancelReplacement();
  } else if (message.type === 'replace' && Number.isSafeInteger(message.requestId)) {
    const active = session;
    const ready = await active?.replace(message.url, message.sha256);
    if (session === active) send({ type: ready ? 'modelReady' : 'replaceError',
      requestId: message.requestId, url: message.url, ...(ready ? active.readyMessage() : {}) });
  } else if (message.type === 'seek') {
    cameraFocus?.reset?.();
    await session?.seek(message.frame);
  } else if (message.type === 'present' && Number.isSafeInteger(message.presentationId)) {
    cameraOrbit?.stopTrackingInput();
    cameraFraming?.set(false);
    cameraFocus?.reset?.();
    session?.present(message.frame, message.playing, message.presentationId, message.view);
  } else if (message.type === 'capturePlayback' && Number.isSafeInteger(message.captureId) && session) {
    const snapshot = message.forShare === true ? await session.captureForShare() : session.capturePlayback();
    send({ type: 'captured', captureId: message.captureId, ...snapshot });
  } else if (message.type === 'captureImage' && Number.isSafeInteger(message.imageId) && session) {
    const image = await session.captureReplayImage(message.positionMicros, message.view).catch(() => null);
    const url = image ? URL.createObjectURL(image) : null;
    if (url) setTimeout(() => URL.revokeObjectURL(url), 30000);
    send({ type: 'capturedImage', imageId: message.imageId, url });
  } else if (message.type === 'togglePlayback') {
    if (!session?.holdsSharedFrame) cameraFocus?.reset?.();
    session?.togglePlayback();
  } else if (message.type === 'orbit' && !document.hidden) {
    cameraOrbit?.orbit(message.direction);
  } else if (message.type === 'orbitDrag' && !document.hidden) {
    cameraOrbit?.orbitFromDrag(message.dx, message.dy);
  } else if (message.type === 'replayFocus' && !document.hidden && typeof message.focused === 'boolean') {
    cameraOrbit?.stopTrackingInput();
    cameraFraming?.set(false);
    cameraFocus?.set(message.focused);
    cameraFraming?.publish();
  } else if (message.type === 'replayFraming' && !document.hidden && typeof message.wide === 'boolean') {
    cameraFraming?.set(message.wide);
  } else if (message.type === 'pause') {
    cameraOrbit?.stopTrackingInput();
    session?.pause(true);
  } else if (message.type === 'resume') {
    session?.pause(false);
  }
});
document.addEventListener('visibilitychange', () => {
  if (document.hidden) cameraOrbit?.stopTrackingInput();
  session?.pause(document.hidden);
});
window.addEventListener('pagehide', () => { void session?.dispose(); });
send({ type: 'boot' });
