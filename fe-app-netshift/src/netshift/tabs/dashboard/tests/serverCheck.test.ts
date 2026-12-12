import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

vi.hoisted(() => {
  if (typeof globalThis.MutationObserver === 'undefined') {
    globalThis.MutationObserver = class {
      observe() {}
      disconnect() {}
    } as unknown as typeof MutationObserver;
  }
  if (typeof globalThis.document === 'undefined') {
    globalThis.document = {
      body: {},
      getElementById: () => null,
      querySelector: () => null,
      querySelectorAll: () => [],
    } as unknown as Document;
  }
});

import { renderServerCheck } from '../partials/renderServerCheck';
import {
  loadServerCheckState,
  onPageUnmount,
  pollServerCheckReport,
  serverCheckSectionNames,
} from '../initController';
import { store } from '../../../services';
import { NetShiftShellMethods } from '../../../methods';
import { NetShift } from '../../../types';

interface MockEl {
  tag: string;
  attrs: Record<string, unknown> | null;
  children: unknown;
}

function collectText(node: unknown): string {
  if (typeof node === 'string') {
    return node;
  }
  if (Array.isArray(node)) {
    return node.map(collectText).join(' ');
  }
  if (node && typeof node === 'object' && 'children' in node) {
    return collectText((node as MockEl).children);
  }
  if (node && typeof node === 'object') {
    return String(node);
  }
  return '';
}

describe('renderServerCheck', () => {
  beforeEach(() => {
    vi.stubGlobal(
      'E',
      (
        tag: string,
        attrs: Record<string, unknown> | null = null,
        children: unknown = [],
      ): MockEl => ({ tag, attrs, children }),
    );
    vi.stubGlobal('_', (key: string) => ({
      toString: () => key,
      format: (...args: unknown[]) => {
        let out = key;
        for (const arg of args) {
          out = out.replace('%s', String(arg));
        }
        return out;
      },
    }));
  });

  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it('survives missing or non-array report.results without throwing', () => {
    const el = renderServerCheck({
      visible: true,
      starting: false,
      running: false,
      disabled: false,
      report: {
        running: false,
        total: 0,
        done: 0,
        message_code: 'idle',
      } as unknown as NetShift.ServersCheckReport,
      sectionNames: { main: 'main' },
      onStart: vi.fn(),
    });

    expect(collectText(el)).toContain('No server check has run yet');
  });

  it('renders localized codes, cure_trial indicator, and updated_at', () => {
    const el = renderServerCheck({
      visible: true,
      starting: false,
      running: false,
      disabled: false,
      report: {
        running: false,
        total: 1,
        done: 1,
        updated_at: 1790000000,
        results: [
          {
            section: 'main',
            verdict: 'dpi_block',
            suggestion_code: 'trial_helped_record_fragment',
            cure_trial: {
              tried: true,
              helped: true,
              cure: 'record_fragment',
            },
          },
        ],
      },
      sectionNames: { main: 'Main Proxy' },
      onStart: vi.fn(),
    });

    const text = collectText(el);
    expect(text).toContain('Main Proxy');
    expect(text).toContain('blocked by the provider');
    expect(text).toContain('✅ Live trial confirmed');
    expect(text).toContain('Updated:');
  });
});

describe('serverCheckSectionNames', () => {
  afterEach(() => {
    onPageUnmount();
  });

  it('includes only proxy sections and excludes VPN sections', () => {
    store.set({
      sectionsWidget: {
        ...store.get().sectionsWidget,
        data: [
          {
            withTagSelect: false,
            code: 'main-out',
            displayName: 'main',
            sectionName: 'main',
            connectionType: 'proxy',
            outbounds: [],
          },
          {
            withTagSelect: false,
            code: 'wg-out',
            displayName: 'wg',
            sectionName: 'wg',
            connectionType: 'vpn',
            outbounds: [],
          },
        ],
      },
    });

    expect(serverCheckSectionNames()).toEqual({ main: 'main' });
  });
});

describe('pollServerCheckReport & loadServerCheckState', () => {
  afterEach(() => {
    onPageUnmount();
    vi.restoreAllMocks();
  });

  it('stops polling when onPageUnmount is called', async () => {
    const reportSpy = vi
      .spyOn(NetShiftShellMethods, 'checkServersReport')
      .mockResolvedValue({
        success: true,
        data: { running: true, total: 1, done: 0, results: [] },
      });

    const pollPromise = pollServerCheckReport(5);
    await new Promise((resolve) => setTimeout(resolve, 15));
    onPageUnmount();
    await pollPromise;

    const callsAtUnmount = reportSpy.mock.calls.length;
    await new Promise((resolve) => setTimeout(resolve, 25));
    expect(reportSpy.mock.calls.length).toBe(callsAtUnmount);
    expect(store.get().serverCheck.polling).toBe(false);
    expect(store.get().serverCheck.report).toBeNull();
  });

  it('tolerates transient poll errors and stops after 3 consecutive failures', async () => {
    const reportSpy = vi
      .spyOn(NetShiftShellMethods, 'checkServersReport')
      .mockResolvedValueOnce({
        success: true,
        data: 'not-json' as unknown as NetShift.ServersCheckReport,
      })
      .mockRejectedValueOnce(new Error('transient'))
      .mockResolvedValueOnce({
        success: true,
        data: { running: true, total: 1, done: 0, results: [] },
      })
      .mockResolvedValue({
        success: false,
        error: 'failed',
      });

    await pollServerCheckReport(1);

    // 2 transient failures -> 1 valid -> 3 consecutive failures = 6 calls total.
    expect(reportSpy).toHaveBeenCalledTimes(6);
    expect(store.get().serverCheck.report?.running).toBe(true);
    expect(store.get().serverCheck.polling).toBe(false);
  });

  it('does not overwrite polled state when polling is active', async () => {
    const newerReport: NetShift.ServersCheckReport = {
      running: true,
      total: 2,
      done: 1,
      results: [{ section: 's1', verdict: 'works', delay_ms: 15 }],
    };

    store.set({
      serverCheck: {
        report: newerReport,
        polling: true,
        starting: false,
      },
    });

    vi.spyOn(NetShiftShellMethods, 'checkServersReport').mockResolvedValue({
      success: true,
      data: { running: true, total: 2, done: 0, results: [] },
    });

    await loadServerCheckState();

    expect(store.get().serverCheck.report).toEqual(newerReport);
  });
});
