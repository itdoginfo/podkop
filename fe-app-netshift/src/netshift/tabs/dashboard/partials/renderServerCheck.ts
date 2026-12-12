import {
  formatCureTrialPrefix,
  formatServerCheckError,
  formatServerCheckMessage,
  formatServerCheckSuggestion,
  formatServerCheckVerdict,
  formatSnapshotTime,
} from '../../../../helpers';
import { renderButton } from '../../../../partials';
import { NetShift } from '../../../types';

interface IRenderServerCheckProps {
  // Hidden when the dashboard has no section to check.
  visible: boolean;
  // The start call is in flight.
  starting: boolean;
  // The background job is running its way through the sections.
  running: boolean;
  // One job at a time: the start button is disabled while one runs.
  disabled: boolean;
  report: NetShift.ServersCheckReport | null;
  // UCI section name -> the name the dashboard shows for it.
  sectionNames: Record<string, string>;
  onStart: () => void;
}

function verdictLine(entry: NetShift.ServersCheckReportEntry): string {
  if (entry.error_code) {
    return formatServerCheckError(entry.error_code);
  }

  return formatServerCheckVerdict(entry);
}

function reportRow(
  entry: NetShift.ServersCheckReportEntry,
  sectionNames: Record<string, string>,
) {
  const name = sectionNames[entry.section ?? ''] || entry.section || '';
  const rows = [`${name} — ${verdictLine(entry)}`];

  if (entry.verdict === 'dpi_block') {
    const suggestion = formatServerCheckSuggestion(entry.suggestion_code);

    if (suggestion) {
      const prefix = formatCureTrialPrefix(entry.cure_trial);

      rows.push(`${prefix}${suggestion}`);
    }
  }

  return rows.map((row, i) =>
    E(
      'div',
      {
        class:
          i === 0
            ? 'pdk_dashboard-page__server-check__row'
            : 'pdk_dashboard-page__server-check__hint',
      },
      [row],
    ),
  );
}

// The "check all servers" row above the sections grid: one button that starts
// the background job (netshift check_servers), and its live report — one line
// per proxy section, the sections still waiting marked with an hourglass.
export function renderServerCheck({
  visible,
  starting,
  running,
  disabled,
  report,
  sectionNames,
  onStart,
}: IRenderServerCheckProps) {
  if (!visible) {
    return E('div', {});
  }

  const children = [
    E(
      'div',
      { class: 'pdk_dashboard-page__sections-toolbar__title' },
      _('Servers'),
    ),
    renderButton({
      text: running
        ? _('Checking… %s/%s').format(report?.done ?? 0, report?.total ?? 0)
        : _('Check all servers'),
      loading: starting,
      disabled: disabled || running,
      onClick: onStart,
      classNames: ['dashboard-check-all-servers'],
    }),
  ];

  if (report) {
    const results = Array.isArray(report.results) ? report.results : [];
    const done = new Set(results.map((entry) => entry.section));

    // The sections the job has not reached yet: an hourglass each, in the
    // order the dashboard lists them, so the report fills in top to bottom.
    const pending = running
      ? Object.keys(sectionNames)
          .filter((section) => !done.has(section))
          .map((section) =>
            E(
              'div',
              { class: 'pdk_dashboard-page__server-check__row' },
              `${sectionNames[section]} — ⏳`,
            ),
          )
      : [];

    const message = formatServerCheckMessage(report.message_code);
    const reportNodes: HTMLElement[] =
      results.length + pending.length > 0
        ? [
            ...results.flatMap((entry) => reportRow(entry, sectionNames)),
            ...pending,
          ]
        : message
          ? [
              E(
                'div',
                { class: 'pdk_dashboard-page__server-check__row' },
                message,
              ),
            ]
          : [];

    if (typeof report.updated_at === 'number' && report.updated_at > 0) {
      reportNodes.push(
        E(
          'div',
          { class: 'pdk_dashboard-page__server-check__hint' },
          _('Updated: %s').format(formatSnapshotTime(report.updated_at)),
        ),
      );
    }

    if (reportNodes.length > 0) {
      children.push(
        E(
          'div',
          { class: 'pdk_dashboard-page__server-check__report' },
          reportNodes,
        ),
      );
    }
  }

  return E('div', { class: 'pdk_dashboard-page__sections-toolbar' }, children);
}
