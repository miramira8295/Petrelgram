import { TdClient } from '../tdkit/TdClient';
import { TdError, TdObject, TdRequest } from '../tdkit/TdTypes';
import { common } from '@kit.AbilityKit';
import { getTdClient } from '../tdkit/Globals';
import { buildAddToDownloadsRequest, setDownloadPaused } from '../store/DownloadApi';
import { manualDownloadNotifications } from '../services/ManualDownloadNotifications';
import { documentFileId, documentFilePath } from './drawnDocumentMedia';
import { publishProgress } from './mediaProgressChannel';

export interface DocumentFileState { path: string; progress: number; failed: boolean; active?: boolean; refreshOnWatch?: boolean; }
export interface DocumentDownloadSource { context: common.UIAbilityContext; chatId: number; messageId: number; name: string; }
type DocumentFileListener = (state: DocumentFileState) => void;
interface PendingDocumentThumb {
  id: number;
  priority: number;
  serial: number;
  order: number;
  target: TdClient;
  generation: number;
}
const USER_DIRECT_PRIORITY: number = 24;
const DEFAULT_THUMB_CONCURRENCY: number = 4;
const THUMB_LEASE_MS: number = 15000;
const states: Map<number, DocumentFileState> = new Map<number, DocumentFileState>();
const recent: Map<number, DocumentFileState> = new Map<number, DocumentFileState>();
const listeners: Map<number, Set<DocumentFileListener>> = new Map<number, Set<DocumentFileListener>>();
const requested: Map<number, number> = new Map<number, number>();
const requests: Map<number, number> = new Map<number, number>();
let thumbQueue: PendingDocumentThumb[] = [];
const activeThumbs: Map<number, number> = new Map<number, number>();
const autoThumbFiles: Set<number> = new Set<number>();
let thumbOrder: number = 0;
let thumbConcurrencyProvider: (() => number) | null = null;
let clientProvider: (() => TdClient) | null = null;
let requestSerial: number = 0;
let clientEpoch: number = 0;
let client: TdClient | null = null;
let offUpdates: (() => void) | null = null;

export function setDocumentThumbConcurrencyProvider(provider: (() => number) | null): void {
  thumbConcurrencyProvider = provider;
}

export function resumeDocumentThumbs(): void {
  if (client !== null) {
    pumpDocumentThumbs(client, clientEpoch);
  }
}

export function setDocumentClientProvider(provider: (() => TdClient) | null): void {
  clientProvider = provider;
}

function maxThumbConcurrency(): number {
  const raw: number = thumbConcurrencyProvider !== null ? thumbConcurrencyProvider() : DEFAULT_THUMB_CONCURRENCY;
  return raw >= 0 ? raw : DEFAULT_THUMB_CONCURRENCY;
}

function removeQueuedThumb(id: number): void {
  for (let i: number = thumbQueue.length - 1; i >= 0; i--) {
    if (thumbQueue[i].id === id) {
      thumbQueue.splice(i, 1);
    }
  }
}

function startLeaseTimer(cb: () => void, ms: number): number {
  return typeof setTimeout === 'function' ? setTimeout(cb, ms) : 0;
}

function clearLeaseTimer(timerId: number): void {
  if (timerId >= 0 && typeof clearTimeout === 'function') {
    clearTimeout(timerId);
  }
}

function releaseActiveThumbSlot(id: number, target: TdClient): void {
  const prevTimer: number | undefined = activeThumbs.get(id);
  if (prevTimer !== undefined) {
    clearLeaseTimer(prevTimer);
    activeThumbs.delete(id);
    autoThumbFiles.delete(id);
    pumpDocumentThumbs(target, clientEpoch);
  }
}

function settleDocumentThumb(id: number, target: TdClient, generation: number, expectedTimer?: number): void {
  const timerId: number | undefined = activeThumbs.get(id);
  if (timerId === undefined || (expectedTimer !== undefined && timerId !== expectedTimer)) {
    return;
  }
  clearLeaseTimer(timerId);
  activeThumbs.delete(id);
  autoThumbFiles.delete(id);
  if (client === target && generation === clientEpoch) {
    pumpDocumentThumbs(target, generation);
  }
}

function dispatchDocumentRequest(target: TdClient, generation: number, id: number, priority: number, serial: number,
  request: TdRequest, attempt: number, trackThumbSlot: boolean): void {
  let leaseTimer: number = -1;
  if (trackThumbSlot) {
    leaseTimer = startLeaseTimer((): void => {
      settleDocumentThumb(id, target, generation, leaseTimer);
    }, THUMB_LEASE_MS);
    activeThumbs.set(id, leaseTimer);
  }
  target.send(request).then((result: TdObject): void => {
    if (attempt > 0) { manualDownloadNotifications.accepted(target, id, attempt, result); }
    if (client === target && requests.get(id) === serial) {
      const next = stateFrom(result), current = states.get(id) ?? recent.get(id);
      if (next.path === '' && current?.active === true) { next.active = true; }
      if (next.path === '' && current !== undefined && current.progress > next.progress) { next.progress = current.progress; }
      if (next.path !== '' || current?.path === '') { publish(id, next); }
      if (!listeners.has(id)) { requests.delete(id); requested.delete(id); }
    }
    if (trackThumbSlot) {
      const local = result['local'] as TdObject | undefined;
      const done: boolean = local !== undefined && local['is_downloading_completed'] === true;
      const inactive: boolean = local !== undefined && local['is_downloading_active'] === false;
      if (local === undefined || done || inactive) {
        settleDocumentThumb(id, target, generation, leaseTimer);
      }
    }
  }).catch((): void => {
    if (attempt > 0) { manualDownloadNotifications.failed(target, id, attempt); }
    const current = states.get(id) ?? recent.get(id);
    if (client === target && requests.get(id) === serial && current?.path === '') { publish(id, { path: '', progress: current.progress, failed: true }); }
    if (requests.get(id) === serial) { requests.delete(id); }
    if (trackThumbSlot) {
      settleDocumentThumb(id, target, generation, leaseTimer);
    }
  });
}

function pumpDocumentThumbs(target: TdClient, generation: number): void {
  if (client !== target || generation !== clientEpoch || thumbQueue.length === 0) {
    return;
  }
  thumbQueue.sort((a: PendingDocumentThumb, b: PendingDocumentThumb): number => {
    if (a.priority !== b.priority) { return b.priority - a.priority; }
    return b.order - a.order;
  });
  const limit: number = maxThumbConcurrency();
  while (activeThumbs.size < limit && thumbQueue.length > 0) {
    const next: PendingDocumentThumb = thumbQueue.shift() as PendingDocumentThumb;
    if (client !== next.target || next.generation !== clientEpoch || requests.get(next.id) !== next.serial) {
      continue;
    }
    const req: TdRequest = { '@type': 'downloadFile' };
    req['file_id'] = next.id;
    req['priority'] = next.priority;
    req['synchronous'] = false;
    dispatchDocumentRequest(next.target, next.generation, next.id, next.priority, next.serial, req, 0, true);
  }
}

function currentClient(): TdClient {
  const next = clientProvider !== null ? clientProvider() : getTdClient();
  if (client !== next) {
    offUpdates?.(); offUpdates = null; client = next; clientEpoch++;
    states.clear(); recent.clear(); listeners.clear(); requested.clear(); requests.clear();
    thumbQueue = [];
    activeThumbs.forEach((timerId: number): void => clearLeaseTimer(timerId));
    activeThumbs.clear();
    autoThumbFiles.clear();
    thumbOrder = 0;
  }
  return next;
}
function stateFrom(file: TdObject): DocumentFileState {
  const local = file['local'] as TdObject | undefined;
  const path = documentFilePath(file);
  const size = ((file['size'] as number | undefined) ?? 0) || ((file['expected_size'] as number | undefined) ?? 0);
  const loaded = (local?.['downloaded_size'] as number | undefined) ?? 0;
  return { path, progress: path !== '' ? 100 : size > 0 ? Math.min(99, Math.floor(100 * loaded / size)) : 0, failed: false, active: local?.['is_downloading_active'] === true };
}
function remember(id: number, state: DocumentFileState): void {
  recent.delete(id); recent.set(id, state);
  if (recent.size > 256) { recent.delete(recent.keys().next().value as number); }
}
function publish(id: number, next: DocumentFileState): void {
  const old = states.get(id) ?? recent.get(id);
  if (listeners.has(id)) { states.set(id, next); } else { remember(id, next); }
  publishProgress(id, next.progress);
  // Progress rings listen directly; byte updates do not rebuild media/rows.
  if (old?.path !== next.path || old?.failed !== next.failed || (old?.active === true) !== (next.active === true)) {
    listeners.get(id)?.forEach((listener: DocumentFileListener): void => listener(next));
  }
  if (next.path !== '' || next.failed) { requested.delete(id); }

}
export function documentFileState(file: TdObject): DocumentFileState {
  currentClient();
  const id = documentFileId(file);
  const old = states.get(id) ?? recent.get(id);
  if (old !== undefined) { return old; }
  const initial = stateFrom(file); publish(id, initial); return initial;
}
export function watchDocumentFile(file: TdObject, listener: DocumentFileListener, includeActivity: boolean = false,
  followManager: boolean = false): () => void {
  const target = currentClient(), id = documentFileId(file);
  const generation = clientEpoch;
  const initial = documentFileState(file);
  let set = listeners.get(id);
  if (set === undefined) { set = new Set<DocumentFileListener>(); listeners.set(id, set); }
  let previous = initial;
  const deliver: DocumentFileListener = (next: DocumentFileState): void => {
    const changed = previous.path !== next.path || previous.failed !== next.failed ||
      (includeActivity && (previous.active === true) !== (next.active === true));
    previous = next;
    if (changed) { listener(next); }
  };
  set.add(deliver); states.set(id, initial); recent.delete(id);
  if (offUpdates === null) {
    offUpdates = target.onUpdate('updateFile', (update: TdObject): void => {
      if (client !== target || generation !== clientEpoch) { return; }
      const changed = update['file'] as TdObject | undefined;
      if (changed !== undefined) {
        const changedId: number = documentFileId(changed);
        const nextState: DocumentFileState = stateFrom(changed);
        if (listeners.has(changedId)) { publish(changedId, nextState); }
        if (nextState.path !== '' || !nextState.active) {
          settleDocumentThumb(changedId, target, generation);
        }
      }
    });
  }
  if (initial.refreshOnWatch) {
    initial.refreshOnWatch = false;
    const request: TdRequest = { '@type': 'getFile' };
    request['file_id'] = id;
    target.send(request).then((latest: TdObject): void => {
      if (generation === clientEpoch && states.get(id) === initial) { publish(id, stateFrom(latest)); }
    }).catch((): void => {});
  }
  return (): void => {
    if (client !== target || generation !== clientEpoch) { return; }
    set?.delete(deliver);
    if (set?.size === 0) {
      listeners.delete(id); requested.delete(id); requests.delete(id);
      removeQueuedThumb(id);
      const activeTimer: number | undefined = activeThumbs.get(id);
      if (activeTimer !== undefined && autoThumbFiles.has(id) && !followManager) {
        clearLeaseTimer(activeTimer);
        activeThumbs.delete(id);
        autoThumbFiles.delete(id);
        const cancelReq: TdRequest = { '@type': 'cancelDownloadFile' };
        cancelReq['file_id'] = id; cancelReq['only_if_pending'] = false;
        target.send(cancelReq).catch((): void => {});
        pumpDocumentThumbs(target, generation);
      } else if (activeTimer === undefined) {
        autoThumbFiles.delete(id);
      }
      const state = states.get(id); states.delete(id);
      if (state !== undefined) {
        // The manager keeps downloading offscreen after the last receiver is removed.
        state.refreshOnWatch = followManager && state.path === '' && manualDownloadNotifications.paused(target, id) !== undefined;
        remember(id, state);
      }
    }
    if (listeners.size === 0) { offUpdates?.(); offUpdates = null; }
  };
}
export function requestDocumentFile(file: TdObject, priority: number, retry: boolean = false,
  source?: DocumentDownloadSource): void {
  const target = currentClient(), id = documentFileId(file), state = documentFileState(file);
  if (id <= 0 || state.path !== '' || (!retry && (state.failed || (requested.get(id) ?? 0) >= priority))) { return; }
  const serial = ++requestSerial; requests.set(id, serial);
  requested.set(id, priority);
  publish(id, { path: '', progress: state.progress, failed: false, active: true });
  let attempt: number = 0;
  let request: TdRequest;
  if (source !== undefined && source.chatId !== 0 && source.messageId > 0) {
    removeQueuedThumb(id);
    releaseActiveThumbSlot(id, target);
    autoThumbFiles.delete(id);
    request = buildAddToDownloadsRequest(id, source.chatId, source.messageId, priority);
    const local = file['local'] as TdObject | undefined;
    const size = (file['size'] as number) || (file['expected_size'] as number) || 0;
    const downloaded = (local?.['downloaded_size'] as number | undefined) ?? 0;
    attempt = manualDownloadNotifications.start(source.context, target, id, source.name, size, downloaded);
    dispatchDocumentRequest(target, clientEpoch, id, priority, serial, request, attempt, false);
  } else if (priority >= USER_DIRECT_PRIORITY) {
    removeQueuedThumb(id);
    releaseActiveThumbSlot(id, target);
    autoThumbFiles.delete(id);
    request = { '@type': 'downloadFile' };
    request['file_id'] = id; request['priority'] = priority; request['synchronous'] = false;
    dispatchDocumentRequest(target, clientEpoch, id, priority, serial, request, 0, false);
  } else {
    autoThumbFiles.add(id);
    if (activeThumbs.has(id)) {
      removeQueuedThumb(id);
      request = { '@type': 'downloadFile' };
      request['file_id'] = id; request['priority'] = priority; request['synchronous'] = false;
      dispatchDocumentRequest(target, clientEpoch, id, priority, serial, request, 0, true);
      return;
    }
    let updated: boolean = false;
    for (const queued of thumbQueue) {
      if (queued.id === id) {
        queued.priority = priority; queued.serial = serial; queued.order = ++thumbOrder;
        queued.target = target; queued.generation = clientEpoch;
        updated = true;
        break;
      }
    }
    if (!updated) {
      thumbQueue.push({ id, priority, serial, order: ++thumbOrder, target, generation: clientEpoch });
    }
    pumpDocumentThumbs(target, clientEpoch);
  }
}

// Explicit user cancellation. Invalidate the outstanding request before asking
// TDLib to stop, so an older completion cannot resurrect the open intent.
export function cancelDocumentFile(file: TdObject, fromChat: boolean = false): void {
  const target = currentClient(), id = documentFileId(file);
  const state = documentFileState(file);
  if (id <= 0 || state.path !== '') { return; }
  const serial = ++requestSerial; requests.set(id, serial); requested.delete(id);
  removeQueuedThumb(id);
  releaseActiveThumbSlot(id, target);
  const request: TdRequest = { '@type': 'cancelDownloadFile' };
  request['file_id'] = id; request['only_if_pending'] = false;
  // A manager download may still be active after restarting the app. A raw
  // cancel alone cannot pause it. Older direct downloads have no manager entry.
  const stop = fromChat ? setDownloadPaused(target, id, true).catch((error: TdError): Promise<void> | void => {
    if (error.code !== 400) { throw error; }
    if (client === target && requests.get(id) === serial) { return target.send(request).then((): void => {}); }
  }) : target.send(request).then((): void => {});
  stop.then((): void => {
    if (client !== target || requests.get(id) !== serial) { return; }
    const current = states.get(id) ?? recent.get(id);
    if (current !== undefined && current.path === '') { publish(id, { path: '', progress: current.progress, failed: false, active: false }); }
    requests.delete(id);
  }).catch((): void => {
    if (client !== target || requests.get(id) !== serial) { return; }
    const current = states.get(id) ?? recent.get(id);
    if (current !== undefined && current.path === '') { publish(id, { path: '', progress: current.progress, failed: true, active: false }); }
    requests.delete(id);
  });
}
