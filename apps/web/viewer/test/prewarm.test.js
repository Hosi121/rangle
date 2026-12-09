import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { runInNewContext } from 'node:vm';
import { MemoryStorage } from './segment-cache-fixture.js';

test('a timed landing reuses the correct model from the configured media origin', { timeout: 3000 }, async () => {
  const mediaOrigin = 'https://media.example.test';
  const manifestUrl = mediaOrigin + '/manifests/clip/r1.json';
  const root = '/assets/clip/r1/low/';
  const previewUrl = mediaOrigin + root + 'preview.webm';
  const sceneUrl = mediaOrigin + root + 'scene.json';
  const storage = new MemoryStorage();
  const tasks = new Map();
  const invalidLockRequests = [];
  const locks = {
    request(name, options, work) {
      if (options.ifAvailable && options.signal) {
        invalidLockRequests.push(name);
        return Promise.reject(new DOMException('Incompatible lock options', 'NotSupportedError'));
      }
      const previous = tasks.get(name);
      if (options.ifAvailable && previous) return Promise.resolve(work(null));
      const task = Promise.resolve(previous).catch(() => {}).then(() => {
        options.signal?.throwIfAborted();
        return work({ name });
      });
      tasks.set(name, task);
      const release = () => { if (tasks.get(name) === task) tasks.delete(name); };
      void task.then(release, release);
      return task;
    },
  };
  globalThis.location = new URL('https://app.example.test/demo/');
  globalThis.document = Object.assign(new EventTarget(), { hidden: false });
  globalThis.caches = storage;
  Object.defineProperty(navigator, 'locks', { value: locks });
  const init = JSON.stringify({
    version: 1, frameRate: 25, frameCount: 25,
    camera: { position: [0, 0, 3], lookAt: [0, 0, 0], up: [0, 1, 0], fovYDegrees: 45 },
    attribution: { label: 'Fixture', source: 'https://source.example.test/', license: 'CC BY 4.0' },
    temporal: { url: 'model.rgs' },
    timeline: { previewUrl, previewStartSeconds: .02, sceneStartSeconds: 0 },
  });
  const model = Uint8Array.of(1, 2, 3);
  const sha256 = createHash('sha256').update(model).digest('hex');
  const raw = { version: 1, clip_id: 'clip', revision: 'r1', codec: 'rangle-temporal-rgs1-segments-v1',
    representations: [{
      id: 'low', bitrate_bps: 500000, peak_decoded_bytes: 1024, decode_time_ms: 100,
      init_url: root + 'scene.json', init_size_bytes: Buffer.byteLength(init),
      segments: ['model.rgs', 'model-00001.rgs'].map((name, index) => ({
        index, start_seconds: index, duration_seconds: 1, independent: true,
        url: root + name, size_bytes: model.length, sha256,
      })),
    }],
  };
  const targetUrl = mediaOrigin + raw.representations[0].segments[1].url;
  const requests = [];
  const initCacheModes = [];
  let allowModel, markStarted;
  const releaseModel = new Promise(resolve => { allowModel = resolve; });
  const started = new Promise(resolve => { markStarted = resolve; });
  globalThis.fetch = async (url, options) => {
    requests.push(url);
    assert.equal(options.credentials, 'omit');
    assert.equal(options.redirect, 'error');
    if (url === manifestUrl) return new Response(JSON.stringify(raw));
    if (url === sceneUrl) {
      initCacheModes.push(options.cache);
      return new Response(init);
    }
    assert.equal(url, targetUrl);
    assert.equal(options.cache, 'no-store');
    markStarted();
    await releaseModel;
    return new Response(model, { headers: { 'Cache-Control': 'public, max-age=60', Age: '0' } });
  };

  const { prewarm } = await import('../src/prewarm.js');
  const { TransportPlayback } = await import('../src/transport-playback.js');
  const { parseManifest } = await import('../src/scene-manifest.js');
  const { parseTransport } = await import('../src/transport-manifest.js');
  const request = { codec: raw.codec, mediaOrigin, previewUrl, positionMicros: 1000000 };
  assert.equal(prewarm(manifestUrl, 'clip', 'r1', raw.codec), null);
  assert.equal(prewarm(manifestUrl, 'clip', 'r1', { ...request, mediaOrigin: '' }), null);
  assert.deepEqual(requests, []);
  const stop = prewarm(manifestUrl, 'clip', 'r1', request);
  assert.equal(typeof stop, 'function');
  try {
    await started;
    const playback = new TransportPlayback({ parseScene: parseManifest, notify() {} });
    playback.manifest = parseTransport(raw, manifestUrl);
    const { TransportABR } = await import('../src/transport-abr.js');
    playback.abr = new TransportABR(playback.manifest);
    const foreground = playback.acquire(1, 0, new AbortController().signal);
    await Promise.resolve();
    allowModel();
    const result = await foreground;
    assert.equal(result.segment.index, 1);
    assert.deepEqual(new Uint8Array(result.bytes), model);
    assert.equal(requests.filter(url => url === targetUrl).length, 1);
    assert.deepEqual(invalidLockRequests, []);
    assert.deepEqual(initCacheModes, ['default', 'default']);
    assert.equal(playback.abr.fast, undefined);
  } finally {
    allowModel();
    stop();
  }

  const legacy = structuredClone(raw);
  legacy.codec = 'rangle-temporal-rgs1';
  const segment = legacy.representations[0].segments[0];
  legacy.representations[0].segments = [{ ...segment, duration_seconds: .96 }];
  const legacyModelUrl = mediaOrigin + segment.url;
  const timedLegacy = { ...request, codec: legacy.codec, positionMicros: 560000 };
  requests.length = 0;
  globalThis.fetch = async (url, options) => {
    requests.push(url);
    assert.equal(options.credentials, 'omit');
    assert.equal(options.redirect, 'error');
    if (url === manifestUrl) return new Response(JSON.stringify(legacy));
    if (url === sceneUrl) return new Response(init);
    assert.equal(url, legacyModelUrl);
    return new Response(model, { headers: { 'Cache-Control': 'public, max-age=60', Age: '0' } });
  };
  assert.equal(prewarm(manifestUrl, 'clip', 'r1', legacy.codec), null);
  assert.equal(prewarm(manifestUrl, 'clip', 'r1', { ...timedLegacy, mediaOrigin: 'https://other.test' }), null);
  assert.equal(prewarm(manifestUrl, 'other', 'r1', timedLegacy), null);
  assert.deepEqual(requests, []);
  const stopLegacy = prewarm(manifestUrl, 'clip', 'r1', timedLegacy);
  assert.equal(typeof stopLegacy, 'function');
  try {
    await tasks.get('rangle-vod-prewarm');
    assert.deepEqual(requests, [manifestUrl, legacyModelUrl]);
    const playback = new TransportPlayback({ parseScene: parseManifest, notify() {} });
    playback.manifest = parseTransport(legacy, manifestUrl);
    const { TransportABR } = await import('../src/transport-abr.js');
    playback.abr = new TransportABR(playback.manifest);
    const result = await playback.acquire(0, 0, new AbortController().signal);
    assert.deepEqual(new Uint8Array(result.bytes), model);
    assert.deepEqual(requests, [manifestUrl, legacyModelUrl, sceneUrl]);
    assert.equal(playback.abr.fast, undefined);
  } finally {
    stopLegacy();
  }

  // An ordinary, same-origin feed landing used to start the whole legacy model transfer.
  requests.length = 0;
  globalThis.location = new URL('/demo/', mediaOrigin);
  assert.equal(prewarm(manifestUrl, 'clip', 'r1', legacy.codec), null);
  assert.equal(prewarm(manifestUrl, 'clip', 'r1', { codec: legacy.codec, previewUrl }), null);
  assert.equal(prewarm(manifestUrl, 'clip', 'r1', { ...timedLegacy, positionMicros: -1 }), null);
  assert.equal(tasks.size, 0);
  assert.deepEqual(requests, []);
});

test('an ordinary hold warms only the approved manifest and aborts on cancellation or hide', async () => {
  const origin = 'https://app.example.test';
  const manifestUrl = `${origin}/manifests/clip/r2.json`;
  const codec = 'rangle-temporal-rgs1-segments-v1';
  const request = { codec, metadataOnly: true };
  globalThis.location = new URL('/demo/', origin);
  globalThis.document = Object.assign(new EventTarget(), { hidden: false });
  let signal;
  const urls = [];
  globalThis.fetch = (url, options) => {
    signal = options.signal;
    urls.push(url);
    assert.equal(options.redirect, 'error');
    assert.equal(options.credentials, 'omit');
    return Promise.resolve(new Response(JSON.stringify({
      version: 1, clip_id: 'clip', revision: 'r2', codec,
      representations: [{ id: 'lite', bitrate_bps: 640000, peak_decoded_bytes: 1024, decode_time_ms: 10,
        init_url: '/assets/clip/r2/lite/scene.json', init_size_bytes: 100,
        segments: [0, 1].map(index => ({ index, start_seconds: index, duration_seconds: 1, independent: true,
          url: `/assets/clip/r2/lite/model-${index}.rgs`, size_bytes: 100, sha256: 'a'.repeat(64) })),
      }],
    })));
  };
  const { prewarm } = await import('../src/prewarm.js');
  assert.equal(prewarm(manifestUrl, 'clip', 'old', request), null);
  assert.equal(prewarm('https://unknown.example.test/manifests/clip/r2.json', 'clip', 'r2', request), null);
  assert.deepEqual(urls, []);
  const { SceneSession } = await import('../src/session.js');
  const cancelCompleted = prewarm(manifestUrl, 'clip', 'r2', request);
  const parent = { location, ranglePendingHoldManifest: globalThis.ranglePendingHoldManifest };
  globalThis.window = { location, parent };
  const session = new SceneSession({ fetchManifest() { throw Error('duplicate manifest request'); }, notify() {} });
  session.liveOptions = { transportIdentity: { clipId: 'clip', revision: 'r2', codec } };
  // Start before the parent response completes so this also covers slow responses.
  const manifest = await session.manifestFrom(manifestUrl, new AbortController().signal);
  assert.equal(manifest.revision, 'r2');
  delete globalThis.window;
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(urls, [manifestUrl]);
  cancelCompleted();

  const fetchNormally = globalThis.fetch;
  globalThis.fetch = (_, options) => {
    signal = options.signal;
    return new Promise((_, reject) => signal.addEventListener('abort', () => reject(signal.reason), { once: true }));
  };
  const cancel = prewarm(manifestUrl, 'clip', 'r2', request);
  assert.equal(signal.aborted, false);
  globalThis.window = { location, parent };
  const recovery = new SceneSession({ fetchManifest: fetchNormally, notify() {} });
  recovery.liveOptions = session.liveOptions;
  const recovered = recovery.manifestFrom(manifestUrl, new AbortController().signal);
  cancel();
  assert.equal(signal.aborted, true);
  assert.equal((await recovered).revision, 'r2');
  delete globalThis.window;
  prewarm(manifestUrl, 'clip', 'r2', request);
  assert.equal(signal.aborted, false);
  document.hidden = true;
  document.dispatchEvent(new Event('visibilitychange'));
  assert.equal(signal.aborted, true);
  assert.equal(prewarm(manifestUrl, 'clip', 'r2', request), null);
});

test('a confirmed paused opening transfers the exact sample once and verifies it in the viewer', async t => {
  const { prewarm } = await import('../src/prewarm.js');
  const { TransportPlayback } = await import('../src/transport-playback.js');
  const { takePausedTransfer } = await import('../src/transport-fetch.js');
  const origin = 'https://app.example.test';
  const manifest = `${origin}/manifests/clip/r3.json`;
  const bytes = new Uint8Array(256).fill(7);
  const sample = { url: '/demo/share/clip/r3-1320ms.rgs', frame: 33, size_bytes: bytes.length,
    sha256: createHash('sha256').update(bytes).digest('hex'), sourceSha256: 'a'.repeat(64) };
  const request = { codec: 'rangle-temporal-rgs1', previewUrl: origin + '/play.webm',
    positionMicros: 1320000, pausedModel: sample };
  const segment = { ...sample, url: origin + sample.url };
  globalThis.location = new URL('/demo/', origin);
  globalThis.document = Object.assign(new EventTarget(), { hidden: false });
  const parent = { location, rangleTakePausedTransfer: globalThis.rangleTakePausedTransfer };
  globalThis.window = { location, parent };
  t.after(() => { delete globalThis.window; });
  let pending, requestSignal, starts = 0;
  globalThis.fetch = (url, options) => {
    assert.equal(url, segment.url);
    assert.equal(options.credentials, 'omit');
    assert.equal(options.redirect, 'error');
    assert.equal(options.cache, 'default');
    requestSignal = options.signal;
    starts++;
    return new Promise(resolve => { pending = resolve; });
  };
  assert.equal(prewarm(manifest, 'clip', 'r3', { ...request, positionMicros: 1319000 }), null);
  assert.equal(prewarm(manifest, 'clip', 'r3', {
    ...request, pausedModel: { ...sample, url: 'https://other.test' + sample.url },
  }), null);
  assert.equal(starts, 0);
  const open = () => {
    const cancel = prewarm(manifest, 'clip', 'r3', request);
    assert.equal(typeof cancel, 'function');
    t.after(cancel);
  };
  let viewerReads = 0;
  const playback = new TransportPlayback({ notify() {}, fetchAsset() {
    viewerReads++;
    return new Response(bytes);
  } });
  const signal = new AbortController().signal;
  open();
  assert.equal(starts, 1);
  assert.equal(takePausedTransfer({ ...segment, sha256: 'b'.repeat(64) }, signal), null);
  const claimed = playback.readPausedSegment(segment, signal);
  assert.equal(takePausedTransfer(segment, signal), null);
  pending(new Response(bytes));
  assert.deepEqual(await claimed, bytes);
  assert.equal(viewerReads, 0);
  const foreignBuffer = runInNewContext('new Uint8Array(256).fill(7).buffer');
  parent.rangleTakePausedTransfer = () => ({ work: Promise.resolve(foreignBuffer), cancel() {} });
  const local = await playback.readPausedSegment(segment, signal);
  assert.ok(local.buffer instanceof ArrayBuffer);
  assert.deepEqual(local, bytes);
  assert.equal(foreignBuffer.byteLength, 0);
  assert.equal(viewerReads, 0);
  parent.rangleTakePausedTransfer = globalThis.rangleTakePausedTransfer;

  open();
  const untrusted = playback.readPausedSegment(segment, signal);
  pending(new Response(new Uint8Array(bytes.length)));
  assert.deepEqual(await untrusted, bytes);
  assert.equal(viewerReads, 1);

  open();
  const control = new AbortController();
  const cancelled = playback.readPausedSegment(segment, control.signal);
  control.abort();
  await assert.rejects(cancelled, { name: 'AbortError' });
  assert.equal(requestSignal.aborted, true);
  assert.equal(viewerReads, 1);

  open();
  document.hidden = true;
  document.dispatchEvent(new Event('visibilitychange'));
  assert.equal(requestSignal.aborted, true);
  assert.equal(takePausedTransfer(segment, signal), null);
  assert.equal(prewarm(manifest, 'clip', 'r3', request), null);
});
