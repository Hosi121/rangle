function scaledOpacity(peak, ratio) {
  const exponent = Math.fround(-.5 * Math.fround(ratio * ratio));
  return Math.fround(Math.fround(peak * Math.fround(Math.exp(exponent))) * 255);
}

/** Opacity is quantized like the existing snapshots, including ties-to-even. */
export function opacityByte(peak, time, centre, duration) {
  const ratio = Math.fround(Math.fround(time - centre) / duration);
  const value = scaledOpacity(peak, ratio);
  const floor = Math.floor(value), fraction = value - floor;
  return fraction === .5 ? floor + (floor & 1) : Math.round(value);
}

function visibleAt(peak, ratio) {
  const distance = Math.abs(ratio);
  // For valid peaks in [0, 1], 255 * exp(-8) < 0.5. Conversely,
  // 255 * exp(-2) / 64 > 0.5. Both bounds leave room for float32 rounding.
  if (distance >= 4) return false;
  if (distance <= 2 && peak >= 1 / 64) return true;
  // A tie at half a byte rounds to zero.
  return scaledOpacity(peak, ratio) > .5;
}

/** Stable float32 radix sort, back to front, using the actual moving centres. */
export class TemporalSorter {
  constructor(motion) {
    this.motion = motion;
    this.count = motion.length / 9;
    this.keys = new Uint32Array(this.count);
    this.depths = new Float32Array(this.keys.buffer);
    this.ids = new Uint32Array(this.count);
    this.scratch = new Uint32Array(this.count);
    this.buckets = new Uint32Array(4 * 256);
  }

  sort(time, view, output = new Uint32Array(this.count)) {
    time = Math.fround(time);
    // Keep positions for one paused time only. Moving playback does not
    // allocate or touch the cache until a time has actually repeated.
    if (this.lastTime === time && !this.centres) {
      this.centres = new Float32Array(this.count * 3);
      this.visible = new Uint32Array(this.count);
    }
    const repeated = this.sampleTime === time;
    const remember = this.lastTime === time && !repeated;
    this.lastTime = time;
    let active = 0, sampled = 0;
    const count = repeated ? this.sampleCount : this.count;
    const { buckets, keys, depths, ids } = this;
    buckets.fill(0);
    for (let index = 0; index < count; index++) {
      const i = repeated ? this.visible[index] : index;
      let x, y, z;
      if (repeated) {
        x = this.centres[index * 3];
        y = this.centres[index * 3 + 1];
        z = this.centres[index * 3 + 2];
      } else {
        const offset = i * 9, p = this.motion;
        const delta = Math.fround(time - p[offset + 6]);
        if (!visibleAt(p[offset + 8], Math.fround(delta / p[offset + 7]))) continue;
        x = Math.fround(p[offset] + Math.fround(p[offset + 3] * delta));
        y = Math.fround(p[offset + 1] + Math.fround(p[offset + 4] * delta));
        z = Math.fround(p[offset + 2] + Math.fround(p[offset + 5] * delta));
        if (remember) {
          this.centres[sampled * 3] = x;
          this.centres[sampled * 3 + 1] = y;
          this.centres[sampled * 3 + 2] = z;
          this.visible[sampled++] = i;
        }
      }
      const depth = view[2] * x + view[6] * y + view[10] * z + view[14];
      if (!Number.isFinite(depth)) continue;
      depths[i] = depth;
      const bits = keys[i];
      const key = bits & 0x80000000 ? ~bits : bits ^ 0x80000000;
      keys[i] = key;
      ids[active++] = i;
      // Rearranging IDs cannot change any digit's counts. Gather them while
      // the depth key is in hand rather than walking the keys four more times.
      buckets[key & 255]++;
      buckets[256 + ((key >>> 8) & 255)]++;
      buckets[512 + ((key >>> 16) & 255)]++;
      buckets[768 + (key >>> 24)]++;
    }
    if (remember) {
      this.sampleCount = sampled;
      this.sampleTime = time;
    }
    let from = ids, to = this.scratch;
    for (let shift = 0; shift < 32; shift += 8) {
      const offset = (shift >>> 3) * 256;
      let sum = 0, occupied = 0;
      for (let index = offset; index < offset + 256; index++) {
        const size = buckets[index];
        buckets[index] = sum;
        sum += size;
        if (size) occupied++;
      }
      if (occupied <= 1) continue;
      for (let i = 0; i < active; i++) {
        const id = from[i];
        to[buckets[offset + ((keys[id] >>> shift) & 255)]++] = id;
      }
      const previous = from;
      from = to;
      to = previous;
    }
    output.set(from.subarray(0, active));
    return { indexes: output, active };
  }
}
