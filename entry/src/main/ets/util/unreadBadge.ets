// 「↓」按钮右上角那颗未读数角标的尺寸与落点。
//
// 容器与圆钮等宽，换手后两侧留白一致。角标随位数变宽，右边缘始终对齐圆钮。
import { formatViewCount } from './viewCountChannel';

export const SCROLL_FAB_DIAMETER: number = 46;
export const BADGE_RIGHT_EDGE: number = SCROLL_FAB_DIAMETER;
export const BADGE_HEIGHT: number = 22;

// 三位数以上（2026-09-23 从 99+ 提上来，#225 起改缩写）。4 个字符那档 41：12fp 中粗数字约
// 6.8vp/字，加左右各 ~6 的内边距，最宽一档仍在按钮范围内。
export const BADGE_TEXT_CAP: number = 999;

export function unreadBadgeWidth(count: number): number {
  if (count > BADGE_TEXT_CAP) {
    return 41;
  }
  if (count > 99) {
    return 34;
  }
  return count > 9 ? 27 : 22;
}

export function unreadBadgeOffsetX(count: number): number {
  return BADGE_RIGHT_EDGE - unreadBadgeWidth(count);
}

// 角标上的文字。三位数以内原样；超过 999 缩写成 1.2K / 52K / 1.2M（#225：
// 原来一律 999+，几千和几十万看不出差别）。缩写与浏览量同一套、向下取整，
// 最长 4 个字符，仍落在最宽那档里。会话列表行与「↓」按钮共用。
export function unreadBadgeText(count: number): string {
  return count > BADGE_TEXT_CAP ? formatViewCount(count) : `${count}`;
}
