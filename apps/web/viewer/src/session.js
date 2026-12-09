import { TransportPlayback } from './transport-playback.js';
import { parseTransport } from './transport-manifest.js';
import { httpUrl, parseManifest } from './scene-manifest.js';
import { TemporalSession } from './temporal-session.js';
import { liveSceneUrl } from './live-model.js';
import { handoffTimeline } from './playback-handoff.js';
import { strictJson } from './strict-json.js';
import { boundedManifest, pendingHoldManifest } from './transport-fetch.js';
import { applyReplayCamera, matchesReplayCamera, validReplayCamera } from './replay-camera.js';

export const CHANNEL = 'rangle-scene-v1';

export { parseManifest };

/** One viewer and one serialized scene mutation; pending seeks retain only the latest index. */
export class SceneSession {
  constructor({ createViewer, frameLoader, fetchManifest = (...args) => globalThis.fetch(...args), notify }) {
    this.createViewer = camera => {
      const viewer = createViewer(camera);
      this.replayViewer = viewer;
      if (this.pendingReplayCamera) {
        applyReplayCamera(viewer, this.pendingReplayCamera);
        this.pendingReplayCamera = undefined;
      }
      return viewer;
    };
    this.frameLoader = frameLoader;
    this.fetchManifest = fetchManifest;
    this.notify = message => {
      const request = this.replayPresentation;
      if (request && message.type === 'ready' && message.presentationId === request.id) {
        this.replayPresentation = undefined;
        if (matchesReplayCamera(request.view, this.temporal?.captureView?.())) {
          message = { ...message, sharedViewDrawn: true };
        }
      }
      notify(message);
    };
    this.abort = new AbortController();
    this.disposed = false;
    this.paused = false;
    this.hasScene = false;
    this.pending = null;
    this.processing = null;
    this.release = null;
  }

  load(source, options = {}) {
    this.liveOptions = options;
    this.source = source;
    this.sourceSha256 = options.sha256;
    return this.initialLoad = this.loadInitial(source);
  }

  async manifestFrom(source, signal) {
    const requested = httpUrl(source);
    const transportSource = this.liveOptions.transportIdentity !== undefined ||
      /^\/manifests\/[A-Za-z0-9_-]{1,64}\/[A-Za-z0-9_-]{1,64}\.json$/.test(requested.pathname);
    let options = transportSource ? { signal, redirect: 'error', credentials: 'omit' } : { signal };
    if (this.liveOptions.live) {
      const checked = liveSceneUrl(source, this.liveOptions.origins, this.liveSession);
      this.liveSession = checked.session;
      options = { ...options, redirect: 'error', credentials: 'omit' };
    }
    const warming = transportSource && !this.liveOptions.live && pendingHoldManifest(requested.href, signal);
    if (warming) {
      const warmed = await warming;
      if (warmed) return parseTransport(warmed, requested.href, this.liveOptions.transportIdentity ?? {});
    }
    const response = await this.fetchManifest(httpUrl(source).href, options);
    if (!response.ok) throw new Error('Manifest request failed');
    if (transportSource && response.url && response.url !== requested.href) throw Error('Transport manifest redirected');
    const json = this.liveOptions.live || transportSource
      ? await boundedManifest(response, signal)
      : strictJson(await response.text());
    const manifest = transportSource || ['rangle-temporal-rgs1-segments-v1', 'rangle-temporal-rgs1'].includes(json?.codec) ?
      parseTransport(json, requested.href, this.liveOptions.transportIdentity ?? {}) : parseManifest(json, response.url || source);
    if (this.liveOptions.live) {
      const model = new URL(manifest.temporal?.url ?? '');
      const expected = new URL('model.rgs', source);
      if (model.href !== expected.href) throw new Error('Untrusted live model');
    }
    return manifest;
  }

  async loadInitial(source) {
    const timeout = setTimeout(() => this.abort.abort(), 15000);
    try {
      this.manifest = await this.manifestFrom(source, this.abort.signal);
      clearTimeout(timeout);
      if (this.disposed) return;
      if (this.manifest.representations) {
        if (this.liveOptions.live) throw Error('LIVE cannot use VOD transport');
        this.temporal = new TransportPlayback({ createViewer: this.createViewer, notify: this.notify,
          fetchAsset: this.fetchManifest, parseScene: parseManifest });
        this.temporal.pause(this.paused);
        await this.temporal.load(this.manifest, { ...this.liveOptions, source });
        return;
      }
      if (this.manifest.camera.replayFocusTrack) throw Error('Replay focus track requires segmented transport');
      const continuity = this.liveOptions.deferFirstFrame ?
        handoffTimeline(this.manifest, { ...this.liveOptions, source }) : null;
      if (this.manifest.temporal) {
        this.temporal = new TemporalSession({ createViewer: this.createViewer, notify: this.notify });
        this.temporal.pause(this.paused);
        await this.temporal.load(this.manifest, { autoplay: this.liveOptions.live,
          strict: this.liveOptions.live, sha256: this.liveOptions.sha256,
          continuity });
        return;
      }
      this.viewer = this.createViewer(this.manifest.camera);
      if (continuity) this.notify({ type: 'prepared', ...continuity });
      else await this.seek(0);
    } catch (error) {
      if (!this.disposed) {
        this.notify({ type: 'error' });
        await this.dispose();
      }
    } finally {
      clearTimeout(timeout);
    }
  }

  replace(source, sha256) {
    if (!this.liveOptions?.live || this.disposed || this.paused) return Promise.resolve(false);
    for (const request of [this.activeReplacement, this.pendingReplacement]) {
      if (request?.source === source && request.sha256 === sha256) return request.promise;
    }
    if (!this.activeReplacement && this.temporal?.initialized &&
        source === this.source && sha256 === this.sourceSha256) return Promise.resolve(true);
    let resolve;
    const request = { source, sha256, promise: new Promise(done => { resolve = done; }), resolve: value => resolve(value) };
    // New revisions replace waiting metadata, never the download/prepare in flight.
    this.pendingReplacement?.resolve(false);
    this.pendingReplacement = request;
    this.drainReplacement();
    return request.promise;
  }

  drainReplacement() {
    if (this.activeReplacement || !this.pendingReplacement || this.disposed || this.paused) return;
    const request = this.activeReplacement = this.pendingReplacement;
    this.pendingReplacement = null;
    void this.replaceActive(request).then(ready => {
      request.resolve(ready);
      if (this.activeReplacement !== request) return;
      this.activeReplacement = null;
      this.drainReplacement();
    });
  }

  async replaceActive({ source, sha256 }) {
    const abort = this.replacementAbort = new AbortController();
    const timeout = setTimeout(() => abort.abort(), 15000);
    abort.signal.addEventListener('abort', () => {
      if (this.replacementAbort === abort) this.temporal?.cancelReplacement();
    });
    try {
      await this.initialLoad;
      if (abort.signal.aborted || this.disposed || !this.temporal) return false;
      const manifest = await this.manifestFrom(source, abort.signal);
      if (abort.signal.aborted || this.disposed) return false;
      clearTimeout(timeout);
      const ready = await this.temporal.replace(manifest, { sha256 });
      if (!ready || abort.signal.aborted || this.disposed) return false;
      this.source = source;
      this.sourceSha256 = sha256;
      this.manifest = manifest;
      return true;
    } catch { return false; }
    finally { clearTimeout(timeout); }
  }

  cancelReplacement() {
    const active = this.activeReplacement;
    this.activeReplacement = null;
    this.pendingReplacement?.resolve(false);
    this.pendingReplacement = null;
    this.replacementAbort?.abort();
    this.temporal?.cancelReplacement();
    active?.resolve(false);
  }

  readyMessage() {
    return { frame: 0, frameCount: this.manifest.frameCount, frameRate: this.manifest.frameRate,
      canPlay: true, playing: this.temporal.clock.playing && !this.temporal.clock.ended && !this.paused };
  }

  present(frame, playing, presentationId, view) {
    if (this.disposed || !Number.isInteger(frame)) return;
    this.pendingReplayCamera = !this.liveOptions?.live &&
      validReplayCamera(view) ? view : undefined;
    this.replayPresentation = this.pendingReplayCamera && Number.isSafeInteger(presentationId)
      ? { id: presentationId, view: this.pendingReplayCamera } : undefined;
    if (this.replayViewer && this.pendingReplayCamera) {
      applyReplayCamera(this.replayViewer, this.pendingReplayCamera);
      this.pendingReplayCamera = undefined;
    }
    if (this.temporal) return this.temporal.present(frame, playing, presentationId);
    return this.seek(frame, { presentationId });
  }

  seek(frame, presentation = null) {
    if (this.temporal) return this.temporal.seek(frame);
    if (this.disposed || !this.viewer || !Number.isInteger(frame)) return Promise.resolve();
    const target = Math.max(0, Math.min(this.manifest.frames.length - 1, frame));
    this.presentation = presentation;
    if (!this.processing && this.loadedFrame === target) {
      if (presentation) this.drawReady(target);
      return Promise.resolve();
    }
    if (this.processing && this.loadingFrame === target && this.pending === null) return this.processing;
    this.pending = target;
    if (this.processing) {
      this.frameLoader.cancel();
      return this.processing;
    }
    this.processing = this.drain().finally(() => { this.processing = null; });
    return this.processing;
  }

  async drain() {
    try {
      while (this.pending !== null && !this.disposed) {
        const frame = this.pending;
        this.pending = null;
        this.loadingFrame = frame;
        this.notify({ type: 'loading', frame });
        let buffer;
        try {
          buffer = await this.frameLoader.load(this.manifest.frames[frame]);
        } catch (error) {
          if (!this.disposed && this.pending !== null && error.name === 'AbortError') continue;
          throw error;
        }
        if (this.disposed) return;
        if (this.pending !== null) continue;
        // Keep the previous scene interactive while the worker prepares data.
        // Capture the most recent camera only when replacing GPU resources.
        const camera = this.captureCamera();
        this.viewer.stop();
        if (this.hasScene) await this.viewer.removeSplatScene(0, false);
        if (this.disposed) return;
        this.hasScene = false;
        // Use the public remove/add lifecycle. The pinned SDK's replace path
        // retains old scene children and races its asynchronous tree build.
        await this.viewer.addSplatBuffers([buffer], [{ splatAlphaRemovalThreshold: 1 }],
          true, false, false);
        if (this.disposed) return;
        this.hasScene = true;
        this.loadedFrame = frame;
        this.restoreCamera(camera);
        if (this.pending !== null) continue;
        if (!this.paused) this.viewer.start();
        this.drawReady(frame);
      }
    } catch (error) {
      if (!this.disposed) {
        this.notify({ type: 'error' });
        await this.dispose();
      }
    }
  }

  drawReady(frame) {
    // A hidden handoff must acknowledge the actual target draw, not a stale canvas.
    this.viewer.updateSplatMesh?.();
    this.viewer.render?.();
    this.notify({ type: 'ready', frame, frameCount: this.manifest.frames.length,
      frameRate: this.manifest.frameRate, attribution: this.manifest.attribution,
      canPlay: false, playing: false, ...this.presentation });
  }

  captureCamera() {
    const { camera, controls } = this.viewer;
    return camera ? { position: camera.position.clone(), quaternion: camera.quaternion.clone(),
      up: camera.up.clone(), target: controls?.target.clone(), fov: camera.fov } : null;
  }

  restoreCamera(saved) {
    if (!saved || !this.viewer.camera) return;
    const { camera, controls } = this.viewer;
    camera.position.copy(saved.position);
    camera.quaternion.copy(saved.quaternion);
    camera.up.copy(saved.up);
    camera.fov = saved.fov;
    camera.updateProjectionMatrix();
    if (saved.target && controls) controls.target.copy(saved.target);
    controls?.update();
  }

  pause(paused) {
    if (this.disposed || this.paused === paused) return;
    this.paused = paused;
    if (paused && this.liveOptions?.live) this.cancelReplacement();
    if (this.temporal) return this.temporal.pause(paused);
    if (!this.viewer) return;
    if (paused) this.viewer.stop();
    else if (this.hasScene && !this.processing) this.viewer.start();
  }

  dispose() {
    if (this.release) return this.release;
    this.disposed = true;
    this.pending = null;
    this.pendingReplayCamera = undefined;
    this.replayPresentation = undefined;
    this.replayViewer = null;
    this.abort.abort();
    this.cancelReplacement();
    this.frameLoader.dispose();
    this.viewer?.stop();
    this.release = Promise.resolve().then(() => this.temporal ? this.temporal.dispose() : this.viewer?.dispose()).catch(() => {});
    return this.release;
  }

  get holdsSharedFrame() { return this.temporal?.frozenFrame !== undefined; }
  togglePlayback() { this.temporal?.togglePlayback(); }

  capturePlayback() {
    const view = this.liveOptions?.live ? null : this.temporal?.captureView?.();
    return { positionSeconds: this.temporal ? this.temporal.position : (this.loadedFrame ?? 0) / this.manifest.frameRate,
      playing: this.temporal ? this.temporal.clock.playing : false,
      ...(view ? { view } : {}) };
  }

  async captureForShare() {
    const { positionSeconds, playing, view } = this.capturePlayback();
    const moment = { positionSeconds, playing };
    if (!view || playing || !this.temporal?.drawPausedCamera) return view ? { ...moment, view } : moment;
    if (await this.temporal.drawPausedCamera()) {
      const drawn = this.capturePlayback();
      if (drawn.positionSeconds === positionSeconds && !drawn.playing) return drawn;
    }
    return moment;
  }

  async captureReplayImage(positionMicros, view) {
    if (this.liveOptions?.live || !this.liveOptions?.transportIdentity ||
        !this.temporal?.scene?.attribution || !validReplayCamera(view) ||
        !Number.isSafeInteger(positionMicros) || positionMicros < 0) return null;
    const matches = () => {
      const moment = this.capturePlayback();
      return !moment.playing && Math.round(moment.positionSeconds * 1e6) === positionMicros &&
        matchesReplayCamera(view, moment.view);
    };
    if (!matches() || !await this.temporal.drawPausedCamera() || !matches()) return null;

    const source = this.replayViewer?.renderer?.domElement;
    if (!source?.width || !source.height) return null;
    const scale = Math.min(1, 1920 / Math.max(source.width, source.height));
    const canvas = document.createElement('canvas');
    canvas.width = Math.round(source.width * scale);
    const height = Math.round(source.height * scale);
    const font = Math.max(12, Math.round(canvas.width / 62));
    const inset = Math.round(font * .8);
    const context = canvas.getContext('2d', { alpha: false });
    if (!context) return null;
    context.font = `${font}px sans-serif`;
    const { label, license, source: url } = this.temporal.scene.attribution;
    const seconds = (positionMicros / 1e6).toFixed(2);
    const lines = [];
    const width = canvas.width - 2 * inset;
    for (const text of [`RANGLE  ${seconds}s`, `${label} (${license})`, url]) {
      let line = '';
      for (const character of text) {
        if (line && context.measureText(line + character).width > width) {
          const space = line.lastIndexOf(' ');
          if (space > 0) {
            lines.push(line.slice(0, space));
            line = line.slice(space + 1);
          } else {
            lines.push(line);
            line = '';
          }
        }
        line += character;
      }
      lines.push(line);
    }
    const lineHeight = Math.ceil(font * 1.4);
    canvas.height = height + inset * 2 + lineHeight * lines.length;
    context.drawImage(source, 0, 0, canvas.width, height);
    context.fillStyle = '#1a1715';
    context.fillRect(0, height, canvas.width, canvas.height - height);
    context.fillStyle = '#fff7ed';
    context.font = `${font}px sans-serif`;
    lines.forEach((line, index) => context.fillText(line, inset, height + inset + font + index * lineHeight));
    return new Promise(resolve => canvas.toBlob(resolve, 'image/png'));
  }
}
