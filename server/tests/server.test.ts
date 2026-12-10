import { describe, it, expect, afterEach } from '@jest/globals';
import { Client, InMemoryTransport } from '@modelcontextprotocol/client';
import { createMcpServer } from '../src/create-server.js';
import type { PluginResponse } from '../src/dispatcher.js';

interface ToolResult {
  content: Array<{ type: string; text: string }>;
  isError?: boolean;
}

function asToolResult(r: unknown): ToolResult {
  return r as ToolResult;
}

type CallFn = (action: string, params: unknown) => Promise<PluginResponse>;

interface Pair {
  server: ReturnType<typeof createMcpServer>;
  client: Client;
}

async function connect(opts: {
  ready?: boolean;
  call?: CallFn;
  readOnly?: string;
  toolsets?: string;
  allowModelConfirm?: string;
} = {}): Promise<Pair> {
  const server = createMcpServer({
    isReady: () => opts.ready ?? true,
    dispatcher: {
      call: opts.call ?? (async () => ({ id: 'x', result: null })),
    },
    readOnly: opts.readOnly,
    toolsets: opts.toolsets,
    allowModelConfirm: opts.allowModelConfirm,
  });
  const client = new Client({ name: 'test-client', version: '1.0.0' });
  const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
  await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);
  return { server, client };
}

describe('createMcpServer', () => {
  let pair: Pair | null = null;

  afterEach(async () => {
    if (pair) {
      await pair.client.close();
      await pair.server.close();
      pair = null;
    }
  });

  describe('ListTools', () => {
    it('returns all 83 tools', async () => {
      pair = await connect();
      const { tools } = await pair.client.listTools();
      expect(tools).toHaveLength(83);
    });

    it('includes search_photos and set_develop_settings', async () => {
      pair = await connect();
      const { tools } = await pair.client.listTools();
      const names = tools.map((t) => t.name);
      expect(names).toContain('search_photos');
      expect(names).toContain('set_develop_settings');
    });

    it('each tool has a non-empty description and object inputSchema', async () => {
      pair = await connect();
      const { tools } = await pair.client.listTools();
      for (const tool of tools) {
        expect(tool.description!.length).toBeGreaterThan(0);
        expect(tool.inputSchema.type).toBe('object');
      }
    });
  });

  describe('CallTool — connection gate', () => {
    it('returns isError when plugin sockets not ready', async () => {
      pair = await connect({ ready: false });
      const result = asToolResult(await pair.client.callTool({ name: 'list_collections', arguments: {} }));
      expect(result.isError).toBe(true);
      expect((result.content[0] as { type: "text"; text: string }).text).toMatch(/not connected/i);
    });

    it('does not call dispatcher when not ready', async () => {
      let called = false;
      pair = await connect({
        ready: false,
        call: async () => { called = true; return { id: '1', result: null }; },
      });
      await pair.client.callTool({ name: 'list_collections', arguments: {} });
      expect(called).toBe(false);
    });
  });

  describe('CallTool — happy path', () => {
    it('forwards tool name and args to dispatcher', async () => {
      let captured: { action: string; params: unknown } | null = null;
      pair = await connect({
        call: async (action, params) => {
          captured = { action, params };
          return { id: '1', result: [] };
        },
      });
      await pair.client.callTool({ name: 'search_photos', arguments: { rating: 5 } });
      expect(captured).toEqual({ action: 'search_photos', params: { rating: 5 } });
    });

    it('returns pretty-printed JSON text on success', async () => {
      const data = { count: 2, items: ['a', 'b'] };
      pair = await connect({ call: async () => ({ id: '1', result: data }) });
      const result = asToolResult(await pair.client.callTool({ name: 'get_selected_photos', arguments: {} }));
      expect(result.isError).toBeFalsy();
      expect(JSON.parse((result.content[0] as { type: "text"; text: string }).text)).toEqual(data);
    });

    it('passes undefined args as empty object to dispatcher', async () => {
      let capturedParams: unknown = 'not-set';
      pair = await connect({
        call: async (_action, params) => {
          capturedParams = params;
          return { id: '1', result: null };
        },
      });
      await pair.client.callTool({ name: 'list_develop_presets' });
      expect(capturedParams).toEqual({});
    });
  });

  describe('CallTool — error paths', () => {
    it('returns isError with prefixed message on plugin error response', async () => {
      pair = await connect({ call: async () => ({ id: '1', error: 'No catalog open' }) });
      const result = asToolResult(await pair.client.callTool({ name: 'list_collections', arguments: {} }));
      expect(result.isError).toBe(true);
      expect((result.content[0] as { type: "text"; text: string }).text).toBe('Error: No catalog open');
    });

    it('returns isError when dispatcher throws timeout', async () => {
      pair = await connect({
        call: async () => { throw new Error('Plugin response timeout (30s)'); },
      });
      const result = asToolResult(await pair.client.callTool({ name: 'search_photos', arguments: {} }));
      expect(result.isError).toBe(true);
      expect((result.content[0] as { type: "text"; text: string }).text).toBe('Plugin response timeout (30s)');
    });

    it('returns isError when dispatcher throws socket-dropped error', async () => {
      pair = await connect({
        call: async () => { throw new Error('Failed to send request to plugin (socket dropped)'); },
      });
      const result = asToolResult(await pair.client.callTool({
        name: 'set_rating',
        arguments: { photo_ids: [914], rating: 3 },
      }));
      expect(result.isError).toBe(true);
      expect((result.content[0] as { type: "text"; text: string }).text).toMatch(/socket dropped/);
    });

    it('stringifies non-Error throws', async () => {
      pair = await connect({
        call: async () => { throw 'raw string error'; },
      });
      const result = asToolResult(await pair.client.callTool({ name: 'list_collections', arguments: {} }));
      expect(result.isError).toBe(true);
      expect((result.content[0] as { type: "text"; text: string }).text).toBe('raw string error');
    });
  });

  describe('session policy — read-only', () => {
    it('lists only read tools', async () => {
      pair = await connect({ readOnly: '1' });
      const { tools } = await pair.client.listTools();
      expect(tools.length).toBeGreaterThan(0);
      expect(tools.length).toBeLessThan(83);
      expect(tools.map((t) => t.name)).toContain('search_photos');
      expect(tools.map((t) => t.name)).not.toContain('set_develop_settings');
    });

    it('rejects a write before it reaches the dispatcher', async () => {
      let called = false;
      pair = await connect({
        readOnly: 'true',
        call: async () => { called = true; return { id: '1', result: null }; },
      });
      const result = asToolResult(await pair.client.callTool({
        name: 'set_develop_settings',
        arguments: { photo_id: 914, settings: { Exposure: 0.5 } },
      }));
      expect(result.isError).toBe(true);
      expect((result.content[0] as { type: "text"; text: string }).text).toContain('LIGHTROOM_MCP_READ_ONLY');
      expect(called).toBe(false);
    });

    it('still allows read tools', async () => {
      let called = false;
      pair = await connect({
        readOnly: '1',
        call: async () => { called = true; return { id: '1', result: { ok: true } }; },
      });
      const result = asToolResult(await pair.client.callTool({ name: 'search_photos', arguments: {} }));
      expect(result.isError).toBeFalsy();
      expect(called).toBe(true);
    });

    it('fails startup on an invalid value', () => {
      expect(() => createMcpServer({
        isReady: () => true,
        dispatcher: { call: async () => ({ id: 'x', result: null }) },
        readOnly: 'yes',
      })).toThrow(/LIGHTROOM_MCP_READ_ONLY has invalid value/);
    });
  });

  describe('session policy — toolsets', () => {
    it('lists only the enabled toolsets, with core always present', async () => {
      pair = await connect({ toolsets: 'masks' });
      const names = (await pair.client.listTools()).tools.map((t) => t.name);
      expect(names).toContain('search_photos');
      expect(names).toContain('add_ai_mask');
      expect(names).not.toContain('set_develop_settings');
    });

    it('rejects a disabled tool without dispatching it', async () => {
      let called = false;
      pair = await connect({
        toolsets: 'core',
        call: async () => { called = true; return { id: '1', result: null }; },
      });
      const result = asToolResult(await pair.client.callTool({
        name: 'add_ai_mask',
        arguments: { photo_ids: [914] },
      }));
      expect(result.isError).toBe(true);
      expect((result.content[0] as { type: "text"; text: string }).text).toContain('LIGHTROOM_MCP_TOOLSETS');
      expect(called).toBe(false);
    });

    it('rejects an unknown tool name', async () => {
      pair = await connect();
      const result = asToolResult(await pair.client.callTool({ name: 'not_a_tool', arguments: {} }));
      expect(result.isError).toBe(true);
      expect((result.content[0] as { type: "text"; text: string }).text).toContain('Unknown tool');
    });
  });

  describe('session policy — destructive confirmation', () => {
    it('refuses a destructive call when this client has no elicitation', async () => {
      let called = false;
      pair = await connect({
        call: async () => { called = true; return { id: '1', result: null }; },
      });
      const result = asToolResult(await pair.client.callTool({
        name: 'reset_develop',
        arguments: { photo_id: 914 },
      }));
      expect(result.isError).toBe(true);
      expect((result.content[0] as { type: "text"; text: string }).text).toContain('does not support elicitation');
      expect(called).toBe(false);
    });

    it('the explicit opt-in lets it through', async () => {
      let called = false;
      pair = await connect({
        allowModelConfirm: '1',
        call: async () => { called = true; return { id: '1', result: { removed: true } }; },
      });
      const result = asToolResult(await pair.client.callTool({
        name: 'reset_develop',
        arguments: { photo_id: 914 },
      }));
      expect(result.isError).toBeFalsy();
      expect(called).toBe(true);
    });

    it('asks the user through elicitation when the client declares support', async () => {
      let called = false;
      const server = createMcpServer({
        isReady: () => true,
        dispatcher: { call: async () => { called = true; return { id: '1', result: { ok: true } }; } },
      });
      const client = new Client(
        { name: 'eliciting-client', version: '1.0.0' },
        { capabilities: { elicitation: {} } },
      );
      client.setRequestHandler('elicitation/create', async () => ({
        action: 'accept',
        content: { confirm: true },
      }));
      const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
      await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);

      const result = asToolResult(await client.callTool({
        name: 'reset_develop',
        arguments: { photo_id: 914 },
      }));
      expect(result.isError).toBeFalsy();
      expect(called).toBe(true);
      await client.close();
      await server.close();
    });

    // The 2026-07-28 input_required branch is covered in confirmation.test.ts.
    // This server connects a low-level Server over stdio without server/discover,
    // so a stdio client negotiates the 2025 era and takes the elicitInput branch.
    it('a declined elicitation never reaches the dispatcher', async () => {
      let called = false;
      const server = createMcpServer({
        isReady: () => true,
        dispatcher: { call: async () => { called = true; return { id: '1', result: { ok: true } }; } },
      });
      const client = new Client(
        { name: 'declining-client', version: '1.0.0' },
        { capabilities: { elicitation: {} } },
      );
      client.setRequestHandler('elicitation/create', async () => ({ action: 'decline' }));
      const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
      await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);

      const result = asToolResult(await client.callTool({
        name: 'reset_develop',
        arguments: { photo_id: 914 },
      }));
      expect(result.isError).toBe(true);
      expect((result.content[0] as { type: "text"; text: string }).text).toContain('declined or cancelled');
      expect(called).toBe(false);
      await client.close();
      await server.close();
    });
  });
});
