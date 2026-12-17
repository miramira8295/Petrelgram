import { TdClient } from '../tdkit/TdClient';
import { TdObject, TdRequest, TdError } from '../tdkit/TdTypes';
import { formatPreview } from '../util/formatPreview';
import { str } from '../util/strings';

// TDLib 的下载管理器（searchFileDownloads 系列）与磁盘扫描是两套数据源：
// 只有下载管理器登记过的文件才能被暂停/继续/移除，所以这里的模型以
// file_id 为主键，UI 侧凡是没有 file_id 的历史文件都不提供操作入口。

const DOWNLOAD_TIMEOUT_MS: number = 15000;
// TDLib 服务端对单页 limit 不设硬上限，但一次拉太多会拖慢首屏，取和列表页一致的 50。
const DEFAULT_PAGE_LIMIT: number = 50;
const MAX_PAGE_LIMIT: number = 200;

export interface DownloadCounts {
  activeCount: number;
  pausedCount: number;
  completedCount: number;
}

export interface DownloadEntry {
  fileId: number;
  chatId: number;
  messageId: number;
  // 来源消息的可读摘要，UI 用它做副标题；消息缺失时为空串。
  preview: string;
  // 原始文件名（document/video/audio 才有），UI 用它做标题；取不到时为空串。
  fileName: string;
  addDate: number;      // 秒
  completeDate: number; // 秒，0 表示尚未完成
  isPaused: boolean;
  // 来源消息的内容类型（message.content['@type']），下载中心据此分类；取不到为空串。
  contentType?: string;
  thumbFileId?: number;
  thumbPath?: string;
  miniThumb?: string;
}

export interface DownloadThumbInfo {
  fileId: number;
  path: string;
  miniThumb: string;
}

export interface DownloadPage {
  counts: DownloadCounts;
  entries: DownloadEntry[];
  // TDLib 的游标分页：空串表示没有下一页。
  nextOffset: string;
}

export interface DownloadQuery {
  query: string;
  onlyActive: boolean;
  onlyCompleted: boolean;
  offset: string;
  limit: number;
}

export function emptyDownloadCounts(): DownloadCounts {
  return { activeCount: 0, pausedCount: 0, completedCount: 0 };
}

export function emptyDownloadPage(): DownloadPage {
  return { counts: emptyDownloadCounts(), entries: [], nextOffset: '' };
}

export function defaultDownloadQuery(): DownloadQuery {
  return { query: '', onlyActive: false, onlyCompleted: false, offset: '', limit: DEFAULT_PAGE_LIMIT };
}

function safeCount(value: Object | undefined): number {
  const parsed = value as number | undefined;
  return parsed !== undefined && Number.isFinite(parsed) && parsed > 0 ? Math.floor(parsed) : 0;
}

function clampLimit(limit: number): number {
  if (!Number.isFinite(limit) || limit <= 0) {
    return DEFAULT_PAGE_LIMIT;
  }
  return Math.min(MAX_PAGE_LIMIT, Math.round(limit));
}

// —— 请求构造（纯函数，便于单测断言 JSON 形状）——

export function buildSearchDownloadsRequest(query: DownloadQuery): TdRequest {
  const request: TdRequest = { '@type': 'searchFileDownloads' };
  request['query'] = query.query;
  request['only_active'] = query.onlyActive;
  request['only_completed'] = query.onlyCompleted;
  request['offset'] = query.offset;
  request['limit'] = clampLimit(query.limit);
  return request;
}

export function buildTogglePausedRequest(fileId: number, isPaused: boolean): TdRequest {
  const request: TdRequest = { '@type': 'toggleDownloadIsPaused' };
  request['file_id'] = fileId;
  request['is_paused'] = isPaused;
  return request;
}

export function buildToggleAllPausedRequest(arePaused: boolean): TdRequest {
  const request: TdRequest = { '@type': 'toggleAllDownloadsArePaused' };
  request['are_paused'] = arePaused;
  return request;
}

export function buildRemoveDownloadRequest(fileId: number, deleteFromCache: boolean): TdRequest {
  const request: TdRequest = { '@type': 'removeFileFromDownloads' };
  request['file_id'] = fileId;
  request['delete_from_cache'] = deleteFromCache;
  return request;
}

export function buildRemoveAllDownloadsRequest(
  onlyActive: boolean, onlyCompleted: boolean, deleteFromCache: boolean
): TdRequest {
  const request: TdRequest = { '@type': 'removeAllFilesFromDownloads' };
  request['only_active'] = onlyActive;
  request['only_completed'] = onlyCompleted;
  request['delete_from_cache'] = deleteFromCache;
  return request;
}

export function buildAddToDownloadsRequest(
  fileId: number, chatId: number, messageId: number, priority: number
): TdRequest {
  const request: TdRequest = { '@type': 'addFileToDownloads' };
  request['file_id'] = fileId;
  request['chat_id'] = chatId;
  request['message_id'] = messageId;
  // TDLib 只接受 1..32 的优先级，越界会直接报错，这里在边界处收敛。
  request['priority'] = Math.max(1, Math.min(32, Math.round(priority)));
  return request;
}

// —— 响应解析 ——

export function parseDownloadCounts(raw: TdObject | undefined): DownloadCounts {
  if (raw === undefined) {
    return emptyDownloadCounts();
  }
  return {
    activeCount: safeCount(raw['active_count']),
    pausedCount: safeCount(raw['paused_count']),
    completedCount: safeCount(raw['completed_count'])
  };
}

const NAMED_MEDIA: string[] = ['document', 'video', 'audio', 'animation'];

function mediaName(node: TdObject, fileId: number = 0): string {
  for (const key of NAMED_MEDIA) {
    const media = node[key] as TdObject | undefined;
    const name = (media?.['file_name'] as string | undefined) ?? '';
    const file = media?.[key] as TdObject | undefined;
    if (name !== '' && (fileId === 0 || file?.['id'] === fileId)) { return name; }
  }
  return '';
}

export function downloadFileName(message: TdObject | undefined, fileId: number = 0): string {
  const content = message?.['content'] as TdObject | undefined;
  if (content === undefined) { return ''; }
  if (content['@type'] !== 'messageRichMessage') { return mediaName(content); }
  if (fileId <= 0) { return ''; }
  // Each attachment in a rich message shares the same source message.
  const rich = content['message'] as TdObject | undefined;
  const pending = ((rich?.['blocks'] as TdObject[] | undefined) ?? []).slice();
  for (let block = pending.pop(); block !== undefined; block = pending.pop()) {
    const name = mediaName(block, fileId);
    if (name !== '') { return name; }
    const cover = block['cover'] as TdObject | undefined;
    if (cover) { pending.push(cover); }
    const children = (block['blocks'] ?? block['items'] ?? block['page_blocks']) as TdObject[] | undefined;
    if (children !== undefined) {
      for (const child of children) { pending.push(child); }
    }
  }
  return '';
}

const EMPTY_THUMB_INFO: DownloadThumbInfo = { fileId: 0, path: '', miniThumb: '' };

function thumbFileIdOf(file: TdObject | undefined): number {
  const id = file !== undefined ? (file['id'] as number | undefined) : undefined;
  return typeof id === 'number' && Number.isSafeInteger(id) && id > 0 ? id : 0;
}

function localCompletedPath(file: TdObject | undefined): string {
  const local = file !== undefined ? (file['local'] as TdObject | undefined) : undefined;
  if (local === undefined || (local['is_downloading_completed'] as boolean | undefined) !== true) {
    return '';
  }
  const path = local['path'] as string | undefined;
  return typeof path === 'string' && path !== '' ? path : '';
}

function miniUrlOf(holder: TdObject | undefined, field: string = 'minithumbnail'): string {
  const mini = holder !== undefined ? (holder[field] as TdObject | undefined) : undefined;
  const data = mini !== undefined ? (mini['data'] as string | undefined) : undefined;
  return typeof data === 'string' && data !== '' ? `data:image/jpeg;base64,${data}` : '';
}

function isRasterThumbnailFormat(thumb: TdObject): boolean {
  const format = thumb['format'] as TdObject | undefined;
  const type = format !== undefined ? ((format['@type'] as string | undefined) ?? '') : '';
  return type === '' || type === 'thumbnailFormatJpeg' || type === 'thumbnailFormatPng' ||
    type === 'thumbnailFormatWebp' || type === 'thumbnailFormatGif';
}

function thumbFromThumbnail(thumb: TdObject | undefined): DownloadThumbInfo {
  if (thumb === undefined || !isRasterThumbnailFormat(thumb)) {
    return EMPTY_THUMB_INFO;
  }
  const file = (thumb['file'] ?? thumb['photo'] ?? thumb['thumbnail']) as TdObject | undefined;
  const id: number = thumbFileIdOf(file);
  if (id === 0) {
    return EMPTY_THUMB_INFO;
  }
  return { fileId: id, path: localCompletedPath(file), miniThumb: '' };
}

function thumbFromPhoto(photo: TdObject | undefined): DownloadThumbInfo {
  if (photo === undefined) {
    return EMPTY_THUMB_INFO;
  }
  const mini: string = miniUrlOf(photo);
  const sizes = photo['sizes'] as TdObject[] | undefined;
  if (!Array.isArray(sizes) || sizes.length === 0) {
    return mini !== '' ? { fileId: 0, path: '', miniThumb: mini } : EMPTY_THUMB_INFO;
  }
  let localPreferred: DownloadThumbInfo | null = null;
  let localFallback: DownloadThumbInfo | null = null;
  for (let i = 0; i < sizes.length; i++) {
    const size = sizes[i];
    const file = size['photo'] as TdObject | undefined;
    const id: number = thumbFileIdOf(file);
    const path: string = localCompletedPath(file);
    if (id === 0 || path === '') {
      continue;
    }
    const w: number = (size['width'] as number | undefined) ?? 0;
    const h: number = (size['height'] as number | undefined) ?? 0;
    const info: DownloadThumbInfo = { fileId: id, path: path, miniThumb: mini };
    if (localPreferred === null && Math.max(w, h) >= 120) {
      localPreferred = info;
    }
    localFallback = info;
  }
  if (localPreferred !== null) {
    return localPreferred;
  }
  if (localFallback !== null) {
    return localFallback;
  }
  let picked: TdObject = sizes[sizes.length - 1];
  for (let i = 0; i < sizes.length; i++) {
    const size = sizes[i];
    const w: number = (size['width'] as number | undefined) ?? 0;
    const h: number = (size['height'] as number | undefined) ?? 0;
    if (Math.max(w, h) >= 120 && thumbFileIdOf(size['photo'] as TdObject | undefined) > 0) {
      picked = size;
      break;
    }
  }
  const file = picked['photo'] as TdObject | undefined;
  return { fileId: thumbFileIdOf(file), path: localCompletedPath(file), miniThumb: mini };
}

function videoThumbObject(video: TdObject | undefined): TdObject | undefined {
  if (video === undefined) {
    return undefined;
  }
  const direct = video['thumbnail'] as TdObject | undefined;
  if (direct !== undefined) {
    return direct;
  }
  const nested = video['video'] as TdObject | undefined;
  if (nested !== undefined) {
    const inner = nested['thumbnail'] as TdObject | undefined;
    if (inner !== undefined) {
      return inner;
    }
  }
  return video['thumb'] as TdObject | undefined;
}

function withMiniThumb(info: DownloadThumbInfo, mini: string): DownloadThumbInfo {
  if (info.miniThumb !== '' || mini === '') {
    return info;
  }
  return { fileId: info.fileId, path: info.path, miniThumb: mini };
}

function thumbFromVideoOrCover(node: TdObject, video: TdObject | undefined): DownloadThumbInfo {
  const cover = node['cover'] as TdObject | undefined;
  const coverInfo: DownloadThumbInfo = thumbFromPhoto(cover);
  const videoMini: string = miniUrlOf(video);
  const fallbackMini: string = coverInfo.miniThumb !== '' ? coverInfo.miniThumb : videoMini;
  if (coverInfo.fileId !== 0) {
    return withMiniThumb(coverInfo, fallbackMini);
  }
  const videoThumb: DownloadThumbInfo = thumbFromThumbnail(videoThumbObject(video));
  if (videoThumb.fileId !== 0) {
    return withMiniThumb(videoThumb, fallbackMini);
  }
  return fallbackMini !== '' ? { fileId: 0, path: '', miniThumb: fallbackMini } : EMPTY_THUMB_INFO;
}

function hasThumbInfo(info: DownloadThumbInfo): boolean {
  return info.fileId !== 0 || info.path !== '' || info.miniThumb !== '';
}

function nodeMatchesFileId(node: TdObject | undefined, fileId: number, depth: number = 0): boolean {
  if (node === undefined || (node as Object | null) === null || typeof node !== 'object' || depth > 6) {
    return false;
  }
  if (Array.isArray(node)) {
    for (const child of (node as Object[])) {
      if (nodeMatchesFileId(child as TdObject | undefined, fileId, depth + 1)) { return true; }
    }
    return false;
  }
  if ((node['@type'] as string | undefined) === 'file' && (node['id'] as number | undefined) === fileId) {
    return true;
  }
  for (const key of Object.keys(node)) {
    const child = node[key] as Object | undefined;
    if (child !== undefined && typeof child === 'object' &&
      nodeMatchesFileId(child as TdObject, fileId, depth + 1)) {
      return true;
    }
  }
  return false;
}

function thumbFromPaidMediaItem(item: TdObject): DownloadThumbInfo {
  const type = (item['@type'] as string | undefined) ?? '';
  if (type === 'paidMediaPhoto' || item['photo'] !== undefined) {
    return thumbFromPhoto(item['photo'] as TdObject | undefined);
  }
  if (type === 'paidMediaVideo' || item['video'] !== undefined) {
    return thumbFromVideoOrCover(item, item['video'] as TdObject | undefined);
  }
  const mini: string = miniUrlOf(item);
  return mini !== '' ? { fileId: 0, path: '', miniThumb: mini } : EMPTY_THUMB_INFO;
}

function thumbFromContentNode(node: TdObject, fileId: number): DownloadThumbInfo {
  const type = (node['@type'] as string | undefined) ?? '';
  if (type === 'messagePhoto' || type === 'paidMediaPhoto' || type === 'pageBlockPhoto' || node['photo'] !== undefined) {
    const photoThumb = thumbFromPhoto(node['photo'] as TdObject | undefined);
    if (hasThumbInfo(photoThumb)) { return photoThumb; }
  }
  if (type === 'messageVideo' || type === 'paidMediaVideo' || type === 'pageBlockVideo' || node['video'] !== undefined) {
    const videoThumb = thumbFromVideoOrCover(node, node['video'] as TdObject | undefined);
    if (hasThumbInfo(videoThumb)) { return videoThumb; }
  }
  if (type === 'messageAnimation' || type === 'pageBlockAnimation' || node['animation'] !== undefined) {
    const anim = node['animation'] as TdObject | undefined;
    const animThumb = withMiniThumb(
      thumbFromThumbnail(anim !== undefined ? (anim['thumbnail'] as TdObject | undefined) : undefined),
      miniUrlOf(anim)
    );
    if (hasThumbInfo(animThumb)) { return animThumb; }
  }
  if (type === 'messageVideoNote' || node['video_note'] !== undefined) {
    const vn = node['video_note'] as TdObject | undefined;
    const vnThumb = withMiniThumb(
      thumbFromThumbnail(vn !== undefined ? (vn['thumbnail'] as TdObject | undefined) : undefined),
      miniUrlOf(vn)
    );
    if (hasThumbInfo(vnThumb)) { return vnThumb; }
  }
  if (type === 'messageDocument' || node['document'] !== undefined) {
    const doc = node['document'] as TdObject | undefined;
    const docThumb = withMiniThumb(
      thumbFromThumbnail(doc !== undefined ? (doc['thumbnail'] as TdObject | undefined) : undefined),
      miniUrlOf(doc)
    );
    if (hasThumbInfo(docThumb)) { return docThumb; }
  }
  if (type === 'messageAudio' || type === 'pageBlockAudio' || node['audio'] !== undefined) {
    const audio = node['audio'] as TdObject | undefined;
    const audioThumb = withMiniThumb(
      thumbFromThumbnail(audio !== undefined ? (audio['album_cover_thumbnail'] as TdObject | undefined) : undefined),
      miniUrlOf(audio, 'album_cover_minithumbnail')
    );
    if (hasThumbInfo(audioThumb)) { return audioThumb; }
  }
  if (type === 'messagePaidMedia') {
    const media = node['media'] as TdObject[] | undefined;
    if (Array.isArray(media)) {
      for (const item of media) {
        if (fileId <= 0 || nodeMatchesFileId(item, fileId)) {
          const itemThumb = thumbFromPaidMediaItem(item);
          if (hasThumbInfo(itemThumb)) { return itemThumb; }
        }
      }
    }
  }
  if (type === 'messageRichMessage') {
    const rich = node['message'] as TdObject | undefined;
    const pending = ((rich?.['blocks'] as TdObject[] | undefined) ?? []).slice();
    for (let block = pending.pop(); block !== undefined; block = pending.pop()) {
      const matched: boolean = fileId <= 0 || nodeMatchesFileId(block, fileId);
      if (matched) {
        const blockCover = thumbFromPhoto(block['cover'] as TdObject | undefined);
        if (hasThumbInfo(blockCover)) { return blockCover; }
        const blockThumb = thumbFromContentNode(block, fileId);
        if (hasThumbInfo(blockThumb)) { return blockThumb; }
      }
      const cover = block['cover'] as TdObject | undefined;
      if (cover !== undefined) { pending.push(cover); }
      const children = (block['blocks'] ?? block['items'] ?? block['page_blocks']) as TdObject[] | undefined;
      if (children !== undefined) {
        for (const child of children) { pending.push(child); }
      }
    }
  }
  if (node['cover'] !== undefined) {
    return thumbFromPhoto(node['cover'] as TdObject | undefined);
  }
  return EMPTY_THUMB_INFO;
}

export function extractDownloadThumb(message: TdObject | undefined, fileId: number = 0): DownloadThumbInfo {
  const content = message?.['content'] as TdObject | undefined;
  if (content === undefined) {
    return EMPTY_THUMB_INFO;
  }
  return thumbFromContentNode(content, fileId);
}

export function parseDownloadEntry(raw: TdObject): DownloadEntry {
  const message = raw['message'] as TdObject | undefined;
  const content = message !== undefined ? (message['content'] as TdObject | undefined) : undefined;
  const fileId = (raw['file_id'] as number | undefined) ?? 0;
  const thumb: DownloadThumbInfo = extractDownloadThumb(message, fileId);
  return {
    fileName: downloadFileName(message, fileId),
    contentType: content !== undefined ? ((content['@type'] as string | undefined) ?? '') : '',
    fileId: fileId,
    chatId: message !== undefined ? ((message['chat_id'] as number | undefined) ?? 0) : 0,
    messageId: message !== undefined ? ((message['id'] as number | undefined) ?? 0) : 0,
    preview: message !== undefined ? formatPreview(message) : '',
    addDate: safeCount(raw['add_date']),
    completeDate: safeCount(raw['complete_date']),
    isPaused: (raw['is_paused'] as boolean | undefined) ?? false,
    thumbFileId: thumb.fileId,
    thumbPath: thumb.path,
    miniThumb: thumb.miniThumb
  };
}

export function parseDownloadPage(res: TdObject): DownloadPage {
  const files = (res['files'] as TdObject[] | undefined) ?? [];
  const entries: DownloadEntry[] = [];
  for (const raw of files) {
    const entry = parseDownloadEntry(raw);
    // file_id 是操作主键，缺失的条目无法暂停/移除，直接丢弃而不是渲染死行。
    if (entry.fileId !== 0) {
      entries.push(entry);
    }
  }
  return {
    counts: parseDownloadCounts(res['total_counts'] as TdObject | undefined),
    entries,
    nextOffset: (res['next_offset'] as string | undefined) ?? ''
  };
}

// 把 TDLib 错误翻译成用户能看懂的中文；未知错误保留原文便于排查。
export function downloadErrorMessage(action: string, error: Object): string {
  const tdError = error as TdError | undefined;
  const raw = tdError !== undefined && tdError.message !== undefined ? tdError.message : '';
  if (raw.includes('FILE_DOWNLOAD_ID_INVALID') || raw.includes('File is not being downloaded')) {
    return str('dl_not_in_list', action);
  }
  if (raw.includes('FILE_ID_INVALID') || raw.includes('Invalid file identifier')) {
    return str('dl_bad_id', action);
  }
  if (raw === '') {
    return str('dl_failed_retry', action);
  }
  return str('dl_failed_msg', action, raw);
}

// —— 网络调用（薄封装，错误原样抛出交由调用方转成 toast）——

export async function searchDownloads(client: TdClient, query: DownloadQuery): Promise<DownloadPage> {
  const res = await client.send(buildSearchDownloadsRequest(query), DOWNLOAD_TIMEOUT_MS);
  return parseDownloadPage(res);
}

export async function setDownloadPaused(client: TdClient, fileId: number, isPaused: boolean): Promise<void> {
  await client.send(buildTogglePausedRequest(fileId, isPaused), DOWNLOAD_TIMEOUT_MS);
}

export async function setAllDownloadsPaused(client: TdClient, arePaused: boolean): Promise<void> {
  await client.send(buildToggleAllPausedRequest(arePaused), DOWNLOAD_TIMEOUT_MS);
}

export async function removeDownload(client: TdClient, fileId: number, deleteFromCache: boolean): Promise<void> {
  await client.send(buildRemoveDownloadRequest(fileId, deleteFromCache), DOWNLOAD_TIMEOUT_MS);
}

export async function removeAllDownloads(
  client: TdClient, onlyActive: boolean, onlyCompleted: boolean, deleteFromCache: boolean
): Promise<void> {
  await client.send(
    buildRemoveAllDownloadsRequest(onlyActive, onlyCompleted, deleteFromCache), DOWNLOAD_TIMEOUT_MS);
}

export async function addToDownloads(
  client: TdClient, fileId: number, chatId: number, messageId: number, priority: number = 1
): Promise<void> {
  await client.send(buildAddToDownloadsRequest(fileId, chatId, messageId, priority), DOWNLOAD_TIMEOUT_MS);
}
