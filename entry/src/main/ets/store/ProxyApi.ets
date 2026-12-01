import { getTdClient } from '../tdkit/Globals';
import { ensureProxyMigration } from '../services/ProxyMigration';
import { TdError, TdObject, TdRequest } from '../tdkit/TdTypes';
import { stripIpv6Brackets } from '../util/ipFamily';
import { stopWebBridge, syncWebBridgeFromTd } from '../services/WebProxyBridge';
import { normalizeWebProxySecret } from '../util/webProxyConfig';

// 代理直接交给 TDLib：本机中继层已删除，代理配置就是 TDLib 自己的配置。
export const PROXY_SOCKS5: string = 'proxyTypeSocks5';
export const PROXY_MTPROTO: string = 'proxyTypeMtproto';
export const PROXY_HTTP: string = 'proxyTypeHttp';
export const PROXY_WEB: string = 'proxyTypeWeb';

export interface ProxyEntry {
  id: number;
  server: string;
  port: number;
  type: string;
  username: string;
  password: string;
  secret: string;
  path?: string;
  httpOnly: boolean;
  lastUsedDate: number;
  isEnabled: boolean;
}

export function proxyTypeLabel(type: string): string {
  if (type === PROXY_MTPROTO) { return 'MTProto'; }
  if (type === PROXY_HTTP) { return 'HTTP'; }
  if (type === PROXY_WEB) { return 'WEB'; }
  return 'SOCKS5';
}

export function proxyObjectOf(entry: ProxyEntry): TdObject {
  const type: TdObject = { '@type': entry.type };
  if (entry.type === PROXY_MTPROTO) {
    type['secret'] = entry.secret;
  } else if (entry.type === PROXY_WEB) {
    type['path'] = entry.path ?? '';
    type['secret'] = normalizeWebProxySecret(entry.secret);
  } else {
    type['username'] = entry.username;
    type['password'] = entry.password;
    if (entry.type === PROXY_HTTP) {
      type['http_only'] = entry.httpOnly;
    }
  }
  const proxy: TdObject = { '@type': 'proxy' };
  // TDLib 的 proxy.server 要**裸地址**。用户粘 IPv6 时常带方括号（从 URL 抄的
  // `[2001:db8::1]:443`），带着括号会被当主机名去做 DNS 然后解析失败（issue #133）。
  proxy['server'] = stripIpv6Brackets(entry.server);
  proxy['port'] = entry.type === PROXY_WEB ? 443 : entry.port;
  proxy['type'] = type;
  return proxy;
}

export function proxyEntryFromAddedObject(added: TdObject): ProxyEntry {
  const proxy = (added['proxy'] as TdObject | undefined) ?? {} as TdObject;
  const type = (proxy['type'] as TdObject | undefined) ?? {} as TdObject;
  return {
    id: (added['id'] as number | undefined) ?? 0,
    server: (proxy['server'] as string | undefined) ?? '',
    port: (proxy['port'] as number | undefined) ?? 0,
    type: (type['@type'] as string | undefined) ?? PROXY_SOCKS5,
    username: (type['username'] as string | undefined) ?? '',
    password: (type['password'] as string | undefined) ?? '',
    secret: (type['secret'] as string | undefined) ?? '',
    path: (type['path'] as string | undefined) ?? '',
    httpOnly: (type['http_only'] as boolean | undefined) ?? false,
    lastUsedDate: (added['last_used_date'] as number | undefined) ?? 0,
    isEnabled: (added['is_enabled'] as boolean | undefined) ?? false
  };
}

export async function listProxies(): Promise<ProxyEntry[]> {
  // 代理页可能在启动迁移跑完之前就被打开（stage 回调失败会留到下一次重试），
  // 那时读到的还是 127.0.0.1 的旧条目，用户看到会当成自己的配置。
  await ensureProxyMigration(getTdClient());
  const result = await getTdClient().send({ '@type': 'getProxies' } as TdRequest);
  const list = (result['proxies'] as TdObject[] | undefined) ?? [];
  return list.map((added: TdObject): ProxyEntry => proxyEntryFromAddedObject(added));
}

export async function addProxy(entry: ProxyEntry, enable: boolean): Promise<ProxyEntry> {
  const request: TdRequest = { '@type': 'addProxy' };
  request['proxy'] = proxyObjectOf(entry);
  request['enable'] = enable;
  const result = await getTdClient().send(request, 20000);
  return proxyEntryFromAddedObject(result);
}

export async function editProxy(entry: ProxyEntry, enable: boolean): Promise<ProxyEntry> {
  const request: TdRequest = { '@type': 'editProxy' };
  request['proxy_id'] = entry.id;
  request['proxy'] = proxyObjectOf(entry);
  request['enable'] = enable;
  const result = await getTdClient().send(request, 20000);
  return proxyEntryFromAddedObject(result);
}

/**
 * 把当前启用的代理接给小程序/内置浏览器（见 services/WebProxyBridge）。
 * 不 await：TDLib 正忙时 getProxies 可能挂到超时，而 ProxyPage 在 enableProxy
 * 返回前一直占着 actionKey（开关点不动）。Web 侧晚一步生效没有后果。
 */
export function refreshWebBridge(): void {
  syncWebBridgeFromTd(getTdClient());
}

export async function enableProxy(id: number): Promise<void> {
  const request: TdRequest = { '@type': 'enableProxy' };
  request['proxy_id'] = id;
  await getTdClient().send(request, 20000);
  refreshWebBridge();
}

export async function disableProxy(): Promise<void> {
  await getTdClient().send({ '@type': 'disableProxy' } as TdRequest, 20000);
  stopWebBridge();
}

export async function removeProxy(id: number): Promise<void> {
  const request: TdRequest = { '@type': 'removeProxy' };
  request['proxy_id'] = id;
  await getTdClient().send(request, 20000);
}

// Computes Telegram round-trip time through a proxy. In our TDLib 1.8.65 build
// `pingProxy` takes `proxy:proxy` (passing `proxy_id` is ignored as null/direct).
// Pass null to measure the direct connection without a proxy.
export async function pingProxy(entry: ProxyEntry | null): Promise<number> {
  const request: TdRequest = { '@type': 'pingProxy' };
  if (entry !== null) {
    request['proxy'] = proxyObjectOf(entry);
  }
  const result = await getTdClient().send(request, 12000);
  const seconds = (result['seconds'] as number | undefined) ?? -1;
  if (!Number.isFinite(seconds) || seconds < 0) {
    throw new TdError(-1, 'invalid proxy ping result');
  }
  return seconds;
}

// Full handshake through an UNSAVED proxy config (the add/edit form). TDLib's
// testProxy returns Ok, so latency is the measured wall time.
export async function testProxy(entry: ProxyEntry): Promise<number> {
  const request: TdRequest = { '@type': 'testProxy' };
  // 这个 TDLib 构建的 proxy 系列 API 收的是完整 proxy 对象，不是标准 schema
  // 的 server/port/type 平铺字段——平铺形状实测被拒（"Proxy must be
  // non-empty"，请求 JSON 完全符合标准 schema 却过不去），而同文件的
  // addProxy/editProxy 一直用 proxy 对象且工作正常。
  request['proxy'] = proxyObjectOf(entry);
  request['dc_id'] = 2;
  request['timeout'] = 10;
  // 这里**不要**打印 request：proxyObjectOf 里带 username / password，
  // MTProto 还带 secret，一旦 JSON.stringify 进 hilog，任何能连上设备的人
  // 都读得到。当初排查形状问题时加过这行，问题已经定位，日志必须撤掉。
  const startedAt = Date.now();
  // TDLib 的 10 秒预算包含临时 carrier 的准备和后续握手。WEB 请求在应用层
  // 多留一些时间接收 TDLib 的最终结果；这不会延长 TDLib 的测试窗口。
  await getTdClient().send(request, entry.type === PROXY_WEB ? 20000 : 12000);
  return (Date.now() - startedAt) / 1000;
}

export async function getProxyShareLink(id: number): Promise<string> {
  const request: TdRequest = { '@type': 'getProxyLink' };
  request['proxy_id'] = id;
  const result = await getTdClient().send(request);
  return (result['url'] as string | undefined) ?? '';
}

