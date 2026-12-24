import { power } from '@kit.BasicServicesKit';
import { currentUIContext } from '../util/uiContext';
import {
  HEIGHT_BP_LG, KEY_HEIGHT_BREAKPOINT, KEY_WINDOW_PORTRAIT, KEY_WIDTH_BREAKPOINT,
  WIDTH_BP_SM, isSplitByBreakpoint
} from '../util/layoutBreakpoint';
import { KEY_FORCE_SINGLE_COLUMN, KEY_IN_APP_BANNER_ENABLED } from '../store/AppSettings';
import { KEY_CHAT_VIEWER_COVERS_WINDOW } from '../util/viewerWindowCover';
import { openSheetCount } from '../util/sheetDismissStack';
import { hasActiveMiniAppOverlay, isMiniAppOverlayMinimized } from '../util/miniAppRuntime';
import {
  isVisibleNoticeListScope, isVisibleNoticeScope
} from '../util/notificationPresence';
import { InAppBannerRoute, bannerScopeKey } from '../util/inAppBannerModel';
import { CHAT_TAB_INDEX, KEY_MAIN_TAB } from '../util/chatNav';
import { KEY_LEFT_PANE_VIEW, LEFT_PANE_CHATS } from '../util/leftPaneState';
import { KEY_RAW_SYSTEM_TOP_SAFE_VP } from '../util/systemBarsWindow';
import { isBannerRouteEligibleByService } from '../util/inAppBannerSink';

// 全局前台状态与免打扰仲裁器（服务于应用内横幅与前台/系统通知唯一通道分流）。
// 汇总窗口焦点、亮屏、认证就绪、分栏/单栏/归档/话题列表真实可见性、阅读范围、
// 阻塞浮层、实时资格校验与跨页签一次性返回来源。

export const KEY_APP_WINDOW_FOCUSED: string = 'appWindowFocused';
export const KEY_APP_AUTH_READY: string = 'appAuthReady';

export type BannerQuietReason =
  'call' | 'live' | 'story' | 'share' | 'forward' | 'recording' |
  'createNotice' | 'authOrLock' | 'dialog' | 'routeTransition';

export type BannerRouteEligibilityChecker = (route: InAppBannerRoute) => boolean;

const quietCounts: Map<string, number> = new Map<string, number>();
const hardClearListeners: Set<() => void> = new Set<() => void>();
const reconcileListeners: Set<() => void> = new Set<() => void>();
const routeEligibilityCheckers: Map<string, BannerRouteEligibilityChecker> = new Map<string, BannerRouteEligibilityChecker>();

let activeAccountSlot: string = '';
let measuredCardHeightVp: number = 70;
let pendingReturnTab: number = -1;
let pendingReturnChatId: number = 0;

function notifyHardClear(): void {
  hardClearListeners.forEach((cb: () => void): void => {
    try { cb(); } catch (_e) { /* isolate listener failure */ }
  });
}

export function notifyBannerContextChanged(): void {
  reconcileListeners.forEach((cb: () => void): void => {
    try { cb(); } catch (_e) { /* isolate listener failure */ }
  });
}

export function subscribeBannerHardClear(listener: () => void): () => void {
  hardClearListeners.add(listener);
  return (): void => { hardClearListeners.delete(listener); };
}

export function subscribeBannerReconcile(listener: () => void): () => void {
  reconcileListeners.add(listener);
  return (): void => { reconcileListeners.delete(listener); };
}

export function registerBannerRouteEligibilityChecker(
  slotId: string, checker: BannerRouteEligibilityChecker | null
): void {
  if (checker === null) {
    routeEligibilityCheckers.delete(slotId);
  } else {
    routeEligibilityCheckers.set(slotId, checker);
  }
}

export function triggerBannerHardClear(): void {
  notifyHardClear();
}

export function setBannerActiveAccountSlot(slotId: string): void {
  if (activeAccountSlot === slotId) { return; }
  activeAccountSlot = slotId;
  clearPendingBannerReturnTab();
  notifyHardClear();
}

export function currentBannerActiveAccountSlot(): string {
  return activeAccountSlot;
}

export function setAppWindowFocused(focused: boolean): void {
  const prev: boolean = AppStorage.get<boolean>(KEY_APP_WINDOW_FOCUSED) ?? true;
  if (prev !== focused) {
    AppStorage.setOrCreate<boolean>(KEY_APP_WINDOW_FOCUSED, focused);
  }
  if (!focused) {
    notifyHardClear();
  }
}

export function isAppWindowFocused(): boolean {
  return AppStorage.get<boolean>(KEY_APP_WINDOW_FOCUSED) ?? true;
}

export function setAppAuthReady(ready: boolean): void {
  const prev: boolean = AppStorage.get<boolean>(KEY_APP_AUTH_READY) ?? false;
  if (prev !== ready) {
    AppStorage.setOrCreate<boolean>(KEY_APP_AUTH_READY, ready);
  }
  if (!ready) {
    notifyHardClear();
  }
}

export function isAppAuthReady(): boolean {
  return AppStorage.get<boolean>(KEY_APP_AUTH_READY) ?? false;
}

export function setBannerMeasuredHeightVp(heightVp: number): void {
  if (heightVp > 0 && Number.isFinite(heightVp)) {
    const prev: number = measuredCardHeightVp;
    measuredCardHeightVp = heightVp;
    if (Math.abs(heightVp - prev) >= 4) {
      notifyBannerContextChanged();
    }
  }
}

export function bannerMeasuredHeightVp(): number {
  return measuredCardHeightVp;
}

export function setPendingBannerReturnTab(tabIndex: number, chatId: number): void {
  if (tabIndex !== CHAT_TAB_INDEX && chatId !== 0) {
    pendingReturnTab = tabIndex;
    pendingReturnChatId = chatId;
  } else {
    clearPendingBannerReturnTab();
  }
}

export function consumePendingBannerReturnTab(chatId: number): number {
  if (pendingReturnTab !== -1 && (pendingReturnChatId === 0 || pendingReturnChatId === chatId)) {
    const tab: number = pendingReturnTab;
    clearPendingBannerReturnTab();
    return tab;
  }
  return -1;
}

export function clearPendingBannerReturnTab(): void {
  pendingReturnTab = -1;
  pendingReturnChatId = 0;
}

export function acquireBannerQuietReason(reason: BannerQuietReason): () => void {
  const prev: number = quietCounts.get(reason) ?? 0;
  quietCounts.set(reason, prev + 1);
  if (reason !== 'routeTransition') {
    notifyHardClear();
  } else {
    notifyBannerContextChanged();
  }
  let released: boolean = false;
  return (): void => {
    if (released) { return; }
    released = true;
    const cur: number = quietCounts.get(reason) ?? 0;
    if (cur <= 1) {
      quietCounts.delete(reason);
    } else {
      quietCounts.set(reason, cur - 1);
    }
  };
}

export function hasBannerQuietReason(reason?: BannerQuietReason): boolean {
  if (reason !== undefined) {
    return (quietCounts.get(reason) ?? 0) > 0;
  }
  return quietCounts.size > 0;
}

export function hasBlockingQuietReason(): boolean {
  let hasNonTransition: boolean = false;
  quietCounts.forEach((count: number, key: string): void => {
    if (count > 0 && key !== 'routeTransition') {
      hasNonTransition = true;
    }
  });
  if (hasNonTransition) { return true; }
  if (AppStorage.get<boolean>(KEY_CHAT_VIEWER_COVERS_WINDOW) === true) { return true; }
  if (hasActiveMiniAppOverlay() && !isMiniAppOverlayMinimized()) { return true; }
  if (openSheetCount() > 0) { return true; }
  return false;
}

export function isInAppBannerEnabled(): boolean {
  return AppStorage.get<boolean>(KEY_IN_APP_BANNER_ENABLED) ?? true;
}

export function isScreenLitSafe(): boolean {
  try {
    return power.isActive();
  } catch (_e) {
    return true;
  }
}

// 当前是否处于可交互的前台会话（用于区分前台应用内通道 vs 后台系统通知通道）。
export function isInteractiveForegroundNow(
  slotId: string,
  foregroundFn: () => boolean,
  screenActiveFn: () => boolean = isScreenLitSafe
): boolean {
  if (!foregroundFn()) {
    return false;
  }
  if (!isAppWindowFocused()) {
    return false;
  }
  let screenActive: boolean = true;
  try {
    screenActive = screenActiveFn();
  } catch (_e) {
    screenActive = true;
  }
  if (!screenActive) {
    return false;
  }
  if (activeAccountSlot !== '' && slotId !== activeAccountSlot) {
    return false;
  }
  return true;
}

// 亮屏、应用在前台、但仅窗口失焦（例如系统控制中心、通知中心下拉或系统弹窗覆盖）：
// 对齐第二版规则：此时既不弹应用内横幅，也不发本地系统通知（仅更新未读）。
export function isForegroundUnfocusedNow(
  slotId: string,
  foregroundFn: () => boolean,
  screenActiveFn: () => boolean = isScreenLitSafe
): boolean {
  if (!foregroundFn()) {
    return false;
  }
  if (isAppWindowFocused()) {
    return false;
  }
  let screenActive: boolean = true;
  try {
    screenActive = screenActiveFn();
  } catch (_e) {
    screenActive = true;
  }
  if (!screenActive) {
    return false;
  }
  if (activeAccountSlot !== '' && slotId !== activeAccountSlot) {
    return false;
  }
  return true;
}

function isStandaloneRouterPageActive(): boolean {
  try {
    const ui = currentUIContext();
    if (ui === null) { return false; }
    const len: number = Number(ui.getRouter().getLength());
    return Number.isFinite(len) && len > 1;
  } catch (_e) {
    return false;
  }
}

// 判断会话列表当前是否真实可见（对齐 UED §04 与 Split.png）：
//   - 独立 router 整页盖在 Index 上时，主列表不可见 → 返回 false；
//   - 平板分栏模式下，左侧视图为会话列表（LEFT_PANE_CHATS）→ 列表可见 → 返回 true；
//   - 单栏模式下，位于消息页签且 chatNavBarVisible=true（未进入具体会话/子页）→ 列表可见 → 返回 true。
export function isChatListVisiblyShown(standaloneRouterOnTop?: boolean): boolean {
  const onRouter: boolean = standaloneRouterOnTop !== undefined
    ? standaloneRouterOnTop : isStandaloneRouterPageActive();
  if (onRouter) {
    return false;
  }
  const split: boolean = isSplitByBreakpoint(
    AppStorage.get<number>(KEY_WIDTH_BREAKPOINT) ?? WIDTH_BP_SM,
    AppStorage.get<number>(KEY_HEIGHT_BREAKPOINT) ?? HEIGHT_BP_LG,
    AppStorage.get<boolean>(KEY_FORCE_SINGLE_COLUMN) ?? false,
    AppStorage.get<boolean>(KEY_WINDOW_PORTRAIT) ?? true
  );
  if (split) {
    const leftPane: string = AppStorage.get<string>(KEY_LEFT_PANE_VIEW) ?? LEFT_PANE_CHATS;
    return leftPane === LEFT_PANE_CHATS;
  }
  const tab: number = AppStorage.get<number>(KEY_MAIN_TAB) ?? CHAT_TAB_INDEX;
  const navBarVisible: boolean = AppStorage.get<boolean>('chatNavBarVisible') ?? false;
  return tab === CHAT_TAB_INDEX && navBarVisible;
}

export function effectiveBannerTopSafeVp(): number {
  const raw: number | undefined = AppStorage.get<number>(KEY_RAW_SYSTEM_TOP_SAFE_VP);
  if (raw !== undefined && Number.isFinite(raw)) {
    return Math.max(0, raw);
  }
  return Math.max(0, AppStorage.get<number>('topSafeHeight') ?? 0);
}

// 综合判断某条消息在前台是否允许显示应用内横幅。
export function canDisplayInAppBannerForRoute(
  route: InAppBannerRoute,
  standaloneRouterOnTop?: boolean
): boolean {
  if (!isInAppBannerEnabled()) {
    return false;
  }
  if (!isAppAuthReady() || !isAppWindowFocused()) {
    return false;
  }
  if (activeAccountSlot !== '' && route.slotId !== activeAccountSlot) {
    return false;
  }
  // 任何免打扰阻塞源（来电/通话/直播/故事/分享/转发/录音/创建提示/登录锁屏/弹窗/转场）
  if (quietCounts.size > 0) {
    return false;
  }
  // 全屏媒体查看器、展开态小程序、任意 bindSheet 面板
  if (AppStorage.get<boolean>(KEY_CHAT_VIEWER_COVERS_WINDOW) === true) {
    return false;
  }
  if (hasActiveMiniAppOverlay() && !isMiniAppOverlayMinimized()) {
    return false;
  }
  if (openSheetCount() > 0) {
    return false;
  }
  // 会话列表本身可见 → 仅列表刷新与角标更新，不弹横幅
  if (isChatListVisiblyShown(standaloneRouterOnTop)) {
    return false;
  }
  // 当前打开的聊天/话题/讨论串/频道私信已直接覆盖该消息
  const scopeKey: string = bannerScopeKey(route);
  if (isVisibleNoticeScope(route.slotId, route.chatId, scopeKey)) {
    return false;
  }
  const rawThread: number = route.rawThreadRootId ?? 0;
  if (rawThread > 0 && isVisibleNoticeScope(route.slotId, route.chatId, `thread:${rawThread}`)) {
    return false;
  }
  // 归档列表、频道私信收件箱、论坛话题列表在最上层时抑制其承接来源
  if (isVisibleNoticeListScope(route.slotId, route.chatId, scopeKey)) {
    return false;
  }
  // 实时复核本机分类开关与有效静音状态（覆盖 350ms 候选间隔期及在场期间改设置）
  const checker = routeEligibilityCheckers.get(route.slotId);
  if (checker !== undefined && !checker(route)) {
    return false;
  }
  if (!isBannerRouteEligibleByService(route)) {
    return false;
  }
  // 横屏或极小窗口高度保护：实测卡片高 + 8vp 间距若超过可用内容高度的 1/3，自动让路
  const screenH: number = AppStorage.get<number>('screenHeightVp') ?? 800;
  const topSafe: number = effectiveBannerTopSafeVp();
  const bottomSafe: number = AppStorage.get<number>('bottomSafeHeight') ?? 0;
  const keyboardH: number = AppStorage.get<number>('keyboardHeightVp') ?? 0;
  const availH: number = screenH - topSafe - bottomSafe - keyboardH;
  const cardSpan: number = Math.max(70, measuredCardHeightVp) + 8;
  if (availH > 0 && cardSpan > availH / 3) {
    return false;
  }
  return true;
}

export function resetBannerContextForTest(): void {
  quietCounts.clear();
  routeEligibilityCheckers.clear();
  activeAccountSlot = '';
  measuredCardHeightVp = 70;
  clearPendingBannerReturnTab();
}
