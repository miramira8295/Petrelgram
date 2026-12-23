import { sendWithChatPermissions } from './SendPermissionApi';
import { TdClient } from '../tdkit/TdClient';
import { TdObject, TdRequest, TdError } from '../tdkit/TdTypes';
import {
  buildForwardMessagesRequests, isUnsupportedForwardCommentThread, normalizedForwardMessageIds
} from '../util/forwardMessagesRequest';
import { parseForwardMessagesBatchResult } from '../util/forwardSendTask';
import { verifyForwardSources } from '../services/ForwardSourceVerifier';
import { requestOutcomeUncertain } from '../util/tdRequestTimeout';
import { logE } from '../util/log';

export interface ForwardDirectOutcome {
  status: 'confirmed' | 'submitted' | 'partial' | 'blocked' | 'unsupported_thread' | 'uncertain' | 'failed';
  requestedCount: number;
  acceptedCount: number;
  failedIds: number[];
  blockedCount: number;
  errorMessage: string;
}

export interface ForwardDirectTopicScope {
  threadRootId?: number;
  forumTopicId?: number;
  directMessagesTopicId?: number;
}

// 逐条严格判读版：
// 1. 统一先走 getMessageProperties 核验权限（收藏查 can_be_forwarded，复读查 can_be_copied）；
// 2. 统一走 buildForwardMessagesRequests（TDLib 1.8.72 topic_id + 100 条分批）；
// 3. 过滤 null / id<=0 / messageSendingStateFailed，杜绝把 [null] 误报成成功！
export async function forwardDirectDetailed(
  client: TdClient,
  fromChatId: number,
  toChatId: number,
  messageIds: number[],
  scope: ForwardDirectTopicScope,
  asCopy: boolean,
  active: () => boolean = (): boolean => true
): Promise<ForwardDirectOutcome> {
  const ids: number[] = normalizedForwardMessageIds(messageIds);
  if (ids.length === 0 || toChatId === 0 || fromChatId === 0) {
    return {
      status: 'failed', requestedCount: ids.length, acceptedCount: 0,
      failedIds: ids, blockedCount: 0, errorMessage: 'invalid target'
    };
  }

  if (isUnsupportedForwardCommentThread(
    toChatId, fromChatId, scope.threadRootId ?? 0,
    scope.forumTopicId ?? 0, scope.directMessagesTopicId ?? 0
  )) {
    return {
      status: 'unsupported_thread', requestedCount: ids.length, acceptedCount: 0,
      failedIds: ids, blockedCount: 0, errorMessage: 'comment thread unsupported'
    };
  }

  const port = (req: TdRequest): Promise<TdObject> => client.send(req, 15000);
  const verified = await verifyForwardSources(port, fromChatId, ids, active);
  if (!active()) {
    return {
      status: 'failed', requestedCount: ids.length, acceptedCount: 0,
      failedIds: ids, blockedCount: 0, errorMessage: 'session ended'
    };
  }
  if (verified.status === 'error') {
    return {
      status: 'failed', requestedCount: ids.length, acceptedCount: 0,
      failedIds: ids, blockedCount: 0, errorMessage: verified.errorMessage
    };
  }
  const allowedIds: number[] = asCopy ? verified.copyableIds : verified.forwardableIds;
  const blockedCount: number = ids.length - allowedIds.length;
  if (allowedIds.length === 0) {
    return {
      status: 'blocked', requestedCount: ids.length, acceptedCount: 0,
      failedIds: ids, blockedCount, errorMessage: 'protected'
    };
  }

  const albumMap: Record<number, string> = {};
  for (let i: number = 0; i < verified.items.length; i++) {
    const it = verified.items[i];
    if (it.mediaAlbumId !== '') { albumMap[it.messageId] = it.mediaAlbumId; }
  }

  const batches: TdRequest[] = buildForwardMessagesRequests({
    toChatId,
    fromChatId,
    messageIds: allowedIds,
    threadRootId: scope.threadRootId ?? 0,
    sourceForumTopicId: scope.forumTopicId ?? 0,
    sourceDirectMessagesTopicId: scope.directMessagesTopicId ?? 0,
    sendCopy: asCopy,
    removeCaption: false,
    canRemoveCaption: false,
    albumIdByMessageId: albumMap
  });

  let acceptedCount: number = 0;
  let allConfirmed: boolean = true;
  const failedIds: number[] = ids.filter((id: number): boolean => allowedIds.indexOf(id) < 0);

  for (let i: number = 0; i < batches.length; i++) {
    if (!active()) {
      return {
        status: acceptedCount > 0 ? 'partial' : 'failed',
        requestedCount: ids.length, acceptedCount, failedIds, blockedCount, errorMessage: 'session ended'
      };
    }
    const batchIds: number[] = (batches[i]['message_ids'] as number[]).slice();
    try {
      const result: TdObject = await sendWithChatPermissions(client, batches[i], undefined, active);
      const parsed = parseForwardMessagesBatchResult(result, batchIds);
      acceptedCount += parsed.acceptedSourceIds.length;
      if (!parsed.allConfirmedImmediately) { allConfirmed = false; }
      for (let j: number = 0; j < parsed.failedSourceIds.length; j++) {
        failedIds.push(parsed.failedSourceIds[j]);
      }
    } catch (e) {
      const err = e as TdError;
      const msg: string = err.message ?? 'forward failed';
      logE(`forwardDirect to=${toChatId} failed: ${msg}`);
      if (err.code === -1 || requestOutcomeUncertain(msg)) {
        return {
          status: 'uncertain', requestedCount: ids.length, acceptedCount,
          failedIds: failedIds.concat(batchIds), blockedCount, errorMessage: msg
        };
      }
      for (let j: number = i; j < batches.length; j++) {
        const rem: number[] = batches[j]['message_ids'] as number[];
        for (let k: number = 0; k < rem.length; k++) { failedIds.push(rem[k]); }
      }
      return {
        status: acceptedCount > 0 ? 'partial' : 'failed',
        requestedCount: ids.length, acceptedCount, failedIds, blockedCount, errorMessage: msg
      };
    }
  }

  if (acceptedCount === 0) {
    return {
      status: 'failed', requestedCount: ids.length, acceptedCount: 0,
      failedIds, blockedCount, errorMessage: 'none accepted'
    };
  }
  if (failedIds.length > 0 || blockedCount > 0) {
    return {
      status: 'partial', requestedCount: ids.length, acceptedCount,
      failedIds, blockedCount, errorMessage: ''
    };
  }
  return {
    status: allConfirmed ? 'confirmed' : 'submitted',
    requestedCount: ids.length, acceptedCount, failedIds: [], blockedCount: 0, errorMessage: ''
  };
}

// 兼容旧调用签名：返回实际被 TDLib 接受的条数（绝不把 null 计入成功）。
export function forwardDirect(
  client: TdClient,
  fromChatId: number,
  toChatId: number,
  messageIds: number[],
  threadRootId: number,
  asCopy: boolean,
  forumTopicId: number = 0,
  directMessagesTopicId: number = 0
): Promise<number> {
  return forwardDirectDetailed(
    client, fromChatId, toChatId, messageIds,
    { threadRootId, forumTopicId, directMessagesTopicId }, asCopy
  ).then((outcome: ForwardDirectOutcome): number => outcome.acceptedCount);
}
