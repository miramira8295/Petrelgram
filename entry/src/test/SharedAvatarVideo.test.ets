import { describe, it, expect } from '@ohos/hypium';
import {
  SharedAvatarDriverCallbacks,
  SharedAvatarDriverSession,
  SharedAvatarVideoController
} from '../main/ets/util/sharedAvatarVideo';

class FakeFrame {
  readonly id: number;
  constructor(id: number) { this.id = id; }
}

interface StartedDriver {
  path: string;
  maxSide: number;
  paused: boolean;
  pauseHistory: boolean[];
  disposed: boolean;
  callbacks: SharedAvatarDriverCallbacks<FakeFrame>;
}

interface TestHarness {
  controller: SharedAvatarVideoController<FakeFrame>;
  drivers: StartedDriver[];
  disposedFrames: number[];
  deferredTasks: (() => void)[];
  advanceClock: (ms: number) => void;
  setStartReturnsNull: (v: boolean) => void;
}

function makeHarness(): TestHarness {
  let nowMs: number = 1000;
  let startReturnsNull: boolean = false;
  const drivers: StartedDriver[] = [];
  const disposedFrames: number[] = [];
  const deferredTasks: (() => void)[] = [];
  const controller = new SharedAvatarVideoController<FakeFrame>({
    driver: {
      start: (
        path: string,
        maxSide: number,
        paused: boolean,
        callbacks: SharedAvatarDriverCallbacks<FakeFrame>
      ): SharedAvatarDriverSession | null => {
        if (startReturnsNull) {
          return null;
        }
        const d: StartedDriver = {
          path: path,
          maxSide: maxSide,
          paused: paused,
          pauseHistory: [paused],
          disposed: false,
          callbacks: callbacks
        };
        drivers.push(d);
        return {
          setPaused: (p: boolean): void => {
            d.paused = p;
            d.pauseHistory.push(p);
          },
          dispose: (): void => {
            d.disposed = true;
          }
        };
      }
    },
    disposeFrame: (f: FakeFrame): void => {
      disposedFrames.push(f.id);
    },
    scheduleCleanup: (task: () => void): void => {
      deferredTasks.push(task);
    },
    now: (): number => nowMs
  });
  return {
    controller: controller,
    drivers: drivers,
    disposedFrames: disposedFrames,
    deferredTasks: deferredTasks,
    advanceClock: (ms: number): void => { nowMs += ms; },
    setStartReturnsNull: (v: boolean): void => { startReturnsNull = v; }
  };
}

export default function sharedAvatarVideoTest(): void {
  describe('SharedAvatarVideoController', () => {
    it('shares one driver across multiple bubbles and broadcasts the same frame', 0, () => {
      const h = makeHarness();
      const got1: number[] = [];
      const got2: number[] = [];
      let work1: number = 0;
      let work2: number = 0;
      const sub1 = h.controller.subscribe('/a.mp4', 114, {
        paused: false,
        onFrame: (f: FakeFrame | undefined): void => { if (f !== undefined) { got1.push(f.id); } },
        onWorking: (): void => { work1++; },
        onFailed: (): void => {}
      });
      const sub2 = h.controller.subscribe('/a.mp4', 114, {
        paused: false,
        onFrame: (f: FakeFrame | undefined): void => { if (f !== undefined) { got2.push(f.id); } },
        onWorking: (): void => { work2++; },
        onFailed: (): void => {}
      });
      expect(sub1 !== null && sub2 !== null).assertTrue();
      expect(h.drivers.length).assertEqual(1);
      h.drivers[0].callbacks.onFrame(new FakeFrame(1), 114, 114);
      h.drivers[0].callbacks.onFrame(new FakeFrame(2), 114, 114);
      expect(got1.length).assertEqual(2);
      expect(got2.length).assertEqual(2);
      expect(got1[0]).assertEqual(1);
      expect(got1[1]).assertEqual(2);
      expect(got2[0]).assertEqual(1);
      expect(got2[1]).assertEqual(2);
      expect(work1).assertEqual(1);
      expect(work2).assertEqual(1);
      sub1?.unsubscribe();
      sub2?.unsubscribe();
    });

    it('immediately syncs currentFrame and onWorking to a late-joining subscriber', 0, () => {
      const h = makeHarness();
      const sub1 = h.controller.subscribe('/a.mp4', 114, {
        paused: false,
        onFrame: (): void => {},
        onWorking: (): void => {},
        onFailed: (): void => {}
      });
      h.drivers[0].callbacks.onFrame(new FakeFrame(7), 114, 114);
      let lateFrame: number = -1;
      let lateWork: number = 0;
      const sub2 = h.controller.subscribe('/a.mp4', 114, {
        paused: false,
        onFrame: (f: FakeFrame | undefined): void => { if (f !== undefined) { lateFrame = f.id; } },
        onWorking: (): void => { lateWork++; },
        onFailed: (): void => {}
      });
      expect(lateFrame).assertEqual(7);
      expect(lateWork).assertEqual(1);
      expect(h.drivers.length).assertEqual(1);
      sub1?.unsubscribe();
      sub2?.unsubscribe();
    });

    it('pauses driver only when all subscribers are paused', 0, () => {
      const h = makeHarness();
      const sub1 = h.controller.subscribe('/a.mp4', 114, {
        paused: false,
        onFrame: (): void => {},
        onWorking: (): void => {},
        onFailed: (): void => {}
      });
      const sub2 = h.controller.subscribe('/a.mp4', 114, {
        paused: false,
        onFrame: (): void => {},
        onWorking: (): void => {},
        onFailed: (): void => {}
      });
      sub1?.setPaused(true);
      expect(h.drivers[0].paused).assertFalse();
      sub2?.setPaused(true);
      expect(h.drivers[0].paused).assertTrue();
      sub1?.setPaused(false);
      expect(h.drivers[0].paused).assertFalse();
      sub1?.setPaused(true);
      expect(h.drivers[0].paused).assertTrue();
      sub2?.unsubscribe();
      expect(h.drivers[0].paused).assertTrue();
      sub1?.unsubscribe();
    });

    it('retains 2 previous frames before disposing oldest frame', 0, () => {
      const h = makeHarness();
      const sub = h.controller.subscribe('/a.mp4', 114, {
        paused: false,
        onFrame: (): void => {},
        onWorking: (): void => {},
        onFailed: (): void => {}
      });
      h.drivers[0].callbacks.onFrame(new FakeFrame(1), 114, 114);
      h.drivers[0].callbacks.onFrame(new FakeFrame(2), 114, 114);
      h.drivers[0].callbacks.onFrame(new FakeFrame(3), 114, 114);
      expect(h.disposedFrames.length).assertEqual(0);
      h.drivers[0].callbacks.onFrame(new FakeFrame(4), 114, 114);
      expect(h.disposedFrames.length).assertEqual(1);
      expect(h.disposedFrames[0]).assertEqual(1);
      sub?.unsubscribe();
    });

    it('disposes driver and schedules deferred frame cleanup on last unsubscribe', 0, () => {
      const h = makeHarness();
      const sub1 = h.controller.subscribe('/a.mp4', 114, {
        paused: false,
        onFrame: (): void => {},
        onWorking: (): void => {},
        onFailed: (): void => {}
      });
      const sub2 = h.controller.subscribe('/a.mp4', 114, {
        paused: false,
        onFrame: (): void => {},
        onWorking: (): void => {},
        onFailed: (): void => {}
      });
      h.drivers[0].callbacks.onFrame(new FakeFrame(10), 114, 114);
      h.drivers[0].callbacks.onFrame(new FakeFrame(11), 114, 114);
      sub1?.unsubscribe();
      expect(h.drivers[0].disposed).assertFalse();
      expect(h.controller.activeSessionCount()).assertEqual(1);
      sub2?.unsubscribe();
      expect(h.drivers[0].disposed).assertTrue();
      expect(h.controller.activeSessionCount()).assertEqual(0);
      expect(h.disposedFrames.length).assertEqual(0);
      expect(h.deferredTasks.length).assertEqual(1);
      h.deferredTasks[0]();
      expect(h.disposedFrames.length).assertEqual(2);
    });

    it('notifies all subscribers on failure and respects unsupported TTL', 0, () => {
      const h = makeHarness();
      let fail1: number = 0;
      let fail2: number = 0;
      h.controller.subscribe('/bad.mp4', 114, {
        paused: false,
        onFrame: (): void => {},
        onWorking: (): void => {},
        onFailed: (): void => { fail1++; }
      });
      h.controller.subscribe('/bad.mp4', 114, {
        paused: false,
        onFrame: (): void => {},
        onWorking: (): void => {},
        onFailed: (): void => { fail2++; }
      });
      h.drivers[0].callbacks.onFailed();
      expect(fail1).assertEqual(1);
      expect(fail2).assertEqual(1);
      expect(h.drivers[0].disposed).assertTrue();
      expect(h.controller.activeSessionCount()).assertEqual(0);
      const retryWhileBlocked = h.controller.subscribe('/bad.mp4', 114, {
        paused: false,
        onFrame: (): void => {},
        onWorking: (): void => {},
        onFailed: (): void => {}
      });
      expect(retryWhileBlocked === null).assertTrue();
      h.advanceClock(10 * 60 * 1000 + 1);
      const retryAfterTtl = h.controller.subscribe('/bad.mp4', 114, {
        paused: false,
        onFrame: (): void => {},
        onWorking: (): void => {},
        onFailed: (): void => {}
      });
      expect(retryAfterTtl !== null).assertTrue();
      retryAfterTtl?.unsubscribe();
    });

    it('keeps separate driver sessions for distinct video paths', 0, () => {
      const h = makeHarness();
      const subA = h.controller.subscribe('/a.mp4', 114, {
        paused: false,
        onFrame: (): void => {},
        onWorking: (): void => {},
        onFailed: (): void => {}
      });
      const subB = h.controller.subscribe('/b.mp4', 114, {
        paused: false,
        onFrame: (): void => {},
        onWorking: (): void => {},
        onFailed: (): void => {}
      });
      expect(h.drivers.length).assertEqual(2);
      expect(h.controller.activeSessionCount()).assertEqual(2);
      subA?.unsubscribe();
      expect(h.drivers[0].disposed).assertTrue();
      expect(h.drivers[1].disposed).assertFalse();
      subB?.unsubscribe();
      expect(h.drivers[1].disposed).assertTrue();
      expect(h.controller.activeSessionCount()).assertEqual(0);
    });
  });
}
