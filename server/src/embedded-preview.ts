/**
 * The camera-embedded JPEG of a RAW file.
 *
 * Lightroom takes ~26 s to render even a 240 px thumbnail from sensor data on
 * this catalog, while every RAW already carries a JPEG the camera wrote. For
 * culling that embedded frame is ideal: it is the out-of-camera image, read in
 * milliseconds with no render at all.
 *
 * Found by scanning for JPEG markers (SOI ... EOI) and taking the largest
 * segment that is structurally a JPEG: RAW files hold a small thumbnail and a
 * larger preview, and sensor data can contain marker bytes by chance. The
 * check is cheap on purpose -- a full decode per candidate made a 6-photo pass
 * take 46 s, since embedded previews can be full resolution. A candidate that
 * passes but is truncated still fails later, in the caller's decode, which is
 * reported per photo.
 */

// SOF0..SOF15 except DHT (C4), JPG (C8) and DAC (CC): the frame header that a
// real JPEG must carry.
function hasFrameHeader(jpegBytes: Uint8Array): boolean {
  let i = 2;
  while (i < jpegBytes.length - 1) {
    if (jpegBytes[i] !== 0xff) return false;
    const marker = jpegBytes[i + 1];
    if (marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc) {
      return true;
    }
    if (marker === 0xd8 || marker === 0xd9 || (marker >= 0xd0 && marker <= 0xd7)) {
      i += 2;
    } else {
      const segment = jpegBytes[i + 2] * 256 + jpegBytes[i + 3];
      if (segment < 2) return false;
      i += 2 + segment;
    }
  }
  return false;
}
export function extractEmbeddedJpeg(bytes: Uint8Array): Uint8Array | null {
  const candidates: { start: number; end: number }[] = [];
  let i = 0;
  while (i < bytes.length - 1) {
    if (bytes[i] === 0xff && bytes[i + 1] === 0xd8) {
      let j = i + 2;
      while (j < bytes.length - 1) {
        if (bytes[j] === 0xff && bytes[j + 1] === 0xd9) {
          candidates.push({ start: i, end: j + 2 });
          break;
        }
        j++;
      }
      i = j + 2;
    } else {
      i++;
    }
  }

  // Largest first: the big preview is the one worth keeping.
  candidates.sort((a, b) => b.end - b.start - (a.end - a.start));
  for (const candidate of candidates.slice(0, 5)) {
    const slice = bytes.subarray(candidate.start, candidate.end);
    if (hasFrameHeader(slice)) return slice;
  }
  return null;
}
