/** Preview and scene seconds share a clock only when the publisher binds them. */
export function handoffTimeline(manifest, options) {
  const timeline = manifest.timeline;
  let mapping = options.mapping ?? null;
  if (timeline !== undefined) {
    if (!timeline || typeof timeline.previewUrl !== 'string' ||
        ![timeline.previewStartSeconds, timeline.sceneStartSeconds].every(value =>
          Number.isFinite(value) && value >= 0)) throw new Error('Invalid scene timeline');
    const preview = new URL(timeline.previewUrl, options.source);
    if (!['http:', 'https:'].includes(preview.protocol)) throw new Error('Invalid preview timeline');
    mapping = preview.href === options.previewUrl ? timeline : null;
  }
  if (mapping && ![mapping.previewStartSeconds, mapping.sceneStartSeconds].every(value =>
    Number.isFinite(value) && value >= 0)) throw new Error('Invalid preview mapping');
  return { frameRate: manifest.frameRate,
    frameCount: manifest.temporal ? manifest.frameCount : manifest.frames.length,
    mapping: mapping ? { previewStartSeconds: mapping.previewStartSeconds,
      sceneStartSeconds: mapping.sceneStartSeconds } : null };
}

export function handoffFrame(positionMicros, mapping, frameRate, frameCount) {
  const micros = positionMicros - Math.round(mapping.previewStartSeconds * 1e6) +
    Math.round(mapping.sceneStartSeconds * 1e6);
  return Math.max(0, Math.min(frameCount - 1,
    Math.round(micros * frameRate / 1e6)));
}

export function handoffSegment(positionMicros, mapping, frameRate, framesPerSegment, segmentCount) {
  const frame = handoffFrame(positionMicros, mapping, frameRate, framesPerSegment * segmentCount);
  return Math.floor(frame / framesPerSegment);
}

export function predictedHandoff(segments, { mapping, replayStartup } = {}, singleModel = false) {
  const { positionMicros, frameRate } = replayStartup ?? {};
  if (!Number.isSafeInteger(positionMicros) || positionMicros < 0 || positionMicros > 86400000000 ||
      !Number.isFinite(frameRate) || frameRate < 1 || frameRate > 240 ||
      !mapping || ![mapping.previewStartSeconds, mapping.sceneStartSeconds].every(value =>
        Number.isFinite(value) && value >= 0 && value <= 86400)) return null;
  const coverage = segments[0].duration_seconds;
  // The single-model duration ends at the last sample, while segments cover a full interval.
  const lastSample = singleModel ? 1 : 0;
  const frames = Math.round(coverage * frameRate) + lastSample;
  if (!Number.isSafeInteger(frames * segments.length) || frames < 1 ||
      Math.abs((frames - lastSample) / frameRate - coverage) > 1e-6 ||
      segments.some((segment, index) => Math.abs(segment.duration_seconds - coverage) > 1e-6 ||
        Math.abs(segment.start_seconds - index * coverage) > 1e-6)) return null;
  const frame = handoffFrame(positionMicros, mapping, frameRate, frames * segments.length);
  return { frame, index: Math.floor(frame / frames), framesPerSegment: frames };
}
