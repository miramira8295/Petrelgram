// dock 胶囊两侧的留白。四个格子是 layoutWeight 均分的，藏掉「联系人」之后格子
// 会各自变宽、胶囊看着更空（issue #135）。按「保持每格宽度不变」反推：少一格
// 就把那一格的宽度均摊到两侧留白里。
//
// 纯函数：avail 是可用宽度（vp），base 是四格时的单侧留白。
export const DOCK_SIDE_PADDING: number = 40;
const FULL_ITEMS: number = 4;

export function dockSidePadding(availableVp: number, itemCount: number,
  base: number = DOCK_SIDE_PADDING): number {
  if (!Number.isFinite(availableVp) || availableVp <= 0
    || itemCount >= FULL_ITEMS || itemCount <= 0) {
    return base;
  }
  const inner: number = availableVp - base * 2;
  if (inner <= 0) {
    return base;
  }
  const perItem: number = inner / FULL_ITEMS;
  return Math.round(base + perItem * (FULL_ITEMS - itemCount) / 2);
}

// 音乐中心/迷你播放条在场时，HDS 会把 TabBar 和 miniBar（折叠态 60vp 圆球 + 8vp 间距）
// 横排在同一行内。若直接沿用旧 4 格的 12vp 留白，3 格/2 格胶囊会被拉长变形。
export const DOCK_MINI_EXTRA_VP: number = 68;
// 保证展开态播放条仍有足够宽度（>= 208vp），避免曲名与按钮挤压。
export const DOCK_MINI_MIN_ROW_VP: number = 276;

export function dockMiniSidePadding(availableVp: number, itemCount: number,
  base: number = DOCK_SIDE_PADDING, minMargin: number = 12): number {
  if (!Number.isFinite(availableVp) || availableVp <= minMargin * 2) {
    return minMargin;
  }
  const tabBarWidth: number = availableVp - dockSidePadding(availableVp, itemCount, base) * 2;
  const targetTotal: number = Math.max(DOCK_MINI_MIN_ROW_VP, tabBarWidth + DOCK_MINI_EXTRA_VP);
  return Math.max(minMargin, Math.round((availableVp - targetTotal) / 2));
}
