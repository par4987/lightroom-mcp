import { describe, expect, it } from "@jest/globals";
import jpeg from "jpeg-js";
import { rankBySharpness } from "../src/sharpness-rank.js";

// A real JPEG per sharpness level: a flat frame is blurry, a checkerboard is
// sharp, so the ranking is decided by actual pixel math.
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

const FILES: Record<string, Uint8Array> = {
  "soft.jpg": encode("flat"),
  "sharp.jpg": encode("checker"),
};

function dispatcher(extra?: (action: string, params: unknown) => { id: string; result?: unknown; error?: string } | undefined) {
  const calls: { action: string; params: unknown }[] = [];
  return {
    calls,
    call: async (action: string, params: { photo_ids: (string | number)[] }) => {
      calls.push({ action, params });
      const forced = extra?.(action, params);
      if (forced) return forced;
      if (action === "set_rating") return { id: "r", result: { success: true } };
      const id = params.photo_ids[0];
      if (id === "missing") return { id: String(id), error: "Photo not found" };
      return {
        id: String(id),
        result: {
          photo_id: id,
          file_path: id === 1 ? "soft.jpg" : "sharp.jpg",
          size_usable: true,
        },
      };
    },
  };
}

const deps = { readFile: async (path: string) => FILES[path] };

describe("rankBySharpness", () => {
  it("ranks the sharpest frame first and reports per-photo errors", async () => {
    const plugin = dispatcher();
    const result = await rankBySharpness(plugin, { photo_ids: [1, 2, "missing"] }, deps);

    expect(result.complete).toBe(true);
    const sharp = result.results.find((r) => r.photo_id === 2);
    const soft = result.results.find((r) => r.photo_id === 1);
    expect(sharp?.rank).toBe(1);
    expect(soft?.rank).toBe(2);
    expect(sharp!.sharpness!).toBeGreaterThan(soft!.sharpness!);
    expect(result.results.find((r) => r.photo_id === "missing")?.error).toContain("Photo not found");
    expect(result.ranked).toBe(2);
    expect(result.ratings_applied).toBe(false);
    // No rating writes unless asked.
    expect(plugin.calls.some((c) => c.action === "set_rating")).toBe(false);
  });

  it("marks the best frame 5 and the rest 1 when apply_ratings is set", async () => {
    const plugin = dispatcher();
    const result = await rankBySharpness(plugin, { photo_ids: [1, 2], apply_ratings: true }, deps);

    expect(result.ratings_applied).toBe(true);
    const ratings = plugin.calls
      .filter((c) => c.action === "set_rating")
      .map((c) => c.params as { photo_ids: number[]; rating: number });
    expect(ratings).toEqual([
      { photo_ids: [2], rating: 5 },
      { photo_ids: [1], rating: 1 },
    ]);
    expect(result.results.find((r) => r.photo_id === 2)?.rating_applied).toBe(5);
  });

  it("reports a failed rating write on that row", async () => {
    const plugin = dispatcher((action) =>
      action === "set_rating" ? { id: "r", error: "rating refused" } : undefined,
    );
    const result = await rankBySharpness(plugin, { photo_ids: [2], apply_ratings: true }, deps);
    expect(result.results[0].error).toContain("rating not applied: rating refused");
    expect(result.results[0].rating_applied).toBeUndefined();
  });
});
