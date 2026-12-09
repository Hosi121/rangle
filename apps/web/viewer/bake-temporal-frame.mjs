import { createHash } from 'node:crypto';
import { readFile, stat, writeFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
import { constants, gzipSync } from 'node:zlib';
import { decodeTemporal, frozenLifetime, frozenPeak, MAX_TEMPORAL_BYTES, packFrozenTemporal, packTemporal,
  temporalHeader } from './src/temporal-codec.js';
import { opacityByte } from './src/temporal-sort.js';

const headerBytes = 32, rowBytes = 56, staticBytes = 32;
const digest = bytes => createHash('sha256').update(bytes).digest('hex');

function pausedPeaks(life, endTime) {
  const peaks = new Float32Array(256);
  for (let alpha = 1; alpha < peaks.length; alpha++) {
    // A multiple of 1/512 fits in a few significand bits, with enough headroom
    // for the lifetime factor before rounding back to the same 8-bit opacity.
    const peak = frozenPeak(alpha);
    if (opacityByte(peak, 0, 0, life) !== alpha || opacityByte(peak, endTime, 0, life) !== alpha) {
      throw new Error('Paused opacity changes across the model timeline');
    }
    peaks[alpha] = peak;
  }
  return peaks;
}

/** Keep the centres, shapes and quantized opacities of one paused RGS1 frame. */
export function bakeTemporalFrame(raw, frame) {
  const { count, frameRate, frameCount, duration, compressed } = temporalHeader(raw);
  if (compressed || !Number.isSafeInteger(frame) || frame < 0 || frame >= frameCount) {
    throw new Error('Expected a decoded model and an in-range frame');
  }
  const time = Math.fround(frame / frameRate);
  const source = new Uint8Array(raw);
  const floats = new Float32Array(raw);
  const packed = new Uint8Array(raw.byteLength);
  const baked = new Float32Array(packed.buffer);
  const sourceIds = new Uint32Array(count);
  packed.set(source.subarray(0, headerBytes));
  // Make the quantized alpha constant even if an independent hold is played.
  const life = frozenLifetime(duration);
  const peaks = pausedPeaks(life, Math.fround(Math.max(duration, (frameCount - 1) / frameRate)));
  let used = 0;
  for (let index = 0; index < count; index++) {
    const from = (headerBytes + index * rowBytes) / 4;
    const centreTime = floats[from + 11], sigma = floats[from + 12], peak = floats[from + 13];
    if (!Number.isFinite(centreTime) || !Number.isFinite(sigma) || sigma <= 0 ||
        !Number.isFinite(peak) || peak < 0 || peak > 1) {
      throw new Error('Invalid temporal primitive opacity');
    }
    const alpha = opacityByte(peak, time, centreTime, sigma);
    if (alpha === 0) continue;
    const to = (headerBytes + used * rowBytes) / 4;
    packed.set(source.subarray(from * 4, from * 4 + staticBytes), to * 4);
    const delta = Math.fround(time - centreTime);
    for (let axis = 0; axis < 3; axis++) {
      const centre = Math.fround(floats[from + axis] + Math.fround(floats[from + axis + 8] * delta));
      if (!Number.isFinite(centre)) throw new Error('Invalid baked centre');
      baked[to + axis] = centre;
    }
    // Temporal rendering gets its opacity from the peak below. Keep the
    // unused static alpha byte uniform so it compresses into a single run.
    packed[to * 4 + 27] = 255;
    baked[to + 12] = life;
    baked[to + 13] = peaks[alpha];
    sourceIds[used++] = index;
  }
  if (!used) throw new Error('Paused frame has no visible primitives');
  new DataView(packed.buffer).setUint32(8, used, true);
  return { raw: packed.buffer.slice(0, headerBytes + used * rowBytes),
    sourceIds: sourceIds.subarray(0, used) };
}

function compressColumns(bytes) {
  const original = gzipSync(bytes, { level: 9 });
  const filtered = gzipSync(bytes, { level: 9, strategy: constants.Z_FILTERED });
  return filtered.length < original.length ? filtered : original;
}

export async function encodePausedFrame(encoded, frame) {
  const original = await decodeTemporal(encoded);
  const { raw, sourceIds } = bakeTemporalFrame(original, frame);
  const selected = [packTemporal(raw, compressColumns), packFrozenTemporal(raw, compressColumns)]
    .reduce((best, candidate) => candidate.byteLength < best.byteLength ? candidate : best, raw);
  if (!Buffer.from(await decodeTemporal(selected)).equals(Buffer.from(raw))) {
    throw new Error('Paused frame compression changed its decoded bytes');
  }
  return { encoded: selected, raw, sourceIds, original };
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  try {
    const [inputPath, outputPath, frameArg, ...extra] = process.argv.slice(2);
    if (!inputPath || !outputPath || !/^\d+$/.test(frameArg ?? '') || extra.length) {
      throw new Error('Usage: node bake-temporal-frame.mjs input.rgs output.rgs frame_index');
    }
    const info = await stat(inputPath);
    if (!info.isFile() || info.size > MAX_TEMPORAL_BYTES) throw new Error('Expected a regular, bounded RGS1 file');
    const input = Uint8Array.from(await readFile(inputPath));
    const frame = Number(frameArg);
    const { encoded, sourceIds } = await encodePausedFrame(input.buffer, frame);
    await writeFile(outputPath, new Uint8Array(encoded), { flag: 'wx' });
    console.log(JSON.stringify({ frame, sourceBytes: input.byteLength,
      frameBytes: encoded.byteLength, visiblePoints: sourceIds.length,
      sourceSHA256: digest(input), frameSHA256: digest(new Uint8Array(encoded)) }));
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}
