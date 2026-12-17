import { describe, expect, it } from '@ohos/hypium';
import {
  KEYBOARD_AVOID_RESTORE_DELAY_MS, KeyboardAvoidPolicy, KeyboardAvoidSetting
} from '../main/ets/util/keyboardAvoidPolicy';

interface ScheduledTask {
  id: number;
  fireAt: number;
  cb: () => void;
}

class PolicyHarness {
  nowMs: number = 1000;
  applied: KeyboardAvoidSetting[] = [];
  nextTimerId: number = 1;
  tasks: ScheduledTask[] = [];
  cancelled: number[] = [];
  readonly policy: KeyboardAvoidPolicy;

  constructor() {
    this.policy = new KeyboardAvoidPolicy({
      applyMode: (mode: KeyboardAvoidSetting): void => {
        this.applied.push(mode);
      },
      scheduleTimer: (delayMs: number, cb: () => void): number => {
        const id: number = this.nextTimerId++;
        this.tasks.push({ id: id, fireAt: this.nowMs + delayMs, cb: cb });
        return id;
      },
      cancelTimer: (id: number): void => {
        this.cancelled.push(id);
        this.tasks = this.tasks.filter((t: ScheduledTask): boolean => t.id !== id);
      },
      now: (): number => this.nowMs
    });
  }

  advance(ms: number): void {
    this.nowMs += ms;
    const due: ScheduledTask[] = this.tasks.filter((t: ScheduledTask): boolean => t.fireAt <= this.nowMs);
    this.tasks = this.tasks.filter((t: ScheduledTask): boolean => t.fireAt > this.nowMs);
    due.sort((a: ScheduledTask, b: ScheduledTask): number => a.fireAt - b.fireAt);
    for (const task of due) {
      task.cb();
    }
  }
}

export default function keyboardAvoidPolicyTest(): void {
  describe('KeyboardAvoidPolicy', () => {
    it('初始模式为 resize 且无活动 none 租约', 0, (): void => {
      const h = new PolicyHarness();
      expect(h.policy.currentMode()).assertEqual('resize');
      expect(h.policy.hasActiveNoneLease()).assertFalse();
      expect(h.applied.length).assertEqual(0);
    });

    it('acquireNone 切为 none 一次且重复申请幂等', 0, (): void => {
      const h = new PolicyHarness();
      expect(h.policy.acquireNone(1)).assertEqual('none');
      expect(h.policy.hasActiveNoneLease()).assertTrue();
      expect(h.policy.acquireNone(1)).assertEqual('none');
      expect(h.applied.length).assertEqual(1);
      expect(h.applied[0]).assertEqual('none');
    });

    it('键盘关闭且不在冷却期内时 releaseNone 立即恢复 resize 而不设定时器', 0, (): void => {
      const h = new PolicyHarness();
      h.policy.acquireNone(1);
      expect(h.policy.releaseNone(1, false)).assertEqual('resize');
      expect(h.policy.currentMode()).assertEqual('resize');
      expect(h.policy.hasActiveNoneLease()).assertFalse();
      expect(h.tasks.length).assertEqual(0);
      expect(h.applied.join(',')).assertEqual('none,resize');
    });

    it('带 imeHintOpen=true 释放时延后 KEYBOARD_AVOID_RESTORE_DELAY_MS 再恢复 resize', 0, (): void => {
      const h = new PolicyHarness();
      h.policy.acquireNone(1);
      expect(h.policy.releaseNone(1, true)).assertEqual('none');
      expect(h.policy.currentMode()).assertEqual('none');
      expect(h.tasks.length).assertEqual(1);
      h.advance(KEYBOARD_AVOID_RESTORE_DELAY_MS - 1);
      expect(h.policy.currentMode()).assertEqual('none');
      h.advance(1);
      expect(h.policy.currentMode()).assertEqual('resize');
      expect(h.applied.join(',')).assertEqual('none,resize');
    });

    it('键盘刚从展开降为 0 后的冷却期内 releaseNone 按剩余时间延后恢复', 0, (): void => {
      const h = new PolicyHarness();
      h.policy.acquireNone(1);
      h.policy.onKeyboardHeightChanged(320);
      h.nowMs += 50;
      h.policy.onKeyboardHeightChanged(0);
      h.nowMs += 100;
      expect(h.policy.releaseNone(1, false)).assertEqual('none');
      expect(h.tasks.length).assertEqual(1);
      expect(h.tasks[0].fireAt).assertEqual(h.nowMs + (KEYBOARD_AVOID_RESTORE_DELAY_MS - 100));
      h.advance(KEYBOARD_AVOID_RESTORE_DELAY_MS - 101);
      expect(h.policy.currentMode()).assertEqual('none');
      h.advance(1);
      expect(h.policy.currentMode()).assertEqual('resize');
    });

    it('冷却期内无租约时新键盘弹出立即取消定时器并恢复 resize', 0, (): void => {
      const h = new PolicyHarness();
      h.policy.acquireNone(1);
      expect(h.policy.releaseNone(1, true)).assertEqual('none');
      expect(h.tasks.length).assertEqual(1);
      expect(h.policy.onKeyboardHeightChanged(300)).assertEqual('resize');
      expect(h.policy.currentMode()).assertEqual('resize');
      expect(h.tasks.length).assertEqual(0);
      expect(h.applied.join(',')).assertEqual('none,resize');
    });

    it('ensureResizeNow 在无租约冷却期立即恢复 resize，有租约时保持 none', 0, (): void => {
      const h = new PolicyHarness();
      h.policy.acquireNone(1);
      expect(h.policy.ensureResizeNow()).assertEqual('none');
      expect(h.policy.releaseNone(1, true)).assertEqual('none');
      expect(h.tasks.length).assertEqual(1);
      expect(h.policy.ensureResizeNow()).assertEqual('resize');
      expect(h.tasks.length).assertEqual(0);
      expect(h.applied.join(',')).assertEqual('none,resize');
    });

    it('多 token 引用计数、重新申请取消挂起恢复及 reset 清理', 0, (): void => {
      const h = new PolicyHarness();
      h.policy.acquireNone(1);
      h.policy.acquireNone(2);
      expect(h.policy.releaseNone(1, false)).assertEqual('none');
      expect(h.policy.hasActiveNoneLease()).assertTrue();
      expect(h.policy.releaseNone(2, true)).assertEqual('none');
      expect(h.tasks.length).assertEqual(1);
      h.policy.acquireNone(3);
      expect(h.tasks.length).assertEqual(0);
      h.policy.reset();
      expect(h.policy.currentMode()).assertEqual('resize');
      expect(h.policy.hasActiveNoneLease()).assertFalse();
    });
  });
}
