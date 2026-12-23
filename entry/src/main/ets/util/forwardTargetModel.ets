// 转发目标模型、费用计算、定时解析、发送前复核与结果状态机（纯逻辑，零 ArkUI 依赖）。

export type ForwardTopicKind = 'none' | 'forum' | 'directMessages' | 'thread';

export type ForwardSchedulePreset = 'now' | 'in_1h' | 'tomorrow_9am' | 'custom';

export type ForwardTargetOutcomeStatus =
  'pending' | 'sending' | 'submitted' | 'confirmed' | 'partial' |
  'comment_failed' | 'failed' | 'uncertain' | 'stopped' | 'scheduled';

export type ForwardCommentStatus =
  'none' | 'pending' | 'submitted' | 'confirmed' | 'failed' | 'deferred' | 'uncertain';

export type ForwardPreflightIssueKind =
  'permission_revoked' | 'slow_mode' | 'schedule_incompatible' |
  'comment_permission_denied' | 'comment_schedule_incompatible' |
  'price_changed' | 'price_unavailable' | 'secret_copy_required' |
  'topic_unavailable' | 'missing_snapshot' | 'needs_topic' |
  'schedule_expired' | 'cannot_initiate';

export interface ForwardTarget {
  key: string;
  accountEpoch: number;
  chatId: number;
  title: string;
  avatarPath: string;
  initials: string;
  isSavedMessages: boolean;
  isSecret: boolean;
  isArchived: boolean;
  isForum: boolean;
  isDirectMessagesGroup: boolean;
  topicKind: ForwardTopicKind;
  topicId: number;
  topicTitle: string;
  username: string;
  memberCount: number;
  slowModeDelay: number;
  slowModeDelayExpiresIn: number;
  paidMessageStarCount: number;
  secretCopyConfirmed: boolean;
}

export interface ForwardSendOptionsState {
  silent: boolean;
  schedulePreset: ForwardSchedulePreset;
  scheduleUnixSec: number;
}

export interface ForwardCostLine {
  targetKey: string;
  targetTitle: string;
  avatarPath: string;
  initials: string;
  chatId: number;
  unitStars: number;
  messageCount: number;
  messageStars: number;
  commentCount: number;
  commentStars: number;
  totalStars: number;
}

export interface ForwardCostSummary {
  paidLines: ForwardCostLine[];
  freeTargetCount: number;
  totalStars: number;
  hasPaidTargets: boolean;
}

// 绑定到某一次具体提交的星币报价快照：确认页展示与真正发请求必须完全一致。
export interface ForwardPriceQuote {
  accountEpoch: number;
  messageCount: number;
  hasComment: boolean;
  totalStars: number;
  targetKeys: string[];
  perTargetUnitStars: Record<string, number>;
}

export function buildForwardPriceQuote(
  accountEpoch: number,
  targets: ForwardTarget[],
  messageCount: number,
  hasComment: boolean,
  summary: ForwardCostSummary
): ForwardPriceQuote {
  const keys: string[] = [];
  const perUnit: Record<string, number> = {};
  for (let i: number = 0; i < targets.length; i++) {
    const t: ForwardTarget = targets[i];
    keys.push(t.key);
    perUnit[t.key] = Math.max(0, Math.floor(t.paidMessageStarCount));
  }
  return {
    accountEpoch,
    messageCount: Math.max(0, Math.floor(messageCount)),
    hasComment,
    totalStars: summary.totalStars,
    targetKeys: keys,
    perTargetUnitStars: perUnit
  };
}

export function isPriceQuoteStillValid(
  quote: ForwardPriceQuote | null,
  accountEpoch: number,
  targets: ForwardTarget[],
  messageCount: number,
  hasComment: boolean,
  currentSummary: ForwardCostSummary
): boolean {
  if (quote === null) {
    return false;
  }
  if (quote.accountEpoch !== accountEpoch ||
    quote.messageCount !== Math.max(0, Math.floor(messageCount)) ||
    quote.hasComment !== hasComment ||
    quote.totalStars !== currentSummary.totalStars ||
    quote.targetKeys.length !== targets.length) {
    return false;
  }
  for (let i: number = 0; i < targets.length; i++) {
    const t: ForwardTarget = targets[i];
    if (quote.targetKeys[i] !== t.key) {
      return false;
    }
    const quotedUnit: number | undefined = quote.perTargetUnitStars[t.key];
    const currentUnit: number = Math.max(0, Math.floor(t.paidMessageStarCount));
    if (quotedUnit === undefined || quotedUnit !== currentUnit) {
      return false;
    }
  }
  return true;
}

export interface ForwardPreflightIssue {
  kind: ForwardPreflightIssueKind;
  targetKey: string;
  targetTitle: string;
  detail: string;
  waitSeconds: number;
  oldPrice: number;
  newPrice: number;
}

export interface ForwardTargetProgress {
  targetKey: string;
  chatId: number;
  topicKind: ForwardTopicKind;
  topicId: number;
  displayPath: string;
  avatarPath: string;
  initials: string;
  isSavedMessages: boolean;
  totalMessages: number;
  submittedIds: number[];
  confirmedIds: number[];
  failedIds: number[];
  notAttemptedIds: number[];
  uncertainIds: number[];
  tempToSourceId: Record<string, number>;
  commentTempId: number;
  commentStatus: ForwardCommentStatus;
  status: ForwardTargetOutcomeStatus;
  errorMessage: string;
  scheduledUnixSec: number;
}

export function forwardTargetKey(
  accountEpoch: number, chatId: number, topicKind: ForwardTopicKind = 'none', topicId: number = 0
): string {
  const safeKind: ForwardTopicKind = topicId !== 0 ? topicKind : 'none';
  const safeTopic: number = safeKind === 'none' ? 0 : topicId;
  return `${accountEpoch}:${chatId}:${safeKind}:${safeTopic}`;
}

export function forwardTargetDisplayPath(target: ForwardTarget): string {
  if (target.topicKind !== 'none' && target.topicId !== 0 && target.topicTitle.trim() !== '') {
    return `${target.title} › ${target.topicTitle}`;
  }
  return target.title;
}

export function countSelectedTargetsForChat(targets: ForwardTarget[], chatId: number): number {
  let count: number = 0;
  for (let i: number = 0; i < targets.length; i++) {
    if (targets[i].chatId === chatId) {
      count++;
    }
  }
  return count;
}

// 转发面板自适应列数（UED 规范）：按面板容器实际可用宽度计算，
// <=365vp 为 3 列，366..469vp 为 4 列，>=470vp 为 5 列。
export function forwardSheetGridColumns(containerWidthVp: number): number {
  if (containerWidthVp <= 0) {
    return 4;
  }
  if (containerWidthVp <= 365) {
    return 3;
  }
  if (containerWidthVp >= 470) {
    return 5;
  }
  return 4;
}

export function resolveScheduleUnixSec(
  options: ForwardSendOptionsState, nowMs: number = Date.now()
): number {
  if (options.schedulePreset === 'now') {
    return 0;
  }
  const nowSec: number = Math.floor(nowMs / 1000);
  if (options.schedulePreset === 'in_1h') {
    return nowSec + 3600;
  }
  if (options.schedulePreset === 'tomorrow_9am') {
    const dt = new Date(nowMs);
    dt.setDate(dt.getDate() + 1);
    dt.setHours(9, 0, 0, 0);
    return Math.floor(dt.getTime() / 1000);
  }
  return options.scheduleUnixSec > nowSec + 15 ? options.scheduleUnixSec : 0;
}

export function isScheduleExpired(options: ForwardSendOptionsState, nowMs: number = Date.now()): boolean {
  if (options.schedulePreset === 'now') {
    return false;
  }
  if (options.schedulePreset !== 'custom') {
    return false;
  }
  return options.scheduleUnixSec <= Math.floor(nowMs / 1000) + 15;
}

export function targetSupportsSchedule(target: ForwardTarget): boolean {
  if (target.isSecret) {
    return false;
  }
  if (target.isDirectMessagesGroup || target.topicKind === 'directMessages') {
    return false;
  }
  if (target.paidMessageStarCount > 0) {
    return false;
  }
  return true;
}

export function computeForwardCostSummary(
  targets: ForwardTarget[], messageCount: number, hasComment: boolean
): ForwardCostSummary {
  const safeMsgCount: number = Math.max(0, Math.floor(messageCount));
  const commentCount: number = hasComment ? 1 : 0;
  const paidLines: ForwardCostLine[] = [];
  let freeTargetCount: number = 0;
  let totalStars: number = 0;

  for (let i: number = 0; i < targets.length; i++) {
    const t: ForwardTarget = targets[i];
    const unit: number = Math.max(0, Math.floor(t.paidMessageStarCount));
    if (unit <= 0) {
      freeTargetCount++;
      continue;
    }
    const messageStars: number = unit * safeMsgCount;
    const commentStars: number = unit * commentCount;
    const lineTotal: number = messageStars + commentStars;
    totalStars += lineTotal;
    paidLines.push({
      targetKey: t.key,
      targetTitle: forwardTargetDisplayPath(t),
      avatarPath: t.avatarPath,
      initials: t.initials,
      chatId: t.chatId,
      unitStars: unit,
      messageCount: safeMsgCount,
      messageStars,
      commentCount,
      commentStars,
      totalStars: lineTotal
    });
  }

  return {
    paidLines,
    freeTargetCount,
    totalStars,
    hasPaidTargets: paidLines.length > 0 && totalStars > 0
  };
}

export interface TargetPreflightSnapshot {
  targetKey: string;
  allowedForMessages: boolean;
  allowedForComment: boolean;
  deniedMessageReason: string;
  slowModeDelay: number;
  slowModeDelayExpiresIn: number;
  paidMessageStarCount: number;
  priceUnavailable: boolean;
  topicAvailable: boolean;
  isForum?: boolean;
  isDirectMessagesGroup?: boolean;
  canManageDirectMessages?: boolean;
  capabilitiesUnknown?: boolean;
  cannotInitiatePrivateChat?: boolean;
}

export function evaluateForwardPreflight(
  targets: ForwardTarget[],
  snapshots: Map<string, TargetPreflightSnapshot>,
  options: ForwardSendOptionsState,
  hasComment: boolean,
  authorizedUnitPrices: Map<string, number>,
  nowMs: number = Date.now()
): ForwardPreflightIssue[] {
  const issues: ForwardPreflightIssue[] = [];
  const isScheduled: boolean = options.schedulePreset !== 'now';

  if (isScheduled && isScheduleExpired(options, nowMs)) {
    issues.push({
      kind: 'schedule_expired',
      targetKey: '',
      targetTitle: '',
      detail: '',
      waitSeconds: 0,
      oldPrice: 0,
      newPrice: 0
    });
  }

  const hasAuthorizedQuote: boolean = authorizedUnitPrices.size > 0;

  for (let i: number = 0; i < targets.length; i++) {
    const t: ForwardTarget = targets[i];
    const pathTitle: string = forwardTargetDisplayPath(t);
    const snap: TargetPreflightSnapshot | undefined = snapshots.get(t.key);

    // 缺失任一目标的核验快照，或能力未知，一律阻止放行。
    if (snap === undefined || snap.capabilitiesUnknown === true) {
      issues.push({
        kind: 'missing_snapshot',
        targetKey: t.key,
        targetTitle: pathTitle,
        detail: '',
        waitSeconds: 0,
        oldPrice: 0,
        newPrice: 0
      });
      continue;
    }

    // 首次识别失败降级为普通目标、但发送前复核发现属于论坛或管理员受管频道私信时，必须回话题选择，绝不缺 topic_id 发送。
    if (t.topicKind === 'none' &&
      (snap.isForum === true || (snap.isDirectMessagesGroup === true && snap.canManageDirectMessages === true))) {
      issues.push({
        kind: 'needs_topic',
        targetKey: t.key,
        targetTitle: pathTitle,
        detail: '',
        waitSeconds: 0,
        oldPrice: 0,
        newPrice: 0
      });
      continue;
    }

    if (snap.cannotInitiatePrivateChat === true) {
      issues.push({
        kind: 'cannot_initiate',
        targetKey: t.key,
        targetTitle: pathTitle,
        detail: snap.deniedMessageReason,
        waitSeconds: 0,
        oldPrice: 0,
        newPrice: 0
      });
      continue;
    }

    if (!snap.topicAvailable) {
      issues.push({
        kind: 'topic_unavailable',
        targetKey: t.key,
        targetTitle: pathTitle,
        detail: '',
        waitSeconds: 0,
        oldPrice: 0,
        newPrice: 0
      });
      continue;
    }

    if (!snap.allowedForMessages) {
      issues.push({
        kind: 'permission_revoked',
        targetKey: t.key,
        targetTitle: pathTitle,
        detail: snap.deniedMessageReason,
        waitSeconds: 0,
        oldPrice: 0,
        newPrice: 0
      });
      continue;
    }

    if (hasComment && !snap.allowedForComment) {
      issues.push({
        kind: 'comment_permission_denied',
        targetKey: t.key,
        targetTitle: pathTitle,
        detail: '',
        waitSeconds: 0,
        oldPrice: 0,
        newPrice: 0
      });
    }

    const effectivePrice: number = snap.paidMessageStarCount;
    if (snap.priceUnavailable) {
      issues.push({
        kind: 'price_unavailable',
        targetKey: t.key,
        targetTitle: pathTitle,
        detail: '',
        waitSeconds: 0,
        oldPrice: t.paidMessageStarCount,
        newPrice: 0
      });
    } else if (hasAuthorizedQuote) {
      const prev: number = authorizedUnitPrices.get(t.key) ?? 0;
      if (effectivePrice !== prev && (effectivePrice > 0 || prev > 0)) {
        issues.push({
          kind: 'price_changed',
          targetKey: t.key,
          targetTitle: pathTitle,
          detail: '',
          waitSeconds: 0,
          oldPrice: prev,
          newPrice: effectivePrice
        });
      }
    }

    if (isScheduled) {
      const targetWithPrice: ForwardTarget = {
        key: t.key,
        accountEpoch: t.accountEpoch,
        chatId: t.chatId,
        title: t.title,
        avatarPath: t.avatarPath,
        initials: t.initials,
        isSavedMessages: t.isSavedMessages,
        isSecret: t.isSecret,
        isArchived: t.isArchived,
        isForum: snap.isForum === true || t.isForum,
        isDirectMessagesGroup: snap.isDirectMessagesGroup === true || t.isDirectMessagesGroup,
        topicKind: t.topicKind,
        topicId: t.topicId,
        topicTitle: t.topicTitle,
        username: t.username,
        memberCount: t.memberCount,
        slowModeDelay: t.slowModeDelay,
        slowModeDelayExpiresIn: t.slowModeDelayExpiresIn,
        paidMessageStarCount: effectivePrice,
        secretCopyConfirmed: t.secretCopyConfirmed
      };
      if (!targetSupportsSchedule(targetWithPrice)) {
        issues.push({
          kind: 'schedule_incompatible',
          targetKey: t.key,
          targetTitle: pathTitle,
          detail: '',
          waitSeconds: 0,
          oldPrice: 0,
          newPrice: 0
        });
      } else if (hasComment) {
        issues.push({
          kind: 'comment_schedule_incompatible',
          targetKey: t.key,
          targetTitle: pathTitle,
          detail: '',
          waitSeconds: 0,
          oldPrice: 0,
          newPrice: 0
        });
      }
    }

    const waitSec: number = Math.ceil(Math.max(0, snap.slowModeDelayExpiresIn));
    if (waitSec > 0 && !isScheduled) {
      issues.push({
        kind: 'slow_mode',
        targetKey: t.key,
        targetTitle: pathTitle,
        detail: '',
        waitSeconds: waitSec,
        oldPrice: 0,
        newPrice: 0
      });
    }
  }

  return issues;
}

export function createInitialTargetProgress(
  target: ForwardTarget, messageIds: number[], hasComment: boolean, scheduledUnixSec: number
): ForwardTargetProgress {
  return {
    targetKey: target.key,
    chatId: target.chatId,
    topicKind: target.topicKind,
    topicId: target.topicId,
    displayPath: forwardTargetDisplayPath(target),
    avatarPath: target.avatarPath,
    initials: target.initials,
    isSavedMessages: target.isSavedMessages,
    totalMessages: messageIds.length,
    submittedIds: [],
    confirmedIds: [],
    failedIds: [],
    notAttemptedIds: messageIds.slice(),
    uncertainIds: [],
    tempToSourceId: {},
    commentTempId: 0,
    commentStatus: hasComment ? 'pending' : 'none',
    status: 'pending',
    errorMessage: '',
    scheduledUnixSec
  };
}

export function countRetryableMessages(progressList: ForwardTargetProgress[]): number {
  let count: number = 0;
  for (let i: number = 0; i < progressList.length; i++) {
    const p: ForwardTargetProgress = progressList[i];
    if (p.status === 'confirmed' || p.status === 'scheduled') {
      continue;
    }
    // 即使某批超时标为 uncertain，其余明确未开始（notAttemptedIds）或明确失败（failedIds）的条数仍允许用户主动继续，
    // 但绝不重发 uncertainIds。
    count += p.failedIds.length + p.notAttemptedIds.length;
  }
  return count;
}

export function countRetryableComments(progressList: ForwardTargetProgress[]): number {
  let count: number = 0;
  for (let i: number = 0; i < progressList.length; i++) {
    const p: ForwardTargetProgress = progressList[i];
    const mainFinished: boolean = p.failedIds.length === 0 &&
      p.notAttemptedIds.length === 0 && p.uncertainIds.length === 0 &&
      (p.status === 'confirmed' || p.status === 'submitted' || p.status === 'comment_failed');
    if (!mainFinished) {
      continue;
    }
    if (p.commentStatus === 'failed' || p.commentStatus === 'deferred' || p.commentStatus === 'pending') {
      count++;
    }
  }
  return count;
}

export function hasAnyUncertainProgress(progressList: ForwardTargetProgress[]): boolean {
  for (let i: number = 0; i < progressList.length; i++) {
    const p: ForwardTargetProgress = progressList[i];
    if (p.status === 'uncertain' || p.uncertainIds.length > 0 || p.commentStatus === 'uncertain') {
      return true;
    }
  }
  return false;
}

export function hasAnyPendingReceipt(progressList: ForwardTargetProgress[]): boolean {
  for (let i: number = 0; i < progressList.length; i++) {
    const p: ForwardTargetProgress = progressList[i];
    if (p.status === 'submitted' || p.status === 'sending' || p.commentStatus === 'submitted') {
      return true;
    }
  }
  return false;
}

// 只有全部目标明确达到 confirmed 或 scheduled 且附言也已 confirmed/none 才算真正完成。
// 绝不把尚在等待回执的 submitted 混充成已完成并提前关闭面板。
export function hasAllTargetsSucceeded(progressList: ForwardTargetProgress[]): boolean {
  if (progressList.length === 0) {
    return false;
  }
  for (let i: number = 0; i < progressList.length; i++) {
    const p: ForwardTargetProgress = progressList[i];
    if (p.failedIds.length > 0 || p.notAttemptedIds.length > 0 || p.uncertainIds.length > 0) {
      return false;
    }
    const msgDone: boolean = p.status === 'confirmed' || p.status === 'scheduled';
    const commentDone: boolean = p.commentStatus === 'none' || p.commentStatus === 'confirmed';
    if (!msgDone || !commentDone) {
      return false;
    }
  }
  return true;
}
