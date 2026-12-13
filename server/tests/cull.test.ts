import { describe, expect, it } from "@jest/globals";
import jpeg from "jpeg-js";
import { cullPhotos } from "../src/cull.js";

function encode(kind: "flat" | "checker"): Uint8Array {
  const width = 32;
  const height = 32;
  const data = Buffer.alloc(width * height * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const on = (Math.floor(x / 4) + Math.floor(y / 4)) % 2 === 0;
      const value = kind === "flat" ? 128 : on ? 230 : 25;
      const i = (y * width + x) * 4;
      data[i] = value;
      data[i + 1] = value;
      data[i + 2] = value;
      data[i + 3] = 255;
    }
  }
  return jpeg.encode({ data, width, height }, 90).data;
}

// 1 and 2 look alike and were shot 2 s apart (a burst); 3 is a different
// frame half an hour later.
const FILES: Record<string, Uint8Array> = {
  "1.jpg": encode("checker"),
  "2.jpg": encode("checker"),
  "3.jpg": encode("flat"),
};
const TIMES: Record<number, number> = { 1: 100, 2: 102, 3: 1900 };

function dispatcher() {
  return {
    call: async (_action: string, params: { photo_ids: (string | number)[] }) => {
      const id = Number(params.photo_ids[0]);
      return {
        id: String(id),
        result: { photo_id: id, file_path: `${id}.jpg`, capture_time: TIMES[id] },
      };
    },
  };
}

const deps = { readFile: async (path: string) => FILES[path] };

describe("cullPhotos", () => {
  it("ranks by sharpness and groups the burst in one pass", async () => {
    const result = await cullPhotos(dispatcher(), { photo_ids: [1, 2, 3] }, deps);

    expect(result.summary.ranked).toBe(3);
    expect(result.summary.complete).toBe(true);
    // 1 and 2 tie on sharpness (same frame) and keep the input order; 3 is flat.
    expect(result.summary.results.map((r) => r.rank)).toEqual([1, 2, 3]);
    expect(result.summary.results[2].sharpness!).toBeLessThan(result.summary.results[0].sharpness!);
    expect(result.summary.groups).toEqual([{ photo_ids: [1, 2] }]);
    expect(result.summary.group_count).toBe(1);
    expect(result.summary.results[1].duplicate_group).toBe(1);
    expect(result.summary.results[2].duplicate_group).toBeUndefined();
    expect(result.summary.results[0].capture_time).toBe(100);
    // No previews unless asked.
    expect(result.images).toHaveLength(0);
  });

  it("attaches the previews of the top N", async () => {
    const result = await cullPhotos(dispatcher(), { photo_ids: [1, 2, 3], preview_top: 2 }, deps);
    expect(result.images).toHaveLength(2);
    expect(result.images[0].photo_id).toBe(1);
    expect(result.images[1].photo_id).toBe(2);
    expect(result.images[0].data.length).toBeGreaterThan(0);
  });

  it("passes the size only when the caller gives one", async () => {
    // A size at or below the cached preview avoids a RAW render per photo.
    const calls: unknown[] = [];
    const recorder = {
      call: async (_action: string, params: unknown) => {
        calls.push(params);
        const id = (params as { photo_ids: number[] }).photo_ids[0];
        return { id: String(id), result: { photo_id: id, file_path: `${id}.jpg`, capture_time: TIMES[id] } };
      },
    };

    await cullPhotos(recorder, { photo_ids: [1], size: 240 }, deps);
    await cullPhotos(recorder, { photo_ids: [1] }, deps);

    expect(calls).toEqual([{ photo_ids: [1], size: 240 }, { photo_ids: [1] }]);
  });

  it("source=embedded reads the camera JPEG from disk without rendering", async () => {
    // A RAW-like file with an embedded JPEG, read through get_photo_status.
    const blob = Buffer.concat([Buffer.from([0x49, 0x49, 0x2a, 0x00]), Buffer.from(FILES["1.jpg"])]);
    const calls: string[] = [];
    const embeddedDispatcher = {
      call: async (action: string) => {
        calls.push(action);
        if (action === "get_photo_status") {
          return {
            id: "s",
            result: {
              photos: [
                { id: 1, path: "one.ARW", capture_time: 100 },
                { id: 2, path: "two.ARW", capture_time: 103 },
              ],
              missing: ["gone"],
            },
          };
        }
        throw new Error("no render expected");
      },
    };

    const result = await cullPhotos(embeddedDispatcher, {
      photo_ids: [1, 2, "gone"],
      source: "embedded",
    }, { readFile: async () => blob });

    // Only the cheap catalog read: no get_photo_stats (no render) at all.
    expect(calls).toEqual(["get_photo_status"]);
    expect(result.summary.ranked).toBe(2);
    expect(result.summary.groups).toEqual([{ photo_ids: [1, 2] }]);
    expect(result.summary.results.find((r) => r.photo_id === "gone")?.error).toBe("Photo not found");
    expect(result.summary.results[0].capture_time).toBe(100);
  });

  it("source=embedded reports a file without an embedded JPEG", async () => {
    const embeddedDispatcher = {
      call: async () => ({ id: "s", result: { photos: [{ id: 1, path: "one.ARW" }], missing: [] } }),
    };
    const result = await cullPhotos(embeddedDispatcher, { photo_ids: [1], source: "embedded" }, {
      readFile: async () => new Uint8Array([1, 2, 3]),
    });
    expect(result.summary.results[0].error).toBe("No embedded JPEG was found in the file");
  });

  it("honours a narrower time window", async () => {
    const result = await cullPhotos(dispatcher(), { photo_ids: [1, 2], time_window_seconds: 1 }, deps);
    expect(result.summary.groups).toEqual([]);
  });

  it("keeps going after a per-photo error", async () => {
    let call = 0;
    const flaky = {
      call: async (_action: string, params: { photo_ids: (string | number)[] }) => {
        call++;
        if (call === 1) return { id: "1", error: "render failed" };
        return { id: "2", result: { photo_id: 2, file_path: "2.jpg", capture_time: 102 } };
      },
    };
    const result = await cullPhotos(flaky, { photo_ids: [1, 2] }, deps);
    expect(result.summary.results[0].error).toContain("render failed");
    expect(result.summary.ranked).toBe(1);
  });

  it("stops at the deadline and returns the remaining ids", async () => {
    let clock = 0;
    const result = await cullPhotos(dispatcher(), { photo_ids: [1, 2, 3] }, {
      ...deps,
      now: () => {
        clock += 60_000;
        return clock;
      },
    });
    expect(result.summary.complete).toBe(false);
    expect(result.summary.remaining_ids.length).toBeGreaterThan(0);
  });
});
