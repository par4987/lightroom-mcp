/** Env switch that hides and rejects every tool that can write to the catalog. */
export const READ_ONLY_ENV_VAR = "LIGHTROOM_MCP_READ_ONLY";

/**
 * Strict on purpose: a typo in a safety setting must fail startup rather than
 * silently giving the model write access to a real photo library.
 */
export function parseReadOnly(raw?: string | undefined): boolean {
  const value = raw?.trim() ?? "";
  if (value === "" || value === "false" || value === "0") return false;
  if (value === "true" || value === "1") return true;
  throw new Error(
    `${READ_ONLY_ENV_VAR} has invalid value "${value}". ` +
      `Accepted values: true, 1, false, 0; unset or empty means false.`,
  );
}
