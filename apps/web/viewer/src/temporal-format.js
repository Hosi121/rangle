import { SplatBuffer } from '@mkkellogg/gaussian-splats-3d';
import { Quaternion } from 'three';
import { temporalHeader } from './temporal-codec.js';

export { MAX_TEMPORAL_BYTES } from './temporal-codec.js';
export const MOTION_TEXTURE_WIDTH = 2048;

const sdkLayout = SplatBuffer.CompressionLevels[0];
const sdkStride = 11;
if (sdkLayout.BytesPerCenter !== 12 || sdkLayout.BytesPerScale !== 12 ||
    sdkLayout.BytesPerRotation !== 16 || sdkLayout.BytesPerColor !== 4 ||
    sdkLayout.SphericalHarmonicsDegrees[0].BytesPerSplat !== sdkStride * 4) {
  throw new Error('Unexpected uncompressed SDK splat layout');
}

/** RGS1 retains canonical IDs: the SDK's spatial partitioner must not reorder them. */
export function prepareTemporal(data) {
  const { count, frameCount, frameRate, duration, compressed } = temporalHeader(data);
  if (compressed) throw new Error('Temporal model must be decompressed before preparation');
  const { splatBuffer, splatBufferDataOffsetBytes } = SplatBuffer.preallocateUncompressed(count, 0);
  const input = new Uint8Array(data);
  const words = new Uint32Array(data);
  const floats = new Float32Array(data);
  const sdkWords = new Uint32Array(splatBuffer.bufferData, splatBufferDataOffsetBytes);
  const sdkFloats = new Float32Array(splatBuffer.bufferData, splatBufferDataOffsetBytes);
  const sdkBytes = new Uint8Array(splatBuffer.bufferData, splatBufferDataOffsetBytes);
  const rotation = new Quaternion();
  const floatFields = [0, 1, 2, 3, 4, 5, 8, 9, 10, 11, 12, 13];
  const motion = new Float32Array(count * 9);
  const textureHeight = Math.ceil(count * 2 / MOTION_TEXTURE_WIDTH);
  const texture = new Float32Array(MOTION_TEXTURE_WIDTH * textureHeight * 4);
  for (let i = 0; i < count; i++) {
    const source = 8 + i * 14, target = i * 8, model = i * 9;
    for (const k of floatFields) {
      if (!Number.isFinite(floats[source + k])) throw new Error('Non-finite temporal primitive');
    }
    const sigma = floats[source + 12], peak = floats[source + 13];
    if (floats[source + 3] <= 0 || floats[source + 4] <= 0 || floats[source + 5] <= 0 || sigma <= 0 ||
        !Number.isFinite(Math.fround(1 / sigma)) || peak < 0 || peak > 1) throw new Error('Invalid temporal primitive');

    // Match the pinned SDK's zero-SH parser one record at a time. Its native
    // layout is xyz centre, xyz scale, wxyz float32 quaternion, then RGBA.
    const splat = i * sdkStride;
    for (let k = 0; k < 6; k++) sdkWords[splat + k] = words[source + k];
    const packed = (source + 7) * 4;
    rotation.set((input[packed + 1] - 128) / 128, (input[packed + 2] - 128) / 128,
      (input[packed + 3] - 128) / 128, (input[packed] - 128) / 128).normalize();
    sdkFloats[splat + 6] = rotation.w;
    sdkFloats[splat + 7] = rotation.x;
    sdkFloats[splat + 8] = rotation.y;
    sdkFloats[splat + 9] = rotation.z;
    sdkWords[splat + 10] = words[source + 6];
    // Opacity is evaluated from the float32 peak, rather than culled at t=0.
    sdkBytes[(splat + 10) * 4 + 3] = 255;
    for (let k = 0; k < 3; k++) {
      motion[model + k] = floats[source + k];
      motion[model + 3 + k] = floats[source + 8 + k];
      texture[target + k] = floats[source + 8 + k];
    }
    motion[model + 6] = texture[target + 3] = floats[source + 11];
    motion[model + 7] = texture[target + 4] = sigma;
    motion[model + 8] = texture[target + 5] = peak;
  }
  return { count, frameCount, frameRate, duration, textureHeight, motion, texture, buffer: splatBuffer.bufferData };
}
