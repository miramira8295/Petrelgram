import { TdClient } from '../tdkit/TdClient';
import { TdObject, TdRequest } from '../tdkit/TdTypes';
import { GroupPermissions, permissionValue } from '../util/chatPermissions';
import { firstDeniedPermission, SEND_PERMISSION_KEYS } from '../util/sendPermissions';
import { readSendPermissions, SendPermissionPort } from '../store/SendPermissionApi';

// One picker session: bounded local TDLib reads, no polling, never show unchecked targets.
export class TargetSendFilter {
  private candidates: Set<number> = new Set();
  private permissions: Map<number, GroupPermissions | null> = new Map();
  private failedChats: Set<number> = new Set();
  private pending: Set<number> = new Set();
  private groupRefs: Map<number, string> = new Map();
  private refToChats: Map<string, Set<number>> = new Map();
  private chatGenerations: Map<number, number> = new Map();
  private keys: string[] | null = null;
  private sourceFailed: boolean = false;
  private generation: number = 0;
  private running: number = 0;
  private disposed: boolean = false;
  private off: (() => void)[] = [];
  private notifyDelayMs: number = 0;
  private notifyTimer: number = -1;
  private notifyPending: boolean = false;
  private hadAllowed: boolean = false;
  private priorityOrder: number[] = [];
  private prioritySet: Set<number> = new Set<number>();

  constructor(privatePort: SendPermissionPort, privateLoad: () => Promise<string[]>,
    privateChanged: () => void, privateActive: () => boolean, notifyDelayMs: number = 0) {
    this.port = privatePort; this.load = privateLoad; this.changed = privateChanged;
    this.active = privateActive; this.notifyDelayMs = notifyDelayMs;
  }
  private port: SendPermissionPort;
  private load: () => Promise<string[]>;
  private changed: () => void;
  private active: () => boolean;

  bind(client: TdClient): void {
    this.off = ['updateChatPermissions', 'updateSupergroup', 'updateBasicGroup'].map((type: string): (() => void) =>
      client.onUpdate(type, (update: TdObject): void => {
        if (type === 'updateChatPermissions') {
          const chatId: number = (update['chat_id'] as number | undefined) ?? 0;
          if (this.candidates.has(chatId)) { this.invalidateChat(chatId); }
          return;
        }
        const group = update[type === 'updateSupergroup' ? 'supergroup' : 'basic_group'] as TdObject | undefined;
        const ref: string = `${type}:${group?.['id']}`;
        const affected = this.refToChats.get(ref);
        if (affected !== undefined && affected.size > 0) {
          Array.from(affected).forEach((chatId: number): void => this.invalidateChat(chatId));
        }
      }));
    this.reload();
  }
  reload(): void {
    const generation = ++this.generation;
    this.keys = null; this.sourceFailed = false; this.permissions.clear(); this.failedChats.clear(); this.pending.clear();
    this.chatGenerations.clear(); this.hadAllowed = false;
    this.clearNotifyTimer();
    this.notifyNow();
    this.load().then((keys: string[]): void => {
      if (!this.current(generation)) { return; }
      this.keys = keys; this.pump(); this.notifyNow();
    }).catch((): void => {
      if (!this.current(generation)) { return; }
      this.sourceFailed = true; this.notifyNow();
    });
  }
  invalidate(): void {
    if (this.disposed) { return; }
    if (this.keys === null) { this.reload(); return; }
    this.generation++; this.permissions.clear(); this.failedChats.clear(); this.pending.clear();
    this.chatGenerations.clear(); this.hadAllowed = false;
    this.clearNotifyTimer();
    this.pump(); this.notifyNow();
  }
  invalidateChat(chatId: number): void {
    if (this.disposed || !this.candidates.has(chatId)) { return; }
    if (this.keys === null) { this.reload(); return; }
    const nextGen: number = (this.chatGenerations.get(chatId) ?? 0) + 1;
    this.chatGenerations.set(chatId, nextGen);
    this.permissions.delete(chatId);
    this.failedChats.delete(chatId);
    this.pending.delete(chatId);
    this.pump();
    this.scheduleNotify(false);
  }
  include(ids: number[], prioritize: boolean = false): void {
    let added: boolean = false;
    if (prioritize) {
      const nextOrder: number[] = [];
      const nextSet: Set<number> = new Set<number>();
      for (const id of ids) {
        if (id === 0) { continue; }
        if (!nextSet.has(id)) {
          nextSet.add(id);
          nextOrder.push(id);
        }
        if (!this.candidates.has(id)) {
          this.candidates.add(id);
          added = true;
        }
      }
      this.priorityOrder = nextOrder;
      this.prioritySet = nextSet;
    } else {
      for (const id of ids) {
        if (id !== 0 && !this.candidates.has(id)) { this.candidates.add(id); added = true; }
      }
    }
    if (added) {
      this.pump();
      this.notifyNow();
    } else if (prioritize && this.priorityOrder.length > 0) {
      this.pump();
    }
  }
  // The long-lived snapshot publisher only needs the current shortlist.
  retain(ids: number[]): void {
    const keep: Set<number> = new Set(ids);
    for (const id of this.candidates) {
      if (!keep.has(id)) {
        this.candidates.delete(id); this.permissions.delete(id); this.failedChats.delete(id); this.pending.delete(id);
        this.chatGenerations.delete(id);
        this.unbindGroupRef(id);
      }
    }
    if (this.priorityOrder.length > 0) {
      this.priorityOrder = this.priorityOrder.filter((id: number): boolean => keep.has(id));
      this.prioritySet = new Set<number>(this.priorityOrder);
    }
    this.include(ids);
  }
  isAllowed(chatId: number): boolean {
    if (this.keys === null) { return false; }
    const permissions = this.permissions.get(chatId);
    return permissions !== undefined && permissions !== null && firstDeniedPermission(permissions, this.keys) === '';
  }
  allowedSet(): Set<number> {
    const out: Set<number> = new Set<number>();
    if (this.keys === null) { return out; }
    this.permissions.forEach((permissions: GroupPermissions | null, id: number): void => {
      if (permissions !== null && firstDeniedPermission(permissions, this.keys!) === '') {
        out.add(id);
      }
    });
    return out;
  }
  allowedIds(): number[] {
    return Array.from(this.allowedSet());
  }
  permissionKeys(id: number): string[] | null {
    const value = this.permissions.get(id);
    return value === undefined || value === null ? null :
      SEND_PERMISSION_KEYS.filter((key: string): boolean => permissionValue(value, key));
  }
  checking(): boolean {
    if (this.sourceFailed) { return false; }
    if (this.keys === null) { return true; }
    for (const id of this.candidates) {
      if (!this.permissions.has(id)) { return true; }
    }
    return false;
  }
  checkingIds(ids: number[]): boolean {
    return !this.sourceFailed && (this.keys === null || ids.some((id: number): boolean =>
      id !== 0 && !this.permissions.has(id)));
  }
  isReady(): boolean { return !this.sourceFailed && this.keys !== null; }
  failed(): boolean { return this.sourceFailed; }
  hasPartialFailures(): boolean { return this.failedChats.size > 0; }
  failedChatIds(): number[] { return Array.from(this.failedChats); }
  retryFailedChats(): void {
    if (this.disposed || this.failedChats.size === 0) { return; }
    const retryIds: number[] = Array.from(this.failedChats);
    this.failedChats.clear();
    for (let i: number = 0; i < retryIds.length; i++) {
      const id: number = retryIds[i];
      this.permissions.delete(id);
      this.pending.delete(id);
    }
    this.pump();
    this.notifyNow();
  }
  dispose(): void {
    this.disposed = true; this.generation++;
    this.priorityOrder = [];
    this.prioritySet.clear();
    this.clearNotifyTimer();
    this.off.forEach((off: () => void): void => off()); this.off = [];
  }
  private bindGroupRef(chatId: number, ref: string): void {
    const prev: string | undefined = this.groupRefs.get(chatId);
    if (prev === ref) { return; }
    this.unbindGroupRef(chatId);
    this.groupRefs.set(chatId, ref);
    let bucket = this.refToChats.get(ref);
    if (bucket === undefined) {
      bucket = new Set<number>();
      this.refToChats.set(ref, bucket);
    }
    bucket.add(chatId);
  }
  private unbindGroupRef(chatId: number): void {
    const prev: string | undefined = this.groupRefs.get(chatId);
    if (prev === undefined) { return; }
    this.groupRefs.delete(chatId);
    const bucket = this.refToChats.get(prev);
    if (bucket !== undefined) {
      bucket.delete(chatId);
      if (bucket.size === 0) { this.refToChats.delete(prev); }
    }
  }
  private clearNotifyTimer(): void {
    if (this.notifyTimer !== -1) {
      clearTimeout(this.notifyTimer);
      this.notifyTimer = -1;
    }
    this.notifyPending = false;
  }
  private current(generation: number): boolean { return !this.disposed && this.active() && generation === this.generation; }
  private currentChat(generation: number, chatId: number, chatGen: number): boolean {
    return this.current(generation) && this.candidates.has(chatId) && (this.chatGenerations.get(chatId) ?? 0) === chatGen;
  }
  private notifyNow(): void {
    this.clearNotifyTimer();
    if (!this.disposed && this.active()) { this.changed(); }
  }
  private scheduleNotify(forceFlush: boolean): void {
    if (this.disposed || !this.active()) { return; }
    if (this.notifyDelayMs <= 0 || forceFlush) {
      this.notifyNow();
      return;
    }
    this.notifyPending = true;
    if (this.notifyTimer !== -1) { return; }
    this.notifyTimer = setTimeout((): void => {
      this.notifyTimer = -1;
      if (this.notifyPending && !this.disposed && this.active()) {
        this.notifyPending = false;
        this.changed();
      }
    }, this.notifyDelayMs);
  }
  private startCheck(id: number): void {
    const generation = this.generation;
    const chatGen: number = this.chatGenerations.get(id) ?? 0;
    this.pending.add(id); this.running++;
    readSendPermissions(async (request: TdRequest): Promise<TdObject> => {
      const response = await this.port(request);
      if (request['@type'] === 'getChat' && this.currentChat(generation, id, chatGen)) {
        const type = response['type'] as TdObject | undefined;
        if (type?.['@type'] === 'chatTypeSupergroup') {
          this.bindGroupRef(id, `updateSupergroup:${type['supergroup_id']}`);
        } else if (type?.['@type'] === 'chatTypeBasicGroup') {
          this.bindGroupRef(id, `updateBasicGroup:${type['basic_group_id']}`);
        }
      }
      return response;
    }, id).then((value: GroupPermissions): void => {
      if (this.currentChat(generation, id, chatGen)) {
        this.failedChats.delete(id);
        this.permissions.set(id, value);
      }
    }).catch((): void => {
      if (this.currentChat(generation, id, chatGen)) {
        this.failedChats.add(id);
        this.permissions.set(id, null);
      }
    }).finally((): void => {
      this.running--;
      if (this.currentChat(generation, id, chatGen)) { this.pending.delete(id); }
      this.pump();
      const firstVisibleReady: boolean = !this.hadAllowed && this.isAllowed(id);
      if (firstVisibleReady) { this.hadAllowed = true; }
      const priorityDone: boolean = this.prioritySet.has(id) && !this.checkingIds(this.priorityOrder);
      const finishedBatch: boolean = this.running === 0 && !this.checking();
      this.scheduleNotify(firstVisibleReady || priorityDone || finishedBatch);
    });
  }
  private pump(): void {
    if (this.disposed || !this.active() || this.keys === null) { return; }
    for (const id of this.priorityOrder) {
      if (this.running >= 6) { return; }
      if (!this.candidates.has(id) || this.permissions.has(id) || this.pending.has(id)) { continue; }
      this.startCheck(id);
    }
    for (const id of this.candidates) {
      if (this.running >= 6) { break; }
      if (this.permissions.has(id) || this.pending.has(id)) { continue; }
      this.startCheck(id);
    }
  }
}
