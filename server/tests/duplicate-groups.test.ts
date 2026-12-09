import { describe, expect, it } from "@jest/globals";
import jpeg from "jpeg-js";
import { findDuplicateGroups, hammingDistance, hashPreview } from "../src/duplicate-groups.js";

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

const gradient = () => encode(64, 64, (x, y) => {
  const value = Math.round((x / 63) * 220 + (y / 63) * 30);
  return [value, value, value];
});
const checker = () => encode(64, 64, (x, y) => {
  const on = (Math.floor(x / 8) + Math.floor(y / 8)) % 2 === 0;
  const value = on ? 230 : 25;
  return [value, value, value];
});

describe("hashPreview", () => {
  it("is stable for the same image and differs for a different one", () => {
    const a = hashPreview(gradient());
    const b = hashPreview(gradient());
    const c = hashPreview(checker());
    expect(a).toHaveLength(64);
    expect(hammingDistance(a, b)).toBe(0);
    expect(hammingDistance(a, c)).toBeGreaterThan(10);
  });
});

describe("findDuplicateGroups", () => {
  interface Shot { id: number; time: number; bytes: Uint8Array }

  function dispatcherFor(shots: Shot[], failFor: number[] = []) {
    const calls: number[] = [];
    return {
      calls,
      call: async (_action: string, params: { photo_ids: number[] }) => {
        const id = params.photo_ids[0];
        calls.push(id);
        if (failFor.includes(id)) return { id: String(id), error: "render failed" };
        const shot = shots.find((s) => s.id === id);
        if (!shot) return { id: String(id), error: "Photo not found" };
        return {
          id: String(id),
          result: { photo_id: id, capture_time: shot.time, file_path: `${id}.jpg` },
        };
      },
    };
  }

  const files = new Map<string, Uint8Array>();
  const readFile = async (path: string) => files.get(path) ?? new Uint8Array();

  it("groups photos that look alike and were captured close in time", async () => {
    const shots = [
      { id: 1, time: 100, bytes: gradient() },
      { id: 2, time: 102, bytes: gradient() },
      { id: 3, time: 101, bytes: checker() },
      { id: 4, time: 200, bytes: gradient() },
    ];
    for (const shot of shots) files.set(`${shot.id}.jpg`, shot.bytes);
    const dispatcher = dispatcherFor(shots);

    const result = await findDuplicateGroups(dispatcher, { photo_ids: [1, 2, 3, 4] }, { readFile });

    expect(result.complete).toBe(true);
    expect(result.groups).toEqual([{ photo_ids: [1, 2] }]);
    expect(result.photos.map((p) => p.photo_id)).toEqual([1, 2, 3, 4]);
    expect(result.time_window_seconds).toBe(5);
    expect(result.max_hamming_distance).toBe(10);
  });

  it("honours a narrower time window and hash distance", async () => {
    files.set("1.jpg", gradient());
    files.set("2.jpg", gradient());
    const shots = [
      { id: 1, time: 100, bytes: gradient() },
      { id: 2, time: 110, bytes: gradient() },
    ];
    const dispatcher = dispatcherFor(shots);

    // 10 s apart: grouped only when the window is widened past the default 5.
    expect((await findDuplicateGroups(dispatcher, {
      photo_ids: [1, 2], time_window_seconds: 15,
    }, { readFile })).groups).toHaveLength(1);
    expect((await findDuplicateGroups(dispatcher, {
      photo_ids: [1, 2], time_window_seconds: 5,
    }, { readFile })).groups).toHaveLength(0);
    // Identical images: a zero-bit distance still groups them.
    expect((await findDuplicateGroups(dispatcher, {
      photo_ids: [1, 2], time_window_seconds: 15, max_hamming_distance: 0,
    }, { readFile })).groups).toHaveLength(1);
  });

  it("never lists the same photo twice", async () => {
    files.set("1.jpg", gradient());
    const dispatcher = dispatcherFor([{ id: 1, time: 100, bytes: gradient() }]);
    const result = await findDuplicateGroups(dispatcher, { photo_ids: [1, 1, "1" as unknown as number] }, { readFile });
    expect(result.photos).toHaveLength(1);
    expect(dispatcher.calls).toEqual([1]);
  });

  it("reports photos it could not process without losing the rest", async () => {
    files.set("1.jpg", gradient());
    files.set("2.jpg", gradient());
    const shots = [
      { id: 1, time: 100, bytes: gradient() },
      { id: 2, time: 101, bytes: gradient() },
    ];
    const dispatcher = dispatcherFor(shots, [2]);

    const result = await findDuplicateGroups(dispatcher, { photo_ids: [1, 2] }, { readFile });

    expect(result.complete).toBe(true);
    expect(result.unprocessed).toEqual([{ photo_id: 2, reason: "render failed" }]);
    expect(result.photos.map((p) => p.photo_id)).toEqual([1]);
  });

  it("reports a plugin answer without capture time or preview path", async () => {
    let answer: Record<string, unknown> = { photo_id: 1, file_path: "1.jpg" };
    const dispatcher = { call: async () => ({ id: "1", result: answer }) };
    files.set("1.jpg", gradient());

    let result = await findDuplicateGroups(dispatcher, { photo_ids: [1] }, { readFile });
    expect(result.unprocessed[0].reason).toBe("No raw capture time");

    answer = { photo_id: 1, capture_time: 100 };
    result = await findDuplicateGroups(dispatcher, { photo_ids: [1] }, { readFile });
    expect(result.unprocessed[0].reason).toBe("Plugin returned no rendered preview path");
  });

  it("skips a photo the plugin resolves to an id already hashed", async () => {
    files.set("1.jpg", gradient());
    const calls: unknown[] = [];
    const dispatcher = {
      call: async (_action: string, params: { photo_ids: unknown[] }) => {
        calls.push(params.photo_ids[0]);
        return { id: "1", result: { photo_id: 1, capture_time: 100, file_path: "1.jpg" } };
      },
    };
    // Two forms of the same photo: the plugin answers photo_id 1 for both.
    const result = await findDuplicateGroups(dispatcher, { photo_ids: [1, "1.jpg"] }, { readFile });
    expect(calls).toEqual([1, "1.jpg"]);
    expect(result.photos).toHaveLength(1);
  });

  it("uses the real clock and filesystem when no deps are given", async () => {
    const fs = await import("node:fs");
    const os = await import("node:os");
    const path = await import("node:path");
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "lrmcp-dup-"));
    const file = path.join(dir, "preview.jpg");
    fs.writeFileSync(file, gradient());
    const dispatcher = {
      call: async () => ({ id: "1", result: { photo_id: 1, capture_time: 100, file_path: file } }),
    };
    const result = await findDuplicateGroups(dispatcher, { photo_ids: [1] });
    expect(result.photos).toHaveLength(1);
  });

  it("stops when the call itself burns the deadline", async () => {
    // Deadline armed at 0; the loop check is still in time; the check right
    // after the call finds the deadline gone.
    const times = [0, 0, 100_000];
    let index = 0;
    const dispatcher = { call: async () => ({ id: "1", result: { photo_id: 1, capture_time: 100, file_path: "1.jpg" } }) };
    const result = await findDuplicateGroups(dispatcher, { photo_ids: [1, 2] }, {
      readFile: async () => gradient(),
      now: () => times[Math.min(index++, times.length - 1)],
    });
    expect(result.complete).toBe(false);
    expect(result.remaining_ids).toEqual([1, 2]);
  });

  it("stops after an error when the deadline has passed", async () => {
    const times = [0, 0, 100_000];
    let index = 0;
    const dispatcher = { call: async () => { throw new Error("plugin died"); } };
    const result = await findDuplicateGroups(dispatcher, { photo_ids: [1, 2] }, {
      readFile: async () => gradient(),
      now: () => times[Math.min(index++, times.length - 1)],
    });
    expect(result.complete).toBe(false);
    expect(result.remaining_ids).toEqual([1, 2]);
    expect(result.unprocessed).toEqual([]);
  });

  it("stops at the deadline and returns remaining ids", async () => {
    let clock = 0;
    files.set("1.jpg", gradient());
    const shots = [
      { id: 1, time: 100, bytes: gradient() },
      { id: 2, time: 101, bytes: gradient() },
    ];
    const dispatcher = dispatcherFor(shots);

    const result = await findDuplicateGroups(dispatcher, { photo_ids: [1, 2] }, {
      readFile,
      now: () => {
        clock += 60_000;
        return clock;
      },
    });

    expect(result.complete).toBe(false);
    expect(result.remaining_ids.length).toBeGreaterThan(0);
  });
});
