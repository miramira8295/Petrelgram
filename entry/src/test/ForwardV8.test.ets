import { describe, expect, it } from '@ohos/hypium';
import { TdObject, TdRequest, TdError } from '../main/ets/tdkit/TdTypes';
import {
  ForwardTarget, ForwardSendOptionsState, TargetPreflightSnapshot,
  buildForwardPriceQuote, computeForwardCostSummary, countRetryableComments, countRetryableMessages,
  createInitialTargetProgress, evaluateForwardPreflight, forwardSheetGridColumns,
  forwardTargetDisplayPath, forwardTargetKey, hasAllTargetsSucceeded, isPriceQuoteStillValid,
  targetSupportsSchedule
} from '../main/ets/util/forwardTargetModel';
import {
  buildForwardCommentRequest, buildForwardMessagesRequests, isUnsupportedForwardCommentThread,
  sliceForwardMessageBatches
} from '../main/ets/util/forwardMessagesRequest';
import {
  ForwardBatchDispatchResult, ForwardSendTask, ForwardTargetSendOptions, isAcceptedForwardedMessage,
  isConfirmedForwardedMessage, parseForwardMessagesBatchResult
} from '../main/ets/util/forwardSendTask';
import { inspectForwardChat } from '../main/ets/services/ForwardTargetInspector';
import { verifyForwardSources } from '../main/ets/services/ForwardSourceVerifier';
import { localRowsPaged } from '../main/ets/util/shareSearch';
import { ChatEntry } from '../main/ets/store/ChatEntry';

function mkTarget(
  chatId: number, title: string, topicKind: 'none' | 'forum' | 'directMessages' = 'none',
  topicId: number = 0, topicTitle: string = '', paidStars: number = 0, isSecret: boolean = false
): ForwardTarget {
  return {
    key: forwardTargetKey(1, chatId, topicKind, topicId),
    accountEpoch: 1,
    chatId,
    title,
    avatarPath: '',
    initials: title.slice(0, 1),
    isSavedMessages: false,
    isSecret,
    isArchived: false,
    isForum: topicKind === 'forum',
    isDirectMessagesGroup: topicKind === 'directMessages',
    topicKind,
    topicId,
    topicTitle,
    username: '',
    memberCount: 0,
    slowModeDelay: 0,
    slowModeDelayExpiresIn: 0,
    paidMessageStarCount: paidStars,
    secretCopyConfirmed: false
  };
}

function fakeChatEntry(id: number, title: string, date: number): ChatEntry {
  return {
    id, revision: 1, title, isMuted: false, usesDefaultMute: false,
    unreadCount: 0, unreadMentionCount: 0, rawUnreadCount: 0, lastReadInboxId: 0,
    lastMessageText: '', lastMessageThumb: '', lastMessageDate: date, lastMessageId: 0,
    lastSenderName: '', photoFileId: 0, avatarPath: '', initials: title.slice(0, 1),
    autoDeleteTime: 0, kind: 'private', isMarkedUnread: false, actionBar: '',
    actionBarCanUnarchive: false, canDeleteOnlyForSelf: false, canDeleteForAllUsers: false,
    isSavedMessages: false, background: null, themeName: '', liveGroupCallId: 0,
    isLive: false, isRtmpLive: false
  };
}

export default function forwardV8Test(): void {
  describe('ForwardV8', (): void => {
    it('distinguishes_multi_topic_targets_and_computes_responsive_columns', 0, (): void => {
      const t1 = mkTarget(-1001, '北岸摄影社', 'forum', 10, '周末外拍');
      const t2 = mkTarget(-1001, '北岸摄影社', 'forum', 20, '作品分享');
      expect(t1.key === t2.key).assertFalse();
      expect(forwardTargetDisplayPath(t1)).assertEqual('北岸摄影社 › 周末外拍');
      expect(forwardTargetDisplayPath(t2)).assertEqual('北岸摄影社 › 作品分享');
      expect(forwardSheetGridColumns(350)).assertEqual(3);
      expect(forwardSheetGridColumns(402)).assertEqual(4);
      expect(forwardSheetGridColumns(500)).assertEqual(5);
    });

    it('preserves_album_boundaries_when_splitting_over_100_messages', 0, (): void => {
      const ids: number[] = [];
      const albumMap: Record<number, string> = {};
      for (let i: number = 1; i <= 105; i++) {
        ids.push(i);
        if (i >= 99 && i <= 102) {
          albumMap[i] = 'album_99_102';
        }
      }
      const chunks: number[][] = sliceForwardMessageBatches(ids, albumMap);
      expect(chunks.length).assertEqual(2);
      expect(chunks[0].length).assertEqual(98);
      expect(chunks[1][0]).assertEqual(99);
      expect(chunks[1].length).assertEqual(7);
    });

    it('rejects_null_and_failed_sending_state_entries_strictly', 0, (): void => {
      const failedState: TdObject = { '@type': 'messageSendingStateFailed' };
      const pendingState: TdObject = { '@type': 'messageSendingStatePending' };
      const failedMsg: TdObject = { '@type': 'message', 'id': 501, 'sending_state': failedState };
      const pendingMsg: TdObject = { '@type': 'message', 'id': 502, 'sending_state': pendingState };
      const okMsg: TdObject = { '@type': 'message', 'id': 503 };
      expect(isAcceptedForwardedMessage(null)).assertFalse();
      expect(isAcceptedForwardedMessage(failedMsg)).assertFalse();
      expect(isAcceptedForwardedMessage(pendingMsg)).assertTrue();
      expect(isConfirmedForwardedMessage(pendingMsg)).assertFalse();
      expect(isConfirmedForwardedMessage(okMsg)).assertTrue();

      const parsed = parseForwardMessagesBatchResult(
        { '@type': 'messages', 'messages': [null, failedMsg, pendingMsg, okMsg] } as TdObject,
        [1, 2, 3, 4]
      );
      expect(parsed.acceptedSourceIds.join(',')).assertEqual('3,4');
      expect(parsed.failedSourceIds.join(',')).assertEqual('1,2');
      expect(parsed.allConfirmedImmediately).assertFalse();
      expect(parsed.acceptedTempMessageIds['502']).assertEqual(3);
    });

    it('computes_paid_stars_and_evaluates_preflight_conflicts', 0, (): void => {
      const paid = mkTarget(101, '乔安', 'none', 0, '', 5);
      const free = mkTarget(102, '陈屿', 'none', 0, '', 0);
      const cost5 = computeForwardCostSummary([paid, free], 3, true);
      expect(cost5.totalStars).assertEqual(20);
      expect(cost5.freeTargetCount).assertEqual(1);
      expect(cost5.paidLines[0].messageStars).assertEqual(15);
      expect(cost5.paidLines[0].commentStars).assertEqual(5);

      const authPrices: Map<string, number> = new Map<string, number>([[paid.key, 5]]);
      const snaps: Map<string, TargetPreflightSnapshot> = new Map<string, TargetPreflightSnapshot>();
      snaps.set(paid.key, {
        targetKey: paid.key, allowedForMessages: true, allowedForComment: true,
        deniedMessageReason: '', slowModeDelay: 0, slowModeDelayExpiresIn: 0,
        paidMessageStarCount: 8, priceUnavailable: false, topicAvailable: true
      });
      snaps.set(free.key, {
        targetKey: free.key, allowedForMessages: true, allowedForComment: false,
        deniedMessageReason: '', slowModeDelay: 60, slowModeDelayExpiresIn: 42,
        paidMessageStarCount: 0, priceUnavailable: false, topicAvailable: true
      });
      const opts: ForwardSendOptionsState = { silent: false, schedulePreset: 'now', scheduleUnixSec: 0 };
      const issues = evaluateForwardPreflight([paid, free], snaps, opts, true, authPrices);
      expect(issues.some((it): boolean => it.kind === 'price_changed' && it.newPrice === 8)).assertTrue();
      expect(issues.some((it): boolean => it.kind === 'comment_permission_denied')).assertTrue();
      expect(issues.some((it): boolean => it.kind === 'slow_mode' && it.waitSeconds === 42)).assertTrue();

      const secret = mkTarget(200, '苏弥', 'none', 0, '', 0, true);
      expect(targetSupportsSchedule(secret)).assertFalse();
      expect(targetSupportsSchedule(paid)).assertFalse();
    });

    it('verifies_source_permissions_separating_partial_blocked_and_scheduled', 0, async (): Promise<void> => {
      const port = async (req: TdRequest): Promise<TdObject> => {
        if (req['@type'] === 'getMessages') {
          const textC: TdObject = { '@type': 'messageText', 'text': { '@type': 'formattedText', 'text': 'hi' } as TdObject };
          const schedState: TdObject = { '@type': 'messageSchedulingStateSendAtDate', 'send_date': 9999999999 };
          return {
            '@type': 'messages',
            'messages': [
              { '@type': 'message', 'id': 1, 'content': textC } as TdObject,
              { '@type': 'message', 'id': 2, 'content': textC } as TdObject,
              { '@type': 'message', 'id': 3, 'content': textC, 'scheduling_state': schedState } as TdObject
            ]
          };
        }
        const mid: number = req['message_id'] as number;
        return {
          '@type': 'messageProperties',
          'can_be_forwarded': mid === 1,
          'can_be_copied': mid === 1,
          'can_be_copied_to_secret_chat': false,
          'can_get_link': mid === 1
        };
      };
      const res = await verifyForwardSources(port, -100, [1, 2, 3]);
      expect(res.status).assertEqual('partial');
      expect(res.forwardableIds.join(',')).assertEqual('1');
      expect(res.blockedItems.length).assertEqual(2);
      expect(res.blockedItems[1].blockReason).assertEqual('scheduled');
    });

    it('pages_local_search_beyond_50_to_prevent_false_empty', 0, (): void => {
      const entries: ChatEntry[] = [];
      for (let i: number = 1; i <= 55; i++) {
        entries.push(fakeChatEntry(i, `林夏 ${i}`, 1000 - i));
      }
      const p1 = localRowsPaged(entries, '林夏', 0, 50);
      expect(p1.rows.length).assertEqual(50);
      expect(p1.hasMore).assertTrue();
      expect(p1.totalMatches).assertEqual(55);
      const p2 = localRowsPaged(entries, '林夏', 50, 50);
      expect(p2.rows.length).assertEqual(5);
      expect(p2.hasMore).assertFalse();
    });

    it('supports_multi_topic_independent_progress_and_comment_only_retry', 0, async (): Promise<void> => {
      const task = new ForwardSendTask({
        toChatId: 0, fromChatId: 10, messageIds: [1, 2], threadRootId: 0,
        sendCopy: false, removeCaption: false, canRemoveCaption: false,
        silent: true, scheduleDate: 0, paidMessageStarCount: 0
      });
      const topicsSeen: number[] = [];
      const port = async (req: TdRequest): Promise<TdObject> => {
        if (req['@type'] === 'forwardMessages') {
          const topic = req['topic_id'] as TdObject | undefined;
          topicsSeen.push((topic?.['forum_topic_id'] as number | undefined) ?? 0);
          return {
            '@type': 'messages',
            'messages': [{ '@type': 'message', 'id': 901 } as TdObject, { '@type': 'message', 'id': 902 } as TdObject]
          };
        }
        return { '@type': 'message', 'id': 999 };
      };
      const r1 = await task.sendForTarget({ targetKey: '1:-100:forum:11', chatId: -100, topicKind: 'forum', topicId: 11 }, port);
      const r2 = await task.sendForTarget({ targetKey: '1:-100:forum:22', chatId: -100, topicKind: 'forum', topicId: 22 }, port);
      expect(r1.acceptedSourceIds.length).assertEqual(2);
      expect(r2.acceptedSourceIds.length).assertEqual(2);
      expect(topicsSeen.join(',')).assertEqual('11,22');

      const commentReq = buildForwardCommentRequest(-100, '补充说明', 'forum', 11, true, 0, 5);
      expect(commentReq !== null).assertTrue();
      expect(((commentReq!['topic_id'] as TdObject)['forum_topic_id'] as number)).assertEqual(11);
      expect(((commentReq!['options'] as TdObject)['paid_message_star_count'] as number)).assertEqual(5);

      const t = mkTarget(-100, '北岸', 'forum', 11, '外拍');
      const prog = createInitialTargetProgress(t, [1, 2], true, 0);
      prog.status = 'comment_failed';
      prog.notAttemptedIds = [];
      prog.commentStatus = 'failed';
      expect(countRetryableMessages([prog])).assertEqual(0);
      expect(countRetryableComments([prog])).assertEqual(1);
    });

    it('emits_options_on_forwardMessages_requests_when_silent_or_scheduled', 0, (): void => {
      const reqs = buildForwardMessagesRequests({
        toChatId: 20, fromChatId: 10, messageIds: [1], threadRootId: 0,
        sendCopy: false, removeCaption: false, canRemoveCaption: false,
        silent: true, scheduleDate: 1900000000, paidMessageStarCount: 5
      });
      expect(reqs.length).assertEqual(1);
      const opts = reqs[0]['options'] as TdObject;
      expect(opts['disable_notification']).assertTrue();
      expect((opts['scheduling_state'] as TdObject)['send_date']).assertEqual(1900000000);
      expect(opts['paid_message_star_count']).assertEqual(5);
    });

    it('blocks_missing_snapshot_forum_downgrade_schedule_expiry_and_price_drift', 0, (): void => {
      const t1 = mkTarget(101, '甲', 'none', 0, '', 5);
      const t2 = mkTarget(202, '乙', 'none', 0, '', 0);
      const optsNow: ForwardSendOptionsState = { silent: false, schedulePreset: 'now', scheduleUnixSec: 0 };

      // 1. 缺失快照一律阻止放行
      const emptySnaps = new Map<string, TargetPreflightSnapshot>();
      const missIssues = evaluateForwardPreflight([t1], emptySnaps, optsNow, false, new Map<string, number>());
      expect(missIssues.some((it): boolean => it.kind === 'missing_snapshot')).assertTrue();

      // 2. 首次查论坛失败降级、复核确认为论坛：阻止缺 topic_id 发送，返回 needs_topic
      const forumSnap = new Map<string, TargetPreflightSnapshot>();
      forumSnap.set(t1.key, {
        targetKey: t1.key, allowedForMessages: true, allowedForComment: true,
        deniedMessageReason: '', slowModeDelay: 0, slowModeDelayExpiresIn: 0,
        paidMessageStarCount: 0, priceUnavailable: false, topicAvailable: true,
        isForum: true, isDirectMessagesGroup: false, canManageDirectMessages: false,
        capabilitiesUnknown: false, cannotInitiatePrivateChat: false
      });
      const forumIssues = evaluateForwardPreflight([t1], forumSnap, optsNow, false, new Map<string, number>());
      expect(forumIssues.some((it): boolean => it.kind === 'needs_topic')).assertTrue();

      // 3. 自定义定时在预检耗时后不足 15 秒：报 schedule_expired，绝不静默立即发送
      const optsExp: ForwardSendOptionsState = { silent: false, schedulePreset: 'custom', scheduleUnixSec: 1700000040 };
      const okSnap = new Map<string, TargetPreflightSnapshot>();
      okSnap.set(t2.key, {
        targetKey: t2.key, allowedForMessages: true, allowedForComment: true,
        deniedMessageReason: '', slowModeDelay: 0, slowModeDelayExpiresIn: 0,
        paidMessageStarCount: 0, priceUnavailable: false, topicAvailable: true
      });
      const expIssues = evaluateForwardPreflight([t2], okSnap, optsExp, false, new Map<string, number>(), 1700000026 * 1000);
      expect(expIssues.some((it): boolean => it.kind === 'schedule_expired')).assertTrue();

      // 4. 逐目标报价快照校验：单价 5→8 或原本免费变 9 星均必须失效重确认
      const summaryBefore = computeForwardCostSummary([t1, t2], 3, true);
      expect(summaryBefore.totalStars).assertEqual(20);
      const quote = buildForwardPriceQuote(1, [t1, t2], 3, true, summaryBefore);
      expect(isPriceQuoteStillValid(quote, 1, [t1, t2], 3, true, summaryBefore)).assertTrue();

      const t1Raised = mkTarget(101, '甲', 'none', 0, '', 8);
      const summaryRaised = computeForwardCostSummary([t1Raised, t2], 3, true);
      expect(isPriceQuoteStillValid(quote, 1, [t1Raised, t2], 3, true, summaryRaised)).assertFalse();

      const t2NewFee = mkTarget(202, '乙', 'none', 0, '', 9);
      const summarySecondFee = computeForwardCostSummary([t1, t2NewFee], 3, true);
      expect(isPriceQuoteStillValid(quote, 1, [t1, t2NewFee], 3, true, summarySecondFee)).assertFalse();

      // 5. 普通评论串转发被明确拦截
      expect(isUnsupportedForwardCommentThread(21, 21, 456, 0, 0)).assertTrue();
      expect(isUnsupportedForwardCommentThread(21, 21, 0, 456, 0)).assertFalse();
    });

    it('prefers_user_actual_paid_stars_and_admin_channel_dm_and_unknown_supergroup', 0, async (): Promise<void> => {
      // 免收费 0 星应覆盖通用价 5 星
      const exemptPort = async (req: TdRequest): Promise<TdObject> => {
        if (req['@type'] === 'getChat') {
          return { '@type': 'chat', 'id': 10, 'title': 'Alice', 'paid_message_star_count': 5,
            'type': { '@type': 'chatTypePrivate', 'user_id': 10 } as TdObject };
        }
        if (req['@type'] === 'getUser') {
          return { '@type': 'user', 'id': 10, 'paid_message_star_count': 5 };
        }
        if (req['@type'] === 'getUserFullInfo') {
          return { '@type': 'userFullInfo', 'outgoing_paid_message_star_count': 0 };
        }
        return {};
      };
      const exemptCaps = await inspectForwardChat(exemptPort, 10, 999);
      expect(exemptCaps.paidMessageStarCount).assertEqual(0);

      // 非管理员频道私信群：canManageDirectMessages 必须为 false
      const nonAdminDmPort = async (req: TdRequest): Promise<TdObject> => {
        if (req['@type'] === 'getChat') {
          return { '@type': 'chat', 'id': -500, 'title': 'Channel DM',
            'type': { '@type': 'chatTypeSupergroup', 'supergroup_id': 500 } as TdObject };
        }
        if (req['@type'] === 'getSupergroup') {
          return { '@type': 'supergroup', 'id': 500, 'is_direct_messages_group': true,
            'is_administered_direct_messages_group': false };
        }
        return {};
      };
      const dmCaps = await inspectForwardChat(nonAdminDmPort, -500, 999);
      expect(dmCaps.isDirectMessagesGroup).assertTrue();
      expect(dmCaps.canManageDirectMessages).assertFalse();

      // getSupergroup 失败标为 capabilitiesUnknown = true
      const sgFailPort = async (req: TdRequest): Promise<TdObject> => {
        if (req['@type'] === 'getChat') {
          return { '@type': 'chat', 'id': -600, 'title': 'Unknown Forum',
            'type': { '@type': 'chatTypeSupergroup', 'supergroup_id': 600 } as TdObject };
        }
        throw new Error('network error');
      };
      const unknownCaps = await inspectForwardChat(sgFailPort, -600, 999);
      expect(unknownCaps.capabilitiesUnknown).assertTrue();
    });

    it('handles_mixed_batch_early_dispatch_receipt_requeue_101_timeout_and_comment_timeout', 0, async (): Promise<void> => {
      // 1. 同批 1 条当场确认 + 1 条 pending 分离记录
      const mixedParsed = parseForwardMessagesBatchResult({
        '@type': 'messages',
        'messages': [
          { '@type': 'message', 'id': 1001 } as TdObject,
          { '@type': 'message', 'id': 2002, 'sending_state': { '@type': 'messageSendingStatePending' } as TdObject } as TdObject
        ]
      }, [1, 2]);
      expect(mixedParsed.confirmedSourceIds.join(',')).assertEqual('1');
      expect(mixedParsed.pendingSourceIds.join(',')).assertEqual('2');
      expect(mixedParsed.acceptedTempMessageIds['2002']).assertEqual(2);

      // 2. 101 条：第 1 批超时标 uncertain，第 2 批（101）保留为 notAttempted 且可单独续发
      const ids101: number[] = [];
      for (let i: number = 1; i <= 101; i++) { ids101.push(i); }
      const task101 = new ForwardSendTask({
        toChatId: 0, fromChatId: 10, messageIds: ids101, threadRootId: 0,
        sendCopy: false, removeCaption: false, canRemoveCaption: false
      });
      const sentBatches: number[] = [];
      let callCount: number = 0;
      const timeoutPort = async (req: TdRequest): Promise<TdObject> => {
        callCount++;
        const mids = req['message_ids'] as number[];
        sentBatches.push(mids.length);
        if (callCount === 1) {
          throw new TdError(-1, 'timeout');
        }
        return { '@type': 'messages', 'messages': mids.map((id: number): TdObject => ({ '@type': 'message', 'id': id + 9000 })) };
      };
      const out1 = await task101.sendForTarget({ targetKey: '1:55:none:0', chatId: 55, topicKind: 'none', topicId: 0 }, timeoutPort);
      expect(out1.isTimeout).assertTrue();
      expect(out1.uncertainSourceIds.length).assertEqual(100);
      expect(out1.notAttemptedSourceIds.join(',')).assertEqual('101');
      // 续发只发第 101 条，绝不重发 1..100
      const out2 = await task101.sendForTarget({ targetKey: '1:55:none:0', chatId: 55, topicKind: 'none', topicId: 0 }, timeoutPort);
      expect(out2.confirmedSourceIds.join(',')).assertEqual('101');
      expect(sentBatches.join(',')).assertEqual('100,1');

      // 3. 回执失败回写 requeueFailedFromReceipt + 附言超时 uncertain + 已确认附言防重发
      const taskRe = new ForwardSendTask({
        toChatId: 0, fromChatId: 10, messageIds: [7], threadRootId: 0,
        sendCopy: false, removeCaption: false, canRemoveCaption: false
      });
      const dispatchedCount: number[] = [];
      const optTarget: ForwardTargetSendOptions = { targetKey: '1:88:none:0', chatId: 88, topicKind: 'none', topicId: 0 };
      const okPort = async (_req: TdRequest): Promise<TdObject> => ({
        '@type': 'messages',
        'messages': [{ '@type': 'message', 'id': 500, 'sending_state': { '@type': 'messageSendingStatePending' } as TdObject } as TdObject]
      });
      await taskRe.sendForTarget(optTarget, okPort, (): boolean => true, (b: ForwardBatchDispatchResult): void => {
        dispatchedCount.push(b.acceptedSourceIds.length);
      });
      expect(dispatchedCount.join(',')).assertEqual('1');
      // 未 requeue 时再次 sendForTarget 不发请求
      const noopRes = await taskRe.sendForTarget(optTarget, okPort);
      expect(noopRes.executedAnyRequest).assertFalse();
      // 异步回执失败后 requeue，再次 sendForTarget 会真正重发 ID 7
      taskRe.requeueFailedFromReceipt(optTarget, [7]);
      const retryRes = await taskRe.sendForTarget(optTarget, okPort);
      expect(retryRes.executedAnyRequest).assertTrue();
      expect(retryRes.acceptedSourceIds.join(',')).assertEqual('7');

      // 附言超时返回 uncertain=true，且禁止盲重发
      const cTimeout = await taskRe.sendCommentForTarget(optTarget, 'note', async (): Promise<TdObject> => {
        throw new TdError(-1, 'timeout');
      });
      expect(cTimeout.ok).assertFalse();
      expect(cTimeout.uncertain).assertTrue();
      expect(taskRe.isCommentCompletedOrUncertain(optTarget.targetKey)).assertTrue();

      // submitted 状态绝不算 hasAllTargetsSucceeded
      const t = mkTarget(88, '甲');
      const pSub = createInitialTargetProgress(t, [7], false, 0);
      pSub.status = 'submitted';
      pSub.notAttemptedIds = [];
      expect(hasAllTargetsSucceeded([pSub])).assertFalse();
      pSub.status = 'confirmed';
      expect(hasAllTargetsSucceeded([pSub])).assertTrue();
    });
  });
}
