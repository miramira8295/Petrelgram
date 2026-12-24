// 会话列表项未读提醒呈现模型与纯函数：
// - 摘要行右侧（Row 2 End）：展示独立橙色 @ + B 方案未读数量浅色底标（静音用灰底）；
//   未静音且有未读计数时在底标右侧附加橙色提醒圆点（静音不显示橙点）；
//   无计数但手动标记未读时展示单圆点（未静音橙点、静音灰点）；
// - 头像角标：仅在超级群左轨（forumDrawerOpen）时显示紧凑未读底标，并压制右下角状态角标避免重叠。

import { unreadBadgeText } from './unreadBadge';

export type ChatRowUnreadKind = 'none' | 'pill' | 'dot';

export interface ChatRowUnreadBadgeState {
  kind: ChatRowUnreadKind;
  label: string;
  showMention: boolean;
  showRightAlertDot: boolean;
  muted: boolean;
  pillMinHeightVp: number;
  pillMinWidthVp: number;
  pillPadHVp: number;
  pillRadiusVp: number;
  mentionGapVp: number;
}

export interface ChatRowLayoutSizing {
  sidePadVp: number;
  avatarGapVp: number;
  titleFontFp: number;
  previewFontFp: number;
  folderTagMaxWidthVp: number;
  dividerStartVp: number;
}

// 320vp 窄栏判定阈值（留出 20vp 裕度覆盖折叠屏外屏与分屏窄窗）。
export const CHAT_ROW_NARROW_WIDTH_VP: number = 340;

export function isNarrowChatListWidth(screenWidthVp: number): boolean {
  return screenWidthVp > 0 && screenWidthVp <= CHAT_ROW_NARROW_WIDTH_VP;
}

export function resolveChatRowUnreadBadge(
  unreadCount: number,
  unreadMentionCount: number,
  isMarkedUnread: boolean,
  muted: boolean,
  narrow: boolean
): ChatRowUnreadBadgeState {
  const showMention: boolean = unreadMentionCount > 0;
  let kind: ChatRowUnreadKind = 'none';
  let label: string = '';
  if (unreadCount > 0) {
    kind = 'pill';
    label = unreadBadgeText(unreadCount);
  } else if (isMarkedUnread) {
    kind = 'dot';
  }
  // 橙色圆点提醒仅对未静音且有未读计数的会话附在数字胶囊右侧；
  // 静音会话不显示橙点，手动标记未读本身已渲染单个圆点，不重复叠加。
  const showRightAlertDot: boolean = !muted && kind === 'pill';
  return {
    kind,
    label,
    showMention,
    showRightAlertDot,
    muted,
    pillMinHeightVp: 20,
    pillMinWidthVp: 20,
    pillPadHVp: 6,
    pillRadiusVp: 10,
    mentionGapVp: narrow ? 4 : 6
  };
}

// 首页连续面板的文字/边距/分隔线起点度量：
// 常规：左右 17vp、图文 14vp、标题 16fp、摘要 14fp、标签上限 58vp、正文起点 79vp（48头像）。
// 320vp 窄屏：左右 12vp、图文 10vp、标签上限 36vp、正文起点 70vp。
export function resolveContinuousPanelSizing(
  compact: boolean,
  narrow: boolean,
  avatarSize: number
): ChatRowLayoutSizing {
  const sidePadVp: number = narrow ? 12 : 17;
  const avatarGapVp: number = narrow ? 10 : 14;
  return {
    sidePadVp,
    avatarGapVp,
    titleFontFp: compact ? 16 : 16.5,
    previewFontFp: 14,
    folderTagMaxWidthVp: narrow ? 36 : 58,
    dividerStartVp: sidePadVp + avatarSize + avatarGapVp
  };
}

// 草稿或输入动态生效时严禁沿用上一条媒体的 18vp 缩略图（UED §03 修正项）。
export function shouldShowChatPreviewThumb(
  enabled: boolean,
  draft: string,
  typingText: string,
  thumb: string
): boolean {
  return enabled && draft === '' && typingText === '' && thumb !== '';
}

// 普通私聊/密聊来信且发送者与会话标题相同时省去重复前缀；群聊/论坛与自己发出的「你」保留。
export function shouldOmitDuplicatePrivateSender(
  kind: string,
  senderName: string,
  chatTitle: string
): boolean {
  if (senderName === '' || chatTitle === '') {
    return false;
  }
  return (kind === 'private' || kind === 'secret') && senderName === chatTitle;
}

// 仅在置顶区最后一条且其后紧跟非置顶会话时返回 true，用于绘制正文起点短分隔线。
// 单趟 O(N) 在列表发布时随 ChatRowFlags 下发，行内零跨行查询。
export function computePinnedBoundaries(pinnedFlags: boolean[]): boolean[] {
  const len: number = pinnedFlags.length;
  const result: boolean[] = new Array<boolean>(len);
  for (let i = 0; i < len; i++) {
    result[i] = pinnedFlags[i] && i + 1 < len && !pinnedFlags[i + 1];
  }
  return result;
}

// 论坛左侧窄栏展开时，头像右下角要显示未读底标，此时压制在线/自毁/直播角标防止两层圆角叠加。
export function shouldSuppressAvatarCornerBadge(
  forumDrawerOpen: boolean,
  listKey: string,
  unreadCount: number
): boolean {
  return forumDrawerOpen && listKey !== 'archive' && unreadCount > 0;
}
