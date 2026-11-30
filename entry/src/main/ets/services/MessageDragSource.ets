import { UIContext } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { unifiedDataChannel as udc } from '@kit.ArkData';
import { fileUri, fileIo } from '@kit.CoreFileKit';
import { messageDragOriginTag, setMessageDragActive } from '../util/messageDragOrigin';
import { getActiveTdAccountSlot, getTdClient } from '../tdkit/Globals';
import { TdClient } from '../tdkit/TdClient';
import { TdObject, TdRequest } from '../tdkit/TdTypes';
import { completedDragFilePath, messageDragPayload, messageDragPhotoFileIds, MessageDragPayload } from '../util/messageDrag';

interface PreparedMessageDrag {
  dataLoadParams: udc.DataLoadParams;
  originTag: string;
}

interface AllowedMessageDrag {
  payload: MessageDragPayload;
  photoIds: number[];
}

function mediaRecord(type: string, uri: string): udc.File {
  if (type === 'general.image') { const record = new udc.Image(); record.imageUri = uri; return record; }
  if (type === 'general.video') { const record = new udc.Video(); record.videoUri = uri; return record; }
  if (type === 'general.audio') { const record = new udc.Audio(); record.audioUri = uri; return record; }
  const record = new udc.File(); record.uri = uri; return record;
}

function textRecord(text: string): udc.PlainText {
  const record = new udc.PlainText(); record.textContent = text; return record;
}

function tagged(data: udc.UnifiedData, origin: string): udc.UnifiedData {
  const properties = data.properties;
  properties.tag = origin;
  data.properties = properties;
  return data;
}

// Native onDragStart and getComponentSnapshot().getSync() are synchronous. Start
// authorization at pointer-down so neither path previews an unverified bubble.
class DragSource {
  readonly client: TdClient = getTdClient();
  readonly slot: string = getActiveTdAccountSlot();
  readonly chatId: number;
  readonly messageId: number;
  allowed: AllowedMessageDrag | null = null;
  claimed: boolean = false;
  revision: number = 0;
  private closed: boolean = false;
  private signedOut: boolean = false;
  private off: Array<() => void> = [];
  private holdTimer: number = -1;
  private expiry: number = -1;

  constructor(chatId: number, messageId: number) {
    this.chatId = chatId;
    this.messageId = messageId;
  }

  current(): boolean {
    return !this.signedOut && this.client === getTdClient() && this.slot === getActiveTdAccountSlot();
  }

  start(immediate: boolean): void {
    const check = (): void => {
      this.holdTimer = -1;
      if (this.closed || !this.current()) { return; }
      const messageChanged = (u: TdObject): void => {
        if (u['chat_id'] === this.chatId && u['message_id'] === this.messageId) { this.invalidate(); }
      };
      this.off.push(this.client.onUpdate('updateMessageContent', messageChanged));
      this.off.push(this.client.onUpdate('updateMessageEdited', messageChanged));
      this.off.push(this.client.onUpdate('updateDeleteMessages', (u: TdObject): void => {
        const ids = u['message_ids'] as number[] | undefined;
        if (u['chat_id'] === this.chatId && ids?.includes(this.messageId)) { this.invalidate(); }
      }));
      const chatChanged = (u: TdObject): void => {
        if (u['chat_id'] === this.chatId) { this.invalidate(); }
      };
      this.off.push(this.client.onUpdate('updateChatHasProtectedContent', chatChanged));
      this.off.push(this.client.onUpdate('updateChatPermissions', chatChanged));
      this.off.push(this.client.onUpdate('updateAuthorizationState', (u: TdObject): void => {
        const state = u['authorization_state'] as TdObject | undefined;
        if (state?.['@type'] !== 'authorizationStateReady') {
          this.signedOut = true;
          this.close();
        }
      }));
      this.read().then((allowed: AllowedMessageDrag | null): void => {
        if (pendingSource === this) { this.allowed = allowed; }
      });
      this.expiry = setTimeout((): void => { this.close(); }, 30000);
    };
    if (immediate) { check(); } else { this.holdTimer = setTimeout(check, 180); }
  }

  private invalidate(): void {
    this.revision++;
    this.allowed = null;
  }

  close(): void {
    this.closed = true;
    if (this.holdTimer >= 0) { clearTimeout(this.holdTimer); }
    if (this.expiry >= 0) { clearTimeout(this.expiry); }
    for (const off of this.off) { off(); }
    this.off = [];
    this.invalidate();
    if (pendingSource === this) { pendingSource = null; }
  }

  async read(): Promise<AllowedMessageDrag | null> {
    const revision = this.revision;
    if (!this.current()) { return null; }
    const msgReq: TdRequest = { '@type': 'getMessage' };
    msgReq['chat_id'] = this.chatId; msgReq['message_id'] = this.messageId;
    const propsReq: TdRequest = { '@type': 'getMessageProperties' };
    propsReq['chat_id'] = this.chatId; propsReq['message_id'] = this.messageId;
    try {
      const pair: TdObject[] = await Promise.all([this.client.send(msgReq, 3000), this.client.send(propsReq, 3000)]);
      if (!this.current() || revision !== this.revision ||
        pair[0]['chat_id'] !== this.chatId || pair[0]['id'] !== this.messageId) { return null; }
      const payload = messageDragPayload(pair[0], pair[1]);
      if (payload === null) { return null; }
      return { payload, photoIds: payload.type === 'general.image' ? messageDragPhotoFileIds(pair[0]) : [] };
    } catch (_) { return null; }
  }
}

let pendingSource: DragSource | null = null;

export function preflightMessageDrag(chatId: number, messageId: number, immediate: boolean = false): () => void {
  pendingSource?.close();
  if (chatId === 0 || messageId <= 0 || !getTdClient() || !getActiveTdAccountSlot()) { return (): void => {}; }
  const source = new DragSource(chatId, messageId);
  pendingSource = source;
  source.start(immediate);
  return (): void => { if (!source.claimed) { source.close(); } };
}

interface DragFile {
  id: number;
  path: string;
}

async function resolveFile(source: DragSource, allowed: AllowedMessageDrag): Promise<DragFile | null> {
  const id = allowed.payload.fileId;
  const pathOf = async (file: TdObject, fileId: number): Promise<DragFile | null> => {
    const path = completedDragFilePath(file);
    if (file['id'] !== fileId || path === '' || !await fileIo.access(path)) { return null; }
    return { id: fileId, path };
  };
  const lookup: TdRequest = { '@type': 'getFile' };
  lookup['file_id'] = id;
  const original = await pathOf(await source.client.send(lookup, 3000), id);
  if (original !== null || allowed.photoIds.length === 0 || !source.current()) { return original; }
  // The transfer starts as soon as the drag starts. Give the original a chance to
  // finish, then fall back to the largest local size. No file-status polling.
  try {
    const request: TdRequest = { '@type': 'downloadFile' };
    request['file_id'] = id; request['priority'] = 32;
    request['offset'] = 0; request['limit'] = 0; request['synchronous'] = true;
    const downloaded = await pathOf(await source.client.send(request, 12000), id);
    if (downloaded !== null) { return downloaded; }
  } catch (_) { /* A smaller photo may already be on disk. */ }
  for (const otherId of allowed.photoIds) {
    if (!source.current()) { return null; }
    if (otherId === id) { continue; }
    const req: TdRequest = { '@type': 'getFile' };
    req['file_id'] = otherId;
    const file = await source.client.send(req, 3000);
    const local = await pathOf(file, otherId);
    if (local !== null) { return local; }
  }
  return null;
}

interface DragContents {
  payload: MessageDragPayload;
  file: DragFile | null;
}

async function readContents(source: DragSource, type: string): Promise<DragContents | null> {
  try {
    const allowed = await source.read();
    if (allowed === null || allowed.payload.type !== type || !source.current()) { return null; }
    if (type === 'general.plain-text') { return { payload: allowed.payload, file: null }; }
    let file: DragFile | null = null;
    try { file = await resolveFile(source, allowed); } catch (_) { /* Check whether a caption is still available. */ }
    // The message, its permissions or its owning account can change during I/O.
    const fresh = await source.read();
    if (fresh === null || fresh.payload.type !== type || !source.current() ||
      fresh.payload.fileId !== allowed.payload.fileId) { return null; }
    if (file === null && (type !== 'general.image' || fresh.payload.text === '')) { return null; }
    if (file !== null && file.id !== fresh.payload.fileId && fresh.photoIds.indexOf(file.id) < 0) { return null; }
    return { payload: fresh.payload, file };
  } catch (_) { return null; }
}

function buildData(contents: DragContents, originTag: string): udc.UnifiedData {
  const file = contents.file;
  if (file === null) { return tagged(new udc.UnifiedData(textRecord(contents.payload.text)), originTag); }
  const data = new udc.UnifiedData(mediaRecord(contents.payload.type, fileUri.getUriFromPath(file.path)));
  if (contents.payload.text !== '') { data.addRecord(textRecord(contents.payload.text)); }
  return tagged(data, originTag);
}

function prepareMessageDragLoad(chatId: number, messageId: number, type: string): PreparedMessageDrag | null {
  const source = pendingSource;
  if (source === null || !source.current() || source.chatId !== chatId || source.messageId !== messageId ||
    source.allowed === null || source.allowed.payload.type !== type) { return null; }
  source.claimed = true;
  pendingSource = null;
  const originTag = messageDragOriginTag(source.slot, chatId);
  const types = new Set<string>([type]);
  const withCaption = type !== 'general.plain-text' && source.allowed.payload.text !== '';
  if (withCaption) { types.add('general.plain-text'); }
  // Refresh at drag start, independent of the row's lifetime. API 20/21 reads
  // synchronously; API 22+ calls the delayed handler in preference to it.
  // Keep the current gesture's verified data, never the UI's displayed text.
  const revision = source.revision;
  let ready: DragContents | null = null;
  let checkedAt: number = 0;
  const preparing = readContents(source, type).then((contents: DragContents | null): void => {
    if (source.current() && source.revision === revision) {
      ready = contents;
      checkedAt = Date.now();
    }
  });
  const sync = (): udc.UnifiedData | null => ready !== null && source.current() &&
    source.revision === revision ? buildData(ready, originTag) : null;
  const dataLoadParams: udc.DataLoadParams = {
    dataLoadInfo: { types, recordCount: withCaption ? 2 : 1 },
    loadHandler: sync,
    delayedDataLoadHandler: async (): Promise<udc.UnifiedData | null> => {
      await preparing;
      if (!source.current()) { return null; }
      // Normal quick drops reuse the result already checked at drag start.
      // On a long drag (or a relevant TDLib update), check again at delivery.
      if (source.revision === revision && Date.now() - checkedAt <= 1000) { return sync(); }
      const contents = await readContents(source, type);
      if (contents === null) { ready = null; }
      return contents !== null && source.current() ? buildData(contents, originTag) : null;
    }
  };
  return { dataLoadParams, originTag };
}

export function endMessageDrag(): void {
  setMessageDragActive(false);
}

export function configureMessageDrag(event: DragEvent, chatId: number, messageId: number, type: string): DragItemInfo {
  const prepared = prepareMessageDragLoad(chatId, messageId, type);
  if (prepared === null) { event.setResult(DragResult.DRAG_CANCELED); return {}; }
  setMessageDragActive(true);
  event.setDataLoadParams(prepared.dataLoadParams);
  return { extraInfo: prepared.originTag };
}

export function startMessageTouchDrag(ui: UIContext, pointerId: number, chatId: number,
  messageId: number, type: string, nodeId: string, onEnd: () => void): boolean {
  if (nodeId === '') { return false; }
  const prepared = prepareMessageDragLoad(chatId, messageId, type);
  if (prepared === null) { return false; }
  try {
    const pixelMap: image.PixelMap = ui.getComponentSnapshot().getSync(nodeId);
    const item: DragItemInfo = { pixelMap, extraInfo: prepared.originTag };
    ui.getDragController().executeDrag(item, {
      pointerId, dataLoadParams: prepared.dataLoadParams,
      extraParams: JSON.stringify({ extraInfo: prepared.originTag })
    }).then((): void => { endMessageDrag(); onEnd(); }, (): void => { endMessageDrag(); onEnd(); });
    setMessageDragActive(true);
    return true;
  } catch (_) { return false; }
}
