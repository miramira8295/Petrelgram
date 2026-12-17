import { DEFAULT_VIDEO_QUALITY_DEFAULT, normalizeDefaultVideoQuality } from './videoVariants';

// 持久化由 AppSettings 负责；这里负责读取默认值与向已挂载的预取器广播档位变化。
export const KEY_VIDEO_DEFAULT_QUALITY: string = 'videoDefaultQuality';
const listeners: Set<(quality: number) => void> = new Set();

export function readDefaultVideoQuality(): number {
  return normalizeDefaultVideoQuality(
    AppStorage.get<number>(KEY_VIDEO_DEFAULT_QUALITY) ?? DEFAULT_VIDEO_QUALITY_DEFAULT);
}

export function publishVideoDefaultQuality(quality: number): void {
  const normalized: number = normalizeDefaultVideoQuality(quality);
  listeners.forEach((listener: (q: number) => void): void => listener(normalized));
}

export function subscribeVideoDefaultQuality(listener: (quality: number) => void): () => void {
  listeners.add(listener);
  return (): void => { listeners.delete(listener); };
}
