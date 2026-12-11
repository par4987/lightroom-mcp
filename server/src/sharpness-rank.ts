import type { Dispatcher } from "./dispatcher.js";
import { getPhotoStats, type AnalysisDeps } from "./photo-stats.js";

/**
 * Ranks a set of photos by measured sharpness (Laplacian variance of the
 * rendered preview). Sharpness is only comparable within one scene: this is
 * a burst-culling aid, not a quality score across different photographs.
 *
 * Optionally marks the sharpest frame 5 stars and the rest 1 star, through
 * the same set_rating action the agent would call.
 */

type PhotoId = string | number;

export interface RankArgs {
  photo_ids: PhotoId[];
  apply_ratings?: boolean;
}

export interface RankRow {
  photo_id: PhotoId;
  rank?: number;
  sharpness?: number;
  mean_luminance?: number;
  shadow_fraction?: number;
  highlight_fraction?: number;
  rating_applied?: number;
  error?: string;
}

export interface RankResult {
  results: RankRow[];
  ranked: number;
  complete: boolean;
  remaining_ids: PhotoId[];
  ratings_applied: boolean;
}

export const BEST_RATING = 5;
export const REST_RATING = 1;

export async function rankBySharpness(
  dispatcher: Pick<Dispatcher, "call">,
  args: RankArgs,
  deps: AnalysisDeps = {},
): Promise<RankResult> {
  const stats = await getPhotoStats(dispatcher, args.photo_ids, deps);

  const rows: RankRow[] = stats.results.map((entry) =>
    entry.stats
      ? {
          photo_id: entry.photo_id,
          sharpness: entry.stats.sharpness,
          mean_luminance: entry.stats.mean_luminance,
          shadow_fraction: entry.stats.shadow_fraction,
          highlight_fraction: entry.stats.highlight_fraction,
        }
      : { photo_id: entry.photo_id, error: entry.error ?? "No statistics" },
  );

  // Highest sharpness first; ties keep the input order (stable sort).
  const measurable = rows
    .filter((row): row is RankRow & { sharpness: number } => row.sharpness !== undefined)
    .sort((left, right) => right.sharpness - left.sharpness);
  measurable.forEach((row, index) => {
    row.rank = index + 1;
  });

  let ratingsApplied = false;
  if (args.apply_ratings === true && measurable.length > 0) {
    ratingsApplied = true;
    for (const row of measurable) {
      const rating = row.rank === 1 ? BEST_RATING : REST_RATING;
      const response = await dispatcher.call("set_rating", {
        photo_ids: [row.photo_id],
        rating,
      });
      if (response.error) {
        row.error = `rating not applied: ${response.error}`;
      } else {
        row.rating_applied = rating;
      }
    }
  }

  return {
    results: rows,
    ranked: measurable.length,
    complete: stats.complete,
    remaining_ids: stats.remaining_ids,
    ratings_applied: ratingsApplied,
  };
}
