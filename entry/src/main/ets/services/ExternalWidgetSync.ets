import { fileIo as fs } from '@kit.CoreFileKit';
import { formBindingData, formProvider } from '@kit.FormKit';
import {
  EXTERNAL_WIDGET_FORMS_FILE, EXTERNAL_WIDGET_SNAPSHOT_FILE, ExternalWidgetChatItem,
  ExternalWidgetSnapshot, buildExternalCardFormData, emptyExternalWidgetSnapshot,
  parseExternalWidgetSnapshot, serializeExternalWidgetSnapshot
} from '../util/externalWidgetSnapshot';
import { logW } from '../util/log';

const WIDGET_SYNC_DEBOUNCE_MS: number = 2000;

let syncFilesDir: string = '';
let syncTimer: number = -1;
let pendingSnapshot: ExternalWidgetSnapshot | null = null;
let lastWrittenJson: string = '';

function readTextSafe(path: string): string {
  try {
    if (!fs.accessSync(path)) {
      return '';
    }
    return fs.readTextSync(path);
  } catch (_e) {
    return '';
  }
}

function writeTextSafe(path: string, content: string): void {
  let file: fs.File | null = null;
  try {
    file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY);
    fs.writeSync(file.fd, content);
  } catch (e) {
    logW(`ExternalWidgetSync write failed: ${(e as Error).message}`);
  } finally {
    if (file !== null) {
      try {
        fs.closeSync(file);
      } catch (_closeErr) {
      }
    }
  }
}

export function readWidgetSnapshotFromDir(filesDir: string): ExternalWidgetSnapshot {
  if (filesDir === '') {
    return emptyExternalWidgetSnapshot();
  }
  const raw: string = readTextSafe(`${filesDir}/${EXTERNAL_WIDGET_SNAPSHOT_FILE}`);
  return parseExternalWidgetSnapshot(raw);
}

export function readTrackedFormIds(filesDir: string): string[] {
  if (filesDir === '') {
    return [];
  }
  const raw: string = readTextSafe(`${filesDir}/${EXTERNAL_WIDGET_FORMS_FILE}`);
  if (raw.trim() === '') {
    return [];
  }
  try {
    const parsed: Object = JSON.parse(raw) as Object;
    if (!Array.isArray(parsed)) {
      return [];
    }
    const list: Object[] = parsed as Object[];
    const ids: string[] = [];
    for (let i: number = 0; i < list.length; i++) {
      if (typeof list[i] === 'string' && (list[i] as string).length > 0) {
        ids.push(list[i] as string);
      }
    }
    return ids;
  } catch (_e) {
    return [];
  }
}

export function trackWidgetFormId(filesDir: string, formId: string): void {
  if (filesDir === '' || formId === '') {
    return;
  }
  const ids: string[] = readTrackedFormIds(filesDir);
  if (ids.indexOf(formId) >= 0) {
    return;
  }
  ids.push(formId);
  writeTextSafe(`${filesDir}/${EXTERNAL_WIDGET_FORMS_FILE}`, JSON.stringify(ids));
}

export function untrackWidgetFormId(filesDir: string, formId: string): void {
  if (filesDir === '' || formId === '') {
    return;
  }
  const ids: string[] = readTrackedFormIds(filesDir).filter((id: string): boolean => id !== formId);
  writeTextSafe(`${filesDir}/${EXTERNAL_WIDGET_FORMS_FILE}`, JSON.stringify(ids));
}

export function initExternalWidgetSync(filesDir: string): void {
  syncFilesDir = filesDir;
}

function flushWidgetSnapshot(): void {
  if (syncFilesDir === '' || pendingSnapshot === null) {
    return;
  }
  const snapshot: ExternalWidgetSnapshot = pendingSnapshot;
  pendingSnapshot = null;
  const serialized: string = serializeExternalWidgetSnapshot(snapshot);
  if (serialized === lastWrittenJson) {
    return;
  }
  lastWrittenJson = serialized;
  writeTextSafe(`${syncFilesDir}/${EXTERNAL_WIDGET_SNAPSHOT_FILE}`, serialized);
  const formIds: string[] = readTrackedFormIds(syncFilesDir);
  if (formIds.length === 0) {
    return;
  }
  const binding: formBindingData.FormBindingData =
    formBindingData.createFormBindingData(buildExternalCardFormData(snapshot));
  for (let i: number = 0; i < formIds.length; i++) {
    const id: string = formIds[i];
    formProvider.updateForm(id, binding).catch((_err: Error): void => {
      // 卡片若已从外屏/桌面移除，静默忽略并在 onRemoveForm 清理。
    });
  }
}

// 主进程未读数或顶部未读会话变更时节流同步外屏/桌面卡片快照（2s 合并一次 IO）。
export function publishExternalWidgetUnread(
  unreadTotal: number,
  chats: ExternalWidgetChatItem[]
): void {
  if (syncFilesDir === '') {
    return;
  }
  pendingSnapshot = {
    unreadTotal,
    chats,
    updatedAtMs: Date.now()
  };
  if (syncTimer !== -1) {
    return;
  }
  syncTimer = setTimeout((): void => {
    syncTimer = -1;
    flushWidgetSnapshot();
  }, WIDGET_SYNC_DEBOUNCE_MS);
}
