import { describe, it, expect } from '@ohos/hypium';
import {
  FOLDER_RAIL_MIN_WINDOW_VP, FOLDER_RAIL_NAV_MIN, showSplitFolderRail,
  splitNavMinWidth, splitNavMaxWidth, splitContentMinWidth
} from '../main/ets/util/splitMetrics';

import { resolveSplitNavWidth } from '../main/ets/util/splitNavWidth';

// 分栏起作用的最窄窗口（NavigationMode.Auto 的断点）。
const SPLIT_MIN_W: number = 600;
function restingWidth(w: number): number {
  const min: number = splitNavMinWidth(w);
  const max: number = splitNavMaxWidth(w);
  return resolveSplitNavWidth(0, min, max);
}

export default function splitMetricsTest(): void {
  describe('splitMetrics', (): void => {

    // 约束 1：官方大屏 UX 标准 3.2.2.4——navBar 不超过窗口宽的 40%。
    it('左栏上限不越窗口宽的 40%', 0, (): void => {
      const widths: number[] = [600, 667, 720, 800, 900, 1137, 1440, 2560];
      for (let i = 0; i < widths.length; i++) {
        const w: number = widths[i];
        expect(splitNavMaxWidth(w) <= Math.ceil(w * 0.4)).assertTrue();
      }
    });

    // 约束 2：maxWidth + minContentWidth 必须放得下，否则两个约束互相打架，
    // HdsNavigation 怎么裁决没有文档。这是本次修的第二个问题。
    it('左栏上限加右栏下限永远不超过窗口宽', 0, (): void => {
      for (let w = SPLIT_MIN_W; w <= 2560; w += 1) {
        expect(splitNavMaxWidth(w) + splitContentMinWidth(w) <= w).assertTrue();
      }
    });

    // 约束 3：enableDragBar(true) 必须真拖得动。这是本次修的第一个问题：
    // 老取值在 600–800vp 上 minWidth === maxWidth，把手画得出、拖不动。
    it('分栏区间内始终有可拖行程', 0, (): void => {
      for (let w = SPLIT_MIN_W; w <= 2560; w += 1) {
        expect(splitNavMaxWidth(w) - splitNavMinWidth(w) >= 40).assertTrue();
      }
    });

    it('区间合法：minWidth 不大于 maxWidth（含不分栏的手机宽度）', 0, (): void => {
      for (let w = 240; w <= 2560; w += 1) {
        expect(splitNavMinWidth(w) <= splitNavMaxWidth(w)).assertTrue();
      }
    });

    // 四个断点的验算。600 是分栏临界点，667 是右栏能拿满 400 的最窄窗口，
    // 720/800 是折叠屏内屏与平板分屏的常见值。
    it('W=600（分栏临界点）', 0, (): void => {
      expect(splitNavMinWidth(600)).assertEqual(200);
      expect(splitNavMaxWidth(600)).assertEqual(240);
      expect(splitContentMinWidth(600)).assertEqual(360);
      // 静息 240 = 正好 40%，右栏 360。
      expect(restingWidth(600)).assertEqual(240);
    });

    it('W=667（右栏刚好够 400 的最窄窗口）', 0, (): void => {
      expect(splitNavMinWidth(667)).assertEqual(226);
      expect(splitNavMaxWidth(667)).assertEqual(266);
      expect(splitContentMinWidth(667)).assertEqual(400);
      expect(restingWidth(667)).assertEqual(266);
    });

    it('W=720', 0, (): void => {
      expect(splitNavMinWidth(720)).assertEqual(248);
      expect(splitNavMaxWidth(720)).assertEqual(288);
      expect(splitContentMinWidth(720)).assertEqual(400);
      expect(restingWidth(720)).assertEqual(288);
    });

    it('W=800', 0, (): void => {
      expect(splitNavMinWidth(800)).assertEqual(280);
      expect(splitNavMaxWidth(800)).assertEqual(320);
      expect(splitContentMinWidth(800)).assertEqual(400);
      expect(restingWidth(800)).assertEqual(320);
    });

    it('W=1137（平板真机）默认左栏占 40%', 0, (): void => {
      expect(restingWidth(1137)).assertEqual(454);
      expect(splitContentMinWidth(1137)).assertEqual(400);
    });

    it('超宽屏的默认宽度也取 40%，支持向左拖窄', 0, (): void => {
      expect(restingWidth(2560)).assertEqual(1024);
      expect(splitNavMinWidth(2560)).assertEqual(480);
    });

    it('三折叠 G 态（1061/1107vp）自动开启三栏文件夹纵栏，且左栏下限不超过上限', 0, (): void => {
      expect(FOLDER_RAIL_MIN_WINDOW_VP).assertEqual(1040);
      expect(showSplitFolderRail(1039, true, 2)).assertFalse();
      expect(showSplitFolderRail(1040, true, 0)).assertFalse();
      expect(showSplitFolderRail(1061, false, 2)).assertFalse();
      expect(showSplitFolderRail(1061, true, 1)).assertTrue();
      expect(showSplitFolderRail(1107, true, 3)).assertTrue();
      for (let w = FOLDER_RAIL_MIN_WINDOW_VP; w <= 2560; w += 1) {
        expect(FOLDER_RAIL_NAV_MIN <= splitNavMaxWidth(w)).assertTrue();
      }
    });

    // 分栏判据（会不会分栏、dock 形态）已迁到 util/layoutBreakpoint 改读系统断点，
    // 对应用例见 LayoutBreakpoint.test。本文件只测分栏成立后两栏的宽度算式。
  });
}
