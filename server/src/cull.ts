import { readFile } from "node:fs/promises";
import type { Dispatcher } from "./dispatcher.js";
import { decodeJpeg, photoStats, photoStatsOf, type AnalysisDeps } from "./photo-stats.js";
import { groupSamples, hashOf, hashPreview, type GroupSample } from "./duplicate-groups.js";
import { extractEmbeddedJpeg } from "./embedded-preview.js";

/**
 * One culling pass over a burst: a SINGLE render per photo feeds three
 * answers at once -- sharpness ranking, duplicate grouping (dHash + capture
 * time) and, for the shortlist, the previews themselves.
 *
 * Rendering the same photo three times (once per tool) is what this avoids:
 * a preview render costs 30-40 s on a cold cache.
 */

type PhotoId = string | number;

const DEADLINE_MS = 120_000;
const MAX_PREVIEW_TOP = 6;
const MAX_INLINE_BYTES = 8 * 1024 * 1024;

export interface CullArgs {
  photo_ids: PhotoId[];
  time_window_seconds?: number;
  max_hamming_distance?: number;
  preview_top?: number;
  /**
   * Longest edge requested per render (64-2048). Lightroom serves the nearest
   * cached preview AT OR ABOVE the request and re-renders from the RAW when
   * nothing big enough is cached -- measured at ~60 s per photo. Asking no
   * more than the size already cached (240 px standard previews, for
   * instance) keeps a pass fast; the histogram, clipping and dHash do not
   * need more, and sharpness stays comparable within one scene.
   */
  size?: number;
  /**
   * Where the pixels come from. "rendered" (default) asks Lightroom to render
   * the photo WITH its edits -- ~26 s per RAW on a slow catalog. "embedded"
   * reads the camera JPEG already inside the RAW file: milliseconds, no
   * render, but it shows the photo as shot, not the edits. For choosing
   * keepers the out-of-camera frame is the right one; for judging an edit it
   * is not.
   */
  source?: "rendered" | "embedded";
}

export interface CullRow {
  photo_id: PhotoId;
  rank?: number;
  sharpness?: number;
  mean_luminance?: number;
  shadow_fraction?: number;
  highlight_fraction?: number;
  capture_time?: number;
  duplicate_group?: number;
  error?: string;
}

export interface CullSummary {
  results: CullRow[];
  groups: { photo_ids: PhotoId[] }[];
  ranked: number;
  group_count: number;
  complete: boolean;
  remaining_ids: PhotoId[];
  time_window_seconds: number;
  max_hamming_distance: number;
}

export interface CullOutput {
  summary: CullSummary;
  images: { photo_id: PhotoId; data: string; bytes: number }[];
}

function message(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

export async function cullPhotos(
  dispatcher: Pick<Dispatcher, "call">,
  args: CullArgs,
  deps: AnalysisDeps = {},
): Promise<CullOutput> {
  const read = deps.readFile ?? ((path: string) => readFile(path));
  const now = deps.now ?? (() => performance.now());
  const deadline = now() + DEADLINE_MS;

  const rows: CullRow[] = [];
  const samples: GroupSample[] = [];
  const previewPaths = new Map<string, string>();
  const embeddedBytes = new Map<string, Uint8Array>();
  const remaining: PhotoId[] = [];
  const source = args.source ?? "rendered";

  if (source === "embedded") {
    // One cheap catalog read for every path and capture time, then the
    // camera JPEG straight from disk: no render at all.
    const status = await dispatcher.call("get_photo_status", { photo_ids: args.photo_ids });
    if (status.error) throw new Error(status.error);
    const listed = (status.result as {
      photos?: { id: PhotoId; path?: string; capture_time?: number }[];
      missing?: string[];
    } | undefined) ?? {};
    for (const [index, photo] of (listed.photos ?? []).entries()) {
      if (now() >= deadline) {
        remaining.push(...(listed.photos ?? []).slice(index).map((entry) => entry.id));
        break;
      }
      try {
        if (typeof photo.path !== "string" || photo.path === "") {
          throw new Error("Photo has no path on disk");
        }
        const file = await read(photo.path);
        const jpegBytes = extractEmbeddedJpeg(file);
        if (!jpegBytes) throw new Error("No embedded JPEG was found in the file");
        // One decode feeds both measurements.
        const image = decodeJpeg(jpegBytes);
        const stats = photoStatsOf(image);
        const row: CullRow = {
          photo_id: photo.id,
          sharpness: stats.sharpness,
          mean_luminance: stats.mean_luminance,
          shadow_fraction: stats.shadow_fraction,
          highlight_fraction: stats.highlight_fraction,
        };
        if (typeof photo.capture_time === "number" && Number.isFinite(photo.capture_time)) {
          row.capture_time = photo.capture_time;
          samples.push({ photo_id: row.photo_id, capture_time: row.capture_time, hash: hashOf(image) });
        }
        rows.push(row);
        // The embedded JPEG IS the preview: no second read needed.
        embeddedBytes.set(String(row.photo_id), jpegBytes);
      } catch (error) {
        rows.push({ photo_id: photo.id, error: message(error) });
      }
    }
    for (const missing of listed.missing ?? []) rows.push({ photo_id: missing, error: "Photo not found" });
  }

  for (let index = 0; source === "rendered" && index < args.photo_ids.length; index++) {
    const id = args.photo_ids[index];
    const left = deadline - now();
    if (left <= 0) {
      remaining.push(...args.photo_ids.slice(index));
      break;
    }
    try {
      const params = args.size === undefined ? { photo_ids: [id] } : { photo_ids: [id], size: args.size };
      const response = await dispatcher.call("get_photo_stats", params, left);
      if (response.error) throw new Error(response.error);
      const result = response.result as
        | { photo_id?: PhotoId; file_path?: unknown; capture_time?: unknown }
        | undefined;
      if (typeof result?.file_path !== "string" || result.file_path === "") {
        throw new Error("Plugin returned no rendered preview path");
      }
      const bytes = await read(result.file_path);
      const stats = photoStats(bytes);
      const row: CullRow = {
        photo_id: result.photo_id ?? id,
        sharpness: stats.sharpness,
        mean_luminance: stats.mean_luminance,
        shadow_fraction: stats.shadow_fraction,
        highlight_fraction: stats.highlight_fraction,
      };
      if (typeof result.capture_time === "number" && Number.isFinite(result.capture_time)) {
        row.capture_time = result.capture_time;
        samples.push({ photo_id: row.photo_id, capture_time: row.capture_time, hash: hashPreview(bytes) });
      }
      rows.push(row);
      previewPaths.set(String(row.photo_id), result.file_path);
    } catch (error) {
      if (now() >= deadline) {
        remaining.push(...args.photo_ids.slice(index));
        break;
      }
      rows.push({ photo_id: id, error: message(error) });
    }
  }

  // Sharpness rank: only within this set, and only within one scene.
  const measured = rows
    .filter((row): row is CullRow & { sharpness: number } => row.sharpness !== undefined)
    .sort((left, right) => right.sharpness - left.sharpness);
  measured.forEach((row, index) => {
    row.rank = index + 1;
  });

  const window = args.time_window_seconds ?? 5;
  const distance = args.max_hamming_distance ?? 10;
  const groups: { photo_ids: PhotoId[] }[] = [];
  const groupOf = new Map<string, number>();
  for (const group of groupSamples(samples, window, distance)) {
    if (group.length < 2) continue;
    groups.push({ photo_ids: group.map((sample) => sample.photo_id) });
    for (const member of group) groupOf.set(String(member.photo_id), groups.length);
  }
  for (const row of rows) {
    const group = groupOf.get(String(row.photo_id));
    if (group !== undefined) row.duplicate_group = group;
  }

  // Previews of the shortlist: the renders on disk, or the embedded JPEGs
  // already in memory for the embedded source.
  const previewTop = Math.min(MAX_PREVIEW_TOP, Math.max(0, args.preview_top ?? 0));
  const images: CullOutput["images"] = [];
  let bytes = 0;
  for (const row of measured.slice(0, previewTop)) {
    try {
      const data = embeddedBytes.get(String(row.photo_id)) ?? await read(previewPaths.get(String(row.photo_id)) ?? "");
      if (data.byteLength === 0 || bytes + data.byteLength > MAX_INLINE_BYTES) break;
      images.push({ photo_id: row.photo_id, data: Buffer.from(data).toString("base64"), bytes: data.byteLength });
      bytes += data.byteLength;
    } catch {
      // A missing preview file only loses its image, not the measurements.
    }
  }

  return {
    summary: {
      results: rows,
      groups,
      ranked: measured.length,
      group_count: groups.length,
      complete: remaining.length === 0,
      remaining_ids: remaining,
      time_window_seconds: window,
      max_hamming_distance: distance,
    },
    images,
  };
}

export const CULL_LIMITS = { MAX_PREVIEW_TOP, DEADLINE_MS } as const;
