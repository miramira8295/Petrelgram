// 折叠屏开合 / 单双栏切换 / 网格列数变更时的阅读焦点连续性纯计算工具（无 Kit 依赖）。

// 视口宽度变化达到该阈值（vp）才视为发生形态/分栏切换，忽略首次测量与亚像素抖动。
export const FOLD_WIDTH_RESTORE_THRESHOLD_VP: number = 24;

export function shouldRestoreViewportAnchorOnWidthChange(
  prevWidthVp: number,
  nextWidthVp: number,
  thresholdVp: number = FOLD_WIDTH_RESTORE_THRESHOLD_VP
): boolean {
  if (!Number.isFinite(prevWidthVp) || !Number.isFinite(nextWidthVp)) {
    return false;
  }
  if (prevWidthVp <= 0 || nextWidthVp <= 0) {
    return false;
  }
  return Math.abs(nextWidthVp - prevWidthVp) >= thresholdVp;
}

// 列表开合焦点恢复索引：已在顶部（logicalIndex <= 0）或空列表返回 -1（无需跳动）；
// 其余夹紧在有效数据范围内，并加上头部占位行偏移（如 MainTabBody 的归档行 offset=1）。
export function computeListRestoreIndex(
  logicalIndex: number,
  itemCount: number,
  headerOffset: number = 0
): number {
  if (!Number.isFinite(logicalIndex) || !Number.isFinite(itemCount) ||
    logicalIndex <= 0 || itemCount <= 0) {
    return -1;
  }
  const safeOffset: number = Number.isFinite(headerOffset) && headerOffset > 0
    ? Math.floor(headerOffset) : 0;
  const clamped: number = Math.min(Math.floor(logicalIndex), Math.floor(itemCount) - 1);
  return clamped + safeOffset;
}

// 自适应多列网格列数变化时的首项锚点恢复索引。
export function computeGridRestoreIndex(firstVisibleIndex: number, totalCount: number): number {
  if (!Number.isFinite(firstVisibleIndex) || !Number.isFinite(totalCount) ||
    firstVisibleIndex <= 0 || totalCount <= 0) {
    return -1;
  }
  return Math.min(Math.floor(firstVisibleIndex), Math.floor(totalCount) - 1);
}
