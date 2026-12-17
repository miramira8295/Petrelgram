// Repeat needs its insertion delta bounded by the smallest active cache.
export const TIMELINE_SCROLL_CACHE_ROWS: number = 3;
export const TIMELINE_ENTRY_CACHE_ROWS_LAZY: number = 0;
export const TIMELINE_ENTRY_CACHE_ROWS_REPEAT: number = 1;

// Active List.cachedCount budget: keep fast-scroll capped, and during the entry
// slide-in transition (!chromeGlassReady) avoid building off-screen rich rows.
export function activeTimelineCachedCount(
  configured: number,
  fastScroll: boolean,
  entryTransitionActive: boolean,
  lazy: boolean = true
): number {
  const base: number = Math.max(0, Math.floor(configured));
  if (fastScroll) {
    return Math.min(TIMELINE_SCROLL_CACHE_ROWS, base);
  }
  if (entryTransitionActive) {
    return Math.min(lazy ? TIMELINE_ENTRY_CACHE_ROWS_LAZY : TIMELINE_ENTRY_CACHE_ROWS_REPEAT, base);
  }
  return base;
}

// LazyForEach retains keyed entries across index shifts. Keep a bounded batch
// during motion; drain faster at rest, without changing the media admission gate.
export function timelinePrependRows(configured: number, lazy: boolean = false,
  moving: boolean = true): number {
  const limit: number = lazy ? (moving ? 8 : 16) : TIMELINE_SCROLL_CACHE_ROWS;
  return Math.max(1, Math.min(limit, Math.floor(configured) * (lazy && !moving ? 2 : 1)));
}
