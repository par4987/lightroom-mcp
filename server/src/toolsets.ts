import { TOOL_CONTRACTS } from "./tool-contracts.js";

export const TOOLSETS_ENV_VAR = "LIGHTROOM_MCP_TOOLSETS";

export const TOOLSET_NAMES = ["core", "develop", "masks"] as const;
export type Toolset = (typeof TOOLSET_NAMES)[number];

/**
 * Which toolset each of our 94 tools belongs to. Unlike the upstream, the
 * default is ALL toolsets: hiding tools by default would break every existing
 * `npx @pired/lightroom-mcp` install. This is a narrowing switch, not a new
 * default. A tool missing from these lists fails a contract test, so a newly
 * added tool cannot silently appear in every toolset.
 */
const CORE_TOOLS = [
  "search_photos",
  "get_selected_photos",
  "get_photo_metadata",
  "list_collections",
  "create_collection",
  "add_to_collection",
  "set_keywords",
  "set_rating",
  "import_photos",
  "export_photos",
  "get_photo_preview",
  "get_photo_status",
  "select_photos",
  "navigate_photo",
  "batch_metadata",
  "remove_from_catalog",
  "list_folders",
  "list_keywords",
  "manage_view_filter",
  "get_collection_photos",
  "create_collection_set",
  "create_smart_collection",
  "set_color_label",
  "set_flags",
  "create_virtual_copies",
  "list_watermarks",
  "find_duplicate_groups",
  "set_gps",
  "set_location",
  "set_ai_metadata",
  "get_ai_metadata",
  "undo_last_step",
  "remove_from_collection",
  "delete_collection",
  "organize_collection",
  "get_smart_collection",
  "update_smart_collection",
  "get_folder_photos",
  "list_export_presets",
  "rename_keyword",
  "remove_keyword_subtree",
  "auto_keyword",
  "export_photo_metadata",
  "get_photo_previews",
  "rank_by_sharpness",
  "cull_photos",
] as const;

const DEVELOP_TOOLS = [
  "list_develop_presets",
  "get_develop_preset",
  "compare_develop_presets",
  "create_develop_preset",
  "export_develop_preset",
  "apply_develop_preset",
  "copy_develop_settings",
  "set_develop_settings",
  "ai_denoise",
  "set_noise_reduction",
  "set_white_balance",
  "set_tone_curve",
  "get_tone_curve",
  "apply_auto",
  "get_develop_settings",
  "reset_develop",
  "set_process_version",
  "create_snapshot",
  "rotate_photo",
  "get_photo_stats",
  "summarize_develop_settings",
  "get_lens_blur",
  "set_lens_blur",
  "list_develop_snapshots",
  "apply_develop_snapshot",
  "delete_develop_snapshot",
  "match_photo_style",
] as const;

const MASK_TOOLS = [
  "get_spots",
  "add_spots",
  "clear_spots",
  "add_local_adjustment",
  "read_local_adjustments",
  "set_mask_adjustments",
  "add_ai_mask",
  "list_masks",
  "remove_mask",
  "add_range_mask",
  "toggle_mask_overlay",
  "delete_masks",
  "invert_mask",
  "update_spot",
  "delete_spot",
  "update_gradient_mask",
  "create_mask_batch",
  "add_brush_strokes",
  "combine_mask",
  "set_mask_curves",
  "edit_mask_point_colors",
] as const;

export const TOOLSET_FOR_TOOL: ReadonlyMap<string, Toolset> = new Map<string, Toolset>([
  ...CORE_TOOLS.map((name): [string, Toolset] => [name, "core"]),
  ...DEVELOP_TOOLS.map((name): [string, Toolset] => [name, "develop"]),
  ...MASK_TOOLS.map((name): [string, Toolset] => [name, "masks"]),
]);

/** `core` is always enabled: search, selection and listing are the base surface. */
export function parseToolsets(raw?: string | undefined): ReadonlySet<Toolset> {
  const value = raw?.trim() ?? "";
  if (value === "" || value.toLowerCase() === "all") return new Set(TOOLSET_NAMES);

  const requested = value.split(",").map((name) => name.trim());
  const allowed = new Set<string>([...TOOLSET_NAMES, "all"]);
  for (const name of requested) {
    if (!allowed.has(name)) {
      throw new Error(
        `${TOOLSETS_ENV_VAR} has unknown toolset "${name}". ` +
          `Valid names: core, develop, masks, all.`,
      );
    }
  }
  if (requested.includes("all")) return new Set(TOOLSET_NAMES);
  return new Set<Toolset>([
    "core",
    ...requested.filter((name): name is Toolset => TOOLSET_NAMES.some((valid) => valid === name)),
  ]);
}

/** A tool is published when its toolset is enabled. Used for listing and for dispatch. */
export function toolEnabled(name: string, enabled: ReadonlySet<Toolset>): boolean {
  const toolset = TOOLSET_FOR_TOOL.get(name);
  return toolset !== undefined && enabled.has(toolset);
}

/** Exported for the completeness test; every contract must be classified. */
export const CLASSIFIED_TOOL_NAMES: readonly string[] = [...TOOLSET_FOR_TOOL.keys()];
export const CONTRACT_TOOL_NAMES: readonly string[] = TOOL_CONTRACTS.map((tool) => tool.name);
