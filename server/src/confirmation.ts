import { createHash, createHmac, randomBytes, timingSafeEqual } from "node:crypto";
import {
  acceptedContent,
  inputRequired,
  type ElicitResult,
  type InputRequiredResult,
} from "@modelcontextprotocol/server";
import { DESTRUCTIVE_TOOL_NAMES } from "./tool-contracts.js";

/**
 * Opt-in for hosts that cannot ask the user themselves. With it off, a
 * destructive tool is refused when the client has no elicitation capability:
 * `confirm: true` from the model is NOT the same as a person confirming.
 */
export const ALLOW_MODEL_CONFIRM_ENV_VAR = "LIGHTROOM_MCP_ALLOW_MODEL_CONFIRM";

export function parseAllowModelConfirm(raw?: string | undefined): boolean {
  const value = raw?.trim() ?? "";
  if (value === "" || value === "false" || value === "0") return false;
  if (value === "true" || value === "1") return true;
  throw new Error(
    `${ALLOW_MODEL_CONFIRM_ENV_VAR} has invalid value "${value}". ` +
      `Accepted values: true, 1, false, 0; unset or empty means false.`,
  );
}

const DESTRUCTIVE = new Set<string>(DESTRUCTIVE_TOOL_NAMES);
const CONFIRM_KEY = "confirm";

interface ConfirmSchema {
  [key: string]: unknown;
  type: "object";
  properties: {
    confirm: { type: "boolean"; title: string; description: string };
  };
  required: string[];
}

const CONFIRM_SCHEMA: ConfirmSchema = {
  type: "object",
  properties: {
    confirm: {
      type: "boolean",
      title: "I confirm this destructive edit",
      description: "Only confirm if you want this to remove existing work.",
    },
  },
  required: ["confirm"],
};

/** Per-process secret: a client cannot mint or replay a confirmation state. */
const stateSecret = randomBytes(32);

function hmac(body: string): string {
  return createHmac("sha256", stateSecret).update(body).digest("base64url");
}

function argsDigest(args: unknown): string {
  return createHash("sha256")
    .update(JSON.stringify(args ?? {}))
    .digest("base64url");
}

/** Binds the approval to this exact tool and arguments, so it cannot be replayed. */
function mintState(name: string, args: unknown): string {
  const body = Buffer.from(
    JSON.stringify({ name, args: argsDigest(args) }),
    "utf8",
  ).toString("base64url");
  return `${body}.${hmac(body)}`;
}

function verifyState(state: string | undefined, name: string, args: unknown): boolean {
  if (typeof state !== "string") return false;
  const [body, signature] = state.split(".");
  if (!body || !signature) return false;
  const expected = hmac(body);
  if (signature.length !== expected.length) return false;
  if (!timingSafeEqual(Buffer.from(signature), Buffer.from(expected))) return false;
  try {
    const parsed = JSON.parse(Buffer.from(body, "base64url").toString("utf8")) as {
      name?: unknown;
      args?: unknown;
    };
    return parsed.name === name && parsed.args === argsDigest(args);
  } catch {
    return false;
  }
}

export function confirmationMessage(name: string): string {
  return (
    `Confirm destructive edit "${name}"? This can remove work already in your catalog. ` +
    `Answer 'confirm' only if you want it to proceed.`
  );
}

function refusal(name: string, reason: string): string {
  return (
    `Refused "${name}": ${reason} No catalog changes were made. ` +
    `To let the model confirm with confirm=true instead, set ${ALLOW_MODEL_CONFIRM_ENV_VAR}=1 ` +
    `and restart the server.`
  );
}

/** Narrow view of the SDK's elicitInput, injected so the gate is unit-testable. */
export type LegacyElicit = (params: {
  message: string;
  requestedSchema: typeof CONFIRM_SCHEMA;
}) => Promise<Pick<ElicitResult, "action" | "content">>;

export interface ConfirmGateInput {
  name: string;
  args: unknown;
  allowModelConfirm: boolean;
  clientSupportsElicitation: boolean;
  /** 2026-07-28 requests use inputRequired; 2025-era requests use elicitInput. */
  modernEra: boolean;
  /** Present only on a retried multi-round-trip call. */
  inputResponses?: Record<string, unknown>;
  state?: string;
  elicitInput?: LegacyElicit;
}

export type ConfirmGateResult =
  | { kind: "allow" }
  | { kind: "deny"; message: string }
  | { kind: "input_required"; result: InputRequiredResult };

/**
 * Called before dispatch for every tool in DESTRUCTIVE_TOOL_NAMES.
 *
 * - opt-in on: the existing plugin-side `confirm: true` contract stays in force.
 * - opt-in off, no elicitation capability: refuse, with the opt-in in the error.
 * - opt-in off, elicitation supported: ask the user; a decline or a cancelled
 *   request is a refusal, never an implied yes.
 */
export async function gateDestructiveCall(input: ConfirmGateInput): Promise<ConfirmGateResult> {
  if (!DESTRUCTIVE.has(input.name) || input.allowModelConfirm) return { kind: "allow" };

  const { name, args } = input;
  if (!input.clientSupportsElicitation) {
    return {
      kind: "deny",
      message: refusal(name, "this client does not support elicitation, so nobody can confirm it interactively."),
    };
  }

  if (input.modernEra) {
    if (input.inputResponses !== undefined) {
      if (!verifyState(input.state, name, args)) {
        return {
          kind: "deny",
          message: refusal(name, "the confirmation response did not match this call (or its state was invalid)."),
        };
      }
      const content = acceptedContent<{ confirm?: unknown }>(input.inputResponses, CONFIRM_KEY);
      if (content?.confirm === true) return { kind: "allow" };
      return { kind: "deny", message: refusal(name, "the confirmation was declined or cancelled.") };
    }

    return {
      kind: "input_required",
      result: inputRequired({
        inputRequests: {
          [CONFIRM_KEY]: inputRequired.elicit({
            message: confirmationMessage(name),
            requestedSchema: CONFIRM_SCHEMA,
          }),
        },
        requestState: mintState(name, args),
      }),
    };
  }

  if (!input.elicitInput) {
    return {
      kind: "deny",
      message: refusal(name, "this client cannot show an elicitation dialog."),
    };
  }

  let response: Pick<ElicitResult, "action" | "content">;
  try {
    response = await input.elicitInput({
      message: confirmationMessage(name),
      requestedSchema: CONFIRM_SCHEMA,
    });
  } catch (error) {
    return {
      kind: "deny",
      message: refusal(name, `elicitation failed (${error instanceof Error ? error.message : String(error)}).`),
    };
  }

  if (response.action === "accept" && response.content?.confirm === true) {
    return { kind: "allow" };
  }
  return {
    kind: "deny",
    message: refusal(
      name,
      response.action === "decline" || response.action === "cancel"
        ? "the confirmation was declined or cancelled."
        : "the confirmation was not granted.",
    ),
  };
}
