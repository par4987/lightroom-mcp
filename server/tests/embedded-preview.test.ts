import { describe, expect, it } from "@jest/globals";
import jpeg from "jpeg-js";
import { extractEmbeddedJpeg } from "../src/embedded-preview.js";

function encode(width: number, height: number, value = 100): Uint8Array {
  const data = Buffer.alloc(width * height * 4);
  for (let i = 0; i < width * height; i++) {
    data[i * 4] = value;
    data[i * 4 + 1] = value;
    data[i * 4 + 2] = value;
    data[i * 4 + 3] = 255;
  }
  return jpeg.encode({ data, width, height }, 80).data;
}

function concat(...parts: Uint8Array[]): Uint8Array {
  return Buffer.concat(parts.map((p) => Buffer.from(p)));
}

describe("extractEmbeddedJpeg", () => {
  it("returns the largest JPEG in a RAW-like blob", () => {
    const thumbnail = encode(16, 12);
    const preview = encode(320, 240);
    // "RAW data" around the JPEGs, with stray marker bytes on purpose.
    const blob = concat(
      new Uint8Array([0x49, 0x49, 0x2a, 0x00, 0xff, 0xd8, 0x00, 0x11]),
      thumbnail,
      new Uint8Array(400).fill(0x55),
      preview,
      new Uint8Array([0x00, 0xff, 0xd9]),
    );

    const found = extractEmbeddedJpeg(blob);

    expect(found).not.toBeNull();
    // The larger JPEG wins.
    expect(found!.byteLength).toBeGreaterThan(encode(16, 12).byteLength);
    const decoded = jpeg.decode(found!, { useTArray: true, maxResolutionInMP: 100, maxMemoryUsageInMB: 512 });
    expect(decoded.width).toBe(320);
    expect(decoded.height).toBe(240);
  });

  it("returns null when no candidate decodes", () => {
    const blob = new Uint8Array([0xff, 0xd8, 0x01, 0x02, 0x03, 0xff, 0xd9, 0x00, 0x00]);
    expect(extractEmbeddedJpeg(blob)).toBeNull();
  });

  it("returns null for data without JPEG markers", () => {
    expect(extractEmbeddedJpeg(new Uint8Array(64).fill(0x7))).toBeNull();
  });
});
