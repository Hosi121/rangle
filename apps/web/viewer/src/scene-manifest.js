import { validIntrinsics } from './camera-intrinsics.js';
import { exactFields } from './strict-json.js';

export function httpUrl(value, base) {
  const url = new URL(value, base);
  if (!['http:', 'https:'].includes(url.protocol)) throw new Error('Invalid URL');
  return url;
}

export function parseManifest(input, source) {
  const vector = (value) => Array.isArray(value) && value.length === 3 && value.every(Number.isFinite);
  const camera = input?.camera;
  const focus = point => vector(point) && vector(camera?.position) &&
    point.some((value, index) => value !== camera.position[index]) &&
    Number.isFinite(Math.hypot(...point.map((value, index) => value - camera.position[index])));
  const track = camera?.replayFocusTrack;
  const trackValid = exactFields(track, ['firstFrame', 'positions']) &&
    Number.isSafeInteger(track.firstFrame) && track.firstFrame >= 0 &&
    Array.isArray(track.positions) && track.positions.length > 0 && track.positions.length <= 512 &&
    Number.isSafeInteger(track.firstFrame + track.positions.length) && track.positions.every(focus);
  const temporal = input?.temporal;
  const temporalValid = exactFields(temporal, ['url']) && temporal.url === 'model.rgs' &&
    Number.isInteger(input.frameCount) && input.frameCount >= 2 && input.frameCount <= 15000 &&
    input.frameRate <= 240;
  const shape = exactFields(input, ['version', 'frameRate', 'camera', 'attribution', ...(temporal ? ['temporal', 'frameCount'] : ['frames'])], ['timeline']) &&
    exactFields(camera, ['position', 'lookAt', 'up', 'fovYDegrees'],
      ['referenceImageHeight', 'referenceImageWidth', 'intrinsics', 'replayFocus', 'replayFocusTrack']) &&
    exactFields(input.attribution, ['label', 'source', 'license']) &&
    (camera.intrinsics === undefined || exactFields(camera.intrinsics, ['width', 'height', 'fx', 'fy', 'cx', 'cy'])) &&
    (input.timeline === undefined || (exactFields(input.timeline, ['previewUrl', 'previewStartSeconds', 'sceneStartSeconds']) &&
      typeof input.timeline.previewUrl === 'string' && input.timeline.previewUrl.length > 0 &&
      [input.timeline.previewStartSeconds, input.timeline.sceneStartSeconds].every(value => Number.isFinite(value) && value >= 0)));
  if (!shape || input?.version !== 1 || !Number.isFinite(input.frameRate) || input.frameRate <= 0 ||
      (temporal ? !temporalValid : !Array.isArray(input.frames) || input.frames.length === 0) ||
      !vector(camera?.position) || !vector(camera?.lookAt) || !vector(camera?.up) ||
      !camera.up.some((value) => value !== 0) ||
      camera.position.every((value, index) => value === camera.lookAt[index]) ||
      (camera.replayFocus !== undefined && !focus(camera.replayFocus)) ||
      (track !== undefined && (!temporal || !trackValid || camera.replayFocus !== undefined)) ||
      !Number.isFinite(camera.fovYDegrees) || camera.fovYDegrees <= 0 || camera.fovYDegrees >= 180 ||
      (camera.referenceImageHeight !== undefined && (!Number.isInteger(camera.referenceImageHeight) ||
        camera.referenceImageHeight < 64 || camera.referenceImageHeight > 2160)) ||
      (camera.intrinsics !== undefined && !validIntrinsics(camera.intrinsics)) ||
      (camera.referenceImageWidth !== undefined && (camera.referenceImageHeight === undefined ||
        !Number.isInteger(camera.referenceImageWidth) || camera.referenceImageWidth < 1 || camera.referenceImageWidth > 16384)) ||
      !['label', 'source', 'license'].every((key) => typeof input.attribution?.[key] === 'string' && input.attribution[key].trim())) {
    throw new Error('Invalid scene manifest');
  }
  httpUrl(input.attribution.source, source);
  if (temporal) {
    const url = httpUrl(temporal.url, source);
    if (!url.pathname.endsWith('.rgs')) throw new Error('Invalid temporal format');
    return { ...input, temporal: { url: url.href } };
  }
  const frames = input.frames.map((value) => {
    if (typeof value !== 'string' || !value) throw new Error('Invalid frame');
    const url = httpUrl(value, source);
    if (!url.pathname.endsWith('.splat')) throw new Error('Invalid frame format');
    return url.href;
  });
  return { ...input, frames };
}
