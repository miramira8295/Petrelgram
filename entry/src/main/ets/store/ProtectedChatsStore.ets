import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { accountRegistry } from '../tdkit/AccountRegistry';
import { getChatStore } from '../tdkit/Globals';
import {
  ProtectedGroupRecord, ProtectedLoadState, addProtectedGroups, buildDefaultSavedMessagesRecord,
  copyProtectedGroupRecord, isAnySourceChatProtected, isChatIdProtected, otherProtectedSourceChatId,
  parseProtectedGroups, removeProtectedGroup, serializeProtectedGroups, updateProtectedGroupMeta
} from '../util/protectedChatsModel';
import { str } from '../util/strings';
import { logE, logI, logW } from '../util/log';

// 会话缓存「永不清除」例外名单的持久化与账号隔离存储。
//
// 关键安全不变量：
//   1. 按本机账号槽位独立存储（键 groups@<slotId>），切号不继承，换回恢复；
//   2. 读取失败或 JSON 损坏时进入 loadState='error'（fail-safe），暂停一切破坏性清理与删除，
//      但保留浏览、下载与保存到本地；
//   3. 增删例外必须先写入并 flush 成功后才更新内存与版本，写入失败绝不提前展示成功盾牌；
//   4. 每个账号槽位一次性默认将「我的收藏」纳入例外（saved_seeded@<slotId>），用户手动移出后绝不重复加回。

const STORE_NAME: string = 'petrel_protected_groups';

let prefs: preferences.Preferences | null = null;
let loadedSlot: string = '';
let loadState: ProtectedLoadState = 'loading';
let records: ProtectedGroupRecord[] = [];
let idSet: Set<number> = new Set<number>();
let savedSeeded: boolean = false;
let version: number = 0;
let loadingPromise: Promise<boolean> | null = null;
let seedingPromise: Promise<void> | null = null;
const listeners: Set<() => void> = new Set<() => void>();

function slotKey(slot: string): string {
  return `groups@${slot}`;
}

function savedSeedKey(slot: string): string {
  return `saved_seeded@${slot}`;
}

function resolveSelfId(): number {
  try {
    const id: number = getChatStore().selfUserId();
    if (Number.isFinite(id) && id > 0) {
      return Math.trunc(id);
    }
  } catch (_e) { /* ChatStore 可能尚未初始化 */ }
  const mirrored: number = AppStorage.get<number>('homeMeUserId') ?? 0;
  return Number.isFinite(mirrored) && mirrored > 0 ? Math.trunc(mirrored) : 0;
}

function activeSlot(): string {
  try {
    return accountRegistry.activeSlotId();
  } catch (_e) {
    return 'default';
  }
}

function rebuildIndex(): void {
  idSet = new Set<number>(records.map((r: ProtectedGroupRecord): number => r.chatId));
}

function notify(): void {
  version++;
  listeners.forEach((fn: () => void): void => {
    try {
      fn();
    } catch (e) {
      logE(`ProtectedChatsStore listener failed: ${e}`);
    }
  });
}

function loadFromPrefsSync(p: preferences.Preferences, slot: string): boolean {
  try {
    const raw: string = p.getSync(slotKey(slot), '') as string;
    const parsed: ProtectedGroupRecord[] | null = parseProtectedGroups(raw);
    if (parsed === null) {
      records = [];
      rebuildIndex();
      loadedSlot = slot;
      savedSeeded = false;
      loadState = 'error';
      logE(`[Protect] corrupted protected group list for slot=${slot}`);
      return false;
    }
    records = parsed;
    rebuildIndex();
    loadedSlot = slot;
    savedSeeded = (p.getSync(savedSeedKey(slot), false) as boolean) === true;
    loadState = 'ready';
    return true;
  } catch (e) {
    records = [];
    rebuildIndex();
    loadedSlot = slot;
    savedSeeded = false;
    loadState = 'error';
    logE(`[Protect] read failed for slot=${slot}: ${e}`);
    return false;
  }
}

// 一次性将「我的收藏」默认加入当前账号槽位的缓存例外；若已初始化过或已被用户移出，则跳过。
async function maybeSeedDefaultSavedMessages(p: preferences.Preferences, slot: string): Promise<void> {
  if (loadState !== 'ready' || savedSeeded || slot !== loadedSlot) {
    return;
  }
  if (seedingPromise !== null) {
    return seedingPromise;
  }
  const selfId: number = resolveSelfId();
  if (selfId <= 0) {
    return;
  }
  const task: Promise<void> = (async (): Promise<void> => {
    try {
      if (loadState !== 'ready' || savedSeeded || slot !== loadedSlot) {
        return;
      }
      const alreadyHas: boolean = idSet.has(selfId);
      let next: ProtectedGroupRecord[] = records;
      if (!alreadyHas) {
        const defaultRec: ProtectedGroupRecord | null =
          buildDefaultSavedMessagesRecord(selfId, str('cl_saved_messages'), Date.now());
        if (defaultRec === null) {
          return;
        }
        next = addProtectedGroups(records, [defaultRec]);
        p.putSync(slotKey(slot), serializeProtectedGroups(next));
      } else {
        const updated: ProtectedGroupRecord[] = updateProtectedGroupMeta(
          records, selfId, str('cl_saved_messages'), '', 0, false, false, true, true
        );
        if (updated !== records) {
          next = updated;
          p.putSync(slotKey(slot), serializeProtectedGroups(next));
        }
      }
      p.putSync(savedSeedKey(slot), true);
      await p.flush();
      if (slot !== loadedSlot || loadState !== 'ready') {
        return;
      }
      const changed: boolean = next !== records;
      records = next;
      rebuildIndex();
      savedSeeded = true;
      if (changed) {
        notify();
      }
      logI(`[Protect] seeded default Saved Messages for slot=${slot} chatId=${selfId} already=${alreadyHas}`);
    } catch (e) {
      logW(`[Protect] seed default Saved Messages failed: ${e}`);
    } finally {
      seedingPromise = null;
    }
  })();
  seedingPromise = task;
  return task;
}

function syncSlotIfNeeded(): void {
  if (prefs === null) {
    return;
  }
  const slot: string = activeSlot();
  if (slot === loadedSlot) {
    return;
  }
  loadFromPrefsSync(prefs, slot);
  notify();
  logI(`[Protect] switched slot=${slot} state=${loadState} count=${records.length}`);
}

export function ensureProtectedChats(context: common.Context, forceReload: boolean = false): Promise<boolean> {
  if (prefs !== null && !forceReload) {
    syncSlotIfNeeded();
    if (loadState === 'ready') {
      const currentPrefs: preferences.Preferences = prefs;
      const currentSlot: string = loadedSlot;
      if (!savedSeeded) {
        return maybeSeedDefaultSavedMessages(currentPrefs, currentSlot).then((): boolean => true);
      }
      return Promise.resolve(true);
    }
  }
  if (loadingPromise !== null && !forceReload) {
    return loadingPromise;
  }
  const targetSlot: string = activeSlot();
  if (loadState !== 'ready') {
    loadState = 'loading';
    notify();
  }
  const task: Promise<boolean> = preferences.getPreferences(context, STORE_NAME).then(
    async (p: preferences.Preferences): Promise<boolean> => {
      prefs = p;
      const slot: string = activeSlot();
      const ok: boolean = loadFromPrefsSync(p, slot);
      loadingPromise = null;
      if (ok && !savedSeeded) {
        await maybeSeedDefaultSavedMessages(p, slot);
      }
      notify();
      logI(`[Protect] loaded slot=${slot} ok=${ok} count=${records.length}`);
      return ok;
    }
  ).catch((e: Object): boolean => {
    loadingPromise = null;
    loadedSlot = targetSlot;
    records = [];
    rebuildIndex();
    loadState = 'error';
    notify();
    logE(`[Protect] getPreferences failed: ${JSON.stringify(e)}`);
    return false;
  });
  loadingPromise = task;
  return task;
}

export function protectedChatsState(): ProtectedLoadState {
  syncSlotIfNeeded();
  return loadState;
}

export function protectedChatsVersion(): number {
  syncSlotIfNeeded();
  return version;
}

export function canDestructiveCacheActionProceed(): boolean {
  syncSlotIfNeeded();
  return loadState === 'ready';
}

export function protectedGroups(): ProtectedGroupRecord[] {
  syncSlotIfNeeded();
  if (loadState !== 'ready') {
    return [];
  }
  return records.map(copyProtectedGroupRecord);
}

export function protectedGroupById(chatId: number): ProtectedGroupRecord | undefined {
  syncSlotIfNeeded();
  if (loadState !== 'ready' || chatId === 0) {
    return undefined;
  }
  const hit = records.find((r: ProtectedGroupRecord): boolean => r.chatId === chatId);
  return hit !== undefined ? copyProtectedGroupRecord(hit) : undefined;
}

export function protectedChatIds(): number[] {
  syncSlotIfNeeded();
  if (loadState !== 'ready') {
    return [];
  }
  return records.map((r: ProtectedGroupRecord): number => r.chatId);
}

export function protectedChatIdSet(): Set<number> {
  syncSlotIfNeeded();
  if (loadState !== 'ready') {
    return new Set<number>();
  }
  return new Set<number>(idSet);
}

export function isGroupProtected(chatId: number): boolean {
  syncSlotIfNeeded();
  return loadState === 'ready' && isChatIdProtected(idSet, chatId);
}

export function isCacheFileProtected(primaryChatId: number, sourceChatIds?: number[]): boolean {
  syncSlotIfNeeded();
  if (loadState !== 'ready') {
    // 读取未就绪或读取失败时，宁可保守拦下破坏性删除也绝不放行。
    return true;
  }
  return isAnySourceChatProtected(idSet, primaryChatId, sourceChatIds);
}

export function otherProtectedSourceForFile(primaryChatId: number, sourceChatIds?: number[]): number {
  syncSlotIfNeeded();
  if (loadState !== 'ready') {
    return 0;
  }
  return otherProtectedSourceChatId(idSet, primaryChatId, sourceChatIds);
}

// 写入持久化必须先 flush 成功再更新内存，写入失败返回 false，UI 保留用户选择供重试。
export async function addProtectedGroupsPersistent(
  context: common.Context, incoming: ProtectedGroupRecord[]
): Promise<boolean> {
  if (incoming.length === 0) {
    return true;
  }
  const loaded: boolean = await ensureProtectedChats(context);
  if (!loaded || prefs === null || loadState !== 'ready') {
    return false;
  }
  const slot: string = activeSlot();
  if (slot !== loadedSlot) {
    syncSlotIfNeeded();
    if (loadState !== 'ready') { return false; }
  }
  const next: ProtectedGroupRecord[] = addProtectedGroups(records, incoming);
  try {
    prefs.putSync(slotKey(slot), serializeProtectedGroups(next));
    await prefs.flush();
  } catch (e) {
    logE(`[Protect] addProtectedGroups flush failed: ${e}`);
    return false;
  }
  records = next;
  rebuildIndex();
  notify();
  logI(`[Protect] added ${incoming.length} group(s), total=${records.length}`);
  return true;
}

export async function removeProtectedGroupPersistent(
  context: common.Context, chatId: number
): Promise<boolean> {
  if (chatId === 0) {
    return false;
  }
  const loaded: boolean = await ensureProtectedChats(context);
  if (!loaded || prefs === null || loadState !== 'ready') {
    return false;
  }
  const slot: string = activeSlot();
  if (slot !== loadedSlot) {
    syncSlotIfNeeded();
    if (loadState !== 'ready') { return false; }
  }
  const next: ProtectedGroupRecord[] = removeProtectedGroup(records, chatId);
  const removedIsSaved: boolean = chatId === resolveSelfId() ||
    records.some((r: ProtectedGroupRecord): boolean => r.chatId === chatId && r.isSavedMessages === true);
  try {
    prefs.putSync(slotKey(slot), serializeProtectedGroups(next));
    if (removedIsSaved) {
      prefs.putSync(savedSeedKey(slot), true);
    }
    await prefs.flush();
  } catch (e) {
    logE(`[Protect] removeProtectedGroup flush failed: ${e}`);
    return false;
  }
  records = next;
  if (removedIsSaved) {
    savedSeeded = true;
  }
  rebuildIndex();
  notify();
  logI(`[Protect] removed chat=${chatId}, total=${records.length}`);
  return true;
}

// 会话改名、成员数变更或归档时静默同步展示字段，绝不解除按 ID 绑定的保护规则。
export function syncProtectedGroupMetadata(
  chatId: number, title: string, avatarPath: string, memberCount: number, isArchived: boolean,
  isChannel?: boolean, isPrivate?: boolean, isSavedMessages?: boolean
): void {
  syncSlotIfNeeded();
  if (loadState !== 'ready' || !idSet.has(chatId) || prefs === null) {
    return;
  }
  const next: ProtectedGroupRecord[] = updateProtectedGroupMeta(
    records, chatId, title, avatarPath, memberCount, isArchived, isChannel, isPrivate, isSavedMessages
  );
  if (next === records) {
    return;
  }
  records = next;
  try {
    prefs.putSync(slotKey(loadedSlot), serializeProtectedGroups(records));
    prefs.flush().catch((e: Object): void => {
      logW(`[Protect] metadata flush failed: ${JSON.stringify(e)}`);
    });
  } catch (_e) { /* 非关键展示字段同步失败不影响保护规则 */ }
  notify();
}

export function subscribeProtectedChats(listener: () => void): () => void {
  listeners.add(listener);
  return (): void => {
    listeners.delete(listener);
  };
}
