import { TdClient } from '../tdkit/TdClient';
import { TdObject, TdRequest } from '../tdkit/TdTypes';
import { logW } from './log';

export interface StickerAnchorRect {
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface PremiumEffectPlacement {
  x: number;
  y: number;
  size: number;
  mirror: boolean;
}

const PREMIUM_EFFECT_SCALE: number = 2.0;
const PREMIUM_EFFECT_MIN_VP: number = 220;
const PREMIUM_EFFECT_MAX_VP: number = 340;
const PREMIUM_EFFECT_SIDE_BLEED_RATIO: number = 0.06;
const PREMIUM_EFFECT_VERTICAL_ANCHOR: number = 0.5;
const PREMIUM_EFFECT_EDGE_MARGIN_VP: number = 8;

const MAX_AUTO_PLAYED_EFFECTS: number = 256;
const MAX_EFFECT_PATH_CACHE: number = 128;

const autoPlayedEffects: Set<string> = new Set<string>();
const effectPathCache: Map<number, string> = new Map<number, string>();
const effectInFlight: Map<number, Promise<string>> = new Map<number, Promise<string>>();
let effectCacheEpoch: number = 0;

function clamp(value: number, min: number, max: number): number {
  if (max < min) {
    return min;
  }
  return Math.max(min, Math.min(max, value));
}

// Compute overlay square placement relative to the chat timeline host.
// Telegram authors premium_animation for outgoing (right-side) stickers expanding
// leftward/upward; incoming (left-side) stickers mirror horizontally.
export function computePremiumEffectRect(
  anchor: StickerAnchorRect,
  hostW: number,
  _hostH: number,
  isOutgoing: boolean
): PremiumEffectPlacement {
  const safeHostW: number = hostW > 0 ? hostW : 360;
  const anchorW: number = anchor.width > 0 ? anchor.width : 160;
  const anchorH: number = anchor.height > 0 ? anchor.height : 160;
  const maxAllowed: number = Math.min(
    PREMIUM_EFFECT_MAX_VP,
    Math.max(PREMIUM_EFFECT_MIN_VP, Math.floor(safeHostW - PREMIUM_EFFECT_EDGE_MARGIN_VP))
  );
  const rawSize: number = Math.round(Math.max(anchorW, anchorH) * PREMIUM_EFFECT_SCALE);
  const size: number = clamp(rawSize, PREMIUM_EFFECT_MIN_VP, maxAllowed);
  const bleed: number = Math.round(anchorW * PREMIUM_EFFECT_SIDE_BLEED_RATIO);
  const rawX: number = isOutgoing
    ? (anchor.x + anchorW + bleed - size)
    : (anchor.x - bleed);
  const rawY: number = anchor.y + anchorH * PREMIUM_EFFECT_VERTICAL_ANCHOR - size * 0.5;
  return {
    x: clamp(Math.round(rawX), 0, Math.max(0, safeHostW - size)),
    y: Math.round(rawY),
    size: size,
    mirror: !isOutgoing
  };
}

function autoPlayKey(chatId: number, messageId: number): string {
  return `${chatId}:${messageId}`;
}

export function hasAutoPlayedPremiumEffect(chatId: number, messageId: number): boolean {
  return autoPlayedEffects.has(autoPlayKey(chatId, messageId));
}

export function markAutoPlayedPremiumEffect(chatId: number, messageId: number): void {
  if (chatId === 0 || messageId === 0) {
    return;
  }
  const key: string = autoPlayKey(chatId, messageId);
  if (autoPlayedEffects.has(key)) {
    return;
  }
  if (autoPlayedEffects.size >= MAX_AUTO_PLAYED_EFFECTS) {
    for (const oldest of autoPlayedEffects.values()) {
      autoPlayedEffects.delete(oldest);
      break;
    }
  }
  autoPlayedEffects.add(key);
}

export function clearAutoPlayedPremiumEffectsForTest(): void {
  autoPlayedEffects.clear();
}

function rememberEffectPath(fileId: number, path: string): void {
  if (fileId <= 0 || path === '') {
    return;
  }
  if (!effectPathCache.has(fileId) && effectPathCache.size >= MAX_EFFECT_PATH_CACHE) {
    for (const oldest of effectPathCache.keys()) {
      effectPathCache.delete(oldest);
      break;
    }
  }
  effectPathCache.set(fileId, path);
}

export function invalidatePremiumEffectPath(fileId: number): void {
  if (fileId > 0) {
    effectPathCache.delete(fileId);
  }
}

export function clearPremiumEffectPathCache(): void {
  effectPathCache.clear();
  effectCacheEpoch++;
}

function completedLocalPathOf(file: TdObject | undefined): string {
  const local = file !== undefined ? (file['local'] as TdObject | undefined) : undefined;
  if (local === undefined || !((local['is_downloading_completed'] as boolean | undefined) ?? false)) {
    return '';
  }
  return (local['path'] as string | undefined) ?? '';
}

export function resolvePremiumStickerEffectPath(
  client: TdClient,
  fileId: number,
  knownPath: string,
  pathExists?: (path: string) => boolean
): Promise<string> {
  if (fileId <= 0) {
    return Promise.resolve('');
  }
  if (knownPath !== '' && (pathExists === undefined || pathExists(knownPath))) {
    rememberEffectPath(fileId, knownPath);
    return Promise.resolve(knownPath);
  }
  const cached: string | undefined = effectPathCache.get(fileId);
  if (cached !== undefined && cached !== '') {
    if (pathExists === undefined || pathExists(cached)) {
      return Promise.resolve(cached);
    }
    effectPathCache.delete(fileId);
  }
  const existing: Promise<string> | undefined = effectInFlight.get(fileId);
  if (existing !== undefined) {
    return existing;
  }
  const epoch: number = effectCacheEpoch;
  const req: TdRequest = { '@type': 'downloadFile' };
  req['file_id'] = fileId;
  req['priority'] = 24;
  req['offset'] = 0;
  req['limit'] = 0;
  req['synchronous'] = true;
  const task: Promise<string> = client.send(req, 15000).then((file: TdObject): string => {
    const path: string = completedLocalPathOf(file);
    if (path !== '' && epoch === effectCacheEpoch) {
      rememberEffectPath(fileId, path);
    }
    return path;
  }).catch((e: Error): string => {
    logW(`premiumStickerEffect.download(${fileId}) failed: ${e.message}`);
    return '';
  }).finally((): void => {
    if (effectInFlight.get(fileId) === task) {
      effectInFlight.delete(fileId);
    }
  });
  effectInFlight.set(fileId, task);
  return task;
}
