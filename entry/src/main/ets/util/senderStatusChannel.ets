// 群聊气泡发送者昵称旁的表情状态 / Premium 星标旁路通道。
//
// 设计与 senderAvatarChannel / senderRoleChannel 同源：
// - UserStore 收到 updateUser 时只做 O(1) 元数据发布，不发额外网络请求；
// - 自定义表情的静态缩略图按 customEmojiId 全局去重拉取，到位后经反向索引
//   仅通知使用该表情的 userId，不改 MessageEntry，不触发表格整页重建；
// - 布局层（DrawnSenderHeader）只关心 kind（'' | 'star' | 'emoji'），
//   图片下载完成不改变 kind，因此零布局重排、零气泡宽度抖动。

export type SenderBadgeKind = '' | 'star' | 'emoji';

export interface SenderStatusBadge {
  readonly kind: SenderBadgeKind;
  readonly customEmojiId: string;
  readonly path: string;
  readonly animPath: string;
  readonly animFormat: string;
  readonly animUid: string;
  readonly repaint: boolean;
  readonly fallbackEmoji: string;
}

export interface CustomEmojiStatusAsset {
  readonly path: string;
  readonly animPath: string;
  readonly animFormat: string;
  readonly animUid: string;
  readonly repaint: boolean;
  readonly fallbackEmoji: string;
}

export interface ResolvedSenderStatusMeta {
  readonly kind: SenderBadgeKind;
  readonly customEmojiId: string;
}

export const EMPTY_SENDER_STATUS_BADGE: SenderStatusBadge = {
  kind: '',
  customEmojiId: '',
  path: '',
  animPath: '',
  animFormat: '',
  animUid: '',
  repaint: false,
  fallbackEmoji: ''
};

export const STAR_SENDER_STATUS_BADGE: SenderStatusBadge = {
  kind: 'star',
  customEmojiId: '',
  path: '',
  animPath: '',
  animFormat: '',
  animUid: '',
  repaint: true,
  fallbackEmoji: ''
};

export function resolveSenderStatusMeta(
  isDeleted: boolean,
  isPremium: boolean,
  customEmojiId: string,
  expirationDate: number = 0,
  nowSec: number = Math.floor(Date.now() / 1000)
): ResolvedSenderStatusMeta {
  if (isDeleted) {
    return { kind: '', customEmojiId: '' };
  }
  const activeEmoji: boolean = customEmojiId !== '' && customEmojiId !== '0' &&
    (expirationDate <= 0 || expirationDate > nowSec);
  if (activeEmoji) {
    return { kind: 'emoji', customEmojiId };
  }
  if (isPremium) {
    return { kind: 'star', customEmojiId: '' };
  }
  return { kind: '', customEmojiId: '' };
}

export function sameSenderStatusBadge(a: SenderStatusBadge, b: SenderStatusBadge): boolean {
  return a.kind === b.kind && a.customEmojiId === b.customEmojiId &&
    a.path === b.path && a.animPath === b.animPath && a.animFormat === b.animFormat &&
    a.animUid === b.animUid && a.repaint === b.repaint && a.fallbackEmoji === b.fallbackEmoji;
}

const SENDER_STATUS_USER_CAP: number = 4096;
const SENDER_STATUS_EMOJI_CAP: number = 1024;
const userMeta: Map<number, ResolvedSenderStatusMeta> = new Map();
const userBadges: Map<number, SenderStatusBadge> = new Map();
const emojiAssets: Map<string, CustomEmojiStatusAsset> = new Map();
const emojiUsers: Map<string, Set<number>> = new Map();
const subs: Map<number, Set<(badge: SenderStatusBadge) => void>> = new Map();

function trimSenderStatusUsers(): void {
  if (userMeta.size <= SENDER_STATUS_USER_CAP) {
    return;
  }
  const iter = userMeta.entries();
  while (userMeta.size > SENDER_STATUS_USER_CAP) {
    const step = iter.next();
    if (step.done) { break; }
    const userId: number = step.value[0];
    const meta: ResolvedSenderStatusMeta = step.value[1];
    if (!subs.has(userId)) {
      detachUserFromEmoji(userId, meta.customEmojiId);
      userMeta.delete(userId);
      userBadges.delete(userId);
    }
  }
}

function trimEmojiAssets(): void {
  if (emojiAssets.size <= SENDER_STATUS_EMOJI_CAP) {
    return;
  }
  const iter = emojiAssets.keys();
  while (emojiAssets.size > SENDER_STATUS_EMOJI_CAP) {
    const step = iter.next();
    if (step.done) { break; }
    const emojiId: string = step.value;
    if (!emojiUsers.has(emojiId)) {
      emojiAssets.delete(emojiId);
    }
  }
}

function composeBadge(meta: ResolvedSenderStatusMeta): SenderStatusBadge {
  if (meta.kind === '') {
    return EMPTY_SENDER_STATUS_BADGE;
  }
  if (meta.kind === 'star') {
    return STAR_SENDER_STATUS_BADGE;
  }
  const asset: CustomEmojiStatusAsset | undefined = emojiAssets.get(meta.customEmojiId);
  return {
    kind: 'emoji',
    customEmojiId: meta.customEmojiId,
    path: asset?.path ?? '',
    animPath: asset?.animPath ?? '',
    animFormat: asset?.animFormat ?? '',
    animUid: asset?.animUid ?? '',
    repaint: asset?.repaint ?? false,
    fallbackEmoji: asset?.fallbackEmoji ?? ''
  };
}

function detachUserFromEmoji(userId: number, customEmojiId: string): void {
  if (customEmojiId === '') {
    return;
  }
  const bucket = emojiUsers.get(customEmojiId);
  if (bucket !== undefined) {
    bucket.delete(userId);
    if (bucket.size === 0) {
      emojiUsers.delete(customEmojiId);
    }
  }
}

function attachUserToEmoji(userId: number, customEmojiId: string): void {
  if (customEmojiId === '') {
    return;
  }
  let bucket = emojiUsers.get(customEmojiId);
  if (bucket === undefined) {
    bucket = new Set<number>();
    emojiUsers.set(customEmojiId, bucket);
  }
  bucket.add(userId);
}

function commitUserBadge(userId: number, next: SenderStatusBadge): void {
  const prev: SenderStatusBadge = userBadges.get(userId) ?? EMPTY_SENDER_STATUS_BADGE;
  if (sameSenderStatusBadge(prev, next)) {
    return;
  }
  if (next.kind === '') {
    userBadges.delete(userId);
  } else {
    userBadges.set(userId, next);
  }
  const listeners = subs.get(userId);
  if (listeners !== undefined) {
    const snapshot = Array.from(listeners);
    for (const cb of snapshot) {
      if (listeners.has(cb)) {
        cb(next);
      }
    }
  }
}

export function publishSenderStatusMeta(
  userId: number,
  isDeleted: boolean,
  isPremium: boolean,
  customEmojiId: string,
  expirationDate: number = 0,
  nowSec: number = Math.floor(Date.now() / 1000)
): void {
  if (userId <= 0) {
    return;
  }
  const nextMeta: ResolvedSenderStatusMeta = resolveSenderStatusMeta(
    isDeleted, isPremium, customEmojiId, expirationDate, nowSec);
  const prevMeta: ResolvedSenderStatusMeta | undefined = userMeta.get(userId);
  if (prevMeta !== undefined && prevMeta.customEmojiId !== nextMeta.customEmojiId) {
    detachUserFromEmoji(userId, prevMeta.customEmojiId);
  }
  if (nextMeta.kind === '') {
    userMeta.delete(userId);
  } else {
    userMeta.delete(userId);
    userMeta.set(userId, nextMeta);
    if (nextMeta.customEmojiId !== '') {
      attachUserToEmoji(userId, nextMeta.customEmojiId);
    }
    trimSenderStatusUsers();
  }
  commitUserBadge(userId, composeBadge(nextMeta));
}

export function publishCustomEmojiStatusAsset(
  customEmojiId: string,
  path: string,
  repaint: boolean,
  fallbackEmoji: string = '',
  animPath: string = '',
  animFormat: string = '',
  animUid: string = ''
): void {
  if (customEmojiId === '' || customEmojiId === '0') {
    return;
  }
  const prev: CustomEmojiStatusAsset | undefined = emojiAssets.get(customEmojiId);
  if (prev !== undefined && prev.path === path && prev.animPath === animPath &&
    prev.animFormat === animFormat && prev.animUid === animUid &&
    prev.repaint === repaint && prev.fallbackEmoji === fallbackEmoji) {
    return;
  }
  const next: CustomEmojiStatusAsset = {
    path, animPath, animFormat, animUid, repaint, fallbackEmoji
  };
  emojiAssets.delete(customEmojiId);
  emojiAssets.set(customEmojiId, next);
  trimEmojiAssets();
  const affected = emojiUsers.get(customEmojiId);
  if (affected === undefined) {
    return;
  }
  const userIds = Array.from(affected);
  for (const userId of userIds) {
    const meta = userMeta.get(userId);
    if (meta !== undefined && meta.kind === 'emoji' && meta.customEmojiId === customEmojiId) {
      commitUserBadge(userId, composeBadge(meta));
    }
  }
}

export function senderStatusBadgeFor(userId: number): SenderStatusBadge {
  if (userId <= 0) {
    return EMPTY_SENDER_STATUS_BADGE;
  }
  return userBadges.get(userId) ?? EMPTY_SENDER_STATUS_BADGE;
}

export function senderStatusKindFor(userId: number, enabled: boolean = true): SenderBadgeKind {
  if (!enabled || userId <= 0) {
    return '';
  }
  return (userBadges.get(userId) ?? EMPTY_SENDER_STATUS_BADGE).kind;
}

export function customEmojiStatusAssetFor(customEmojiId: string): CustomEmojiStatusAsset | undefined {
  if (customEmojiId === '' || customEmojiId === '0') {
    return undefined;
  }
  return emojiAssets.get(customEmojiId);
}

export function subscribeSenderStatus(
  userId: number,
  cb: (badge: SenderStatusBadge) => void
): () => void {
  if (userId <= 0) {
    return (): void => {};
  }
  let listeners = subs.get(userId);
  if (listeners === undefined) {
    listeners = new Set<(badge: SenderStatusBadge) => void>();
    subs.set(userId, listeners);
  }
  listeners.add(cb);
  return (): void => {
    const current = subs.get(userId);
    if (current !== undefined) {
      current.delete(cb);
      if (current.size === 0) {
        subs.delete(userId);
      }
    }
  };
}

export function resetSenderStatusChannel(): void {
  userMeta.clear();
  userBadges.clear();
  emojiAssets.clear();
  emojiUsers.clear();
  subs.clear();
}
