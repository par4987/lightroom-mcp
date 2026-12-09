import { describe, expect, it } from "@jest/globals";
import jpeg from "jpeg-js";
import { getPhotoPreviews } from "../src/photo-previews.js";

function encode(width = 16, height = 12): Uint8Array {
  const data = Buffer.alloc(width * height * 4);
  for (let i = 0; i < width * height; i++) {
    data[i * 4] = 90;
    data[i * 4 + 1] = 120;
    data[i * 4 + 2] = 150;
    data[i * 4 + 3] = 255;
  }
  return jpeg.encode({ data, width, height }, 90).data;
}

describe("getPhotoPreviews", () => {
  it("attaches images in input order with 1-based indices", async () => {
    const bytes = encode();
    const dispatcher = {
      call: async (_action: string, params: { photo_ids: (string | number)[] }) => ({
        id: "1",
        result: { photo_id: params.photo_ids[0], file_path: `p${params.photo_ids[0]}.jpg`, size_usable: true },
      }),
    };

    const result = await getPhotoPreviews(dispatcher, [10, 20], undefined, {
      readFile: async () => bytes,
    });

    expect(result.complete).toBe(true);
    expect(result.remaining_ids).toEqual([]);
    expect(result.images).toHaveLength(2);
    expect(result.previews.map((p) => p.image_index)).toEqual([1, 2]);
    expect(result.previews.map((p) => p.requested_id)).toEqual([10, 20]);
    expect(result.bytes).toBe(bytes.byteLength * 2);
  });

  it("passes the size only when the caller gave one", async () => {
    const calls: unknown[] = [];
    const dispatcher = {
      call: async (_action: string, params: unknown) => {
        calls.push(params);
        return { id: "1", result: { file_path: "p.jpg" } };
      },
    };
    const deps = { readFile: async () => encode() };

    await getPhotoPreviews(dispatcher, [1], 512, deps);
    await getPhotoPreviews(dispatcher, [1], undefined, deps);

    expect(calls).toEqual([{ photo_ids: [1], size: 512 }, { photo_ids: [1] }]);
  });

  it("keeps going after a per-photo error", async () => {
    let index = 0;
    const dispatcher = {
      call: async () => {
        index++;
        if (index === 1) return { id: "1", error: "render failed" };
        return { id: "2", result: { photo_id: 2, file_path: "p2.jpg" } };
      },
    };

    const result = await getPhotoPreviews(dispatcher, [1, 2], undefined, {
      readFile: async () => encode(),
    });

    expect(result.previews[0]).toEqual({ requested_id: 1, error: "render failed" });
    expect(result.previews[1].image_index).toBe(1);
    expect(result.complete).toBe(true);
  });

  it("stops inlining past the image cap but keeps reporting the photos", async () => {
    const dispatcher = {
      call: async (_action: string, params: { photo_ids: (string | number)[] }) => ({
        id: "1",
        result: {
          photo_id: params.photo_ids[0],
          file_path: "p.jpg",
          size_usable: "not-a-boolean",
          warning: "cached thumbnail",
        },
      }),
    };

    const result = await getPhotoPreviews(dispatcher, [1, 2, 3, 4, 5, 6, 7], undefined, {
      readFile: async () => encode(),
    });

    expect(result.images).toHaveLength(6);
    expect(result.previews).toHaveLength(7);
    expect(result.previews[6].image_index).toBeUndefined();
    expect(result.previews[6].warning).toContain("cached thumbnail Not inlined: the cap of 6 images");
    // A non-boolean flag is dropped rather than trusted.
    expect(result.previews[0].size_usable).toBeUndefined();
  });

  it("stops inlining once the byte budget is spent", async () => {
    const dispatcher = {
      call: async () => ({ id: "1", result: { photo_id: 1, file_path: "p.jpg" } }),
    };
    const huge = new Uint8Array(9 * 1024 * 1024);

    const result = await getPhotoPreviews(dispatcher, [1, 2], undefined, {
      readFile: async () => huge,
    });

    expect(result.images).toHaveLength(0);
    expect(result.previews[0].warning).toContain("byte budget");
    expect(result.bytes).toBe(0);
  });

  it("drops the rest when the deadline passes during a failing call", async () => {
    const times = [0, 1_000, 61_000];
    let index = 0;
    const dispatcher = { call: async () => { throw new Error("plugin died"); } };

    const result = await getPhotoPreviews(dispatcher, [1, 2], undefined, {
      readFile: async () => encode(),
      now: () => times[Math.min(index++, times.length - 1)],
    });

    expect(result.complete).toBe(false);
    expect(result.remaining_ids).toEqual([1, 2]);
    expect(result.previews).toEqual([]);
  });

  it("rejects an answer without a preview path", async () => {
    const dispatcher = { call: async () => ({ id: "1", result: { photo_id: 1 } }) };
    const result = await getPhotoPreviews(dispatcher, [1], undefined, { readFile: async () => encode() });
    expect(result.previews[0].error).toContain("no rendered preview path");
  });

  it("stops at the deadline and returns the remaining ids", async () => {
    let clock = 0;
    const dispatcher = {
      call: async () => ({ id: "1", result: { photo_id: 1, file_path: "p.jpg" } }),
    };

    const result = await getPhotoPreviews(dispatcher, [1, 2, 3], undefined, {
      readFile: async () => encode(),
      now: () => {
        clock += 30_000; // every check burns half the 60s budget
        return clock;
      },
    });

    expect(result.complete).toBe(false);
    expect(result.remaining_ids.length).toBeGreaterThan(0);
  });
});
