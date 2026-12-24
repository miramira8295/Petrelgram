import {
  InAppBannerCard, InAppBannerIncoming, InAppBannerLabels, InAppBannerRoute,
  bannerScopeKey, buildInAppBannerCard
} from '../util/inAppBannerModel';
import { InAppBannerQueue } from '../util/inAppBannerQueue';
import {
  canDisplayInAppBannerForRoute, hasBannerQuietReason, isForegroundUnfocusedNow,
  isInAppBannerEnabled, isInteractiveForegroundNow, subscribeBannerHardClear,
  subscribeBannerReconcile
} from './InAppBannerContext';
import { subscribeNoticePresenceChange } from '../util/notificationPresence';
import { subscribeSheetDismissChange } from '../util/sheetDismissStack';
import { subscribeViewerCoverChange } from '../util/viewerWindowCover';
import { subscribeMiniAppOverlayChange } from '../util/miniAppRuntime';
import {
  hasBannerPreviewChecker, isBannerPreviewAllowedByService, registerInAppBannerSink
} from '../util/inAppBannerSink';
import { openInAppBannerRoute } from './InAppBannerNavigator';
import { str } from '../util/strings';

// 应用内横幅运行时控制器：衔接 NotificationService、InAppBannerContext、
// InAppBannerQueue、OverlayManager 宿主视图与点击导航。

const ROUTE_TRANSITION_DEFER_MS: number = 300;
const LIVE_BOUNDARY_GRACE_MS: number = 2000;

export interface InAppBannerHostBinding {
  render: (card: InAppBannerCard | null, isMergeUpdate: boolean, hard: boolean) => void;
}

function currentLabels(): InAppBannerLabels {
  return {
    genericTitle: str('ns_new_message'),
    genericBody: str('ns_new_message_body'),
    mentionBadge: str('banner_mention_badge'),
    directMessagesSuffix: str('banner_dm_suffix'),
    discussionSuffix: str('banner_discussion_suffix'),
    countSuffix: str('banner_count_n'),
    countOverflow: '99+'
  };
}

class InAppBannerController {
  private readonly queue: InAppBannerQueue;
  private host: InAppBannerHostBinding | null = null;
  private deferredTimer: number = -1;
  private deferredIncoming: InAppBannerIncoming | null = null;
  private unsubs: Array<() => void> = [];

  constructor() {
    this.queue = new InAppBannerQueue(
      {
        onVisibleChange: (card: InAppBannerCard | null, isMergeUpdate: boolean, hard: boolean): void => {
          this.host?.render(card, isMergeUpdate, hard);
        },
        canShowRoute: (route: InAppBannerRoute): boolean => canDisplayInAppBannerForRoute(route)
      },
      currentLabels()
    );
    this.unsubs.push(subscribeBannerHardClear((): void => {
      this.clearAll(true);
    }));
    const onStateChanged = (): void => {
      this.reconcileNow(false);
    };
    this.unsubs.push(subscribeBannerReconcile(onStateChanged));
    this.unsubs.push(subscribeNoticePresenceChange(onStateChanged));
    this.unsubs.push(subscribeSheetDismissChange(onStateChanged));
    this.unsubs.push(subscribeViewerCoverChange(onStateChanged));
    this.unsubs.push(subscribeMiniAppOverlayChange(onStateChanged));

    registerInAppBannerSink({
      isInteractiveForeground: (slotId: string, foreground: boolean, screenActive: boolean): boolean =>
        isInteractiveForegroundNow(slotId, (): boolean => foreground, (): boolean => screenActive),
      isForegroundUnfocused: (slotId: string, foreground: boolean, screenActive: boolean): boolean =>
        isForegroundUnfocusedNow(slotId, (): boolean => foreground, (): boolean => screenActive),
      postIncoming: (incoming: InAppBannerIncoming): void => { this.postIncoming(incoming); },
      onMessageEdited: (
        slotId: string, chatId: number, messageId: number, nextBody: string,
        isProtected?: boolean, mediaKindLabel?: string
      ): void => {
        this.onMessageEdited(slotId, chatId, messageId, nextBody, isProtected ?? false, mediaKindLabel ?? '');
      },
      onMessagesDeleted: (slotId: string, chatId: number, messageIds: number[]): void => {
        this.onMessagesDeleted(slotId, chatId, messageIds);
      },
      onReadWatermark: (
        slotId: string, chatId: number, scopeKey: string, readInboxId: number, unreadCount: number
      ): void => {
        this.onReadWatermark(slotId, chatId, scopeKey, readInboxId, unreadCount);
      },
      onPreviewDisabled: (
        slotId?: string, chatId?: number, scopeKind?: 'private' | 'group' | 'channel' | ''
      ): void => {
        this.onPreviewDisabled(slotId ?? '', chatId ?? 0, scopeKind ?? '');
      },
      onEligibilityChanged: (): void => {
        this.reconcileNow(false);
      }
    });
  }

  attachHost(host: InAppBannerHostBinding | null): void {
    this.host = host;
    const current = this.queue.visibleCard();
    if (host !== null && current !== null) {
      host.render(current, false, false);
    }
  }

  visibleCard(): InAppBannerCard | null {
    return this.queue.visibleCard();
  }

  reconcileNow(hard: boolean = false): void {
    if (this.deferredIncoming !== null && !canDisplayInAppBannerForRoute(this.deferredIncoming.route) &&
      !hasBannerQuietReason('routeTransition')) {
      this.clearDeferred();
    }
    this.queue.reconcileEligibility(hard);
  }

  postIncoming(incoming: InAppBannerIncoming): void {
    if (!isInAppBannerEnabled()) {
      return;
    }
    // 实时前沿校验：若消息进入队列后超过 2 秒边界或跨前台周期仍未就绪，放弃本次前台展示（不重放积压）。
    const fgEpoch: number = AppStorage.get<number>('appForegroundEpoch') ?? 0;
    if (incoming.foregroundEpoch > 0 && fgEpoch > 0 && incoming.foregroundEpoch !== fgEpoch) {
      return;
    }
    if (Date.now() - incoming.receivedAtMs > LIVE_BOUNDARY_GRACE_MS) {
      return;
    }
    // 若仅处于普通路由转场，暂缓 300ms 按新页面重判；其他免打扰条件直接放弃。
    if (!canDisplayInAppBannerForRoute(incoming.route)) {
      if (hasBannerQuietReason('routeTransition')) {
        this.deferDuringRouteTransition(incoming);
      }
      return;
    }
    this.enqueueCard(incoming);
  }

  private clearDeferred(): void {
    if (this.deferredTimer !== -1) {
      clearTimeout(this.deferredTimer);
      this.deferredTimer = -1;
    }
    this.deferredIncoming = null;
  }

  private deferDuringRouteTransition(incoming: InAppBannerIncoming): void {
    this.clearDeferred();
    this.deferredIncoming = incoming;
    this.deferredTimer = setTimeout((): void => {
      const pending: InAppBannerIncoming | null = this.deferredIncoming;
      this.deferredTimer = -1;
      this.deferredIncoming = null;
      if (pending === null) { return; }
      const fgEpoch: number = AppStorage.get<number>('appForegroundEpoch') ?? 0;
      if (pending.foregroundEpoch > 0 && fgEpoch > 0 && pending.foregroundEpoch !== fgEpoch) {
        return;
      }
      if (Date.now() - pending.receivedAtMs > LIVE_BOUNDARY_GRACE_MS) {
        return;
      }
      if (canDisplayInAppBannerForRoute(pending.route)) {
        this.enqueueCard(pending);
      }
    }, ROUTE_TRANSITION_DEFER_MS);
  }

  private enqueueCard(incoming: InAppBannerIncoming): void {
    const labels: InAppBannerLabels = currentLabels();
    this.queue.updateLabels(labels);
    const card: InAppBannerCard = buildInAppBannerCard(incoming, labels);
    this.queue.enqueue(card);
  }

  onMessageEdited(
    slotId: string, chatId: number, messageId: number, nextBody: string,
    isProtected: boolean = false, mediaKindLabel: string = ''
  ): void {
    if (this.deferredIncoming !== null &&
      this.deferredIncoming.route.slotId === slotId &&
      this.deferredIncoming.route.chatId === chatId &&
      this.deferredIncoming.route.messageId === messageId) {
      this.deferredIncoming.spoilerOrProtected = this.deferredIncoming.spoilerOrProtected || isProtected;
      if (mediaKindLabel !== '') {
        this.deferredIncoming.mediaKindLabel = mediaKindLabel;
      }
      if (!this.deferredIncoming.spoilerOrProtected) {
        this.deferredIncoming.previewText = nextBody;
      }
    }
    this.queue.updateLabels(currentLabels());
    this.queue.applyMessageEdited(slotId, chatId, messageId, nextBody, isProtected, mediaKindLabel);
  }

  onMessagesDeleted(slotId: string, chatId: number, messageIds: number[]): void {
    if (this.deferredIncoming !== null &&
      this.deferredIncoming.route.slotId === slotId &&
      this.deferredIncoming.route.chatId === chatId &&
      messageIds.indexOf(this.deferredIncoming.route.messageId) >= 0) {
      this.clearDeferred();
    }
    this.queue.applyMessagesDeleted(slotId, chatId, messageIds);
  }

  onReadWatermark(
    slotId: string, chatId: number, scopeKey: string, readInboxId: number, unreadCount: number
  ): void {
    if (this.deferredIncoming !== null &&
      this.deferredIncoming.route.slotId === slotId &&
      this.deferredIncoming.route.chatId === chatId) {
      const defScope: string = bannerScopeKey(this.deferredIncoming.route);
      const sameScope: boolean = scopeKey === 'chat'
        ? (unreadCount === 0 || defScope === 'chat')
        : defScope === scopeKey;
      if (sameScope && (unreadCount === 0 || (readInboxId > 0 && this.deferredIncoming.route.messageId <= readInboxId))) {
        this.clearDeferred();
      }
    }
    this.queue.applyReadWatermark(slotId, chatId, scopeKey, readInboxId, unreadCount);
  }

  onPreviewDisabled(
    slotId: string = '', chatId: number = 0, scopeKind: 'private' | 'group' | 'channel' | '' = ''
  ): void {
    const shouldMask = (route: InAppBannerRoute, cardScopeKind: string): boolean => {
      if (slotId !== '' && route.slotId !== slotId) { return false; }
      if (chatId !== 0 && route.chatId !== chatId) { return false; }
      if (chatId === 0 && scopeKind !== '' && cardScopeKind !== scopeKind) { return false; }
      if (hasBannerPreviewChecker(route.slotId)) {
        return !isBannerPreviewAllowedByService(route);
      }
      return true;
    };
    if (this.deferredIncoming !== null) {
      const defKind: string = this.deferredIncoming.scopeKind ??
        (this.deferredIncoming.kind === 'channel' ? 'channel'
          : (this.deferredIncoming.kind === 'group' || this.deferredIncoming.kind === 'forum' ? 'group' : 'private'));
      if (shouldMask(this.deferredIncoming.route, defKind)) {
        this.deferredIncoming.allowPreview = false;
      }
    }
    this.queue.updateLabels(currentLabels());
    this.queue.maskMatchingForPrivacy((c: InAppBannerCard): boolean => shouldMask(c.route, c.scopeKind));
  }

  onSettingChanged(enabled: boolean): void {
    if (!enabled) {
      this.clearAll(true);
    }
  }

  tapCard(cardId: number, expectedMessageId: number = 0): void {
    const route: InAppBannerRoute | null = this.queue.tapActive(cardId, expectedMessageId);
    if (route !== null) {
      openInAppBannerRoute(route).catch((): void => {});
    }
  }

  dismissByUser(cardId: number): void {
    this.queue.dismissActive('user', cardId);
  }

  setHeld(held: boolean): void {
    this.queue.setHeld(held);
  }

  setAccessibilityFocused(focused: boolean): void {
    this.queue.setAccessibilityFocused(focused);
  }

  clearAll(hard: boolean = true): void {
    this.clearDeferred();
    this.queue.clearAll(hard);
  }
}

export const inAppBannerController: InAppBannerController = new InAppBannerController();
