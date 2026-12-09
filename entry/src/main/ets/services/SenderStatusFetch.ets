import { getTdClient } from '../tdkit/Globals';
import { TdClient } from '../tdkit/TdClient';
import { TdError, TdObject, TdRequest } from '../tdkit/TdTypes';
import { CHAT_AVATAR_PRIORITY, MEDIA_PREFETCH_PRIORITY } from '../util/downloadPriority';
import { BoundedDownloadQueue } from '../util/boundedDownloadQueue';
import { transferCoordinator } from './TransferCoordinator';
import { emojiStatusSkipsDownload, stickerFormatOf } from '../util/emojiStatus';
import { customEmojiNeedsRepainting } from '../util/inlineCustomEmojiPaint';
import { logE } from '../util/log';
import {
  CustomEmojiStatusAsset, customEmojiStatusAssetFor, publishCustomEmojiStatusAsset
} from '../util/senderStatusChannel';
import { remoteUniqueIdOf } from '../util/stickerSetItems';
import { emojiStatusFramesCached } from './emojiStatusFrames';

// 群聊昵称旁自定义表情状态的双阶段拉取器：
// - 懒触发：只在气泡真正显示该发送者时按 customEmojiId 请求，绝不预拉全库联系人；
// - 16ms 窗口合并批量调 getCustomEmojiStickers，并全局去重；
// - 阶段 1 立即出静态缩略图（或静态 WEBP 本体）保证首帧零空白；
// - 阶段 2 对 TGS / WebM 补下贴纸源文件（WebM 命中盘上帧缓存时跳过下载），
//   交给共享动画驱动 SenderStatusAnimator 播放。
const BATCH_DELAY_MS: number = 16;
const MAX_BATCH_SIZE: number = 50;
const RETRY_COOLDOWN_MS: number = 30000;
const RESOLVED_IDS_CAP: number = 2048;
const FAILED_UNTIL_CAP: number = 1024;

interface AssetProgress {
  thumbPath: string;
  animPath: string;
  animFormat: string;
  animUid: string;
  repaint: boolean;
  fallbackEmoji: string;
  pending: number;
}

let activeClient: TdClient | null = null;
let epoch: number = 0;
let batchTimer: number = -1;
const pendingBatch: Set<string> = new Set();
const inFlight: Set<string> = new Set();
const resolvedIds: Set<string> = new Set();
const failedUntil: Map<string, number> = new Map();
let statusQueue: BoundedDownloadQueue | null = null;
let unsubViewportBusy: (() => void) | null = null;
let unsubSlowNetwork: (() => void) | null = null;
let unsubFullscreenFocus: (() => void) | null = null;
let clientProvider: (() => TdClient) | null = null;

export function setSenderStatusClientProvider(provider: (() => TdClient) | null): void {
  clientProvider = provider;
}

function resolveSenderClient(): TdClient {
  return clientProvider !== null ? clientProvider() : getTdClient();
}

function ensureStatusQueue(): BoundedDownloadQueue {
  if (statusQueue === null) {
    statusQueue = new BoundedDownloadQueue({
      client: (): TdClient => activeClient ?? resolveSenderClient(),
      maxActive: (): number => transferCoordinator.downloadSpeed.isSlowNetwork() ? 2 : 4,
      canStart: (entry): boolean => !transferCoordinator.isFullscreenFocus() &&
        (entry.priority >= CHAT_AVATAR_PRIORITY || !transferCoordinator.isViewportBusy())
    });
  }
  if (unsubViewportBusy === null) {
    unsubViewportBusy = transferCoordinator.subscribeViewportBusy((busy: boolean): void => {
      if (!busy) {
        statusQueue?.pump();
      }
    });
  }
  if (unsubSlowNetwork === null) {
    unsubSlowNetwork = transferCoordinator.subscribeSlowNetwork((): void => {
      statusQueue?.pump();
    });
  }
  if (unsubFullscreenFocus === null) {
    unsubFullscreenFocus = transferCoordinator.subscribeFullscreenFocus((active: boolean): void => {
      if (!active) {
        statusQueue?.pump();
      }
    });
  }
  return statusQueue;
}

function customEmojiIdOfSticker(sticker: TdObject): string {
  const fullType = sticker['full_type'] as TdObject | undefined;
  const raw: Object | undefined = (fullType !== undefined ? fullType['custom_emoji_id'] : undefined)
    ?? sticker['custom_emoji_id'];
  const id: string = raw === undefined || raw === null ? '' : `${raw}`;
  return id === 'undefined' || id === '0' ? '' : id;
}

function staticRasterFileOf(sticker: TdObject): TdObject | undefined {
  const thumb = sticker['thumbnail'] as TdObject | undefined;
  if (thumb !== undefined) {
    const thumbFmt = thumb['format'] as TdObject | undefined;
    const fmtType: string = thumbFmt !== undefined ? ((thumbFmt['@type'] as string | undefined) ?? '') : '';
    if (fmtType === '' || fmtType === 'thumbnailFormatWebp' || fmtType === 'thumbnailFormatPng' ||
      fmtType === 'thumbnailFormatJpeg' || fmtType === 'thumbnailFormatGif') {
      const thumbFile = thumb['file'] as TdObject | undefined;
      if (thumbFile !== undefined && ((thumbFile['id'] as number | undefined) ?? 0) > 0) {
        return thumbFile;
      }
    }
  }
  const format = sticker['format'] as TdObject | undefined;
  const formatName: string = format !== undefined ? ((format['@type'] as string | undefined) ?? '') : '';
  if (formatName === 'stickerFormatWebp') {
    const file = sticker['sticker'] as TdObject | undefined;
    if (file !== undefined && ((file['id'] as number | undefined) ?? 0) > 0) {
      return file;
    }
  }
  return undefined;
}

function completedLocalPathOf(file: TdObject | undefined): string {
  const local = file !== undefined ? (file['local'] as TdObject | undefined) : undefined;
  if (local === undefined || !((local['is_downloading_completed'] as boolean | undefined) ?? false)) {
    return '';
  }
  return (local['path'] as string | undefined) ?? '';
}

function fileIdOf(file: TdObject | undefined): number {
  return file !== undefined ? ((file['id'] as number | undefined) ?? 0) : 0;
}

function rememberResolved(id: string): void {
  resolvedIds.delete(id);
  resolvedIds.add(id);
  while (resolvedIds.size > RESOLVED_IDS_CAP) {
    const oldest = resolvedIds.values().next().value as string | undefined;
    if (oldest === undefined) { break; }
    resolvedIds.delete(oldest);
  }
}

function rememberFailed(id: string, untilMs: number): void {
  failedUntil.delete(id);
  failedUntil.set(id, untilMs);
  if (failedUntil.size <= FAILED_UNTIL_CAP) {
    return;
  }
  const now: number = Date.now();
  failedUntil.forEach((exp: number, key: string): void => {
    if (exp <= now) {
      failedUntil.delete(key);
    }
  });
  while (failedUntil.size > FAILED_UNTIL_CAP) {
    const oldest = failedUntil.keys().next().value as string | undefined;
    if (oldest === undefined) { break; }
    failedUntil.delete(oldest);
  }
}

function markFailed(id: string, generation: number): void {
  if (generation !== epoch) {
    return;
  }
  inFlight.delete(id);
  rememberFailed(id, Date.now() + RETRY_COOLDOWN_MS);
}

function publishProgress(id: string, p: AssetProgress): void {
  const animReady: boolean = p.animPath !== '' || (p.animFormat === 'webm' && p.animUid !== '');
  publishCustomEmojiStatusAsset(
    id,
    p.thumbPath,
    p.repaint,
    p.fallbackEmoji,
    p.animPath,
    animReady ? p.animFormat : '',
    animReady ? p.animUid : ''
  );
}

function finishOneDownload(id: string, generation: number, p: AssetProgress): void {
  if (generation !== epoch) {
    return;
  }
  p.pending--;
  if (p.pending > 0) {
    return;
  }
  inFlight.delete(id);
  const hasAnyVisual: boolean = p.thumbPath !== '' || p.animPath !== '' ||
    (p.animFormat === 'webm' && p.animUid !== '');
  if (hasAnyVisual) {
    failedUntil.delete(id);
    rememberResolved(id);
  } else {
    rememberFailed(id, Date.now() + RETRY_COOLDOWN_MS);
    if (p.fallbackEmoji !== '') {
      publishProgress(id, p);
    }
  }
}

function downloadFileFor(
  target: TdClient,
  generation: number,
  fileId: number,
  isAnim: boolean,
  onPath: (path: string) => void,
  onDone: () => void
): void {
  const queue: BoundedDownloadQueue = ensureStatusQueue();
  queue.enqueue({
    fileId,
    priority: isAnim ? MEDIA_PREFETCH_PRIORITY : CHAT_AVATAR_PRIORITY,
    tag: `status:${generation}`,
    synchronous: true,
    timeoutMs: 20000,
    onSuccess: (file: TdObject): void => {
      if (generation !== epoch || target !== activeClient) {
        return;
      }
      const localPath: string = completedLocalPathOf(file);
      if (localPath !== '') {
        onPath(localPath);
      }
      onDone();
    },
    onError: (e: TdError): void => {
      if (generation !== epoch || target !== activeClient) {
        return;
      }
      logE(`SenderStatusFetch.download(${fileId}) failed: ${e.message}`);
      onDone();
    }
  });
}

function flushBatch(): void {
  batchTimer = -1;
  if (pendingBatch.size === 0) {
    return;
  }
  const target: TdClient | null = activeClient;
  if (target === null) {
    pendingBatch.clear();
    return;
  }
  const all: string[] = Array.from(pendingBatch);
  pendingBatch.clear();
  for (let i: number = 0; i < all.length; i += MAX_BATCH_SIZE) {
    const chunk: string[] = all.slice(i, i + MAX_BATCH_SIZE);
    dispatchChunk(target, epoch, chunk);
  }
}

function dispatchChunk(target: TdClient, generation: number, ids: string[]): void {
  for (const id of ids) {
    inFlight.add(id);
  }
  const req: TdRequest = { '@type': 'getCustomEmojiStickers' };
  req['custom_emoji_ids'] = ids;
  target.send(req, 15000).then((res: TdObject): void => {
    if (generation !== epoch || target !== activeClient) {
      return;
    }
    const stickers = (res['stickers'] as TdObject[] | undefined) ?? [];
    const matched: Set<string> = new Set();
    for (let i: number = 0; i < stickers.length; i++) {
      const st: TdObject = stickers[i];
      const id: string = customEmojiIdOfSticker(st);
      if (id === '' || !inFlight.has(id)) {
        continue;
      }
      matched.add(id);
      const repaint: boolean = customEmojiNeedsRepainting(st);
      const fallbackEmoji: string = (st['emoji'] as string | undefined) ?? '';
      const format: string = stickerFormatOf(st);
      const isAnimated: boolean = format === 'tgs' || format === 'webm';
      const rasterFile: TdObject | undefined = staticRasterFileOf(st);
      const animFile: TdObject | undefined = isAnimated ? (st['sticker'] as TdObject | undefined) : undefined;
      const thumbFileId: number = fileIdOf(rasterFile);
      const animFileId: number = fileIdOf(animFile);
      const rawAnimUid: string = format === 'webm' ? remoteUniqueIdOf(animFile) : '';

      const p: AssetProgress = {
        thumbPath: completedLocalPathOf(rasterFile),
        animPath: completedLocalPathOf(animFile),
        animFormat: isAnimated ? format : '',
        animUid: '',
        repaint,
        fallbackEmoji,
        pending: 0
      };
      if (p.animPath !== '' && rawAnimUid !== '') {
        p.animUid = rawAnimUid;
      }

      const needThumb: boolean = thumbFileId > 0 && p.thumbPath === '';
      const needAnim: boolean = isAnimated && p.animPath === '' && (animFileId > 0 || rawAnimUid !== '');

      if (needThumb) { p.pending++; }
      if (needAnim) { p.pending++; }

      if (p.thumbPath !== '' || p.animPath !== '' || p.pending === 0) {
        publishProgress(id, p);
      }
      if (p.pending === 0) {
        inFlight.delete(id);
        failedUntil.delete(id);
        resolvedIds.add(id);
        continue;
      }

      if (needThumb) {
        downloadFileFor(target, generation, thumbFileId, false, (localPath: string): void => {
          p.thumbPath = localPath;
          publishProgress(id, p);
        }, (): void => {
          finishOneDownload(id, generation, p);
        });
      }

      if (needAnim) {
        if (format === 'webm' && rawAnimUid !== '') {
          emojiStatusFramesCached(rawAnimUid).then((cached: boolean): void => {
            if (generation !== epoch || target !== activeClient) {
              return;
            }
            if (emojiStatusSkipsDownload(format, rawAnimUid, cached)) {
              p.animUid = rawAnimUid;
              publishProgress(id, p);
              finishOneDownload(id, generation, p);
              return;
            }
            if (animFileId <= 0) {
              finishOneDownload(id, generation, p);
              return;
            }
            downloadFileFor(target, generation, animFileId, true, (localPath: string): void => {
              p.animPath = localPath;
              p.animUid = rawAnimUid;
              publishProgress(id, p);
            }, (): void => {
              finishOneDownload(id, generation, p);
            });
          }).catch((): void => {
            if (generation !== epoch || target !== activeClient) {
              return;
            }
            if (animFileId <= 0) {
              finishOneDownload(id, generation, p);
              return;
            }
            downloadFileFor(target, generation, animFileId, true, (localPath: string): void => {
              p.animPath = localPath;
              p.animUid = rawAnimUid;
              publishProgress(id, p);
            }, (): void => {
              finishOneDownload(id, generation, p);
            });
          });
        } else if (animFileId > 0) {
          downloadFileFor(target, generation, animFileId, true, (localPath: string): void => {
            p.animPath = localPath;
            publishProgress(id, p);
          }, (): void => {
            finishOneDownload(id, generation, p);
          });
        } else {
          finishOneDownload(id, generation, p);
        }
      }
    }
    for (const id of ids) {
      if (!matched.has(id)) {
        markFailed(id, generation);
      }
    }
  }).catch((e: TdError): void => {
    logE(`SenderStatusFetch.getCustomEmojiStickers failed: ${e.message}`);
    for (const id of ids) {
      markFailed(id, generation);
    }
  });
}

export function ensureSenderStatusAsset(customEmojiId: string): void {
  if (customEmojiId === '' || customEmojiId === '0') {
    return;
  }
  const client: TdClient = resolveSenderClient();
  if (client !== activeClient) {
    resetSenderStatusFetch();
    activeClient = client;
  }
  if (resolvedIds.has(customEmojiId) || inFlight.has(customEmojiId) || pendingBatch.has(customEmojiId)) {
    return;
  }
  const cached: CustomEmojiStatusAsset | undefined = customEmojiStatusAssetFor(customEmojiId);
  if (cached !== undefined && (cached.animPath !== '' || (cached.animFormat === 'webm' && cached.animUid !== ''))) {
    resolvedIds.add(customEmojiId);
    return;
  }
  const retryAfter: number = failedUntil.get(customEmojiId) ?? 0;
  if (retryAfter > Date.now()) {
    return;
  }
  pendingBatch.add(customEmojiId);
  if (batchTimer < 0) {
    batchTimer = setTimeout((): void => { flushBatch(); }, BATCH_DELAY_MS);
  }
}

export function resetSenderStatusFetch(): void {
  epoch++;
  if (batchTimer >= 0) {
    clearTimeout(batchTimer);
    batchTimer = -1;
  }
  statusQueue?.clear(false);
  statusQueue = null;
  unsubViewportBusy?.();
  unsubViewportBusy = null;
  unsubSlowNetwork?.();
  unsubSlowNetwork = null;
  unsubFullscreenFocus?.();
  unsubFullscreenFocus = null;
  activeClient = null;
  pendingBatch.clear();
  inFlight.clear();
  resolvedIds.clear();
  failedUntil.clear();
}
