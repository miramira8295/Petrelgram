import { TdObject, TdRequest } from '../tdkit/TdTypes';
import { SendPermissionPort } from '../store/SendPermissionApi';
import { normalizedForwardMessageIds } from '../util/forwardMessagesRequest';

export interface ForwardSourceItemInfo {
  messageId: number;
  canBeForwarded: boolean;
  canBeCopied: boolean;
  canBeCopiedToSecretChat: boolean;
  canGetLink: boolean;
  isScheduled: boolean;
  isUnsentOrFailed: boolean;
  hasProtectedContent: boolean;
  contentType: string;
  text: string;
  mediaAlbumId: string;
  senderName: string;
  thumbPath: string;
  fileName: string;
  fileSize: number;
  durationSec: number;
  blockReason: string;
}

export interface ForwardSourceVerifyResult {
  status: 'ok' | 'partial' | 'blocked' | 'error';
  items: ForwardSourceItemInfo[];
  forwardableIds: number[];
  copyableIds: number[];
  secretCopyableIds: number[];
  blockedItems: ForwardSourceItemInfo[];
  errorMessage: string;
}

function contentKindOf(content: TdObject | undefined): string {
  const t: string = (content?.['@type'] as string | undefined) ?? '';
  if (t === 'messagePhoto') { return 'photo'; }
  if (t === 'messageVideo') { return 'video'; }
  if (t === 'messageAnimation') { return 'animation'; }
  if (t === 'messageDocument') { return 'file'; }
  if (t === 'messageAudio') { return 'audio'; }
  if (t === 'messageVoiceNote') { return 'voice'; }
  if (t === 'messageVideoNote') { return 'videoNote'; }
  if (t === 'messageSticker') { return 'sticker'; }
  if (t === 'messagePoll') { return 'poll'; }
  if (t === 'messagePaidMedia') { return 'paidMedia'; }
  if (t === 'messageLocation' || t === 'messageVenue') { return 'location'; }
  if (t === 'messageContact') { return 'contact'; }
  if (t === 'messageText') { return 'text'; }
  return t !== '' ? t : 'text';
}

function contentTextOf(content: TdObject | undefined): string {
  if (content === undefined) { return ''; }
  const textObj = content['text'] as TdObject | undefined;
  if (textObj !== undefined && typeof textObj['text'] === 'string') {
    return textObj['text'] as string;
  }
  const captionObj = content['caption'] as TdObject | undefined;
  if (captionObj !== undefined && typeof captionObj['text'] === 'string') {
    return captionObj['text'] as string;
  }
  const pollObj = content['poll'] as TdObject | undefined;
  const questionObj = pollObj?.['question'] as TdObject | undefined;
  if (questionObj !== undefined && typeof questionObj['text'] === 'string') {
    return questionObj['text'] as string;
  }
  return '';
}

function localFilePath(file: TdObject | undefined): string {
  const local = file?.['local'] as TdObject | undefined;
  return (local?.['path'] as string | undefined) ?? '';
}

function contentThumbPathOf(content: TdObject | undefined): string {
  if (content === undefined) { return ''; }
  const t: string = (content['@type'] as string | undefined) ?? '';
  if (t === 'messagePhoto') {
    const photo = content['photo'] as TdObject | undefined;
    const sizes = (photo?.['sizes'] as TdObject[] | undefined) ?? [];
    for (let i: number = sizes.length - 1; i >= 0; i--) {
      const p: string = localFilePath(sizes[i]['photo'] as TdObject | undefined);
      if (p !== '') { return p; }
    }
  } else if (t === 'messageVideo') {
    const video = content['video'] as TdObject | undefined;
    const thumb = video?.['thumbnail'] as TdObject | undefined;
    return localFilePath(thumb?.['file'] as TdObject | undefined);
  } else if (t === 'messageDocument') {
    const doc = content['document'] as TdObject | undefined;
    const thumb = doc?.['thumbnail'] as TdObject | undefined;
    return localFilePath(thumb?.['file'] as TdObject | undefined);
  }
  return '';
}

function contentFileNameOf(content: TdObject | undefined): string {
  if (content === undefined) { return ''; }
  const t: string = (content['@type'] as string | undefined) ?? '';
  if (t === 'messageDocument') {
    const doc = content['document'] as TdObject | undefined;
    return (doc?.['file_name'] as string | undefined) ?? '';
  }
  if (t === 'messageAudio') {
    const audio = content['audio'] as TdObject | undefined;
    const title: string = (audio?.['title'] as string | undefined) ?? '';
    return title !== '' ? title : ((audio?.['file_name'] as string | undefined) ?? '');
  }
  return '';
}

function contentFileSizeOf(content: TdObject | undefined): number {
  if (content === undefined) { return 0; }
  const doc = content['document'] as TdObject | undefined;
  const audio = content['audio'] as TdObject | undefined;
  const video = content['video'] as TdObject | undefined;
  const file = (doc?.['document'] ?? audio?.['audio'] ?? video?.['video']) as TdObject | undefined;
  return (file?.['size'] as number | undefined) ?? 0;
}

function contentDurationOf(content: TdObject | undefined): number {
  if (content === undefined) { return 0; }
  const video = content['video'] as TdObject | undefined;
  const audio = content['audio'] as TdObject | undefined;
  const voice = content['voice_note'] as TdObject | undefined;
  const round = content['video_note'] as TdObject | undefined;
  return ((video?.['duration'] ?? audio?.['duration'] ?? voice?.['duration'] ?? round?.['duration']) as number | undefined) ?? 0;
}

// 统一走 TDLib getMessages + getMessageProperties 核验源消息转发/复制/密聊/链接权限。
// 明确区分「权限拒绝（blocked）」、「部分可转（partial）」与「网络/核验失败（error）」。
export async function verifyForwardSources(
  port: SendPermissionPort,
  chatId: number,
  rawMessageIds: number[],
  active: () => boolean = (): boolean => true
): Promise<ForwardSourceVerifyResult> {
  const ids: number[] = normalizedForwardMessageIds(rawMessageIds);
  if (chatId === 0 || ids.length === 0) {
    return {
      status: 'blocked', items: [], forwardableIds: [], copyableIds: [],
      secretCopyableIds: [], blockedItems: [], errorMessage: 'empty'
    };
  }

  const messageMap: Map<number, TdObject | null> = new Map<number, TdObject | null>();
  try {
    for (let start: number = 0; start < ids.length; start += 100) {
      if (!active()) {
        return {
          status: 'error', items: [], forwardableIds: [], copyableIds: [],
          secretCopyableIds: [], blockedItems: [], errorMessage: 'cancelled'
        };
      }
      const batch: number[] = ids.slice(start, start + 100);
      const req: TdRequest = { '@type': 'getMessages' };
      req['chat_id'] = chatId;
      req['message_ids'] = batch;
      const res: TdObject = await port(req);
      const msgs = (res['messages'] as (TdObject | null)[] | undefined) ?? [];
      for (let i: number = 0; i < batch.length; i++) {
        messageMap.set(batch[i], msgs[i] ?? null);
      }
    }
  } catch (e) {
    return {
      status: 'error', items: [], forwardableIds: [], copyableIds: [],
      secretCopyableIds: [], blockedItems: [], errorMessage: (e as Error).message ?? 'getMessages failed'
    };
  }

  const items: ForwardSourceItemInfo[] = [];
  const forwardableIds: number[] = [];
  const copyableIds: number[] = [];
  const secretCopyableIds: number[] = [];
  const blockedItems: ForwardSourceItemInfo[] = [];

  try {
    for (let start: number = 0; start < ids.length; start += 6) {
      if (!active()) {
        return {
          status: 'error', items: [], forwardableIds: [], copyableIds: [],
          secretCopyableIds: [], blockedItems: [], errorMessage: 'cancelled'
        };
      }
      const batch: number[] = ids.slice(start, start + 6);
      const batchInfos: ForwardSourceItemInfo[] = await Promise.all(
        batch.map(async (msgId: number): Promise<ForwardSourceItemInfo> => {
          const msg: TdObject | null = messageMap.get(msgId) ?? null;
          if (msg === null) {
            return {
              messageId: msgId,
              canBeForwarded: false,
              canBeCopied: false,
              canBeCopiedToSecretChat: false,
              canGetLink: false,
              isScheduled: false,
              isUnsentOrFailed: true,
              hasProtectedContent: false,
              contentType: 'text',
              text: '',
              mediaAlbumId: '',
              senderName: '',
              thumbPath: '',
              fileName: '',
              fileSize: 0,
              durationSec: 0,
              blockReason: 'deleted'
            };
          }
          const isScheduled: boolean = msg['scheduling_state'] !== undefined && msg['scheduling_state'] !== null;
          const isUnsentOrFailed: boolean = msg['sending_state'] !== undefined && msg['sending_state'] !== null;
          const content = msg['content'] as TdObject | undefined;
          const albumRaw = msg['media_album_id'];
          const mediaAlbumId: string = albumRaw !== undefined && albumRaw !== null && String(albumRaw) !== '0'
            ? String(albumRaw) : '';

          if (isScheduled || isUnsentOrFailed) {
            return {
              messageId: msgId,
              canBeForwarded: false,
              canBeCopied: false,
              canBeCopiedToSecretChat: false,
              canGetLink: false,
              isScheduled,
              isUnsentOrFailed,
              hasProtectedContent: false,
              contentType: contentKindOf(content),
              text: contentTextOf(content),
              mediaAlbumId,
              senderName: '',
              thumbPath: contentThumbPathOf(content),
              fileName: contentFileNameOf(content),
              fileSize: contentFileSizeOf(content),
              durationSec: contentDurationOf(content),
              blockReason: isScheduled ? 'scheduled' : 'unsent'
            };
          }

          const propReq: TdRequest = { '@type': 'getMessageProperties' };
          propReq['chat_id'] = chatId;
          propReq['message_id'] = msgId;
          const props: TdObject = await port(propReq);
          const canForward: boolean = props['can_be_forwarded'] === true;
          const canCopy: boolean = props['can_be_copied'] === true;
          const canCopySecret: boolean = props['can_be_copied_to_secret_chat'] === true;
          const canGetLink: boolean = props['can_get_link'] === true;
          const protectedContent: boolean = props['has_protected_content'] === true ||
            props['has_protected_content_by_other_user'] === true ||
            (!canForward && !canCopy);
          return {
            messageId: msgId,
            canBeForwarded: canForward,
            canBeCopied: canCopy,
            canBeCopiedToSecretChat: canCopySecret,
            canGetLink,
            isScheduled: false,
            isUnsentOrFailed: false,
            hasProtectedContent: protectedContent,
            contentType: contentKindOf(content),
            text: contentTextOf(content),
            mediaAlbumId,
            senderName: '',
            thumbPath: contentThumbPathOf(content),
            fileName: contentFileNameOf(content),
            fileSize: contentFileSizeOf(content),
            durationSec: contentDurationOf(content),
            blockReason: canForward ? '' : (protectedContent ? 'protected' : 'restricted')
          };
        })
      );
      for (let i: number = 0; i < batchInfos.length; i++) {
        const info: ForwardSourceItemInfo = batchInfos[i];
        items.push(info);
        if (info.canBeForwarded) {
          forwardableIds.push(info.messageId);
        } else {
          blockedItems.push(info);
        }
        if (info.canBeCopied) {
          copyableIds.push(info.messageId);
        }
        if (info.canBeCopiedToSecretChat) {
          secretCopyableIds.push(info.messageId);
        }
      }
    }
  } catch (e) {
    return {
      status: 'error', items: [], forwardableIds: [], copyableIds: [],
      secretCopyableIds: [], blockedItems: [], errorMessage: (e as Error).message ?? 'getMessageProperties failed'
    };
  }

  if (forwardableIds.length === 0) {
    return {
      status: 'blocked', items, forwardableIds, copyableIds, secretCopyableIds, blockedItems, errorMessage: ''
    };
  }
  if (blockedItems.length > 0) {
    return {
      status: 'partial', items, forwardableIds, copyableIds, secretCopyableIds, blockedItems, errorMessage: ''
    };
  }
  return {
    status: 'ok', items, forwardableIds, copyableIds, secretCopyableIds, blockedItems, errorMessage: ''
  };
}

export function allItemsCanBeCopied(items: ForwardSourceItemInfo[], activeIds: number[]): boolean {
  if (activeIds.length === 0) { return false; }
  const set: Set<number> = new Set<number>(activeIds);
  let matched: number = 0;
  for (let i: number = 0; i < items.length; i++) {
    if (set.has(items[i].messageId)) {
      matched++;
      if (!items[i].canBeCopied) { return false; }
    }
  }
  return matched > 0;
}

export function allItemsCanBeCopiedToSecret(items: ForwardSourceItemInfo[], activeIds: number[]): boolean {
  if (activeIds.length === 0) { return false; }
  const set: Set<number> = new Set<number>(activeIds);
  let matched: number = 0;
  for (let i: number = 0; i < items.length; i++) {
    if (set.has(items[i].messageId)) {
      matched++;
      if (!items[i].canBeCopiedToSecretChat) { return false; }
    }
  }
  return matched > 0;
}

export function nonCopyableIds(items: ForwardSourceItemInfo[], activeIds: number[]): number[] {
  const set: Set<number> = new Set<number>(activeIds);
  const out: number[] = [];
  for (let i: number = 0; i < items.length; i++) {
    if (set.has(items[i].messageId) && !items[i].canBeCopied) {
      out.push(items[i].messageId);
    }
  }
  return out;
}
