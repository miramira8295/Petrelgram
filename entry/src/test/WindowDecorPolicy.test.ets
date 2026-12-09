import { describe, expect, it } from '@ohos/hypium';
import {
  DESKTOP_MIN_WINDOW_HEIGHT_VP, DESKTOP_MIN_WINDOW_WIDTH_VP,
  WIN_STATUS_FLOATING, WIN_STATUS_FULL_SCREEN, WIN_STATUS_MAXIMIZE,
  WIN_STATUS_MINIMIZE, WIN_STATUS_SPLIT_SCREEN, WIN_STATUS_UNDEFINED,
  WindowSizeLimitsPx, desktopWindowLimitsPx, rightCornerAvoidForPane,
  shouldMatchBottomTopMargin, shouldUseImmersiveWindowDecor,
  titleButtonAvoidRightVp
} from '../main/ets/util/windowDecorPolicy';

export default function windowDecorPolicyTest(): void {
  describe('WindowDecorPolicy', () => {
    it('手机与平板常规全屏不启用沉浸标题栏，2in1 与自由多窗按窗口状态激活', 0, (): void => {
      expect(shouldUseImmersiveWindowDecor('phone', false, WIN_STATUS_FULL_SCREEN)).assertFalse();
      expect(shouldUseImmersiveWindowDecor('tablet', false, WIN_STATUS_FULL_SCREEN)).assertFalse();
      expect(shouldUseImmersiveWindowDecor('tablet', true, WIN_STATUS_FLOATING)).assertTrue();
      expect(shouldUseImmersiveWindowDecor('tablet', true, WIN_STATUS_MINIMIZE)).assertFalse();
      expect(shouldUseImmersiveWindowDecor('2in1', false, WIN_STATUS_FLOATING)).assertTrue();
      expect(shouldUseImmersiveWindowDecor('2in1', false, WIN_STATUS_MAXIMIZE)).assertTrue();
      expect(shouldUseImmersiveWindowDecor('2in1', false, WIN_STATUS_FULL_SCREEN)).assertTrue();
      expect(shouldUseImmersiveWindowDecor('2in1', false, WIN_STATUS_SPLIT_SCREEN)).assertTrue();
      expect(shouldUseImmersiveWindowDecor('2in1', false, WIN_STATUS_UNDEFINED)).assertFalse();
      expect(shouldUseImmersiveWindowDecor('2in1', false, WIN_STATUS_MINIMIZE)).assertFalse();
    });

    it('右上三键避让按 vp 宽度与右边距向上取整，非沉浸或无效矩形返回 0', 0, (): void => {
      expect(titleButtonAvoidRightVp(112, 16, false)).assertEqual(0);
      expect(titleButtonAvoidRightVp(0, 16, true)).assertEqual(0);
      expect(titleButtonAvoidRightVp(-10, 16, true)).assertEqual(0);
      expect(titleButtonAvoidRightVp(Number.NaN, 16, true)).assertEqual(0);
      expect(titleButtonAvoidRightVp(112.2, 15.1, true)).assertEqual(128);
      expect(titleButtonAvoidRightVp(108, -4, true)).assertEqual(108);
    });

    it('仅最右侧面板应用右上避让，分栏左侧栏归零', 0, (): void => {
      expect(rightCornerAvoidForPane(128, true)).assertEqual(128);
      expect(rightCornerAvoidForPane(128, false)).assertEqual(0);
      expect(rightCornerAvoidForPane(0, true)).assertEqual(0);
      expect(rightCornerAvoidForPane(Number.NaN, true)).assertEqual(0);
    });

    it('最小窗口尺寸按密度换算为 px，非法密度回退 1', 0, (): void => {
      const scaled: WindowSizeLimitsPx = desktopWindowLimitsPx(2);
      expect(scaled.minWidth).assertEqual(DESKTOP_MIN_WINDOW_WIDTH_VP * 2);
      expect(scaled.minHeight).assertEqual(DESKTOP_MIN_WINDOW_HEIGHT_VP * 2);
      const fallbackZero: WindowSizeLimitsPx = desktopWindowLimitsPx(0);
      expect(fallbackZero.minWidth).assertEqual(DESKTOP_MIN_WINDOW_WIDTH_VP);
      expect(fallbackZero.minHeight).assertEqual(DESKTOP_MIN_WINDOW_HEIGHT_VP);
      const fallbackNaN: WindowSizeLimitsPx = desktopWindowLimitsPx(Number.NaN);
      expect(fallbackNaN.minWidth).assertEqual(DESKTOP_MIN_WINDOW_WIDTH_VP);
      expect(fallbackNaN.minHeight).assertEqual(DESKTOP_MIN_WINDOW_HEIGHT_VP);
    });

    it('沉浸标题栏开启时不拉齐顶部边距到基准值，非沉浸保留原判据', 0, (): void => {
      expect(shouldMatchBottomTopMargin(0, true, true)).assertFalse();
      expect(shouldMatchBottomTopMargin(24, true, true)).assertFalse();
      expect(shouldMatchBottomTopMargin(0, false, true)).assertTrue();
      expect(shouldMatchBottomTopMargin(24, false, false)).assertFalse();
    });
  });
}
