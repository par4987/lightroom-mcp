import { describe, it, expect, jest } from '@jest/globals';
import {
  ALLOW_MODEL_CONFIRM_ENV_VAR,
  gateDestructiveCall,
  parseAllowModelConfirm,
  type ConfirmGateInput,
  type LegacyElicit,
} from '../src/confirmation.js';

const DESTRUCTIVE = 'remove_from_catalog';
const ARGS = { photo_ids: [15897], confirm: true };

function base(overrides: Partial<ConfirmGateInput> = {}): ConfirmGateInput {
  return {
    name: DESTRUCTIVE,
    args: ARGS,
    allowModelConfirm: false,
    clientSupportsElicitation: false,
    modernEra: false,
    ...overrides,
  };
}

describe('parseAllowModelConfirm', () => {
  it.each([undefined, '', '0', 'false', '  '])('treats %s as false', (raw) => {
    expect(parseAllowModelConfirm(raw)).toBe(false);
  });

  it.each(['1', 'true', ' true '])('treats %s as true', (raw) => {
    expect(parseAllowModelConfirm(raw)).toBe(true);
  });

  it('rejects a typo at startup', () => {
    expect(() => parseAllowModelConfirm('yes')).toThrow(
      new RegExp(`${ALLOW_MODEL_CONFIRM_ENV_VAR} has invalid value`),
    );
  });
});

describe('gateDestructiveCall — default policy', () => {
  it('never gates a non-destructive tool', async () => {
    const elicit = jest.fn(async () => ({ action: 'accept' as const }));
    const result = await gateDestructiveCall(
      base({ name: 'set_develop_settings', elicitInput: elicit }),
    );
    expect(result.kind).toBe('allow');
    expect(elicit).not.toHaveBeenCalled();
  });

  it('refuses without elicitation and names the opt-in in the error', async () => {
    const result = await gateDestructiveCall(base());
    expect(result.kind).toBe('deny');
    if (result.kind === 'deny') {
      expect(result.message).toContain('does not support elicitation');
      expect(result.message).toContain('LIGHTROOM_MCP_ALLOW_MODEL_CONFIRM=1');
      expect(result.message).toContain('No catalog changes were made');
    }
  });

  it('the opt-in is enough — the plugin still checks confirm=true', async () => {
    const result = await gateDestructiveCall(base({ allowModelConfirm: true }));
    expect(result.kind).toBe('allow');
  });
});

describe('gateDestructiveCall — 2025-era elicitInput', () => {
  const accept: LegacyElicit = async () => ({ action: 'accept', content: { confirm: true } });

  it('allows only an explicit accept with confirm=true', async () => {
    const result = await gateDestructiveCall(
      base({ clientSupportsElicitation: true, elicitInput: accept }),
    );
    expect(result.kind).toBe('allow');
  });

  it.each(['decline', 'cancel'] as const)('refuses on %s', async (action) => {
    const result = await gateDestructiveCall(
      base({
        clientSupportsElicitation: true,
        elicitInput: async () => ({ action, content: { confirm: true } }),
      }),
    );
    expect(result.kind).toBe('deny');
    if (result.kind === 'deny') expect(result.message).toContain('declined or cancelled');
  });

  it('refuses an accept without confirm=true', async () => {
    const result = await gateDestructiveCall(
      base({
        clientSupportsElicitation: true,
        elicitInput: async () => ({ action: 'accept', content: { confirm: false } }),
      }),
    );
    expect(result.kind).toBe('deny');
  });

  it('refuses when elicitation itself fails', async () => {
    const result = await gateDestructiveCall(
      base({
        clientSupportsElicitation: true,
        elicitInput: async () => { throw new Error('no UI'); },
      }),
    );
    expect(result.kind).toBe('deny');
    if (result.kind === 'deny') expect(result.message).toContain('elicitation failed (no UI)');
  });
});

describe('gateDestructiveCall — 2026-era multi-round-trip', () => {
  it('asks for input with HMAC-bound state, then allows a matching approval', async () => {
    const first = await gateDestructiveCall(base({ clientSupportsElicitation: true, modernEra: true }));
    expect(first.kind).toBe('input_required');
    if (first.kind !== 'input_required') return;

    expect(first.result.resultType).toBe('input_required');
    expect(first.result.requestState).toBeTruthy();
    expect(Object.keys(first.result.inputRequests ?? {})).toEqual(['confirm']);

    const second = await gateDestructiveCall(base({
      clientSupportsElicitation: true,
      modernEra: true,
      state: first.result.requestState,
      inputResponses: { confirm: { action: 'accept', content: { confirm: true } } },
    }));
    expect(second.kind).toBe('allow');
  });

  it('refuses a response with a state minted for different arguments', async () => {
    const first = await gateDestructiveCall(base({ clientSupportsElicitation: true, modernEra: true }));
    if (first.kind !== 'input_required') throw new Error('expected input_required');

    const replay = await gateDestructiveCall(base({
      clientSupportsElicitation: true,
      modernEra: true,
      args: { photo_ids: [999], confirm: true },
      state: first.result.requestState,
      inputResponses: { confirm: { action: 'accept', content: { confirm: true } } },
    }));
    expect(replay.kind).toBe('deny');
    if (replay.kind === 'deny') expect(replay.message).toContain('did not match this call');
  });

  it('refuses a tampered state', async () => {
    const result = await gateDestructiveCall(base({
      clientSupportsElicitation: true,
      modernEra: true,
      state: 'bm90LWEtc3RhdGU.bad-signature',
      inputResponses: { confirm: { action: 'accept', content: { confirm: true } } },
    }));
    expect(result.kind).toBe('deny');
  });

  it('refuses a declined response even with valid state', async () => {
    const first = await gateDestructiveCall(base({ clientSupportsElicitation: true, modernEra: true }));
    if (first.kind !== 'input_required') throw new Error('expected input_required');

    const result = await gateDestructiveCall(base({
      clientSupportsElicitation: true,
      modernEra: true,
      state: first.result.requestState,
      inputResponses: { confirm: { action: 'decline' } },
    }));
    expect(result.kind).toBe('deny');
    if (result.kind === 'deny') expect(result.message).toContain('declined or cancelled');
  });

  it('re-asks when a retried call carries no input response', async () => {
    const result = await gateDestructiveCall(base({
      clientSupportsElicitation: true,
      modernEra: true,
      state: 'x.y',
      inputResponses: {},
    }));
    expect(result.kind).toBe('deny');
    if (result.kind === 'deny') expect(result.message).toContain('did not match this call');
  });
});
