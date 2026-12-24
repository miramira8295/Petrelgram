import {
  InAppBannerCard, InAppBannerLabels, InAppBannerRoute, bannerScopeKey,
  buildBannerAccessibilityText, copyBannerCard, copyBannerRoute, formatBannerCountLabel,
  maskCardForPrivacy, sanitizeBannerText
} from './inAppBannerModel';

// 应用内横幅队列与调度状态机（纯逻辑，零 ArkUI 依赖，支持注入单调时钟和定时器用于精准单测）。
//
// 核心约束（对齐 UED §06 与走查修复）：
//   - 1 个可见槽 + 最多 1 个候选槽；
//   - 默认展示 4s，同目标合并至少补足到剩余 2s、距首条出现硬截止 6s（高频刷屏绝不无限续命）；
//   - 按住或读屏聚焦扣除暂停时长，松手后保留可读剩余时间；
//   - 按下锁定视觉目标与卡片版本：冻结期间照常处理编辑、撤回、已读与隐私收紧，
//     点击优先核验按下所见消息仍有效（若已撤回则取消本次点击并刷新剩余内容，绝不误开它条）；
//   - 跨会话来信不抢在场卡，放入候选槽；前卡退出后统一遵守 350ms 槽位冷却间隔再展示候选或新卡；
//   - 频率保护：滚动 12s 最多弹 2 张新卡（同目标合并不计）；主动关闭同目标静默 10s，自然结束 4s；
//   - 硬清除无论当前是否处于退场动画，均通知宿主立即卸载画面，不留残影。

export const BANNER_DEFAULT_MS: number = 4000;
export const BANNER_MERGE_EXTEND_MIN_MS: number = 2000;
export const BANNER_MAX_DURATION_MS: number = 6000;
export const BANNER_GAP_MS: number = 350;
export const BANNER_CANDIDATE_MAX_AGE_MS: number = 6000;
export const BANNER_RATE_WINDOW_MS: number = 12000;
export const BANNER_RATE_MAX_CARDS: number = 2;
export const BANNER_MUTE_DISMISSED_MS: number = 10000;
export const BANNER_MUTE_EXPIRED_MS: number = 4000;
const DEDUP_RING_MAX: number = 256;

export type BannerDismissReason = 'user' | 'timeout' | 'tap' | 'retracted' | 'hard';

export interface BannerTimerHost {
  now: () => number;
  setTimeout: (cb: () => void, ms: number) => number;
  clearTimeout: (id: number) => void;
}

export interface BannerStateListener {
  onVisibleChange: (card: InAppBannerCard | null, isMergeUpdate: boolean, hard: boolean) => void;
  canShowRoute?: (route: InAppBannerRoute) => boolean;
}

interface SlotItem {
  card: InAppBannerCard;
  messageIds: number[];
  messages: Map<number, InAppBannerCard>;
  latestMentionId: number;
  latestOrdinaryId: number;
  firstShownAt: number;
  latestArrivedAt: number;
  deadlineAt: number;
  hardDeadlineAt: number;
}

function defaultTimerHost(): BannerTimerHost {
  return {
    now: (): number => Date.now(),
    setTimeout: (cb: () => void, ms: number): number => setTimeout(cb, ms),
    clearTimeout: (id: number): void => { clearTimeout(id); }
  };
}

export class InAppBannerQueue {
  private readonly timer: BannerTimerHost;
  private readonly listener: BannerStateListener;
  private labels: InAppBannerLabels;
  private active: SlotItem | null = null;
  private candidate: SlotItem | null = null;
  private activeTimerId: number = -1;
  private gapTimerId: number = -1;
  private slotCooldownUntil: number = 0;
  private held: boolean = false;
  private a11yFocused: boolean = false;
  private pausedAtMs: number = 0;
  private pausedRemainingMs: number = 0;
  private frozenDeferred: InAppBannerCard[] = [];
  private frozenInvalidated: boolean = false;
  private frozenShownMessageId: number = 0;
  private frozenShownRemoved: boolean = false;
  private frozenNeedsRebuild: boolean = false;
  private dedupSet: Set<string> = new Set<string>();
  private dedupOrder: string[] = [];
  private shownTimestamps: number[] = [];
  private silencedUntil: Map<string, number> = new Map<string, number>();
  private nextCardSeq: number = 1;
  private nextRevision: number = 1;
  private activeHandledAction: boolean = false;

  constructor(
    listener: BannerStateListener,
    labels: InAppBannerLabels,
    timer?: BannerTimerHost
  ) {
    this.listener = listener;
    this.labels = labels;
    this.timer = timer ?? defaultTimerHost();
  }

  updateLabels(labels: InAppBannerLabels): void {
    this.labels = labels;
  }

  visibleCard(): InAppBannerCard | null {
    return this.active !== null ? copyBannerCard(this.active.card) : null;
  }

  candidateCard(): InAppBannerCard | null {
    return this.candidate !== null ? copyBannerCard(this.candidate.card) : null;
  }

  isDeduped(dedupKey: string): boolean {
    return this.dedupSet.has(dedupKey);
  }

  // —— 入队主入口 ——

  enqueue(rawCard: InAppBannerCard): boolean {
    const now: number = this.timer.now();
    if (this.dedupSet.has(rawCard.dedupKey)) {
      return false;
    }
    this.rememberDedup(rawCard.dedupKey);

    // 同一目标正在展示 → 原地合并（不消耗 12s 新卡配额）
    if (this.active !== null && this.active.card.groupKey === rawCard.groupKey) {
      if (this.isPausedByInteraction()) {
        const copy: InAppBannerCard = copyBannerCard(rawCard);
        if (this.active.card.isPrivateFallback) {
          this.frozenDeferred.push(maskCardForPrivacy(copy, this.labels));
        } else {
          this.frozenDeferred.push(copy);
        }
        return true;
      }
      this.mergeIntoActive(rawCard, now);
      return true;
    }

    // 检查静默窗口（主动关闭 10s / 自然结束 4s）
    if (this.isGroupSilenced(rawCard.groupKey, now)) {
      return false;
    }

    // 当前无在场卡且已过 350ms 槽位冷却间隔 → 检查 12s 频率上限后直接弹出
    if (this.active === null && this.gapTimerId === -1 && now >= this.slotCooldownUntil) {
      if (!this.canPopNewCard(now)) {
        return false;
      }
      this.showNewActive(this.createSlot(rawCard, now), now);
      return true;
    }

    // 已有在场卡或处于退出冷却间隔 → 进入单一候选槽，若冷却定时器未挂则补挂
    this.upsertCandidate(rawCard, now);
    if (this.active === null && this.gapTimerId === -1) {
      const waitMs: number = Math.max(1, this.slotCooldownUntil - now);
      this.scheduleCandidatePromotion(waitMs);
    }
    return true;
  }

  // —— 用户交互（点击 / 关闭 / 上滑 / 按住 / 读屏聚焦） ——

  // 点击进入：一次点击只路由一次，立即清空候选；若传入按下时锁定的 expectedMessageId，
  // 严格校验该消息仍在当前卡片内且未被撤回/已读，避免松手先合并或按住期撤回导致点错消息。
  tapActive(expectedCardId: number, expectedMessageId: number = 0): InAppBannerRoute | null {
    if (this.active === null || this.activeHandledAction) {
      return null;
    }
    if (expectedCardId > 0 && this.active.card.id !== expectedCardId) {
      return null;
    }
    if (this.frozenInvalidated) {
      this.dismissInternal('retracted', false);
      this.scheduleCandidatePromotion(BANNER_GAP_MS);
      return null;
    }
    let route: InAppBannerRoute | null = null;
    if (expectedMessageId > 0) {
      const exact = this.active.messages.get(expectedMessageId);
      if (exact === undefined) {
        // 按住期间该条消息已被撤回或已读：取消本次点击，仅刷新剩余消息（若空则撤卡）。
        this.held = false;
        this.a11yFocused = false;
        this.flushFrozenAfterInvalidTap();
        return null;
      }
      route = copyBannerRoute(exact.route);
    } else if (this.frozenShownRemoved) {
      this.held = false;
      this.a11yFocused = false;
      this.flushFrozenAfterInvalidTap();
      return null;
    } else {
      route = copyBannerRoute(this.active.card.route);
    }
    this.activeHandledAction = true;
    this.candidate = null;
    this.clearGapTimer();
    this.dismissInternal('tap', false);
    return route;
  }

  dismissActive(reason: 'user' | 'timeout', expectedCardId: number = 0): boolean {
    if (this.active === null || this.activeHandledAction) {
      return false;
    }
    if (expectedCardId > 0 && this.active.card.id !== expectedCardId) {
      return false;
    }
    this.activeHandledAction = true;
    const now: number = this.timer.now();
    const muteMs: number = reason === 'user' ? BANNER_MUTE_DISMISSED_MS : BANNER_MUTE_EXPIRED_MS;
    this.silencedUntil.set(this.active.card.groupKey, now + muteMs);
    this.dismissInternal(reason, false);
    this.scheduleCandidatePromotion(BANNER_GAP_MS);
    return true;
  }

  setHeld(held: boolean): void {
    if (this.held === held) { return; }
    const wasPaused: boolean = this.isPausedByInteraction();
    this.held = held;
    this.handleInteractionPauseTransition(wasPaused);
  }

  setAccessibilityFocused(focused: boolean): void {
    if (this.a11yFocused === focused) { return; }
    const wasPaused: boolean = this.isPausedByInteraction();
    this.a11yFocused = focused;
    this.handleInteractionPauseTransition(wasPaused);
  }

  // —— 实时同步事件（编辑 / 真撤回 / 已读 / 隐私开关 / 资格复核） ——

  applyMessageEdited(
    slotId: string, chatId: number, messageId: number, nextBody: string,
    isProtected: boolean = false, mediaKindLabel: string = ''
  ): void {
    if (chatId === 0 || messageId <= 0) { return; }
    const applyToCard = (existing: InAppBannerCard): InAppBannerCard => {
      if (existing.isPrivateFallback) { return existing; }
      const updated: InAppBannerCard = copyBannerCard(existing);
      const stillProtected: boolean = existing.spoilerOrProtected || isProtected;
      updated.spoilerOrProtected = stillProtected;
      const safeMediaKind: string = sanitizeBannerText(mediaKindLabel, 32) || existing.mediaKindLabel;
      updated.mediaKindLabel = safeMediaKind;
      let core: string = '';
      if (stillProtected) {
        core = safeMediaKind || this.labels.genericTitle;
      } else {
        core = sanitizeBannerText(nextBody, 120) || safeMediaKind || existing.body;
      }
      updated.body = updated.senderPrefix !== '' ? `${updated.senderPrefix}: ${core}` : core;
      updated.revision = ++this.nextRevision;
      return updated;
    };

    if (this.active !== null && this.active.card.route.slotId === slotId &&
      this.active.card.route.chatId === chatId) {
      const existing = this.active.messages.get(messageId);
      if (existing !== undefined && !existing.isPrivateFallback) {
        const updated: InAppBannerCard = applyToCard(existing);
        this.active.messages.set(messageId, updated);
        if (this.isPausedByInteraction()) {
          this.frozenNeedsRebuild = true;
        } else if (this.active.card.route.messageId === messageId) {
          this.rebuildSlotDisplay(this.active);
          this.listener.onVisibleChange(copyBannerCard(this.active.card), true, false);
        }
      }
      // 同步更新冻结缓冲内的同消息
      for (let i: number = 0; i < this.frozenDeferred.length; i++) {
        const item = this.frozenDeferred[i];
        if (item.route.slotId === slotId && item.route.chatId === chatId && item.route.messageId === messageId) {
          this.frozenDeferred[i] = applyToCard(item);
        }
      }
    }
    if (this.candidate !== null && this.candidate.card.route.slotId === slotId &&
      this.candidate.card.route.chatId === chatId) {
      const existing = this.candidate.messages.get(messageId);
      if (existing !== undefined && !existing.isPrivateFallback) {
        this.candidate.messages.set(messageId, applyToCard(existing));
        this.rebuildSlotDisplay(this.candidate);
      }
    }
  }

  applyMessagesDeleted(slotId: string, chatId: number, messageIds: number[]): void {
    if (chatId === 0 || messageIds.length === 0) { return; }
    const delSet = new Set<number>(messageIds);
    const matches = (c: InAppBannerCard): boolean =>
      c.route.slotId === slotId && c.route.chatId === chatId && delSet.has(c.route.messageId);
    this.pruneFrozenDeferred(matches);
    this.pruneSlotMessages(true, matches);
    this.pruneSlotMessages(false, matches);
  }

  applyReadWatermark(
    slotId: string, chatId: number, scopeKey: string, readInboxId: number, unreadCount: number
  ): void {
    if (chatId === 0) { return; }
    const matches = (c: InAppBannerCard): boolean => {
      if (c.route.slotId !== slotId || c.route.chatId !== chatId) { return false; }
      const itemScope: string = bannerScopeKey(c.route);
      if (scopeKey === 'chat') {
        if (unreadCount === 0) { return true; }
        if (itemScope !== 'chat') { return false; }
        return readInboxId > 0 && c.route.messageId > 0 && c.route.messageId <= readInboxId;
      }
      if (itemScope !== scopeKey) { return false; }
      if (unreadCount === 0) { return true; }
      return readInboxId > 0 && c.route.messageId > 0 && c.route.messageId <= readInboxId;
    };
    this.pruneFrozenDeferred(matches);
    this.pruneSlotMessages(true, matches);
    this.pruneSlotMessages(false, matches);
  }

  // 按作用域精确脱敏（仅影响实际失去预览权限的账号/会话/分类，不误伤无关会话）。
  maskMatchingForPrivacy(predicate: (card: InAppBannerCard) => boolean): void {
    if (this.active !== null) {
      let activeTouched: boolean = false;
      const maskedMap = new Map<number, InAppBannerCard>();
      this.active.messages.forEach((v: InAppBannerCard, k: number): void => {
        if (!v.isPrivateFallback && predicate(v)) {
          const masked = maskCardForPrivacy(v, this.labels);
          masked.revision = ++this.nextRevision;
          maskedMap.set(k, masked);
          activeTouched = true;
        } else {
          maskedMap.set(k, v);
        }
      });
      if (activeTouched) {
        this.active.messages = maskedMap;
        this.active.card = maskCardForPrivacy(this.active.card, this.labels);
        this.active.card.revision = ++this.nextRevision;
        // 隐私收紧立即生效（哪怕正在按住，也不允许明文继续停在屏幕上）。
        this.listener.onVisibleChange(copyBannerCard(this.active.card), true, false);
      }
    }
    if (this.candidate !== null) {
      let candTouched: boolean = false;
      const maskedMap = new Map<number, InAppBannerCard>();
      this.candidate.messages.forEach((v: InAppBannerCard, k: number): void => {
        if (!v.isPrivateFallback && predicate(v)) {
          const masked = maskCardForPrivacy(v, this.labels);
          masked.revision = ++this.nextRevision;
          maskedMap.set(k, masked);
          candTouched = true;
        } else {
          maskedMap.set(k, v);
        }
      });
      if (candTouched) {
        this.candidate.messages = maskedMap;
        this.candidate.card = maskCardForPrivacy(this.candidate.card, this.labels);
        this.candidate.card.revision = ++this.nextRevision;
      }
    }
    if (this.frozenDeferred.length > 0) {
      this.frozenDeferred = this.frozenDeferred.map((c: InAppBannerCard): InAppBannerCard => {
        if (!c.isPrivateFallback && predicate(c)) {
          const masked = maskCardForPrivacy(c, this.labels);
          masked.revision = ++this.nextRevision;
          return masked;
        }
        return c;
      });
    }
  }

  // 兼容旧全量脱敏调用。
  maskAllForPrivacy(): void {
    this.maskMatchingForPrivacy((): boolean => true);
  }

  // 实时复核在场与候选卡片资格（切页、进列表、进会话、开阻塞层、静音或关分类开关时调用）。
  reconcileEligibility(hard: boolean = false): void {
    if (this.listener.canShowRoute === undefined) { return; }
    if (this.candidate !== null && !this.listener.canShowRoute(this.candidate.card.route)) {
      this.candidate = null;
    }
    if (this.active !== null && !this.listener.canShowRoute(this.active.card.route)) {
      this.dismissInternal('retracted', hard);
      if (this.candidate !== null) {
        this.scheduleCandidatePromotion(BANNER_GAP_MS);
      }
    }
  }

  // 退后台 / 切号 / 失焦 / 进保护页 / 关闭总开关：直接清空在场与候选卡。
  // 即使 active 已空（宿主正在播放退出动画），hard=true 时仍通知宿主立即卸载画面。
  clearAll(hard: boolean = true): void {
    this.clearActiveTimer();
    this.clearGapTimer();
    this.slotCooldownUntil = 0;
    this.held = false;
    this.a11yFocused = false;
    this.pausedAtMs = 0;
    this.pausedRemainingMs = 0;
    this.frozenDeferred = [];
    this.frozenInvalidated = false;
    this.frozenShownMessageId = 0;
    this.frozenShownRemoved = false;
    this.frozenNeedsRebuild = false;
    this.candidate = null;
    this.activeHandledAction = false;
    const hadActive: boolean = this.active !== null;
    this.active = null;
    if (hadActive || hard) {
      this.listener.onVisibleChange(null, false, hard);
    }
  }

  resetRateAndSilence(): void {
    this.shownTimestamps = [];
    this.silencedUntil.clear();
  }

  // —— 内部调度 ——

  private isPausedByInteraction(): boolean {
    return this.held || this.a11yFocused;
  }

  private flushFrozenAfterInvalidTap(): void {
    if (this.active === null) { return; }
    const now: number = this.timer.now();
    const pausedDelta: number = this.pausedAtMs > 0 ? Math.max(0, now - this.pausedAtMs) : 0;
    this.pausedAtMs = 0;
    const deferred: InAppBannerCard[] = this.frozenDeferred.slice();
    this.frozenDeferred = [];
    this.frozenShownMessageId = 0;
    this.frozenShownRemoved = false;
    this.frozenNeedsRebuild = false;
    this.active.hardDeadlineAt += pausedDelta;
    this.active.deadlineAt = Math.min(this.active.hardDeadlineAt, now + Math.max(400, this.pausedRemainingMs));
    for (let i: number = 0; i < deferred.length; i++) {
      this.addMessageToSlot(this.active, deferred[i], now);
    }
    if (this.active.messageIds.length === 0) {
      this.dismissInternal('retracted', false);
      this.scheduleCandidatePromotion(BANNER_GAP_MS);
      return;
    }
    this.rebuildSlotDisplay(this.active);
    this.listener.onVisibleChange(copyBannerCard(this.active.card), true, false);
    const remaining: number = Math.max(1, this.active.deadlineAt - now);
    this.armActiveTimer(remaining);
  }

  private handleInteractionPauseTransition(wasPaused: boolean): void {
    const nowPaused: boolean = this.isPausedByInteraction();
    if (wasPaused === nowPaused || this.active === null) { return; }
    const now: number = this.timer.now();
    if (nowPaused) {
      this.pausedAtMs = now;
      this.pausedRemainingMs = Math.max(400, this.active.deadlineAt - now);
      this.frozenShownMessageId = this.active.card.route.messageId;
      this.frozenShownRemoved = false;
      this.frozenNeedsRebuild = false;
      this.clearActiveTimer();
      return;
    }
    // 松手 / 离开焦点：扣除暂停时长，再合并期间缓冲与变更。
    const pausedDelta: number = this.pausedAtMs > 0 ? Math.max(0, now - this.pausedAtMs) : 0;
    this.pausedAtMs = 0;
    this.active.hardDeadlineAt += pausedDelta;

    const deferred: InAppBannerCard[] = this.frozenDeferred.slice();
    this.frozenDeferred = [];
    const needsRebuild: boolean = this.frozenNeedsRebuild || this.frozenShownRemoved;
    this.frozenShownMessageId = 0;
    this.frozenShownRemoved = false;
    this.frozenNeedsRebuild = false;

    if (this.frozenInvalidated && deferred.length === 0) {
      this.frozenInvalidated = false;
      this.dismissInternal('retracted', false);
      this.scheduleCandidatePromotion(BANNER_GAP_MS);
      return;
    }
    this.frozenInvalidated = false;
    this.active.deadlineAt = Math.min(this.active.hardDeadlineAt, now + this.pausedRemainingMs);

    if (deferred.length > 0) {
      for (let i: number = 0; i < deferred.length; i++) {
        this.addMessageToSlot(this.active, deferred[i], now);
      }
      const nextEnd: number = Math.min(
        this.active.hardDeadlineAt,
        Math.max(this.active.deadlineAt, now + BANNER_MERGE_EXTEND_MIN_MS)
      );
      this.active.deadlineAt = nextEnd;
      if (this.active.messageIds.length === 0) {
        this.dismissInternal('retracted', false);
        this.scheduleCandidatePromotion(BANNER_GAP_MS);
        return;
      }
      this.rebuildSlotDisplay(this.active);
      this.listener.onVisibleChange(copyBannerCard(this.active.card), true, false);
      const remaining: number = this.active.deadlineAt - now;
      if (remaining <= 0) {
        this.dismissActive('timeout', this.active.card.id);
      } else {
        this.armActiveTimer(remaining);
      }
      return;
    }

    if (this.active.messageIds.length === 0) {
      this.dismissInternal('retracted', false);
      this.scheduleCandidatePromotion(BANNER_GAP_MS);
      return;
    }
    if (needsRebuild) {
      this.rebuildSlotDisplay(this.active);
      this.listener.onVisibleChange(copyBannerCard(this.active.card), true, false);
    }
    const remaining: number = this.active.deadlineAt - now;
    if (remaining <= 0) {
      this.dismissActive('timeout', this.active.card.id);
    } else {
      this.armActiveTimer(remaining);
    }
  }

  private createSlot(card: InAppBannerCard, now: number): SlotItem {
    const assigned: InAppBannerCard = copyBannerCard(card);
    assigned.id = this.nextCardSeq++;
    assigned.revision = ++this.nextRevision;
    const messages = new Map<number, InAppBannerCard>();
    messages.set(assigned.route.messageId, assigned);
    const slot: SlotItem = {
      card: assigned,
      messageIds: [assigned.route.messageId],
      messages,
      latestMentionId: assigned.isMention ? assigned.route.messageId : 0,
      latestOrdinaryId: assigned.isMention ? 0 : assigned.route.messageId,
      firstShownAt: now,
      latestArrivedAt: now,
      deadlineAt: now + BANNER_DEFAULT_MS,
      hardDeadlineAt: now + BANNER_MAX_DURATION_MS
    };
    this.rebuildSlotDisplay(slot);
    return slot;
  }

  private addMessageToSlot(slot: SlotItem, incoming: InAppBannerCard, now: number): void {
    const msgId: number = incoming.route.messageId;
    const copy: InAppBannerCard = copyBannerCard(incoming);
    copy.id = slot.card.id;
    copy.revision = ++this.nextRevision;
    if (!slot.messages.has(msgId)) {
      slot.messageIds.push(msgId);
    }
    slot.messages.set(msgId, copy);
    if (copy.isMention && !copy.isPrivateFallback) {
      slot.latestMentionId = msgId;
    } else {
      slot.latestOrdinaryId = msgId;
    }
    slot.latestArrivedAt = now;
    this.rebuildSlotDisplay(slot);
  }

  private rebuildSlotDisplay(slot: SlotItem): void {
    const count: number = slot.messageIds.length;
    if (count === 0) { return; }
    // 同轮优先展示最近一条有效提及，其次最近一条普通消息。
    let picked: InAppBannerCard | undefined =
      slot.latestMentionId > 0 ? slot.messages.get(slot.latestMentionId) : undefined;
    if (picked === undefined && slot.latestOrdinaryId > 0) {
      picked = slot.messages.get(slot.latestOrdinaryId);
    }
    if (picked === undefined) {
      picked = slot.messages.get(slot.messageIds[slot.messageIds.length - 1]);
    }
    if (picked === undefined) { return; }
    const next: InAppBannerCard = copyBannerCard(picked);
    next.id = slot.card.id;
    next.revision = ++this.nextRevision;
    if (next.isPrivateFallback || slot.card.isPrivateFallback) {
      slot.card = maskCardForPrivacy(next, this.labels);
      slot.card.revision = next.revision;
      return;
    }
    const anyMention: boolean = slot.latestMentionId > 0 && slot.messages.has(slot.latestMentionId);
    next.isMention = anyMention;
    next.count = count;
    next.countLabel = formatBannerCountLabel(count, this.labels);
    next.accessibilityText = buildBannerAccessibilityText(
      next.title, next.topicLabel, next.isMention, next.countLabel, next.body, false, this.labels
    );
    slot.card = next;
  }

  private showNewActive(slot: SlotItem, now: number): void {
    this.clearActiveTimer();
    slot.firstShownAt = now;
    slot.deadlineAt = now + BANNER_DEFAULT_MS;
    slot.hardDeadlineAt = now + BANNER_MAX_DURATION_MS;
    this.active = slot;
    this.activeHandledAction = false;
    this.frozenInvalidated = false;
    this.frozenDeferred = [];
    this.frozenShownMessageId = 0;
    this.frozenShownRemoved = false;
    this.frozenNeedsRebuild = false;
    this.recordCardShown(now);
    this.armActiveTimer(BANNER_DEFAULT_MS);
    this.listener.onVisibleChange(copyBannerCard(slot.card), false, false);
  }

  private mergeIntoActive(incoming: InAppBannerCard, now: number): void {
    if (this.active === null) { return; }
    // 独立硬截止：若已到达本轮最长停留上限（首条起 6s），不再被高频刷屏无限续命。
    if (now >= this.active.hardDeadlineAt) {
      this.dismissActive('timeout', this.active.card.id);
      return;
    }
    this.addMessageToSlot(this.active, incoming, now);
    const minNextEnd: number = Math.max(this.active.deadlineAt, now + BANNER_MERGE_EXTEND_MIN_MS);
    this.active.deadlineAt = Math.min(this.active.hardDeadlineAt, minNextEnd);
    const remaining: number = this.active.deadlineAt - now;
    this.listener.onVisibleChange(copyBannerCard(this.active.card), true, false);
    if (remaining <= 0) {
      this.dismissActive('timeout', this.active.card.id);
      return;
    }
    this.armActiveTimer(remaining);
  }

  private upsertCandidate(incoming: InAppBannerCard, now: number): void {
    if (this.candidate !== null && this.candidate.card.groupKey === incoming.groupKey) {
      this.addMessageToSlot(this.candidate, incoming, now);
      return;
    }
    if (this.candidate === null) {
      this.candidate = this.createSlot(incoming, now);
      return;
    }
    // 候选槽竞争：真实提及优先于普通提醒，同优先级取更新的目标。
    const curMention: boolean = this.candidate.card.isMention && !this.candidate.card.isPrivateFallback;
    const newMention: boolean = incoming.isMention && !incoming.isPrivateFallback;
    if (curMention && !newMention) {
      return;
    }
    this.candidate = this.createSlot(incoming, now);
  }

  private dismissInternal(reason: BannerDismissReason, hard: boolean): void {
    const now: number = this.timer.now();
    this.clearActiveTimer();
    this.held = false;
    this.a11yFocused = false;
    this.pausedAtMs = 0;
    this.pausedRemainingMs = 0;
    this.frozenDeferred = [];
    this.frozenInvalidated = false;
    this.frozenShownMessageId = 0;
    this.frozenShownRemoved = false;
    this.frozenNeedsRebuild = false;
    if (!hard && reason !== 'tap') {
      this.slotCooldownUntil = now + BANNER_GAP_MS;
    }
    if (this.active !== null) {
      this.active = null;
      this.listener.onVisibleChange(null, false, hard || reason === 'hard');
    } else if (hard) {
      this.listener.onVisibleChange(null, false, true);
    }
    this.activeHandledAction = false;
  }

  private scheduleCandidatePromotion(delayMs: number = BANNER_GAP_MS): void {
    this.clearGapTimer();
    if (this.candidate === null) {
      return;
    }
    this.gapTimerId = this.timer.setTimeout((): void => {
      this.gapTimerId = -1;
      this.promoteCandidateIfValid();
    }, Math.max(1, delayMs));
  }

  private promoteCandidateIfValid(): void {
    if (this.active !== null || this.candidate === null) { return; }
    const cand: SlotItem = this.candidate;
    this.candidate = null;
    const now: number = this.timer.now();
    if (cand.messageIds.length === 0) { return; }
    if (now - cand.latestArrivedAt > BANNER_CANDIDATE_MAX_AGE_MS) { return; }
    if (this.isGroupSilenced(cand.card.groupKey, now)) { return; }
    if (!this.canPopNewCard(now)) { return; }
    if (this.listener.canShowRoute !== undefined && !this.listener.canShowRoute(cand.card.route)) {
      return;
    }
    this.showNewActive(cand, now);
  }

  private pruneFrozenDeferred(predicate: (c: InAppBannerCard) => boolean): void {
    if (this.frozenDeferred.length === 0) { return; }
    this.frozenDeferred = this.frozenDeferred.filter((c: InAppBannerCard): boolean => !predicate(c));
  }

  private pruneSlotMessages(isActive: boolean, predicate: (c: InAppBannerCard) => boolean): void {
    const slot: SlotItem | null = isActive ? this.active : this.candidate;
    if (slot === null) { return; }
    const keptIds: number[] = [];
    let removedAny: boolean = false;
    let removedShown: boolean = false;
    let newLatestMention: number = 0;
    let newLatestOrdinary: number = 0;
    const shownId: number = isActive && this.frozenShownMessageId > 0
      ? this.frozenShownMessageId : slot.card.route.messageId;
    for (let i: number = 0; i < slot.messageIds.length; i++) {
      const id: number = slot.messageIds[i];
      const item = slot.messages.get(id);
      if (item === undefined || predicate(item)) {
        slot.messages.delete(id);
        removedAny = true;
        if (id === shownId) { removedShown = true; }
      } else {
        keptIds.push(id);
        if (item.isMention && !item.isPrivateFallback) {
          newLatestMention = id;
        } else {
          newLatestOrdinary = id;
        }
      }
    }
    if (!removedAny) { return; }
    slot.messageIds = keptIds;
    slot.latestMentionId = newLatestMention;
    slot.latestOrdinaryId = newLatestOrdinary;

    if (!isActive) {
      if (keptIds.length === 0) {
        this.candidate = null;
      } else {
        this.rebuildSlotDisplay(slot);
      }
      return;
    }

    // 在场卡按住期间被撤回/已读：底层数据已剪除，记录失效/重算标志，防止点击打开已撤回消息或陈旧展示。
    if (this.isPausedByInteraction()) {
      this.frozenNeedsRebuild = true;
      if (removedShown) {
        this.frozenShownRemoved = true;
      }
      if (keptIds.length === 0 && this.frozenDeferred.length === 0) {
        this.frozenInvalidated = true;
      }
      return;
    }
    if (keptIds.length === 0) {
      this.dismissInternal('retracted', false);
      this.scheduleCandidatePromotion(BANNER_GAP_MS);
      return;
    }
    this.rebuildSlotDisplay(slot);
    this.listener.onVisibleChange(copyBannerCard(slot.card), true, false);
  }

  private canPopNewCard(now: number): boolean {
    const cutoff: number = now - BANNER_RATE_WINDOW_MS;
    this.shownTimestamps = this.shownTimestamps.filter((ts: number): boolean => ts > cutoff);
    return this.shownTimestamps.length < BANNER_RATE_MAX_CARDS;
  }

  private recordCardShown(now: number): void {
    const cutoff: number = now - BANNER_RATE_WINDOW_MS;
    this.shownTimestamps = this.shownTimestamps.filter((ts: number): boolean => ts > cutoff);
    this.shownTimestamps.push(now);
  }

  private isGroupSilenced(groupKey: string, now: number): boolean {
    const until: number | undefined = this.silencedUntil.get(groupKey);
    if (until === undefined) { return false; }
    if (until <= now) {
      this.silencedUntil.delete(groupKey);
      return false;
    }
    return true;
  }

  private rememberDedup(key: string): void {
    if (this.dedupSet.has(key)) { return; }
    this.dedupSet.add(key);
    this.dedupOrder.push(key);
    if (this.dedupOrder.length > DEDUP_RING_MAX) {
      const oldest: string | undefined = this.dedupOrder.shift();
      if (oldest !== undefined) { this.dedupSet.delete(oldest); }
    }
  }

  private armActiveTimer(ms: number): void {
    this.clearActiveTimer();
    const cardId: number = this.active !== null ? this.active.card.id : 0;
    this.activeTimerId = this.timer.setTimeout((): void => {
      this.activeTimerId = -1;
      this.dismissActive('timeout', cardId);
    }, Math.max(1, ms));
  }

  private clearActiveTimer(): void {
    if (this.activeTimerId !== -1) {
      this.timer.clearTimeout(this.activeTimerId);
      this.activeTimerId = -1;
    }
  }

  private clearGapTimer(): void {
    if (this.gapTimerId !== -1) {
      this.timer.clearTimeout(this.gapTimerId);
      this.gapTimerId = -1;
    }
  }
}
