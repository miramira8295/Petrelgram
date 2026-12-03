// Stationary hold opens the context menu immediately while the finger is down;
// touch dragging only takes over after a deliberate large travel (>= 42vp).
export const MESSAGE_HOLD_MENU_MS: number = 420;
export const MESSAGE_DRAG_HOLD_MS: number = 320;
export const MESSAGE_HOLD_SLOP_VP: number = 10;
export const MESSAGE_TOUCH_DRAG_DISTANCE_VP: number = 42;

export type BeginMessagePreview = (ids: number[]) => (commit: boolean) => void;

export class MessageDragGesture {
  private started: number = -1;
  private eventStartedMs: number = 0;
  private useEventClock: boolean = false;
  private x: number = 0;
  private y: number = 0;
  private maxDistance: number = 0;
  private touch: boolean = false;
  private moved: boolean = false;
  private earlyMove: boolean = false;
  private claimed: boolean = false;
  private finished: boolean = false;
  private held: boolean = false;
  private menuOpened: boolean = false;
  private finishPreview?: (commit: boolean) => void;
  private cancelPreflight?: () => void;

  private resolvedNow(now: number, eventTimestampNs?: number): number {
    if (this.useEventClock && eventTimestampNs !== undefined &&
      Number.isFinite(eventTimestampNs) && eventTimestampNs > 0) {
      return this.started + Math.max(0, eventTimestampNs / 1_000_000 - this.eventStartedMs);
    }
    return now;
  }

  reset(): void {
    this.started = -1; this.eventStartedMs = 0; this.useEventClock = false;
    this.x = 0; this.y = 0; this.maxDistance = 0;
    this.touch = false; this.moved = false; this.earlyMove = false;
    this.claimed = false; this.finished = false; this.held = false;
    this.menuOpened = false; this.resolvePreview(false); this.releasePreflight();
  }

  // Parent row Down also sees child events. Forget only the previous, completed
  // contact so a new press in row whitespace can select or swipe as usual.
  resetIfFinished(): void { if (this.finished) { this.reset(); } }

  begin(x: number, y: number, now: number, touch: boolean = false, eventTimestampNs?: number): void {
    this.started = now;
    if (eventTimestampNs !== undefined && Number.isFinite(eventTimestampNs) && eventTimestampNs > 0) {
      this.useEventClock = true;
      this.eventStartedMs = eventTimestampNs / 1_000_000;
    } else {
      this.useEventClock = false;
      this.eventStartedMs = 0;
    }
    this.x = x; this.y = y; this.maxDistance = 0;
    this.touch = touch; this.moved = false; this.earlyMove = false;
    this.claimed = false; this.finished = false; this.held = false;
    this.menuOpened = false; this.resolvePreview(false); this.releasePreflight();
  }

  prefersDrag(now: number): boolean {
    return this.claimed || this.held || this.menuOpened || (!this.finished && this.started >= 0 &&
      !this.earlyMove && now - this.started >= MESSAGE_DRAG_HOLD_MS);
  }

  move(x: number, y: number, now: number, eventTimestampNs?: number): void {
    if (this.finished || this.started < 0) { return; }
    const effectiveNow: number = this.resolvedNow(now, eventTimestampNs);
    if (this.prefersDrag(effectiveNow)) { this.held = true; }
    const dist: number = Math.hypot(x - this.x, y - this.y);
    if (dist > this.maxDistance) { this.maxDistance = dist; }
    if (dist > MESSAGE_HOLD_SLOP_VP) {
      this.moved = true;
      if (!this.held && !this.menuOpened && !this.earlyMove) {
        this.earlyMove = true;
        if (this.touch) { this.releasePreflight(); }
      }
    }
  }

  markMenuOpened(): void {
    if (this.started >= 0 && !this.finished && !this.claimed) {
      this.held = true;
      this.menuOpened = true;
    }
  }

  // Only the gesture that opened a preview can finish it on release or cancel.
  previewSelection(ids: number[], begin?: BeginMessagePreview): boolean {
    if (begin === undefined || this.started < 0 || this.finished || this.claimed || this.earlyMove) { return false; }
    this.markMenuOpened();
    if (this.finishPreview === undefined) { this.finishPreview = begin(ids); }
    return true;
  }

  trackPreflight(cancel: () => void): void { this.cancelPreflight = cancel; }

  private releasePreflight(): void {
    const cancel = this.cancelPreflight;
    this.cancelPreflight = undefined;
    cancel?.();
  }

  private resolvePreview(commit: boolean): void {
    const finish = this.finishPreview;
    this.finishPreview = undefined;
    finish?.(commit);
  }

  hasOpenedMenu(): boolean {
    return this.menuOpened && !this.claimed && !this.finished;
  }

  claim(): void {
    this.claimed = true;
    this.menuOpened = false;
    this.resolvePreview(false);
    this.releasePreflight();
  }

  // Mouse drags start at the native threshold; touch drags require a stationary
  // hold plus deliberate large travel (>= 42vp) so small finger movement while
  // holding or lifting never tears down an already-opened context menu.
  canStartDrag(): boolean {
    if (this.started < 0 || this.finished || this.claimed) { return false; }
    if (!this.touch) { return true; }
    return (this.held || this.menuOpened) && !this.earlyMove &&
      this.maxDistance >= MESSAGE_TOUCH_DRAG_DISTANCE_VP;
  }

  // Proactive touch drag handoff once travel crosses the large drag threshold,
  // even if the native ~10vp drag callback already canceled earlier in the hold.
  shouldStartTouchDrag(x: number, y: number, now: number, eventTimestampNs?: number): boolean {
    this.move(x, y, now, eventTimestampNs);
    return this.touch && this.canStartDrag();
  }

  end(now: number, canceled: boolean, eventTimestampNs?: number): boolean {
    const effectiveNow: number = this.resolvedNow(now, eventTimestampNs);
    const held: boolean = this.claimed || this.held || this.menuOpened || (!this.finished &&
      this.started >= 0 && !this.earlyMove && effectiveNow - this.started >= MESSAGE_HOLD_MENU_MS);
    const invoke: boolean = !this.finished && !this.menuOpened && held &&
      !canceled && !this.claimed && !this.moved;
    const select: boolean = !this.finished && !canceled && !this.claimed &&
      this.maxDistance < MESSAGE_TOUCH_DRAG_DISTANCE_VP;
    this.held = held; this.finished = true; this.menuOpened = false;
    this.releasePreflight();
    this.resolvePreview(select);
    return invoke;
  }
}
