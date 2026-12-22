import { describe, it, expect } from '@ohos/hypium';
import {
  InboxLoadMeta,
  InboxTopicItem,
  filterDirectMessagesTopics,
  inboxAvatarSize,
  inboxExcerptLeadChars,
  inboxHorizontalPadding,
  inboxRowAccessibilitySummary,
  resolveInboxTailState,
  resolveInboxViewState,
  resolveReturnAnchorIndex,
  resolveReturnAnchorTopicId,
  shouldOpenDirectMessagesInbox
} from '../main/ets/util/directMessagesInbox';

function makeTopic(
  id: number,
  title: string,
  lastMessageText: string,
  unreadCount: number = 0,
  isMarkedUnread: boolean = false
): InboxTopicItem {
  return { id, title, lastMessageText, unreadCount, isMarkedUnread };
}

function makeMeta(
  state: string,
  loadingMore: boolean = false,
  allLoaded: boolean = false,
  loadMoreError: boolean = false
): InboxLoadMeta {
  return { state, loadingMore, allLoaded, loadMoreError };
}

export default function directMessagesInboxTest(): void {
  describe('directMessagesInbox', () => {
    it('filters unread and query while preserving original order', 0, () => {
      const rows: InboxTopicItem[] = [
        makeTopic(10, 'Alpha Studio', 'hello world', 0, false),
        makeTopic(20, 'Beta', 'Coastal photo submission', 3, false),
        makeTopic(30, 'Gamma', 'Thank you!', 0, true),
        makeTopic(40, 'Delta', 'SUBMISSION deadline', 1, false)
      ];
      const all = filterDirectMessagesTopics(rows, 'all', '');
      expect(all.map((r: InboxTopicItem): number => r.id).join(',')).assertEqual('10,20,30,40');

      const unread = filterDirectMessagesTopics(rows, 'unread', '');
      expect(unread.map((r: InboxTopicItem): number => r.id).join(',')).assertEqual('20,30,40');

      const searched = filterDirectMessagesTopics(rows, 'all', 'submission');
      expect(searched.map((r: InboxTopicItem): number => r.id).join(',')).assertEqual('20,40');

      const unreadSearched = filterDirectMessagesTopics(rows, 'unread', 'beta');
      expect(unreadSearched.map((r: InboxTopicItem): number => r.id).join(',')).assertEqual('20');
    });

    it('resolves distinct inbox view states across loading, error, empty, search, and unread', 0, () => {
      expect(resolveInboxViewState(0, 0, makeMeta('loading'), 'all', '')).assertEqual('initial_loading');
      expect(resolveInboxViewState(0, 0, makeMeta('error'), 'all', '')).assertEqual('initial_error');
      expect(resolveInboxViewState(0, 0, makeMeta('ready', false, false, false), 'all', ''))
        .assertEqual('empty_can_more');
      expect(resolveInboxViewState(0, 0, makeMeta('ready', false, false, true), 'all', ''))
        .assertEqual('empty_more_error');
      expect(resolveInboxViewState(0, 0, makeMeta('ready', false, true, false), 'all', ''))
        .assertEqual('empty_inbox');

      expect(resolveInboxViewState(10, 0, makeMeta('ready', false, false, false), 'all', 'abc'))
        .assertEqual('empty_search_can_more');
      expect(resolveInboxViewState(10, 0, makeMeta('ready', false, false, true), 'all', 'abc'))
        .assertEqual('empty_search_more_error');
      expect(resolveInboxViewState(10, 0, makeMeta('ready', false, true), 'all', 'abc'))
        .assertEqual('empty_search_done');

      expect(resolveInboxViewState(10, 0, makeMeta('ready', false, false, false), 'unread', ''))
        .assertEqual('empty_unread_can_more');
      expect(resolveInboxViewState(10, 0, makeMeta('ready', false, false, true), 'unread', ''))
        .assertEqual('empty_unread_more_error');
      expect(resolveInboxViewState(10, 0, makeMeta('ready', false, true), 'unread', ''))
        .assertEqual('empty_unread_done');

      expect(resolveInboxViewState(10, 2, makeMeta('ready'), 'unread', 'hi')).assertEqual('list');
    });

    it('resolves pagination tail states accurately', 0, () => {
      expect(resolveInboxTailState(makeMeta('ready'), false, 'all', 0, 0)).assertEqual('none');
      expect(resolveInboxTailState(makeMeta('ready', false, false, true), false, 'all', 5, 5))
        .assertEqual('more_error');
      expect(resolveInboxTailState(makeMeta('ready', true, false, false), false, 'all', 5, 5))
        .assertEqual('more_loading');
      expect(resolveInboxTailState(makeMeta('ready', false, true, false), false, 'all', 5, 5))
        .assertEqual('end_reached');
      expect(resolveInboxTailState(makeMeta('ready', false, false, false), true, 'all', 5, 3))
        .assertEqual('more_button');
      expect(resolveInboxTailState(makeMeta('ready', false, false, false), false, 'unread', 5, 2))
        .assertEqual('more_button');
      expect(resolveInboxTailState(makeMeta('ready', false, false, false), false, 'all', 5, 5))
        .assertEqual('none');
    });

    it('anchors return scroll to nearest surviving neighbor when topic leaves unread filter', 0, () => {
      const prevIds: number[] = [1, 2, 3, 4];
      const stillPresent: InboxTopicItem[] = [makeTopic(1, 'A', ''), makeTopic(2, 'B', '')];
      expect(resolveReturnAnchorIndex(prevIds, 2, stillPresent)).assertEqual(-1);

      const nextExists: InboxTopicItem[] = [makeTopic(1, 'A', ''), makeTopic(3, 'C', ''), makeTopic(4, 'D', '')];
      expect(resolveReturnAnchorIndex(prevIds, 2, nextExists)).assertEqual(1);

      const onlyPrevExists: InboxTopicItem[] = [makeTopic(1, 'A', ''), makeTopic(2, 'B', '')];
      expect(resolveReturnAnchorIndex([1, 2, 3], 3, onlyPrevExists)).assertEqual(1);
      expect(resolveReturnAnchorTopicId([1, 2, 3], 2, [makeTopic(1, 'A', ''), makeTopic(3, 'C', '')]))
        .assertEqual(3);
      expect(resolveReturnAnchorTopicId([-200, -100, 10], -100, [makeTopic(-200, 'Ch', ''), makeTopic(10, 'U', '')]))
        .assertEqual(10);
    });

    it('matches Unicode case-expansion queries consistently and computes narrow excerpt lead', 0, () => {
      const rows: InboxTopicItem[] = [
        makeTopic(1, 'İstanbul', 'Archive'),
        makeTopic(2, '南方城市海边影像档案收集小组蓝晒工坊', 'hello')
      ];
      expect(filterDirectMessagesTopics(rows, 'all', 'stan').map((r: InboxTopicItem): number => r.id).join(','))
        .assertEqual('1');
      const lead320 = inboxExcerptLeadChars(320, 16, 46, 16.5, 58, '蓝晒');
      expect(lead320 <= 5).assertTrue();
      expect(lead320 >= 3).assertTrue();
      expect(inboxExcerptLeadChars(402, 22, 50, 16.5, 0, 'a') <= 12).assertTrue();
    });

    it('routes only explicit chat-level admin DM opens into inbox', 0, () => {
      expect(shouldOpenDirectMessagesInbox({ 'chatId': -100 }, true)).assertTrue();
      expect(shouldOpenDirectMessagesInbox({ 'chatId': -100 }, false)).assertFalse();
      expect(shouldOpenDirectMessagesInbox({ 'chatId': -100, 'jumpTo': 5 }, true)).assertFalse();
      expect(shouldOpenDirectMessagesInbox({ 'chatId': -100, 'directMessagesTopicId': -200 }, true)).assertFalse();
      expect(shouldOpenDirectMessagesInbox({ 'chatId': -100, 'forumTopicId': 3 }, true)).assertFalse();
      expect(shouldOpenDirectMessagesInbox({ 'chatId': -100, 'threadRootId': 9 }, true)).assertFalse();
    });

    it('computes compact and wide screen layout metrics and accessibility summary', 0, () => {
      expect(inboxHorizontalPadding(320)).assertEqual(16);
      expect(inboxAvatarSize(320)).assertEqual(46);
      expect(inboxHorizontalPadding(402)).assertEqual(22);
      expect(inboxAvatarSize(402)).assertEqual(50);
      expect(inboxHorizontalPadding(502)).assertEqual(50);

      expect(inboxRowAccessibilitySummary(
        'Alice', '', 'No messages', '09:38', 3, false, '3 unread', 'Marked as unread'
      )).assertEqual('Alice，No messages，09:38，3 unread');

      expect(inboxRowAccessibilitySummary(
        'Bob', 'Hello', 'No messages', '09:12', 0, true, '0 unread', 'Marked as unread'
      )).assertEqual('Bob，Hello，09:12，Marked as unread');
    });
  });
}
