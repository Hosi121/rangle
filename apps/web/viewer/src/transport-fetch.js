import { strictJson } from './strict-json.js';

export const MAX_PREWARM_SEGMENT_BYTES = 12 * 1024 * 1024;

function abortable(promise, signal) {
  return new Promise((resolve, reject) => {
    const abort = () => reject(signal.reason ?? new DOMException('Aborted', 'AbortError'));
    if (signal.aborted) abort();
    else signal.addEventListener('abort', abort, { once: true });
    Promise.resolve(promise).then(resolve, reject).finally(() => signal.removeEventListener('abort', abort));
  });
}

export function pendingHoldManifest(url, signal) {
  const frame = globalThis.window;
  let work;
  try {
    if (frame && frame.parent !== frame && frame.parent.location.origin === frame.location.origin) {
      work = frame.parent.ranglePendingHoldManifest?.(url);
    }
  } catch {
    return null;
  }
  return work ? abortable(work, signal) : null;
}

export function takePausedTransfer(segment, signal) {
  if (signal.aborted) return null;
  const frame = globalThis.window;
  let handoff;
  try {
    if (frame && frame.parent !== frame && frame.parent.location.origin === frame.location.origin) {
      handoff = frame.parent.rangleTakePausedTransfer?.(segment.url, segment.size_bytes, segment.sha256);
    }
  } catch {
    return null;
  }
  if (!handoff) return null;
  const stop = () => handoff.cancel();
  signal.addEventListener('abort', stop, { once: true });
  return abortable(handoff.work, signal)
    .then(buffer => {
      if (!buffer) return null;
      if (buffer instanceof ArrayBuffer) return new Uint8Array(buffer);
      // Transfer ownership into this realm. The RGS parser and worker expect
      // the viewer's ArrayBuffer, not a view over the parent's buffer.
      return typeof structuredClone === 'function'
        ? new Uint8Array(structuredClone(buffer, { transfer: [buffer] }))
        : new Uint8Array(buffer).slice();
    })
    .catch(() => { signal.throwIfAborted(); return null; })
    .finally(() => signal.removeEventListener('abort', stop));
}

export async function boundedManifest(response, signal, maxBytes = 1048576) {
  if (Number(response.headers.get('Content-Length')) > maxBytes) {
    await response.body?.cancel().catch(() => {}); throw new Error('Manifest too large');
  }
  const reader = response.body.getReader(), chunks = [];
  let size = 0, rejectAbort;
  const aborted = new Promise((_, reject) => { rejectAbort = reject; });
  const cancel = () => {
    rejectAbort(signal.reason ?? new DOMException('Aborted', 'AbortError'));
    void reader.cancel().catch(() => {});
  };
  signal.addEventListener('abort', cancel, { once: true });
  if (signal.aborted) cancel();
  try {
    while (true) {
      const { value, done } = await Promise.race([reader.read(), aborted]);
      if (done) break;
      size += value.byteLength;
      if (size > maxBytes) throw new Error('Manifest too large');
      chunks.push(value);
    }
  } finally { signal.removeEventListener('abort', cancel); await reader.cancel().catch(() => {}); reader.releaseLock(); }
  const bytes = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.byteLength; }
  return strictJson(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
}

export async function readTransportAsset(fetchAsset, url, size, signal, { onResponse, timeoutMs = 60000, cache = 'no-store' } = {}) {
  if (!Number.isSafeInteger(size) || size <= 0 || size > 32 * 1024 * 1024) throw Error('Transport asset exceeds bounds');
  signal.throwIfAborted();
  const controller = new AbortController(), abort = () => controller.abort(signal.reason);
  if (signal.aborted) abort(); else signal.addEventListener('abort', abort, { once: true });
  const timeout = setTimeout(() => controller.abort(new DOMException('Transport transfer timed out', 'TimeoutError')), timeoutMs);
  let reader;
  try {
    // Model requests bypass the HTTP cache so misses remain bandwidth samples.
    const pending = fetchAsset(url, { signal: controller.signal, redirect: 'error', credentials: 'omit', cache });
    const response = await abortable(Promise.resolve(pending).then(response => {
      if (controller.signal.aborted) { void response.body?.cancel().catch(() => {}); throw controller.signal.reason; }
      return response;
    }), controller.signal);
    reader = response.body?.getReader();
    if (response.status !== 200 || !reader) throw Error('Transport asset request failed');
    onResponse?.(response);
    // The manifest fixes the bounded length. Fill one destination without
    // retaining every received chunk alongside a later concatenation buffer.
    const result = new Uint8Array(size); let bytes = 0;
    while (true) {
      const part = await abortable(reader.read(), controller.signal);
      if (part.done) break;
      if (part.value.length > size - bytes) throw Error('Transport asset size mismatch');
      result.set(part.value, bytes);
      bytes += part.value.length;
    }
    if (bytes !== size || controller.signal.aborted) throw Error('Transport asset size mismatch');
    return result;
  } finally {
    clearTimeout(timeout); signal.removeEventListener('abort', abort);
    if (reader) { await reader.cancel().catch(() => {}); reader.releaseLock(); }
  }
}

export async function verifySegment(segment, bytes, signal) {
  if (!(bytes instanceof Uint8Array) || bytes.byteLength !== segment.size_bytes) return false;
  const digest = [...new Uint8Array(await crypto.subtle.digest('SHA-256', bytes))].map(x => x.toString(16).padStart(2, '0')).join('');
  signal.throwIfAborted(); return digest === segment.sha256;
}

export async function readTransportScene(representation, codec, signal, read, parseScene) {
  const r = representation;
  if (!r.init_url || r.init_size_bytes > 65536) throw Error('Transport needs bounded scene initialization');
  // Versioned, validated VOD metadata can use the server's HTTP freshness policy.
  // Keep this separate from the bounded model cache and ABR samples.
  const bytes = await read(r.init_url, r.init_size_bytes, signal, { cache: 'default' });
  const scene = parseScene(strictJson(new TextDecoder('utf-8', { fatal: true }).decode(bytes)), r.init_url);
  if (!scene.temporal || scene.temporal.url !== r.segments[0].url) throw Error('Transport initial model mismatch');
  const legacy = codec === 'rangle-temporal-rgs1';
  if (legacy && r.segments.length !== 1 || !legacy && r.segments.length < 2) throw Error('Invalid profile segment count');
  const coverage = (scene.frameCount - (legacy ? 1 : 0)) / scene.frameRate;
  if (r.segments.some((s, i) => Math.abs(s.duration_seconds - coverage) > 1e-6 ||
      Math.abs(s.start_seconds - i * coverage) > 1e-6)) throw Error('Unsupported transport timeline');
  return scene;
}

export async function withPublicSegmentLock(segment, signal, action, { opportunistic = false } = {}) {
  const locks = globalThis.navigator?.locks;
  if (!locks || !globalThis.caches || !globalThis.location ||
      segment.size_bytes > MAX_PREWARM_SEGMENT_BYTES) {
    return action();
  }
  // Web Locks belong to the application origin, even for media on its CDN.
  const name = `rangle-model-${segment.sha256}-${segment.url}`;
  let started = false;
  try {
    // An immediate lock attempt cannot be combined with an AbortSignal in Web Locks.
    return await locks.request(name, opportunistic ? { ifAvailable: true } : { signal }, lock => {
      if (!lock) return undefined;
      signal.throwIfAborted();
      started = true;
      return action();
    });
  } catch (error) {
    signal.throwIfAborted();
    if (started) throw error;
    return action();
  }
}
