import { readFile } from "node:fs/promises";
import jpeg from "jpeg-js";
import type { Dispatcher } from "./dispatcher.js";

/**
 * Statistics of a rendered JPEG preview, measured in the server and not in
 * the Lightroom plugin: the plugin sandbox has no image decoder, but it can
 * render a preview and write it to disk, which is all this needs.
 *
 * These measure the JPEG preview, not raw sensor data: clipping and focus are
 * approximate by construction. They are still the cheapest evidence an edit
 * loop can get before spending a full render.
 */

const BINS = 64;
const LONG_EDGE = 512;
const MAX_PHOTOS = 20;
const DEADLINE_MS = 90_000;

const rounded = (value: number) => Math.round(value * 1e6) / 1e6;

export interface PhotoStats {
  width: number;
  height: number;
  histogram: number[];
  mean_luminance: number;
  shadow_fraction: number;
  highlight_fraction: number;
  sharpness: number;
}

export interface DecodedImage {
  width: number;
  height: number;
  data: Uint8Array;
}

/** One decode of a JPEG; callers that need several measurements reuse it. */
export function decodeJpeg(encoded: Uint8Array): DecodedImage {
  const image = jpeg.decode(encoded, {
    useTArray: true,
    formatAsRGBA: false,
    maxResolutionInMP: 100,
    maxMemoryUsageInMB: 512,
  });
  return { width: image.width, height: image.height, data: image.data };
}

/** Pure pixel math on encoded JPEG bytes; exported for unit tests. */
export function photoStats(encoded: Uint8Array): PhotoStats {
  return photoStatsOf(decodeJpeg(encoded));
}

/** The same math on an already decoded image (no second decode). */
export function photoStatsOf(image: DecodedImage): PhotoStats {
  const { width, height, data } = image;
  const luma = new Float64Array(width * height);
  const histogram = Array<number>(BINS).fill(0);
  let shadows = 0;
  let highlights = 0;
  let sum = 0;
  for (let i = 0; i < luma.length; i++) {
    const value = 0.2126 * data[i * 3] + 0.7152 * data[i * 3 + 1] + 0.0722 * data[i * 3 + 2];
    luma[i] = value;
    histogram[Math.min(BINS - 1, Math.floor(value / 4))]++;
    if (value <= 1) shadows++;
    if (value >= 254) highlights++;
    sum += value;
  }

  // Area-resample to 512px long edge so sharpness does not depend on which
  // preview-pyramid level Lightroom happened to serve.
  const scale = LONG_EDGE / Math.max(width, height);
  const targetWidth = Math.max(3, Math.round(width * scale));
  const targetHeight = Math.max(3, Math.round(height * scale));
  const resized = new Float64Array(targetWidth * targetHeight);
  const dx = width / targetWidth;
  const dy = height / targetHeight;
  for (let y = 0; y < targetHeight; y++) {
    for (let x = 0; x < targetWidth; x++) {
      let total = 0;
      for (let sy = Math.floor(y * dy); sy < Math.ceil((y + 1) * dy); sy++) {
        const wy = Math.min(sy + 1, (y + 1) * dy) - Math.max(sy, y * dy);
        for (let sx = Math.floor(x * dx); sx < Math.ceil((x + 1) * dx); sx++) {
          const wx = Math.min(sx + 1, (x + 1) * dx) - Math.max(sx, x * dx);
          total += luma[Math.min(height - 1, sy) * width + Math.min(width - 1, sx)] * wx * wy;
        }
      }
      resized[y * targetWidth + x] = total / (dx * dy);
    }
  }

  // Four-neighbour Laplacian variance: higher means more edge energy, i.e.
  // sharper. It is a relative measure, useful to compare frames of one scene.
  let laplacianSum = 0;
  let squares = 0;
  let count = 0;
  for (let y = 1; y < targetHeight - 1; y++) {
    for (let x = 1; x < targetWidth - 1; x++) {
      const i = y * targetWidth + x;
      const value = resized[i - 1] + resized[i + 1] + resized[i - targetWidth]
        + resized[i + targetWidth] - 4 * resized[i];
      laplacianSum += value;
      squares += value * value;
      count++;
    }
  }

  return {
    width,
    height,
    histogram: histogram.map((value) => rounded(value / luma.length)),
    mean_luminance: rounded(sum / luma.length),
    shadow_fraction: rounded(shadows / luma.length),
    highlight_fraction: rounded(highlights / luma.length),
    sharpness: rounded(Math.max(0, squares / count - (laplacianSum / count) ** 2)),
  };
}

interface PluginPreview {
  photo_id?: string | number;
  file_path?: unknown;
  size_usable?: unknown;
  warning?: unknown;
}

export interface PhotoStatsEntry {
  photo_id: string | number;
  error?: string;
  file_path?: string;
  size_usable?: boolean;
  warning?: string;
  stats?: PhotoStats;
  [key: string]: unknown;
}

export interface PhotoStatsResult {
  results: PhotoStatsEntry[];
  complete: boolean;
  remaining_ids: (string | number)[];
}

export interface AnalysisDeps {
  readFile?: (path: string) => Promise<Uint8Array>;
  now?: () => number;
}

function message(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

/**
 * One photo at a time, with a wall-clock deadline: a render that hangs must
 * not lose the photos already measured. Mirrors the upstream contract, but the
 * plugin hands back a file path and the decode happens here.
 */
export async function getPhotoStats(
  dispatcher: Pick<Dispatcher, "call">,
  photoIds: (string | number)[],
  deps: AnalysisDeps = {},
): Promise<PhotoStatsResult> {
  const read = deps.readFile ?? ((path: string) => readFile(path));
  const now = deps.now ?? (() => performance.now());
  const deadline = now() + DEADLINE_MS;
  const results: PhotoStatsEntry[] = [];
  const remaining: (string | number)[] = [];

  for (let index = 0; index < photoIds.length; index++) {
    const photoId = photoIds[index];
    const left = deadline - now();
    if (left <= 0) {
      remaining.push(...photoIds.slice(index));
      break;
    }
    try {
      const response = await dispatcher.call("get_photo_stats", { photo_ids: [photoId] }, left);
      if (response.error) throw new Error(response.error);
      const preview = response.result as PluginPreview | undefined;
      if (typeof preview?.file_path !== "string" || preview.file_path === "") {
        throw new Error("Plugin returned no rendered preview path");
      }
      const stats = photoStats(await read(preview.file_path));
      results.push({
        photo_id: preview.photo_id ?? photoId,
        file_path: preview.file_path,
        size_usable: typeof preview.size_usable === "boolean" ? preview.size_usable : undefined,
        warning: typeof preview.warning === "string" ? preview.warning : undefined,
        stats,
      });
    } catch (error) {
      if (now() >= deadline) {
        remaining.push(...photoIds.slice(index));
        break;
      }
      results.push({ photo_id: photoId, error: message(error) });
    }
  }

  return { results, complete: remaining.length === 0, remaining_ids: remaining };
}

export const PHOTO_STATS_LIMITS = { MAX_PHOTOS, DEADLINE_MS } as const;
