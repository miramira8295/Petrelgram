import { describe, it, expect } from '@ohos/hypium';
import {
  InAppBannerCard, InAppBannerIncoming, InAppBannerLabels, InAppBannerRoute,
  buildInAppBannerCard, maskCardForPrivacy, sanitizeBannerText
} from '../main/ets/util/inAppBannerModel';
import {
  BANNER_DEFAULT_MS, BANNER_GAP_MS, BANNER_MAX_DURATION_MS, BANNER_MUTE_DISMISSED_MS,
  BannerTimerHost, InAppBannerQueue
} from '../main/ets/util/inAppBannerQueue';
import {
  extractMessageTopicScope, isPinnedNoticeMessage, isSpoilerOrProtectedMessage,
  shouldNotifyUnderSettings
} from '../main/ets/util/notificationFilter';
import {
  hideNoticeChat, hideNoticeListScope, isVisibleNoticeListScope, isVisibleNoticeScope,
  showNoticeChat, showNoticeListScope
} from '../main/ets/util/notificationPresence';
import { TdObject } from '../main/ets/tdkit/TdTypes';

const LABELS: InAppBannerLabels = {
  genericTitle: '新消息',
  genericBody: '你收到一条新消息',
  mentionBadge: '提及你',
  directMessagesSuffix: '私信',
  discussionSuffix: '讨论',
  countSuffix: '%d 条',
  countOverflow: '99+'
};

class ManualClock implements BannerTimerHost {
  t: number = 10000;
  private nextId: number = 1;
  private timers: Map<number, [number, () => void]> = new Map();

  now: () => number = (): number => this.t;

  setTimeout: (cb: () => void, ms: number) => number = (cb: () => void, ms: number): number => {
    const id: number = this.nextId++;
    this.timers.set(id, [this.t + ms, cb]);
    return id;
  };

  clearTimeout: (id: number) => void = (id: number): void => {
    this.timers.delete(id);
  };

  advance(ms: number): void {
    const target: number = this.t + ms;
    while (true) {
      let earliestId: number = -1;
      let earliestAt: number = target + 1;
      this.timers.forEach((entry: [number, () => void], id: number): void => {
        if (entry[0] <= target && entry[0] < earliestAt) {
          earliestAt = entry[0];
          earliestId = id;
        }
      });
      if (earliestId === -1) { break; }
      const hit = this.timers.get(earliestId);
      this.timers.delete(earliestId);
      if (hit !== undefined) {
        this.t = hit[0];
        hit[1]();
      }
    }
    this.t = target;
  }
}

function makeIncoming(chatId: number, msgId: number, text: string, mention: boolean = false,
  allowPreview: boolean = true): InAppBannerIncoming {
  return {
    route: {
      slotId: 'slotA',
      chatId,
      threadRootId: 0,
      forumTopicId: 0,
      directMessagesTopicId: 0,
      messageId: msgId
    },
    kind: 'group',
    chatTitle: '北岸摄影社',
    topicTitle: '',
    senderName: '陈屿',
    senderAvatarPath: '/avatars/u1.jpg',
    chatAvatarPath: '/avatars/g1.jpg',
    initials: '北',
    previewText: text,
    mediaKindLabel: '照片',
    isMention: mention,
    allowPreview,
    previewKnown: true,
    isSecret: false,
    spoilerOrProtected: false,
    isAnonymousSender: false,
    receivedAtMs: 10000,
    foregroundEpoch: 1
  };
}

export default function inAppBannerTest(): void {
  describe('InAppBannerModel', () => {
    it('sanitizes control chars and preserves emoji ZWJ clusters intact', 0, () => {
      const cleaned = sanitizeBannerText('hello\n\t  world\u200B!!', 40);
      expect(cleaned).assertEqual('hello world!!');
      const family: string = '👨‍👩‍👧‍👦';
      const kept = sanitizeBannerText(`Hi ${family} ok`, 40);
      expect(kept.indexOf(family) >= 0).assertTrue();
      expect(kept.indexOf('\u200D') >= 0).assertTrue();
      const truncated = sanitizeBannerText(`Hi ${family} family`, 5);
      expect(truncated.endsWith('…')).assertTrue();
      expect(truncated.indexOf(family) >= 0).assertTrue();
    });

    it('masks avatar, sender, topic, mention, and count when preview off or secret', 0, () => {
      const hidden = buildInAppBannerCard(makeIncoming(-10, 1, '秘密', true, false), LABELS, 1);
      expect(hidden.isPrivateFallback).assertTrue();
      expect(hidden.title).assertEqual('新消息');
      expect(hidden.body).assertEqual('你收到一条新消息');
      expect(hidden.avatarPath).assertEqual('');
      expect(hidden.isMention).assertFalse();

      const open = buildInAppBannerCard(makeIncoming(-10, 2, '原话', true, true), LABELS, 2);
      expect(open.isPrivateFallback).assertFalse();
      expect(open.avatarPath).assertEqual('/avatars/u1.jpg');
      expect(open.body).assertEqual('陈屿: 原话');

      const masked = maskCardForPrivacy(open, LABELS);
      expect(masked.isPrivateFallback).assertTrue();
      expect(masked.avatarPath).assertEqual('');
      expect(masked.title).assertEqual('新消息');
    });

    it('masks spoiler or self-destruct media body to localized media kind while keeping safe source', 0, () => {
      const inc = makeIncoming(-10, 3, '剧透说明', false, true);
      inc.spoilerOrProtected = true;
      const card = buildInAppBannerCard(inc, LABELS, 3);
      expect(card.isPrivateFallback).assertFalse();
      expect(card.title).assertEqual('北岸摄影社');
      expect(card.body).assertEqual('陈屿: 照片');
    });
  });

  describe('InAppBannerQueue', () => {
    it('merges same target up to 6s cap, prefers mention, and promotes candidate after 350ms gap', 0, () => {
      const clock = new ManualClock();
      let shown: InAppBannerCard | null = null;
      const queue = new InAppBannerQueue(
        { onVisibleChange: (c: InAppBannerCard | null): void => { shown = c; } },
        LABELS,
        clock
      );
      queue.enqueue(buildInAppBannerCard(makeIncoming(-10, 1, '第一条'), LABELS));
      expect(shown !== null).assertTrue();
      expect(shown!.count).assertEqual(1);

      clock.advance(3000);
      queue.enqueue(buildInAppBannerCard(makeIncoming(-10, 2, '提及消息', true), LABELS));
      expect(shown!.count).assertEqual(2);
      expect(shown!.isMention).assertTrue();
      expect(shown!.route.messageId).assertEqual(2);

      // 普通消息不会覆盖本轮已有的真实提及摘要，且最长不超过首条出现后 6s
      clock.advance(1500);
      queue.enqueue(buildInAppBannerCard(makeIncoming(-10, 3, '第三条普通'), LABELS));
      expect(shown!.count).assertEqual(3);
      expect(shown!.route.messageId).assertEqual(2);

      // B 在第 5 秒到达进入候选，不抢占在场 A
      clock.advance(500);
      queue.enqueue(buildInAppBannerCard(makeIncoming(-20, 10, 'B 来信'), LABELS));
      expect(shown!.route.chatId).assertEqual(-10);

      // 第 6 秒 A 到期退出；350ms 后候选 B 出现
      clock.advance(1000);
      expect(shown === null).assertTrue();
      clock.advance(BANNER_GAP_MS);
      expect(shown !== null).assertTrue();
      expect(shown!.route.chatId).assertEqual(-20);
      expect(BANNER_DEFAULT_MS).assertEqual(4000);
      expect(BANNER_MAX_DURATION_MS).assertEqual(6000);
    });

    it('enforces 12s 2-card rate limit, 10s dismiss silence, hold freeze, and retraction', 0, () => {
      const clock = new ManualClock();
      let shown: InAppBannerCard | null = null;
      const queue = new InAppBannerQueue(
        { onVisibleChange: (c: InAppBannerCard | null): void => { shown = c; } },
        LABELS,
        clock
      );
      queue.enqueue(buildInAppBannerCard(makeIncoming(-1, 1, 'one'), LABELS));
      const firstId: number = shown!.id;
      // 按住期间冻结内容与计时，不因超时关闭
      queue.setHeld(true);
      queue.enqueue(buildInAppBannerCard(makeIncoming(-1, 2, 'buffered'), LABELS));
      clock.advance(5000);
      expect(shown !== null).assertTrue();
      expect(shown!.count).assertEqual(1);
      queue.setHeld(false);
      expect(shown!.count).assertEqual(2);

      // 主动关闭后 10s 内同目标静默
      queue.dismissActive('user', firstId);
      expect(shown === null).assertTrue();
      clock.advance(5000);
      expect(queue.enqueue(buildInAppBannerCard(makeIncoming(-1, 3, 'silenced'), LABELS))).assertFalse();
      clock.advance(BANNER_MUTE_DISMISSED_MS);

      // 第二张新卡可弹出，弹出并关闭后 12s 窗口已满 2 张，第三张被限流
      expect(queue.enqueue(buildInAppBannerCard(makeIncoming(-2, 1, 'two'), LABELS))).assertTrue();
      const route: InAppBannerRoute | null = queue.tapActive(shown!.id);
      expect(route !== null && route.chatId === -2).assertTrue();
      expect(shown === null).assertTrue();

      // 真撤回直接撤卡
      clock.advance(13000);
      expect(queue.enqueue(buildInAppBannerCard(makeIncoming(-3, 55, 'bye'), LABELS))).assertTrue();
      expect(shown !== null).assertTrue();
      queue.applyMessagesDeleted('slotA', -3, [55]);
      expect(shown === null).assertTrue();
    });

    it('enforces hard 6s deadline under 120ms rapid flood and compensates hold pause duration', 0, () => {
      const clock = new ManualClock();
      let shown: InAppBannerCard | null = null;
      const queue = new InAppBannerQueue(
        { onVisibleChange: (c: InAppBannerCard | null): void => { shown = c; } },
        LABELS,
        clock
      );
      queue.enqueue(buildInAppBannerCard(makeIncoming(-10, 1, 'm1'), LABELS));
      expect(shown !== null).assertTrue();
      // 每 120ms 连发一条，第 6 秒硬截止必须结束，不能无限续命
      for (let i: number = 2; i <= 60; i++) {
        clock.advance(120);
        queue.enqueue(buildInAppBannerCard(makeIncoming(-10, i, `m${i}`), LABELS));
      }
      expect(shown === null).assertTrue();

      // 长按 7.1s 扣除暂停时长：松手后不会在 201ms 闪退
      clock.advance(15000);
      queue.enqueue(buildInAppBannerCard(makeIncoming(-11, 1, 'hold-me'), LABELS));
      clock.advance(500);
      queue.setHeld(true);
      clock.advance(7100);
      queue.enqueue(buildInAppBannerCard(makeIncoming(-11, 2, 'while-held'), LABELS));
      queue.setHeld(false);
      clock.advance(500);
      expect(shown !== null).assertTrue();
      expect(shown!.count).assertEqual(2);
    });

    it('locks pressed message on hold, blocks tap on retracted message, and preserves protected edits', 0, () => {
      const clock = new ManualClock();
      let shown: InAppBannerCard | null = null;
      let hardClearCount: number = 0;
      const queue = new InAppBannerQueue(
        {
          onVisibleChange: (c: InAppBannerCard | null, _m: boolean, hard: boolean): void => {
            shown = c;
            if (c === null && hard) { hardClearCount++; }
          }
        },
        LABELS,
        clock
      );
      // 1. 按下 101，按住期到来 102，松手合并后再点 101 → 严格打开 101
      queue.enqueue(buildInAppBannerCard(makeIncoming(-30, 101, 'first'), LABELS));
      const c1: InAppBannerCard | null = queue.visibleCard();
      expect(c1 !== null).assertTrue();
      const cId: number = c1 !== null ? c1.id : 0;
      queue.setHeld(true);
      queue.enqueue(buildInAppBannerCard(makeIncoming(-30, 102, 'second'), LABELS));
      queue.setHeld(false);
      const afterMerge: InAppBannerCard | null = queue.visibleCard();
      expect(afterMerge !== null && afterMerge.route.messageId === 102).assertTrue();
      const tapped = queue.tapActive(cId, 101);
      expect(tapped !== null && tapped.messageId === 101).assertTrue();

      // 2. 101+102 已合并，按住时撤回当前展示的 102 → 点击 102 被取消并刷新回 101
      clock.advance(15000);
      queue.enqueue(buildInAppBannerCard(makeIncoming(-31, 101, 'keep'), LABELS));
      queue.enqueue(buildInAppBannerCard(makeIncoming(-31, 102, 'gone'), LABELS));
      const c2: InAppBannerCard | null = queue.visibleCard();
      const cId2: number = c2 !== null ? c2.id : 0;
      queue.setHeld(true);
      queue.applyMessagesDeleted('slotA', -31, [102]);
      const cancelled = queue.tapActive(cId2, 102);
      expect(cancelled === null).assertTrue();
      const afterCancel: InAppBannerCard | null = queue.visibleCard();
      expect(afterCancel !== null && afterCancel.route.messageId === 101 && afterCancel.count === 1).assertTrue();

      // 3. 按住 101，缓冲收到 102 后撤回 102 → 松手后 102 绝不再出现
      queue.setHeld(true);
      queue.enqueue(buildInAppBannerCard(makeIncoming(-31, 103, 'buf-gone'), LABELS));
      queue.applyMessagesDeleted('slotA', -31, [103]);
      queue.setHeld(false);
      const afterBufDel: InAppBannerCard | null = queue.visibleCard();
      expect(afterBufDel !== null && afterBufDel.route.messageId === 101 && afterBufDel.count === 1).assertTrue();

      // 4. 剧透照片编辑配文绝不泄露明文，且保留群发信人前缀
      clock.advance(15000);
      const spoilerInc = makeIncoming(-32, 201, 'hidden', false, true);
      spoilerInc.spoilerOrProtected = true;
      queue.enqueue(buildInAppBannerCard(spoilerInc, LABELS));
      queue.applyMessageEdited('slotA', -32, 201, 'EDITED_SECRET', false, '照片');
      const afterEdit: InAppBannerCard | null = queue.visibleCard();
      expect(afterEdit !== null && afterEdit.body === '陈屿: 照片').assertTrue();

      // 5. 局部隐私脱敏不影响无关会话，且空槽硬清仍会通知宿主卸载退出动画
      queue.maskMatchingForPrivacy((c: InAppBannerCard): boolean => c.route.chatId === -999);
      const afterOtherMask: InAppBannerCard | null = queue.visibleCard();
      expect(afterOtherMask !== null && !afterOtherMask.isPrivateFallback).assertTrue();
      queue.maskMatchingForPrivacy((c: InAppBannerCard): boolean => c.route.chatId === -32);
      const afterSelfMask: InAppBannerCard | null = queue.visibleCard();
      expect(afterSelfMask !== null && afterSelfMask.isPrivateFallback).assertTrue();
      queue.clearAll(false);
      const beforeHard: number = hardClearCount;
      queue.clearAll(true);
      expect(hardClearCount).assertEqual(beforeHard + 1);
      expect(shown === null).assertTrue();
    });
  });

  describe('NotificationFilterAndTypedPresence', () => {
    it('keeps discussion-group messageTopicThread routed to normal chat detail instead of comments', 0, () => {
      const threadTopic: TdObject = { '@type': 'messageTopicThread', 'message_thread_id': 9001 };
      const msg: TdObject = { '@type': 'message', 'topic_id': threadTopic };
      const scope = extractMessageTopicScope(msg);
      expect(scope.threadRootId).assertEqual(0);
      expect(scope.rawThreadRootId).assertEqual(9001);
      expect(scope.scopeKey).assertEqual('chat');
    });

    it('detects text/caption textEntityTypeSpoiler and protected group flag', 0, () => {
      const spoilerType: TdObject = { '@type': 'textEntityTypeSpoiler' };
      const ent: TdObject = { '@type': 'textEntity', 'offset': 0, 'length': 6, 'type': spoilerType };
      const formatted: TdObject = { '@type': 'formattedText', 'text': 'SECRET', 'entities': [ent] };
      const textContent: TdObject = { '@type': 'messageText', 'text': formatted };
      const textMsg: TdObject = { '@type': 'message', 'content': textContent };
      expect(isSpoilerOrProtectedMessage(textMsg, false)).assertTrue();

      const photoContent: TdObject = { '@type': 'messagePhoto', 'caption': formatted };
      const photoMsg: TdObject = { '@type': 'message', 'content': photoContent };
      expect(isSpoilerOrProtectedMessage(photoMsg, false)).assertTrue();

      const plainText: TdObject = { '@type': 'formattedText', 'text': 'hello', 'entities': [] };
      const plainContent: TdObject = { '@type': 'messageText', 'text': plainText };
      const plainMsg: TdObject = { '@type': 'message', 'content': plainContent };
      expect(isSpoilerOrProtectedMessage(plainMsg, false)).assertFalse();
      expect(isSpoilerOrProtectedMessage(plainMsg, true)).assertTrue();
    });
    it('enforces disablePinned even when unmuted and keeps pin constrained by mute', 0, () => {
      const pinContent: TdObject = { '@type': 'messagePinMessage', 'message_id': 1 };
      const pinMsg: TdObject = { '@type': 'message', 'content': pinContent };
      expect(isPinnedNoticeMessage(pinMsg)).assertTrue();
      expect(shouldNotifyUnderSettings(pinMsg, false, false, true)).assertFalse();
      expect(shouldNotifyUnderSettings(pinMsg, false, false, false)).assertTrue();
      expect(shouldNotifyUnderSettings(pinMsg, true, false, false)).assertFalse();
    });

    it('isolates forum topics and negative directMessages topic IDs in scope presence', 0, () => {
      const dmTopic: TdObject = { '@type': 'messageTopicDirectMessages', 'direct_messages_chat_topic_id': -77 };
      const dmMsg: TdObject = { '@type': 'message', 'topic_id': dmTopic };
      const dmScope = extractMessageTopicScope(dmMsg);
      expect(dmScope.directMessagesTopicId).assertEqual(-77);
      expect(dmScope.scopeKey).assertEqual('direct:-77');

      showNoticeChat(11, 'slotA', -100, 'forum:10');
      expect(isVisibleNoticeScope('slotA', -100, 'forum:10')).assertTrue();
      expect(isVisibleNoticeScope('slotA', -100, 'forum:20')).assertFalse();
      hideNoticeChat(11);

      showNoticeListScope(12, 'slotA', -200, 'directInbox');
      expect(isVisibleNoticeListScope('slotA', -200, 'direct:-77')).assertTrue();
      expect(isVisibleNoticeListScope('slotA', -200, 'forum:10')).assertFalse();
      hideNoticeListScope(12);
    });
  });
}
