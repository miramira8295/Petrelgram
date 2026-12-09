import { describe, expect, it } from '@ohos/hypium';
import {
  CORNER_BOTTOM_LEFT, CORNER_BOTTOM_RIGHT, CORNER_TOP_LEFT, CORNER_TOP_RIGHT,
  DEFAULT_PANEL_CORNER_VP, MAX_CONCENTRIC_CORNER_VP, MAX_PHYSICAL_SCREEN_CORNER_VP,
  MIN_CONCENTRIC_CORNER_VP, MIN_PHYSICAL_SCREEN_CORNER_VP,
  RawRoundedCorner, ScreenCornerRadii,
  concentricCornerVp, hasPhysicalScreenCorners, homePanelBorderRadii,
  homePanelTopInsetVp, parseRoundedCornersVp
} from '../main/ets/util/screenCornerRadius';

export default function screenCornerRadiusTest() {
  describe('ScreenCornerRadius', () => {
    it('按密度将物理屏幕四角 px 正确换算并半点对齐为 vp', 0, () => {
      const raw: RawRoundedCorner[] = [
        { type: CORNER_TOP_LEFT, radius: 126 },
        { type: CORNER_TOP_RIGHT, radius: 126 },
        { type: CORNER_BOTTOM_RIGHT, radius: 128 },
        { type: CORNER_BOTTOM_LEFT, radius: 128 }
      ];
      const parsed: ScreenCornerRadii = parseRoundedCornersVp(raw, (px: number): number => px / 3);
      expect(parsed.topLeft).assertEqual(42);
      expect(parsed.topRight).assertEqual(42);
      expect(parsed.bottomRight).assertEqual(42.5);
      expect(parsed.bottomLeft).assertEqual(42.5);
    });

    it('忽略无效与负值圆角并对极大物理圆角封顶', 0, () => {
      const raw: RawRoundedCorner[] = [
        { type: CORNER_TOP_LEFT, radius: -10 },
        { type: CORNER_TOP_RIGHT, radius: 0 },
        { type: CORNER_BOTTOM_RIGHT, radius: Number.NaN },
        { type: CORNER_BOTTOM_LEFT, radius: 400 }
      ];
      const parsed: ScreenCornerRadii = parseRoundedCornersVp(raw, (px: number): number => px / 3);
      expect(parsed.topLeft).assertEqual(0);
      expect(parsed.topRight).assertEqual(0);
      expect(parsed.bottomRight).assertEqual(0);
      expect(parsed.bottomLeft).assertEqual(MAX_PHYSICAL_SCREEN_CORNER_VP);
    });

    it('物理圆角小于阈值时视为直角屏不激活同心贴合', 0, () => {
      expect(hasPhysicalScreenCorners({
        topLeft: MIN_PHYSICAL_SCREEN_CORNER_VP - 0.5,
        topRight: 8,
        bottomLeft: 0,
        bottomRight: 10
      })).assertFalse();
      expect(hasPhysicalScreenCorners({
        topLeft: 0,
        topRight: 0,
        bottomLeft: MIN_PHYSICAL_SCREEN_CORNER_VP,
        bottomRight: 0
      })).assertTrue();
    });

    it('同心内缩角按物理半径减去边距并受上下限夹紧，小圆角回退 16vp', 0, () => {
      expect(concentricCornerVp(42, 6)).assertEqual(36);
      expect(concentricCornerVp(42.5, 6)).assertEqual(36.5);
      expect(concentricCornerVp(MIN_PHYSICAL_SCREEN_CORNER_VP, 6)).assertEqual(MIN_CONCENTRIC_CORNER_VP);
      expect(concentricCornerVp(80, 0)).assertEqual(MAX_CONCENTRIC_CORNER_VP);
      expect(concentricCornerVp(8, 2)).assertEqual(DEFAULT_PANEL_CORNER_VP);
    });

    it('面板四角分别响应全包覆与仅底边贴合以及非对称圆角', 0, () => {
      const fullEnvelope: ScreenCornerRadii = homePanelBorderRadii(42, 42, 46, 46, 6, true, true);
      expect(fullEnvelope.topLeft).assertEqual(36);
      expect(fullEnvelope.topRight).assertEqual(36);
      expect(fullEnvelope.bottomLeft).assertEqual(40);
      expect(fullEnvelope.bottomRight).assertEqual(40);

      const bottomOnly: ScreenCornerRadii = homePanelBorderRadii(42, 42, 46, 46, 6, false, true);
      expect(bottomOnly.topLeft).assertEqual(DEFAULT_PANEL_CORNER_VP);
      expect(bottomOnly.topRight).assertEqual(DEFAULT_PANEL_CORNER_VP);
      expect(bottomOnly.bottomLeft).assertEqual(40);
      expect(bottomOnly.bottomRight).assertEqual(40);

      const disabled: ScreenCornerRadii = homePanelBorderRadii(42, 42, 46, 46, 6, false, false);
      expect(disabled.topLeft).assertEqual(DEFAULT_PANEL_CORNER_VP);
      expect(disabled.bottomRight).assertEqual(DEFAULT_PANEL_CORNER_VP);
    });

    it('全包覆时内部顶距扣除外边距且不小于零', 0, () => {
      expect(homePanelTopInsetVp(44, 6)).assertEqual(38);
      expect(homePanelTopInsetVp(5, 6)).assertEqual(0);
      expect(homePanelTopInsetVp(0, 6)).assertEqual(0);
    });
  });
}
