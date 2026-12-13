import type { Tool } from "@modelcontextprotocol/server";

/**
 * A JSON Schema document, held as the authored form. v2's `Tool["inputSchema"]`
 * inlines the SDK's recursive JSONValue union, which TypeScript expands eagerly
 * and rejects our `oneOf`/`anyOf`/`not` on; see asInputSchema() in
 * list-tools-handler.ts, where the boundary cast lives.
 */
export type JsonSchema = Record<string, unknown>;

type InputSchema = JsonSchema;

export interface ToolContract {
  name: string;
  description: string;
  luaHandler: string;
  inputSchema: InputSchema;
  annotations?: Tool["annotations"];
  outputSchema?: Tool["outputSchema"];
}

/**
 * Output schemas for the tools an editing loop leans on.
 *
 * Declaring one is a promise: a client may validate the structuredContent we
 * return against it. So these describe only response shapes that have been
 * observed coming back from a real Lightroom, they mark as `required` only the
 * fields every response carries, and they deliberately do NOT set
 * additionalProperties:false — the Lua side adds diagnostic fields over time
 * (get_photo_preview grew `renditions_received` and `size_usable` this way),
 * and a client should never reject a response for telling it more.
 *
 * The rest of the 56 tools stay schema-less rather than carrying a guess.
 */
const photoRef = {
  type: "object",
  description: "The photo this result is about",
  properties: {
    id: { type: "number" },
    path: { type: "string" },
    filename: { type: "string" },
    width: { type: "number" },
    height: { type: "number" },
  },
} as const;

const OUTPUT_SCHEMAS: Record<string, Tool["outputSchema"]> = {
  get_photo_preview: {
    type: "object",
    properties: {
      success: { type: "boolean" },
      photo: photoRef,
      file_path: { type: "string", description: "JPEG written to the previews folder" },
      mime_type: { type: "string" },
      size_px: { type: "number", description: "Size that was REQUESTED" },
      size_bytes: { type: "number", description: "Bytes on disk" },
      rendered_width: { type: "number", description: "Actual width of the JPEG returned" },
      rendered_height: { type: "number", description: "Actual height of the JPEG returned" },
      size_usable: {
        type: "boolean",
        description:
          "False when Lightroom served a rendition that is not what was asked for — smaller (a cached thumbnail, possibly from before the last edit) or far larger (the full-resolution original). Check this before treating the image as proof of an edit.",
      },
      renditions_received: { type: "number" },
      image_attached_by_server: { type: "boolean" },
      warning: { type: "string" },
      message: { type: "string" },
    },
    required: ["success", "file_path", "size_px"],
  },
  get_selected_photos: {
    type: "object",
    properties: {
      photos: {
        type: "array",
        items: {
          type: "object",
          properties: {
            id: { type: "number" },
            path: { type: "string" },
            filename: { type: "string" },
            dateTimeOriginal: { type: "string" },
          },
        },
      },
      count: { type: "number" },
      has_more: { type: "boolean" },
    },
    required: ["photos", "count"],
  },
  get_develop_settings: {
    type: "object",
    properties: {
      success: { type: "boolean" },
      photo: photoRef,
      fields: { type: "string", enum: ["basic", "all"] },
      settings: { type: "object", description: "Develop setting keys and their stored values" },
      setting_count: { type: "number" },
      skipped_fields: {
        type: "array",
        items: { type: "string" },
        description: "Keys this Lightroom version would not serialise",
      },
      message: { type: "string" },
    },
    required: ["success", "settings"],
  },
  list_masks: {
    type: "object",
    properties: {
      success: { type: "boolean" },
      photo: photoRef,
      fields: { type: "string", enum: ["summary", "full"] },
      masks: {
        type: "array",
        description:
          "Stored CorrectionMasks entries. In 'summary' each carries the correction_id that owns it.",
        items: { type: "object" },
      },
      count: { type: "number", description: "Masks, not corrections" },
      corrections: { type: "number" },
      note: { type: "string" },
      message: { type: "string" },
    },
    required: ["success", "masks", "count"],
  },
  cull_photos: {
    type: "object",
    properties: {
      results: {
        type: "array",
        description: "One row per photo: rank, sharpness, luminance/clipping, capture_time, duplicate_group or error.",
        items: { type: "object" },
      },
      groups: { type: "array", items: { type: "object" }, description: "Duplicate/burst groups (2+ photos)" },
      ranked: { type: "number" },
      group_count: { type: "number" },
      complete: { type: "boolean" },
      remaining_ids: { type: "array", items: { oneOf: [{ type: "string" }, { type: "number" }] } },
      time_window_seconds: { type: "number" },
      max_hamming_distance: { type: "number" },
    },
    required: ["results", "ranked", "complete"],
  },
  rank_by_sharpness: {
    type: "object",
    properties: {
      results: {
        type: "array",
        description: "One row per requested photo: rank (1 = sharpest), sharpness, luminance/clipping, or an error.",
        items: { type: "object" },
      },
      ranked: { type: "number" },
      complete: { type: "boolean" },
      remaining_ids: { type: "array", items: { oneOf: [{ type: "string" }, { type: "number" }] } },
      ratings_applied: { type: "boolean" },
    },
    required: ["results", "ranked", "complete"],
  },
  get_photo_previews: {
    type: "object",
    properties: {
      previews: {
        type: "array",
        description:
          "One entry per requested photo, in input order: requested_id plus image_index when inlined, or an error.",
        items: { type: "object" },
      },
      complete: { type: "boolean" },
      remaining_ids: { type: "array", items: { oneOf: [{ type: "string" }, { type: "number" }] } },
      bytes: { type: "number", description: "Total bytes of the inlined images" },
    },
    required: ["previews", "complete"],
  },
  get_photo_stats: {
    type: "object",
    properties: {
      results: {
        type: "array",
        description:
          "One entry per requested photo, in input order: either stats (width, height, histogram, mean_luminance, shadow_fraction, highlight_fraction, sharpness) or an error.",
        items: { type: "object" },
      },
      complete: { type: "boolean" },
      remaining_ids: { type: "array", items: { oneOf: [{ type: "string" }, { type: "number" }] } },
    },
    required: ["results", "complete"],
  },
  find_duplicate_groups: {
    type: "object",
    properties: {
      groups: {
        type: "array",
        description: "Groups of 2+ photos that look alike and were captured close in time",
        items: { type: "object" },
      },
      photos: { type: "array", items: { type: "object" }, description: "Hashed photos with RAW capture time" },
      unprocessed: { type: "array", items: { type: "object" }, description: "Photos that could not be hashed, with the reason" },
      complete: { type: "boolean" },
      remaining_ids: { type: "array", items: { oneOf: [{ type: "string" }, { type: "number" }] } },
      time_window_seconds: { type: "number" },
      max_hamming_distance: { type: "number" },
    },
    required: ["groups", "complete"],
  },
  summarize_develop_settings: {
    type: "object",
    properties: {
      groups: { type: "array", items: { type: "object" } },
      scanned: { type: "number" },
      matched: { type: "number" },
      truncated: { type: "boolean" },
      min_rating: { type: "number" },
      exported_only: { type: "boolean" },
      exported_check_unavailable: { type: "number" },
    },
    required: ["groups", "scanned", "matched"],
  },
  read_local_adjustments: {
    type: "object",
    properties: {
      success: { type: "boolean" },
      photo_id: { type: "number" },
      fields: { type: "string", enum: ["summary", "full"] },
      count: { type: "number" },
      corrections: {
        type: "array",
        description:
          "Summary view: correction_id, name, active, amount, the sliders actually set, and each mask's id/name. fields='full' returns the verbatim MaskGroupBasedCorrections instead.",
        items: { type: "object" },
      },
      note: { type: "string" },
    },
    required: ["success", "corrections", "count"],
  },
};

export function outputSchemaFor(name: string): Tool["outputSchema"] | undefined {
  return OUTPUT_SCHEMAS[name];
}

export const TOOLS_WITH_OUTPUT_SCHEMA: readonly string[] = Object.keys(OUTPUT_SCHEMAS);

/**
 * Behaviour classification for every tool, as MCP annotations.
 *
 * This matters more here than in most servers: an agent driving this one is
 * editing someone's actual photo library, and until now nothing machine-
 * readable said which of the 56 tools merely look and which ones destroy. The
 * destructiveness of `remove_from_catalog` lived only in the prose of its
 * description.
 *
 * Every tool must appear in exactly one of the three lists below — enforced by
 * a test, so a new tool fails CI until someone classifies it rather than
 * silently inheriting a default.
 *
 * `openWorldHint` is false for all of them: this server talks to one local
 * Lightroom catalog, not an open-ended external world.
 */
const READ_ONLY_TOOLS = [
  "search_photos",
  "get_selected_photos",
  "get_photo_metadata",
  "get_photo_status",
  "get_photo_preview",
  "get_develop_settings",
  "get_tone_curve",
  "get_spots",
  "get_develop_preset",
  "get_collection_photos",
  "compare_develop_presets",
  "read_local_adjustments",
  "list_collections",
  "list_develop_presets",
  "list_watermarks",
  "list_masks",
  "list_folders",
  "list_keywords",
  "get_photo_stats",
  "find_duplicate_groups",
  "summarize_develop_settings",
  "list_develop_snapshots",
  "get_ai_metadata",
  "get_folder_photos",
  "get_photo_previews",
  "get_smart_collection",
  "list_export_presets",
  "get_lens_blur",
  "cull_photos",
] as const;

/**
 * Tools that can take away work the user already has. `reset_develop` wipes
 * adjustments, `clear_spots` drops every spot correction, `remove_mask` with
 * remove_all strips all masks, and `remove_from_catalog` removes photos from
 * the catalog (files on disk survive, but the edits recorded against them do
 * not).
 */
const DESTRUCTIVE_TOOLS = [
  "reset_develop",
  "clear_spots",
  "remove_mask",
  "remove_from_catalog",
  // Snapshots and undo take away work that already exists.
  "apply_develop_snapshot",
  "delete_develop_snapshot",
  "undo_last_step",
  "delete_spot",
] as const;

/** Everything else: it writes, but only adds or overwrites its own target. */
const MUTATING_TOOLS = [
  "create_collection",
  "create_collection_set",
  "create_smart_collection",
  "add_to_collection",
  "create_virtual_copies",
  "create_snapshot",
  "create_develop_preset",
  "export_develop_preset",
  "apply_develop_preset",
  "copy_develop_settings",
  "set_develop_settings",
  "set_white_balance",
  "set_tone_curve",
  "set_process_version",
  "set_noise_reduction",
  "set_mask_adjustments",
  "set_keywords",
  "set_rating",
  "set_flags",
  "set_color_label",
  "batch_metadata",
  "add_spots",
  "add_local_adjustment",
  "add_ai_mask",
  "add_range_mask",
  "apply_auto",
  "ai_denoise",
  "rotate_photo",
  "import_photos",
  "export_photos",
  "select_photos",
  "navigate_photo",
  "toggle_mask_overlay",
  "manage_view_filter",
  "set_gps",
  "set_location",
  "set_ai_metadata",
  "match_photo_style",
  "remove_from_collection",
  "delete_collection",
  "organize_collection",
  "update_smart_collection",
  "rename_keyword",
  "remove_keyword_subtree",
  "auto_keyword",
  "delete_masks",
  "invert_mask",
  "update_spot",
  "export_photo_metadata",
  "update_gradient_mask",
  "create_mask_batch",
  "add_brush_strokes",
  "combine_mask",
  "set_mask_curves",
  "edit_mask_point_colors",
  "set_lens_blur",
  // Writes only when apply_ratings is set, but a tool that CAN write is not
  // read-only.
  "rank_by_sharpness",
] as const;

/**
 * Calling these again with the same arguments lands on the same state.
 * Deliberately excluded: every `add_*`/`create_*` (each call appends another
 * mask, spot, copy or snapshot), `rotate_photo` and `navigate_photo` (they
 * move relative to where they are), `toggle_mask_overlay` (it flips),
 * `apply_auto` and `ai_denoise` (they re-analyse and can land differently),
 * and `export_photos` (on_existing: "rename" writes an extra file each time).
 */
const IDEMPOTENT_TOOLS = new Set<string>([
  "set_develop_settings",
  "set_white_balance",
  "set_tone_curve",
  "set_process_version",
  "set_noise_reduction",
  "set_mask_adjustments",
  "set_keywords",
  "set_rating",
  "set_flags",
  "set_color_label",
  "batch_metadata",
  "select_photos",
  "manage_view_filter",
  "add_to_collection",
  "apply_develop_preset",
  "copy_develop_settings",
  "export_develop_preset",
  "reset_develop",
  "clear_spots",
  "remove_mask",
  "remove_from_catalog",
  "set_gps",
  "set_location",
  "set_ai_metadata",
  "apply_develop_snapshot",
]);

export const READ_ONLY_TOOL_NAMES: readonly string[] = READ_ONLY_TOOLS;
export const DESTRUCTIVE_TOOL_NAMES: readonly string[] = DESTRUCTIVE_TOOLS;
export const MUTATING_TOOL_NAMES: readonly string[] = MUTATING_TOOLS;

const READ_ONLY_SET = new Set<string>(READ_ONLY_TOOLS);
const DESTRUCTIVE_SET = new Set<string>(DESTRUCTIVE_TOOLS);

export function annotationsFor(name: string): Tool["annotations"] {
  const readOnly = READ_ONLY_SET.has(name);
  if (readOnly) {
    return { readOnlyHint: true, openWorldHint: false };
  }
  return {
    readOnlyHint: false,
    destructiveHint: DESTRUCTIVE_SET.has(name),
    idempotentHint: IDEMPOTENT_TOOLS.has(name),
    openWorldHint: false,
  };
}

const MAX_BULK_PHOTO_IDS = 1000;
const MAX_KEYWORDS = 1000;

export const POINT_CURVE_SETTING_KEYS = [
  "ToneCurvePV2012",
  "ToneCurvePV2012Red",
  "ToneCurvePV2012Green",
  "ToneCurvePV2012Blue",
] as const;

export const DEVELOP_SETTING_KEYS = [
  "WhiteBalance",
  "Temperature",
  "Tint",
  "Exposure2012",
  "Contrast2012",
  "Highlights2012",
  "Shadows2012",
  "Whites2012",
  "Blacks2012",
  "Texture",
  "Clarity2012",
  "Dehaze",
  "Vibrance",
  "Saturation",
  "SaturationAdjustmentRed",
  "SaturationAdjustmentOrange",
  "SaturationAdjustmentYellow",
  "SaturationAdjustmentGreen",
  "SaturationAdjustmentAqua",
  "SaturationAdjustmentBlue",
  "SaturationAdjustmentPurple",
  "SaturationAdjustmentMagenta",
  "HueAdjustmentRed",
  "HueAdjustmentOrange",
  "HueAdjustmentYellow",
  "HueAdjustmentGreen",
  "HueAdjustmentAqua",
  "HueAdjustmentBlue",
  "HueAdjustmentPurple",
  "HueAdjustmentMagenta",
  "LuminanceAdjustmentRed",
  "LuminanceAdjustmentOrange",
  "LuminanceAdjustmentYellow",
  "LuminanceAdjustmentGreen",
  "LuminanceAdjustmentAqua",
  "LuminanceAdjustmentBlue",
  "LuminanceAdjustmentPurple",
  "LuminanceAdjustmentMagenta",
  "ParametricShadows",
  "ParametricDarks",
  "ParametricLights",
  "ParametricHighlights",
  "ParametricShadowSplit",
  "ParametricMidtoneSplit",
  "ParametricHighlightSplit",
  ...POINT_CURVE_SETTING_KEYS,
  "ToneCurveName2012",
  "ConvertToGrayscale",
  "Sharpness",
  "SharpenRadius",
  "SharpenDetail",
  "SharpenEdgeMasking",
  "LuminanceSmoothing",
  "LuminanceNoiseReductionDetail",
  "LuminanceNoiseReductionContrast",
  "ColorNoiseReduction",
  "ColorNoiseReductionDetail",
  "ColorNoiseReductionSmoothness",
  "LensProfileEnable",
  "LensManualDistortionAmount",
  "PerspectiveVertical",
  "PerspectiveHorizontal",
  "PerspectiveRotate",
  "PerspectiveScale",
  "PerspectiveAspect",
  "PerspectiveUpright",
  "PostCropVignetteAmount",
  "PostCropVignetteMidpoint",
  "PostCropVignetteRoundness",
  "PostCropVignetteFeather",
  "PostCropVignetteStyle",
  "GrainAmount",
  "GrainSize",
  "GrainFrequency",
  "CropTop",
  "CropLeft",
  "CropBottom",
  "CropRight",
  "CropAngle",
] as const;

const stringArray = (description: string, maxItems?: number) => ({
  type: "array",
  items: { type: "string" },
  minItems: 1,
  ...(maxItems ? { maxItems } : {}),
  description,
});

/**
 * Photo ids come back from the catalog as numbers (`localIdentifier`), so a
 * caller piping search/selection output straight into a write tool sends
 * numbers. Accept both rather than making every caller stringify.
 */
const photoIdSchema = (description: string) => ({
  oneOf: [{ type: "string", minLength: 1 }, { type: "number" }],
  description,
});

const photoIdArray = (description: string) => ({
  type: "array",
  items: { oneOf: [{ type: "string", minLength: 1 }, { type: "number" }] },
  minItems: 1,
  maxItems: MAX_BULK_PHOTO_IDS,
  description,
});

const dateStringSchema = (description: string) => ({
  type: "string",
  pattern: "^\\d{4}-\\d{2}-\\d{2}$",
  description,
});

const scalarDevelopSettingValueSchema = {
  oneOf: [{ type: "number" }, { type: "string" }, { type: "boolean" }],
};

const POINT_CURVE_MIN_PAIRS = 2;
const POINT_CURVE_MAX_PAIRS = 32;

const evenLengthSchemas = Array.from(
  { length: POINT_CURVE_MAX_PAIRS - POINT_CURVE_MIN_PAIRS + 1 },
  (_, index) => {
    const length = (POINT_CURVE_MIN_PAIRS + index) * 2;
    return { minItems: length, maxItems: length };
  },
);

const pointCurveDevelopSettingValueSchema = {
  type: "array",
  items: { type: "integer", minimum: 0, maximum: 255 },
  minItems: POINT_CURVE_MIN_PAIRS * 2,
  maxItems: POINT_CURVE_MAX_PAIRS * 2,
  anyOf: evenLengthSchemas,
  description:
    "Flat input/output pairs for a Lightroom point curve, e.g. [0, 0, 64, 48, 192, 210, 255, 255]. Values are integers from 0 to 255 and the array holds 2 to 32 pairs, so its length is always even. Inputs must be strictly increasing and the curve must start at input 0 and end at input 255.",
};

const pointCurveSettingKeySet = new Set<string>(POINT_CURVE_SETTING_KEYS);

const developSettingsProperties = Object.fromEntries(
  DEVELOP_SETTING_KEYS.map((key) => [
    key,
    pointCurveSettingKeySet.has(key)
      ? pointCurveDevelopSettingValueSchema
      : scalarDevelopSettingValueSchema,
  ]),
);

const presetSelectorProperties = {
  preset_name: { type: "string", minLength: 1, description: "Develop preset name" },
  preset_uuid: { type: "string", minLength: 1, description: "Develop preset UUID (preferred)" },
  preset_folder: { type: "string", minLength: 1, description: "Preset folder for disambiguation" },
  preset_scope: {
    type: "string",
    enum: ["lightroom", "plugin"],
    description: "Lightroom-visible preset or plugin-managed checkpoint",
  },
};

const presetSelectorSchema: InputSchema = {
  type: "object",
  additionalProperties: false,
  properties: presetSelectorProperties,
  anyOf: [{ required: ["preset_uuid"] }, { required: ["preset_name"] }],
};

/**
 * Advanced findPhotos/searchDesc rules — the same { criteria, operation,
 * value, value2? } shape Lightroom uses internally, shared by
 * search_photos (advanced filters) and manage_view_filter (set).
 */
const searchRulesArray = (description: string) => ({
  type: "array",
  minItems: 1,
  maxItems: 20,
  description,
  items: {
    type: "object",
    additionalProperties: false,
    properties: {
      criteria: { type: "string", minLength: 1, description: "Field to test (e.g. 'keywords', 'rating', 'cameraModel', 'lens', 'isoSpeedRating', 'copyName', 'hasAdjustments', 'captureTime', 'text')" },
      operation: { type: "string", minLength: 1, description: "Test (e.g. 'all', 'any', '==', '>=', 'in', 'startsWith')" },
      value: {
        oneOf: [{ type: "string" }, { type: "number" }],
        description: "Value to compare (string or number)",
      },
      value2: {
        oneOf: [{ type: "string" }, { type: "number" }],
        description: "Second value for 'in' (range) operations",
      },
    },
    required: ["criteria", "operation", "value"],
  },
});

export const TOOL_CONTRACTS: ToolContract[] = [
  {
    name: "search_photos",
    luaHandler: "HandlerSearch.searchPhotos",
    description:
      "Search for photos in Lightroom catalog by criteria (paginated, default limit 100). Use the simplified filters (filename, keywords, rating, dates) or advanced `rules` for any findPhotos criterion (cameraModel, lens, isoSpeedRating, copyName, hasAdjustments...). Providing at least one filter significantly improves performance on large catalogs; with no filters at all it lists the whole catalog.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        filename: { type: "string", description: "Search by filename (partial match)" },
        keywords: stringArray("Search by keywords"),
        rating: {
          type: "number",
          description: "Filter by star rating (0-5)",
          minimum: 0,
          maximum: 5,
        },
        start_date: dateStringSchema("Start date (YYYY-MM-DD)"),
        end_date: dateStringSchema("End date (YYYY-MM-DD)"),
        rules: searchRulesArray(
          "Advanced criteria rules (same format as create_smart_collection). Intersect with the simplified filters unless combine is 'union'.",
        ),
        combine: {
          type: "string",
          enum: ["intersect", "union"],
          description: "How filters combine: 'intersect' (AND, default) or 'union' (OR)",
        },
        limit: { type: "number", description: "Max photos to return (default 100; 0 returns only the total)", minimum: 0, maximum: 1000 },
        offset: { type: "number", description: "Number of photos to skip (default 0)", minimum: 0 },
        include_path: { type: "boolean", description: "Include each photo's file path (default true). Set false to save context on long listings." },
      },
    },
  },
  {
    name: "get_selected_photos",
    luaHandler: "HandlerSelection.getSelectedPhotos",
    description: "Get currently selected photos in Lightroom (or filmstrip if no selection). Paginated, default limit 100.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        limit: { type: "number", description: "Max photos to return (default 100; 0 returns only the total)", minimum: 0, maximum: 1000 },
        offset: { type: "number", description: "Number of photos to skip (default 0)", minimum: 0 },
        include_path: { type: "boolean", description: "Include each photo's file path (default true). Set false to save context on long listings." },
      },
    },
  },
  {
    name: "get_photo_metadata",
    luaHandler: "HandlerMetadata.getPhotoMetadata",
    description:
      "Get detailed metadata for a specific photo: EXIF, title/caption/headline, GPS (latitude/longitude/altitude), IPTC location (sublocation/city/stateProvince/country/isoCountryCode), copyright, accessibility text (altText/extendedDescription, Lightroom Classic 13.2+), and develop settings. Pass sections to add the full stored Develop settings and/or the mask table.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        sections: {
          type: "array",
          items: { type: "string", enum: ["developSettings", "masks"] },
          description:
            "Omit for the compact Develop summary (default behaviour). An explicit list (even an empty one) selects exactly those sections: the full stored Develop settings and/or the mask table.",
        },
      },
      required: ["photo_id"],
    },
  },
  {
    name: "list_collections",
    luaHandler: "HandlerCollections.listCollections",
    description: "List all collections in Lightroom catalog (paginated, default limit 100)",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        limit: { type: "number", description: "Max collections to return (default 100; 0 returns only the total)", minimum: 0, maximum: 1000 },
        offset: { type: "number", description: "Number of collections to skip (default 0)", minimum: 0 },
      },
    },
  },
  {
    name: "create_collection",
    luaHandler: "HandlerCollections.createCollection",
    description: "Create a new collection",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        name: { type: "string", description: "Collection name" },
        parent: { type: "string", description: "Parent collection set (optional)" },
      },
      required: ["name"],
    },
  },
  {
    name: "add_to_collection",
    luaHandler: "HandlerCollections.addToCollection",
    description: "Add photos to a collection",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        collection_name: { type: "string", description: "Collection name" },
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
      },
      required: ["collection_name", "photo_ids"],
    },
  },
  {
    name: "set_keywords",
    luaHandler: "HandlerOrganization.setKeywords",
    description: "Add or remove keywords from photos",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        add_keywords: stringArray("Keywords to add", MAX_KEYWORDS),
        remove_keywords: stringArray("Keywords to remove", MAX_KEYWORDS),
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "set_rating",
    luaHandler: "HandlerOrganization.setRating",
    description: "Set star rating for photos",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        rating: {
          type: "number",
          description: "Star rating (0-5)",
          minimum: 0,
          maximum: 5,
        },
      },
      required: ["photo_ids", "rating"],
    },
  },
  {
    name: "import_photos",
    luaHandler: "HandlerImport.importPhotos",
    description: "Import photos into Lightroom catalog",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        source_path: { type: "string", description: "Path to photo or folder to import" },
        collection_name: {
          type: "string",
          description: "Collection to add imported photos to (optional)",
        },
        copy_to: {
          type: "string",
          description: "Destination folder for copying files (optional)",
        },
      },
      required: ["source_path"],
    },
  },
  {
    name: "export_photos",
    luaHandler: "HandlerExport.exportPhotos",
    description:
      "Export photos from Lightroom. Creates the destination folder when it does not exist (the response reports created_directory: true); fails with the path when it cannot.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths to export"),
        destination: { type: "string", description: "Export destination folder" },
        format: {
          type: "string",
          description: "Export format (jpeg, png, tiff, original)",
          enum: ["jpeg", "png", "tiff", "original"],
        },
        quality: {
          type: "number",
          description: "JPEG quality (0-100)",
          minimum: 0,
          maximum: 100,
        },
        width: { type: "number", description: "Max width in pixels (optional)" },
        height: { type: "number", description: "Max height in pixels (optional)" },
        on_existing: {
          type: "string",
          description:
            "What to do when the destination already holds a file with that name (default rename). Lightroom never prompts.",
          enum: ["rename", "overwrite", "skip"],
        },
        watermark: {
          type: "string",
          minLength: 1,
          description:
            "Name of a Lightroom watermark preset to apply (list exact names with list_watermarks). Not valid with format 'original'.",
        },
        preset_name: {
          type: "string",
          minLength: 1,
          description:
            "Saved export preset (from list_export_presets) used as defaults. Explicit arguments win. Only its format, quality, size limit, color space, subfolder flag and collision handling are applied.",
        },
        preset_folder: {
          type: "string",
          minLength: 1,
          description: "Preset folder, to disambiguate a repeated preset name",
        },
      },
      required: ["photo_ids", "destination"],
    },
  },
  {
    name: "list_develop_presets",
    luaHandler: "HandlerDevelop.listDevelopPresets",
    description: "List Lightroom-visible Develop presets and plugin-managed preset checkpoints",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        limit: { type: "number", description: "Max presets to return (default 100; 0 returns only the total)", minimum: 0, maximum: 1000 },
        offset: { type: "number", description: "Number of presets to skip (default 0)", minimum: 0 },
      },
    },
  },
  {
    name: "get_develop_preset",
    luaHandler: "HandlerDevelop.getDevelopPreset",
    description:
      "Read the settings and backing-file metadata for one exact Develop preset. Use preset_uuid or provide folder/scope when names are duplicated.",
    inputSchema: presetSelectorSchema,
  },
  {
    name: "compare_develop_presets",
    luaHandler: "HandlerDevelop.compareDevelopPresets",
    description:
      "Compare two Develop presets and return a deterministic per-setting diff for iterative style matching",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        base: { ...presetSelectorSchema, description: "Approved historical/base preset" },
        candidate: { ...presetSelectorSchema, description: "Candidate preset checkpoint" },
      },
      required: ["base", "candidate"],
    },
  },
  {
    name: "create_develop_preset",
    luaHandler: "HandlerDevelop.createDevelopPreset",
    description:
      "Create a versioned plugin-managed Develop preset checkpoint from selected settings on one photo. The checkpoint is hidden from the Develop panel; export it for handoff.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Source photo ID or file path"),
        preset_name: {
          type: "string",
          minLength: 1,
          description: "Unique versioned checkpoint name; existing plugin names are refused",
        },
        settings: {
          type: "array",
          items: { type: "string", enum: DEVELOP_SETTING_KEYS },
          minItems: 1,
          maxItems: DEVELOP_SETTING_KEYS.length,
          uniqueItems: true,
          description: "Explicit Lightroom SDK setting keys to capture from the source photo",
        },
      },
      required: ["photo_id", "preset_name", "settings"],
    },
  },
  {
    name: "export_develop_preset",
    luaHandler: "HandlerDevelop.exportDevelopPreset",
    description:
      "Copy one exact custom or plugin-managed Develop preset backing file to a destination directory. Existing files are never overwritten; built-in presets without backing files cannot be exported.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        ...presetSelectorProperties,
        destination_dir: {
          type: "string",
          minLength: 1,
          description: "Destination directory; created when missing",
        },
        filename: {
          type: "string",
          minLength: 1,
          description: "Optional leaf filename. Extension must match the Lightroom backing file.",
        },
      },
      required: ["destination_dir"],
      anyOf: [{ required: ["preset_uuid"] }, { required: ["preset_name"] }],
    },
  },
  {
    name: "apply_develop_preset",
    luaHandler: "HandlerDevelop.applyDevelopPreset",
    description: "Apply one exact Develop preset to one or more photos",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        preset_name: {
          type: "string",
          description: "Preset name",
        },
        preset_uuid: { type: "string", description: "Preset UUID (preferred)" },
        preset_folder: { type: "string", description: "Preset folder for disambiguation" },
        preset_scope: { type: "string", enum: ["lightroom", "plugin"] },
        dry_run: {
          type: "boolean",
          description:
            "Resolve the preset and the photos but write nothing: reports would_apply and missing. The preset's individual settings are not reported (applying is the only way the SDK reveals them).",
        },
      },
      required: ["photo_ids"],
      anyOf: [{ required: ["preset_uuid"] }, { required: ["preset_name"] }],
    },
  },
  {
    name: "copy_develop_settings",
    luaHandler: "HandlerDevelop.copyDevelopSettings",
    description: "Copy Develop settings from one photo to others",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        source_id: photoIdSchema("Source photo ID or file path"),
        target_ids: photoIdArray("Target photo IDs or file paths"),
        settings: {
          type: "array",
          items: {
            type: "string",
            enum: DEVELOP_SETTING_KEYS,
          },
          minItems: 1,
          maxItems: DEVELOP_SETTING_KEYS.length,
          description:
            "Optional whitelist of SDK setting keys (e.g., Exposure2012, Contrast2012, HueAdjustmentOrange). Omit to copy all.",
        },
        dry_run: {
          type: "boolean",
          description:
            "Report which targets and keys would change, and write nothing. Details are capped at 10 photos; counts cover every target.",
        },
      },
      required: ["source_id", "target_ids"],
    },
  },
  {
    name: "set_develop_settings",
    luaHandler: "HandlerDevelop.setDevelopSettings",
    description:
      "Set Develop settings directly on a photo. Keys use allowlisted Lightroom SDK names (Exposure2012, WhiteBalance, Contrast2012, Highlights2012, Shadows2012, Whites2012, Blacks2012, Clarity2012, Vibrance, Saturation, HueAdjustmentRed, SaturationAdjustmentOrange, LuminanceAdjustmentYellow, etc.), plus RGB composite and per-channel point curves via ToneCurvePV2012, ToneCurvePV2012Red, ToneCurvePV2012Green, and ToneCurvePV2012Blue. Reads the settings back: the response carries `verified` (what Lightroom stored) and, when a key was refused, `not_applied` plus a warning -- so a follow-up verification call is unnecessary.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        settings: {
          type: "object",
          properties: developSettingsProperties,
          additionalProperties: false,
          minProperties: 1,
          description:
            "Allowlisted SDK setting key/value pairs (e.g., {\"Exposure2012\": 0.5, \"SaturationAdjustmentOrange\": -10})",
        },
        items: {
          type: "array",
          minItems: 1,
          maxItems: 100,
          description:
            "Set different settings on up to 100 photos in ONE catalog write. Every item is validated before anything is written, so a bad item leaves all photos untouched; errors name the item (items.2).",
          items: {
            type: "object",
            additionalProperties: false,
            properties: {
              photo_id: photoIdSchema("Photo ID or file path"),
              settings: {
                type: "object",
                properties: developSettingsProperties,
                additionalProperties: false,
                minProperties: 1,
                description: "Allowlisted SDK setting key/value pairs for this photo",
              },
            },
            required: ["photo_id", "settings"],
          },
        },
      },
      oneOf: [
        { required: ["photo_id", "settings"] },
        { required: ["items"] },
      ],
    },
  },
  {
    name: "ai_denoise",
    luaHandler: "HandlerAI.aiDenoise",
    description:
      "Hybrid AI noise reduction for one RAW/DNG photo. First tries Adobe's native AI Denoise (Photo > Enhance) by selecting the photo in Lightroom and replaying a configurable SendKeys sequence against the Lightroom window (Windows + Lightroom in the foreground required; defaults target the English menu). Verifies success by waiting for the new DNG that AI Denoise writes next to the original. If the native path cannot be verified, falls back to smart manual noise reduction sliders (ISO-aware) and reports which method it used via 'method' ('native' | 'manual_fallback'). Setup: keep Lightroom Classic focused, and adjust native_automation keys if your Lightroom uses another menu language.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path (must be RAW or DNG for the native path)"),
        photo_ids: photoIdArray("Batch: photo IDs or file paths (up to 100)"),
        fallback: {
          type: "string",
          enum: ["manual", "none"],
          description:
            "What to do when the native AI Denoise cannot be verified. 'manual' (default) applies smart manual noise reduction; 'none' returns an error instead.",
        },
        manual_settings: {
          type: "object",
          additionalProperties: false,
          minProperties: 1,
          description:
            "Overrides for the manual fallback sliders. Defaults are ISO-aware (luminance 35-65, color 25).",
          properties: {
            luminance: { type: "number", minimum: 0, maximum: 100, description: "Luminance noise reduction (0-100)" },
            color: { type: "number", minimum: 0, maximum: 100, description: "Color noise reduction (0-100)" },
            luminance_detail: { type: "number", minimum: 0, maximum: 100, description: "Luminance detail (0-100)" },
            luminance_contrast: { type: "number", minimum: 0, maximum: 100, description: "Luminance contrast (0-100)" },
            color_detail: { type: "number", minimum: 0, maximum: 100, description: "Color detail (0-100)" },
            color_smoothness: { type: "number", minimum: 0, maximum: 100, description: "Color smoothness (0-100)" },
          },
        },
        native_automation: {
          type: "object",
          additionalProperties: false,
          description:
            "SendKeys automation overrides. Defaults: window_title 'Lightroom Classic', menu_keys '%pe' (Alt+P opens the Photo menu, then E picks Enhance), confirm_keys '{ENTER}', key_delay_ms 600, verify_timeout_s 90. Use arrow navigation (e.g. '%p{DOWN 3}{ENTER}') or a different first key for other menu languages.",
          properties: {
            window_title: { type: "string", minLength: 1, description: "Lightroom window title (partial match)" },
            menu_keys: {
              type: "string",
              minLength: 1,
              description: "SendKeys sequence that opens Photo > Enhance (e.g. '%pe')",
            },
            confirm_keys: {
              type: "string",
              minLength: 1,
              description: "SendKeys sequence that confirms the Enhance dialog (default '{ENTER}')",
            },
            pre_delay_ms: {
              type: "number",
              minimum: 0,
              maximum: 5000,
              description: "Delay after activating the window before the first keys (default 400)",
            },
            key_delay_ms: {
              type: "number",
              minimum: 0,
              maximum: 5000,
              description: "Delay between the menu keys and the confirm keys (default 600)",
            },
            verify_timeout_s: {
              type: "number",
              minimum: 10,
              maximum: 240,
              description: "Seconds to wait for the new DNG before falling back (default 90)",
            },
          },
        },
      },
      // One photo or a batch, never both. A batch returns one result per
      // photo and stops at 240 s with remaining_ids.
      oneOf: [{ required: ["photo_id"] }, { required: ["photo_ids"] }],
    },
  },
  {
    name: "set_noise_reduction",
    luaHandler: "HandlerAI.setNoiseReduction",
    description:
      "Set manual noise reduction and sharpening sliders (SDK-native, works on any photo). Luminance = LuminanceSmoothing, color = ColorNoiseReduction, plus detail/smoothness controls and the sharpening group.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        luminance: { type: "number", minimum: 0, maximum: 100, description: "Luminance noise reduction (0-100)" },
        color: { type: "number", minimum: 0, maximum: 100, description: "Color noise reduction (0-100)" },
        luminance_detail: { type: "number", minimum: 0, maximum: 100, description: "Luminance detail (0-100)" },
        luminance_contrast: { type: "number", minimum: 0, maximum: 100, description: "Luminance contrast (0-100)" },
        color_detail: { type: "number", minimum: 0, maximum: 100, description: "Color detail (0-100)" },
        color_smoothness: { type: "number", minimum: 0, maximum: 100, description: "Color smoothness (0-100)" },
        sharpness: { type: "number", minimum: 0, maximum: 150, description: "Sharpening amount (0-150)" },
        sharpen_radius: { type: "number", minimum: 0.5, maximum: 3, description: "Sharpening radius (0.5-3)" },
        sharpen_detail: { type: "number", minimum: 0, maximum: 100, description: "Sharpening detail (0-100)" },
        sharpen_edge_masking: { type: "number", minimum: 0, maximum: 100, description: "Edge masking (0-100)" },
      },
      required: ["photo_ids"],
      anyOf: [
        { required: ["luminance"] },
        { required: ["color"] },
        { required: ["luminance_detail"] },
        { required: ["luminance_contrast"] },
        { required: ["color_detail"] },
        { required: ["color_smoothness"] },
        { required: ["sharpness"] },
        { required: ["sharpen_radius"] },
        { required: ["sharpen_detail"] },
        { required: ["sharpen_edge_masking"] },
      ],
    },
  },
  {
    name: "set_white_balance",
    luaHandler: "HandlerDevelop.setWhiteBalance",
    description:
      "Set white balance on photos via a preset (As Shot, Auto, Daylight, Cloudy, Shade, Tungsten, Fluorescent, Flash) or explicit Kelvin temperature (2000-50000) and/or tint (-150 green to 150 magenta). 'Auto' is computed synchronously on SDK 13+. Full effect only on RAW/DNG files.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        preset: {
          type: "string",
          enum: ["As Shot", "Auto", "Daylight", "Cloudy", "Shade", "Tungsten", "Fluorescent", "Flash"],
          description: "White balance preset",
        },
        temperature: {
          type: "number",
          minimum: 2000,
          maximum: 50000,
          description: "Custom temperature in Kelvin (implies preset 'Custom')",
        },
        tint: {
          type: "number",
          minimum: -150,
          maximum: 150,
          description: "Custom tint, -150 (green) to 150 (magenta)",
        },
      },
      required: ["photo_ids"],
      anyOf: [{ required: ["preset"] }, { required: ["temperature"] }, { required: ["tint"] }],
    },
  },
  {
    name: "set_flags",
    luaHandler: "HandlerOrganization.setFlags",
    description:
      "Set the pick/reject flag on photos ('pick', 'reject', or 'none' to clear). Uses the UI selection commands and verifies per photo; photos hidden from the current view source are retried individually and reported.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        flag: {
          type: "string",
          enum: ["pick", "reject", "none"],
          description: "Flag to set ('none' clears pick/reject)",
        },
      },
      required: ["photo_ids", "flag"],
    },
  },
  {
    name: "get_spots",
    luaHandler: "HandlerSpots.getSpots",
    description:
      "List every spot removal of a photo, indexed 1-based in the order update_spot/delete_spot address them: classic heal/clone spots (normalized center, type, source, radius) followed by modern RetouchAreas entries (Generative Remove: opacity, method, spot_type, fill_method and per-mask dab counts). The summary carries retouch_info_count and retouch_areas_count.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
      },
      required: ["photo_id"],
    },
  },
  {
    name: "add_spots",
    luaHandler: "HandlerSpots.addSpots",
    description:
      "Add spot removal spots (heal or clone) to a photo. Coordinates are normalized 0..1 (x right, y down; get_photo_metadata dimensions help convert pixels). The source point defaults to an offset left of the spot; Lightroom recomputes optimal sources automatically in most cases. Existing spots are preserved verbatim and the write is verified by reading back.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        spots: {
          type: "array",
          minItems: 1,
          maxItems: 50,
          description: "Spots to add",
          items: {
            type: "object",
            additionalProperties: false,
            properties: {
              x: { type: "number", minimum: 0, maximum: 1, description: "Center X (normalized 0..1)" },
              y: { type: "number", minimum: 0, maximum: 1, description: "Center Y (normalized 0..1)" },
              radius: { type: "number", minimum: 0.001, maximum: 1, description: "Radius (normalized; default 0.05)" },
              type: { type: "string", enum: ["heal", "clone"], description: "Spot type (default 'heal')" },
              source_x: { type: "number", minimum: 0, maximum: 1, description: "Source X (optional; auto when omitted)" },
              source_y: { type: "number", minimum: 0, maximum: 1, description: "Source Y (optional; auto when omitted)" },
            },
            required: ["x", "y"],
          },
        },
      },
      required: ["photo_id", "spots"],
    },
  },
  {
    name: "clear_spots",
    luaHandler: "HandlerSpots.clearSpots",
    description: "Remove ALL spot removals from a photo -- classic RetouchInfo spots and modern RetouchAreas entries (Generative Remove) -- verified by reading both stores back.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
      },
      required: ["photo_id"],
    },
  },
  {
    name: "update_spot",
    luaHandler: "HandlerSpots.updateSpot",
    description:
      "Rewrite one spot by its 1-based get_spots index. A classic heal/clone spot accepts x, y, radius, type ('heal'/'clone'), source_x, source_y; its opaque tail groups are preserved verbatim. A Generative Remove area accepts only opacity (0-1). Reads back and reports which fields Lightroom did not keep.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        index: { type: "integer", minimum: 1, description: "1-based spot index from get_spots" },
        params: {
          type: "object",
          additionalProperties: false,
          minProperties: 1,
          properties: {
            x: { type: "number", minimum: 0, maximum: 1 },
            y: { type: "number", minimum: 0, maximum: 1 },
            radius: { type: "number", minimum: 0, maximum: 1 },
            type: { type: "string", enum: ["heal", "clone"] },
            source_x: { type: "number", minimum: 0, maximum: 1 },
            source_y: { type: "number", minimum: 0, maximum: 1 },
            opacity: {
              type: "number",
              minimum: 0,
              maximum: 1,
              description: "Generative Remove area: the only field an area accepts",
            },
          },
          description: "Fields to change (at least one)",
        },
      },
      required: ["photo_id", "index", "params"],
    },
  },
  {
    name: "delete_spot",
    luaHandler: "HandlerSpots.deleteSpot",
    description:
      "Delete one spot by its 1-based index from get_spots (confirm: true required). Later indices shift down. Reads the list back and returns the remaining spots; an invalid index fails without changing anything.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        index: { type: "integer", minimum: 1, description: "1-based spot index from get_spots" },
        confirm: { type: "boolean", const: true, description: "Accept deleting this spot" },
      },
      required: ["photo_id", "index", "confirm"],
    },
  },
  {
    name: "list_export_presets",
    luaHandler: "HandlerExport.listExportPresets",
    description:
      "List the export presets saved on disk (not Lightroom's built-ins) with folder, file, id, format, quality, size, file naming and destination. usable is true only for hard-drive exports; the others carry unusable_reason. Read-only; the preset files are parsed as text, never executed.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        folder: { type: "string", minLength: 1, description: "Only this preset folder" },
      },
    },
  },
  {
    name: "export_photo_metadata",
    luaHandler: "HandlerExport.exportPhotoMetadata",
    description:
      "Write metadata for up to 1000 photos to one JSON file on disk: file path, capture time, dimensions, rating, title, caption, GPS, IPTC location, keywords and keyword paths. No develop settings. Omitted photo_ids uses the current selection (or the filmstrip if nothing is selected). Refuses to replace an existing file unless overwrite=true, and verifies the bytes written.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths (default: current selection)"),
        destination: {
          type: "string",
          minLength: 1,
          pattern: "\\.json$",
          description: "Path of the .json file to write; a leading ~/ is expanded",
        },
        overwrite: { type: "boolean", description: "Replace the file if it already exists (default false: fail instead)" },
      },
      required: ["destination"],
    },
  },
  {
    name: "add_local_adjustment",
    luaHandler: "HandlerLocalAdjustments.addLocalAdjustment",
    description:
      "Add a local adjustment with a linear (gradient), radial or brush mask. Linear geometry: center_x/center_y (0..1), angle in degrees (0 = effect grows upward, 90 = to the right), span (0.02-2, default 0.6). Radial geometry: center_x/center_y, radius_x/radius_y (or radius for both, 0.01-1, default 0.3), feather (0-100, default 50), invert (mask outside the ellipse). Brush: dabs = [{x, y}, ...] points to paint, optional radius. Sliders use global Develop units: exposure in EV (-5..5), the rest -100..100. Appends to existing masks without touching them; verifies by reading back through the guarded mask writer.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        name: {
          type: "string",
          minLength: 1,
          maxLength: 120,
          description:
            "Name shown for the mask in Lightroom's Masks panel. Defaults to 'Radial gradient N' / 'Linear gradient N'. Lightroom does NOT name a mask that arrives without one — it appears blank — so give it something meaningful ('People', 'Sky') when the photo will get more than one.",
        },
        mask_type: { type: "string", enum: ["linear", "radial", "brush"], description: "Mask shape ('brush' needs dabs)" },
        dabs: {
          type: "array",
          minItems: 1,
          maxItems: 2000,
          items: {
            type: "object",
            additionalProperties: false,
            properties: {
              x: { type: "number", minimum: 0, maximum: 1 },
              y: { type: "number", minimum: 0, maximum: 1 },
            },
            required: ["x", "y"],
          },
          description: "Brush: points to paint, in order (normalized 0..1)",
        },
        center_x: { type: "number", minimum: 0, maximum: 1, description: "Center X (normalized 0..1, default 0.5)" },
        center_y: { type: "number", minimum: 0, maximum: 1, description: "Center Y (normalized 0..1, default 0.5)" },
        angle: { type: "number", minimum: -360, maximum: 360, description: "Linear: rotation degrees (0 = up)" },
        span: { type: "number", minimum: 0.02, maximum: 2, description: "Linear: total gradient length (default 0.6)" },
        radius: { type: "number", minimum: 0.01, maximum: 1, description: "Radial: radius (default 0.3); brush: stroke radius" },
        radius_x: { type: "number", minimum: 0.01, maximum: 1, description: "Radial: horizontal radius" },
        radius_y: { type: "number", minimum: 0.01, maximum: 1, description: "Radial: vertical radius" },
        feather: { type: "number", minimum: 0, maximum: 100, description: "Radial: edge feather (default 50)" },
        flow: { type: "number", minimum: 0, maximum: 1, description: "Mask opacity/flow (default 1)" },
        invert: { type: "boolean", description: "Radial: invert to affect outside the ellipse" },
        exposure: { type: "number", minimum: -5, maximum: 5, description: "Local exposure (EV)" },
        contrast: { type: "number", minimum: -100, maximum: 100, description: "Local contrast" },
        highlights: { type: "number", minimum: -100, maximum: 100, description: "Local highlights" },
        shadows: { type: "number", minimum: -100, maximum: 100, description: "Local shadows" },
        whites: { type: "number", minimum: -100, maximum: 100, description: "Local whites" },
        blacks: { type: "number", minimum: -100, maximum: 100, description: "Local blacks" },
        clarity: { type: "number", minimum: -100, maximum: 100, description: "Local clarity" },
        dehaze: { type: "number", minimum: -100, maximum: 100, description: "Local dehaze" },
        saturation: { type: "number", minimum: -100, maximum: 100, description: "Local saturation" },
        sharpness: { type: "number", minimum: -100, maximum: 100, description: "Local sharpness" },
        noise_reduction: { type: "number", minimum: -100, maximum: 100, description: "Local noise reduction" },
        temperature: { type: "number", minimum: -100, maximum: 100, description: "Local temperature" },
        tint: { type: "number", minimum: -100, maximum: 100, description: "Local tint" },
      },
      required: ["photo_id", "mask_type"],
      anyOf: [
        { required: ["exposure"] },
        { required: ["contrast"] },
        { required: ["highlights"] },
        { required: ["shadows"] },
        { required: ["whites"] },
        { required: ["blacks"] },
        { required: ["clarity"] },
        { required: ["dehaze"] },
        { required: ["saturation"] },
        { required: ["sharpness"] },
        { required: ["noise_reduction"] },
        { required: ["temperature"] },
        { required: ["tint"] },
      ],
    },
  },
  {
    name: "read_local_adjustments",
    luaHandler: "HandlerLocalAdjustments.readLocalAdjustments",
    description:
      "Read the local adjustment masks a photo currently has (MaskGroupBasedCorrections), including AI/subject/sky masks. Returns a compact summary by default — mask ids (which set_mask_adjustments needs), names, and only the sliders that were actually set. Pass fields='full' for the verbatim structure, e.g. to learn the exact format your Lightroom version stores.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        fields: {
          type: "string",
          enum: ["summary", "full"],
          description:
            "'summary' (default): ids, names and only the sliders actually set — compact enough for an edit/verify loop. 'full': the verbatim structure this Lightroom version stores, including digest/sync bookkeeping.",
        },
      },
      required: ["photo_id"],
    },
  },
  {
    name: "set_mask_adjustments",
    luaHandler: "HandlerLocalAdjustments.setMaskAdjustments",
    description:
      "Apply local sliders to a mask the photo ALREADY has (from list_masks or add_ai_mask) — companion to add_local_adjustment, which only appends new masks. Writes the same MaskGroupBasedCorrections structure directly (photo:applyDevelopSettings), not through the Develop module UI, so it also works for masks created by hand in Lightroom or when add_ai_mask's createNewMask path is unavailable. Geometry is left untouched — only the Local* slider values change. Verifies by reading the mask back.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        mask_id: {
          oneOf: [{ type: "string", minLength: 1 }, { type: "number" }],
          description: "Mask id to adjust (the MaskID inside a CorrectionMasks entry, as returned by list_masks or add_ai_mask)",
        },
        exposure: { type: "number", minimum: -5, maximum: 5, description: "Local exposure (EV)" },
        contrast: { type: "number", minimum: -100, maximum: 100, description: "Local contrast" },
        highlights: { type: "number", minimum: -100, maximum: 100, description: "Local highlights" },
        shadows: { type: "number", minimum: -100, maximum: 100, description: "Local shadows" },
        whites: { type: "number", minimum: -100, maximum: 100, description: "Local whites" },
        blacks: { type: "number", minimum: -100, maximum: 100, description: "Local blacks" },
        clarity: { type: "number", minimum: -100, maximum: 100, description: "Local clarity" },
        dehaze: { type: "number", minimum: -100, maximum: 100, description: "Local dehaze" },
        saturation: { type: "number", minimum: -100, maximum: 100, description: "Local saturation" },
        sharpness: { type: "number", minimum: -100, maximum: 100, description: "Local sharpness" },
        noise_reduction: { type: "number", minimum: -100, maximum: 100, description: "Local noise reduction" },
        temperature: { type: "number", minimum: -100, maximum: 100, description: "Local temperature" },
        tint: { type: "number", minimum: -100, maximum: 100, description: "Local tint" },
      },
      required: ["photo_id", "mask_id"],
      anyOf: [
        { required: ["exposure"] },
        { required: ["contrast"] },
        { required: ["highlights"] },
        { required: ["shadows"] },
        { required: ["whites"] },
        { required: ["blacks"] },
        { required: ["clarity"] },
        { required: ["dehaze"] },
        { required: ["saturation"] },
        { required: ["sharpness"] },
        { required: ["noise_reduction"] },
        { required: ["temperature"] },
        { required: ["tint"] },
      ],
    },
  },
  {
    name: "list_watermarks",
    luaHandler: "HandlerWatermark.listWatermarks",
    description:
      "List the watermark presets defined in Lightroom (from the Watermark Presets folder). Use these names with export_photos' watermark option.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {},
    },
  },
  {
    name: "add_ai_mask",
    luaHandler: "HandlerAIMasks.addAIMask",
    description:
      "Create an AI selection mask on photos — the SDK-exposed equivalent of Select Subject / Select Sky / Select Background / Select Objects / Select People / Select Landscape — and optionally apply adjustment sliders to the new mask in one pass (e.g., subject mask with exposure +0.5 and clarity +10). Requires Lightroom Classic 12.4+ with AI masking; drives the Develop module UI, so Lightroom must be running. Per-photo errors are reported instead of failing the batch; verify visually with get_photo_preview or list_masks. When detection finds no matching region, the photo's entry carries failure_kind ('detection_failed' or 'sdk_error'), suggested_action (a fallback strategy), and warning_screenshots: JPEGs of the Lightroom window captured while its warning banner was on screen (warning_screenshot is the first path; top-level warning/warning_screenshots aggregate every path). Those screenshots are also attached to this response as images — read Lightroom's banner text in them to confirm the exact message, then retry with another selection_type, fall back to add_local_adjustment, or follow suggested_action. warning_capture_error explains why no screenshot exists when capture was impossible.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        selection_type: {
          type: "string",
          enum: ["subject", "sky", "background", "objects", "people", "landscape"],
          description:
            "AI selection target. Availability depends on the Lightroom version and photo content (people/landscape need LrC 12.4+).",
        },
        adjustments: {
          type: "object",
          additionalProperties: false,
          minProperties: 1,
          description:
            "Sliders applied to the new mask (mask-context units). Local color adjustments are not offered here — use add_local_adjustment for those.",
          properties: {
            exposure: { type: "number", minimum: -5, maximum: 5, description: "Local exposure (EV)" },
            contrast: { type: "number", minimum: -100, maximum: 100, description: "Local contrast" },
            highlights: { type: "number", minimum: -100, maximum: 100, description: "Local highlights" },
            shadows: { type: "number", minimum: -100, maximum: 100, description: "Local shadows" },
            whites: { type: "number", minimum: -100, maximum: 100, description: "Local whites" },
            blacks: { type: "number", minimum: -100, maximum: 100, description: "Local blacks" },
            texture: { type: "number", minimum: -100, maximum: 100, description: "Local texture" },
            clarity: { type: "number", minimum: -100, maximum: 100, description: "Local clarity" },
            dehaze: { type: "number", minimum: -100, maximum: 100, description: "Local dehaze" },
            vibrance: { type: "number", minimum: -100, maximum: 100, description: "Local vibrance" },
            saturation: { type: "number", minimum: -100, maximum: 100, description: "Local saturation" },
            sharpness: { type: "number", minimum: 0, maximum: 150, description: "Local sharpening" },
          },
        },
        adjustment_preset: {
          type: "string",
          enum: ["darken_sky", "brighten_subject", "blur_background", "enhance_landscape"],
          description:
            "Named adjustment recipe instead of a manual adjustments object: darken_sky (exposure -0.7, highlights -30, saturation +15), brighten_subject (exposure +0.5, shadows +20, clarity +10), blur_background (sharpness -80, clarity -40), enhance_landscape (clarity +30, vibrance +25, dehaze +15).",
        },
      },
      required: ["photo_ids", "selection_type"],
      // adjustments and adjustment_preset are alternatives, not companions.
      not: { required: ["adjustments", "adjustment_preset"] },
    },
  },
  {
    name: "list_masks",
    luaHandler: "HandlerAIMasks.listMasks",
    description:
      "List the masks of a photo, read straight from the stored MaskGroupBasedCorrections — NOT through the Develop module. LrDevelopController.getAllMasks() only sees the photo loaded in Develop and misses corrections written by add_local_adjustment, which reported zero masks on photos that demonstrably had them. Returns every mask with the correction_id that owns it (for set_mask_adjustments and remove_mask), plus counts of masks and corrections. Does not switch modules or change the selection. Pair with read_local_adjustments to see the sliders set on each mask.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        fields: {
          type: "string",
          enum: ["summary", "full"],
          description:
            "'summary' (default): ids, names and only the sliders actually set — compact enough for an edit/verify loop. 'full': the verbatim structure this Lightroom version stores, including digest/sync bookkeeping.",
        },
      },
      required: ["photo_id"],
    },
  },
  {
    name: "remove_mask",
    luaHandler: "HandlerAIMasks.removeMask",
    description:
      "Remove one mask from a photo by its id (from list_masks / add_ai_mask's mask_id), or every mask at once with remove_all=true (requires confirm=true). Rewrites the stored MaskGroupBasedCorrections rather than calling the Develop module's deleteMask/resetMasking, which silently removed nothing for masks written by add_local_adjustment. A correction left with no masks is dropped, never kept empty. Verified by re-reading after forcing a recompute; an id that matches nothing returns success=false instead of a hollow success.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        mask_id: {
          oneOf: [{ type: "string", minLength: 1 }, { type: "number" }],
          description: "Mask id to delete (as returned by add_ai_mask or list_masks)",
        },
        remove_all: {
          type: "boolean",
          description: "Strip every mask from the photo (Lightroom's resetMasking)",
        },
        confirm: {
          type: "boolean",
          description: "Required confirmation when remove_all=true",
        },
      },
      required: ["photo_id"],
      anyOf: [{ required: ["mask_id"] }, { required: ["remove_all"] }],
      // A specific mask and remove_all are alternatives.
      not: { required: ["mask_id", "remove_all"] },
    },
  },
  {
    name: "set_mask_curves",
    luaHandler: "HandlerLocalAdjustments.setMaskCurves",
    description:
      "Set a local tone curve on a mask (from list_masks): channel main/red/green/blue, points [x, y] in 0-255 with strictly increasing x; missing (0,0)/(255,255) endpoints are added. Goes through the guarded mask writer and returns what Lightroom stored.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        mask_id: { type: "string", minLength: 1, description: "Mask id from list_masks" },
        channel: { type: "string", enum: ["main", "red", "green", "blue"], description: "Curve channel (default main)" },
        points: {
          type: "array",
          minItems: 1,
          maxItems: 16,
          items: { type: "array", minItems: 2, maxItems: 2, items: { type: "number", minimum: 0, maximum: 255 } },
          description: "Curve points as [x, y] pairs",
        },
      },
      required: ["photo_id", "mask_id", "points"],
    },
  },
  {
    name: "edit_mask_point_colors",
    luaHandler: "HandlerLocalAdjustments.editMaskPointColors",
    description:
      "Edit a color range (point color) mask: color_amount (0-1), invert, and/or point_models (the strings Lightroom stores, 'x y r g b t'; replaces the list, [] clears). Verified through the guarded mask writer.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        mask_id: { type: "string", minLength: 1, description: "Color range mask id from list_masks" },
        color_amount: { type: "number", minimum: 0, maximum: 1 },
        invert: { type: "boolean" },
        point_models: {
          type: "array",
          items: { type: "string", minLength: 1 },
          description: "Replacement sample points, each a string of 6 numbers",
        },
      },
      required: ["photo_id", "mask_id"],
      anyOf: [{ required: ["color_amount"] }, { required: ["invert"] }, { required: ["point_models"] }],
    },
  },
  {
    name: "combine_mask",
    luaHandler: "HandlerLocalAdjustments.combineMask",
    description:
      "Combine one mask into another mask's correction (from list_masks): operation 'add' (union), 'subtract' or 'intersect'. The source mask is cloned with a new identity into the base correction; the source correction stays untouched. Goes through the guarded mask writer and returns new_mask_id.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        base_mask_id: { type: "string", minLength: 1, description: "Mask that receives the combination" },
        mask_id: { type: "string", minLength: 1, description: "Mask to combine in" },
        operation: { type: "string", enum: ["add", "subtract", "intersect"], description: "How to combine (default add)" },
      },
      required: ["photo_id", "base_mask_id", "mask_id"],
    },
  },
  {
    name: "add_brush_strokes",
    luaHandler: "HandlerLocalAdjustments.addBrushStrokes",
    description:
      "Append brush dabs to an EXISTING brush mask (a Mask/Paint id, e.g. from get_photo_metadata sections=['masks']): each dab is { x, y } in 0..1. Optionally sets the stroke radius. Goes through the guarded mask writer and verifies the dab count; creating a brush from nothing is not supported.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        mask_id: { type: "string", minLength: 1, description: "Mask/Paint mask id" },
        dabs: {
          type: "array",
          minItems: 1,
          maxItems: 2000,
          items: {
            type: "object",
            additionalProperties: false,
            properties: {
              x: { type: "number", minimum: 0, maximum: 1 },
              y: { type: "number", minimum: 0, maximum: 1 },
            },
            required: ["x", "y"],
          },
          description: "Points to paint, in order",
        },
        radius: { type: "number", exclusiveMinimum: 0, maximum: 1, description: "Brush radius for the whole stroke set" },
      },
      required: ["photo_id", "mask_id", "dabs"],
    },
  },
  {
    name: "get_lens_blur",
    luaHandler: "HandlerLensBlur.get",
    description:
      "Read Lens Blur controls for a photo (Lightroom Classic 13.3+, Process Version 3+): active, amount, cat_eye, highlights_boost, focal_range (near/far) and bokeh style. Activates the photo in Develop to read them, then puts the module and selection back. Controls this Lightroom does not expose are listed in unavailable. Read-only.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: { photo_id: photoIdSchema("Photo ID or file path") },
      required: ["photo_id"],
    },
  },
  {
    name: "set_lens_blur",
    luaHandler: "HandlerLensBlur.set",
    description:
      "Set any subset of Lens Blur controls (Lightroom Classic 13.3+, Process Version 3+): active, amount, cat_eye, highlights_boost, focal_range {near, far} (0-100, near <= far), bokeh (Circle, SoapBubble, Blade, Ring, Anamorphic). Lens Blur is enabled first so Lightroom computes the depth map; active=false disables it after the other changes. Every value is range-checked and verified against what Lightroom STORED: unsaved values are reported in not_verified instead of claimed as applied.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        active: { type: "boolean" },
        amount: { type: "number", description: "Blur amount (Lightroom's own range is enforced at runtime)" },
        cat_eye: { type: "number" },
        highlights_boost: { type: "number" },
        focal_range: {
          type: "object",
          additionalProperties: false,
          properties: {
            near: { type: "number", minimum: 0, maximum: 100 },
            far: { type: "number", minimum: 0, maximum: 100 },
          },
          required: ["near", "far"],
        },
        bokeh: { type: "string", enum: ["Circle", "SoapBubble", "Blade", "Ring", "Anamorphic"] },
      },
      required: ["photo_id"],
    },
  },
  {
    name: "update_gradient_mask",
    luaHandler: "HandlerLocalAdjustments.updateGradientMask",
    description:
      "Move or resize an existing gradient/radial mask by mask_id (from list_masks), leaving its sliders untouched. Omitted geometry keeps its stored value (linear: center_x/center_y/angle/span; radial: center_x/center_y/radius or radius_x/radius_y, feather, invert). Goes through the guarded mask writer: a rejected write is rolled back and reported.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        mask_id: { type: "string", minLength: 1, description: "Mask id from list_masks" },
        center_x: { type: "number", minimum: 0, maximum: 1 },
        center_y: { type: "number", minimum: 0, maximum: 1 },
        angle: { type: "number", minimum: -360, maximum: 360, description: "Linear: rotation degrees (0 = up)" },
        span: { type: "number", minimum: 0.02, maximum: 2, description: "Linear: gradient length" },
        radius: { type: "number", minimum: 0.01, maximum: 1, description: "Radial: radius for both axes" },
        radius_x: { type: "number", minimum: 0.01, maximum: 1 },
        radius_y: { type: "number", minimum: 0.01, maximum: 1 },
        feather: { type: "number", minimum: 0, maximum: 100 },
        invert: { type: "boolean", description: "Radial: invert the mask" },
      },
      required: ["photo_id", "mask_id"],
    },
  },
  {
    name: "create_mask_batch",
    luaHandler: "HandlerLocalAdjustments.createMaskBatch",
    description:
      "Add the same linear/radial local mask with the same sliders to 1-20 photos, one guarded write each. A per-photo failure is reported in its entry and the batch continues; at the 240 s deadline it returns complete=false and remaining_ids. Use add_ai_mask/add_range_mask for AI and range masks on many photos.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Array of photo IDs or file paths"), maxItems: 20 },
        mask_type: { type: "string", enum: ["linear", "radial", "brush"], description: "Mask shape ('brush' needs dabs)" },
        dabs: {
          type: "array",
          minItems: 1,
          maxItems: 2000,
          items: {
            type: "object",
            additionalProperties: false,
            properties: {
              x: { type: "number", minimum: 0, maximum: 1 },
              y: { type: "number", minimum: 0, maximum: 1 },
            },
            required: ["x", "y"],
          },
          description: "Brush: points to paint, in order (normalized 0..1)",
        },
        center_x: { type: "number", minimum: 0, maximum: 1 },
        center_y: { type: "number", minimum: 0, maximum: 1 },
        angle: { type: "number", minimum: -360, maximum: 360 },
        span: { type: "number", minimum: 0.02, maximum: 2 },
        radius: { type: "number", minimum: 0.01, maximum: 1 },
        radius_x: { type: "number", minimum: 0.01, maximum: 1 },
        radius_y: { type: "number", minimum: 0.01, maximum: 1 },
        feather: { type: "number", minimum: 0, maximum: 100 },
        invert: { type: "boolean" },
        name: { type: "string", minLength: 1, maxLength: 120 },
        exposure: { type: "number", minimum: -5, maximum: 5 },
        contrast: { type: "number", minimum: -100, maximum: 100 },
        highlights: { type: "number", minimum: -100, maximum: 100 },
        shadows: { type: "number", minimum: -100, maximum: 100 },
        whites: { type: "number", minimum: -100, maximum: 100 },
        blacks: { type: "number", minimum: -100, maximum: 100 },
        clarity: { type: "number", minimum: -100, maximum: 100 },
        dehaze: { type: "number", minimum: -100, maximum: 100 },
        saturation: { type: "number", minimum: -100, maximum: 100 },
        sharpness: { type: "number", minimum: -100, maximum: 100 },
      },
      required: ["photo_ids", "mask_type"],
      anyOf: [
        { required: ["exposure"] },
        { required: ["contrast"] },
        { required: ["highlights"] },
        { required: ["shadows"] },
        { required: ["whites"] },
        { required: ["blacks"] },
        { required: ["clarity"] },
        { required: ["dehaze"] },
        { required: ["saturation"] },
        { required: ["sharpness"] },
      ],
    },
  },
  {
    name: "delete_masks",
    luaHandler: "HandlerAIMasks.deleteMasks",
    description:
      "Delete several masks from one photo by id (from list_masks) in a single guarded write. A correction left without masks is dropped. Reports how many were removed and verifies the remaining mask count; ids that match nothing are not counted.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        mask_ids: {
          type: "array",
          items: { oneOf: [{ type: "string", minLength: 1 }, { type: "number" }] },
          minItems: 1,
          maxItems: 100,
          description: "Mask ids to delete",
        },
      },
      required: ["photo_id", "mask_ids"],
    },
  },
  {
    name: "invert_mask",
    luaHandler: "HandlerAIMasks.invertMask",
    description:
      "Invert a mask by id (from list_masks): mode='in_place' (default) flips it; mode='copy' keeps the source and adds an inverted duplicate with the same sliders. Goes through the guarded mask writer: if Lightroom does not keep the change the photo is rolled back and the error says so. Returns source_mask_id and mask_id -- use the returned id, since Develop writes can regenerate ids.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        mask_id: { type: "string", minLength: 1, description: "ID of the mask to invert, from list_masks" },
        mode: { type: "string", enum: ["in_place", "copy"], description: "'in_place' flips the mask; 'copy' adds an inverted duplicate (default in_place)" },
      },
      required: ["photo_id", "mask_id"],
    },
  },
  {
    name: "set_tone_curve",
    luaHandler: "HandlerDevelop.setToneCurve",
    description:
      "Set a point curve on a photo: the main luminance curve or an RGB channel curve. Points are [x, y] pairs in 0-255 space with strictly increasing x; missing (0,0)/(255,255) endpoints are added automatically, so a single interior point works. Presets 'linear', 'medium_contrast' and 'strong_contrast' approximate Lightroom's built-in curve dropdown entries. Verified by reading the curve back.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        channel: {
          type: "string",
          enum: ["main", "red", "green", "blue"],
          description: "Curve channel (default 'main')",
        },
        points: {
          type: "array",
          minItems: 1,
          maxItems: 32,
          description:
            "Curve points as [x, y] pairs (0-255, x strictly increasing; endpoints are added automatically), e.g. [[64,56],[192,202]]",
          items: {
            type: "array",
            minItems: 2,
            maxItems: 2,
            items: { type: "number", minimum: 0, maximum: 255 },
          },
        },
        preset: {
          type: "string",
          enum: ["linear", "medium_contrast", "strong_contrast"],
          description: "Built-in curve shape (alternative to points)",
        },
      },
      required: ["photo_id"],
      anyOf: [{ required: ["points"] }, { required: ["preset"] }],
    },
  },
  {
    name: "get_tone_curve",
    luaHandler: "HandlerDevelop.getToneCurve",
    description:
      "Read a photo's tone curves: curve name plus the main/red/green/blue point curves as [x, y] point arrays (and their raw flat SDK arrays).",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
      },
      required: ["photo_id"],
    },
  },
  {
    name: "apply_auto",
    luaHandler: "HandlerDevelop.applyAuto",
    description:
      "Apply Lightroom's official Auto commands — Auto Tone and/or Auto White Balance (the same analysis as the Auto button in Develop) — to photos. Drives the Develop module UI, so Lightroom must be running. Reports per photo which sliders actually changed (before/after diff); 'no slider changes' means the settings were already optimal or the file type does not support Auto.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        operations: {
          type: "array",
          minItems: 1,
          maxItems: 2,
          uniqueItems: true,
          items: { type: "string", enum: ["tone", "white_balance"] },
          description:
            "Which Auto commands to run. Defaults to both ('tone' = Auto Tone, 'white_balance' = Auto WB).",
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "set_color_label",
    luaHandler: "HandlerOrganization.setColorLabel",
    description:
      "Set the color label on photos ('red', 'yellow', 'green', 'blue', 'purple', or 'none' to clear). Verified per photo by reading the label back (case-insensitive to tolerate custom label sets).",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        label: {
          type: "string",
          enum: ["red", "yellow", "green", "blue", "purple", "none"],
          description: "Color label ('none' clears it)",
        },
      },
      required: ["photo_ids", "label"],
    },
  },
  {
    name: "create_virtual_copies",
    luaHandler: "HandlerOrganization.createVirtualCopies",
    description:
      "Create virtual copies of photos (same file, independent develop settings — e.g., one color edit and one B&W from the same original). Returns the ids of the new copies, stacked with their sources.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        count: {
          type: "integer",
          minimum: 1,
          maximum: 20,
          description: "Copies to create per photo (default 1)",
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "create_smart_collection",
    luaHandler: "HandlerOrganization.createSmartCollection",
    description:
      "Create a smart collection that auto-populates from rules (the same criteria format Lightroom uses internally). Example: rules [{criteria:'keywords',operation:'all',value:'wedding'},{criteria:'rating',operation:'>=',value:'3'}] with combine 'intersect' (AND) keeps keyword AND rating matches; 'union' (OR) matches either. Common criteria: keywords, rating, filename, captureTime, copyName, cameraModel, lens, isoSpeedRating, hasAdjustments, text. Operations: all/any (containment), ==/</>/<=/>=, in (ranges, with value2), startsWith/endsWith.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        name: { type: "string", minLength: 1, maxLength: 255, description: "Collection name" },
        combine: {
          type: "string",
          enum: ["intersect", "union"],
          description: "How rules combine: 'intersect' (AND, default) or 'union' (OR)",
        },
        rules: {
          type: "array",
          minItems: 1,
          maxItems: 20,
          description: "Smart collection rules",
          items: {
            type: "object",
            additionalProperties: false,
            properties: {
              criteria: { type: "string", minLength: 1, description: "Field to test (e.g. 'keywords', 'rating', 'captureTime')" },
              operation: { type: "string", minLength: 1, description: "Test (e.g. 'all', 'any', '==', '>=', 'in', 'startsWith')" },
              value: {
                oneOf: [{ type: "string" }, { type: "number" }],
                description: "Value to compare (string or number)",
              },
              value2: {
                oneOf: [{ type: "string" }, { type: "number" }],
                description: "Second value for 'in' (range) operations",
              },
            },
            required: ["criteria", "operation", "value"],
          },
        },
      },
      required: ["name", "rules"],
    },
  },
  {
    name: "get_smart_collection",
    luaHandler: "HandlerCollections.getSmartCollection",
    description:
      "Read a smart collection's rules (the same shape create_smart_collection takes), its combine mode, name and current photo count.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        collection_name: { type: "string", minLength: 1, description: "Collection path from list_collections, or a bare name" },
      },
      required: ["collection_name"],
    },
  },
  {
    name: "update_smart_collection",
    luaHandler: "HandlerCollections.updateSmartCollection",
    description:
      "Change a smart collection's name and/or its rules (rules REPLACE the whole list). Verified by reading back from the same collection object, so a same-named collection elsewhere cannot be confused with it.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        collection_name: { type: "string", minLength: 1, description: "Collection path from list_collections, or a bare name" },
        new_name: { type: "string", minLength: 1, maxLength: 255, description: "New collection name" },
        combine: {
          type: "string",
          enum: ["intersect", "union"],
          description: "How rules combine: 'intersect' (AND, default) or 'union' (OR)",
        },
        rules: {
          type: "array",
          minItems: 1,
          maxItems: 20,
          description: "Replacement rule list",
          items: {
            type: "object",
            additionalProperties: false,
            properties: {
              criteria: { type: "string", minLength: 1 },
              operation: { type: "string", minLength: 1 },
              value: { oneOf: [{ type: "string" }, { type: "number" }] },
              value2: { oneOf: [{ type: "string" }, { type: "number" }] },
            },
            required: ["criteria", "operation", "value"],
          },
        },
      },
      required: ["collection_name"],
      anyOf: [{ required: ["new_name"] }, { required: ["rules"] }],
    },
  },
  {
    name: "get_photo_preview",
    luaHandler: "HandlerPreview.getPhotoPreview",
    description:
      "Render a JPEG preview of a photo (with its current edits) and attach it inline as an image to the tool response — the visual feedback loop for AI edits: edit a photo, call get_photo_preview, and look at the result before batching (the 'preview gate' pattern). The file is also written to the lightroom-mcp previews folder and its path returned for clients that cannot render images. Rendering is asynchronous; photos still building standard previews can take a while.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        size: {
          oneOf: [
            { type: "string", enum: ["small", "medium", "large"] },
            { type: "number", minimum: 32, maximum: 2048 },
          ],
          description:
            "Preview size: 'small' (240px), 'medium' (640px, default), 'large' (1024px), or an exact pixel size (32-2048)",
        },
      },
      required: ["photo_id"],
    },
  },
  {
    name: "remove_from_collection",
    luaHandler: "HandlerCollections.removeFromCollection",
    description:
      "Remove photos from a regular collection (the catalog and other memberships stay) and verify none remain. Returns removed, not_in_collection and missing ids. Smart collections are refused: their rules decide membership.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        collection_name: { type: "string", minLength: 1, description: "Collection path from list_collections, or a bare name" },
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
      },
      required: ["collection_name", "photo_ids"],
    },
  },
  {
    name: "delete_collection",
    luaHandler: "HandlerCollections.deleteCollection",
    description:
      "Delete a collection (photos stay in the catalog) and verify it is gone. Returns photo_count and a reminder that nothing was deleted from disk.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        collection_name: { type: "string", minLength: 1, description: "Collection path from list_collections, or a bare name" },
      },
      required: ["collection_name"],
    },
  },
  {
    name: "organize_collection",
    luaHandler: "HandlerCollections.organizeCollection",
    description:
      "Rate, flag, colour-label and/or tag EVERY photo of a collection in one catalog write, then verify each field by reading it back: rating (0-5, 0 clears), flag (pick/reject/none), color_label (red/yellow/green/blue/purple/none), add_keywords/remove_keywords. Give at least one. The membership is captured before the write (smart collections can change as ratings change) and at most 5000 photos are organized per call. Returns total, verified and per-photo mismatches.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        collection_name: { type: "string", minLength: 1, description: "Collection path from list_collections, or a bare name" },
        rating: { type: "integer", minimum: 0, maximum: 5, description: "Star rating; 0 clears it" },
        flag: { type: "string", enum: ["pick", "reject", "none"] },
        color_label: { type: "string", enum: ["red", "yellow", "green", "blue", "purple", "none"] },
        add_keywords: { type: "array", items: { type: "string", minLength: 1 }, minItems: 1, maxItems: 100, description: "Keywords to add to every photo" },
        remove_keywords: { type: "array", items: { type: "string", minLength: 1 }, minItems: 1, maxItems: 100, description: "Keywords to remove from every photo" },
      },
      required: ["collection_name"],
      anyOf: [
        { required: ["rating"] },
        { required: ["flag"] },
        { required: ["color_label"] },
        { required: ["add_keywords"] },
        { required: ["remove_keywords"] },
      ],
    },
  },
  {
    name: "get_folder_photos",
    luaHandler: "HandlerCatalog.getFolderPhotos",
    description:
      "List the photos of one catalog folder by its full path from list_folders (paginated, default limit 100). Subfolders are excluded unless include_subfolders is true.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        folder_path: { type: "string", minLength: 1, description: "Full folder path from list_folders" },
        include_subfolders: { type: "boolean", description: "Include photos in subfolders (default false)" },
        limit: { type: "integer", minimum: 0, maximum: 1000, description: "Max photos to return (default 100; 0 returns only the total)" },
        offset: { type: "integer", minimum: 0, description: "Photos to skip (default 0)" },
      },
      required: ["folder_path"],
    },
  },
  {
    name: "rename_keyword",
    luaHandler: "HandlerCatalog.renameKeyword",
    description:
      "Rename a keyword in place: tagged photos, parent, children and synonyms stay. Case-insensitive sibling conflicts fail; a case-only rename works. Returns old_path, new_path and photo_count.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        keyword: { type: "string", minLength: 1, description: "Keyword from list_keywords: a unique plain name or a 'Parent|Child' path" },
        new_name: { type: "string", minLength: 1, description: "New name for that keyword (a single name, not a path)" },
      },
      required: ["keyword", "new_name"],
    },
  },
  {
    name: "auto_keyword",
    luaHandler: "HandlerOrganization.autoKeyword",
    description:
      "Tag photos with keywords derived from their own metadata: capture date (YYYY-MM-DD), camera model, lens, and city/country from IPTC. Choose the sources (default date + camera) and optionally nest everything under one parent keyword (e.g. 'Auto'). Re-running is safe: existing keywords are reused and assignments are no-ops. dry_run returns the plan without writing. Verifies every assignment by reading it back.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        sources: {
          type: "array",
          items: { type: "string", enum: ["date", "camera", "lens", "location"] },
          minItems: 1,
          uniqueItems: true,
          description: "Which metadata to turn into keywords (default date + camera)",
        },
        parent: { type: "string", minLength: 1, description: "Optional parent keyword to nest under" },
        dry_run: { type: "boolean", description: "Return the plan without writing (default false)" },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "remove_keyword_subtree",
    luaHandler: "HandlerCatalog.removeKeywordSubtree",
    description:
      "Detach a parent keyword and every descendant from photo_ids, or from all tagged photos with catalog_wide=true. Matches paths ignoring case and verifies no assignment remains. The keyword nodes stay in the catalog; only photo assignments are removed. Use a dedicated parent (e.g. 'AI Keywords') to undo a tagging batch.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        parent: { type: "string", minLength: 1, description: "Parent-first keyword path, e.g. 'AI Keywords' or 'Tags|AI Keywords'" },
        photo_ids: photoIdArray("Photos to detach the subtree from; omit when catalog_wide is true"),
        catalog_wide: { type: "boolean", description: "Detach the subtree from every photo in the catalog; cannot accompany photo_ids" },
      },
      required: ["parent"],
    },
  },
  {
    name: "set_gps",
    luaHandler: "HandlerMetadata.setGps",
    description:
      "Replace GPS coordinates (decimal degrees) on photos and verify them by reading back. Altitude stays unless altitude or clear_altitude is given. Returns updated, verified and missing ids.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        latitude: { type: "number", minimum: -90, maximum: 90, description: "Latitude in decimal degrees (north positive)" },
        longitude: { type: "number", minimum: -180, maximum: 180, description: "Longitude in decimal degrees (east positive)" },
        altitude: { type: "number", minimum: -20000, maximum: 100000, description: "Altitude in metres (optional)" },
        clear_altitude: { type: "boolean", description: "Remove the stored altitude (not valid with altitude)" },
      },
      required: ["photo_ids", "latitude", "longitude"],
    },
  },
  {
    name: "set_location",
    luaHandler: "HandlerMetadata.setLocation",
    description:
      "Set IPTC location fields (the ones get_photo_metadata returns): sublocation, city, state_province, country, iso_country_code. At least one is required; omitted fields stay, empty strings clear. GPS is untouched (use set_gps). Verified by reading every field back.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        sublocation: { type: "string", description: "Venue, landmark or neighbourhood (SDK field 'location')" },
        city: { type: "string" },
        state_province: { type: "string" },
        country: { type: "string" },
        iso_country_code: { type: "string", description: "ISO 3166 country code (e.g. 'AR', 'US')" },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "list_develop_snapshots",
    luaHandler: "HandlerSnapshots.list",
    description: "List a photo's Develop snapshots with their ids and names (the ids apply_develop_snapshot and delete_develop_snapshot take).",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: { photo_id: photoIdSchema("Photo ID or file path") },
      required: ["photo_id"],
    },
  },
  {
    name: "apply_develop_snapshot",
    luaHandler: "HandlerSnapshots.apply",
    description:
      "Restore a photo's Develop settings from one of its snapshots (see list_develop_snapshots). Reports how many settings changed.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        snapshot_id: { type: "string", minLength: 1, description: "Snapshot id returned for this photo" },
      },
      required: ["photo_id", "snapshot_id"],
    },
  },
  {
    name: "delete_develop_snapshot",
    luaHandler: "HandlerSnapshots.delete",
    description: "Delete one Develop snapshot belonging to the photo, verified by listing again.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        snapshot_id: { type: "string", minLength: 1, description: "Snapshot id returned for this photo" },
      },
      required: ["photo_id", "snapshot_id"],
    },
  },
  {
    name: "undo_last_step",
    luaHandler: "HandlerUndo.undoLastStep",
    description:
      "Undo ONE step of Lightroom's SHARED undo history (confirm: true required). It may undo a user or other plug-in action after your edit, and Lightroom can merge recent plug-in writes -- even across photos -- into one step. Use only when undoing the current last step is acceptable.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        confirm: { type: "boolean", const: true, description: "Accept undoing the latest step in Lightroom's shared history" },
      },
      required: ["confirm"],
    },
  },
  {
    name: "set_ai_metadata",
    luaHandler: "HandlerAiMetadata.setAiMetadata",
    description:
      "Store an AI score (0-100) and/or a reason (max 1024 chars) in this plug-in's PRIVATE per-photo metadata. It does not touch IPTC, XMP, keywords or export metadata. Omitted fields stay; an empty string clears one.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        score: { oneOf: [{ type: "integer", minimum: 0, maximum: 100 }, { const: "" }] },
        reason: { type: "string", maxLength: 1024 },
      },
      required: ["photo_ids"],
      anyOf: [{ required: ["score"] }, { required: ["reason"] }],
    },
  },
  {
    name: "get_ai_metadata",
    luaHandler: "HandlerAiMetadata.getAiMetadata",
    description:
      "Read the private AI scores and reasons written by set_ai_metadata, in one batch (up to 1000 ids). Unset fields are omitted; missing ids are reported.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: { photo_ids: photoIdArray("Array of photo IDs or file paths") },
      required: ["photo_ids"],
    },
  },
  {
    name: "match_photo_style",
    luaHandler: "HandlerDevelop.matchPhotoStyle",
    description:
      "Copy a reference photo's LOOK (global tone, colour, curves, detail, noise, grain, vignette) onto targets. It takes a Develop snapshot on each target first, so apply_develop_snapshot can restore it. Excludes crop, perspective, lens corrections, white balance and local adjustments/masks. No pixel adaptation; the reference cannot be a target.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        reference_id: photoIdSchema("Reference photo ID or file path"),
        target_ids: photoIdArray("Target photo IDs or file paths"),
      },
      required: ["reference_id", "target_ids"],
    },
  },
  {
    name: "get_photo_previews",
    luaHandler: "HandlerPreview.getPhotoPreviews",
    description:
      "Render JPEG previews for 1-20 photos and attach them inline, in input order, for culling. Each entry maps requested_id to its 1-based image_index; a photo that fails carries an error and does not fail the batch. Default 256px (64-2048). At most 6 images and 8 MiB are inlined per call; the rest say why and keep their file path. At the time limit it returns complete=false and remaining_ids to retry. Read-only.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: {
          type: "array",
          items: photoIdSchema("Photo ID or file path"),
          minItems: 1,
          maxItems: 20,
          description: "Between 1 and 20 photo IDs or paths, in image order",
        },
        size: { type: "number", minimum: 64, maximum: 2048, description: "Minimum longest edge (64-2048, default 256)" },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "get_photo_stats",
    luaHandler: "HandlerPreview.getPhotoStats",
    description:
      "Measure the rendered JPEG previews of up to 20 photos: 64-bin Rec.709 luma histogram (normalized, 4 levels per bin), mean luminance (0-255), shadow/highlight clipping fractions, and a sharpness score (Laplacian variance after resampling to 512px). These measure the JPEG preview, not raw sensor clipping or full-resolution focus. Per-photo errors do not lose the rest. Read-only: the catalog is unchanged. Use it before a render to decide whether a photo needs work, and after an edit to confirm the change moved the numbers.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: {
          type: "array",
          items: photoIdSchema("Photo ID or file path"),
          minItems: 1,
          maxItems: 20,
          description: "Between 1 and 20 photo IDs or file paths, in result order",
        },
        size: {
          type: "integer",
          minimum: 64,
          maximum: 2048,
          description:
            "Longest edge requested per render (default 512). Lightroom re-renders from the RAW when nothing that big is cached (measured ~60 s/photo); asking no more than your cached preview size (e.g. 240) keeps it fast.",
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "cull_photos",
    luaHandler: "HandlerPreview.getPhotoStats",
    description:
      "One culling pass over a burst (1-20 photos) with a SINGLE render per photo: sharpness ranking (rank 1 = sharpest), duplicate/burst groups by preview dHash plus RAW capture time, and optionally the previews of the top N attached inline. Sharpness is only comparable within one scene. Per-photo errors do not fail the batch; at the time limit it returns complete=false and remaining_ids. Read-only: it writes nothing.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: {
          type: "array",
          items: photoIdSchema("Photo ID or file path"),
          minItems: 1,
          maxItems: 20,
          description: "Between 1 and 20 photo IDs or paths",
        },
        time_window_seconds: { type: "number", minimum: 0, maximum: 86400, description: "Maximum capture-time gap inside a duplicate group (default 5)" },
        max_hamming_distance: { type: "integer", minimum: 0, maximum: 64, description: "Maximum differing dHash bits (default 10)" },
        preview_top: { type: "integer", minimum: 0, maximum: 6, description: "Attach the previews of the N sharpest photos (default 0)" },
        size: {
          type: "integer",
          minimum: 64,
          maximum: 2048,
          description:
            "Longest edge requested per render (default 512). Lightroom re-renders from the RAW when nothing that big is cached (measured ~60 s/photo); asking no more than your cached preview size (e.g. 240) keeps a pass fast.",
        },
        source: {
          type: "string",
          enum: ["rendered", "embedded"],
          description:
            "'rendered' (default) measures Lightroom's render WITH the edits. 'embedded' reads the camera JPEG already inside each RAW file: milliseconds instead of ~26 s per photo, but it shows the photo as shot, not the edits -- right for choosing keepers, wrong for judging an edit.",
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "rank_by_sharpness",
    luaHandler: "HandlerPreview.getPhotoStats",
    description:
      "Rank up to 20 photos by measured sharpness (Laplacian variance of the rendered preview) -- a burst-culling aid: sharpness is only comparable within one scene, not across different photographs. Per-photo errors do not fail the batch. With apply_ratings=true the sharpest frame gets 5 stars and the rest 1 star. Read-only unless apply_ratings is set. At the time limit it returns complete=false and remaining_ids.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: {
          type: "array",
          items: photoIdSchema("Photo ID or file path"),
          minItems: 1,
          maxItems: 20,
          description: "Between 1 and 20 photo IDs or paths",
        },
        apply_ratings: {
          type: "boolean",
          description: "Also write the stars (best 5, rest 1) through set_rating (default false)",
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "find_duplicate_groups",
    luaHandler: "HandlerPreview.findDuplicateGroups",
    description:
      "Group near-duplicates and bursts among up to 100 photos using a 64-bit dHash of each rendered preview plus the RAW capture time. A pair joins a group only when the capture times are within time_window_seconds AND the hashes differ by at most max_hamming_distance bits. Approximate similarity: it does not rank frames. Each photo needs a preview render (measured 30-40s on a cold cache), so a call processes a few photos and returns partial groups with complete=false and remaining_ids: pass those again with the originals to grow the groups. Read-only: no catalog changes.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: {
          type: "array",
          items: photoIdSchema("Photo ID or file path"),
          minItems: 1,
          maxItems: 100,
          description: "Between 1 and 100 photo IDs or file paths",
        },
        time_window_seconds: {
          type: "number",
          minimum: 0,
          maximum: 86400,
          description: "Maximum capture-time gap inside a group (default 5)",
        },
        max_hamming_distance: {
          type: "integer",
          minimum: 0,
          maximum: 64,
          description: "Maximum differing dHash bits (default 10; lower is stricter)",
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "summarize_develop_settings",
    luaHandler: "HandlerStyleSummary.summarize",
    description:
      "Summarize your own keepers' Develop settings by camera model and ISO band (1-400, 401-1600, 1601-6400, 6401+, unknown): median/min/max per SDK setting key. Selects photos with rating >= min_rating (default 4; 0 = all), optionally only exported ones, scanning at most max_photos (default 200). Crop, perspective, Temperature and Tint are excluded, as are all-zero and non-finite values. Read-only: use it to learn your style before editing a new batch.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        min_rating: { type: "integer", minimum: 0, maximum: 5, description: "Minimum star rating, inclusive (default 4)" },
        exported_only: { type: "boolean", description: "Require an exported photo as well as the minimum rating (default false)" },
        max_photos: { type: "integer", minimum: 1, maximum: 200, description: "Maximum photos whose Develop settings are read (default 200)" },
      },
    },
  },
  {
    name: "get_develop_settings",
    luaHandler: "HandlerDevelop.getDevelopSettings",
    description:
      "Read a photo's develop settings (the stored values: exposure, contrast, WB, curves, ...). fields='basic' (default) returns the common develop sliders — small, LLM-friendly; fields='all' returns everything including mask structures. Read-only counterpart of set_develop_settings, and the 'before' half of before/after comparisons.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        fields: {
          type: "string",
          enum: ["basic", "all"],
          description: "'basic' (default): common sliders + curves; 'all': full stored settings",
        },
        max_depth: {
          type: "number",
          minimum: 1,
          maximum: 16,
          description:
            "How deep to serialise nested structures (default 6). Raise it to read a field that would otherwise appear in skipped_fields — Lightroom's FilterList (Distraction Removal: dust and people) nests one level past the default and needs 8.",
        },
      },
      required: ["photo_id"],
    },
  },
  {
    name: "reset_develop",
    luaHandler: "HandlerDevelop.resetDevelop",
    description:
      "Reset a photo's develop settings: scope='all' (like the Reset button), scope='tools' (reset crop/transforms/spot_removal/redeye/healing/masking/gradient/circular_gradient/brushing individually), or scope='params' (reset specific parameters by name). Drives the Develop module; reports a before/after slider diff so you can see what actually changed. Pass photo_ids (up to 100) to reset many photos in one call: one result per photo, a failure does not stop the rest, and at the 240 s deadline the untouched tail comes back as remaining_ids.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        photo_ids: photoIdArray("Batch: photo IDs or file paths (up to 100)"),
        scope: {
          type: "string",
          enum: ["all", "tools", "params"],
          description: "What to reset: everything, specific tools, or specific parameters (default 'all')",
        },
        tools: {
          type: "array",
          minItems: 1,
          uniqueItems: true,
          items: {
            type: "string",
            enum: [
              "crop",
              "transforms",
              "spot_removal",
              "redeye",
              "healing",
              "masking",
              "gradient",
              "circular_gradient",
              "brushing",
            ],
          },
          description: "Tools to reset when scope='tools' ('masking' removes ALL masks)",
        },
        params: {
          type: "array",
          minItems: 1,
          maxItems: 100,
          items: { type: "string", enum: [...DEVELOP_SETTING_KEYS] },
          description: "Parameter names to reset when scope='params' (same names set_develop_settings accepts)",
        },
      },
      // One photo or a batch, never both.
      oneOf: [{ required: ["photo_id"] }, { required: ["photo_ids"] }],
      // tools/params arrays are required by their scope.
      allOf: [
        {
          if: { properties: { scope: { const: "tools" } }, required: ["scope"] },
          then: { required: ["tools"] },
        },
        {
          if: { properties: { scope: { const: "params" } }, required: ["scope"] },
          then: { required: ["params"] },
        },
      ],
    },
  },
  {
    name: "set_process_version",
    luaHandler: "HandlerDevelop.setProcessVersion",
    description:
      "Switch a photo's process version (the calibration engine): 'Version 3' = Process 2012, higher numbers are newer engines (LrC 13+ = 'Version 6'). Modernizing an old photo unlocks AI masking and modern sliders at the cost of a rendering change; going back reverts the look. Reports the version before/after as Lightroom reports it.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        version: {
          type: "string",
          enum: ["Version 1", "Version 2", "Version 3", "Version 4", "Version 5", "Version 6"],
          description: "Process version to switch to",
        },
      },
      required: ["photo_id", "version"],
    },
  },
  {
    name: "create_snapshot",
    luaHandler: "HandlerDevelop.createSnapshot",
    description:
      "Create a named develop snapshot of a photo (an entry in Lightroom's Snapshots panel) - an undo checkpoint before risky edits, e.g., 'before AI denoise' or 'client-approved color'. Pass photo_ids (up to 500) to checkpoint a whole batch in one call: one result per photo, a failure does not stop the rest. The created snapshot's id is read back and returned; list_develop_snapshots, apply_develop_snapshot and delete_develop_snapshot manage the rest of the cycle.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        photo_ids: photoIdArray("Batch: photo IDs or file paths (up to 500)"),
        name: { type: "string", minLength: 1, maxLength: 255, description: "Snapshot name" },
        replace: { type: "boolean", description: "Replace an existing snapshot with this name (default false; otherwise a duplicate name is an error)" },
      },
      required: ["name"],
      // One photo or a batch, never both.
      oneOf: [{ required: ["photo_id"] }, { required: ["photo_ids"] }],
    },
  },
  {
    name: "select_photos",
    luaHandler: "HandlerSelection.selectPhotos",
    description:
      "Set which photos are selected in Lightroom's UI — the selection drives every LrSelection-based command and stages the photo the Develop module loads. Pass photo_ids to replace the selection, or mode: 'all', 'none', 'inverse', 'deselect_others'. Photos outside the current view source are ignored by Lightroom; the response reports how many actually got selected.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths to select (first becomes active)"),
        mode: {
          type: "string",
          enum: ["all", "none", "inverse", "deselect_others"],
          description: "UI selection mode instead of explicit ids",
        },
      },
      anyOf: [{ required: ["photo_ids"] }, { required: ["mode"] }],
      // Explicit ids and a UI mode are alternatives.
      not: { required: ["photo_ids", "mode"] },
    },
  },
  {
    name: "navigate_photo",
    luaHandler: "HandlerSelection.navigatePhoto",
    description:
      "Move to the next or previous photo in the filmstrip (like the arrow keys); the loupe view follows. Returns the now-active photo so you can chain get_photo_preview or develop tools without an extra round-trip.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        direction: {
          type: "string",
          enum: ["next", "previous"],
          description: "Direction to move (default 'next')",
        },
      },
    },
  },
  {
    name: "get_photo_status",
    luaHandler: "HandlerOrganization.getPhotoStatus",
    description:
      "Read the review status of photos in one call: flag (pick/reject/none), star rating and color label per photo. The read-only counterpart of set_flags / set_rating / set_color_label — ideal for triage flows ('show me everything unflagged', then batch-flag).",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "batch_metadata",
    luaHandler: "HandlerOrganization.batchMetadata",
    description:
      "Set IPTC text metadata on many photos at once: title, caption, headline, location, city, stateProvince, country, isoCountryCode, creator, copyright, rightsUsageTerms, creatorUrl, copyrightInfoUrl and the accessibility fields altText/extendedDescription (Lightroom Classic 13.2+). A null value clears the field. Verified per photo by reading every field back; a field this Lightroom cannot read is reported as unsupported instead of failing the batch.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        metadata: {
          type: "object",
          additionalProperties: false,
          minProperties: 1,
          description: "Fields to write (null clears a field)",
          properties: {
            title: { type: "string", description: "IPTC title" },
            caption: { type: "string", description: "IPTC caption / description" },
            headline: { type: "string", description: "IPTC headline" },
            location: { type: "string", description: "IPTC location (sublocation)" },
            city: { type: "string", description: "IPTC city" },
            stateProvince: { type: "string", description: "IPTC state/province" },
            country: { type: "string", description: "IPTC country (readable name)" },
            isoCountryCode: { type: "string", description: "IPTC country code (e.g. 'AR')" },
            creator: { type: "string", description: "IPTC creator / photographer" },
            copyright: { type: "string", description: "IPTC copyright notice" },
            rightsUsageTerms: { type: "string", description: "IPTC rights usage terms" },
            creatorUrl: { type: "string", description: "Creator's website" },
            copyrightInfoUrl: { type: "string", description: "Copyright info URL (e.g. a licensing page)" },
            altText: { type: "string", description: "Accessibility: short description (LrC 13.2+)" },
            extendedDescription: { type: "string", description: "Accessibility: extended description (LrC 13.2+)" },
          },
        },
      },
      required: ["photo_ids", "metadata"],
    },
  },
  {
    name: "rotate_photo",
    luaHandler: "HandlerOrganization.rotatePhoto",
    description:
      "Rotate photos 90 degrees left or right (batch). Applies to the stored orientation, so previews and exports pick it up.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        direction: {
          type: "string",
          enum: ["left", "right"],
          description: "Rotation direction (default 'right' — clockwise)",
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "remove_from_catalog",
    luaHandler: "HandlerOrganization.removeFromCatalog",
    description:
      "Remove photos from the Lightroom catalog. DESTRUCTIVE (undo is limited) but files on disk are NOT deleted — only the catalog entries. The Lightroom SDK cannot remove catalog entries, so the handler selects the photos and drives Lightroom's own Remove command via the keyboard; keep Lightroom in the foreground and dismiss no other dialog. Windows-only. Requires confirm=true; the handler verifies the ids no longer resolve afterwards.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        confirm: {
          type: "boolean",
          enum: [true],
          description: "Must be true — guards against accidental catalog removal",
        },
      },
      required: ["photo_ids", "confirm"],
    },
  },
  {
    name: "list_folders",
    luaHandler: "HandlerCatalog.listFolders",
    description:
      "List the catalog's folder tree (the Folders panel): each root folder with its name, path and photo counts; set include_subfolders for the full tree. Folders are identified by path (they have no numeric id) — use the paths with search_photos rules or when importing.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        limit: { type: "number", description: "Max folders to return (default 100; 0 returns only the total)", minimum: 0, maximum: 1000 },
        offset: { type: "number", description: "Number of folders to skip (default 0)", minimum: 0 },

        include_subfolders: {
          type: "boolean",
          description: "Also list subfolders recursively (default false: only root folders)",
        },
      },
    },
  },
  {
    name: "list_keywords",
    luaHandler: "HandlerCatalog.listKeywords",
    description:
      "List the catalog's top-level keyword tree entries with their photo counts — the vocabulary set_keywords can draw from (use set_keywords with add_keywords to attach them to photos).",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        limit: { type: "number", description: "Max keywords to return (default 100; 0 returns only the total)", minimum: 0, maximum: 1000 },
        offset: { type: "number", description: "Number of keywords to skip (default 0)", minimum: 0 },
      },
    },
  },
  {
    name: "manage_view_filter",
    luaHandler: "HandlerCatalog.manageViewFilter",
    description:
      "Read, set or clear Lightroom's Library view filter (the filter bar above the grid). Set uses the same rule format as create_smart_collection (e.g., rating >= 3 AND keyword 'wedding'). The filter changes what the grid shows — combine with get_selected_photos / select_photos mode 'all' to operate on the filtered set.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        action: {
          type: "string",
          enum: ["get", "set", "clear"],
          description: "Read the current filter, apply rules, or clear it (default 'get')",
        },
        combine: {
          type: "string",
          enum: ["intersect", "union"],
          description: "How rules combine: 'intersect' (AND, default) or 'union' (OR)",
        },
        rules: searchRulesArray("Filter rules (required when action='set')"),
      },
      // rules are only mandatory for the 'set' action.
      allOf: [
        {
          if: { properties: { action: { const: "set" } }, required: ["action"] },
          then: { required: ["rules"] },
        },
      ],
    },
  },
  {
    name: "get_collection_photos",
    luaHandler: "HandlerCollections.getCollectionPhotos",
    description:
      "List the photos inside a collection (by name, including inside collection sets), paginated, with id/path/filename/rating/label per photo — the bridge from a collection to the tools that work on photo ids.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        collection_name: { type: "string", minLength: 1, description: "Collection name (as shown by list_collections)" },
        limit: { type: "number", description: "Max photos to return (default 100; 0 returns only the total)", minimum: 0, maximum: 1000 },
        offset: { type: "number", description: "Number of photos to skip (default 0)", minimum: 0 },
        include_path: { type: "boolean", description: "Include each photo's file path (default true). Set false to save context on long listings." },
      },
      required: ["collection_name"],
    },
  },
  {
    name: "create_collection_set",
    luaHandler: "HandlerCollections.createCollectionSet",
    description:
      "Create a collection set (a folder that groups collections in the Catalog panel). Optional parent_set_name nests it inside another set.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        name: { type: "string", minLength: 1, maxLength: 255, description: "Set name" },
        parent_set_name: { type: "string", minLength: 1, description: "Parent set to nest inside (optional)" },
      },
      required: ["name"],
    },
  },
  {
    name: "add_range_mask",
    luaHandler: "HandlerAIMasks.addRangeMask",
    description:
      "Create a range mask (luminance / color / depth) on photos and optionally apply adjustment sliders to it — e.g., a luminance mask with exposure -0.5 darkens the bright tones. HONEST LIMITATION: the SDK cannot set the range bounds or sample points, so the mask starts covering the full range; refine the bounds in Lightroom's UI, or drive the look through the sliders. 'depth' needs photos with depth data (e.g., iPhone portraits) and is refused on Lightroom Classic 16.x, which reports depth data even on photos without a depth map; create depth range masks in Lightroom's masking panel instead.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        range_type: {
          type: "string",
          enum: ["luminance", "color", "depth"],
          description: "What the mask selects by (default 'luminance')",
        },
        adjustments: {
          type: "object",
          additionalProperties: false,
          minProperties: 1,
          description: "Sliders applied to the new mask (mask-context units)",
          properties: {
            exposure: { type: "number", minimum: -5, maximum: 5, description: "Local exposure (EV)" },
            contrast: { type: "number", minimum: -100, maximum: 100, description: "Local contrast" },
            highlights: { type: "number", minimum: -100, maximum: 100, description: "Local highlights" },
            shadows: { type: "number", minimum: -100, maximum: 100, description: "Local shadows" },
            whites: { type: "number", minimum: -100, maximum: 100, description: "Local whites" },
            blacks: { type: "number", minimum: -100, maximum: 100, description: "Local blacks" },
            texture: { type: "number", minimum: -100, maximum: 100, description: "Local texture" },
            clarity: { type: "number", minimum: -100, maximum: 100, description: "Local clarity" },
            dehaze: { type: "number", minimum: -100, maximum: 100, description: "Local dehaze" },
            vibrance: { type: "number", minimum: -100, maximum: 100, description: "Local vibrance" },
            saturation: { type: "number", minimum: -100, maximum: 100, description: "Local saturation" },
            sharpness: { type: "number", minimum: 0, maximum: 150, description: "Local sharpening" },
          },
        },
        adjustment_preset: {
          type: "string",
          enum: ["darken_sky", "brighten_subject", "blur_background", "enhance_landscape"],
          description: "Named adjustment recipe instead of a manual adjustments object",
        },
      },
      required: ["photo_ids"],
      not: { required: ["adjustments", "adjustment_preset"] },
    },
  },
  {
    name: "toggle_mask_overlay",
    luaHandler: "HandlerAIMasks.toggleMaskOverlay",
    description:
      "Toggle the red mask overlay in Lightroom's Develop view for a photo — the fastest way for a human to eyeball what add_ai_mask / add_local_adjustment actually selected. Also useful after AI masking to review the selection edges before batching.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
      },
      required: ["photo_id"],
    },
  },
];
