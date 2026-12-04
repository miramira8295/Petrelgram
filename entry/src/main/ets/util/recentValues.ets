// Only derived values belong here. Keep active subscriptions and a bounded
// history for remounts. TDLib can supply older file and message data again.
const RECENT_VALUE_LIMIT: number = 2048;

export class RecentValues<T> {
  private recent: Map<number, T> = new Map();
  private watched: Map<number, T | undefined> = new Map();

  get(id: number): T | undefined {
    return this.watched.get(id) ?? this.recent.get(id);
  }

  set(id: number, value: T): void {
    if (this.watched.has(id)) {
      this.watched.set(id, value);
      return;
    }
    this.recent.delete(id);
    this.recent.set(id, value);
    if (this.recent.size > RECENT_VALUE_LIMIT) {
      const oldest = this.recent.keys().next().value as number;
      this.recent.delete(oldest);
    }
  }

  // Called only when the first listener arrives or the last one leaves.
  watch(id: number): void {
    this.watched.set(id, this.recent.get(id));
    this.recent.delete(id);
  }

  unwatch(id: number): void {
    const value = this.watched.get(id);
    this.watched.delete(id);
    if (value !== undefined) { this.set(id, value); }
  }

  clear(): void {
    this.recent.clear();
    this.watched.clear();
  }
}
