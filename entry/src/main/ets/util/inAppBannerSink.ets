import { InAppBannerIncoming, InAppBannerRoute } from './inAppBannerModel';

// 纯零 ArkUI 桥接层：供 NotificationService（也会在 HeadlessSync 后台进程实例化）
// 向 UI 层的 InAppBannerController 投递前台来信、编辑、真撤回、已读水位、隐私变更与资格变化，
// 同时允许单测注入间谍接收器验证前台与系统通知的严格互斥分流。

export type BannerRouteCheckFn = (route: InAppBannerRoute) => boolean;

export interface InAppBannerSink {
  isInteractiveForeground: (slotId: string, foreground: boolean, screenActive: boolean) => boolean;
  isForegroundUnfocused?: (slotId: string, foreground: boolean, screenActive: boolean) => boolean;
  postIncoming: (incoming: InAppBannerIncoming) => void;
  onMessageEdited: (
    slotId: string, chatId: number, messageId: number, nextBody: string,
    isProtected?: boolean, mediaKindLabel?: string
  ) => void;
  onMessagesDeleted: (slotId: string, chatId: number, messageIds: number[]) => void;
  onReadWatermark: (
    slotId: string, chatId: number, scopeKey: string, readInboxId: number, unreadCount: number
  ) => void;
  onPreviewDisabled: (
    slotId?: string, chatId?: number, scopeKind?: 'private' | 'group' | 'channel' | ''
  ) => void;
  onEligibilityChanged?: () => void;
}

let activeSink: InAppBannerSink | null = null;
const eligibilityCheckers: Map<string, BannerRouteCheckFn> = new Map<string, BannerRouteCheckFn>();
const previewCheckers: Map<string, BannerRouteCheckFn> = new Map<string, BannerRouteCheckFn>();

export function registerInAppBannerSink(sink: InAppBannerSink | null): void {
  activeSink = sink;
}

export function currentInAppBannerSink(): InAppBannerSink | null {
  return activeSink;
}

export function registerBannerEligibilityChecker(
  slotId: string, fn: BannerRouteCheckFn | null
): void {
  if (fn === null) {
    eligibilityCheckers.delete(slotId);
  } else {
    eligibilityCheckers.set(slotId, fn);
  }
}

export function isBannerRouteEligibleByService(route: InAppBannerRoute): boolean {
  const fn = eligibilityCheckers.get(route.slotId);
  return fn !== undefined ? fn(route) : true;
}

export function registerBannerPreviewChecker(
  slotId: string, fn: BannerRouteCheckFn | null
): void {
  if (fn === null) {
    previewCheckers.delete(slotId);
  } else {
    previewCheckers.set(slotId, fn);
  }
}

export function isBannerPreviewAllowedByService(route: InAppBannerRoute): boolean {
  const fn = previewCheckers.get(route.slotId);
  return fn !== undefined ? fn(route) : false;
}

export function hasBannerPreviewChecker(slotId: string): boolean {
  return previewCheckers.has(slotId);
}
