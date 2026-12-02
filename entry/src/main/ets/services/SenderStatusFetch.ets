import { getTdClient } from '../tdkit/Globals';
import { TdClient } from '../tdkit/TdClient';
import { TdError, TdObject, TdRequest } from '../tdkit/TdTypes';
import { THUMBNAIL_PRIORITY } from '../util/downloadPriority';
import { customEmojiNeedsRepainting } from '../util/inlineCustomEmojiPaint';
import { logE } from '../util/log';
import {
  CustomEmojiStatusAsset, customEmojiStatusAssetFor, publishCustomEmojiStatusAsset
} from '../util/senderStatusChannel';

// 群聊昵称旁自定义表情状态的静态位图拉取器：
// - 懒触发：只在气泡真正显示该发送者时按 customEmojiId 请求，绝不预拉全库联系人；
// - 16ms 窗口合并批量调 getCustomEmojiStickers，并全局去重；
// - 仅下载静态缩略图（或静态 WEBP 本体），不引入 TGS/WebM 动画播放器，保证滑动满帧。
const BATCH_DELAY_MS: number = 16;
const MAX_BATCH_SIZE: number = 50;
const RETRY_COOLDOWN_MS: number = 30000;

let activeClient: TdClient | null = null;
let epoch: number = 0;
let batchTimer: number = -1;
const pendingBatch: Set<string> = new Set();
const inFlight: Set<string> = new Set();
const failedUntil: Map<string, number> = new Map();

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

function markFailed(id: string, generation: number): void {
  if (generation !== epoch) {
    return;
  }
  inFlight.delete(id);
  failedUntil.set(id, Date.now() + RETRY_COOLDOWN_MS);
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
      const rasterFile: TdObject | undefined = staticRasterFileOf(st);
      if (rasterFile === undefined) {
        inFlight.delete(id);
        failedUntil.delete(id);
        publishCustomEmojiStatusAsset(id, '', repaint, fallbackEmoji);
        continue;
      }
      const cachedPath: string = completedLocalPathOf(rasterFile);
      if (cachedPath !== '') {
        inFlight.delete(id);
        failedUntil.delete(id);
        publishCustomEmojiStatusAsset(id, cachedPath, repaint, fallbackEmoji);
        continue;
      }
      const fileId: number = (rasterFile['id'] as number | undefined) ?? 0;
      if (fileId <= 0) {
        inFlight.delete(id);
        publishCustomEmojiStatusAsset(id, '', repaint, fallbackEmoji);
        continue;
      }
      const dl: TdRequest = { '@type': 'downloadFile' };
      dl['file_id'] = fileId;
      dl['priority'] = THUMBNAIL_PRIORITY;
      dl['synchronous'] = true;
      target.send(dl, 20000).then((file: TdObject): void => {
        if (generation !== epoch || target !== activeClient) {
          return;
        }
        const localPath: string = completedLocalPathOf(file);
        if (localPath !== '') {
          inFlight.delete(id);
          failedUntil.delete(id);
          publishCustomEmojiStatusAsset(id, localPath, repaint, fallbackEmoji);
        } else {
          markFailed(id, generation);
          if (fallbackEmoji !== '') {
            publishCustomEmojiStatusAsset(id, '', repaint, fallbackEmoji);
          }
        }
      }).catch((e: TdError): void => {
        logE(`SenderStatusFetch.download(${fileId}) failed: ${e.message}`);
        markFailed(id, generation);
        if (generation === epoch && fallbackEmoji !== '') {
          publishCustomEmojiStatusAsset(id, '', repaint, fallbackEmoji);
        }
      });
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
  const client: TdClient = getTdClient();
  if (client !== activeClient) {
    resetSenderStatusFetch();
    activeClient = client;
  }
  const cached: CustomEmojiStatusAsset | undefined = customEmojiStatusAssetFor(customEmojiId);
  if (cached !== undefined && (cached.path !== '' || cached.fallbackEmoji !== '')) {
    return;
  }
  if (inFlight.has(customEmojiId) || pendingBatch.has(customEmojiId)) {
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
  activeClient = null;
  if (batchTimer >= 0) {
    clearTimeout(batchTimer);
    batchTimer = -1;
  }
  pendingBatch.clear();
  inFlight.clear();
  failedUntil.clear();
}
