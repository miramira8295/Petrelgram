import { TdObject, TdRequest, TdError } from '../tdkit/TdTypes';
import {
  ForwardMessagesRequestInput, buildForwardMessagesRequests, buildForwardCommentRequest
} from './forwardMessagesRequest';
import { ForwardTopicKind } from './forwardTargetModel';
import { requestOutcomeUncertain } from './tdRequestTimeout';

export interface ForwardBatchDispatchResult {
  acceptedSourceIds: number[];
  confirmedSourceIds: number[];
  pendingSourceIds: number[];
  failedSourceIds: number[];
  acceptedTempMessageIds: Record<string, number>;
  allConfirmedImmediately: boolean;
}

// 严格判读 TDLib forwardMessages 返回的单条消息：
// 拒绝 null / undefined / id <= 0 / 发送状态已是 messageSendingStateFailed 的项。
export function isAcceptedForwardedMessage(msg: TdObject | null | undefined): boolean {
  if (msg === null || msg === undefined) {
    return false;
  }
  const id: number = (msg['id'] as number | undefined) ?? 0;
  if (id <= 0) {
    return false;
  }
  const sendingState = msg['sending_state'] as TdObject | undefined;
  if (sendingState !== undefined && sendingState !== null) {
    const st: string = (sendingState['@type'] as string | undefined) ?? '';
    if (st === 'messageSendingStateFailed') {
      return false;
    }
  }
  return true;
}

export function isConfirmedForwardedMessage(msg: TdObject | null | undefined): boolean {
  if (!isAcceptedForwardedMessage(msg)) {
    return false;
  }
  const sendingState = msg!['sending_state'] as TdObject | undefined;
  return sendingState === undefined || sendingState === null;
}

export function parseForwardMessagesBatchResult(
  result: TdObject, requestedIds: number[]
): ForwardBatchDispatchResult {
  const sent = (result['messages'] as (TdObject | null)[] | undefined) ?? [];
  const acceptedSourceIds: number[] = [];
  const confirmedSourceIds: number[] = [];
  const pendingSourceIds: number[] = [];
  const failedSourceIds: number[] = [];
  const acceptedTempMessageIds: Record<string, number> = {};
  let allConfirmedImmediately: boolean = true;

  for (let i: number = 0; i < requestedIds.length; i++) {
    const srcId: number = requestedIds[i];
    const msg: TdObject | null | undefined = sent[i];
    if (isAcceptedForwardedMessage(msg)) {
      acceptedSourceIds.push(srcId);
      const outId: number = (msg!['id'] as number | undefined) ?? 0;
      if (isConfirmedForwardedMessage(msg)) {
        confirmedSourceIds.push(srcId);
      } else {
        allConfirmedImmediately = false;
        pendingSourceIds.push(srcId);
        acceptedTempMessageIds[`${outId}`] = srcId;
      }
    } else {
      failedSourceIds.push(srcId);
    }
  }
  return {
    acceptedSourceIds,
    confirmedSourceIds,
    pendingSourceIds,
    failedSourceIds,
    acceptedTempMessageIds,
    allConfirmedImmediately
  };
}

export interface ForwardTargetSendOptions {
  targetKey: string;
  chatId: number;
  topicKind: ForwardTopicKind;
  topicId: number;
  sendCopyOverride?: boolean;
  paidMessageStarCount?: number;
}

export interface ForwardTargetSendOutcome {
  acceptedSourceIds: number[];
  confirmedSourceIds: number[];
  pendingSourceIds: number[];
  failedSourceIds: number[];
  notAttemptedSourceIds: number[];
  uncertainSourceIds: number[];
  tempToSourceId: Record<string, number>;
  allConfirmedImmediately: boolean;
  executedAnyRequest: boolean;
  stopped: boolean;
  isTimeout: boolean;
  errorMessage: string;
}

export interface ForwardCommentSendResult {
  ok: boolean;
  confirmed: boolean;
  uncertain: boolean;
  tempMessageId: number;
  errorMessage: string;
}

// 发送选项属于任务快照；各目标（按 targetKey = account:chat:topicKind:topicId 区分同群多话题）
// 保留未完成批次，重试不重放成功的消息，超时目标禁止盲重试。
export class ForwardSendTask {
  private input: ForwardMessagesRequestInput;
  private pending: Map<string, TdRequest[]> = new Map<string, TdRequest[]>();
  private completedKeys: Set<string> = new Set<string>();
  private uncertain: Set<string> = new Set<string>();
  private uncertainIdsByKey: Map<string, number[]> = new Map<string, number[]>();
  private completedCommentKeys: Set<string> = new Set<string>();
  private uncertainCommentKeys: Set<string> = new Set<string>();

  constructor(input: ForwardMessagesRequestInput) {
    this.input = {
      toChatId: 0,
      fromChatId: input.fromChatId,
      messageIds: input.messageIds.slice(),
      threadRootId: input.threadRootId,
      sendCopy: input.sendCopy,
      removeCaption: input.removeCaption,
      canRemoveCaption: input.canRemoveCaption,
      sourceForumTopicId: input.sourceForumTopicId,
      sourceDirectMessagesTopicId: input.sourceDirectMessagesTopicId,
      albumIdByMessageId: input.albumIdByMessageId,
      silent: input.silent,
      scheduleDate: input.scheduleDate,
      paidMessageStarCount: input.paidMessageStarCount
    };
  }

  private legacyKey(chatId: number): string {
    return `legacy:${chatId}`;
  }

  hasUncertain(): boolean { return this.uncertain.size > 0 || this.uncertainCommentKeys.size > 0; }

  isTargetUncertain(key: string): boolean { return this.uncertain.has(key); }

  isTargetCompleted(key: string): boolean { return this.completedKeys.has(key); }

  isCommentCompletedOrUncertain(key: string): boolean {
    return this.completedCommentKeys.has(key) || this.uncertainCommentKeys.has(key);
  }

  markCommentFailedFromReceipt(key: string): void {
    this.completedCommentKeys.delete(key);
    this.uncertainCommentKeys.delete(key);
  }

  sourceChatId(): number { return this.input.fromChatId; }

  remainingMessageIds(chatId: number): number[] {
    return this.remainingMessageIdsForKey(this.legacyKey(chatId));
  }

  remainingMessageIdsForKey(key: string): number[] {
    if (this.completedKeys.has(key)) { return []; }
    const batches: TdRequest[] | undefined = this.pending.get(key);
    if (batches === undefined) { return this.input.messageIds.slice(); }
    const ids: number[] = [];
    for (const batch of batches) { ids.push(...(batch['message_ids'] as number[])); }
    return ids;
  }

  // 当异步回执 updateMessageSendFailed 报告某批中的源消息失败时，将其同步回待重试队列，
  // 防止重试时因 completedKeys 仍为 true 而发空请求却被误升为 confirmed。
  requeueFailedFromReceipt(
    target: ForwardTargetSendOptions,
    failedSourceIds: number[]
  ): void {
    const key: string = target.targetKey;
    const clean: number[] = failedSourceIds.filter((id: number): boolean => id > 0);
    if (clean.length === 0) {
      return;
    }
    this.completedKeys.delete(key);
    const existingBatches: TdRequest[] = this.pending.get(key) ?? [];
    const existingSet: Set<number> = new Set<number>();
    for (let i: number = 0; i < existingBatches.length; i++) {
      const ids: number[] = existingBatches[i]['message_ids'] as number[];
      for (let j: number = 0; j < ids.length; j++) {
        existingSet.add(ids[j]);
      }
    }
    const toAdd: number[] = clean.filter((id: number): boolean => !existingSet.has(id));
    if (toAdd.length === 0) {
      return;
    }
    const effectiveCopy: boolean = target.sendCopyOverride !== undefined
      ? target.sendCopyOverride : this.input.sendCopy;
    const extraBatches: TdRequest[] = buildForwardMessagesRequests({
      toChatId: target.chatId,
      fromChatId: this.input.fromChatId,
      messageIds: toAdd,
      threadRootId: this.input.threadRootId,
      sendCopy: effectiveCopy,
      removeCaption: this.input.removeCaption,
      canRemoveCaption: this.input.canRemoveCaption,
      targetTopicKind: target.topicKind,
      targetTopicId: target.topicId,
      sourceForumTopicId: this.input.sourceForumTopicId,
      sourceDirectMessagesTopicId: this.input.sourceDirectMessagesTopicId,
      albumIdByMessageId: this.input.albumIdByMessageId,
      silent: this.input.silent,
      scheduleDate: this.input.scheduleDate,
      paidMessageStarCount: target.paidMessageStarCount ?? this.input.paidMessageStarCount
    });
    this.pending.set(key, existingBatches.concat(extraBatches));
  }

  // 兼容既有单测（ShareWorkflow.test.ets / test-viewer-forward.mjs）的简洁接口。
  async send(chatId: number, port: (request: TdRequest) => Promise<TdObject>,
    active: () => boolean = (): boolean => true): Promise<void> {
    const key: string = this.legacyKey(chatId);
    if (this.uncertain.has(key)) {
      throw new TdError(-1, 'send result unknown');
    }
    const outcome: ForwardTargetSendOutcome = await this.sendForTarget({
      targetKey: key,
      chatId,
      topicKind: 'none',
      topicId: 0
    }, port, active);
    if (outcome.isTimeout) {
      throw new TdError(-1, outcome.errorMessage !== '' ? outcome.errorMessage : 'send result unknown');
    }
    if (outcome.stopped) {
      throw new Error('forward session ended');
    }
    if (outcome.failedSourceIds.length > 0 || outcome.notAttemptedSourceIds.length > 0 || outcome.errorMessage !== '') {
      throw new Error(outcome.errorMessage !== '' ? outcome.errorMessage : 'some messages were not forwarded');
    }
  }

  // 完整多话题、逐条结果、逐批即时回执登记、支持中途停止与星币单价覆盖的发送入口。
  async sendForTarget(
    target: ForwardTargetSendOptions,
    port: (request: TdRequest) => Promise<TdObject>,
    active: () => boolean = (): boolean => true,
    onBatchDispatched?: (batch: ForwardBatchDispatchResult) => void
  ): Promise<ForwardTargetSendOutcome> {
    const key: string = target.targetKey;
    // 若该目标已完成且无剩余待发批次，直接返回 executedAnyRequest = false，避免误升状态。
    if (this.completedKeys.has(key)) {
      return {
        acceptedSourceIds: [], confirmedSourceIds: [], pendingSourceIds: [],
        failedSourceIds: [], notAttemptedSourceIds: [], uncertainSourceIds: [],
        tempToSourceId: {}, allConfirmedImmediately: false,
        executedAnyRequest: false, stopped: false, isTimeout: false, errorMessage: ''
      };
    }

    let batches: TdRequest[] | undefined = this.pending.get(key);
    if (batches === undefined) {
      if (this.uncertain.has(key)) {
        return {
          acceptedSourceIds: [], confirmedSourceIds: [], pendingSourceIds: [],
          failedSourceIds: [], notAttemptedSourceIds: [],
          uncertainSourceIds: (this.uncertainIdsByKey.get(key) ?? []).slice(),
          tempToSourceId: {}, allConfirmedImmediately: false,
          executedAnyRequest: false, stopped: false, isTimeout: true, errorMessage: 'send result unknown'
        };
      }
      const effectiveCopy: boolean = target.sendCopyOverride !== undefined
        ? target.sendCopyOverride : this.input.sendCopy;
      const input: ForwardMessagesRequestInput = {
        toChatId: target.chatId,
        fromChatId: this.input.fromChatId,
        messageIds: this.input.messageIds,
        threadRootId: this.input.threadRootId,
        sendCopy: effectiveCopy,
        removeCaption: this.input.removeCaption,
        canRemoveCaption: this.input.canRemoveCaption,
        targetTopicKind: target.topicKind,
        targetTopicId: target.topicId,
        sourceForumTopicId: this.input.sourceForumTopicId,
        sourceDirectMessagesTopicId: this.input.sourceDirectMessagesTopicId,
        albumIdByMessageId: this.input.albumIdByMessageId,
        silent: this.input.silent,
        scheduleDate: this.input.scheduleDate,
        paidMessageStarCount: target.paidMessageStarCount ?? this.input.paidMessageStarCount
      };
      batches = buildForwardMessagesRequests(input);
      this.pending.set(key, batches);
    } else {
      // 重试/续发时同步最新星币单价（含降价为 0 或涨价后重新授权的新单价）。
      if (target.paidMessageStarCount !== undefined) {
        const starVal: number = Math.max(0, Math.floor(target.paidMessageStarCount));
        for (let i: number = 0; i < batches.length; i++) {
          const existingOpt = batches[i]['options'] as TdObject | undefined;
          if (starVal > 0) {
            const opt: TdObject = existingOpt !== undefined ? existingOpt :
              ({ '@type': 'messageSendOptions', 'disable_notification': this.input.silent === true } as TdObject);
            opt['paid_message_star_count'] = starVal;
            batches[i]['options'] = opt;
          } else if (existingOpt !== undefined && existingOpt['paid_message_star_count'] !== undefined) {
            const rebuilt: TdObject = { '@type': 'messageSendOptions' };
            rebuilt['disable_notification'] = existingOpt['disable_notification'] === true;
            if (existingOpt['scheduling_state'] !== undefined) {
              rebuilt['scheduling_state'] = existingOpt['scheduling_state'];
            }
            batches[i]['options'] = rebuilt;
          }
        }
      }
    }

    if (batches.length === 0) {
      return {
        acceptedSourceIds: [], confirmedSourceIds: [], pendingSourceIds: [],
        failedSourceIds: [], notAttemptedSourceIds: [],
        uncertainSourceIds: (this.uncertainIdsByKey.get(key) ?? []).slice(),
        tempToSourceId: {}, allConfirmedImmediately: false,
        executedAnyRequest: false, stopped: false, isTimeout: this.uncertain.has(key),
        errorMessage: this.uncertain.has(key) ? 'send result unknown' : ''
      };
    }

    const acceptedSourceIds: number[] = [];
    const confirmedSourceIds: number[] = [];
    const pendingSourceIds: number[] = [];
    const failedSourceIds: number[] = [];
    const tempToSourceId: Record<string, number> = {};
    let allConfirmedImmediately: boolean = true;
    let executedAnyRequest: boolean = false;

    while (batches.length > 0) {
      if (!active()) {
        return {
          acceptedSourceIds,
          confirmedSourceIds,
          pendingSourceIds,
          failedSourceIds,
          notAttemptedSourceIds: this.remainingMessageIdsForKey(key),
          uncertainSourceIds: [],
          tempToSourceId,
          allConfirmedImmediately,
          executedAnyRequest,
          stopped: true,
          isTimeout: false,
          errorMessage: 'forward session ended'
        };
      }
      const request: TdRequest = batches[0];
      const ids: number[] = (request['message_ids'] as number[]).slice();
      executedAnyRequest = true;
      try {
        const result: TdObject = await port(request);
        const parsed: ForwardBatchDispatchResult = parseForwardMessagesBatchResult(result, ids);
        for (let i: number = 0; i < parsed.acceptedSourceIds.length; i++) {
          acceptedSourceIds.push(parsed.acceptedSourceIds[i]);
        }
        for (let i: number = 0; i < parsed.confirmedSourceIds.length; i++) {
          confirmedSourceIds.push(parsed.confirmedSourceIds[i]);
        }
        for (let i: number = 0; i < parsed.pendingSourceIds.length; i++) {
          pendingSourceIds.push(parsed.pendingSourceIds[i]);
        }
        const tempKeys: string[] = Object.keys(parsed.acceptedTempMessageIds);
        for (let i: number = 0; i < tempKeys.length; i++) {
          tempToSourceId[tempKeys[i]] = parsed.acceptedTempMessageIds[tempKeys[i]];
        }
        if (!parsed.allConfirmedImmediately) {
          allConfirmedImmediately = false;
        }
        // 每批返回立即回调登记临时 ID 与当场确认项，避免第 2 批等待期间丢掉第 1 批的早期回执！
        if (onBatchDispatched !== undefined) {
          onBatchDispatched(parsed);
        }
        if (parsed.failedSourceIds.length > 0) {
          request['message_ids'] = parsed.failedSourceIds;
          for (let i: number = 0; i < parsed.failedSourceIds.length; i++) {
            failedSourceIds.push(parsed.failedSourceIds[i]);
          }
          const remainingAfterFirst: number[] = [];
          for (let b: number = 1; b < batches.length; b++) {
            remainingAfterFirst.push(...(batches[b]['message_ids'] as number[]));
          }
          return {
            acceptedSourceIds,
            confirmedSourceIds,
            pendingSourceIds,
            failedSourceIds,
            notAttemptedSourceIds: remainingAfterFirst,
            uncertainSourceIds: [],
            tempToSourceId,
            allConfirmedImmediately,
            executedAnyRequest,
            stopped: false,
            isTimeout: false,
            errorMessage: 'some messages were not forwarded'
          };
        }
        batches.shift();
      } catch (error) {
        const tdErr = error as TdError;
        const msg: string = tdErr.message ?? 'forward failed';
        const uncertainNow: boolean = tdErr.code === -1 || requestOutcomeUncertain(msg);
        if (uncertainNow) {
          // 仅把当前超时批次移入 uncertain（禁止重发），后续尚未开始的批次留在 pending，
          // 允许用户核对后显式选择继续未开始批次。
          batches.shift();
          this.uncertain.add(key);
          const prevUncertain: number[] = this.uncertainIdsByKey.get(key) ?? [];
          this.uncertainIdsByKey.set(key, prevUncertain.concat(ids));
          const rest: number[] = [];
          for (let b: number = 0; b < batches.length; b++) {
            rest.push(...(batches[b]['message_ids'] as number[]));
          }
          return {
            acceptedSourceIds,
            confirmedSourceIds,
            pendingSourceIds,
            failedSourceIds,
            notAttemptedSourceIds: rest,
            uncertainSourceIds: ids,
            tempToSourceId,
            allConfirmedImmediately: false,
            executedAnyRequest,
            stopped: false,
            isTimeout: true,
            errorMessage: msg
          };
        }
        const rest: number[] = [];
        for (let b: number = 1; b < batches.length; b++) {
          rest.push(...(batches[b]['message_ids'] as number[]));
        }
        return {
          acceptedSourceIds,
          confirmedSourceIds,
          pendingSourceIds,
          failedSourceIds: ids,
          notAttemptedSourceIds: rest,
          uncertainSourceIds: [],
          tempToSourceId,
          allConfirmedImmediately,
          executedAnyRequest,
          stopped: false,
          isTimeout: false,
          errorMessage: msg
        };
      }
    }

    if (!this.uncertain.has(key)) {
      this.completedKeys.add(key);
    }
    return {
      acceptedSourceIds,
      confirmedSourceIds,
      pendingSourceIds,
      failedSourceIds: [],
      notAttemptedSourceIds: [],
      uncertainSourceIds: [],
      tempToSourceId,
      allConfirmedImmediately,
      executedAnyRequest,
      stopped: false,
      isTimeout: false,
      errorMessage: ''
    };
  }

  // 发送独立附言消息（每个目标独立追踪已完成/不确定状态，绝不重复发送已提交/已确认的附言；超时标为 uncertain）。
  async sendCommentForTarget(
    target: ForwardTargetSendOptions,
    commentText: string,
    port: (request: TdRequest) => Promise<TdObject>
  ): Promise<ForwardCommentSendResult> {
    const key: string = target.targetKey;
    if (this.completedCommentKeys.has(key)) {
      return { ok: true, confirmed: true, uncertain: false, tempMessageId: 0, errorMessage: '' };
    }
    if (this.uncertainCommentKeys.has(key)) {
      return { ok: false, confirmed: false, uncertain: true, tempMessageId: 0, errorMessage: 'comment result unknown' };
    }
    // 转回源会话且未显式选新话题时，附言与原消息保持同一论坛/频道私信话题归属。
    let effectiveTopicKind: ForwardTopicKind = target.topicKind;
    let effectiveTopicId: number = target.topicId;
    if (effectiveTopicKind === 'none' && target.chatId === this.input.fromChatId) {
      if ((this.input.sourceForumTopicId ?? 0) > 0) {
        effectiveTopicKind = 'forum';
        effectiveTopicId = this.input.sourceForumTopicId ?? 0;
      } else if ((this.input.sourceDirectMessagesTopicId ?? 0) !== 0) {
        effectiveTopicKind = 'directMessages';
        effectiveTopicId = this.input.sourceDirectMessagesTopicId ?? 0;
      }
    }
    const req: TdRequest | null = buildForwardCommentRequest(
      target.chatId,
      commentText,
      effectiveTopicKind,
      effectiveTopicId,
      this.input.silent === true,
      this.input.scheduleDate ?? 0,
      target.paidMessageStarCount ?? this.input.paidMessageStarCount ?? 0
    );
    if (req === null) {
      return { ok: true, confirmed: true, uncertain: false, tempMessageId: 0, errorMessage: '' };
    }
    try {
      const res: TdObject = await port(req);
      if (!isAcceptedForwardedMessage(res)) {
        return { ok: false, confirmed: false, uncertain: false, tempMessageId: 0, errorMessage: 'comment rejected' };
      }
      const id: number = (res['id'] as number | undefined) ?? 0;
      const confirmed: boolean = isConfirmedForwardedMessage(res);
      this.completedCommentKeys.add(key);
      return { ok: true, confirmed, uncertain: false, tempMessageId: confirmed ? 0 : id, errorMessage: '' };
    } catch (error) {
      const tdErr = error as TdError;
      const msg: string = tdErr.message ?? 'comment failed';
      const isUncertain: boolean = tdErr.code === -1 || requestOutcomeUncertain(msg);
      if (isUncertain) {
        this.uncertainCommentKeys.add(key);
      }
      return {
        ok: false,
        confirmed: false,
        uncertain: isUncertain,
        tempMessageId: 0,
        errorMessage: msg
      };
    }
  }
}
