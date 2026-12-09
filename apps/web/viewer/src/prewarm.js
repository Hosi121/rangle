import { parseTransport } from './transport-manifest.js';
import { TransportABR } from './transport-abr.js';
import { boundedManifest, MAX_PREWARM_SEGMENT_BYTES, readTransportAsset, readTransportScene,
  verifySegment, withPublicSegmentLock } from './transport-fetch.js';
import { publicSegmentCache, segmentCacheAge } from './segment-cache.js';
import { handoffSegment, handoffTimeline } from './playback-handoff.js';
import { parseManifest } from './scene-manifest.js';

const PATH = /^\/manifests\/[A-Za-z0-9_-]{1,64}\/[A-Za-z0-9_-]{1,64}\.json$/;
const LOCK = 'rangle-vod-prewarm';
const MAX_EARLY_MANIFEST_BYTES = 64 << 10;
let holdManifest;
let pausedTransfer;

function warmPausedModel(clipId, revision, positionMicros, sample) {
  if (positionMicros % 1000) return null;
  const path = `/demo/share/${clipId}/${revision}-${positionMicros / 1000}ms.rgs`;
  const size = sample.size_bytes;
  const digest = /^[a-f0-9]{64}$/;
  if (sample.url !== path || !Number.isSafeInteger(size) || size <= 32 ||
      size > MAX_PREWARM_SEGMENT_BYTES || !Number.isSafeInteger(sample.frame) || sample.frame < 0 ||
      typeof sample.sha256 !== 'string' || !digest.test(sample.sha256) ||
      typeof sample.sourceSha256 !== 'string' || !digest.test(sample.sourceSha256)) return null;
  const url = new URL(path, location.origin).href;
  pausedTransfer?.cancel();
  const controller = new AbortController();
  const onVisibility = () => { if (document.hidden) cancel(); };
  const removeListener = () => document.removeEventListener('visibilitychange', onVisibility);
  const cancel = () => {
    if (pausedTransfer === record) pausedTransfer = undefined;
    clearTimeout(expiry);
    removeListener();
    controller.abort();
  };
  document.addEventListener('visibilitychange', onVisibility);
  const expiry = setTimeout(cancel, 15000);
  const work = readTransportAsset(fetch, url, size, controller.signal, { cache: 'default' })
    .then(bytes => bytes.buffer, () => { cancel(); return null; });
  const record = {
    url, size, sha256: sample.sha256, cancel,
    take() {
      pausedTransfer = undefined;
      clearTimeout(expiry);
      void work.then(removeListener);
      return { work, cancel };
    },
  };
  pausedTransfer = record;
  return cancel;
}

export function prewarm(source, clipId, revision, request) {
  const codec = request?.codec;
  const metadataOnly = request?.metadataOnly === true;
  const pausedModel = request?.pausedModel;
  const segmented = codec === 'rangle-temporal-rgs1-segments-v1';
  if (!segmented && codec !== 'rangle-temporal-rgs1') return null;
  const timed = Number.isSafeInteger(request?.positionMicros) && request.positionMicros >= 0 &&
    request.positionMicros <= 86400000000 && typeof request.previewUrl === 'string';
  if (!metadataOnly && !timed) return null;
  let url;
  try { url = new URL(source, location.href); } catch { return null; }
  const trustedCDN = url.protocol === 'https:' && url.origin === request.mediaOrigin;
  const connection = navigator.connection;
  if ((!trustedCDN && url.origin !== location.origin) || url.username || url.password || url.search || url.hash ||
      !PATH.test(url.pathname) || url.pathname !== `/manifests/${clipId}/${revision}.json` ||
      (!metadataOnly && !pausedModel && (!navigator.locks || !globalThis.caches)) ||
      connection?.saveData || ['2g', 'slow-2g'].includes(connection?.effectiveType) || document.hidden) return null;
  if (!metadataOnly && pausedModel) return warmPausedModel(clipId, revision, request.positionMicros, pausedModel);

  const active = new AbortController();
  const cancel = () => active.abort();
  const onVisibility = () => { if (document.hidden) cancel(); };
  document.addEventListener('visibilitychange', onVisibility);
  const timeout = setTimeout(cancel, metadataOnly ? 2000 : 15000);
  const prepare = async () => {
    const signal = active.signal;
    signal.throwIfAborted();
    const response = await fetch(url.href, { signal, redirect: 'error', credentials: 'omit' });
    if (!response.ok || response.url && response.url !== url.href) {
      await response.body?.cancel().catch(() => {});
      return;
    }
    const json = await boundedManifest(response, signal, metadataOnly ? MAX_EARLY_MANIFEST_BYTES : undefined);
    const manifest = parseTransport(json, url.href, { clipId, revision, codec });
    if (metadataOnly) return json;
    const abr = new TransportABR(manifest);
    const { representation } = abr.select({ segmentIndex: 0 });
    if (!segmented && representation.segments.length !== 1) return;
    let index = 0;
    if (segmented) {
      const scene = await readTransportScene(representation, codec, signal,
        (url, size, active, options) => readTransportAsset(fetch, url, size, active, options), parseManifest);
      const { mapping } = handoffTimeline(scene, { ...request, source: representation.init_url });
      if (!mapping) return;
      index = handoffSegment(request.positionMicros, mapping, scene.frameRate,
        scene.frameCount, representation.segments.length);
    }
    const segment = representation.segments[index];
    if (segment.size_bytes > MAX_PREWARM_SEGMENT_BYTES) return;
    await withPublicSegmentLock(segment, signal, async () => {
      const cached = await publicSegmentCache.get(segment, signal);
      if (cached && await verifySegment(segment, cached, signal)) return;
      let expires = 0;
      const started = performance.now();
      const bytes = await readTransportAsset(fetch, segment.url, segment.size_bytes, signal, { onResponse: payload => {
        const received = Date.now();
        expires = received + Math.floor(1000 * segmentCacheAge(payload, (performance.now() - started) / 1000, received));
      } });
      if (expires > Date.now() && await verifySegment(segment, bytes, signal)) {
        await publicSegmentCache.put(segment, bytes, signal, expires);
      }
    }, { opportunistic: true });
  };
  let work;
  if (metadataOnly) {
    holdManifest?.cancel();
    work = prepare().catch(() => null);
    const record = { url: url.href, work, cancel };
    holdManifest = record;
    void work.then(() => {
      // Once finished, the server's HTTP cache policy controls further reuse.
      if (holdManifest === record) holdManifest = undefined;
    });
  } else {
    work = navigator.locks.request(LOCK, { ifAvailable: true }, lock => lock && prepare());
  }
  void work.catch(() => {}).finally(() => {
    clearTimeout(timeout);
    document.removeEventListener('visibilitychange', onVisibility);
  });
  return cancel;
}

globalThis.ranglePrewarm = prewarm;
globalThis.ranglePendingHoldManifest = url => holdManifest?.url === url ? holdManifest.work : null;
globalThis.rangleTakePausedTransfer = (url, size, sha256) =>
  pausedTransfer?.url === url && pausedTransfer.size === size && pausedTransfer.sha256 === sha256
    ? pausedTransfer.take() : null;
