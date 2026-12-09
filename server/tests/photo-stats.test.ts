import { describe, expect, it } from "@jest/globals";
import jpeg from "jpeg-js";
import { getPhotoStats, photoStats } from "../src/photo-stats.js";

/** Encode a real JPEG so the tests exercise the decoder, not a stub. */
function encode(width: number, height: number, pixel: (x: number, y: number) => [number, number, number]): Uint8Array {
  const data = Buffer.alloc(width * height * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const [r, g, b] = pixel(x, y);
      const i = (y * width + x) * 4;
      data[i] = r;
      data[i + 1] = g;
      data[i + 2] = b;
      data[i + 3] = 255;
    }
  }
  return jpeg.encode({ data, width, height }, 90).data;
}

const flat = (value: number) => encode(32, 24, () => [value, value, value]);
const checker = () => encode(64, 64, (x, y) => {
  const on = (Math.floor(x / 8) + Math.floor(y / 8)) % 2 === 0;
  const value = on ? 230 : 25;
  return [value, value, value];
});

describe("photoStats", () => {
  it("measures dimensions, mean luminance and a normalized histogram", () => {
    const stats = photoStats(flat(128));
    expect(stats.width).toBe(32);
    expect(stats.height).toBe(24);
    // JPEG is lossy: the DC level survives, the exact value does not.
    expect(stats.mean_luminance).toBeGreaterThan(120);
    expect(stats.mean_luminance).toBeLessThan(136);
    expect(stats.histogram).toHaveLength(64);
    const total = stats.histogram.reduce((sum, value) => sum + value, 0);
    expect(total).toBeCloseTo(1, 6);
  });

  it("reports shadow and highlight clipping at the extremes", () => {
    const black = photoStats(flat(0));
    expect(black.shadow_fraction).toBeGreaterThan(0.99);
    expect(black.highlight_fraction).toBe(0);

    const white = photoStats(flat(255));
    expect(white.highlight_fraction).toBeGreaterThan(0.99);
    expect(white.shadow_fraction).toBe(0);
  });

  it("scores a checkerboard as sharper than a flat frame", () => {
    const flatStats = photoStats(flat(128));
    const edgeStats = photoStats(checker());
    expect(edgeStats.sharpness).toBeGreaterThan(flatStats.sharpness * 100);
  });
});

describe("getPhotoStats", () => {
  const onePixelJpeg = flat(100);

  function dispatcherReturning(path: string | Error) {
    const calls: { action: string; params: unknown; timeout?: number }[] = [];
    return {
      calls,
      call: async (action: string, params: unknown, timeout?: number) => {
        calls.push({ action, params, timeout });
        if (path instanceof Error) return { id: "1", error: path.message };
        return { id: "1", result: { photo_id: 7, file_path: path, size_usable: true } };
      },
    };
  }

  it("measures each photo and keeps going after a per-photo error", async () => {
    let index = 0;
    const dispatcher = {
      call: async () => {
        index++;
        if (index === 2) return { id: String(index), error: "render failed" };
        return { id: String(index), result: { photo_id: index, file_path: `p${index}.jpg`, size_usable: true } };
      },
    };
    const result = await getPhotoStats(dispatcher, [1, 2, 3], {
      readFile: async () => onePixelJpeg,
    });

    expect(result.complete).toBe(true);
    expect(result.remaining_ids).toEqual([]);
    expect(result.results).toHaveLength(3);
    expect(result.results[0].stats?.width).toBe(32);
    expect(result.results[1]).toEqual({ photo_id: 2, error: "render failed" });
    expect(result.results[2].stats).toBeDefined();
  });

  it("reports a failed file read as a per-photo error", async () => {
    const dispatcher = dispatcherReturning("missing.jpg");
    const result = await getPhotoStats(dispatcher, [7], {
      readFile: async () => { throw new Error("ENOENT"); },
    });
    expect(result.results[0].error).toContain("ENOENT");
  });

  it("rejects a plugin answer without a preview path", async () => {
    const dispatcher = { call: async () => ({ id: "1", result: { photo_id: 7 } }) };
    const result = await getPhotoStats(dispatcher, [7], { readFile: async () => onePixelJpeg });
    expect(result.results[0].error).toContain("no rendered preview path");
  });

  it("uses the real filesystem and clock when no deps are given", async () => {
    const fs = await import("node:fs");
    const os = await import("node:os");
    const path = await import("node:path");
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "lrmcp-stats-"));
    const file = path.join(dir, "preview.jpg");
    fs.writeFileSync(file, onePixelJpeg);

    const dispatcher = {
      call: async () => ({
        id: "1",
        result: { photo_id: 1, file_path: file, size_usable: false, warning: "cached thumbnail" },
      }),
    };
    const result = await getPhotoStats(dispatcher, [1]);

    expect(result.results[0].stats?.width).toBe(32);
    expect(result.results[0].size_usable).toBe(false);
    expect(result.results[0].warning).toBe("cached thumbnail");
  });

  it("drops the rest when the deadline passes during a failing call", async () => {
    // First call arms the deadline, the second is the loop check (still in
    // time), the third happens inside the catch after the failure.
    const times = [0, 1_000, 95_000];
    let index = 0;
    const dispatcher = { call: async () => { throw new Error("plugin died"); } };

    const result = await getPhotoStats(dispatcher, [1, 2], {
      readFile: async () => onePixelJpeg,
      now: () => times[Math.min(index++, times.length - 1)],
    });

    expect(result.complete).toBe(false);
    expect(result.remaining_ids).toEqual([1, 2]);
    expect(result.results).toEqual([]);
  });

  it("stops at the deadline and returns the remaining ids", async () => {
    let clock = 0;
    const dispatcher = dispatcherReturning("p.jpg");
    const result = await getPhotoStats(dispatcher, [1, 2, 3], {
      readFile: async () => onePixelJpeg,
      now: () => {
        clock += 60_000; // every check burns a minute of the 90s budget
        return clock;
      },
    });
    expect(result.complete).toBe(false);
    expect(result.remaining_ids.length).toBeGreaterThan(0);
  });
});
