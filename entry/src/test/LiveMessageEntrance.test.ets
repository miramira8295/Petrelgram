import { describe, expect, it } from '@ohos/hypium';
import {
  LIVE_MESSAGE_BURST_ANIM_LIMIT,
  LIVE_MESSAGE_ENTER_DELAY_MS,
  LIVE_MESSAGE_ENTER_DURATION_MS,
  LIVE_MESSAGE_SMOOTH_MAX_DISTANCE_ROWS,
  liveTailAppendRowIds,
  planLiveTailPush,
  shouldSuppressScrollSideEffects
} from '../main/ets/util/liveMessageEntrance';

export default function liveMessageEntranceTest() {
  describe('liveMessageEntrance', () => {
    it('detects pure tail append rowIds including empty chat first message', 0, () => {
      expect(liveTailAppendRowIds([10, 20], [10, 20, 30])).assertDeepEquals([30]);
      expect(liveTailAppendRowIds([10, 20], [10, 20, 30, 31])).assertDeepEquals([30, 31]);
      expect(liveTailAppendRowIds([], [101])).assertDeepEquals([101]);
    });

    it('rejects unchanged length, prepends, reloads, and bursts above limit', 0, () => {
      // Send-ack replacing message id keeps same length and rowId: must not animate again.
      expect(liveTailAppendRowIds([10, 20], [10, 20])).assertDeepEquals([]);
      // History prepend changes anchor at prevLen - 1.
      expect(liveTailAppendRowIds([10, 20], [5, 10, 20])).assertDeepEquals([]);
      // Reload changes anchor completely.
      expect(liveTailAppendRowIds([10, 20], [50, 60, 70])).assertDeepEquals([]);
      // Burst above LIVE_MESSAGE_BURST_ANIM_LIMIT falls back to non-animated snap.
      const burst: number[] = [20];
      for (let i = 1; i <= LIVE_MESSAGE_BURST_ANIM_LIMIT + 1; i++) {
        burst.push(20 + i);
      }
      expect(liveTailAppendRowIds([20], burst)).assertDeepEquals([]);
    });

    it('plans smooth_scroll_to_index for scrollable tail appends with synced delay', 0, () => {
      const plan = planLiveTailPush({
        durationMs: LIVE_MESSAGE_ENTER_DURATION_MS,
        appendedCount: 1,
        stackFromEnd: false,
        userScrolling: false,
        distanceFromTailRows: 1
      });
      expect(plan.mode).assertEqual('smooth_scroll_to_index');
      expect(plan.enterDurationMs).assertEqual(LIVE_MESSAGE_ENTER_DURATION_MS);
      expect(plan.enterDelayMs).assertEqual(LIVE_MESSAGE_ENTER_DELAY_MS);
    });

    it('plans short_animate_to with zero delay when underfilled stackFromEnd is active', 0, () => {
      const plan = planLiveTailPush({
        durationMs: LIVE_MESSAGE_ENTER_DURATION_MS,
        appendedCount: 1,
        stackFromEnd: true,
        userScrolling: false,
        distanceFromTailRows: 0
      });
      expect(plan.mode).assertEqual('short_animate_to');
      expect(plan.enterDurationMs).assertEqual(LIVE_MESSAGE_ENTER_DURATION_MS);
      expect(plan.enterDelayMs).assertEqual(0);
    });

    it('returns none when effects disabled, user scrolling, bursting, or far from tail', 0, () => {
      expect(planLiveTailPush({
        durationMs: 0, appendedCount: 1, stackFromEnd: false, userScrolling: false, distanceFromTailRows: 1
      }).mode).assertEqual('none');
      expect(planLiveTailPush({
        durationMs: 240, appendedCount: 1, stackFromEnd: false, userScrolling: true, distanceFromTailRows: 1
      }).mode).assertEqual('none');
      expect(planLiveTailPush({
        durationMs: 240, appendedCount: LIVE_MESSAGE_BURST_ANIM_LIMIT + 1,
        stackFromEnd: false, userScrolling: false, distanceFromTailRows: 1
      }).mode).assertEqual('none');
      expect(planLiveTailPush({
        durationMs: 240, appendedCount: 1, stackFromEnd: false, userScrolling: false,
        distanceFromTailRows: LIVE_MESSAGE_SMOOTH_MAX_DISTANCE_ROWS + 1
      }).mode).assertEqual('none');
    });

    it('suppresses scroll degradation only during active untouched programmatic window', 0, () => {
      expect(shouldSuppressScrollSideEffects(true, false, 1000, 1500)).assertTrue();
      expect(shouldSuppressScrollSideEffects(true, true, 1000, 1500)).assertFalse();
      expect(shouldSuppressScrollSideEffects(true, false, 1500, 1500)).assertFalse();
      expect(shouldSuppressScrollSideEffects(false, false, 1000, 1500)).assertFalse();
    });
  });
}
