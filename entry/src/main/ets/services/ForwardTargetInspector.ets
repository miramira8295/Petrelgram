import { TdClient } from '../tdkit/TdClient';
import { TdObject, TdRequest } from '../tdkit/TdTypes';
import { computeInitials } from '../store/ChatEntry';
import { readSendPermissions, sendPermissionMessage, SendPermissionPort } from '../store/SendPermissionApi';
import { GroupPermissions } from '../util/chatPermissions';
import { firstDeniedPermission } from '../util/sendPermissions';
import {
  ForwardTarget, ForwardTopicKind, TargetPreflightSnapshot, forwardTargetKey
} from '../util/forwardTargetModel';
import { logE } from '../util/log';

export interface ForwardChatCapabilities {
  chatId: number;
  title: string;
  avatarPath: string;
  initials: string;
  isSavedMessages: boolean;
  isSecret: boolean;
  isArchived: boolean;
  isForum: boolean;
  isDirectMessagesGroup: boolean;
  canManageDirectMessages: boolean;
  capabilitiesUnknown: boolean;
  cannotInitiatePrivateChat: boolean;
  username: string;
  memberCount: number;
  slowModeDelay: number;
  slowModeDelayExpiresIn: number;
  paidMessageStarCount: number;
  priceUnavailable: boolean;
}

export interface ForwardForumTopicsPage {
  topics: ForwardTopicOption[];
  hasMore: boolean;
  nextOffsetDate: number;
  nextOffsetMessageId: number;
  nextOffsetForumTopicId: number;
}

export interface ForwardDirectMessagesTopicsPage {
  topics: ForwardTopicOption[];
  hasMore: boolean;
  failed: boolean;
  errorMessage: string;
}

export interface ForwardTopicOption {
  topicKind: ForwardTopicKind;
  topicId: number;
  title: string;
  subtitle: string;
  avatarPath: string;
  initials: string;
  iconColor: number;
  isClosed: boolean;
  isGeneral: boolean;
}

export interface ForwardContactCandidate {
  userId: number;
  title: string;
  username: string;
  avatarPath: string;
  initials: string;
}

export interface ForwardContactVerifyResult {
  ok: boolean;
  target: ForwardTarget | null;
  errorReason: string;
}

export interface MessageLinkFetchResult {
  ok: boolean;
  link: string;
  isPublic: boolean;
  errorMessage: string;
}

function smallPhotoPath(photo: TdObject | undefined): string {
  const small = photo?.['small'] as TdObject | undefined;
  const local = small?.['local'] as TdObject | undefined;
  return (local?.['path'] as string | undefined) ?? '';
}

function activeUsernameOf(usernames: TdObject | undefined): string {
  if (usernames === undefined) { return ''; }
  const editable = (usernames['editable_username'] as string | undefined) ?? '';
  if (editable !== '') { return editable; }
  const active = (usernames['active_usernames'] as string[] | undefined) ?? [];
  return active.length > 0 ? active[0] : '';
}

function isArchivedChatObject(chat: TdObject): boolean {
  const positions = (chat['positions'] as TdObject[] | undefined) ?? [];
  let inArchive: boolean = false;
  let inMain: boolean = false;
  for (let i: number = 0; i < positions.length; i++) {
    const order = String(positions[i]['order'] ?? '0');
    if (order === '0') { continue; }
    const list = positions[i]['list'] as TdObject | undefined;
    const t = (list?.['@type'] as string | undefined) ?? '';
    if (t === 'chatListArchive') { inArchive = true; }
    if (t === 'chatListMain') { inMain = true; }
  }
  return inArchive && !inMain;
}

function paidStarsFromChat(chat: TdObject): number {
  const direct = (chat['paid_message_star_count'] as number | undefined) ?? 0;
  return Math.max(0, Math.floor(direct));
}

export async function inspectForwardChat(
  port: SendPermissionPort, chatId: number, selfUserId: number
): Promise<ForwardChatCapabilities> {
  const chatReq: TdRequest = { '@type': 'getChat' };
  chatReq['chat_id'] = chatId;
  const chat: TdObject = await port(chatReq);
  const title: string = (chat['title'] as string | undefined) ?? '';
  const type = (chat['type'] as TdObject | undefined) ?? {};
  const typeName: string = (type['@type'] as string | undefined) ?? '';
  const isSecret: boolean = typeName === 'chatTypeSecret';
  const isSavedMessages: boolean = chatId > 0 && chatId === selfUserId;
  const isArchived: boolean = isArchivedChatObject(chat);
  let isForum: boolean = false;
  let isDirectMessagesGroup: boolean = false;
  let canManageDirectMessages: boolean = false;
  let capabilitiesUnknown: boolean = false;
  let cannotInitiatePrivateChat: boolean = false;
  let username: string = '';
  let memberCount: number = 0;
  let slowModeDelay: number = 0;
  let slowModeDelayExpiresIn: number = 0;
  let paidStars: number = paidStarsFromChat(chat);
  let hasActualPaidPrice: boolean = false;
  let priceUnavailable: boolean = false;

  if (typeName === 'chatTypeSupergroup') {
    const sgId: number = (type['supergroup_id'] as number | undefined) ?? 0;
    if (sgId > 0) {
      const sgReq: TdRequest = { '@type': 'getSupergroup' };
      sgReq['supergroup_id'] = sgId;
      try {
        const sg: TdObject = await port(sgReq);
        isForum = sg['is_forum'] === true;
        isDirectMessagesGroup = sg['is_direct_messages_group'] === true;
        if (isDirectMessagesGroup) {
          if (sg['is_administered_direct_messages_group'] !== undefined) {
            canManageDirectMessages = sg['is_administered_direct_messages_group'] === true;
          } else {
            const st = sg['status'] as TdObject | undefined;
            const stType: string = (st?.['@type'] as string | undefined) ?? '';
            canManageDirectMessages = stType === 'chatMemberStatusCreator' || stType === 'chatMemberStatusAdministrator';
          }
        }
        username = activeUsernameOf(sg['usernames'] as TdObject | undefined);
        memberCount = (sg['member_count'] as number | undefined) ?? 0;
        const sgPaid = (sg['paid_message_star_count'] as number | undefined) ?? 0;
        if (!hasActualPaidPrice && sgPaid > paidStars) { paidStars = sgPaid; }
        // 若是超级群，再读取 fullInfo 以取慢速模式剩余时间与本人实际应付星币价。
        if (sg['is_channel'] !== true) {
          const fullReq: TdRequest = { '@type': 'getSupergroupFullInfo' };
          fullReq['supergroup_id'] = sgId;
          try {
            const full: TdObject = await port(fullReq);
            slowModeDelay = (full['slow_mode_delay'] as number | undefined) ?? 0;
            slowModeDelayExpiresIn = (full['slow_mode_delay_expires_in'] as number | undefined) ?? 0;
            if (full['outgoing_paid_message_star_count'] !== undefined) {
              paidStars = Math.max(0, Math.floor((full['outgoing_paid_message_star_count'] as number) ?? 0));
              hasActualPaidPrice = true;
            }
          } catch (_e) {
            if (paidStars > 0) { priceUnavailable = true; }
          }
        }
      } catch (_e) {
        // getSupergroup 失败时绝不静默降级为普通会话，标为能力未知等待复核。
        capabilitiesUnknown = true;
      }
    }
  } else if (typeName === 'chatTypeBasicGroup') {
    const bgId: number = (type['basic_group_id'] as number | undefined) ?? 0;
    if (bgId > 0) {
      const bgReq: TdRequest = { '@type': 'getBasicGroup' };
      bgReq['basic_group_id'] = bgId;
      try {
        const bg: TdObject = await port(bgReq);
        memberCount = (bg['member_count'] as number | undefined) ?? 0;
      } catch (_e) { /* 忽略 */ }
    }
  } else if (typeName === 'chatTypePrivate') {
    const uid: number = (type['user_id'] as number | undefined) ?? 0;
    if (uid > 0) {
      const uReq: TdRequest = { '@type': 'getUser' };
      uReq['user_id'] = uid;
      try {
        const u: TdObject = await port(uReq);
        username = activeUsernameOf(u['usernames'] as TdObject | undefined);
        const uPaid = (u['paid_message_star_count'] as number | undefined) ?? 0;
        if (!hasActualPaidPrice && uPaid > paidStars) { paidStars = uPaid; }
        if (u['restricts_new_chats'] === true) {
          cannotInitiatePrivateChat = true;
        }
      } catch (_e) { /* 忽略 */ }
      if (!isSavedMessages) {
        const ufReq: TdRequest = { '@type': 'getUserFullInfo' };
        ufReq['user_id'] = uid;
        try {
          const uf: TdObject = await port(ufReq);
          // 本人实际应付价优先于通用价（含免收费 0 星），绝不取两者较大值。
          if (uf['outgoing_paid_message_star_count'] !== undefined) {
            paidStars = Math.max(0, Math.floor((uf['outgoing_paid_message_star_count'] as number) ?? 0));
            hasActualPaidPrice = true;
          }
        } catch (_e) {
          if (paidStars > 0) { priceUnavailable = true; }
        }
      }
    }
  }

  return {
    chatId,
    title,
    avatarPath: smallPhotoPath(chat['photo'] as TdObject | undefined),
    initials: computeInitials(title),
    isSavedMessages,
    isSecret,
    isArchived,
    isForum,
    isDirectMessagesGroup,
    canManageDirectMessages,
    capabilitiesUnknown,
    cannotInitiatePrivateChat,
    username,
    memberCount,
    slowModeDelay,
    slowModeDelayExpiresIn,
    paidMessageStarCount: paidStars,
    priceUnavailable
  };
}

// 发送前实时复核每个已选目标的权限、话题可用性、慢速等待与付费星币单价。
export async function collectTargetPreflightSnapshots(
  port: SendPermissionPort,
  targets: ForwardTarget[],
  requiredMessageKeys: string[],
  hasComment: boolean,
  selfUserId: number
): Promise<Map<string, TargetPreflightSnapshot>> {
  const out: Map<string, TargetPreflightSnapshot> = new Map<string, TargetPreflightSnapshot>();
  const uniqueChatIds: number[] = Array.from(new Set<number>(targets.map((t: ForwardTarget): number => t.chatId)));
  const permsByChat: Map<number, GroupPermissions | null> = new Map<number, GroupPermissions | null>();
  const capsByChat: Map<number, ForwardChatCapabilities | null> = new Map<number, ForwardChatCapabilities | null>();

  await Promise.all(uniqueChatIds.map(async (chatId: number): Promise<void> => {
    try {
      const perms: GroupPermissions = await readSendPermissions(port, chatId);
      permsByChat.set(chatId, perms);
    } catch (_e) {
      permsByChat.set(chatId, null);
    }
    try {
      const caps: ForwardChatCapabilities = await inspectForwardChat(port, chatId, selfUserId);
      capsByChat.set(chatId, caps);
    } catch (_e) {
      capsByChat.set(chatId, null);
    }
  }));

  for (let i: number = 0; i < targets.length; i++) {
    const t: ForwardTarget = targets[i];
    const perms: GroupPermissions | null = permsByChat.get(t.chatId) ?? null;
    const caps: ForwardChatCapabilities | null = capsByChat.get(t.chatId) ?? null;

    let topicAvailable: boolean = true;
    if (t.topicKind === 'forum' && t.topicId > 0) {
      try {
        const req: TdRequest = { '@type': 'getForumTopic' };
        req['chat_id'] = t.chatId;
        req['forum_topic_id'] = t.topicId;
        const topic: TdObject = await port(req);
        const info = topic['info'] as TdObject | undefined;
        if (info !== undefined && info['is_closed'] === true) {
          // 话题关闭时非管理员无法发言；保留由权限/状态联合判定。
          topicAvailable = false;
        }
      } catch (_e) {
        topicAvailable = false;
      }
    } else if (t.topicKind === 'directMessages' && t.topicId !== 0) {
      try {
        const req: TdRequest = { '@type': 'getDirectMessagesChatTopic' };
        req['chat_id'] = t.chatId;
        req['topic_id'] = t.topicId;
        await port(req);
      } catch (_e) {
        topicAvailable = false;
      }
    }

    let allowedForMessages: boolean = false;
    let deniedMessageReason: string = '';
    let allowedForComment: boolean = !hasComment;
    if (perms !== null) {
      const denied: string = firstDeniedPermission(perms, requiredMessageKeys);
      allowedForMessages = denied === '';
      deniedMessageReason = denied !== '' ? sendPermissionMessage(denied) : '';
      if (hasComment) {
        allowedForComment = firstDeniedPermission(perms, ['sendMessages']) === '';
      }
    }

    out.set(t.key, {
      targetKey: t.key,
      allowedForMessages,
      allowedForComment,
      deniedMessageReason,
      slowModeDelay: caps?.slowModeDelay ?? t.slowModeDelay,
      slowModeDelayExpiresIn: caps?.slowModeDelayExpiresIn ?? t.slowModeDelayExpiresIn,
      paidMessageStarCount: caps !== null ? caps.paidMessageStarCount : t.paidMessageStarCount,
      priceUnavailable: caps === null ? true : caps.priceUnavailable,
      topicAvailable,
      isForum: caps !== null ? caps.isForum : t.isForum,
      isDirectMessagesGroup: caps !== null ? caps.isDirectMessagesGroup : t.isDirectMessagesGroup,
      canManageDirectMessages: caps !== null ? caps.canManageDirectMessages : false,
      capabilitiesUnknown: caps === null || caps.capabilitiesUnknown,
      cannotInitiatePrivateChat: caps !== null ? caps.cannotInitiatePrivateChat : false
    });
  }
  return out;
}

export async function loadForumTopicOptionsPage(
  client: TdClient,
  chatId: number,
  query: string = '',
  offsetDate: number = 0,
  offsetMessageId: number = 0,
  offsetForumTopicId: number = 0
): Promise<ForwardForumTopicsPage> {
  const req: TdRequest = { '@type': 'getForumTopics' };
  req['chat_id'] = chatId;
  req['query'] = query.trim();
  req['offset_date'] = offsetDate;
  req['offset_message_id'] = offsetMessageId;
  req['offset_forum_topic_id'] = offsetForumTopicId;
  req['limit'] = 40;
  const res: TdObject = await client.send(req, 12000);
  const topics = (res['topics'] as TdObject[] | undefined) ?? [];
  const nextOffsetDate: number = (res['next_offset_date'] as number | undefined) ?? 0;
  const nextOffsetMessageId: number = (res['next_offset_message_id'] as number | undefined) ?? 0;
  const nextOffsetForumTopicId: number = (res['next_offset_forum_topic_id'] as number | undefined) ?? 0;
  const out: ForwardTopicOption[] = [];
  for (let i: number = 0; i < topics.length; i++) {
    const topic: TdObject = topics[i];
    const info = topic['info'] as TdObject | undefined;
    if (info === undefined) { continue; }
    const forumTopicId: number = (info['forum_topic_id'] as number | undefined) ??
      ((info['message_thread_id'] as number | undefined) ?? 0);
    if (forumTopicId <= 0) { continue; }
    const name: string = (info['name'] as string | undefined) ?? '';
    const icon = info['icon'] as TdObject | undefined;
    const iconColor: number = (icon?.['color'] as number | undefined) ?? 0x6FB9F0;
    const isClosed: boolean = info['is_closed'] === true;
    const isGeneral: boolean = info['is_general'] === true;
    const lastMsg = topic['last_message'] as TdObject | undefined;
    const lastContent = lastMsg?.['content'] as TdObject | undefined;
    const lastTextObj = (lastContent?.['text'] ?? lastContent?.['caption']) as TdObject | undefined;
    const subtitle: string = (lastTextObj?.['text'] as string | undefined) ?? '';
    out.push({
      topicKind: 'forum',
      topicId: forumTopicId,
      title: name !== '' ? name : `#${forumTopicId}`,
      subtitle,
      avatarPath: '',
      initials: computeInitials(name),
      iconColor,
      isClosed,
      isGeneral
    });
  }
  const hasMore: boolean = topics.length > 0 &&
    (nextOffsetDate !== 0 || nextOffsetMessageId !== 0 || nextOffsetForumTopicId !== 0) &&
    (nextOffsetDate !== offsetDate || nextOffsetMessageId !== offsetMessageId ||
      nextOffsetForumTopicId !== offsetForumTopicId);
  return {
    topics: out,
    hasMore,
    nextOffsetDate,
    nextOffsetMessageId,
    nextOffsetForumTopicId
  };
}

export async function loadForumTopicOptions(
  client: TdClient, chatId: number, query: string = ''
): Promise<ForwardTopicOption[]> {
  const page: ForwardForumTopicsPage = await loadForumTopicOptionsPage(client, chatId, query);
  return page.topics;
}

// 频道私信来信者缓存（按 accountEpoch:chatId 复用已加载列表与增量更新，支持搜索、续页、删除与重置）。
interface CachedDmTopicBucket {
  chatId: number;
  topicsById: Map<number, TdObject>;
  resolvedById: Map<number, ForwardTopicOption>;
  reachedEnd: boolean;
  loadedOnce: boolean;
  off: () => void;
}

const dmTopicBuckets: Map<string, CachedDmTopicBucket> = new Map<string, CachedDmTopicBucket>();

export function clearDirectMessagesTopicCaches(): void {
  const buckets: CachedDmTopicBucket[] = Array.from(dmTopicBuckets.values());
  for (let i: number = 0; i < buckets.length; i++) {
    try { buckets[i].off(); } catch (_e) { /* 忽略 */ }
  }
  dmTopicBuckets.clear();
}

function getOrCreateDmBucket(client: TdClient, accountEpoch: number, chatId: number): CachedDmTopicBucket {
  const key: string = `${accountEpoch}:${chatId}`;
  const existing: CachedDmTopicBucket | undefined = dmTopicBuckets.get(key);
  if (existing !== undefined) {
    return existing;
  }
  const topicsById: Map<number, TdObject> = new Map<number, TdObject>();
  const resolvedById: Map<number, ForwardTopicOption> = new Map<number, ForwardTopicOption>();
  const off: () => void = client.onUpdate('updateDirectMessagesChatTopic', (update: TdObject): void => {
    const topic = update['topic'] as TdObject | undefined;
    if (topic === undefined) { return; }
    if (((topic['chat_id'] as number | undefined) ?? 0) !== chatId) { return; }
    const tid: number = (topic['id'] as number | undefined) ?? 0;
    if (tid === 0) { return; }
    const order: string = String(topic['order'] ?? '0');
    if (order === '0') {
      topicsById.delete(tid);
      resolvedById.delete(tid);
    } else {
      topicsById.set(tid, topic);
      resolvedById.delete(tid);
    }
  });
  const bucket: CachedDmTopicBucket = {
    chatId, topicsById, resolvedById, reachedEnd: false, loadedOnce: false, off
  };
  dmTopicBuckets.set(key, bucket);
  return bucket;
}

async function resolveDmTopicOption(
  client: TdClient, bucket: CachedDmTopicBucket, topic: TdObject
): Promise<ForwardTopicOption | null> {
  const tid: number = (topic['id'] as number | undefined) ?? 0;
  if (tid === 0) { return null; }
  const cached: ForwardTopicOption | undefined = bucket.resolvedById.get(tid);
  if (cached !== undefined) {
    return cached;
  }
  const sender = topic['sender_id'] as TdObject | undefined;
  let title: string = '';
  let avatarPath: string = '';
  if (sender?.['@type'] === 'messageSenderUser') {
    const uid: number = (sender['user_id'] as number | undefined) ?? 0;
    if (uid > 0) {
      try {
        const uReq: TdRequest = { '@type': 'getUser' };
        uReq['user_id'] = uid;
        const u: TdObject = await client.send(uReq, 6000);
        const first = (u['first_name'] as string | undefined) ?? '';
        const last = (u['last_name'] as string | undefined) ?? '';
        title = `${first} ${last}`.trim();
        avatarPath = smallPhotoPath(u['profile_photo'] as TdObject | undefined);
      } catch (_e) { /* 忽略 */ }
    }
  } else if (sender?.['@type'] === 'messageSenderChat') {
    const cid: number = (sender['chat_id'] as number | undefined) ?? 0;
    if (cid !== 0) {
      try {
        const cReq: TdRequest = { '@type': 'getChat' };
        cReq['chat_id'] = cid;
        const c: TdObject = await client.send(cReq, 6000);
        title = (c['title'] as string | undefined) ?? '';
        avatarPath = smallPhotoPath(c['photo'] as TdObject | undefined);
      } catch (_e) { /* 忽略 */ }
    }
  }
  if (title === '') { title = `#${tid}`; }
  const lastMsg = topic['last_message'] as TdObject | undefined;
  const lastContent = lastMsg?.['content'] as TdObject | undefined;
  const lastTextObj = (lastContent?.['text'] ?? lastContent?.['caption']) as TdObject | undefined;
  const subtitle: string = (lastTextObj?.['text'] as string | undefined) ?? '';
  const option: ForwardTopicOption = {
    topicKind: 'directMessages',
    topicId: tid,
    title,
    subtitle,
    avatarPath,
    initials: computeInitials(title),
    iconColor: 0,
    isClosed: false,
    isGeneral: false
  };
  bucket.resolvedById.set(tid, option);
  return option;
}

export async function loadDirectMessagesTopicOptionsPage(
  client: TdClient,
  accountEpoch: number,
  chatId: number,
  query: string = '',
  loadMore: boolean = false
): Promise<ForwardDirectMessagesTopicsPage> {
  const bucket: CachedDmTopicBucket = getOrCreateDmBucket(client, accountEpoch, chatId);
  let failed: boolean = false;
  let errorMessage: string = '';

  if ((!bucket.loadedOnce || loadMore) && !bucket.reachedEnd) {
    const beforeSize: number = bucket.topicsById.size;
    try {
      const req: TdRequest = { '@type': 'loadDirectMessagesChatTopics' };
      req['chat_id'] = chatId;
      req['limit'] = 40;
      await client.send(req, 10000);
      bucket.loadedOnce = true;
      await new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 60); });
      if (loadMore && bucket.topicsById.size === beforeSize) {
        bucket.reachedEnd = true;
      }
    } catch (e) {
      const msg: string = (e as Error).message ?? '';
      if (msg.indexOf('404') >= 0 || msg.toLowerCase().indexOf('not found') >= 0) {
        bucket.loadedOnce = true;
        bucket.reachedEnd = true;
      } else {
        logE(`loadDirectMessagesTopicOptionsPage failed: ${msg}`);
        failed = true;
        errorMessage = msg;
      }
    }
  }

  const out: ForwardTopicOption[] = [];
  const q: string = query.trim().toLowerCase();
  const entries: TdObject[] = Array.from(bucket.topicsById.values());
  for (let i: number = 0; i < entries.length; i++) {
    const opt: ForwardTopicOption | null = await resolveDmTopicOption(client, bucket, entries[i]);
    if (opt === null) { continue; }
    if (q !== '' && opt.title.toLowerCase().indexOf(q) < 0 && opt.subtitle.toLowerCase().indexOf(q) < 0) {
      continue;
    }
    out.push(opt);
  }
  return {
    topics: out,
    hasMore: !bucket.reachedEnd && !failed,
    failed,
    errorMessage
  };
}

export async function loadDirectMessagesTopicOptions(
  client: TdClient, chatId: number, query: string = '', accountEpoch: number = 0
): Promise<ForwardTopicOption[]> {
  const page: ForwardDirectMessagesTopicsPage =
    await loadDirectMessagesTopicOptionsPage(client, accountEpoch, chatId, query, false);
  return page.topics;
}

// 搜索未聊过的本人联系人（不混入陌生公开用户，与已有会话去重）。
export async function searchUnchattedContacts(
  client: TdClient, query: string, existingChatIds: Set<number>, selfUserId: number
): Promise<ForwardContactCandidate[]> {
  const q: string = query.trim().toLowerCase();
  if (q === '') { return []; }
  const bare: string = q.replace(/^@/, '');
  const req: TdRequest = { '@type': 'searchContacts' };
  req['query'] = bare;
  req['limit'] = 24;
  try {
    const res: TdObject = await client.send(req, 8000);
    const ids = (res['user_ids'] as number[] | undefined) ?? [];
    const out: ForwardContactCandidate[] = [];
    for (let i: number = 0; i < ids.length; i++) {
      const uid: number = ids[i];
      if (uid <= 0 || uid === selfUserId || existingChatIds.has(uid)) { continue; }
      try {
        const uReq: TdRequest = { '@type': 'getUser' };
        uReq['user_id'] = uid;
        const u: TdObject = await client.send(uReq, 6000);
        const typeObj = u['type'] as TdObject | undefined;
        if (typeObj?.['@type'] === 'userTypeDeleted') { continue; }
        const first = (u['first_name'] as string | undefined) ?? '';
        const last = (u['last_name'] as string | undefined) ?? '';
        const title: string = `${first} ${last}`.trim();
        const username: string = activeUsernameOf(u['usernames'] as TdObject | undefined);
        if (q.startsWith('@')) {
          if (username === '' || username.toLowerCase().indexOf(bare) < 0) { continue; }
        }
        out.push({
          userId: uid,
          title: title !== '' ? title : (username !== '' ? `@${username}` : `${uid}`),
          username,
          avatarPath: smallPhotoPath(u['profile_photo'] as TdObject | undefined),
          initials: computeInitials(title !== '' ? title : username)
        });
      } catch (_e) { /* 忽略单个失败 */ }
    }
    return out;
  } catch (e) {
    logE(`searchUnchattedContacts failed: ${(e as Error).message}`);
    return [];
  }
}

// 核验未聊过的联系人：核实当前账号实际可发起私聊（canSendMessageToUser + 权限 + 定价），绝不直接发消息。
export async function verifyAndResolveContactTarget(
  client: TdClient,
  candidate: ForwardContactCandidate,
  requiredPermissionKeys: string[],
  accountEpoch: number,
  selfUserId: number
): Promise<ForwardContactVerifyResult> {
  const port: SendPermissionPort = (r: TdRequest): Promise<TdObject> => client.send(r, 12000);
  try {
    // 1. 先检查 TDLib canSendMessageToUser（限制陌生首聊 / 已注销用户 / 付费私聊）
    let canSendPaidStars: number = -1;
    try {
      const canReq: TdRequest = { '@type': 'canSendMessageToUser' };
      canReq['user_id'] = candidate.userId;
      canReq['only_local'] = false;
      const canRes: TdObject = await port(canReq);
      const resType: string = (canRes['@type'] as string | undefined) ?? '';
      if (resType === 'canSendMessageToUserResultUserIsDeleted') {
        return { ok: false, target: null, errorReason: 'user_deleted' };
      }
      if (resType === 'canSendMessageToUserResultUserRestrictsNewChats') {
        return { ok: false, target: null, errorReason: 'restricts_new_chats' };
      }
      if (resType === 'canSendMessageToUserResultUserHasPaidMessages') {
        canSendPaidStars = Math.max(0, Math.floor((canRes['outgoing_paid_message_star_count'] as number | undefined) ?? 0));
      }
    } catch (_e) { /* 兼容未模拟 canSendMessageToUser 的旧环境，后续仍检查 user.restricts_new_chats */ }

    const req: TdRequest = { '@type': 'createPrivateChat' };
    req['user_id'] = candidate.userId;
    req['force'] = false;
    const chat: TdObject = await port(req);
    const chatId: number = (chat['id'] as number | undefined) ?? 0;
    if (chatId === 0) {
      return { ok: false, target: null, errorReason: 'chat_unavailable' };
    }
    const perms: GroupPermissions = await readSendPermissions(port, chatId);
    const denied: string = firstDeniedPermission(perms, requiredPermissionKeys);
    if (denied !== '') {
      return { ok: false, target: null, errorReason: sendPermissionMessage(denied) };
    }
    const caps: ForwardChatCapabilities = await inspectForwardChat(port, chatId, selfUserId);
    if (caps.cannotInitiatePrivateChat && canSendPaidStars < 0) {
      return { ok: false, target: null, errorReason: 'restricts_new_chats' };
    }
    const effectiveStars: number = canSendPaidStars >= 0 ? canSendPaidStars : caps.paidMessageStarCount;
    const target: ForwardTarget = {
      key: forwardTargetKey(accountEpoch, chatId, 'none', 0),
      accountEpoch,
      chatId,
      title: caps.title !== '' ? caps.title : candidate.title,
      avatarPath: caps.avatarPath !== '' ? caps.avatarPath : candidate.avatarPath,
      initials: caps.initials !== '' ? caps.initials : candidate.initials,
      isSavedMessages: false,
      isSecret: false,
      isArchived: caps.isArchived,
      isForum: false,
      isDirectMessagesGroup: false,
      topicKind: 'none',
      topicId: 0,
      topicTitle: '',
      username: caps.username !== '' ? caps.username : candidate.username,
      memberCount: 0,
      slowModeDelay: 0,
      slowModeDelayExpiresIn: 0,
      paidMessageStarCount: effectiveStars,
      secretCopyConfirmed: false
    };
    return { ok: true, target, errorReason: '' };
  } catch (e) {
    return { ok: false, target: null, errorReason: (e as Error).message ?? 'verify failed' };
  }
}

export async function fetchForwardMessageLink(
  client: TdClient, chatId: number, messageId: number, forAlbum: boolean
): Promise<MessageLinkFetchResult> {
  try {
    const req: TdRequest = { '@type': 'getMessageLink' };
    req['chat_id'] = chatId;
    req['message_id'] = messageId;
    req['media_timestamp'] = 0;
    req['for_album'] = forAlbum;
    req['in_message_thread'] = false;
    const res: TdObject = await client.send(req, 10000);
    const link: string = (res['link'] as string | undefined) ?? '';
    const isPublic: boolean = res['is_public'] === true;
    if (link === '') {
      return { ok: false, link: '', isPublic: false, errorMessage: 'empty link' };
    }
    return { ok: true, link, isPublic, errorMessage: '' };
  } catch (e) {
    return { ok: false, link: '', isPublic: false, errorMessage: (e as Error).message ?? 'failed' };
  }
}
