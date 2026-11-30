import { describe, expect, it } from '@ohos/hypium';
import {
  PINNED_EMPTY, PINNED_IGNORE, PINNED_JUMP, PINNED_LATEST, PINNED_LOAD, PINNED_RETRY,
  PinnedTap, PinnedTapInput, pinnedTapAction
} from '../main/ets/util/pinnedJump';

function input(
  busy: boolean, loadState: string, targetId: number, lastVisitedId: number = 0
): PinnedTapInput {
  return { busy, loadState, targetId, lastVisitedId };
}

const NOT_LOADED: (id: number) => number = (_id: number): number => -1;

export default function pinnedJumpTest() {
  describe('pinnedJump', () => {
    it('守卫未过期时什么都不做', 0, () => {
      expect(pinnedTapAction(input(true, 'ready', 30), NOT_LOADED).kind)
        .assertEqual(PINNED_IGNORE);
    });

    it('置顶列表取失败 → 重取', 0, () => {
      expect(pinnedTapAction(input(false, 'error', 30), NOT_LOADED).kind)
        .assertEqual(PINNED_RETRY);
      // 守卫优先于重取。
      expect(pinnedTapAction(input(true, 'error', 30), NOT_LOADED).kind)
        .assertEqual(PINNED_IGNORE);
    });

    it('一条置顶都没有 → 把条清掉', 0, () => {
      expect(pinnedTapAction(input(false, 'ready', 0), NOT_LOADED).kind)
        .assertEqual(PINNED_EMPTY);
    });

    it('目标已在列表里 → 直接滚过去', 0, () => {
      const t: PinnedTap = pinnedTapAction(
        input(false, 'ready', 30), (id: number): number => id === 30 ? 7 : -1);
      expect(t.kind).assertEqual(PINNED_JUMP);
      expect(t.targetId).assertEqual(30);
      expect(t.index).assertEqual(7);
    });

    it('目标不在窗口内 → 先去取', 0, () => {
      const t: PinnedTap = pinnedTapAction(input(false, 'ready', 20), NOT_LOADED);
      expect(t.kind).assertEqual(PINNED_LOAD);
      expect(t.targetId).assertEqual(20);
    });

    it('最后一条已成功定位后再点回最新', 0, () => {
      expect(pinnedTapAction(input(false, 'ready', 10, 10), NOT_LOADED).kind)
        .assertEqual(PINNED_LATEST);
    });

    it('刚读过相邻的一条也继续定位当前条目', 0, () => {
      const t = pinnedTapAction(input(false, 'ready', 10, 11), (): number => 3);
      expect(t.kind).assertEqual(PINNED_JUMP);
      expect(t.targetId).assertEqual(10);
    });

    it('清除轮播状态后再次定位显示的置顶', 0, () => {
      const t = pinnedTapAction(input(false, 'ready', 10), (): number => 3);
      expect(t.kind).assertEqual(PINNED_JUMP);
    });

    it('仅有一条置顶时先定位消息，成功后才能回最新', 0, () => {
      expect(pinnedTapAction(input(false, 'ready', 10), NOT_LOADED).kind).assertEqual(PINNED_LOAD);
      expect(pinnedTapAction(input(false, 'ready', 10, 10), NOT_LOADED).kind).assertEqual(PINNED_LATEST);
    });

    it('已读过的置顶被清空，忽略原来的回最新动作', 0, () => {
      expect(pinnedTapAction(input(false, 'ready', 0, 10), NOT_LOADED).kind).assertEqual(PINNED_EMPTY);
    });
  });
}
