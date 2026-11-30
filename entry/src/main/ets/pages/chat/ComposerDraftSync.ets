// Scope delayed TDLib reads and send failures to the composer contents they started with.
export class ComposerDraftSync {
  revision: number = 0;
  private timer: number = -1;
  private lastLocalEditMs: number = 0;

  cancel(): void {
    if (this.timer !== -1) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
  }

  reset(): void {
    this.cancel();
    this.revision++;
    this.lastLocalEditMs = 0;
  }

  beginLocalChange(): number {
    this.cancel();
    this.lastLocalEditMs = Date.now();
    return ++this.revision;
  }

  schedule(write: () => void): void {
    this.beginLocalChange();
    this.timer = setTimeout((): void => {
      this.timer = -1;
      write();
    }, 1200);
  }

  acceptCloudChange(focused: boolean): boolean {
    if (this.timer !== -1 || (focused && Date.now() - this.lastLocalEditMs < 2000)) { return false; }
    this.revision++;
    return true;
  }
}
