import { readFile } from "node:fs/promises";
import type { Dispatcher } from "./dispatcher.js";
import { decodeJpeg, type AnalysisDeps, type DecodedImage } from "./photo-stats.js";

/**
 * Near-duplicate / burst grouping: a 64-bit dHash of each rendered preview
 * plus the RAW capture time. Two photos belong to the same group only when
 * their capture times are close AND their hashes differ in few bits.
 *
 * The hashing runs here, not in the plugin: Lightroom's sandbox has no image
 * decoder, but it can render a 64px preview to disk. dHash is deliberately
 * cheap and approximate: it says "these frames look alike", never which one
 * is better.
 */

type PhotoId = string | number;

export interface DuplicateGroupArgs {
  photo_ids: PhotoId[];
  time_window_seconds?: number;
  max_hamming_distance?: number;
}

interface Sample {
  photo_id: PhotoId;
  capture_time: number;
  hash: boolean[];
}

// One preview render measured 30-40 s on a cold cache, so a 25 s deadline
// (the upstream's) would not process a single photo here. 90 s fits 2-3 and
// still returns partial groups with remaining_ids when it runs out.
const DEADLINE_MS = 90_000;

/** 9x8 luminance grid, then each pixel compared with its right neighbour. */
export function hashPreview(encoded: Uint8Array): boolean[] {
  return hashOf(decodeJpeg(encoded));
}

/** The same hash on an already decoded image (no second decode). */
export function hashOf(image: DecodedImage): boolean[] {
  const { width, height, data } = image;
  const cells = new Float64Array(72);
  const dx = width / 9;
  const dy = height / 8;
  for (let y = 0; y < 8; y++) {
    for (let x = 0; x < 9; x++) {
      let total = 0;
      for (let sy = Math.floor(y * dy); sy < Math.ceil((y + 1) * dy); sy++) {
        const wy = Math.min(sy + 1, (y + 1) * dy) - Math.max(sy, y * dy);
        for (let sx = Math.floor(x * dx); sx < Math.ceil((x + 1) * dx); sx++) {
          const wx = Math.min(sx + 1, (x + 1) * dx) - Math.max(sx, x * dx);
          const i = (Math.min(height - 1, sy) * width + Math.min(width - 1, sx)) * 3;
          total += (0.2126 * data[i] + 0.7152 * data[i + 1] + 0.0722 * data[i + 2]) * wx * wy;
        }
      }
      cells[y * 9 + x] = total / (dx * dy);
    }
  }
  return Array.from({ length: 64 }, (_, i) => {
    const offset = Math.floor(i / 8) * 9 + (i % 8);
    return cells[offset] > cells[offset + 1];
  });
}

export function hammingDistance(left: boolean[], right: boolean[]): number {
  let sum = 0;
  for (let i = 0; i < left.length; i++) sum += Number(left[i] !== right[i]);
  return sum;
}

export interface GroupSample {
  photo_id: PhotoId;
  capture_time: number;
  hash: boolean[];
}

/**
 * Greedy grouping: a sample joins a group only when it matches EVERY member
 * on both the capture-time window and the hash distance. Shared with the
 * culling pass so both group identically.
 */
export function groupSamples(
  samples: GroupSample[],
  window: number,
  distance: number,
): GroupSample[][] {
  const groups: GroupSample[][] = [];
  for (const sample of samples) {
    const group = groups.find((candidate) =>
      candidate.every(
        (member) =>
          Math.abs(member.capture_time - sample.capture_time) <= window
          && hammingDistance(member.hash, sample.hash) <= distance,
      ),
    );
    if (group) group.push(sample);
    else groups.push([sample]);
  }
  return groups;
}

function message(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

export interface DuplicateGroupsResult {
  groups: { photo_ids: PhotoId[] }[];
  photos: { photo_id: PhotoId; capture_time: number }[];
  unprocessed: { photo_id: PhotoId; reason: string }[];
  complete: boolean;
  remaining_ids: PhotoId[];
  time_window_seconds: number;
  max_hamming_distance: number;
}

export async function findDuplicateGroups(
  dispatcher: Pick<Dispatcher, "call">,
  args: DuplicateGroupArgs,
  deps: AnalysisDeps = {},
): Promise<DuplicateGroupsResult> {
  const read = deps.readFile ?? ((path: string) => readFile(path));
  const now = deps.now ?? (() => performance.now());
  const deadline = now() + DEADLINE_MS;
  const window = args.time_window_seconds ?? 5;
  const distance = args.max_hamming_distance ?? 10;

  const collected: Sample[] = [];
  const seenIds = new Set<string>();
  const unprocessed: { photo_id: PhotoId; reason: string }[] = [];
  // One entry per distinct id, keeping the caller's order and the FIRST form
  // of each id: a Map would keep the last one, so [1, "1"] would query with
  // the string and could miss a plugin that keys on the numeric id.
  const ids: PhotoId[] = [];
  const seen = new Set<string>();
  for (const id of args.photo_ids) {
    const key = String(id);
    if (seen.has(key)) continue;
    seen.add(key);
    ids.push(id);
  }
  let reached = 0;

  for (; reached < ids.length; reached++) {
    const remaining = deadline - now();
    if (remaining <= 0) break;
    const photoId = ids[reached];
    try {
      const response = await dispatcher.call("find_duplicate_groups", { photo_ids: [photoId] }, remaining);
      if (now() >= deadline) break;
      if (response.error) throw new Error(response.error);
      const result = response.result as {
        photo_id?: PhotoId;
        capture_time?: unknown;
        file_path?: unknown;
      } | undefined;
      if (typeof result?.capture_time !== "number" || !Number.isFinite(result.capture_time)) {
        throw new Error("No raw capture time");
      }
      if (typeof result.file_path !== "string" || result.file_path === "") {
        throw new Error("Plugin returned no rendered preview path");
      }
      const sample: Sample = {
        photo_id: result.photo_id ?? photoId,
        capture_time: result.capture_time,
        hash: hashPreview(await read(result.file_path)),
      };
      // The same photo can be passed by id and by path: never list it twice.
      const key = String(sample.photo_id);
      if (seenIds.has(key)) continue;
      seenIds.add(key);
      collected.push(sample);
    } catch (error) {
      if (now() >= deadline) break;
      unprocessed.push({ photo_id: photoId, reason: message(error) });
    }
  }

  const samples = groupSamples(collected, window, distance);
  return {
    groups: samples
      .filter((group) => group.length >= 2)
      .map((group) => ({ photo_ids: group.map((sample) => sample.photo_id) })),
    photos: samples.flat().map(({ photo_id, capture_time }) => ({ photo_id, capture_time })),
    unprocessed,
    complete: reached === ids.length,
    remaining_ids: ids.slice(reached),
    time_window_seconds: window,
    max_hamming_distance: distance,
  };
}
