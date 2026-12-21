import { describe, expect, it } from '@ohos/hypium';
import { DOCK_SIDE_PADDING, dockMiniSidePadding, dockSidePadding } from '../main/ets/util/mainTabsWidth';

export default function mainTabsWidthTest() {
  describe('dockSidePadding', () => {
    it('四格时就是基准留白', 0, (): void => {
      expect(dockSidePadding(360, 4)).assertEqual(DOCK_SIDE_PADDING);
    });
    it('三格时把空出的一格均摊到两侧', 0, (): void => {
      // 360 - 80 = 280 内宽，每格 70；少一格 → 每侧多 35
      expect(dockSidePadding(360, 3)).assertEqual(75);
    });
    it('宽度未知或异常时退回基准', 0, (): void => {
      expect(dockSidePadding(0, 3)).assertEqual(DOCK_SIDE_PADDING);
      expect(dockSidePadding(Number.NaN, 3)).assertEqual(DOCK_SIDE_PADDING);
      expect(dockSidePadding(60, 3)).assertEqual(DOCK_SIDE_PADDING);
      expect(dockSidePadding(360, 0)).assertEqual(DOCK_SIDE_PADDING);
    });
    it('迷你条在场时按当前格数计算留白，避免胶囊被拉长变形', 0, (): void => {
      expect(dockMiniSidePadding(376, 3)).assertEqual(43);
      expect(dockMiniSidePadding(376, 2)).assertEqual(50);
      expect(dockMiniSidePadding(360, 3)).assertEqual(41);
      expect(dockMiniSidePadding(320, 3)).assertEqual(22);
      expect(dockMiniSidePadding(280, 3)).assertEqual(12);
    });
    it('迷你条宽度异常时退回最小边距', 0, (): void => {
      expect(dockMiniSidePadding(0, 3)).assertEqual(12);
      expect(dockMiniSidePadding(Number.NaN, 3)).assertEqual(12);
      expect(dockMiniSidePadding(20, 3)).assertEqual(12);
    });
  });
}
