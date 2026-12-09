import { readFile } from "node:fs/promises";
import type { Dispatcher } from "./dispatcher.js";

/**
 * Batch previews for culling: the plugin renders one JPEG per photo to disk and
 * this module collects them, attaching the images (under a cap) and reporting
 * per-photo errors. Unlike get_photo_preview there is no single image block:
 * each successfully inlined entry says which 1-based image it is.
 */

type PhotoId = string | number;

const DEADLINE_MS = 60_000;
const MAX_INLINE_IMAGES = 6;
const MAX_INLINE_BYTES = 8 * 1024 * 1024;

export interface PreviewEntry {
  requested_id: PhotoId;
  photo_id?: PhotoId;
  /** 1-based position among the attached images, when this entry was inlined. */
  image_index?: number;
  size_usable?: boolean;
  warning?: string;
  error?: string;
}

export interface AttachedImage {
  data: string;
  bytes: number;
}

export interface PhotoPreviewsResult {
  previews: PreviewEntry[];
  images: AttachedImage[];
  complete: boolean;
  remaining_ids: PhotoId[];
  bytes: number;
}

export interface PreviewDeps {
  readFile?: (path: string) => Promise<Uint8Array>;
  now?: () => number;
}

function message(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

export async function getPhotoPreviews(
  dispatcher: Pick<Dispatcher, "call">,
  photoIds: PhotoId[],
  size?: number,
  deps: PreviewDeps = {},
): Promise<PhotoPreviewsResult> {
  const read = deps.readFile ?? ((path: string) => readFile(path));
  const now = deps.now ?? (() => performance.now());
  const deadline = now() + DEADLINE_MS;

  const previews: PreviewEntry[] = [];
  const images: AttachedImage[] = [];
  const remaining: PhotoId[] = [];
  let bytes = 0;

  for (let index = 0; index < photoIds.length; index++) {
    const requestedId = photoIds[index];
    const left = deadline - now();
    if (left <= 0) {
      remaining.push(...photoIds.slice(index));
      break;
    }
    try {
      const response = await dispatcher.call(
        "get_photo_previews",
        size === undefined ? { photo_ids: [requestedId] } : { photo_ids: [requestedId], size },
        left,
      );
      if (response.error) throw new Error(response.error);
      const result = response.result as
        | { photo_id?: PhotoId; file_path?: unknown; size_usable?: unknown; warning?: unknown }
        | undefined;
      if (typeof result?.file_path !== "string" || result.file_path === "") {
        throw new Error("Plugin returned no rendered preview path");
      }
      const entry: PreviewEntry = {
        requested_id: requestedId,
        photo_id: result.photo_id ?? requestedId,
        size_usable: typeof result.size_usable === "boolean" ? result.size_usable : undefined,
        warning: typeof result.warning === "string" ? result.warning : undefined,
      };
      const data = await read(result.file_path);
      if (images.length >= MAX_INLINE_IMAGES) {
        entry.warning = `${entry.warning ? entry.warning + " " : ""}Not inlined: the cap of ${MAX_INLINE_IMAGES} images per call was reached; the file is at ${result.file_path}`;
      } else if (bytes + data.byteLength > MAX_INLINE_BYTES) {
        entry.warning = `${entry.warning ? entry.warning + " " : ""}Not inlined: the ${MAX_INLINE_BYTES} byte budget was reached; the file is at ${result.file_path}`;
      } else {
        images.push({ data: Buffer.from(data).toString("base64"), bytes: data.byteLength });
        bytes += data.byteLength;
        entry.image_index = images.length;
      }
      previews.push(entry);
    } catch (error) {
      if (now() >= deadline) {
        remaining.push(...photoIds.slice(index));
        break;
      }
      previews.push({ requested_id: requestedId, error: message(error) });
    }
  }

  return {
    previews,
    images,
    complete: remaining.length === 0,
    remaining_ids: remaining,
    bytes,
  };
}

export const PHOTO_PREVIEW_LIMITS = { MAX_INLINE_IMAGES, MAX_INLINE_BYTES, DEADLINE_MS } as const;
