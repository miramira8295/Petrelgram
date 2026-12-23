import { describe, expect, it } from '@ohos/hypium';
import {
  buildForwardMessagesRequest, buildForwardMessagesRequests, FORWARD_BATCH_MAX, forwardCaptionRemovable, ForwardCaptionCandidate,
  ForwardMessagesRequestInput, selectionHasRemovableForwardCaption
} from '../main/ets/util/forwardMessagesRequest';
import { TdRequest } from '../main/ets/tdkit/TdTypes';

function inputOf(): ForwardMessagesRequestInput {
  return {
    toChatId: 20,
    fromChatId: 10,
    messageIds: [5, 3, 5, 4],
    threadRootId: 99,
    sendCopy: false,
    removeCaption: false,
    canRemoveCaption: false
  };
}

export default function forwardMessagesRequestTest() {
  describe('forwardMessagesRequest', () => {
    it('sorts and deduplicates ids at the TDLib boundary', 0, () => {
      const req: TdRequest = buildForwardMessagesRequest(inputOf())!;
      expect(req['message_ids'] as number[]).assertDeepEquals([3, 4, 5]);
      expect(req['send_copy'] as boolean).assertFalse();
      expect(req['remove_caption'] as boolean).assertFalse();
    });

    it('maps copy and caption options without emitting an ignored combination', 0, () => {
      const copy: ForwardMessagesRequestInput = inputOf();
      copy.sendCopy = true;
      copy.removeCaption = true;
      copy.canRemoveCaption = true;
      const enabled: TdRequest = buildForwardMessagesRequest(copy)!;
      expect(enabled['send_copy'] as boolean).assertTrue();
      expect(enabled['remove_caption'] as boolean).assertTrue();

      copy.sendCopy = false;
      const notCopy: TdRequest = buildForwardMessagesRequest(copy)!;
      expect(notCopy['remove_caption'] as boolean).assertFalse();
      copy.sendCopy = true;
      copy.canRemoveCaption = false;
      const noCaption: TdRequest = buildForwardMessagesRequest(copy)!;
      expect(noCaption['remove_caption'] as boolean).assertFalse();
    });

    it('keeps_a_topic_only_when_forwarding_inside_the_source_chat_or_explicit_target_topic', 0, () => {
      const crossChat: TdRequest = buildForwardMessagesRequest(inputOf())!;
      expect(crossChat['topic_id'] === undefined).assertTrue();
      expect(crossChat['message_thread_id'] === undefined).assertTrue();
      const sameChat: ForwardMessagesRequestInput = inputOf();
      sameChat.toChatId = sameChat.fromChatId;
      // TDLib 1.8.72 forwardMessages 不支持普通频道评论串（messageTopicThread），拒绝构造避免错投或报错。
      expect(buildForwardMessagesRequest(sameChat) === null).assertTrue();
      // 同一论坛/频道私信会话内转发保留原 topic_id
      sameChat.threadRootId = 0;
      sameChat.sourceForumTopicId = 321;
      const sameForumReq: TdRequest = buildForwardMessagesRequest(sameChat)!;
      const sameForumTopic = sameForumReq['topic_id'] as Record<string, Object>;
      expect(sameForumTopic['@type']).assertEqual('messageTopicForum');
      expect(sameForumTopic['forum_topic_id']).assertEqual(321);

      // 显式论坛话题与频道私信话题走 TDLib 1.8.72 topic_id
      const forumInput: ForwardMessagesRequestInput = inputOf();
      forumInput.targetTopicKind = 'forum';
      forumInput.targetTopicId = 456;
      const forumReq: TdRequest = buildForwardMessagesRequest(forumInput)!;
      const forumTopic = forumReq['topic_id'] as Record<string, Object>;
      expect(forumTopic['@type']).assertEqual('messageTopicForum');
      expect(forumTopic['forum_topic_id']).assertEqual(456);

      const dmInput: ForwardMessagesRequestInput = inputOf();
      dmInput.targetTopicKind = 'directMessages';
      dmInput.targetTopicId = 789;
      const dmReq: TdRequest = buildForwardMessagesRequest(dmInput)!;
      const dmTopic = dmReq['topic_id'] as Record<string, Object>;
      expect(dmTopic['@type']).assertEqual('messageTopicDirectMessages');
      expect(dmTopic['direct_messages_chat_topic_id']).assertEqual(789);
    });

    it('recognizes captions without treating ordinary text as a caption', 0, () => {
      expect(forwardCaptionRemovable('photo', 'caption')).assertTrue();
      expect(forwardCaptionRemovable('video', '  ')).assertFalse();
      expect(forwardCaptionRemovable('text', 'message')).assertFalse();
      expect(forwardCaptionRemovable('paidMedia', 'caption')).assertTrue();
    });

    it('enables caption removal when any selected media item has a caption', 0, () => {
      const messages: ForwardCaptionCandidate[] = [
        { id: 1, contentType: 'text', text: 'ordinary message' },
        { id: 2, contentType: 'photo', text: '' },
        { id: 3, contentType: 'video', text: 'selected caption' }
      ];
      expect(selectionHasRemovableForwardCaption(messages, [1, 3])).assertTrue();
      expect(selectionHasRemovableForwardCaption(messages, [1, 2])).assertFalse();
      // A caption outside the current multi-selection must not enable the option.
      expect(selectionHasRemovableForwardCaption(messages, [1])).assertFalse();
    });

    it('rejects an empty or invalid request', 0, () => {
      const empty: ForwardMessagesRequestInput = inputOf();
      empty.messageIds = [];
      expect(buildForwardMessagesRequest(empty) === null).assertTrue();
      empty.messageIds = [1];
      empty.toChatId = 0;
      expect(buildForwardMessagesRequest(empty) === null).assertTrue();
    });

    // issue #189 追加 3：TDLib 单次 forwardMessages 上限 100，超了只在发送时报错。
    // 改成按 100 一批顺序发：顺序不乱、每批字段一致、≤100 仍是一条请求。
    it('splits more than 100 ids into ordered batches of at most 100', 0, () => {
      const many: ForwardMessagesRequestInput = inputOf();
      const ids: number[] = [];
      for (let i = 1; i <= 250; i++) { ids.push(i * 1048576); }
      many.messageIds = ids;
      const reqs: TdRequest[] = buildForwardMessagesRequests(many);
      expect(reqs.length).assertEqual(3);
      expect((reqs[0]['message_ids'] as number[]).length).assertEqual(FORWARD_BATCH_MAX);
      expect((reqs[2]['message_ids'] as number[]).length).assertEqual(50);
      expect((reqs[0]['message_ids'] as number[])[0]).assertEqual(1048576);
      expect((reqs[2]['message_ids'] as number[])[49]).assertEqual(250 * 1048576);
      expect(reqs[1]['chat_id']).assertEqual(reqs[0]['chat_id']);
      expect(reqs[1]['send_copy']).assertEqual(reqs[0]['send_copy']);
      const few: ForwardMessagesRequestInput = inputOf();
      few.messageIds = [3, 1, 2];
      expect(buildForwardMessagesRequests(few).length).assertEqual(1);
      few.messageIds = [];
      expect(buildForwardMessagesRequests(few).length).assertEqual(0);
    });
  });
}
