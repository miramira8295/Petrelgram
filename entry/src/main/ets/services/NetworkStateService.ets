import { connection } from '@kit.NetworkKit';
import { radio } from '@kit.TelephonyKit';
import { getTdClient, isReady } from '../tdkit/Globals';
import { TdObject, TdRequest } from '../tdkit/TdTypes';
import { KEY_CURRENT_NETWORK_TYPE } from '../store/AppSettings';
import { logW } from '../util/log';
import { applyPreferIpv6 } from './PreferIpv6Option';
import { transferCoordinator } from './TransferCoordinator';
import {
  BearerIds, NET_KIND_CELLULAR, NET_KIND_VPN, NET_KIND_WIFI, bearerKindOf, resolveThroughVpn
} from '../util/netBearer';

let monitor: connection.NetConnection | null = null;
let lastPublished: string = '';
let lastVpnActive: boolean = false;
let refreshSequence: number = 0;
// 网络类型变化的进程内订阅（services/BackgroundCache 据此在 Wi‑Fi / 蜂窝 / 断网之间切换）。
// AppStorage 在 UI 之外订阅不了，所以在发布点直接回调。
const networkListeners: Set<(network: string) => void> = new Set<(network: string) => void>();
const routeListeners: Set<(network: string, vpnActive?: boolean) => void> =
  new Set<(network: string, vpnActive?: boolean) => void>();

export function subscribeNetworkType(listener: (network: string) => void): () => void {
  networkListeners.add(listener);
  return (): void => {
    networkListeners.delete(listener);
  };
}

// 代理自动切换专用路由订阅：除物理承载变化外，Wi-Fi/蜂窝下开/关系统 VPN 也会触发，
// 让已耗尽上一轮的自动切直连立即在新路由上重新评估（issue #240）。
export function subscribeNetworkRoute(
  listener: (network: string, vpnActive?: boolean) => void
): () => void {
  routeListeners.add(listener);
  return (): void => {
    routeListeners.delete(listener);
  };
}

function tdNetworkTypeOf(network: string): TdObject {
  if (network === 'wifi') { return { '@type': 'networkTypeWiFi' }; }
  if (network === 'roaming') { return { '@type': 'networkTypeMobileRoaming' }; }
  if (network === 'mobile') { return { '@type': 'networkTypeMobile' }; }
  if (network === 'none') { return { '@type': 'networkTypeNone' }; }
  return { '@type': 'networkTypeOther' };
}

interface ClassifiedNetwork {
  network: string;
  vpnActive: boolean;
}

function publish(network: string, forceTd: boolean = false, vpnActive: boolean = lastVpnActive): void {
  // 'vpn' = 默认网络是 VPN、且底下的物理承载没找到。留着这个值而不是并进 'other'：
  // 预取策略要区分"未知网络"和"VPN 之下不知是 Wi-Fi 还是蜂窝"（后者放行）。
  const normalized = network === 'wifi' || network === 'mobile' || network === 'roaming' ||
    network === 'none' || network === 'vpn' ? network : 'other';
  const effectiveVpn: boolean = normalized !== 'none' && vpnActive;
  const changed = normalized !== lastPublished;
  const vpnChanged = effectiveVpn !== lastVpnActive;
  lastPublished = normalized;
  lastVpnActive = effectiveVpn;
  AppStorage.setOrCreate(KEY_CURRENT_NETWORK_TYPE, normalized);
  if (changed) {
    networkListeners.forEach((listener: (network: string) => void): void => {
      try {
        listener(normalized);
      } catch (e) {
        logW(`NetworkStateService listener failed: ${e}`);
      }
    });
  }
  if (changed || vpnChanged) {
    transferCoordinator.onNetworkChanged(normalized);
    routeListeners.forEach((listener: (network: string, vpn?: boolean) => void): void => {
      try {
        listener(normalized, effectiveVpn);
      } catch (e) {
        logW(`NetworkStateService route listener failed: ${e}`);
      }
    });
  }
  if ((!changed && !vpnChanged && !forceTd) || !isReady()) { return; }
  const request: TdRequest = { '@type': 'setNetworkType' };
  request['type'] = tdNetworkTypeOf(normalized);
  getTdClient().send(request).catch((caught: Error): void => {
    logW(`NetworkStateService.setNetworkType(${normalized}) failed: ${caught.message}`);
  });
  // 换了网络或开关 VPN 就重判一次 prefer_ipv6：同一台设备在 Wi-Fi 上是双栈、切到某些
  // 蜂窝 APN 就只有 IPv6（issue #133）。自己吞掉所有异常，不影响上面这条。
  applyPreferIpv6().catch((caught: Error): void => {
    logW(`NetworkStateService.applyPreferIpv6 failed: ${caught.message}`);
  });
}

// TDLib can be suspended while the process stays alive. Re-send the last
// confirmed bearer immediately when the Ability returns to foreground, before
// the asynchronous capability probe completes. The probe still follows and
// publishes the actual bearer when Wi-Fi/mobile/VPN has changed.
export function republishNetworkTypeToTd(): void {
  publish(lastPublished !== '' ? lastPublished :
    (AppStorage.get<string>(KEY_CURRENT_NETWORK_TYPE) ?? 'other'), true);
}

async function cellularType(): Promise<string> {
  try {
    const state = await radio.getNetworkState();
    return state.isRoaming ? 'roaming' : 'mobile';
  } catch (caught) {
    logW(`NetworkStateService.getNetworkState failed: ${caught}`);
    return 'mobile';
  }
}

const BEARER_IDS: BearerIds = {
  wifi: connection.NetBearType.BEARER_WIFI as number,
  cellular: connection.NetBearType.BEARER_CELLULAR as number,
  vpn: connection.NetBearType.BEARER_VPN as number
};

function kindOfCapabilities(capabilities: connection.NetCapabilities): string {
  const bearers: number[] = (capabilities.bearerTypes ?? []).map(
    (b: connection.NetBearType): number => b as number);
  return bearerKindOf(bearers, BEARER_IDS);
}

// 默认网络是 VPN 时，在全部可用网络里找物理承载（判定见 util/netBearer）。
// 用户状态栏常年挂着 VPN，原来这里一律 'other'：视频预取 30/30 被拒、TDLib 也
// 一直被告知 networkTypeOther（2026-09-09 真机日志）。
async function physicalKindUnderVpn(): Promise<string> {
  try {
    const handles: connection.NetHandle[] = await connection.getAllNets();
    const kinds: string[] = [];
    for (const handle of handles) {
      if (handle.netId === 0) { continue; }
      try {
        kinds.push(kindOfCapabilities(await connection.getNetCapabilities(handle)));
      } catch (caught) {
        logW(`NetworkStateService.getNetCapabilities(${handle.netId}) failed: ${caught}`);
      }
    }
    return resolveThroughVpn(NET_KIND_VPN, kinds);
  } catch (caught) {
    logW(`NetworkStateService.getAllNets failed: ${caught}`);
    return NET_KIND_VPN;
  }
}

async function classify(capabilities: connection.NetCapabilities): Promise<ClassifiedNetwork> {
  let kind: string = kindOfCapabilities(capabilities);
  const vpnActive: boolean = kind === NET_KIND_VPN;
  if (vpnActive) {
    kind = await physicalKindUnderVpn();
  }
  if (kind === NET_KIND_WIFI) { return { network: 'wifi', vpnActive: vpnActive }; }
  if (kind === NET_KIND_CELLULAR) { return { network: await cellularType(), vpnActive: vpnActive }; }
  return { network: kind, vpnActive: vpnActive }; // 'vpn' | 'other' | 'none'
}

export function refreshNetworkState(forceTd: boolean = false): void {
  const sequence = ++refreshSequence;
  connection.hasDefaultNet().then((available: boolean): Promise<connection.NetHandle | null> => {
    if (!available) { return Promise.resolve(null); }
    return connection.getDefaultNet();
  }).then((handle: connection.NetHandle | null): Promise<connection.NetCapabilities | null> => {
    if (handle === null || handle.netId === 0) { return Promise.resolve(null); }
    return connection.getNetCapabilities(handle);
  }).then((capabilities: connection.NetCapabilities | null): Promise<ClassifiedNetwork> => {
    if (capabilities === null) {
      const none: ClassifiedNetwork = { network: 'none', vpnActive: false };
      return Promise.resolve(none);
    }
    return classify(capabilities);
  }).then((classified: ClassifiedNetwork): void => {
    if (sequence === refreshSequence) { publish(classified.network, forceTd, classified.vpnActive); }
  }).catch((caught: Error): void => {
    if (sequence === refreshSequence) {
      logW(`NetworkStateService.refresh failed: ${caught.message}`);
      publish('other', forceTd, false);
    }
  });
}

export function beginNetworkMonitoring(): void {
  if (monitor !== null) {
    refreshNetworkState(true);
    return;
  }
  AppStorage.setOrCreate(KEY_CURRENT_NETWORK_TYPE, 'other');
  const next = connection.createNetConnection();
  monitor = next;
  next.on('netAvailable', (): void => refreshNetworkState());
  next.on('netCapabilitiesChange', (info: connection.NetCapabilityInfo): void => {
    const sequence = ++refreshSequence;
    classify(info.netCap).then((classified: ClassifiedNetwork): void => {
      if (sequence === refreshSequence) { publish(classified.network, false, classified.vpnActive); }
    });
  });
  next.on('netLost', (): void => refreshNetworkState());
  next.on('netUnavailable', (): void => {
    refreshSequence++;
    publish('none', false, false);
  });
  next.register((error): void => {
    if (error !== undefined && error !== null && error.code !== 0) {
      logW(`NetworkStateService.register failed: ${error.message}`);
    }
    refreshNetworkState(true);
  });
}
