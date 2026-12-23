import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { accountRegistry } from '../tdkit/AccountRegistry';
import {
  ProtectedGroupRecord, ProtectedLoadState, addProtectedGroups, copyProtectedGroupRecord,
  isAnySourceChatProtected, isChatIdProtected, otherProtectedSourceChatId, parseProtectedGroups,
  removeProtectedGroup, serializeProtectedGroups, updateProtectedGroupMeta
} from '../util/protectedChatsModel';
import { logE, logI, logW } from '../util/log';

// 群缓存「永不清除」例外名单的持久化与账号隔离存储。
//
// 关键安全不变量：
//   1. 按本机账号槽位独立存储（键 groups@<slotId>），切号不继承，换回恢复；
//   2. 读取失败或 JSON 损坏时进入 loadState='error'（fail-safe），暂停一切破坏性清理与删除，
//      但保留浏览、下载与保存到本地；
//   3. 增删例外群必须先写入并 flush 成功后才更新内存与版本，写入失败绝不提前展示成功盾牌。

const STORE_NAME: string = 'petrel_protected_groups';

let prefs: preferences.Preferences | null = null;
let loadedSlot: string = '';
let loadState: ProtectedLoadState = 'loading';
let records: ProtectedGroupRecord[] = [];
let idSet: Set<number> = new Set<number>();
let version: number = 0;
let loadingPromise: Promise<boolean> | null = null;
const listeners: Set<() => void> = new Set<() => void>();

function slotKey(slot: string): string {
  return `groups@${slot}`;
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
      loadState = 'error';
      logE(`[Protect] corrupted protected group list for slot=${slot}`);
      return false;
    }
    records = parsed;
    rebuildIndex();
    loadedSlot = slot;
    loadState = 'ready';
    return true;
  } catch (e) {
    records = [];
    rebuildIndex();
    loadedSlot = slot;
    loadState = 'error';
    logE(`[Protect] read failed for slot=${slot}: ${e}`);
    return false;
  }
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
    (p: preferences.Preferences): boolean => {
      prefs = p;
      const slot: string = activeSlot();
      const ok: boolean = loadFromPrefsSync(p, slot);
      loadingPromise = null;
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
  try {
    prefs.putSync(slotKey(slot), serializeProtectedGroups(next));
    await prefs.flush();
  } catch (e) {
    logE(`[Protect] removeProtectedGroup flush failed: ${e}`);
    return false;
  }
  records = next;
  rebuildIndex();
  notify();
  logI(`[Protect] removed group=${chatId}, total=${records.length}`);
  return true;
}

// 群改名、成员数变更或归档时静默同步展示字段，绝不解除按 ID 绑定的保护规则。
export function syncProtectedGroupMetadata(
  chatId: number, title: string, avatarPath: string, memberCount: number, isArchived: boolean
): void {
  syncSlotIfNeeded();
  if (loadState !== 'ready' || !idSet.has(chatId) || prefs === null) {
    return;
  }
  const next: ProtectedGroupRecord[] = updateProtectedGroupMeta(
    records, chatId, title, avatarPath, memberCount, isArchived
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
