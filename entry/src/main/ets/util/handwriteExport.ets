// Pen Kit 手写涂鸦/批注导出的纯路径与内容边界校验工具（无 Kit 依赖，可宿主单测）。

export function isValidHandwriteRect(left: number, top: number, right: number, bottom: number): boolean {
  if (!Number.isFinite(left) || !Number.isFinite(top) ||
    !Number.isFinite(right) || !Number.isFinite(bottom)) {
    return false;
  }
  return right > left && bottom > top;
}

export function handwriteDraftFilePath(cacheDir: string, nowMs: number): string {
  const safeDir: string = cacheDir.endsWith('/') ? cacheDir.slice(0, cacheDir.length - 1) : cacheDir;
  const ts: number = Number.isFinite(nowMs) && nowMs > 0 ? Math.floor(nowMs) : 0;
  return `${safeDir}/handwrite_note_${ts}`;
}

export function handwriteImageFilePath(cacheDir: string, nowMs: number): string {
  const safeDir: string = cacheDir.endsWith('/') ? cacheDir.slice(0, cacheDir.length - 1) : cacheDir;
  const ts: number = Number.isFinite(nowMs) && nowMs > 0 ? Math.floor(nowMs) : 0;
  return `${safeDir}/handwrite_sketch_${ts}.jpg`;
}
