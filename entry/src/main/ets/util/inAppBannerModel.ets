import { conversationScopeKey } from './messageTopicScope';

// 应用内横幅的纯展示模型与脱敏构造器（零 ArkUI / 持久化依赖）。
// 所有展示字段、无障碍播报与缓存数据必须在进入 UI 前完成脱敏，
// 真实导航参数独立保存在 route 字段中，绝不从展示文本反推会话。

export type InAppBannerKind =
  'private' | 'group' | 'forum' | 'channel' | 'directMessages' | 'thread' | 'secret';

export interface InAppBannerRoute {
  slotId: string;
  chatId: number;
  threadRootId: number;
  rawThreadRootId?: number;
  forumTopicId: number;
  directMessagesTopicId: number;
  messageId: number;
}

export interface InAppBannerLabels {
  genericTitle: string;
  genericBody: string;
  mentionBadge: string;
  directMessagesSuffix: string;
  discussionSuffix: string;
  countSuffix: string; // e.g. "%d 条" or "%d"
  countOverflow: string; // e.g. "99+"
}

export interface InAppBannerIncoming {
  route: InAppBannerRoute;
  kind: InAppBannerKind;
  scopeKind?: 'private' | 'group' | 'channel';
  chatTitle: string;
  topicTitle: string;
  senderName: string;
  senderAvatarPath: string;
  chatAvatarPath: string;
  initials: string;
  previewText: string;
  mediaKindLabel: string;
  isMention: boolean;
  allowPreview: boolean;
  previewKnown: boolean;
  isSecret: boolean;
  spoilerOrProtected: boolean;
  isAnonymousSender: boolean;
  receivedAtMs: number;
  foregroundEpoch: number;
}

export interface InAppBannerCard {
  id: number;
  revision: number;
  groupKey: string;
  dedupKey: string;
  kind: InAppBannerKind;
  scopeKind: 'private' | 'group' | 'channel';
  title: string;
  topicLabel: string;
  body: string;
  avatarPath: string;
  initials: string;
  colorSeed: number;
  isMention: boolean;
  count: number;
  countLabel: string;
  isPrivateFallback: boolean;
  spoilerOrProtected: boolean;
  mediaKindLabel: string;
  senderPrefix: string;
  accessibilityText: string;
  route: InAppBannerRoute;
  receivedAtMs: number;
  foregroundEpoch: number;
}

// 保留 U+200D（ZWJ）以保持家庭/职业等组合表情完整，仅清理零宽空白、双向控制符及控制字符。
const CONTROL_CHAR_RE: RegExp = /[\u0000-\u001F\u007F-\u009F\u200B\u200C\u200E\u200F\u202A-\u202E\u2060-\u206F\uFEFF]/g;
const MULTI_SPACE_RE: RegExp = /\s+/g;

export function bannerScopeKey(route: InAppBannerRoute): string {
  return conversationScopeKey(route.threadRootId, route.forumTopicId, route.directMessagesTopicId);
}

export function bannerGroupKey(route: InAppBannerRoute): string {
  return `${route.slotId}|${route.chatId}|${bannerScopeKey(route)}`;
}

export function bannerDedupKey(route: InAppBannerRoute): string {
  return `${bannerGroupKey(route)}|${route.messageId}`;
}

export function copyBannerRoute(r: InAppBannerRoute): InAppBannerRoute {
  return {
    slotId: r.slotId,
    chatId: r.chatId,
    threadRootId: r.threadRootId,
    rawThreadRootId: r.rawThreadRootId ?? 0,
    forumTopicId: r.forumTopicId,
    directMessagesTopicId: r.directMessagesTopicId,
    messageId: r.messageId
  };
}

export function copyBannerCard(c: InAppBannerCard): InAppBannerCard {
  return {
    id: c.id,
    revision: c.revision,
    groupKey: c.groupKey,
    dedupKey: c.dedupKey,
    kind: c.kind,
    scopeKind: c.scopeKind,
    title: c.title,
    topicLabel: c.topicLabel,
    body: c.body,
    avatarPath: c.avatarPath,
    initials: c.initials,
    colorSeed: c.colorSeed,
    isMention: c.isMention,
    count: c.count,
    countLabel: c.countLabel,
    isPrivateFallback: c.isPrivateFallback,
    spoilerOrProtected: c.spoilerOrProtected,
    mediaKindLabel: c.mediaKindLabel,
    senderPrefix: c.senderPrefix,
    accessibilityText: c.accessibilityText,
    route: copyBannerRoute(c.route),
    receivedAtMs: c.receivedAtMs,
    foregroundEpoch: c.foregroundEpoch
  };
}

function isGraphemeExtender(cp: number): boolean {
  return cp === 0x200D || cp === 0xFE0F || cp === 0xFE0E || cp === 0x20E3 ||
    (cp >= 0x1F3FB && cp <= 0x1F3FF) ||
    (cp >= 0x0300 && cp <= 0x036F) ||
    (cp >= 0xE0020 && cp <= 0xE007F);
}

function isRegionalIndicator(cp: number): boolean {
  return cp >= 0x1F1E6 && cp <= 0x1F1FF;
}

// 显式按完整 Unicode 码点拆分（兼容 ArkTS 宿主运行时，避免 Array.from(str) 按 UTF-16 码元劈裂代理对）。
function splitCodePoints(text: string): string[] {
  const cps: string[] = [];
  let idx: number = 0;
  while (idx < text.length) {
    const cp: number = text.codePointAt(idx) ?? text.charCodeAt(idx);
    const step: number = cp > 0xFFFF ? 2 : 1;
    cps.push(text.slice(idx, idx + step));
    idx += step;
  }
  return cps;
}

// 按字素簇拆分，保留 Emoji ZWJ 组合、国旗对、变体选择符与肤色修饰完整，避免截断劈裂。
function splitGraphemeClusters(text: string): string[] {
  const cps: string[] = splitCodePoints(text);
  const clusters: string[] = [];
  let i: number = 0;
  while (i < cps.length) {
    let cluster: string = cps[i];
    const firstCp: number = cps[i].codePointAt(0) ?? 0;
    i++;
    // 国旗由两个连续 Regional Indicator 组成
    if (isRegionalIndicator(firstCp) && i < cps.length && isRegionalIndicator(cps[i].codePointAt(0) ?? 0)) {
      cluster += cps[i];
      i++;
    }
    while (i < cps.length) {
      const cp: number = cps[i].codePointAt(0) ?? 0;
      if (cp === 0x200D) {
        cluster += cps[i];
        i++;
        if (i < cps.length) {
          cluster += cps[i];
          i++;
        }
        continue;
      }
      if (isGraphemeExtender(cp)) {
        cluster += cps[i];
        i++;
        continue;
      }
      break;
    }
    clusters.push(cluster);
  }
  return clusters;
}

// 清洗换行、连续空格与不可见控制字符；按完整字素簇截断，避免劈断代理对或 Emoji ZWJ 组合。
export function sanitizeBannerText(raw: string, maxChars: number = 140): string {
  if (raw === '') {
    return '';
  }
  const cleaned: string = raw
    .replace(/[\r\n\t]+/g, ' ')
    .replace(CONTROL_CHAR_RE, '')
    .replace(MULTI_SPACE_RE, ' ')
    .trim();
  if (cleaned === '') {
    return '';
  }
  const clusters: string[] = splitGraphemeClusters(cleaned);
  if (clusters.length <= maxChars) {
    return cleaned;
  }
  const cut: number = Math.max(1, maxChars - 1);
  return `${clusters.slice(0, cut).join('').trimEnd()}…`;
}

export function formatBannerCountLabel(count: number, labels: InAppBannerLabels): string {
  if (count < 2) {
    return '';
  }
  if (count > 99) {
    return labels.countOverflow;
  }
  return labels.countSuffix.replace('%d', `${count}`);
}

export function buildBannerAccessibilityText(
  title: string,
  topicLabel: string,
  isMention: boolean,
  countLabel: string,
  body: string,
  isPrivateFallback: boolean,
  labels: InAppBannerLabels
): string {
  if (isPrivateFallback) {
    return `${title}，${body}`;
  }
  const parts: string[] = [title];
  if (topicLabel !== '') {
    parts.push(topicLabel);
  }
  if (isMention) {
    parts.push(labels.mentionBadge);
  }
  if (countLabel !== '') {
    parts.push(countLabel);
  }
  if (body !== '') {
    parts.push(body);
  }
  return parts.join('，');
}

function deriveScopeKind(incoming: InAppBannerIncoming): 'private' | 'group' | 'channel' {
  if (incoming.scopeKind !== undefined) {
    return incoming.scopeKind;
  }
  if (incoming.kind === 'channel') { return 'channel'; }
  if (incoming.kind === 'group' || incoming.kind === 'forum' || incoming.kind === 'thread') {
    return 'group';
  }
  return 'private';
}

export function buildInAppBannerCard(
  incoming: InAppBannerIncoming,
  labels: InAppBannerLabels,
  cardId: number = 1
): InAppBannerCard {
  const groupKey: string = bannerGroupKey(incoming.route);
  const dedupKey: string = bannerDedupKey(incoming.route);
  const scopeKind: 'private' | 'group' | 'channel' = deriveScopeKind(incoming);
  const mustMask: boolean = !incoming.allowPreview || incoming.isSecret || !incoming.previewKnown;
  const safeMediaKind: string = sanitizeBannerText(incoming.mediaKindLabel, 32) || labels.genericTitle;

  if (mustMask) {
    return {
      id: cardId,
      revision: 1,
      groupKey,
      dedupKey,
      kind: 'secret',
      scopeKind,
      title: labels.genericTitle,
      topicLabel: '',
      body: labels.genericBody,
      avatarPath: '',
      initials: '',
      colorSeed: 0,
      isMention: false,
      count: 1,
      countLabel: '',
      isPrivateFallback: true,
      spoilerOrProtected: incoming.spoilerOrProtected,
      mediaKindLabel: safeMediaKind,
      senderPrefix: '',
      accessibilityText: `${labels.genericTitle}，${labels.genericBody}`,
      route: copyBannerRoute(incoming.route),
      receivedAtMs: incoming.receivedAtMs,
      foregroundEpoch: incoming.foregroundEpoch
    };
  }

  const safeChatTitle: string = sanitizeBannerText(incoming.chatTitle, 48) || labels.genericTitle;
  let topicLabel: string = '';
  if (incoming.kind === 'forum') {
    topicLabel = sanitizeBannerText(incoming.topicTitle, 32);
  } else if (incoming.kind === 'directMessages') {
    topicLabel = labels.directMessagesSuffix;
  } else if (incoming.kind === 'thread') {
    topicLabel = labels.discussionSuffix;
  }

  // 剧透/阅后即焚/受保护内容：保留安全来源，但隐藏正文、文件名、说明、缩略图和引用，最多展示本地化媒体类型词。
  let safeBodyCore: string = '';
  if (incoming.spoilerOrProtected) {
    safeBodyCore = safeMediaKind;
  } else {
    safeBodyCore = sanitizeBannerText(incoming.previewText, 120) ||
      safeMediaKind || labels.genericBody;
  }

  // 群组 / 论坛 / 频道私信 / 讨论串展示发信人前缀；私聊与频道自身发帖省去重复署名。
  const safeSender: string = sanitizeBannerText(incoming.senderName, 36);
  const needSenderPrefix: boolean =
    safeSender !== '' &&
    incoming.kind !== 'private' &&
    incoming.kind !== 'channel';
  const senderPrefix: string = needSenderPrefix ? safeSender : '';
  const body: string = senderPrefix !== '' ? `${senderPrefix}: ${safeBodyCore}` : safeBodyCore;

  // 头像：群组/论坛/讨论串/频道私信优先使用静态发信人头像（缺失回退会话头像）；私聊与频道用会话头像。
  const preferSenderAvatar: boolean =
    incoming.kind === 'group' || incoming.kind === 'forum' ||
    incoming.kind === 'thread' || incoming.kind === 'directMessages';
  const avatarPath: string = preferSenderAvatar && !incoming.isAnonymousSender && incoming.senderAvatarPath !== ''
    ? incoming.senderAvatarPath
    : incoming.chatAvatarPath;

  const accessibilityText: string = buildBannerAccessibilityText(
    safeChatTitle, topicLabel, incoming.isMention, '', body, false, labels
  );

  return {
    id: cardId,
    revision: 1,
    groupKey,
    dedupKey,
    kind: incoming.kind,
    scopeKind,
    title: safeChatTitle,
    topicLabel,
    body,
    avatarPath,
    initials: incoming.initials,
    colorSeed: incoming.route.chatId,
    isMention: incoming.isMention,
    count: 1,
    countLabel: '',
    isPrivateFallback: false,
    spoilerOrProtected: incoming.spoilerOrProtected,
    mediaKindLabel: safeMediaKind,
    senderPrefix,
    accessibilityText,
    route: copyBannerRoute(incoming.route),
    receivedAtMs: incoming.receivedAtMs,
    foregroundEpoch: incoming.foregroundEpoch
  };
}

// 预览设置在中途切为关闭时，立即就在场与候选卡做脱敏替换；重新打开绝不追溯展开旧卡。
export function maskCardForPrivacy(card: InAppBannerCard, labels: InAppBannerLabels): InAppBannerCard {
  return {
    id: card.id,
    revision: card.revision + 1,
    groupKey: card.groupKey,
    dedupKey: card.dedupKey,
    kind: 'secret',
    scopeKind: card.scopeKind,
    title: labels.genericTitle,
    topicLabel: '',
    body: labels.genericBody,
    avatarPath: '',
    initials: '',
    colorSeed: 0,
    isMention: false,
    count: 1,
    countLabel: '',
    isPrivateFallback: true,
    spoilerOrProtected: card.spoilerOrProtected,
    mediaKindLabel: card.mediaKindLabel,
    senderPrefix: '',
    accessibilityText: `${labels.genericTitle}，${labels.genericBody}`,
    route: copyBannerRoute(card.route),
    receivedAtMs: card.receivedAtMs,
    foregroundEpoch: card.foregroundEpoch
  };
}
