import { TemporalSession } from './temporal-session.js';
import { TransportABR, defaultABR } from './transport-abr.js';
import { PlaybackClock } from './playback-clock.js';
import { handoffFrame, handoffTimeline, predictedHandoff } from './playback-handoff.js';
import { pausedReplayModels } from './paused-share-model.js';
import { publicSegmentCache, segmentCacheAge } from './segment-cache.js';
import { temporalHeader } from './temporal-codec.js';
import { MAX_PREWARM_SEGMENT_BYTES, readTransportAsset, readTransportScene, takePausedTransfer,
  verifySegment, withPublicSegmentLock } from './transport-fetch.js';

/** One current mesh and one next segment; no history-sized decoded cache. */
export class TransportPlayback {
  constructor({ createViewer, notify, fetchAsset = (...args) => fetch(...args), parseScene,
    createTemporal = options => new TemporalSession(options), requestFrame = cb => requestAnimationFrame(cb),
    cancelFrame = id => cancelAnimationFrame(id), abrConfig = {}, transferTimeoutMs = 60000,
    segmentCache = publicSegmentCache, applicationOrigin = globalThis.location?.origin }) {
    Object.assign(this, { createViewer, notify, fetchAsset, parseScene, createTemporal, requestFrame, cancelFrame, abrConfig, transferTimeoutMs, segmentCache, applicationOrigin });
    this.paused = false; this.disposed = false; this.epoch = 0; this.inits = new Map(); this.index = -1;
    this.position = 0; this.currentId = ''; this.abort = new AbortController();
  }
  read(url, size, signal, options) {
    return readTransportAsset(this.fetchAsset, url, size, signal, { ...options, timeoutMs: this.transferTimeoutMs });
  }
  async acquirePaused(frame, signal) {
    const paused = this.startupPauses?.get(frame);
    if (!paused) return null;
    const early = this.firstTransfer?.pausedFrame === frame ? this.firstTransfer : null;
    if (!early) this.cancelFirstTransfer();
    const { segment, representation: r } = paused;
    try {
      const bytes = await (early?.promise ?? this.readPausedSegment(segment, signal));
      signal.throwIfAborted();
      const header = temporalHeader(bytes.buffer);
      if (header.frameCount !== this.scene.frameCount ||
          header.frameRate !== Math.fround(this.frameRate)) throw Error('Paused model timeline mismatch');
      return { r, segment, bytes: bytes.buffer, scene: { ...this.scene, temporal: { url: segment.url } },
        pausedFrame: frame };
    } catch {
      signal.throwIfAborted();
      if (early && this.firstTransfer === early) this.cancelFirstTransfer();
      this.startupPauses.delete(frame);
      return null;
    }
  }
  async readPausedSegment(segment, signal) {
    const warmed = await takePausedTransfer(segment, signal);
    if (warmed && await verifySegment(segment, warmed, signal)) return warmed;
    const bytes = await this.read(segment.url, segment.size_bytes, signal, { cache: 'default' });
    if (!await verifySegment(segment, bytes, signal)) throw Error('Paused model hash mismatch');
    return bytes;
  }
  async init(r, signal) {
    if (this.inits.has(r.id)) return this.inits.get(r.id);
    const scene = await readTransportScene(r, this.manifest.codec, signal, this.read.bind(this), this.parseScene);
    if (this.scene && (scene.frameCount !== this.scene.frameCount || scene.frameRate !== this.scene.frameRate ||
        JSON.stringify(scene.camera) !== JSON.stringify(this.scene.camera) || JSON.stringify(scene.attribution) !== JSON.stringify(this.scene.attribution))) throw Error('Transport scene changed across quality');
    this.inits.set(r.id, scene); return scene;
  }
  async acquire(index, bufferSeconds, signal) {
    const decision = this.abr.select({ segmentIndex: index, currentId: this.currentId, bufferSeconds, initCached: new Set(this.inits.keys()) });
    const r = decision.representation, scene = await this.init(r, signal), segment = r.segments[index];
    signal.throwIfAborted();
    const first = this.firstTransfer;
    if (first && first.segment !== segment) this.cancelFirstTransfer();
    const bytes = first?.segment === segment ? await first.promise : await this.readSegment(segment, signal);
    signal.throwIfAborted();
    return { decision, r, scene: { ...scene, temporal: { url: segment.url } }, segment, bytes: bytes.buffer };
  }
  readSegment(segment, signal) {
    const read = () => this.acquireSegment(segment, signal);
    return (segment.index === 0 || this.index < 0) && this.segmentCache === publicSegmentCache
      ? withPublicSegmentLock(segment, signal, read) : read();
  }
  startFirstTransfer(segment, pausedFrame) {
    const controller = new AbortController();
    const promise = pausedFrame === undefined
      ? this.readSegment(segment, controller.signal) : this.readPausedSegment(segment, controller.signal);
    // An exact frame still has to be requested. Keep early rejection handled
    // until that request consumes the same transfer or the viewer is closed.
    promise.catch(() => {});
    this.firstTransfer = { segment, pausedFrame, controller, promise };
  }
  cancelFirstTransfer() {
    this.firstTransfer?.controller.abort();
    this.firstTransfer = null;
  }
  async acquireSegment(segment, signal) {
    let bytes = await this.segmentCache?.get(segment, signal);
    if (bytes && !await verifySegment(segment, bytes, signal)) { await this.segmentCache.remove(segment, signal); bytes = null; }
    const cacheHit = !!bytes;
    if (!cacheHit) {
      let expiresAt = 0;
      const started = performance.now();
      bytes = await this.read(segment.url, segment.size_bytes, signal, { onResponse: response => {
        const receivedAt = Date.now(), delay = (performance.now() - started) / 1000;
        expiresAt = receivedAt + Math.floor(segmentCacheAge(response, delay, receivedAt) * 1000);
      } });
      const seconds = (performance.now() - started) / 1000;
      if (!await verifySegment(segment, bytes, signal)) throw Error('Transport segment hash mismatch');
      await this.segmentCache?.put(segment, bytes, signal, expiresAt);
      signal.throwIfAborted();
      if (Number.isFinite(seconds) && seconds > 0) this.abr.observe({ bytes: bytes.length, seconds });
    }
    return bytes;
  }
  async load(manifest, options = {}) {
    this.manifest = manifest;
    let abrConfig = this.abrConfig;
    if (manifest.codec === 'rangle-temporal-rgs1-segments-v1' && manifest.representations.length > 1) {
      // VOD keeps one future segment. A one-second segment has slightly less
      // than one second left as soon as its clock starts, even on a fast link.
      const segmentSeconds = manifest.representations[0].segments[0].duration_seconds;
      const startupBuffer = Math.min(defaultABR.startupBuffer, segmentSeconds / 2);
      abrConfig = { startupBuffer, ...abrConfig };
    }
    this.abr = new TransportABR(manifest, abrConfig);
    try {
      if (options.deferFirstFrame) {
        const { representation } = this.abr.select({ segmentIndex: 0 });
        const preparing = this.init(representation, this.abort.signal);
        const { segments } = representation;
        const legacy = manifest.codec === 'rangle-temporal-rgs1' && segments.length === 1;
        const connection = globalThis.navigator?.connection;
        const canPredict = !connection?.saveData && !['2g', 'slow-2g'].includes(connection?.effectiveType);
        const predicted = predictedHandoff(segments, options, legacy);
        const startup = options.replayStartup;
        const hasPauseHint = startup?.pausedModel || (predicted && startup?.pausedReplays?.[predicted.frame]);
        const pauseContext = { manifest, representation, applicationOrigin: this.applicationOrigin,
          maxDecodedBytes: this.abr.config.maxDecodedBytes };
        if (!this.paused) {
          if (hasPauseHint && canPredict && predicted) {
            // Fetch against the published preview clock. Confirm the actual scene clock before use.
            const candidate = pausedReplayModels(startup, { ...pauseContext, mapping: options.mapping,
              scene: { frameRate: startup.frameRate, frameCount: predicted.framesPerSegment } }).get(predicted.frame);
            if (candidate) this.startFirstTransfer(candidate.segment, candidate.frame);
          } else if (!hasPauseHint && legacy) {
            this.startFirstTransfer(segments[0]);
          } else if (!hasPauseHint && canPredict && predicted &&
                     segments[predicted.index].size_bytes <= MAX_PREWARM_SEGMENT_BYTES) {
            this.startFirstTransfer(segments[predicted.index]);
          }
        }
        const scene = await preparing;
        if (this.disposed) return;
        this.setTimeline(scene, representation);
        const timeline = handoffTimeline({ ...scene, frameCount: this.frameCount },
          { ...options, source: this.sceneSource });
        this.startupPauses = pausedReplayModels(startup, { ...pauseContext, scene, mapping: timeline.mapping });
        if (this.firstTransfer && predicted && (!legacy || this.firstTransfer.pausedFrame !== undefined)) {
          const frame = timeline.mapping && handoffFrame(startup.positionMicros,
            timeline.mapping, this.frameRate, this.frameCount);
          const { segment, pausedFrame } = this.firstTransfer;
          const confirmed = this.startupPauses.get(frame)?.segment;
          const matches = frame !== null && (pausedFrame === undefined
            ? Math.floor(frame / scene.frameCount) === predicted.index
            : frame === pausedFrame && confirmed?.url === segment.url && confirmed.sha256 === segment.sha256 &&
              confirmed.size_bytes === segment.size_bytes);
          if (!matches) this.cancelFirstTransfer();
        }
        this.notify({ type: 'prepared', ...timeline });
        return;
      }
      const first = await this.acquire(0, 0, this.abort.signal);
      if (this.disposed) return;
      this.setTimeline(first.scene, first.r);
      await this.mountFirst(first, 0);
      if (!this.disposed) this.ready(0);
    } catch (error) { if (!this.disposed) { this.notify({ type: 'error' }); await this.dispose(); } }
  }
  setTimeline(scene, representation) {
    this.scene = scene; this.sceneSource = representation.init_url;
    this.frameRate = scene.frameRate; this.frameCount = scene.frameCount * representation.segments.length;
    if (!Number.isSafeInteger(this.frameCount)) throw Error('Invalid transport frame count');
    const track = scene.camera.replayFocusTrack;
    if (track && track.firstFrame + track.positions.length > this.frameCount) throw Error('Replay focus outside transport timeline');
    this.clock = new PlaybackClock(this.frameCount, this.frameRate);
    this.clock.suspend(this.paused);
  }
  mountFirst(asset, localFrame) {
    this.temporal = this.createTemporal({ createViewer: this.createViewer, notify: message => this.localMessage(message) });
    this.temporal.togglePlayback = () => this.togglePlayback();
    this.temporal.pause(this.paused);
    this.mounting = this.temporal.load(asset.scene, { strict: true, initialFrame: localFrame,
      sha256: asset.segment.sha256, bytes: asset.bytes }).then(() => {
      if (this.disposed) return;
      this.index = asset.segment.index; this.currentId = asset.r.id;
      this.frozenFrame = asset.pausedFrame;
      this.schedule();
    }).finally(() => { this.mounting = null; });
    return this.mounting;
  }
  localMessage(message) {
    if (message.type === 'error' && !this.disposed) { this.notify(message); void this.dispose(); }
  }
  ready(frame, presentationId, { motionFailed = false, motionDrawn = false } = {}) {
    this.notify({ type: 'ready', frame, frameRate: this.frameRate, frameCount: this.frameCount,
      attribution: this.scene.attribution, canPlay: true, playing: this.clock.playing,
      ...(this.frozenFrame !== undefined ? { pausedShare: true } : {}),
      ...(motionFailed ? { motionFailed: true } : {}),
      ...(motionDrawn ? { motionDrawn: true } : {}),
      ...(presentationId === undefined ? {} : { presentationId }) });
  }
  cancelPrefetch() {
    this.pending?.controller.abort();
    this.pending = null;
  }
  prefetch() {
    if (this.paused || this.disposed || this.switching || this.pending || this.index < 0 ||
        this.frozenFrame !== undefined) return;
    const segmentCount = this.manifest.representations[0].segments.length;
    if (segmentCount < 2) return;
    const boundary = this.index + 1;
    const next = boundary % segmentCount;
    const remaining = Math.max(0, boundary * this.scene.frameCount / this.frameRate - this.clock.value());
    const controller = new AbortController();
    const current = this.manifest.representations.find(r => r.id === this.currentId);
    const promise = this.acquire(next, remaining, controller.signal).then(asset => {
      controller.signal.throwIfAborted();
      if (current.peak_decoded_bytes + asset.r.peak_decoded_bytes <= this.abr.config.maxDecodedBytes) {
        asset.activate = this.temporal.prepareNext?.(asset.scene,
          { sha256: asset.segment.sha256, bytes: asset.bytes, signal: controller.signal });
      }
      return asset;
    });
    this.pending = { index: next, controller, promise };
    // Keep rejection handled while this one bounded candidate waits for use.
    this.pending.promise.catch(() => {});
  }
  async show(frame, playing, presentationId, automatic = false) {
    if (!this.clock || this.disposed || !Number.isInteger(frame)) return;
    frame = Math.max(0, Math.min(this.frameCount - 1, Math.floor(frame)));
    const epoch = ++this.epoch, index = Math.floor(frame / this.scene.frameCount), local = frame % this.scene.frameCount;
    const changing = index !== this.index || this.frozenFrame !== undefined;
    const holdClock = changing || !automatic;
    this.switchAbort?.abort();
    const controller = this.switchAbort = new AbortController();
    let cancelAdoptedPrefetch, upgrading = false;
    const active = () => !this.disposed && epoch === this.epoch && !controller.signal.aborted && !this.paused;
    if (holdClock) { this.clock.seek(frame / this.frameRate); this.clock.suspend(true); }
    this.switching = true;
    if (holdClock) this.notify({ type: 'loading', frame,
      ...(this.frozenFrame !== undefined && (playing === true || frame !== this.frozenFrame)
        ? { resumeMotion: true } : {}) });
    try {
      if (this.mounting) await this.mounting;
      if (!active()) return;
      if (this.index < 0) {
        const paused = playing === false ? await this.acquirePaused(frame, controller.signal) : null;
        const asset = paused ?? await this.acquire(index, 0, controller.signal);
        if (!active()) return;
        this.firstTransfer = null;
        await this.mountFirst(asset, local);
      } else {
        upgrading = this.frozenFrame !== undefined && (playing === true || this.frozenFrame !== frame);
        if (index !== this.index || upgrading) {
          let asset;
          if (this.pending?.index === index) {
            const pending = this.pending;
            asset = await pending.promise;
            if (!active()) return;
            this.pending = null;
            cancelAdoptedPrefetch = () => pending.controller.abort();
            controller.signal.addEventListener('abort', cancelAdoptedPrefetch, { once: true });
          } else {
            this.cancelPrefetch();
            asset = await this.acquire(index, 0, controller.signal);
          }
          if (!active()) return;
          this.temporal.userPaused = true;
          const replaced = await (asset.activate ? asset.activate(local) : this.temporal.replace(asset.scene,
            { sha256: asset.segment.sha256, bytes: asset.bytes, initialFrame: local, signal: controller.signal }));
          if (!replaced) throw Error('Transport model replacement failed');
          if (!active()) return;
          this.index = index; this.currentId = asset.r.id;
          this.frozenFrame = undefined;
        } else {
          await this.temporal.seek(local);
          if (!active()) return;
          if (!automatic) { this.temporal.viewer?.updateSplatMesh(); this.temporal.viewer?.render(); }
        }
      }
      if (!active()) return;
      if (holdClock) this.clock.seek(frame / this.frameRate);
      if (typeof playing === 'boolean') this.clock.playing = playing;
      this.position = frame / this.frameRate; this.lastFrame = frame;
      this.initialPresentation = null;
      if (!automatic || changing) {
        this.notifyPlayback();
        this.ready(frame, presentationId, { motionDrawn: upgrading });
      }
    } catch (error) {
      if (active()) {
        if (upgrading && this.frozenFrame !== undefined) {
          this.clock.seek(this.frozenFrame / this.frameRate);
          this.clock.playing = false;
          this.notifyPlayback();
          this.ready(this.frozenFrame, undefined, { motionFailed: true });
        } else {
          this.notify({ type: 'error' });
          await this.dispose();
        }
      }
    } finally {
      if (cancelAdoptedPrefetch) controller.signal.removeEventListener('abort', cancelAdoptedPrefetch);
      if (epoch === this.epoch) {
        this.switching = false;
        if (holdClock) this.clock.suspend(this.paused);
        if (this.clock.playing) this.prefetch();
        else this.cancelPrefetch();
      }
    }
  }
  notifyPlayback() {
    const positionSeconds = this.position, playing = this.clock.playing, playIntent = this.clock.playing;
    const previous = this.lastPlayback;
    if (previous && previous.positionSeconds === positionSeconds &&
        previous.playing === playing && previous.playIntent === playIntent) return;
    // Exact bridge-state equality only: do not round positions, throttle time,
    // or suppress loading/ready acknowledgements for explicit presentations.
    this.lastPlayback = { positionSeconds, playing, playIntent };
    this.notify({ type: 'playback', ...this.lastPlayback });
  }
  schedule() {
    if (this.disposed) return;
    this.raf = this.requestFrame(() => {
      if (!this.paused && !this.switching) {
        const position = this.clock.value(), frame = Math.floor(position * this.frameRate + 1e-7);
        if (frame !== this.lastFrame) void this.show(frame, undefined, undefined, true);
        this.notifyPlayback();
        if (this.clock.playing) this.prefetch();
      }
      this.schedule();
    });
  }
  seek(frame) { return this.show(frame); }
  captureView() { return this.temporal?.captureView?.(); }
  drawPausedCamera() {
    if (this.switching || this.paused || this.disposed || this.clock?.playing) return false;
    return this.temporal?.drawPausedCamera();
  }
  present(frame, playing, presentationId) {
    if (this.clock && (this.index < 0 || this.initialPresentation) && Number.isInteger(frame)) {
      this.initialPresentation = [frame, playing, presentationId];
    }
    return this.show(frame, playing, presentationId);
  }
  togglePlayback() {
    if (this.index < 0) return;
    if (this.frozenFrame !== undefined) {
      if (!this.switching) void this.show(this.frozenFrame, true);
      return;
    }
    this.clock.toggle();
    if (this.clock.playing) this.prefetch();
    else this.cancelPrefetch();
  }
  pause(paused) {
    if (paused === this.paused) return;
    this.paused = paused; this.clock?.suspend(paused); this.temporal?.pause(paused);
    if (paused) {
      this.interruptedPausedUpgrade = this.frozenFrame !== undefined && this.switching;
      this.cancelFirstTransfer(); this.cancelPrefetch(); this.switchAbort?.abort(); this.temporal?.cancelReplacement();
    }
    else if (this.initialPresentation) void this.present(...this.initialPresentation);
    else if (this.interruptedPausedUpgrade && this.frozenFrame !== undefined) {
      this.interruptedPausedUpgrade = false;
      this.clock.seek(this.frozenFrame / this.frameRate);
      this.ready(this.frozenFrame);
    }
  }
  cancelReplacement() {
    this.initialPresentation = null;
    this.cancelFirstTransfer();
    this.epoch++; this.switchAbort?.abort(); this.cancelPrefetch();
    this.temporal?.cancelReplacement();
    if (this.switching) { this.clock?.seek(this.position); this.clock?.suspend(this.paused); }
    this.switching = false;
  }
  dispose() { if (this.release) return this.release; this.disposed = true; this.epoch++; this.abort.abort();
    this.cancelFirstTransfer();
    this.switchAbort?.abort(); this.cancelPrefetch(); this.cancelFrame(this.raf);
    return this.release = Promise.resolve(this.temporal?.dispose()); }
}
