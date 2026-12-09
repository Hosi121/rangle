import test from 'node:test';
import assert from 'node:assert/strict';
import { parseTransport } from '../src/transport-manifest.js';
import { TransportABR } from '../src/transport-abr.js';
import { TransportPlayback } from '../src/transport-playback.js';
import { parseManifest } from '../src/session.js';
import { createHash } from 'node:crypto';
import { SegmentCache } from '../src/segment-cache.js';
import { MemoryStorage, MemoryLocks } from './segment-cache-fixture.js';

test('transport reads irregular chunks exactly and rejects short or overflowing bodies', async () => {
  const expected = Uint8Array.from({ length: 256 }, (_, i) => i);
  for (const length of [256, 255, 257]) {
    const body = Uint8Array.from({ length }, (_, i) => i % 256);
    const playback = new TransportPlayback({ createViewer() {}, notify() {}, async fetchAsset() {
      let offset = 0;
      return new Response(new ReadableStream({ pull(controller) {
        if (offset === body.length) { controller.close(); return; }
        const end = Math.min(body.length, offset + (offset % 17) + 1);
        controller.enqueue(body.slice(offset, end)); offset = end;
      } }));
    } });
    const read = playback.read('https://media.test/model.rgs', 256, new AbortController().signal);
    if (length === 256) assert.deepEqual(await read, expected);
    else await assert.rejects(read, /size mismatch/);
  }
});
const source = 'https://media.test/manifests/clip/r1.json';
function manifest(count = 20) {
  return { version: 1, clip_id: 'clip', revision: 'r1', codec: 'rangle-temporal-rgs1-segments-v1',
    representations: ['low', 'mid', 'high'].map((id, i) => ({ id, bitrate_bps: 1000000 * 2 ** i,
      peak_decoded_bytes: 1048576 * 2 ** i, decode_time_ms: 100 * (i + 1),
      segments: Array.from({ length: count }, (_, index) => ({ index, start_seconds: index * 2,
        duration_seconds: 2, url: `/assets/clip/r1/${id}/model-${index}.rgs`, size_bytes: 250000 * 2 ** i,
        independent: true, sha256: '0'.repeat(64) })) })) };
}
test('transport parser binds identity, exact fields, paths, proofs and aligned timeline', () => {
  assert.equal(parseTransport(manifest(), source).representations.length, 3);
  for (const mutate of [m => m.revision = 'r2', m => m.representations[0].segments[1].start_seconds++,
    m => m.representations[0].segments[0].independent = false, m => m.representations[0].segments[0].url += '?token=x',
    m => m.representations[0].segments[0].sha256 = 'bad', m => m.representations[1].segments.pop(),
    m => m.representations[0].segments[0].unexpected = true]) {
    const m = manifest(); mutate(m); assert.throws(() => parseTransport(m, source));
  }
  assert.throws(() => parseTransport(JSON.stringify(manifest()).replace('"version":1', '"version":1,"version":1'), source));
});
test('Go collapse/recovery vector and excluded samples have identical decisions', () => {
  const abr = new TransportABR(parseTransport(manifest(), source), { fast: 1, slow: 4, headroom: 1.1 });
  const trace = [[8000000,1,'low','hold'],[8000000,1,'mid','upshift'],[8000000,1,'mid','hold'],
    [8000000,1,'high','upshift'],[1000000,2,'mid','downshift'],[200000,4,'low','bandwidth-fallback'],
    [8000000,1,'low','hold'],[8000000,1,'mid','upshift'],[8000000,1,'mid','hold'],
    [8000000,1,'mid','hold'],[8000000,1,'high','upshift']];
  let currentId = 'low';
  trace.forEach(([rate,seconds,id,reason], segmentIndex) => {
    abr.observe({ bytes: rate * seconds / 8, seconds });
    assert.equal(abr.observe({ bytes: 99999999, seconds: .01, cacheHit: true }), false);
    const d = abr.select({ segmentIndex, currentId, bufferSeconds: 8 });
    assert.equal(d.representation.id, id); assert.equal(d.reason, reason); currentId = id;
  });
  assert.throws(() => new TransportABR(parseTransport(manifest(), source), { maxDecodedBytes: 1 }).select({ segmentIndex: 0 }));
});

test('a one-second VOD ladder can confirm an upgrade with less than one second left', async t => {
  const raw = manifest(4);
  const scene = new TextEncoder().encode(JSON.stringify({ version: 1, frameRate: 2, frameCount: 2,
    camera: { position: [0, 0, 3], lookAt: [0, 0, 0], up: [0, 1, 0], fovYDegrees: 45 },
    attribution: { label: 'test', source: 'https://source.test/data', license: 'CC BY 4.0' },
    temporal: { url: 'model.rgs' } }));
  for (const rendition of raw.representations) {
    rendition.init_url = `/assets/clip/r1/${rendition.id}/scene.json`;
    rendition.init_size_bytes = scene.length;
    rendition.segments.forEach(segment => Object.assign(segment, { start_seconds: segment.index, duration_seconds: 1 }));
    rendition.segments[0].url = `/assets/clip/r1/${rendition.id}/model.rgs`;
  }
  const events = [];
  const playback = new TransportPlayback({ createViewer() {}, notify: event => events.push(event),
    parseScene: parseManifest, fetchAsset: () => new Response(scene), requestFrame: () => 0, cancelFrame() {} });
  t.after(() => playback.dispose());
  await playback.load(parseTransport(raw, source), { deferFirstFrame: true });
  assert.equal(events.at(-1).type, 'prepared');
  playback.abr.observe({ bytes: 10000000, seconds: 1 });
  const prompt = { currentId: 'low', bufferSeconds: .98 };
  assert.equal(playback.abr.select({ ...prompt, segmentIndex: 1 }).reason, 'hold');
  const upgrade = playback.abr.select({ ...prompt, segmentIndex: 2 });
  assert.equal(upgrade.reason, 'upshift');
  assert.equal(upgrade.representation.id, 'mid');
});

function playbackFixture(tamper = false, legacy = false, segmentCache, animation = {}, timeline) {
  const raw = manifest(2); raw.representations = [raw.representations[0]];
  if (legacy) { raw.codec = 'rangle-temporal-rgs1'; raw.representations[0].segments.length = 1; raw.representations[0].segments[0].duration_seconds = 1.5; }
  const r = raw.representations[0], bodies = new Map(), requests = [], events = [], rendered = [];
  const scene = { version: 1, frameRate: 2, frameCount: 4,
    camera: { position:[0,0,3], lookAt:[0,0,0], up:[0,1,0], fovYDegrees:45 },
    attribution: { label:'test', source:'https://source.test/data', license:'CC BY 4.0' }, temporal:{url:'model.rgs'},
    ...(timeline ? { timeline } : {}) };
  r.init_url = '/assets/clip/r1/low/scene.json';
  const init = new TextEncoder().encode(JSON.stringify(scene)); r.init_size_bytes = init.length;
  bodies.set(new URL(r.init_url, source).href, init);
  r.segments.forEach((s,i) => { s.url = `/assets/clip/r1/low/${i ? 'model-00001.rgs' : 'model.rgs'}`;
    const body = Uint8Array.of(i,1,2,3); s.size_bytes = body.length; s.sha256 = createHash('sha256').update(body).digest('hex');
    bodies.set(new URL(s.url, source).href, i && tamper ? Uint8Array.of(9,9,9,9) : body); });
  const temporal = { clock:{playing:false}, pause(){}, userPaused:false, seeks:[],
    async load(m,o){this.frame=o.initialFrame;rendered.push({m,o});},
    async replace(m,o){this.frame=o.initialFrame;rendered.push({m,o});return true;},
    async seek(frame){this.frame=frame;this.seeks.push(frame);}, cancelReplacement(){}, async dispose(){this.disposed=true;} };
  const playback = new TransportPlayback({ createViewer(){}, notify:m=>events.push(m), parseScene:parseManifest,
    requestFrame(){return 1;}, cancelFrame(){}, createTemporal(){return temporal;}, ...animation, ...(segmentCache ? { segmentCache } : {}),
    async fetchAsset(url, options){requests.push({url,options});return new Response(bodies.get(url),{status:200,headers:{'Cache-Control':'public,max-age=600',Age:'0'}});} });
  return { playback, manifest:parseTransport(raw,source), requests, events, rendered, temporal };
}
test('real loader fetches manifest-selected segments, verifies hashes, maps global seek and owns disposal', async () => {
  const f = playbackFixture(); await f.playback.load(f.manifest, { source });
  assert.equal(f.events.find(e=>e.type==='ready').frameCount, 8);
  await f.playback.present(5, true, 7);
  assert.equal(f.temporal.frame, 1); assert.equal(f.playback.position, 2.5);
  assert.equal(f.rendered.length, 2); assert.equal(f.rendered[1].o.bytes.byteLength, 4);
  assert.equal(f.rendered[1].o.initialFrame, 1);
  assert.deepEqual(f.temporal.seeks, []);
  assert.equal(f.events.find(e=>e.presentationId===7).frame, 5);
  assert.ok(f.requests.every(r=>r.options.credentials==='omit' && r.options.redirect==='error'));
  await f.playback.seek(1); assert.equal(f.temporal.frame,1);
  assert.equal(f.rendered.length,3); // backward seek reacquires bounded data, no unbounded cache
  assert.deepEqual(f.temporal.seeks, []);
  await f.playback.seek(2);
  assert.deepEqual(f.temporal.seeks, [2]);
  await f.playback.dispose(); assert.equal(f.temporal.disposed,true);
});

test('preview handoff downloads and draws only the segment containing the requested frame', async t => {
  const f = playbackFixture();
  t.after(() => f.playback.dispose());
  await f.playback.load(f.manifest, { source, deferFirstFrame: true });
  const representation = f.manifest.representations[0];
  assert.deepEqual(f.requests.map(row => row.url), [representation.init_url]);
  assert.deepEqual(f.events, [{ type: 'prepared', frameRate: 2, frameCount: 8, mapping: null }]);
  await f.playback.present(5, false, 17);
  assert.deepEqual(f.requests.map(row => row.url), [representation.init_url, representation.segments[1].url]);
  assert.deepEqual(f.requests.map(row => row.options.cache), ['default', 'no-store']);
  assert.equal(f.rendered.length, 1);
  assert.equal(f.rendered[0].o.initialFrame, 1);
  const ready = f.events.find(row => row.type === 'ready');
  assert.deepEqual([ready.frame, ready.presentationId, ready.playing], [5, 17, false]);
});

const targetedStartup = {
  source, deferFirstFrame: true, previewUrl: 'https://media.test/preview.webm',
  mapping: { previewStartSeconds: 0, sceneStartSeconds: 0 },
  replayStartup: { positionMicros: 2_500_000, frameRate: 2 },
};

test('a timed segmented handoff starts only its model while scene initialization is pending', { timeout: 3000 }, async t => {
  const f = playbackFixture();
  t.after(() => f.playback.dispose());
  const fetchAsset = f.playback.fetchAsset, init = Promise.withResolvers(), modelStarted = Promise.withResolvers();
  const r = f.manifest.representations[0], urls = [];
  f.playback.fetchAsset = async (url, options) => {
    urls.push(url);
    if (url === r.init_url) await init.promise;
    if (url === r.segments[1].url) modelStarted.resolve();
    return fetchAsset(url, options);
  };
  const preparing = f.playback.load(f.manifest, targetedStartup);
  await modelStarted.promise;
  assert.deepEqual(urls, [r.init_url, r.segments[1].url]);
  assert.equal(f.events.length, 0);
  init.resolve();
  await preparing;
  await f.playback.present(5, false, 55);
  assert.deepEqual(urls, [r.init_url, r.segments[1].url]);
  assert.equal(f.rendered[0].o.initialFrame, 1);
  assert.equal(f.events.find(row => row.presentationId === 55).frame, 5);
});

test('published scene timing aborts an incorrect speculative model before presenting', { timeout: 3000 }, async t => {
  const f = playbackFixture(false, false, null, {}, {
    previewUrl: targetedStartup.previewUrl, previewStartSeconds: 2, sceneStartSeconds: 0,
  });
  t.after(() => f.playback.dispose());
  const fetchAsset = f.playback.fetchAsset, urls = [];
  const r = f.manifest.representations[0];
  const aborted = Promise.withResolvers();
  f.playback.fetchAsset = (url, options) => {
    urls.push(url);
    if (url !== r.segments[1].url) return fetchAsset(url, options);
    return new Promise((_, reject) => options.signal.addEventListener('abort', () => {
      aborted.resolve();
      reject(options.signal.reason);
    }, { once: true }));
  };
  await f.playback.load(f.manifest, targetedStartup);
  await aborted.promise;
  assert.equal(f.playback.firstTransfer, null);
  assert.equal(f.events[0].mapping.previewStartSeconds, 2);
  await f.playback.present(1, false, 17);
  assert.deepEqual(urls, [r.init_url, r.segments[1].url, r.segments[0].url]);
  assert.equal(f.rendered.length, 1);
  assert.equal(f.rendered[0].m.temporal.url, r.segments[0].url);
  assert.deepEqual(f.events.filter(event => event.type === 'ready').map(row => row.frame), [1]);
});

test('data saver keeps the initial transfer deferred until the requested frame arrives', async t => {
  Object.defineProperty(globalThis.navigator, 'connection', { configurable: true, value: { saveData: true } });
  t.after(() => Reflect.deleteProperty(globalThis.navigator, 'connection'));
  const f = playbackFixture();
  t.after(() => f.playback.dispose());
  await f.playback.load(f.manifest, targetedStartup);
  const r = f.manifest.representations[0];
  assert.deepEqual(f.requests.map(row => row.url), [r.init_url]);
  await f.playback.present(5, false, 17);
  assert.deepEqual(f.requests.map(row => row.url), [r.init_url, r.segments[1].url]);
});

function pausedShareFixture(timeline, singleModel = false) {
  const applicationOrigin = 'https://app.test';
  const f = playbackFixture(false, singleModel, null, { applicationOrigin }, timeline);
  const representation = f.manifest.representations[0], motion = representation.segments[singleModel ? 0 : 1];
  const frame = singleModel ? 3 : 5, ms = frame * 500;
  const paused = new Uint8Array(32 + 56), head = new DataView(paused.buffer);
  paused.set(new TextEncoder().encode('RANGL4D1'));
  head.setUint32(8, 1, true);
  head.setUint32(12, 56, true);
  head.setUint32(16, 4, true);
  head.setFloat32(20, 2, true);
  head.setFloat32(24, 1.5, true);
  const model = new Uint8Array(128);
  motion.size_bytes = model.length;
  motion.sha256 = createHash('sha256').update(model).digest('hex');
  const pausedModel = { url: `/demo/share/clip/r1-${ms}ms.rgs`, frame,
    size_bytes: paused.length, sha256: createHash('sha256').update(paused).digest('hex'),
    sourceSha256: motion.sha256 };
  const options = { ...targetedStartup, replayStartup: { ...targetedStartup.replayStartup,
    positionMicros: ms * 1000, pausedModel } };
  const pausedURL = applicationOrigin + pausedModel.url, baseFetch = f.playback.fetchAsset;
  const modelRequests = [];
  f.playback.fetchAsset = (url, options) => {
    if (url === pausedURL || url === motion.url) {
      modelRequests.push(url);
      return new Response(url === pausedURL ? paused : model);
    }
    return baseFetch(url, options);
  };
  return { ...f, options, motion, pausedURL, modelRequests };
}

test('a shared frame overlaps its small model with scene setup and resumes in the same viewer', { timeout: 3000 }, async t => {
  const f = pausedShareFixture();
  t.after(() => f.playback.dispose());
  const fetchAsset = f.playback.fetchAsset, init = Promise.withResolvers(), started = Promise.withResolvers();
  f.playback.fetchAsset = async (url, options) => {
    if (url === f.manifest.representations[0].init_url) await init.promise;
    if (url === f.pausedURL) started.resolve();
    return fetchAsset(url, options);
  };
  const setup = f.playback.load(f.manifest, f.options);
  await started.promise;
  assert.deepEqual(f.modelRequests, [f.pausedURL]);
  assert.deepEqual(f.events, []);
  assert.deepEqual(f.rendered, []);
  init.resolve();
  await setup;
  await f.playback.present(5, false, 70);
  assert.deepEqual(f.modelRequests, [f.pausedURL]);
  assert.equal(f.rendered[0].o.initialFrame, 1);
  assert.equal(f.events.find(row => row.presentationId === 70).frame, 5);
  assert.equal(f.events.find(row => row.presentationId === 70).pausedShare, true);
  const viewer = f.playback.temporal;
  const ready = Promise.withResolvers(), notify = f.playback.notify;
  f.playback.notify = row => { notify(row); if (row.type === 'ready' && row.playing) ready.resolve(row); };
  f.playback.togglePlayback();
  const resumed = await ready.promise;
  assert.equal(resumed.motionDrawn, true);
  assert.equal(resumed.pausedShare, undefined);
  assert.equal(resumed.frame, 5);
  assert.equal(f.playback.index, 1);
  assert.equal(f.playback.temporal, viewer);
  assert.equal(f.playback.frozenFrame, undefined);
  assert.equal(f.rendered[1].o.initialFrame, 1);
  assert.equal(f.rendered[1].m.temporal.url, f.motion.url);
  assert.deepEqual(f.modelRequests, [f.pausedURL, f.motion.url]);
});

test('the last sample of a single-model clip opens from stopped bytes and resumes at that sample', async t => {
  const f = pausedShareFixture(undefined, true);
  t.after(() => f.playback.dispose());
  await f.playback.load(f.manifest, f.options);
  assert.deepEqual(f.modelRequests, [f.pausedURL]);
  await f.playback.present(3, false, 79);
  assert.deepEqual(f.modelRequests, [f.pausedURL]);
  assert.equal(f.events.at(-1).frame, 3);
  assert.equal(f.events.at(-1).pausedShare, true);
  assert.equal(f.rendered[0].o.initialFrame, 3);
  const viewer = f.playback.temporal;
  await f.playback.show(3, true);
  assert.deepEqual(f.modelRequests, [f.pausedURL, f.motion.url]);
  assert.equal(f.playback.temporal, viewer);
  assert.equal(f.events.at(-1).frame, 3);
  assert.equal(f.events.at(-1).motionDrawn, true);
  assert.equal(f.rendered[1].o.initialFrame, 3);
});

test('an unavailable paused model falls back to the exact ordinary frame', async t => {
  const f = pausedShareFixture();
  t.after(() => f.playback.dispose());
  const fetchAsset = f.playback.fetchAsset;
  let missed = 0;
  f.playback.fetchAsset = (url, options) => {
    if (url !== f.pausedURL) return fetchAsset(url, options);
    missed++;
    return new Response(null, { status: 404 });
  };
  await f.playback.load(f.manifest, f.options);
  await f.playback.present(5, false, 71);
  assert.deepEqual(f.modelRequests, [f.motion.url]);
  assert.equal(missed, 1);
  assert.equal(f.rendered.length, 1);
  assert.equal(f.rendered[0].o.initialFrame, 1);
  assert.equal(f.events.find(row => row.presentationId === 71).frame, 5);
  assert.equal(f.playback.frozenFrame, undefined);
});

test('an indexed startup pause is cancelled when the confirmed frame differs within its segment', { timeout: 3000 }, async t => {
  const f = pausedShareFixture();
  t.after(() => f.playback.dispose());
  const { pausedModel, positionMicros, frameRate } = f.options.replayStartup;
  const fetchAsset = f.playback.fetchAsset, urls = [];
  let pauseSignal;
  f.playback.fetchAsset = (url, options) => {
    urls.push(url);
    if (url !== f.pausedURL) return fetchAsset(url, options);
    pauseSignal = options.signal;
    return new Promise((_, reject) => pauseSignal.addEventListener('abort', () => reject(pauseSignal.reason), { once: true }));
  };
  const init = f.manifest.representations[0].init_url;
  await f.playback.load(f.manifest, { ...f.options, replayStartup: {
    positionMicros, frameRate, pausedReplays: { 5: { positionMicros, pausedModel } },
  } });
  assert.deepEqual(urls, [init, f.pausedURL]);
  await f.playback.present(6, false, 76);
  assert.equal(pauseSignal.aborted, true);
  assert.deepEqual(urls, [init, f.pausedURL, f.motion.url]);
  assert.equal(f.rendered.length, 1);
  assert.equal(f.rendered[0].o.initialFrame, 2);
  assert.equal(f.events.find(row => row.presentationId === 76).frame, 6);
});

test('data saver requests a stopped model only after its frame is confirmed', async t => {
  Object.defineProperty(globalThis.navigator, 'connection', { configurable: true, value: { saveData: true } });
  t.after(() => Reflect.deleteProperty(globalThis.navigator, 'connection'));
  const f = pausedShareFixture();
  t.after(() => f.playback.dispose());
  await f.playback.load(f.manifest, f.options);
  assert.deepEqual(f.modelRequests, []);
  await f.playback.present(5, false, 77);
  assert.deepEqual(f.modelRequests, [f.pausedURL]);
  assert.equal(f.events.find(row => row.presentationId === 77).pausedShare, true);
});

test('the actual scene timing rejects a predicted stopped model before presentation', async t => {
  const f = pausedShareFixture({ previewUrl: targetedStartup.previewUrl,
    previewStartSeconds: .5, sceneStartSeconds: 0 });
  t.after(() => f.playback.dispose());
  const fetchAsset = f.playback.fetchAsset;
  const cancelled = Promise.withResolvers();
  f.playback.fetchAsset = (url, options) => {
    if (url !== f.pausedURL) return fetchAsset(url, options);
    return new Promise((_, reject) => options.signal.addEventListener('abort', () => {
      cancelled.resolve();
      reject(options.signal.reason);
    }, { once: true }));
  };
  await f.playback.load(f.manifest, f.options);
  await cancelled.promise;
  assert.equal(f.playback.firstTransfer, null);
  assert.equal(f.events[0].mapping.previewStartSeconds, .5);
  await f.playback.present(4, false, 78);
  assert.deepEqual(f.modelRequests, [f.motion.url]);
  assert.equal(f.rendered[0].o.initialFrame, 0);
  assert.equal(f.events.find(row => row.presentationId === 78).frame, 4);
});

test('feed entry uses the confirmed frame even after it advances past the estimate', async t => {
  const f = pausedShareFixture();
  t.after(() => f.playback.dispose());
  const { pausedModel, positionMicros, frameRate } = f.options.replayStartup;
  const { init_url, segments } = f.manifest.representations[0];
  await f.playback.load(f.manifest, { ...f.options, replayStartup: {
    positionMicros: positionMicros - 1_000_000, frameRate,
    pausedReplays: { 5: { positionMicros, pausedModel } },
  } });
  assert.deepEqual(f.requests.map(row => row.url), [init_url, segments[0].url]);
  await f.playback.present(5, false, 74);
  assert.deepEqual(f.modelRequests, [f.pausedURL]);
  assert.equal(f.playback.frozenFrame, 5);
  assert.equal(f.events.at(-1).presentationId, 74);
  await f.playback.show(5, true);
  assert.deepEqual(f.modelRequests, [f.pausedURL, f.motion.url]);
  assert.equal(f.rendered.at(-1).o.initialFrame, 1);
});

test('feed entry inside indexed coverage skips the ordinary preload and ignores a bad digest', async t => {
  const f = pausedShareFixture();
  t.after(() => f.playback.dispose());
  const { pausedModel, positionMicros, frameRate } = f.options.replayStartup;
  await f.playback.load(f.manifest, { ...f.options, replayStartup: {
    positionMicros, frameRate,
    pausedReplays: { 5: { positionMicros, pausedModel: { ...pausedModel, sourceSha256: 'f'.repeat(64) } } },
  } });
  assert.deepEqual(f.modelRequests, []);
  await f.playback.present(5, false, 75);
  assert.deepEqual(f.modelRequests, [f.motion.url]);
  assert.equal(f.playback.frozenFrame, undefined);
});

test('a failed motion upgrade leaves the shared frame open and can retry', async t => {
  const f = pausedShareFixture();
  t.after(() => f.playback.dispose());
  const fetchAsset = f.playback.fetchAsset;
  let failed = false;
  f.playback.fetchAsset = (url, options) => {
    if (url === f.motion.url && !failed) {
      failed = true;
      return new Response(null, { status: 503 });
    }
    return fetchAsset(url, options);
  };
  await f.playback.load(f.manifest, f.options);
  await f.playback.present(5, false, 72);
  await f.playback.show(5, true);
  assert.equal(f.playback.frozenFrame, 5);
  assert.equal(f.playback.clock.playing, false);
  assert.equal(f.events.at(-1).frame, 5);
  assert.equal(f.events.some(event => event.type === 'error'), false);
  await f.playback.show(5, true);
  assert.equal(f.playback.frozenFrame, undefined);
  assert.equal(f.playback.clock.playing, true);
  assert.equal(f.rendered.at(-1).m.temporal.url, f.motion.url);
});

test('a paused sample for a different source model is ignored', async t => {
  const f = pausedShareFixture();
  t.after(() => f.playback.dispose());
  f.options.replayStartup.pausedModel.sourceSha256 = 'a'.repeat(64);
  await f.playback.load(f.manifest, f.options);
  await f.playback.present(5, false, 73);
  assert.deepEqual(f.modelRequests, [f.motion.url]);
  assert.equal(f.events.find(row => row.presentationId === 73).frame, 5);
});

test('loop reuses a single first-segment prefetch started while the final segment plays', async t => {
  const animation = controlledAnimation();
  const f = playbackFixture(false, false, undefined, animation);
  t.after(() => f.playback.dispose());
  const segments = f.manifest.representations[0].segments;
  await f.playback.load(f.manifest, { source, deferFirstFrame: true });
  let now = 0;
  f.playback.clock.now = () => now;
  await f.playback.present(4, false, 1);
  const countFirst = () => f.requests.filter(request => request.url === segments[0].url).length;
  assert.ok(!f.playback.pending);
  assert.equal(countFirst(), 0);

  f.playback.togglePlayback();
  const next = f.playback.pending;
  assert.equal(next.index, 0);
  f.playback.prefetch();
  assert.equal(f.playback.pending, next);
  const asset = await next.promise;
  assert.equal(asset.segment.url, segments[0].url);
  assert.ok(asset.decision.horizonSeconds > .5);
  assert.equal(countFirst(), 1);
  assert.equal(f.rendered.length, 1);

  now = 2000;
  await animation.advance();
  assert.equal(countFirst(), 1);
  assert.equal(f.playback.index, 0);
  assert.equal(f.playback.clock.playing, true);
  assert.equal(f.rendered[1].o.initialFrame, 0);
  assert.deepEqual(f.temporal.seeks, []);
});

test('playing prepares one worker, pausing cancels it, and the next switch uses the exact frame', async t => {
  const f = playbackFixture();
  t.after(() => f.playback.dispose());
  const prepared = [], frames = [];
  f.temporal.prepareNext = (scene, { signal }) => {
    prepared.push({ scene, signal });
    return async frame => { frames.push(frame); return true; };
  };
  await f.playback.load(f.manifest, { source });
  f.playback.togglePlayback();
  await f.playback.pending.promise;
  assert.equal(prepared.length, 1);
  assert.deepEqual(frames, []);
  f.playback.togglePlayback();
  assert.equal(prepared[0].signal.aborted, true);
  assert.equal(f.playback.pending, null);

  f.playback.togglePlayback();
  await f.playback.pending.promise;
  await f.playback.present(6, false, 27);
  assert.equal(prepared.length, 2);
  assert.equal(prepared[1].signal.aborted, false);
  assert.deepEqual(frames, [2]);
  assert.equal(f.rendered.length, 1, 'the cold replacement path was not used');
  assert.equal(f.events.find(event => event.presentationId === 27).frame, 6);
});

test('prefetch stays encoded when two decoded models would exceed the configured budget', async t => {
  const f = playbackFixture();
  t.after(() => f.playback.dispose());
  f.playback.abrConfig = { maxDecodedBytes: 1048576 };
  f.temporal.prepareNext = () => assert.fail('prefetch must stay encoded');
  await f.playback.load(f.manifest, { source });
  f.playback.togglePlayback();
  await f.playback.pending.promise;
  await f.playback.present(6, false, 27);
  assert.equal(f.rendered.length, 2);
  assert.equal(f.rendered[1].o.initialFrame, 2);
});

test('a newer seek cancels an adopted preparation and only acknowledges the newer frame', async t => {
  const f = playbackFixture();
  t.after(() => f.playback.dispose());
  let startActivation;
  const activated = new Promise(resolve => { startActivation = resolve; });
  let preparationSignal;
  f.temporal.prepareNext = (_, { signal }) => {
    preparationSignal = signal;
    return frame => new Promise(resolve => {
      signal.addEventListener('abort', () => resolve(false), { once: true });
      startActivation(frame);
    });
  };
  await f.playback.load(f.manifest, { source });
  f.playback.togglePlayback();
  await f.playback.pending.promise;
  const earlier = f.playback.present(6, false, 31);
  assert.equal(await activated, 2);
  await f.playback.present(1, false, 32);
  await earlier;
  assert.equal(preparationSignal.aborted, true);
  assert.equal(f.playback.index, 0);
  assert.deepEqual(f.events.filter(event => event.presentationId).map(event => event.presentationId), [32]);
  assert.ok(f.events.every(event => event.type !== 'error'));
});

test('a hidden first handoff resumes only the latest requested frame', async t => {
  const f = playbackFixture();
  t.after(() => f.playback.dispose());
  await f.playback.load(f.manifest, { source, deferFirstFrame: true });
  f.playback.pause(true);
  await f.playback.present(1, false, 10);
  await f.playback.present(6, false, 11);
  assert.equal(f.requests.length, 1);
  const ready = new Promise(resolve => {
    const notify = f.playback.notify;
    f.playback.notify = event => { notify(event); if (event.type === 'ready') resolve(event); };
  });
  f.playback.pause(false);
  const event = await ready;
  assert.equal(event.frame, 6);
  assert.equal(event.presentationId, 11);
  assert.deepEqual(f.requests.map(row => row.url), [
    f.manifest.representations[0].init_url, f.manifest.representations[0].segments[1].url,
  ]);
});

test('superseding an initial segment fetch never mounts or acknowledges the old segment', async t => {
  const f = playbackFixture();
  t.after(() => f.playback.dispose());
  await f.playback.load(f.manifest, { source, deferFirstFrame: true });
  const fetchAsset = f.playback.fetchAsset;
  let started;
  const entered = new Promise(resolve => { started = resolve; });
  f.playback.fetchAsset = (url, options) => {
    if (!url.endsWith('/model.rgs')) return fetchAsset(url, options);
    return new Promise((_, reject) => {
      started();
      options.signal.addEventListener('abort', () => reject(options.signal.reason), { once: true });
    });
  };
  const old = f.playback.present(1, false, 10);
  await entered;
  await f.playback.present(6, false, 11);
  await old;
  assert.equal(f.rendered.length, 1);
  assert.equal(f.rendered[0].m.temporal.url, f.manifest.representations[0].segments[1].url);
  assert.deepEqual(f.events.filter(row => row.type === 'ready').map(row => row.presentationId), [11]);
});

test('tampered segment never reaches replacement/renderer', async () => {
  const f = playbackFixture(true); await f.playback.load(f.manifest,{source});
  await f.playback.seek(5); assert.equal(f.rendered.length,1);
  assert.ok(f.events.some(e=>e.type==='error')); assert.equal(f.temporal.disposed,true);
});

test('legacy manifest preserves the single-model sample endpoint and hash acquisition', async () => {
  const f = playbackFixture(false, true); await f.playback.load(f.manifest,{source});
  assert.equal(f.events.find(e=>e.type==='ready').frameCount,4);
  assert.equal(f.playback.clock.duration,1.5);
  await f.playback.seek(3); assert.equal(f.playback.position,1.5);
  assert.equal(f.rendered.length,1); await f.playback.dispose();
});

test('single-model handoff overlaps initialization and reuses one download for the latest frame', { timeout: 3000 }, async t => {
  const f = playbackFixture(false, true);
  t.after(() => f.playback.dispose());
  const originalFetch = f.playback.fetchAsset;
  const init = Promise.withResolvers(), model = Promise.withResolvers(), modelStarted = Promise.withResolvers();
  const urls = [];
  f.playback.fetchAsset = async (url, options) => {
    urls.push(url);
    if (url.endsWith('/scene.json')) await init.promise;
    else {
      modelStarted.resolve();
      await model.promise;
    }
    return originalFetch(url, options);
  };
  const setup = f.playback.load(f.manifest, { source, deferFirstFrame: true });
  await modelStarted.promise;
  const representation = f.manifest.representations[0];
  assert.deepEqual(urls, [representation.init_url, representation.segments[0].url]);
  assert.deepEqual(f.events, []);
  assert.equal(f.rendered.length, 0);
  init.resolve();
  await setup;
  assert.deepEqual(f.events.map(event => event.type), ['prepared']);

  const earlier = f.playback.present(1, false, 10);
  const latest = f.playback.present(3, false, 11);
  model.resolve();
  await Promise.all([earlier, latest]);
  assert.equal(urls.length, 2);
  assert.equal(f.rendered.length, 1);
  assert.equal(f.rendered[0].o.initialFrame, 3);
  assert.deepEqual(f.events.filter(event => event.type === 'ready').map(event => event.presentationId), [11]);
});

test('hiding a single-model handoff aborts early transfer and resumes the exact frame', { timeout: 3000 }, async t => {
  const f = playbackFixture(false, true);
  t.after(() => f.playback.dispose());
  const originalFetch = f.playback.fetchAsset;
  const started = Promise.withResolvers(), aborted = Promise.withResolvers();
  let requests = 0;
  f.playback.fetchAsset = (url, options) => {
    if (!url.endsWith('.rgs') || ++requests !== 1) return originalFetch(url, options);
    started.resolve();
    return new Promise((_, reject) => options.signal.addEventListener('abort', () => {
      aborted.resolve();
      reject(options.signal.reason);
    }, { once: true }));
  };
  await f.playback.load(f.manifest, { source, deferFirstFrame: true });
  await started.promise;
  const first = f.playback.present(2, false, 9);
  f.playback.pause(true);
  await first;
  await aborted.promise;
  assert.equal(requests, 1);
  assert.equal(f.rendered.length, 0);

  const ready = Promise.withResolvers();
  f.playback.notify = event => {
    f.events.push(event);
    if (event.type === 'ready') ready.resolve(event);
  };
  f.playback.pause(false);
  const event = await ready.promise;
  assert.deepEqual([event.frame, event.presentationId, requests], [2, 9, 2]);
  assert.equal(f.rendered.length, 1);
  assert.ok(!f.events.some(event => event.type === 'error'));
});

test('invalid initialization aborts the early transfer and never draws', { timeout: 3000 }, async t => {
  const f = playbackFixture(false, true);
  t.after(() => f.playback.dispose());
  const started = Promise.withResolvers(), aborted = Promise.withResolvers();
  f.playback.fetchAsset = async (url, options) => {
    if (url.endsWith('/scene.json')) {
      await started.promise;
      return new Response('invalid scene');
    }
    started.resolve();
    return new Promise((_, reject) => options.signal.addEventListener('abort', () => {
      aborted.resolve();
      reject(options.signal.reason);
    }, { once: true }));
  };
  await f.playback.load(f.manifest, { source, deferFirstFrame: true });
  await aborted.promise;
  assert.deepEqual(f.events.map(event => event.type), ['error']);
  assert.equal(f.rendered.length, 0);
});

test('pause aborts an in-flight seek without publishing an error or stale replacement', async () => {
  const f = playbackFixture(); await f.playback.load(f.manifest,{source});
  let start;
  const entered = new Promise(resolve => { start = resolve; });
  const fetchAsset=f.playback.fetchAsset;
  f.playback.fetchAsset = (url,options) => url.endsWith('model-00001.rgs') ?
    new Promise((resolve,reject)=>{start();options.signal.addEventListener('abort',()=>reject(new DOMException('aborted','AbortError')),{once:true});}) : fetchAsset(url,options);
  const seek=f.playback.seek(5); await entered; f.playback.pause(true); await seek;
  assert.equal(f.rendered.length,1); assert.ok(!f.events.some(e=>e.type==='error'));
  f.playback.pause(false); await f.playback.seek(1); assert.equal(f.temporal.frame,1);
  await f.playback.dispose();
});

test('asset bounds are checked before fetch and body readers cancel on timeout and abort', async () => {
  let calls=0, cancelled=0;
  const playback=new TransportPlayback({transferTimeoutMs:10, fetchAsset:async()=>{
    calls++; return new Response(new ReadableStream({pull(){},cancel(){cancelled++;}}));
  }});
  await assert.rejects(playback.read('https://media.test/model.rgs',33554433,new AbortController().signal));
  assert.equal(calls,0);
  await assert.rejects(playback.read('https://media.test/model.rgs',4,new AbortController().signal),{name:'TimeoutError'});
  assert.equal(cancelled,1);
  const controller=new AbortController();
  const pending=playback.read('https://media.test/model.rgs',4,controller.signal);
  await new Promise(resolve=>setTimeout(resolve,0)); controller.abort();
  await assert.rejects(pending,{name:'AbortError'}); assert.equal(cancelled,2);
});
test('late fetch completions after timeout are cancelled, not used', async () => {
  let finish,cancelled=0;
  const playback=new TransportPlayback({transferTimeoutMs:5,fetchAsset:()=>new Promise(resolve=>{finish=resolve;})});
  const pending=playback.read('https://media.test/model.rgs',4,new AbortController().signal);
  await assert.rejects(pending,{name:'TimeoutError'});
  finish(new Response(new ReadableStream({cancel(){cancelled++;}})));
  await new Promise(resolve=>setTimeout(resolve,0)); assert.equal(cancelled,1);
});

test('outer session rejects transport redirects and binds API identity to requested manifest', async () => {
  const {SceneSession}=await import('../src/session.js');
  const session=new SceneSession({createViewer(){},frameLoader:{dispose(){}},notify(){}});
  session.liveOptions={};
  session.fetchManifest=async(url,options)=>{
    assert.equal(options.redirect,'error'); assert.equal(options.credentials,'omit');
    return {ok:true,url:'https://media.test/manifests/other/r2.json',headers:new Headers(),body:new Response(JSON.stringify(manifest())).body};
  };
  await assert.rejects(session.manifestFrom(source,new AbortController().signal),/redirected/);
  session.fetchManifest=async()=>({ok:true,url:source,headers:new Headers(),body:new Response(JSON.stringify({...manifest(),clip_id:'other'})).body});
  await assert.rejects(session.manifestFrom(source,new AbortController().signal),/identity/);
  session.liveOptions={transportIdentity:{clipId:'clip',revision:'r1',codec:'rangle-temporal-rgs1'}};
  session.fetchManifest=async()=>({ok:true,url:source,headers:new Headers(),body:new Response(JSON.stringify(manifest())).body});
  await assert.rejects(session.manifestFrom(source,new AbortController().signal),/Invalid transport/);
});

test('expected transport never downgrades to an unproved scene and manifest bodies are bounded/cancellable', async () => {
  const {SceneSession}=await import('../src/session.js');
  const session=new SceneSession({createViewer(){},frameLoader:{dispose(){}},notify(){}});
  session.liveOptions={transportIdentity:{clipId:'clip',revision:'r1',codec:'rangle-temporal-rgs1-segments-v1'}};
  const scene={version:1,frameRate:2,frames:['a.splat'],camera:{position:[0,0,3],lookAt:[0,0,0],up:[0,1,0],fovYDegrees:45},attribution:{label:'x',source:'https://source.test/',license:'CC BY 4.0'}};
  session.fetchManifest=async()=>({ok:true,url:source,headers:new Headers(),body:new Response(JSON.stringify(scene)).body});
  await assert.rejects(session.manifestFrom(source,new AbortController().signal),/Invalid transport/);
  let cancelled=0;
  session.fetchManifest=async()=>({ok:true,url:source,headers:new Headers({'Content-Length':'50000000'}),
    body:new ReadableStream({cancel(){cancelled++;}}),text(){throw Error('Unbounded text path used');}});
  await assert.rejects(session.manifestFrom(source,new AbortController().signal),/too large/); assert.equal(cancelled,1);
  session.fetchManifest=async()=>({ok:true,url:source,headers:new Headers(),body:new ReadableStream({
    start(c){c.enqueue(new Uint8Array(1048577));},cancel(){cancelled++;}})});
  await assert.rejects(session.manifestFrom(source,new AbortController().signal),/too large/); assert.equal(cancelled,2);
  let entered;
  const reading=new Promise(resolve=>{entered=resolve;});
  session.fetchManifest=async()=>({ok:true,url:source,headers:new Headers(),body:new ReadableStream({pull(){entered();},cancel(){cancelled++;}})});
  const controller=new AbortController(), pending=session.manifestFrom(source,controller.signal);
  await reading; controller.abort(); await assert.rejects(pending,{name:'AbortError'}); assert.equal(cancelled,3);
});

test('explicit cancellation invalidates an awaited prefetch and retains the displayed global position', async () => {
  const f=playbackFixture(); await f.playback.load(f.manifest,{source});
  let start,finish;
  const entered=new Promise(resolve=>{start=resolve;});
  const fetchAsset=f.playback.fetchAsset;
  f.playback.fetchAsset=(url,options)=>url.endsWith('model-00001.rgs')?
    new Promise(resolve=>{start();finish=()=>resolve(new Response(Uint8Array.of(1,1,2,3)));}):fetchAsset(url,options);
  f.playback.prefetch(); await entered;
  const seek=f.playback.seek(5); f.playback.cancelReplacement(); finish(); await seek;
  assert.equal(f.rendered.length,1); assert.equal(f.playback.index,0);
  assert.equal(f.playback.position,0); assert.equal(f.playback.clock.value(),0);
  assert.ok(!f.events.some(e=>e.presentationId!==undefined || e.type==='error'));
  await f.playback.dispose();
});

test('new viewer reuses verified encoded bytes while keeping cached speed out of ABR', async () => {
  const storage = new MemoryStorage(), locks = new MemoryLocks();
  const first = playbackFixture(false, true, new SegmentCache({ storage, locks }));
  await first.playback.load(first.manifest, { source }); assert.ok(first.playback.abr.fast > 0);
  structuredClone(first.rendered[0].o.bytes, { transfer: [first.rendered[0].o.bytes] });
  await first.playback.dispose();
  const next = playbackFixture(false, true, new SegmentCache({ storage, locks }));
  await next.playback.load(next.manifest, { source });
  assert.equal(next.requests.filter(r => r.url.endsWith('.rgs')).length, 0);
  assert.equal(next.rendered.length, 1); assert.equal(next.playback.abr.fast, undefined); assert.equal(next.playback.abr.slow, undefined);
  await next.playback.dispose();
});
test('corrupt cache bytes are evicted and fetched again before rendering', async () => {
  const storage = new MemoryStorage(), locks = new MemoryLocks();
  const first = playbackFixture(false, true, new SegmentCache({ storage, locks }));
  await first.playback.load(first.manifest, { source }); await first.playback.dispose();
  storage.entries.values().next().value.bytes[0] ^= 255;
  const next = playbackFixture(false, true, new SegmentCache({ storage, locks }));
  await next.playback.load(next.manifest, { source });
  assert.equal(next.requests.filter(r => r.url.endsWith('.rgs')).length, 1);
  assert.equal(next.rendered.length, 1); assert.deepEqual([...new Uint8Array(next.rendered[0].o.bytes)], [0,1,2,3]);
  assert.ok(next.playback.abr.fast > 0); await next.playback.dispose();
});
test('unavailable cache never fails a successful verified model transfer', async () => {
  const storage = new MemoryStorage(); storage.failPut = true;
  const first = playbackFixture(false, true, new SegmentCache({ storage, locks: new MemoryLocks() }));
  await first.playback.load(first.manifest, { source });
  assert.equal(first.rendered.length, 1); assert.ok(first.playback.abr.fast > 0); assert.equal(storage.entries.size, 0);
  assert.ok(!first.events.some(e => e.type === 'error')); await first.playback.dispose();
});

test('an already cancelled acquisition never starts another network request', async () => {
  let calls = 0;
  const playback = new TransportPlayback({ fetchAsset: async () => { calls++; return new Response(new Uint8Array(4)); } });
  const stop = new AbortController(); stop.abort();
  await assert.rejects(playback.read('https://media.test/model.rgs', 4, stop.signal), { name: 'AbortError' });
  assert.equal(calls, 0);
});

test('a model whose public response expires during transfer is displayed but never cached', async t => {
  let now = 1000; t.mock.method(Date, 'now', () => now);
  const storage = new MemoryStorage(), locks = new MemoryLocks();
  const f = playbackFixture(false, true, new SegmentCache({ storage, locks }));
  const fetch = f.playback.fetchAsset;
  f.playback.fetchAsset = async (url, options) => {
    const response = await fetch(url, options);
    if (!url.endsWith('.rgs')) return response;
    return { status: 200, headers: new Headers({ 'Cache-Control': 'public,max-age=1', Age: '0' }), body: { getReader() {
      const reader = response.body.getReader();
      return { async read() { now += 5000; return reader.read(); }, cancel: () => reader.cancel(), releaseLock: () => reader.releaseLock() };
    } } };
  };
  await f.playback.load(f.manifest, { source });
  assert.equal(f.rendered.length, 1); assert.equal(storage.entries.size, 0); assert.ok(f.playback.abr.fast > 0);
  await f.playback.dispose();
});


function controlledAnimation() {
  let next = 0;
  const callbacks = new Map();
  return {
    requestFrame(callback) { callbacks.set(++next, callback); return next; },
    cancelFrame(id) { callbacks.delete(id); },
    get pending() { return callbacks.size; },
    async advance(count = 1) {
      for (let i = 0; i < count; i++) {
        assert.equal(callbacks.size, 1, 'playback owns one pending animation callback');
        const [id, callback] = callbacks.entries().next().value;
        callbacks.delete(id);
        callback();
        await new Promise(resolve => setImmediate(resolve));
      }
    },
  };
}
const playbackMessages = fixture => fixture.events.filter(message => message.type === 'playback');

test('stationary paused RAF callbacks emit one playback message without changing the protocol', async t => {
  const animation = controlledAnimation();
  const f = playbackFixture(false, false, undefined, animation);
  t.after(() => f.playback.dispose());
  await f.playback.load(f.manifest, { source });
  f.playback.clock.now = () => 0;
  f.playback.clock.seek(0);
  await animation.advance(60);
  assert.deepEqual(playbackMessages(f), [
    { type: 'playback', positionSeconds: 0, playing: false, playIntent: false },
  ]);
  assert.equal(f.events.filter(message => message.type === 'ready').length, 1);
  assert.equal(f.temporal.frame, 0);
});

test('dedup retains play/pause and every changed committed playback position', async t => {
  const animation = controlledAnimation();
  const f = playbackFixture(false, false, undefined, animation);
  t.after(() => f.playback.dispose());
  await f.playback.load(f.manifest, { source });
  let now = 0;
  f.playback.clock.now = () => now;
  f.playback.clock.seek(0);
  await animation.advance();
  f.playback.togglePlayback();
  await animation.advance();
  await animation.advance(60);
  now = 500;
  await animation.advance(2); // The same next-RAF commit behavior as before.
  f.playback.togglePlayback();
  await animation.advance(60);
  assert.deepEqual(playbackMessages(f), [
    { type: 'playback', positionSeconds: 0, playing: false, playIntent: false },
    { type: 'playback', positionSeconds: 0, playing: true, playIntent: true },
    { type: 'playback', positionSeconds: .5, playing: true, playIntent: true },
    { type: 'playback', positionSeconds: .5, playing: false, playIntent: false },
  ]);
  assert.equal(f.temporal.frame, 1);
});

test('same-state seeks and presentations still publish loading and every ready acknowledgement', async t => {
  const animation = controlledAnimation();
  const f = playbackFixture(false, false, undefined, animation);
  t.after(() => f.playback.dispose());
  await f.playback.load(f.manifest, { source, deferFirstFrame: true });
  f.playback.clock.now = () => 0;
  f.playback.clock.seek(0);
  assert.equal(f.events.filter(message => message.type === 'prepared').length, 1);
  await f.playback.present(1, true, 7);
  await f.playback.present(1, true, 8);
  await f.playback.seek(1);
  await f.playback.present(2, false, 9);
  assert.equal(f.events.filter(message => message.type === 'loading').length, 4);
  assert.deepEqual(f.events.filter(message => message.type === 'ready').map(message =>
    [message.frame, message.presentationId, message.playing]),
  [[1, 7, true], [1, 8, true], [1, undefined, true], [2, 9, false]]);
  assert.deepEqual(playbackMessages(f), [
    { type: 'playback', positionSeconds: .5, playing: true, playIntent: true },
    { type: 'playback', positionSeconds: 1, playing: false, playIntent: false },
  ]);
});

test('visibility suspension keeps play intent and excludes hidden time after resuming', async t => {
  const animation = controlledAnimation();
  const f = playbackFixture(false, false, undefined, animation);
  t.after(() => f.playback.dispose());
  await f.playback.load(f.manifest, { source });
  let now = 0;
  f.playback.clock.now = () => now;
  f.playback.clock.seek(0);
  await animation.advance();
  f.playback.togglePlayback();
  await animation.advance();
  now = 500;
  await animation.advance(2);
  const beforeHidden = playbackMessages(f).length;
  f.playback.pause(true);
  now = 5500;
  await animation.advance(60);
  assert.equal(f.playback.clock.value(), .5);
  assert.equal(playbackMessages(f).length, beforeHidden);
  f.playback.pause(false);
  await animation.advance();
  assert.equal(f.playback.clock.playing, true);
  assert.equal(playbackMessages(f).length, beforeHidden);
  now = 6000;
  await animation.advance(2);
  assert.deepEqual(playbackMessages(f).at(-1),
    { type: 'playback', positionSeconds: 1, playing: true, playIntent: true });
  assert.equal(playbackMessages(f).length, beforeHidden + 1);
  assert.equal(f.temporal.frame, 2);
  await f.playback.dispose();
  assert.equal(animation.pending, 0);
});
