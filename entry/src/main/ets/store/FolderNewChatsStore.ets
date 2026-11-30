import { TdClient } from '../tdkit/TdClient';
import { TdError, TdObject } from '../tdkit/TdTypes';
import { FolderInfo } from './FolderStore';
import { getFolderNewChats, processFolderNewChats } from './FolderApi';
import {
  DEFAULT_FOLDER_NEW_CHATS_PERIOD_SEC,
  dedupeNewChatIds,
  isSubscribedShareableFolder,
  normalizeFolderNewChatsPeriodMs,
  parseFolderNewChatsPeriodOption,
  shouldCheckFolderNewChats
} from '../util/folderNewChats';
import { logI, logW } from '../util/log';

export const FOLDER_NEW_CHATS_EPOCH: string = 'folderNewChatsEpoch';

class FolderNewChatsStore {
  private periodMs: number = DEFAULT_FOLDER_NEW_CHATS_PERIOD_SEC * 1000;
  private lastCheckedAt: Map<number, number> = new Map<number, number>();
  private pendingIds: Map<number, number[]> = new Map<number, number[]>();
  private inFlight: Set<number> = new Set<number>();
  private version: number = 0;
  private unsubOption: (() => void) | null = null;
  private generation: number = 0;

  constructor() {
    AppStorage.setOrCreate(FOLDER_NEW_CHATS_EPOCH, 0);
  }

  private bump(): void {
    this.version++;
    AppStorage.setOrCreate(FOLDER_NEW_CHATS_EPOCH, this.version);
  }

  attach(client: TdClient): void {
    this.detach();
    this.unsubOption = client.onUpdate('updateOption', (update: TdObject): void => {
      const sec: number | null = parseFolderNewChatsPeriodOption(update);
      if (sec !== null) {
        this.periodMs = normalizeFolderNewChatsPeriodMs(sec);
      }
    });
  }

  private detach(): void {
    if (this.unsubOption !== null) {
      this.unsubOption();
      this.unsubOption = null;
    }
  }

  reset(): void {
    this.detach();
    this.generation++;
    this.periodMs = DEFAULT_FOLDER_NEW_CHATS_PERIOD_SEC * 1000;
    this.lastCheckedAt.clear();
    this.pendingIds.clear();
    this.inFlight.clear();
    this.bump();
  }

  pendingChatIds(folderId: number): number[] {
    const ids: number[] | undefined = this.pendingIds.get(folderId);
    return ids !== undefined ? ids.slice() : [];
  }

  pendingCount(folderId: number): number {
    return this.pendingIds.get(folderId)?.length ?? 0;
  }

  pruneToFolders(folders: FolderInfo[]): void {
    const valid: Set<number> = new Set<number>();
    for (const f of folders) {
      if (isSubscribedShareableFolder(f.isShareable, f.hasMyInviteLinks)) {
        valid.add(f.id);
      }
    }
    let changed: boolean = false;
    const keys: number[] = Array.from(this.pendingIds.keys());
    for (const id of keys) {
      if (!valid.has(id)) {
        this.pendingIds.delete(id);
        this.lastCheckedAt.delete(id);
        changed = true;
      }
    }
    if (changed) {
      this.bump();
    }
  }

  checkIfNeeded(folder: FolderInfo | undefined, force: boolean = false): void {
    if (folder === undefined || folder.id <= 0) {
      return;
    }
    const now: number = Date.now();
    const last: number = this.lastCheckedAt.get(folder.id) ?? 0;
    if (!shouldCheckFolderNewChats(
      folder.isShareable,
      folder.hasMyInviteLinks,
      last,
      now,
      this.periodMs,
      this.inFlight.has(folder.id),
      force
    )) {
      return;
    }
    const fid: number = folder.id;
    const gen: number = this.generation;
    this.inFlight.add(fid);
    this.lastCheckedAt.set(fid, now);
    getFolderNewChats(fid).then((ids: number[]): void => {
      this.inFlight.delete(fid);
      if (gen !== this.generation) {
        return;
      }
      const cleaned: number[] = dedupeNewChatIds(ids);
      logI(`FolderNewChatsStore.check(${fid}) -> ${cleaned.length} new chat(s)`);
      const prev: number[] = this.pendingIds.get(fid) ?? [];
      const same: boolean = prev.length === cleaned.length &&
        prev.every((v: number, i: number): boolean => v === cleaned[i]);
      if (cleaned.length > 0) {
        this.pendingIds.set(fid, cleaned);
      } else {
        this.pendingIds.delete(fid);
      }
      if (!same) {
        this.bump();
      }
    }).catch((err: TdError): void => {
      this.inFlight.delete(fid);
      logW(`FolderNewChatsStore.check(${fid}) failed: ${err.message}`);
    });
  }

  async processSelected(folderId: number, selectedChatIds: number[]): Promise<void> {
    const cleaned: number[] = dedupeNewChatIds(selectedChatIds);
    await processFolderNewChats(folderId, cleaned);
    this.pendingIds.delete(folderId);
    this.lastCheckedAt.set(folderId, Date.now());
    this.bump();
  }

  async dismiss(folderId: number): Promise<void> {
    await this.processSelected(folderId, []);
  }
}

const instance: FolderNewChatsStore = new FolderNewChatsStore();

export function getFolderNewChatsStore(): FolderNewChatsStore {
  return instance;
}

export function resetFolderNewChats(): void {
  instance.reset();
}
