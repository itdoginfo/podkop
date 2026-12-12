import { NetShift } from '../netshift/types';

export function formatServerCheckError(errorCode?: string): string {
  switch (errorCode) {
    case 'unknown_section':
      return _('Unknown section');
    case 'not_proxy_section':
    case 'connection_type':
      return _('Not a proxy section');
    case 'panic_mode':
      return _('NetShift is in panic mode');
    case 'service_stopped':
      return _('The service is not running');
    case 'no_config':
      return _('No generated sing-box configuration');
    case 'no_server_outbound':
      return _('No server outbound found for this section');
    case 'no_result':
      return _('The check returned no result');
    case 'trial_error':
      return _('The live cure trial failed to run');
    default:
      return _('The test could not be run');
  }
}

export function formatServerCheckVerdict(
  entry: Pick<NetShift.ServersCheckReportEntry, 'verdict' | 'delay_ms'>,
): string {
  switch (entry.verdict) {
    case 'works':
      return _('works (%s ms)').format(entry.delay_ms ?? 0);
    case 'dpi_block':
      return _(
        'blocked by the provider: TCP connects, the traffic does not get through',
      );
    case 'no_answer':
      return _('no answer: the server does not accept TCP connections');
    case 'timeout':
      return _('the check did not finish in time');
    default:
      return entry.verdict ?? '';
  }
}

export function formatServerCheckSuggestion(suggestionCode?: string): string {
  switch (suggestionCode) {
    case 'trial_helped_record_fragment':
      return _(
        'Live trial confirmed: enable "Cure: rewrite the TLS greeting into small records".',
      );
    case 'trial_helped_fragment':
      return _(
        'Live trial confirmed: enable "Cure: split the TLS greeting into TCP segments".',
      );
    case 'trial_failed':
      return _(
        'Neither ClientHello split nor record fragmentation helped in the live trial.',
      );
    case 'trial_failed_try_spoof':
      return _(
        'ClientHello split and record fragmentation did not help in the live trial; try "Cure: mask with a whitelisted SNI" (sing-box 1.14+).',
      );
    case 'trial_error':
      return _(
        'The live cure trial could not run; try enabling ClientHello cures manually.',
      );
    case 'both_cures_on_try_spoof':
      return _(
        'Both ClientHello split and record fragmentation are already enabled; try "Cure: mask with a whitelisted SNI" (sing-box 1.14+).',
      );
    case 'no_tls_check_server':
      return _(
        'This outbound does not use TLS (or uses QUIC), so ClientHello cures do not apply.',
      );
    case 'try_record_fragment':
      return _(
        'Try enabling "Cure: rewrite the TLS greeting into small records".',
      );
    case 'try_fragment':
      return _(
        'Try enabling "Cure: split the TLS greeting into TCP segments".',
      );
    case 'try_cures':
      return _(
        'Try enabling ClientHello cures ("Cure: split the TLS greeting" or "Cure: rewrite the TLS greeting into small records").',
      );
    case 'tcp_unreachable':
      return _(
        'The server did not accept a TCP connection; check the server address, port, and firewall.',
      );
    case 'timeout':
      return _('The section check exceeded its time budget.');
    case 'none':
    default:
      return '';
  }
}

export function formatCureTrialPrefix(
  trial?: NetShift.ServerCheckCureTrial,
): string {
  if (!trial) {
    return '';
  }
  if (trial.tried) {
    return trial.helped ? '✅ ' : '⚠️ ';
  }
  if (trial.error_code === 'trial_error') {
    return '⚠️ ';
  }
  return '';
}

export function formatServerCheckMessage(messageCode?: string): string {
  switch (messageCode) {
    case 'idle':
      return _('No server check has run yet');
    case 'checking':
      return _('Server check started');
    case 'already_running':
      return _('A server check is already running');
    case 'no_sections':
      return _('No proxy sections to check');
    case 'done':
      return _('Server check finished');
    case 'worker_gone':
      return _('The check did not finish (its worker is gone)');
    default:
      return '';
  }
}

export function canWriteNetshift(): boolean {
  return typeof L !== 'undefined' && typeof L.hasViewPermission === 'function'
    ? L.hasViewPermission()
    : true;
}
