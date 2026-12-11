import { describe, it, expect } from '@jest/globals';
import { parseReadOnly } from '../src/read-only.js';
import {
  CONTRACT_TOOL_NAMES,
  parseToolsets,
  TOOLSET_FOR_TOOL,
  toolEnabled,
} from '../src/toolsets.js';
import { listToolsHandler } from '../src/list-tools-handler.js';
import { READ_ONLY_TOOL_NAMES } from '../src/tool-contracts.js';

describe('parseReadOnly', () => {
  it.each([undefined, '', '  ', 'false', '0'])('treats %s as false', (raw) => {
    expect(parseReadOnly(raw)).toBe(false);
  });

  it.each(['true', '1', ' true '])('treats %s as true', (raw) => {
    expect(parseReadOnly(raw)).toBe(true);
  });

  it('fails startup on a typo instead of silently allowing writes', () => {
    expect(() => parseReadOnly('yes')).toThrow(/LIGHTROOM_MCP_READ_ONLY has invalid value/);
    expect(() => parseReadOnly('TRUE')).toThrow(/LIGHTROOM_MCP_READ_ONLY has invalid value/);
  });
});

describe('parseToolsets', () => {
  it('defaults to every toolset, keeping existing installs unchanged', () => {
    expect([...parseToolsets(undefined)].sort()).toEqual(['core', 'develop', 'masks']);
  });

  it.each(['all', ' ALL ', 'core,develop,masks'])('treats %s as every toolset', (raw) => {
    expect([...parseToolsets(raw)].sort()).toEqual(['core', 'develop', 'masks']);
  });

  it('always keeps core, since search and selection are the base surface', () => {
    expect([...parseToolsets('masks')].sort()).toEqual(['core', 'masks']);
    expect([...parseToolsets('core')]).toEqual(['core']);
  });

  it('accepts several toolsets', () => {
    expect([...parseToolsets('develop,masks')].sort()).toEqual(['core', 'develop', 'masks']);
  });

  it('rejects an unknown toolset at startup', () => {
    expect(() => parseToolsets('mask')).toThrow(/unknown toolset "mask"/);
  });
});

describe('toolset classification', () => {
  it('classifies every contract exactly once', () => {
    expect(CONTRACT_TOOL_NAMES).toHaveLength(93);
    expect(TOOLSET_FOR_TOOL.size).toBe(93);
    for (const name of CONTRACT_TOOL_NAMES) {
      expect(TOOLSET_FOR_TOOL.has(name)).toBe(true);
    }
  });

  it('does not classify a tool that does not exist', () => {
    for (const name of TOOLSET_FOR_TOOL.keys()) {
      expect(CONTRACT_TOOL_NAMES).toContain(name);
    }
  });

  it('enables only the requested toolset', () => {
    expect(toolEnabled('search_photos', parseToolsets('core'))).toBe(true);
    expect(toolEnabled('set_develop_settings', parseToolsets('core'))).toBe(false);
    expect(toolEnabled('set_develop_settings', parseToolsets('develop'))).toBe(true);
    expect(toolEnabled('add_ai_mask', parseToolsets('develop'))).toBe(false);
    expect(toolEnabled('add_ai_mask', parseToolsets('masks'))).toBe(true);
  });
});

describe('listToolsHandler visibility', () => {
  it('with no visibility options, keeps the existing 93 tools', () => {
    expect(listToolsHandler().tools).toHaveLength(93);
  });

  it('read-only lists exactly the read-only tools', () => {
    const names = listToolsHandler(undefined, undefined, { readOnly: true }).tools.map((t) => t.name);
    expect(names.sort()).toEqual([...READ_ONLY_TOOL_NAMES].sort());
    expect(names).not.toContain('remove_from_catalog');
  });

  it('toolsets filter the list, with core always present', () => {
    const names = listToolsHandler(undefined, undefined, { toolsets: parseToolsets('masks') }).tools.map((t) => t.name);
    expect(names).toContain('search_photos');
    expect(names).toContain('add_ai_mask');
    expect(names).not.toContain('set_develop_settings');
    expect(names).toHaveLength(66);
  });

  it('read-only and toolsets compose', () => {
    const names = listToolsHandler(undefined, undefined, {
      toolsets: parseToolsets('masks'),
      readOnly: true,
    }).tools.map((t) => t.name);
    expect(names).toContain('list_masks');
    expect(names).toContain('search_photos');
    expect(names).not.toContain('add_ai_mask');
    expect(names).not.toContain('set_develop_settings');
  });

  it('the explicit LIGHTROOM_MCP_TOOLS filter still wins first', () => {
    const names = listToolsHandler('search_photos, add_ai_mask', undefined, {
      toolsets: parseToolsets('core'),
    }).tools.map((t) => t.name);
    expect(names).toEqual(['search_photos']);
  });
});
