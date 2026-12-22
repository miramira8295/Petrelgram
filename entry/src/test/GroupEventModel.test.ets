import { describe, expect, it } from '@ohos/hypium';
import { TdObject } from '../main/ets/tdkit/TdTypes';
import {
  EVENT_FILTER_ALL, EVENT_FILTER_LINKS, EVENT_FILTER_MESSAGES, EVENT_FILTER_PERMISSIONS,
  EVENT_FILTER_TOPICS, buildAvailableReactionsTd, buildChatEventLogFilters,
  parseAvailableReactionsState, parseChatEvent, parseTransferEligibility
} from '../main/ets/util/groupEventModel';

export default function groupEventModelTest() {
  describe('groupEventModel', () => {
    it('parseAvailableReactionsState handles undefined / all / some / empty some', 0, () => {
      const def = parseAvailableReactionsState(undefined);
      expect(def.mode).assertEqual('all');
      expect(def.emojis.length).assertEqual(0);

      const allRaw: TdObject = { '@type': 'chatAvailableReactionsAll', 'max_reaction_count': 3 };
      const all = parseAvailableReactionsState(allRaw);
      expect(all.mode).assertEqual('all');
      expect(all.maxReactionCount).assertEqual(3);

      const someRaw: TdObject = {
        '@type': 'chatAvailableReactionsSome',
        'max_reaction_count': 5,
        'reactions': [
          { '@type': 'reactionTypeEmoji', 'emoji': '👍' } as TdObject,
          { '@type': 'reactionTypeEmoji', 'emoji': '👍' } as TdObject,
          { '@type': 'reactionTypeEmoji', 'emoji': '🔥' } as TdObject,
          { '@type': 'reactionTypeCustomEmoji', 'custom_emoji_id': '123456789' } as TdObject,
          { '@type': 'reactionTypePaid' } as TdObject
        ]
      };
      const some = parseAvailableReactionsState(someRaw);
      expect(some.mode).assertEqual('some');
      expect(some.emojis.length).assertEqual(2);
      expect(some.emojis[0]).assertEqual('👍');
      expect(some.emojis[1]).assertEqual('🔥');
      expect(some.maxReactionCount).assertEqual(5);
      expect((some.extraReactions ?? []).length).assertEqual(2);

      const customOnlyRaw: TdObject = {
        '@type': 'chatAvailableReactionsSome',
        'reactions': [{ '@type': 'reactionTypeCustomEmoji', 'custom_emoji_id': '999' } as TdObject]
      };
      const customOnly = parseAvailableReactionsState(customOnlyRaw);
      expect(customOnly.mode).assertEqual('some');
      expect(customOnly.emojis.length).assertEqual(0);
      expect((customOnly.extraReactions ?? []).length).assertEqual(1);

      const noneRaw: TdObject = { '@type': 'chatAvailableReactionsSome', 'reactions': [] };
      const none = parseAvailableReactionsState(noneRaw);
      expect(none.mode).assertEqual('none');
      expect(none.emojis.length).assertEqual(0);
    });

    it('buildAvailableReactionsTd produces valid TDLib 1.8.72 shapes and preserves extraReactions', 0, () => {
      const allTd = buildAvailableReactionsTd('all', [], 2);
      expect(allTd['@type']).assertEqual('chatAvailableReactionsAll');
      expect(allTd['max_reaction_count']).assertEqual(2);

      const extra: TdObject[] = [{ '@type': 'reactionTypeCustomEmoji', 'custom_emoji_id': '12345' } as TdObject];
      const someTd = buildAvailableReactionsTd('some', ['👍', '❤️'], -1, extra);
      expect(someTd['@type']).assertEqual('chatAvailableReactionsSome');
      expect(someTd['max_reaction_count']).assertEqual(0);
      const list = someTd['reactions'] as TdObject[];
      expect(list.length).assertEqual(3);
      expect(list[0]['@type']).assertEqual('reactionTypeEmoji');
      expect(list[1]['emoji']).assertEqual('❤️');
      expect(list[2]['@type']).assertEqual('reactionTypeCustomEmoji');

      const noneTd = buildAvailableReactionsTd('none', ['👍'], 0);
      expect(noneTd['@type']).assertEqual('chatAvailableReactionsSome');
      expect((noneTd['reactions'] as TdObject[]).length).assertEqual(0);
    });

    it('parseTransferEligibility parses all TDLib results and retry_after', 0, () => {
      expect(parseTransferEligibility({ '@type': 'canTransferOwnershipResultOk' }).status).assertEqual('ok');
      expect(parseTransferEligibility({ '@type': 'canTransferOwnershipResultPasswordNeeded' }).status)
        .assertEqual('password_needed');
      const pw = parseTransferEligibility({ '@type': 'canTransferOwnershipResultPasswordTooFresh', 'retry_after': 3600 });
      expect(pw.status).assertEqual('password_too_fresh');
      expect(pw.retryAfter).assertEqual(3600);
      const ss = parseTransferEligibility({ '@type': 'canTransferOwnershipResultSessionTooFresh', 'retry_after': 7200 });
      expect(ss.status).assertEqual('session_too_fresh');
      expect(ss.retryAfter).assertEqual(7200);
      expect(parseTransferEligibility(undefined).status).assertEqual('unknown');
    });

    it('buildChatEventLogFilters sets all 15 boolean fields per preset', 0, () => {
      const all = buildChatEventLogFilters(EVENT_FILTER_ALL);
      expect(all['@type']).assertEqual('chatEventLogFilters');
      expect(all['message_edits']).assertTrue();
      expect(all['forum_changes']).assertTrue();
      expect(all['subscription_extensions']).assertTrue();
      expect(all['member_tag_changes']).assertTrue();

      const msg = buildChatEventLogFilters(EVENT_FILTER_MESSAGES);
      expect(msg['message_deletions']).assertTrue();
      expect(msg['message_edits']).assertTrue();
      expect(msg['message_pins']).assertTrue();
      expect(msg['member_joins']).assertFalse();
      expect(msg['invite_link_changes']).assertFalse();
      expect(msg['member_tag_changes']).assertFalse();

      const links = buildChatEventLogFilters(EVENT_FILTER_LINKS);
      expect(links['invite_link_changes']).assertTrue();
      expect(links['message_deletions']).assertFalse();

      const topics = buildChatEventLogFilters(EVENT_FILTER_TOPICS);
      expect(topics['forum_changes']).assertTrue();
      expect(topics['member_leaves']).assertFalse();
    });

    it('parseChatEvent preserves int64 id string and anti-spam appeal metadata', 0, () => {
      const delRaw: TdObject = {
        'id': '9223372036854775001',
        'date': 1734000000,
        'member_id': { '@type': 'messageSenderUser', 'user_id': 42 } as TdObject,
        'action': {
          '@type': 'chatEventMessageDeleted',
          'can_report_anti_spam_false_positive': true,
          'message': {
            'id': 123456,
            'content': {
              '@type': 'messageText',
              'text': { 'text': 'buy cheap crypto' } as TdObject
            } as TdObject
          } as TdObject
        } as TdObject
      };
      const del = parseChatEvent(delRaw);
      expect(del.id).assertEqual('9223372036854775001');
      expect(del.actorUserId).assertEqual(42);
      expect(del.category).assertEqual(EVENT_FILTER_MESSAGES);
      expect(del.titleKey).assertEqual('ga_event_message_deleted');
      expect(del.summary).assertEqual('buy cheap crypto');
      expect(del.canReportAntiSpamFalsePositive).assertTrue();
      expect(del.antiSpamMessageId).assertEqual(123456);

      const permRaw: TdObject = {
        'id': '77',
        'date': 1734000100,
        'action': {
          '@type': 'chatEventPermissionsChanged',
          'old_permissions': { 'can_send_photos': true, 'can_send_polls': false } as TdObject,
          'new_permissions': { 'can_send_photos': false, 'can_send_polls': true } as TdObject
        } as TdObject
      };
      const perm = parseChatEvent(permRaw);
      expect(perm.category).assertEqual(EVENT_FILTER_PERMISSIONS);
      expect(perm.titleKey).assertEqual('ga_event_permissions_changed');
      expect(perm.beforeText.indexOf('-send photos') >= 0).assertTrue();
      expect(perm.afterText.indexOf('+send polls') >= 0).assertTrue();
    });
  });
}
