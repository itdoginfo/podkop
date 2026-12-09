import { beforeEach, describe, expect, it, vi } from 'vitest';
import { getDashboardSections } from '../getDashboardSections';
import { getConfigSections } from '../getConfigSections';
import { PodkopShellMethods } from '../../shell';

vi.mock('../getConfigSections', () => ({ getConfigSections: vi.fn() }));
// the helpers index pulls in the DOM services: only the two helpers used here
vi.mock('../../../../helpers', async () => ({
  getProxyUrlName: (await import('../../../../helpers/getProxyUrlName'))
    .getProxyUrlName,
  splitProxyString: (await import('../../../../helpers/splitProxyString'))
    .splitProxyString,
}));
vi.mock('../../shell', () => ({
  PodkopShellMethods: {
    getClashApiProxies: vi.fn(),
    getSubscriptionInfo: vi.fn(),
  },
}));

const proxy = (name, extra = {}) => ({ name, history: [], ...extra });

function mockUrlTest(section, all) {
  getConfigSections.mockResolvedValue([section]);
  PodkopShellMethods.getClashApiProxies.mockResolvedValue({
    success: true,
    data: {
      proxies: {
        'main-out': proxy('main-out', { now: 'main-urltest-out' }),
        'main-urltest-out': proxy('main-urltest-out', { all }),
        ...Object.fromEntries(all.map((tag) => [tag, proxy(tag)])),
      },
    },
  });
}

async function tileNames() {
  const result = await getDashboardSections();
  return result.data[0].outbounds.map((outbound) => outbound.displayName);
}

describe('getDashboardSections, urltest section', () => {
  beforeEach(() => vi.clearAllMocks());

  it('names the proxy links, then the fallback links, in the group order', async () => {
    mockUrlTest(
      {
        '.name': 'main',
        connection_type: 'proxy',
        proxy_config_type: 'urltest',
        urltest_proxy_links: [
          'socks5://10.0.0.1:1080#A',
          'socks5://10.0.0.2:1080#B',
        ],
        urltest_fallback_links: ['socks5://10.0.0.3:1080#Fallback'],
      },
      ['main-1-out', 'main-2-out', 'main-fallback-1-out'],
    );

    expect(await tileNames()).toEqual(['Fastest', 'A', 'B', 'Fallback']);
  });

  it('names the proxy links when there are no fallback links', async () => {
    mockUrlTest(
      {
        '.name': 'main',
        connection_type: 'proxy',
        proxy_config_type: 'urltest',
        urltest_proxy_links: [
          'socks5://10.0.0.1:1080#A',
          'socks5://10.0.0.2:1080#B',
        ],
      },
      ['main-1-out', 'main-2-out'],
    );

    expect(await tileNames()).toEqual(['Fastest', 'A', 'B']);
  });

  it('falls back to the outbound name for a link without a name', async () => {
    mockUrlTest(
      {
        '.name': 'main',
        connection_type: 'proxy',
        proxy_config_type: 'urltest',
        urltest_proxy_links: ['socks5://10.0.0.1:1080#A'],
        urltest_fallback_links: ['socks5://10.0.0.3:1080'],
      },
      ['main-1-out', 'main-fallback-1-out'],
    );

    expect(await tileNames()).toEqual(['Fastest', 'A', 'main-fallback-1-out']);
  });
});

describe('getDashboardSections, subscription section', () => {
  beforeEach(() => vi.clearAllMocks());

  it('uses friendly node names from subscription metadata in urltest mode', async () => {
    getConfigSections.mockResolvedValue([
      {
        '.name': 'main',
        connection_type: 'proxy',
        proxy_config_type: 'subscription',
        subscription_url: 'https://example.com/sub',
        subscription_mode: 'urltest',
      },
    ]);
    PodkopShellMethods.getSubscriptionInfo.mockResolvedValue({
      success: true,
      data: {
        default_hwid: 'abc123',
        default_user_agent: 'sing-box/1.12.0',
        device_os: 'OpenWrt Linux',
        ver_os: '24.10',
        device_model: 'Router',
        sections: {
          main: {
            updated_at: '2026-01-01 00:00:00',
            format: 'links',
            nodes_count: 2,
            cached: false,
            nodes: {
              'main-1-out': 'Germany #1',
              'main-2-out': 'Finland #2',
            },
          },
        },
      },
    });
    PodkopShellMethods.getClashApiProxies.mockResolvedValue({
      success: true,
      data: {
        proxies: {
          'main-out': proxy('main-out', { now: 'main-urltest-out' }),
          'main-urltest-out': proxy('main-urltest-out', {
            all: ['main-1-out', 'main-2-out'],
          }),
          'main-1-out': proxy('main-1-out'),
          'main-2-out': proxy('main-2-out'),
        },
      },
    });

    expect(await tileNames()).toEqual(['Fastest', 'Germany #1', 'Finland #2']);
  });

  it('falls back to outbound tags in selector mode when subscription metadata is unavailable', async () => {
    getConfigSections.mockResolvedValue([
      {
        '.name': 'sub',
        connection_type: 'proxy',
        proxy_config_type: 'subscription',
        subscription_url: 'https://example.com/sub',
        subscription_mode: 'selector',
      },
    ]);
    PodkopShellMethods.getSubscriptionInfo.mockResolvedValue({
      success: false,
      error: 'failed',
    });
    PodkopShellMethods.getClashApiProxies.mockResolvedValue({
      success: true,
      data: {
        proxies: {
          'sub-out': proxy('sub-out', {
            now: 'sub-1-out',
            all: ['sub-1-out', 'sub-2-out'],
          }),
          'sub-1-out': proxy('sub-1-out'),
          'sub-2-out': proxy('sub-2-out'),
        },
      },
    });

    expect(await tileNames()).toEqual(['sub-1-out', 'sub-2-out']);
  });
});
