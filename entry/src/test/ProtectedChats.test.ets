import { describe, it, expect } from '@ohos/hypium';
import {
  ProtectedGroupRecord, addProtectedGroups, buildDefaultSavedMessagesRecord, collectSourceChatIds,
  isAnySourceChatProtected, isChatIdProtected, isEligibleProtectedGroupKind, otherProtectedSourceChatId,
  parseProtectedGroups, removeProtectedGroup, serializeProtectedGroups, updateProtectedGroupMeta
} from '../main/ets/util/protectedChatsModel';
import {
  CACHE_REGISTRY_CAP, CacheRecord, pruneUnprotectedRecords, recordsForChat, upsertCacheRecord
} from '../main/ets/util/cacheRegistryModel';
import {
  CACHE_TRIM_NO_COUNT, CACHE_TRIM_NO_TTL, buildCacheTrimRequest
} from '../main/ets/store/CacheLimit';
import {
  CACHE_CLEAR_PROTECTED_CHAT_ERR, buildCacheCleanupRequest
} from '../main/ets/store/StorageApi';

function makeGroup(
  chatId: number, title: string, archived: boolean = false, isChannel: boolean = false,
  isPrivate: boolean = false, isSavedMessages: boolean = false
): ProtectedGroupRecord {
  return {
    chatId,
    title,
    avatarPath: '',
    memberCount: isPrivate ? 0 : 12,
    isArchived: archived,
    isChannel,
    isPrivate,
    isSavedMessages,
    addedAt: 1000 + Math.abs(chatId)
  };
}

function makeCacheRec(fileId: number, chatId: number, addedAt: number): CacheRecord {
  return {
    fileId,
    chatId,
    messageId: fileId + 100,
    kind: 'video',
    name: `${fileId}.mp4`,
    size: 4096,
    preview: '',
    mimeType: 'video/mp4',
    background: false,
    addedAt
  };
}

export default function protectedChatsTest(): void {
  describe('ProtectedChatsModel', () => {
    it('private, basicGroup, supergroup and channel are eligible while secret is excluded', 0, () => {
      expect(isEligibleProtectedGroupKind('private')).assertTrue();
      expect(isEligibleProtectedGroupKind('basicGroup')).assertTrue();
      expect(isEligibleProtectedGroupKind('supergroup')).assertTrue();
      expect(isEligibleProtectedGroupKind('channel')).assertTrue();
      expect(isEligibleProtectedGroupKind('secret')).assertFalse();
      expect(isEligibleProtectedGroupKind('')).assertFalse();
    });

    it('buildDefaultSavedMessagesRecord creates valid Saved Messages exception record', 0, () => {
      expect(buildDefaultSavedMessagesRecord(0, 'Saved', 1000)).assertNull();
      expect(buildDefaultSavedMessagesRecord(-10, 'Saved', 1000)).assertNull();
      const rec = buildDefaultSavedMessagesRecord(777888, 'Saved Messages', 5000);
      expect(rec !== null).assertTrue();
      expect(rec!.chatId).assertEqual(777888);
      expect(rec!.isPrivate === true).assertTrue();
      expect(rec!.isSavedMessages === true).assertTrue();
      expect(rec!.isChannel === true).assertFalse();
    });

    it('strict parseProtectedGroups returns null on corruption for fail-safe and preserves chat kinds', 0, () => {
      expect(parseProtectedGroups('')?.length).assertEqual(0);
      expect(parseProtectedGroups('{broken')).assertNull();
      expect(parseProtectedGroups('{"chatId":-1}')).assertNull();
      expect(parseProtectedGroups('[null]')).assertNull();
      const roundTrip = parseProtectedGroups(serializeProtectedGroups([
        makeGroup(-1001, 'Design', false, false, false, false),
        makeGroup(-1002, 'Archive Channel', true, true, false, false),
        makeGroup(777, 'Saved Messages', false, false, true, true)
      ]));
      expect(roundTrip !== null).assertTrue();
      expect(roundTrip!.length).assertEqual(3);
      expect(roundTrip![0].chatId).assertEqual(-1001);
      expect(roundTrip![0].isChannel === true).assertFalse();
      expect(roundTrip![1].isArchived).assertTrue();
      expect(roundTrip![1].isChannel === true).assertTrue();
      expect(roundTrip![2].isPrivate === true).assertTrue();
      expect(roundTrip![2].isSavedMessages === true).assertTrue();
      const legacy = parseProtectedGroups('[{"chatId":-1003,"title":"Legacy","avatarPath":"","memberCount":5,"isArchived":false,"addedAt":100}]');
      expect(legacy !== null).assertTrue();
      expect(legacy![0].isChannel === true).assertFalse();
      expect(legacy![0].isPrivate === true).assertFalse();
      expect(legacy![0].isSavedMessages === true).assertFalse();
    });

    it('addProtectedGroups deduplicates and updates metadata without dropping existing', 0, () => {
      const base = [makeGroup(-10, 'Old Name')];
      const next = addProtectedGroups(base, [makeGroup(-10, 'New Name'), makeGroup(-20, 'Second')]);
      expect(next.length).assertEqual(2);
      expect(next[0].chatId).assertEqual(-20);
      expect(next[1].chatId).assertEqual(-10);
      expect(next[1].title).assertEqual('New Name');
      const removed = removeProtectedGroup(next, -10);
      expect(removed.length).assertEqual(1);
      expect(removed[0].chatId).assertEqual(-20);
    });

    it('updateProtectedGroupMeta preserves reference when unchanged and updates when changed', 0, () => {
      const base = [makeGroup(-10, 'Team A', false)];
      const same = updateProtectedGroupMeta(base, -10, 'Team A', '', 12, false);
      expect(same === base).assertTrue();
      const updated = updateProtectedGroupMeta(base, -10, 'Team A Renamed', '/a.jpg', 25, true);
      expect(updated === base).assertFalse();
      expect(updated[0].title).assertEqual('Team A Renamed');
      expect(updated[0].avatarPath).assertEqual('/a.jpg');
      expect(updated[0].memberCount).assertEqual(25);
      expect(updated[0].isArchived).assertTrue();
    });

    it('multi-source protection detects conflict when displayed chat is ordinary but another source is protected', 0, () => {
      const protectedIds = new Set<number>([-200]);
      expect(isChatIdProtected(protectedIds, -200)).assertTrue();
      expect(isChatIdProtected(protectedIds, -100)).assertFalse();
      expect(isAnySourceChatProtected(protectedIds, -100, [-100, -200])).assertTrue();
      expect(otherProtectedSourceChatId(protectedIds, -100, [-100, -200])).assertEqual(-200);
      expect(otherProtectedSourceChatId(protectedIds, -200, [-200, -100])).assertEqual(0);
      expect(collectSourceChatIds(-100, [-100, -200, 0, -200]).length).assertEqual(2);
    });
  });

  describe('CacheRegistryMultiSourceAndCapExemption', () => {
    it('merges sourceChatIds on upsert and queries both primary and secondary sources', 0, () => {
      let list: CacheRecord[] = [];
      list = upsertCacheRecord(list, makeCacheRec(501, -100, 1000), CACHE_REGISTRY_CAP);
      list = upsertCacheRecord(list, makeCacheRec(501, -200, 2000), CACHE_REGISTRY_CAP);
      expect(list.length).assertEqual(1);
      expect(recordsForChat(list, -100).length).assertEqual(1);
      expect(recordsForChat(list, -200).length).assertEqual(1);
      expect(recordsForChat(list, -300).length).assertEqual(0);
    });

    it('exempts protected-group cache records from the 300-item rolling cap', 0, () => {
      const protectedIds = new Set<number>([-999]);
      let list: CacheRecord[] = [makeCacheRec(1, -999, 1)];
      for (let i = 2; i <= 12; i++) {
        list = upsertCacheRecord(list, makeCacheRec(i, -100, i), 5, protectedIds);
      }
      expect(list.some((r: CacheRecord): boolean => r.fileId === 1)).assertTrue();
      const ordinaryCount = list.filter((r: CacheRecord): boolean => r.chatId === -100).length;
      expect(ordinaryCount).assertEqual(5);
    });

    it('pruneUnprotectedRecords retains protected and active files while dropping ordinary cache', 0, () => {
      const protectedIds = new Set<number>([-999]);
      const activeIds = new Set<number>([3]);
      const list: CacheRecord[] = [
        makeCacheRec(1, -999, 10),
        makeCacheRec(2, -100, 20),
        makeCacheRec(3, -100, 30)
      ];
      const kept = pruneUnprotectedRecords(list, protectedIds, activeIds);
      expect(kept.map((r: CacheRecord): number => r.fileId).join(',')).assertEqual('1,3');
    });
  });

  describe('CacheEvictionAndCleanupProtection', () => {
    it('buildCacheTrimRequest disables hidden 7-day TTL and forwards exclude_chat_ids', 0, () => {
      const req: Record<string, Object> = buildCacheTrimRequest(2 * 1024 * 1024 * 1024, [-500, -600]);
      expect(req['ttl'] as number).assertEqual(CACHE_TRIM_NO_TTL);
      expect(req['count'] as number).assertEqual(CACHE_TRIM_NO_COUNT);
      const exclude: number[] = req['exclude_chat_ids'] as number[];
      expect(exclude.length).assertEqual(2);
      expect(exclude[0]).assertEqual(-500);
      expect(exclude[1]).assertEqual(-600);
    });

    it('buildCacheCleanupRequest passes exclude_chat_ids and blocks targeting a protected chat', 0, () => {
      const req: Record<string, Object> = buildCacheCleanupRequest(['fileTypeVideo'], 0, true, [-500, 0, -500]);
      const exclude: number[] = req['exclude_chat_ids'] as number[];
      expect(exclude.length).assertEqual(1);
      expect(exclude[0]).assertEqual(-500);
      let threwProtected: boolean = false;
      try {
        buildCacheCleanupRequest([], -500, true, [-500]);
      } catch (e) {
        threwProtected = (e as Error).message === CACHE_CLEAR_PROTECTED_CHAT_ERR;
      }
      expect(threwProtected).assertTrue();
    });
  });
}
