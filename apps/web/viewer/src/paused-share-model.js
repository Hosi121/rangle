import { handoffFrame } from './playback-handoff.js';
import { MAX_PREWARM_SEGMENT_BYTES } from './transport-fetch.js';

/** Only accept a paused sample published for the selected model and frame. */
export function pausedShareModel(startup, { manifest, representation, mapping, scene, applicationOrigin, maxDecodedBytes }) {
  const sample = startup?.pausedModel, micros = startup?.positionMicros;
  if (!['rangle-temporal-rgs1', 'rangle-temporal-rgs1-segments-v1'].includes(manifest.codec) || !sample || !mapping ||
      !Number.isSafeInteger(micros) || micros < 0 || micros > 86400000000 || micros % 1000 ||
      !Number.isSafeInteger(sample.frame) || !Number.isSafeInteger(sample.size_bytes) ||
      sample.size_bytes <= 32 || sample.size_bytes > MAX_PREWARM_SEGMENT_BYTES ||
      typeof sample.sha256 !== 'string' || !/^[a-f0-9]{64}$/.test(sample.sha256) ||
      representation.peak_decoded_bytes * 2 > maxDecodedBytes) return null;
  const segments = representation.segments;
  const frame = handoffFrame(micros, mapping, scene.frameRate, scene.frameCount * segments.length);
  const segment = segments[Math.floor(frame / scene.frameCount)];
  if (frame !== sample.frame || sample.sourceSha256 !== segment.sha256 ||
      sample.size_bytes >= segment.size_bytes) return null;
  const expected = `/demo/share/${manifest.clip_id}/${manifest.revision}-${micros / 1000}ms.rgs`;
  if (sample.url !== expected || !applicationOrigin) return null;
  let url;
  try { url = new URL(expected, applicationOrigin); } catch { return null; }
  if (!['http:', 'https:'].includes(url.protocol) || url.origin !== applicationOrigin) return null;
  return { frame, representation, segment: {
    index: segment.index, url: url.href, size_bytes: sample.size_bytes, sha256: sample.sha256,
  } };
}

/** Resolve all published candidates against the scene's actual timeline and source digest. */
export function pausedReplayModels(startup, context) {
  const replays = new Map();
  const entries = Object.entries(startup?.pausedReplays ?? {});
  if (entries.length <= 64) {
    for (const [key, sample] of entries) {
      const model = pausedShareModel(sample, context);
      if (model && key === String(model.frame)) replays.set(model.frame, model);
    }
  }
  const shared = pausedShareModel(startup, context);
  if (shared) replays.set(shared.frame, shared);
  return replays;
}
