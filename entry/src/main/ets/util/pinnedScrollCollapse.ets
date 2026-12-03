// 聊天页置顶消息条的滑动自动收起 / 反向滑展开状态机（issue #227）。
//
// 与 util/folderBarCollapse 同源（同方向累计、反向即清零），避免惯性末尾或手指微抖
// 让置顶条反复闪烁；区别在于置顶条还有「按钮手动关闭」态——手动关闭时滑动绝不再
// 出现，而滑动自动收起时点顶栏箭头会直接重新展示，而不是误切进手动关闭。

// 同方向累计滑过这么多（vp）才触发收起或展开（与首页文件夹条 24vp 保持一致）。
export const PINNED_SCROLL_COLLAPSE_VP: number = 24;
export const PINNED_SCROLL_EXPAND_VP: number = 24;

// 每次收起/展开动画约 300ms；过渡期间忽略零星滚动残差，避免动画中反跳。
export const PINNED_SCROLL_TOGGLE_COOLDOWN_MS: number = 320;

export interface PinnedScrollCollapseStep {
  collapsed: boolean;
  accumulated: number;
  changed: boolean;
}

// delta：List.onDidScroll 的第一个参数（正 = 向下浏览 / 内容上移，负 = 反向滑）。
// eligible：仅在「存在置顶消息且未被用户手动关闭」时为真。
export function nextPinnedScrollCollapse(
  collapsed: boolean,
  accumulated: number,
  delta: number,
  eligible: boolean
): PinnedScrollCollapseStep {
  if (!eligible) {
    return { collapsed: false, accumulated: 0, changed: false };
  }
  if (!Number.isFinite(delta) || delta === 0) {
    return { collapsed: collapsed, accumulated: accumulated, changed: false };
  }
  const sameDirection: boolean = (delta > 0) === (accumulated > 0) || accumulated === 0;
  const acc: number = sameDirection ? accumulated + delta : delta;
  if (!collapsed && acc >= PINNED_SCROLL_COLLAPSE_VP) {
    return { collapsed: true, accumulated: 0, changed: true };
  }
  if (collapsed && acc <= -PINNED_SCROLL_EXPAND_VP) {
    return { collapsed: false, accumulated: 0, changed: true };
  }
  return { collapsed: collapsed, accumulated: acc, changed: false };
}
