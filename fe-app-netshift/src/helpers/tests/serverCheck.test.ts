import { afterEach, describe, expect, it, vi } from 'vitest';
import {
  canWriteNetshift,
  formatCureTrialPrefix,
  formatServerCheckError,
  formatServerCheckMessage,
  formatServerCheckSuggestion,
  formatServerCheckVerdict,
} from '../serverCheck';

describe('serverCheck formatters', () => {
  it('maps error codes to localized messages', () => {
    expect(formatServerCheckError('unknown_section')).toBe('Unknown section');
    expect(formatServerCheckError('not_proxy_section')).toBe(
      'Not a proxy section',
    );
    expect(formatServerCheckError('connection_type')).toBe(
      'Not a proxy section',
    );
    expect(formatServerCheckError('panic_mode')).toBe(
      'NetShift is in panic mode',
    );
    expect(formatServerCheckError('service_stopped')).toBe(
      'The service is not running',
    );
    expect(formatServerCheckError('no_config')).toBe(
      'No generated sing-box configuration',
    );
    expect(formatServerCheckError('no_server_outbound')).toBe(
      'No server outbound found for this section',
    );
    expect(formatServerCheckError('no_result')).toBe(
      'The check returned no result',
    );
    expect(formatServerCheckError('trial_error')).toBe(
      'The live cure trial failed to run',
    );
    expect(formatServerCheckError('anything_else')).toBe(
      'The test could not be run',
    );
  });

  it('formats verdicts including delay_ms', () => {
    const formatSpy = vi.fn((ms: number) => `works (${ms} ms)`);
    vi.stubGlobal('_', (key: string) =>
      key === 'works (%s ms)' ? { format: formatSpy } : key,
    );

    expect(formatServerCheckVerdict({ verdict: 'works', delay_ms: 42 })).toBe(
      'works (42 ms)',
    );
    expect(formatServerCheckVerdict({ verdict: 'timeout' })).toBe(
      'the check did not finish in time',
    );
  });

  it('maps suggestion codes and cure_trial prefixes', () => {
    expect(formatServerCheckSuggestion('none')).toBe('');
    expect(
      formatServerCheckSuggestion('trial_helped_record_fragment'),
    ).toContain('small records');
    expect(formatServerCheckSuggestion('no_tls_check_server')).toContain(
      'QUIC',
    );
    expect(formatCureTrialPrefix({ tried: true, helped: true })).toBe('✅ ');
    expect(formatCureTrialPrefix({ tried: true, helped: false })).toBe('⚠️ ');
    expect(
      formatCureTrialPrefix({
        tried: false,
        helped: false,
        error_code: 'trial_error',
      }),
    ).toBe('⚠️ ');
    expect(formatCureTrialPrefix({ tried: false, helped: false })).toBe('');
  });

  it('maps message codes', () => {
    expect(formatServerCheckMessage('idle')).toBe(
      'No server check has run yet',
    );
    expect(formatServerCheckMessage('checking')).toBe('Server check started');
    expect(formatServerCheckMessage('already_running')).toBe(
      'A server check is already running',
    );
    expect(formatServerCheckMessage('no_sections')).toBe(
      'No proxy sections to check',
    );
    expect(formatServerCheckMessage('done')).toBe('Server check finished');
    expect(formatServerCheckMessage('worker_gone')).toBe(
      'The check did not finish (its worker is gone)',
    );
    expect(formatServerCheckMessage('unknown')).toBe('');
  });

  it('checks L.hasViewPermission when available', () => {
    expect(canWriteNetshift()).toBe(true);
    vi.stubGlobal('L', { hasViewPermission: () => false });
    expect(canWriteNetshift()).toBe(false);
  });

  afterEach(() => {
    vi.unstubAllGlobals();
  });
});
