import { describe, expect, it } from '@ohos/hypium';
import {
  drawerTopOverlap, emojiDrawerHeight, mediaPanelColumns, mediaPanelTemplate, EmojiDrawerState
} from '../main/ets/pages/chat/EmojiDrawerState';

export default function emojiDrawerTest() {
  describe('EmojiDrawer', (): void => {
    it('compact_keeps_existing_height', 0, (): void => {
      expect(emojiDrawerHeight(800, 100, 76, 24, false)).assertEqual(312);
    });
    it('expanded_reserves_header_composer_and_safe_area', 0, (): void => {
      expect(emojiDrawerHeight(800, 100, 76, 24, true)).assertEqual(592);
    });
    it('compact_clamps_to_short_window', 0, (): void => {
      expect(emojiDrawerHeight(300, 100, 76, 24, false)).assertEqual(92);
      expect(emojiDrawerHeight(100, 100, 76, 24, true)).assertEqual(0);
    });
    it('composer_growth_reduces_expanded_height', 0, (): void => {
      expect(emojiDrawerHeight(800, 100, 176, 24, true)).assertEqual(492);
    });
    // 回归：草稿变多行、输入栏变高时，紧凑态面板高度不能再跟着缩水。
    it('compact_ignores_composer_growth', 0, (): void => {
      expect(emojiDrawerHeight(600, 100, 76, 24, false)).assertEqual(312);
      expect(emojiDrawerHeight(600, 100, 176, 24, false)).assertEqual(312);
    });
    // 但输入栏真长到放不下时，面板必须让位，不能把输入框挤出视口。
    it('compact_yields_when_composer_no_longer_fits', 0, (): void => {
      expect(emojiDrawerHeight(600, 100, 420, 24, false)).assertEqual(148);
    });
    // 键盘↔表情切换不跳：抽屉总高（卡片 + 安全区）与键盘占用的高度一致。
    it('compact_matches_ime_height', 0, (): void => {
      const state = new EmojiDrawerState();
      state.measureViewport(800);
      state.measureComposer(76);
      state.setImeHeight(400);
      expect(state.height(100, 24)).assertEqual(376);
      expect(state.totalHeight(100, 24)).assertEqual(400);
      state.setImeHeight(0);
      expect(state.height(100, 24)).assertEqual(312);
    });
    // 键盘再高也不能把抽屉顶出可视区。
    it('ime_height_never_overflows_window', 0, (): void => {
      expect(emojiDrawerHeight(500, 100, 76, 24, false, 600)).assertEqual(292);
    });
    it('short_keyboard_preserves_default_grid_for_both_entries', 0, (): void => {
      const state = new EmojiDrawerState();
      state.measureViewport(844);
      const direct: number = state.totalHeight(100, 28);
      state.setImeHeight(333.9);
      expect(state.height(100, 28)).assertEqual(312);
      expect(state.totalHeight(100, 28)).assertEqual(direct);
      state.setImeHeight(220);
      expect(state.totalHeight(100, 28)).assertEqual(direct);
    });
    it('unmeasured_first_open_uses_same_minimum', 0, (): void => {
      const state = new EmojiDrawerState();
      state.setImeHeight(220);
      expect(state.totalHeight(100, 28)).assertEqual(340);
      state.measureViewport(844);
      expect(state.totalHeight(100, 28)).assertEqual(340);
      state.setImeHeight(400);
      expect(state.totalHeight(100, 28)).assertEqual(400);
    });
    it('short_window_overrides_default_minimum', 0, (): void => {
      expect(emojiDrawerHeight(300, 100, 76, 28, false, 220)).assertEqual(88);
      expect(emojiDrawerHeight(200, 100, 176, 28, false, 400)).assertEqual(0);
    });
    it('expanded_is_not_forced_to_keyboard_or_default_height', 0, (): void => {
      expect(emojiDrawerHeight(800, 100, 176, 24, true, 200)).assertEqual(492);
      expect(emojiDrawerHeight(800, 100, 176, 24, true, 600)).assertEqual(492);
    });
    it('new_lower_keyboard_and_new_window_replace_old_budget', 0, (): void => {
      const state = new EmojiDrawerState();
      state.measureViewport(844);
      state.setImeHeight(480);
      expect(state.totalHeight(100, 28)).assertEqual(480);
      state.setImeHeight(220);
      expect(state.totalHeight(100, 28)).assertEqual(340);
      state.measureViewport(400);
      expect(state.totalHeight(100, 28)).assertEqual(216);
      state.closingExpanded = true;
      expect(state.cardHeight(100, 28)).assertEqual(188);
    });
    it('uses_pane_width_for_columns', 0, (): void => {
      expect(mediaPanelColumns(380, 'sticker')).assertEqual(5);
      expect(mediaPanelColumns(740, 'sticker')).assertEqual(10);
      expect(mediaPanelColumns(360, 'gif')).assertEqual(2);
      expect(mediaPanelColumns(740, 'gif')).assertEqual(4);
      expect(mediaPanelColumns(30, 'emoji')).assertEqual(1);
    });
    it('template_matches_count', 0, (): void => {
      expect(mediaPanelTemplate(3)).assertEqual('1fr 1fr 1fr');
    });
    it('back_collapses_only_once', 0, (): void => {
      const state = new EmojiDrawerState(); state.expanded = true;
      expect(state.collapse()).assertTrue(); expect(state.collapse()).assertFalse();
    });
    it('invalid_measurement_does_not_erase_layout', 0, (): void => {
      const state = new EmojiDrawerState(); state.measureViewport(800); state.measureComposer(76);
      state.measureViewport(0); state.measureComposer(Number.NaN); state.expanded = true;
      expect(state.height(100, 24)).assertEqual(592);
      state.measureViewport(400); expect(state.height(100, 24)).assertEqual(192);
    });
    it('lift_matches_shell_without_extra_overlap', 0, (): void => {
      const state = new EmojiDrawerState();
      state.measureViewport(800);
      state.measureComposer(76);
      expect(drawerTopOverlap(28, false)).assertEqual(0);
      expect(drawerTopOverlap(0, false)).assertEqual(0);
      expect(drawerTopOverlap(28, true)).assertEqual(0);
      expect(state.totalHeight(100, 28)).assertEqual(340);
      expect(state.liftHeight(100, 28)).assertEqual(340);
      expect(state.topOverlap(28)).assertEqual(0);
      state.closingToIme = true;
      expect(state.topOverlap(28)).assertEqual(0);
    });
    it('resolved_top_height_respects_cur_resize_clamp', 0, (): void => {
      const state = new EmojiDrawerState();
      expect(state.resolvedTopHeight(0)).assertEqual(0);
      state.fullViewportH = 800;
      state.curResizeH = 500;
      expect(state.resolvedTopHeight(100)).assertEqual(500);
      expect(state.resolvedTopHeight(350)).assertEqual(450);
      state.closingImeToDrawer = true;
      expect(state.resolvedTopHeight(100)).assertEqual(700);
    });
    it('drawer_step_scroll_delta_tracks_open_close_and_clamps_rest_floor', 0, (): void => {
      const state = new EmojiDrawerState();
      state.fullViewportH = 800;
      // Opening 0 -> 100 moves top down by 100 while bottomGap shrinks 24 (30 -> 6): net +76.
      expect(state.drawerStepScrollDelta(0, 100, 30, 6, false)).assertEqual(76);
      // Closing 100 -> 24 moves bubbles down cleanly: (700 - 6) - (776 - 6) = -76.
      expect(state.drawerStepScrollDelta(100, 24, 30, 6, false)).assertEqual(-76);
      // Closing through the final [24, 0] ramp absorbs the gap expansion 1:1 -> zero delta.
      expect(state.drawerStepScrollDelta(24, 0, 30, 6, false)).assertEqual(0);
      // While curResizeH clamps both heights, net scroll delta is zero.
      state.curResizeH = 500;
      expect(state.drawerStepScrollDelta(200, 100, 30, 6, false)).assertEqual(0);
    });
  });
}
