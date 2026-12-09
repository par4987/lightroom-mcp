import { Client } from "@modelcontextprotocol/client";
import { StdioClientTransport } from "@modelcontextprotocol/client/stdio";

const name = process.argv[2];
if (!name) {
  console.error("usage: node lr-live-call.mjs <tool> [json-args]");
  process.exit(2);
}
const args = process.argv[3] ? JSON.parse(process.argv[3]) : {};
const transport = new StdioClientTransport({
  command: process.execPath,
  args: ["dist/index.js"],
  cwd: "C:\\Users\\pablo\\mcp-servers\\mcp-lightroom\\pired-lightroom-mcp\\server",
  stderr: "pipe",
  env: {
    ...process.env,
    LIGHTROOM_MCP_REQUEST_PORT: "58763",
    LIGHTROOM_MCP_RESPONSE_PORT: "58764",
    LIGHTROOM_MCP_ALLOW_MODEL_CONFIRM: "1",
  },
});
const client = new Client({ name: "live-validate", version: "1.0.0" });
await client.connect(transport);
try {
  const result = await client.callTool({ name, arguments: args }, { timeout: 240000 });
  console.log(JSON.stringify(result.structuredContent ?? result, null, 2));
} finally {
  await client.close();
}
