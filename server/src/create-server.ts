import { Server } from "@modelcontextprotocol/server";
import type { Dispatcher } from "./dispatcher.js";
import { createCallToolHandler, type ToolResponse } from "./tool-handler.js";
import { listToolsHandler, TOOL_FILTER_ENV_VAR } from "./list-tools-handler.js";
import { parseReadOnly, READ_ONLY_ENV_VAR } from "./read-only.js";
import { parseToolsets, TOOLSETS_ENV_VAR, toolEnabled } from "./toolsets.js";
import {
  ALLOW_MODEL_CONFIRM_ENV_VAR,
  gateDestructiveCall,
  parseAllowModelConfirm,
} from "./confirmation.js";
import { DESTRUCTIVE_TOOL_NAMES, TOOL_CONTRACTS } from "./tool-contracts.js";
import { VERSION } from "./version.js";

export interface ServerDeps {
  dispatcher: Pick<Dispatcher, "call">;
  isReady: () => boolean;
  notReadyMessage?: () => string;
  settleReadiness?: () => Promise<void>;
  /** Overrides for the environment variables (tests and embedding). */
  toolFilter?: string;
  toolsets?: string;
  readOnly?: string;
  allowModelConfirm?: string;
}

function reject(message: string): ToolResponse {
  return { content: [{ type: "text", text: message }], isError: true };
}

export function createMcpServer(deps: ServerDeps): Server {
  const server = new Server(
    { name: "lightroom-mcp-server", version: VERSION },
    { capabilities: { tools: {} } },
  );

  const readOnly = parseReadOnly(deps.readOnly ?? process.env[READ_ONLY_ENV_VAR]);
  const toolsets = parseToolsets(deps.toolsets ?? process.env[TOOLSETS_ENV_VAR]);
  const allowModelConfirm = parseAllowModelConfirm(
    deps.allowModelConfirm ?? process.env[ALLOW_MODEL_CONFIRM_ENV_VAR],
  );
  const toolFilter = deps.toolFilter ?? process.env[TOOL_FILTER_ENV_VAR];

  const listed = listToolsHandler(toolFilter, (m) => console.error(m), { toolsets, readOnly });
  const published = new Set(listed.tools.map((tool) => tool.name));
  const known = new Set(TOOL_CONTRACTS.map((tool) => tool.name));
  const destructive = new Set<string>(DESTRUCTIVE_TOOL_NAMES);

  // v2 registers handlers by method string instead of a request schema.
  // The literal keeps request.params typed through RequestTypeMap.
  server.setRequestHandler("tools/list", async () => listed);

  const callTool = createCallToolHandler(deps);
  server.setRequestHandler("tools/call", async (request, ctx) => {
    const { name, arguments: args } = request.params;

    if (!known.has(name)) return reject(`Unknown tool "${name}".`);

    if (!published.has(name)) {
      if (readOnly && !toolEnabled(name, toolsets)) {
        return reject(
          `Tool "${name}" is unavailable with LIGHTROOM_MCP_READ_ONLY enabled: ` +
            `only read tools from the enabled toolsets can be called. ` +
            `Restart the server with read-only disabled to use it.`,
        );
      }
      if (readOnly) {
        return reject(
          `Tool "${name}" writes to the catalog and is unavailable with ` +
            `LIGHTROOM_MCP_READ_ONLY enabled. Restart the server with read-only disabled to use it.`,
        );
      }
      return reject(
        `Tool "${name}" is disabled. Enable its toolset in LIGHTROOM_MCP_TOOLSETS ` +
          `(core, develop, masks) and restart the server.`,
      );
    }

    if (destructive.has(name)) {
      const gate = await gateDestructiveCall({
        name,
        args: args ?? {},
        allowModelConfirm,
        clientSupportsElicitation: server.getClientCapabilities()?.elicitation !== undefined,
        // The 2026-07-28 envelope is per-request; 2025-era requests have none.
        modernEra: ctx.mcpReq.envelope !== undefined,
        inputResponses: ctx.mcpReq.inputResponses,
        state: ctx.mcpReq.requestState<string>(),
        elicitInput: ctx.mcpReq.elicitInput,
      });
      if (gate.kind === "deny") return reject(gate.message);
      if (gate.kind === "input_required") return gate.result;
    }

    return callTool(name, args ?? {});
  });

  return server;
}
