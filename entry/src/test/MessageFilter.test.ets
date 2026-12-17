import { describe, expect, it } from '@ohos/hypium';
import {
  CompiledChatFilter, EffectiveReadTarget, FilterableMessage, MAX_FILTER_AUTO_BACKFILL, MessageFilterConfig,
  MessageFilterRule, ReadWatermarkCandidate, RuleUpdateResult, applyRuleUpdate,
  compileFilterForChat, isFilterableChatKind, messageMatchesFilter, normalizeUsernamePattern,
  parseMessageFilterConfig, resolveEffectiveReadTarget, serializeMessageFilterConfig,
  shouldAutoBackfillFilteredPage, validateFilterPattern
} from '../main/ets/util/messageFilter';
import {
  FilteredHistoryAnalysis, FilteredHistoryItem, analyzeFilteredChatHistory,
  computeFilteredUnreadCount, extractFilterableFromTdMessage, shouldSilentReadLiveBlocked
} from '../main/ets/util/chatFilterState';
import { TdObject } from '../main/ets/tdkit/TdTypes';

function sampleMsg(
  senderUserId: number, senderName: string, senderUsernames: string[],
  text: string, caption: string = '', isOutgoing: boolean = false, isService: boolean = false
): FilterableMessage {
  return {
    isOutgoing,
    isService,
    senderUserId,
    senderName,
    senderUsernames,
    text,
    caption,
    forwardFrom: '',
    linkPreviewTitle: ''
  };
}

export default function messageFilterTest(): void {
  describe('messageFilter', (): void => {
    it('用户名规范化与正则校验', 0, (): void => {
      expect(normalizeUsernamePattern(' @SpamBot ')).assertEqual('spambot');
      expect(normalizeUsernamePattern('Alice_01')).assertEqual('alice_01');
      expect(validateFilterPattern('keyword', 'contains', '广告')).assertTrue();
      expect(validateFilterPattern('keyword', 'regex', '优惠[0-9]+')).assertTrue();
      expect(validateFilterPattern('keyword', 'regex', '[未闭合正则')).assertFalse();
      expect(validateFilterPattern('user', 'exact', '@')).assertFalse();
    });

    it('按用户名 / userId / 昵称 / 关键字拦截，且永不拦截自己与服务消息', 0, (): void => {
      const cfg: MessageFilterConfig = {
        enabled: true,
        disabledGlobalChatIds: [],
        rules: [
          { id: '1', enabled: true, chatId: 0, field: 'user', mode: 'exact', pattern: '@ad_bot', userId: 9001 },
          { id: '2', enabled: true, chatId: 0, field: 'nickname', mode: 'contains', pattern: '代购' },
          { id: '3', enabled: true, chatId: -1001, field: 'keyword', mode: 'contains', pattern: '加微信' },
          { id: '4', enabled: true, chatId: -1001, field: 'keyword', mode: 'regex', pattern: '返利\\d+元' }
        ]
      };
      const compiled: CompiledChatFilter | null = compileFilterForChat(cfg, -1001);
      expect(compiled !== null).assertTrue();
      expect(messageMatchesFilter(sampleMsg(9001, '普通人', [], 'hi'), compiled)).assertTrue();
      expect(messageMatchesFilter(sampleMsg(123, '普通人', ['AD_Bot'], 'hi'), compiled)).assertTrue();
      expect(messageMatchesFilter(sampleMsg(124, '日本代购小王', [], '你好'), compiled)).assertTrue();
      expect(messageMatchesFilter(sampleMsg(125, '路人', [], '详情请加微信了解'), compiled)).assertTrue();
      expect(messageMatchesFilter(sampleMsg(126, '路人', [], '', '下单返利50元'), compiled)).assertTrue();
      expect(messageMatchesFilter(sampleMsg(127, '路人', [], '正常讨论技术'), compiled)).assertFalse();
      // 自己发的消息与系统服务消息永不拦截
      expect(messageMatchesFilter(sampleMsg(9001, '代购', ['ad_bot'], '加微信', '', true, false), compiled)).assertFalse();
      expect(messageMatchesFilter(sampleMsg(9001, '代购', ['ad_bot'], '加微信', '', false, true), compiled)).assertFalse();
    });

    it('单群白名单停用全局规则与空规则 O(1) 返回 null', 0, (): void => {
      const cfg: MessageFilterConfig = {
        enabled: true,
        disabledGlobalChatIds: [-1002],
        rules: [
          { id: '1', enabled: true, chatId: 0, field: 'keyword', mode: 'contains', pattern: '广告' },
          { id: '2', enabled: true, chatId: -1003, field: 'keyword', mode: 'contains', pattern: '刷屏' }
        ]
      };
      expect(compileFilterForChat(cfg, -1002) === null).assertTrue();
      expect(compileFilterForChat(cfg, -1001) !== null).assertTrue();
      expect(compileFilterForChat({ enabled: false, disabledGlobalChatIds: [], rules: cfg.rules }, -1001) === null).assertTrue();
    });

    it('配置序列化往返与坏数据容错', 0, (): void => {
      const cfg: MessageFilterConfig = {
        enabled: true,
        disabledGlobalChatIds: [-10099],
        rules: [
          { id: 'r1', enabled: true, chatId: -1001, field: 'user', mode: 'exact', pattern: 'bot1', userId: 77, note: '广告机器人' }
        ]
      };
      const restored: MessageFilterConfig = parseMessageFilterConfig(serializeMessageFilterConfig(cfg));
      expect(restored.enabled).assertTrue();
      expect(restored.disabledGlobalChatIds.length).assertEqual(1);
      expect(restored.rules.length).assertEqual(1);
      expect(restored.rules[0].userId).assertEqual(77);
      expect(restored.rules[0].note).assertEqual('广告机器人');

      const bad: MessageFilterConfig = parseMessageFilterConfig('{bad json');
      expect(bad.rules.length).assertEqual(0);
    });

    it('整页被拦截时的自动补页上限保护', 0, (): void => {
      expect(shouldAutoBackfillFilteredPage(true, 30, 0, 0, true, 0)).assertTrue();
      expect(shouldAutoBackfillFilteredPage(true, 30, 10, 10, true, 0)).assertFalse();
      expect(shouldAutoBackfillFilteredPage(false, 30, 12, 0, true, 1)).assertTrue();
      expect(shouldAutoBackfillFilteredPage(false, 30, 12, 2, true, 1)).assertFalse();
      expect(shouldAutoBackfillFilteredPage(false, 30, 12, 0, true, MAX_FILTER_AUTO_BACKFILL)).assertFalse();
      expect(shouldAutoBackfillFilteredPage(false, 30, 12, 0, false, 0)).assertFalse();
    });

    it('编辑规则：原地更新、保留开关与顺序、重编译生效', 0, (): void => {
      const initial: MessageFilterRule[] = [
        { id: 'r1', enabled: true, chatId: 0, field: 'keyword', mode: 'contains', pattern: '广告' },
        { id: 'r2', enabled: false, chatId: -1001, field: 'nickname', mode: 'exact', pattern: '刷屏号', note: '旧备注' }
      ];
      const res: RuleUpdateResult = applyRuleUpdate(initial, 'r1', 'keyword', 'regex', '优惠\\d+元', '促销正则');
      expect(res.status).assertEqual('ok');
      expect(res.rules.length).assertEqual(2);
      expect(res.rules[0].id).assertEqual('r1');
      expect(res.rules[0].enabled).assertTrue();
      expect(res.rules[0].chatId).assertEqual(0);
      expect(res.rules[0].mode).assertEqual('regex');
      expect(res.rules[0].pattern).assertEqual('优惠\\d+元');
      expect(res.rules[0].note).assertEqual('促销正则');

      // 修改已关闭规则时保留 enabled=false 与顺序
      const res2: RuleUpdateResult = applyRuleUpdate(res.rules, 'r2', 'user', 'contains', ' @Spam_Bot ', '');
      expect(res2.status).assertEqual('ok');
      expect(res2.rules[1].id).assertEqual('r2');
      expect(res2.rules[1].enabled).assertFalse();
      expect(res2.rules[1].field).assertEqual('user');
      expect(res2.rules[1].mode).assertEqual('exact');
      expect(res2.rules[1].pattern).assertEqual('spam_bot');
      expect(res2.rules[1].note === undefined).assertTrue();

      const compiled: CompiledChatFilter | null = compileFilterForChat(
        { enabled: true, disabledGlobalChatIds: [], rules: res2.rules }, -1001);
      expect(compiled !== null).assertTrue();
      expect(messageMatchesFilter(sampleMsg(1, '路人', [], '今日优惠50元'), compiled)).assertTrue();
      expect(messageMatchesFilter(sampleMsg(1, '路人', [], '普通广告词'), compiled)).assertFalse();
    });

    it('编辑规则：非法输入、重复规则与不存在 ID 校验', 0, (): void => {
      const rules: MessageFilterRule[] = [
        { id: 'r1', enabled: true, chatId: 0, field: 'keyword', mode: 'contains', pattern: '广告' },
        { id: 'r2', enabled: true, chatId: 0, field: 'keyword', mode: 'contains', pattern: '刷屏' },
        { id: 'r3', enabled: true, chatId: -1001, field: 'keyword', mode: 'contains', pattern: '刷屏' }
      ];
      expect(applyRuleUpdate(rules, 'missing', 'keyword', 'contains', '测试').status).assertEqual('not_found');
      expect(applyRuleUpdate(rules, 'r1', 'keyword', 'contains', '   ').status).assertEqual('invalid');
      expect(applyRuleUpdate(rules, 'r1', 'keyword', 'regex', '[未闭合').status).assertEqual('invalid');
      // 同作用域改为与另一条完全相同 -> duplicate
      expect(applyRuleUpdate(rules, 'r1', 'keyword', 'contains', '刷屏').status).assertEqual('duplicate');
      // 同条自身更新备注或大小写不判重复；不同模式或不同作用域也不判重复
      expect(applyRuleUpdate(rules, 'r1', 'keyword', 'contains', '广告', '备注').status).assertEqual('ok');
      expect(applyRuleUpdate(rules, 'r1', 'keyword', 'exact', '刷屏').status).assertEqual('ok');
      expect(applyRuleUpdate(rules, 'r3', 'keyword', 'contains', '广告').status).assertEqual('ok');
    });

    it('编辑规则：快捷拦截 userId 规则的保留与解绑语义', 0, (): void => {
      const rules: MessageFilterRule[] = [
        { id: 'u1', enabled: true, chatId: -1001, field: 'user', mode: 'exact', pattern: '', userId: 9001, note: '张三' },
        { id: 'u2', enabled: true, chatId: -1001, field: 'user', mode: 'exact', pattern: 'oldbot', userId: 9002, note: '旧机器人' }
      ];
      // 纯 userId 规则仅改备注：允许 pattern 为空并保留 userId
      const keepRes: RuleUpdateResult = applyRuleUpdate(rules, 'u1', 'user', 'exact', '', '刷屏小号');
      expect(keepRes.status).assertEqual('ok');
      expect(keepRes.rules[0].userId).assertEqual(9001);
      expect(keepRes.rules[0].note).assertEqual('刷屏小号');

      // 改了用户名：解绑原 userId，不再静默拦截旧发送者
      const rebindRes: RuleUpdateResult = applyRuleUpdate(keepRes.rules, 'u2', 'user', 'exact', '@NewBot');
      expect(rebindRes.status).assertEqual('ok');
      expect(rebindRes.rules[1].pattern).assertEqual('newbot');
      expect(rebindRes.rules[1].userId === undefined).assertTrue();
      expect(rebindRes.rules[1].note === undefined).assertTrue();

      const compiled: CompiledChatFilter | null = compileFilterForChat(
        { enabled: true, disabledGlobalChatIds: [], rules: rebindRes.rules }, -1001);
      expect(compiled !== null).assertTrue();
      expect(messageMatchesFilter(sampleMsg(9001, '改名了', [], 'hi'), compiled)).assertTrue();
      expect(messageMatchesFilter(sampleMsg(9002, '旧号', ['someone'], 'hi'), compiled)).assertFalse();
      expect(messageMatchesFilter(sampleMsg(9999, '新号', ['NewBot'], 'hi'), compiled)).assertTrue();

      // 切换为关键字字段同样解绑 userId
      const switchRes: RuleUpdateResult = applyRuleUpdate(rebindRes.rules, 'u1', 'keyword', 'contains', '代购');
      expect(switchRes.status).assertEqual('ok');
      expect(switchRes.rules[0].field).assertEqual('keyword');
      expect(switchRes.rules[0].userId === undefined).assertTrue();
      expect(switchRes.rules[0].note === undefined).assertTrue();
    });

    it('isFilterableChatKind 仅允许群组与频道', 0, (): void => {
      expect(isFilterableChatKind('basicGroup')).assertTrue();
      expect(isFilterableChatKind('supergroup')).assertTrue();
      expect(isFilterableChatKind('channel')).assertTrue();
      expect(isFilterableChatKind('private')).assertFalse();
      expect(isFilterableChatKind('secret')).assertFalse();
    });

    it('resolveEffectiveReadTarget 跨被拦截尾部与 @提及推进已读水位，不越过下一条正常消息', 0, (): void => {
      const items: ReadWatermarkCandidate[] = [
        { id: 10, blocked: true, containsUnreadMention: true },
        { id: 20, blocked: false, containsUnreadMention: false },
        { id: 30, blocked: true, containsUnreadMention: true },
        { id: 40, blocked: true, containsUnreadMention: false },
        { id: 50, blocked: false, containsUnreadMention: true }
      ];
      // 停在中间可见消息 20：吞并紧邻其后的 30/40 与前置未读提及 10，但不越过未看可见消息 50
      const mid: EffectiveReadTarget = resolveEffectiveReadTarget(items, 20, false);
      expect(mid.readThroughId).assertEqual(40);
      expect(mid.blockedMentionIds.length).assertEqual(2);
      expect(mid.blockedMentionIds[0]).assertEqual(10);
      expect(mid.blockedMentionIds[1]).assertEqual(30);

      // 无被拦截后续：原样停在 50（只收集被拦截的未读提及 10 与 30）
      const tail: EffectiveReadTarget = resolveEffectiveReadTarget(items, 50, true);
      expect(tail.readThroughId).assertEqual(50);
      expect(tail.blockedMentionIds.length).assertEqual(2);
      expect(tail.blockedMentionIds[0]).assertEqual(10);
      expect(tail.blockedMentionIds[1]).assertEqual(30);

      // 尾部连续被拦截消息：读到最后一条 80
      const trailing: EffectiveReadTarget = resolveEffectiveReadTarget([
        { id: 60, blocked: false, containsUnreadMention: false },
        { id: 70, blocked: true, containsUnreadMention: true },
        { id: 80, blocked: true, containsUnreadMention: false }
      ], 60, true);
      expect(trailing.readThroughId).assertEqual(80);
      expect(trailing.blockedMentionIds.length).assertEqual(1);
      expect(trailing.blockedMentionIds[0]).assertEqual(70);

      // 整段可见列表都被拦截：仅处于实时尾部时才推进到末尾
      const allBlocked: ReadWatermarkCandidate[] = [
        { id: 90, blocked: true, containsUnreadMention: false },
        { id: 100, blocked: true, containsUnreadMention: true }
      ];
      expect(resolveEffectiveReadTarget(allBlocked, 0, false).readThroughId).assertEqual(0);
      const allTail: EffectiveReadTarget = resolveEffectiveReadTarget(allBlocked, 0, true);
      expect(allTail.readThroughId).assertEqual(100);
      expect(allTail.blockedMentionIds[0]).assertEqual(100);
    });

    it('extractFilterableFromTdMessage 提取文本、媒体配文、转发与链接预览并豁免服务消息', 0, (): void => {
      const textSender: TdObject = { '@type': 'messageSenderUser', 'user_id': 88 };
      const textBody: TdObject = { '@type': 'formattedText', 'text': '你好广告' };
      const textContent: TdObject = { '@type': 'messageText', 'text': textBody };
      const textOrigin: TdObject = { '@type': 'messageOriginUser', 'sender_name': '推销号' };
      const textFwd: TdObject = { '@type': 'messageForwardInfo', 'origin': textOrigin };
      const textMsg: TdObject = {
        '@type': 'message',
        'is_outgoing': false,
        'sender_id': textSender,
        'content': textContent,
        'forward_info': textFwd
      };
      const parsedText: FilterableMessage | null = extractFilterableFromTdMessage(textMsg, '路人', ['aduser']);
      expect(parsedText !== null).assertTrue();
      expect(parsedText!.isOutgoing).assertFalse();
      expect(parsedText!.isService).assertFalse();
      expect(parsedText!.senderUserId).assertEqual(88);
      expect(parsedText!.text).assertEqual('你好广告');
      expect(parsedText!.forwardFrom).assertEqual('推销号');

      const photoSender: TdObject = { '@type': 'messageSenderUser', 'user_id': 89 };
      const photoCaption: TdObject = { '@type': 'formattedText', 'text': '带图配文' };
      const linkPreview: TdObject = { '@type': 'linkPreview', 'title': '落地页标题' };
      const photoContent: TdObject = {
        '@type': 'messagePhoto',
        'caption': photoCaption,
        'link_preview': linkPreview
      };
      const photoMsg: TdObject = {
        '@type': 'message',
        'is_outgoing': false,
        'sender_id': photoSender,
        'content': photoContent
      };
      const parsedPhoto: FilterableMessage | null = extractFilterableFromTdMessage(photoMsg, '昵称', []);
      expect(parsedPhoto!.caption).assertEqual('带图配文');
      expect(parsedPhoto!.linkPreviewTitle).assertEqual('落地页标题');

      const svcSender: TdObject = { '@type': 'messageSenderUser', 'user_id': 90 };
      const svcContent: TdObject = { '@type': 'messagePinMessage', 'message_id': 1 };
      const svcMsg: TdObject = {
        '@type': 'message',
        'is_outgoing': false,
        'sender_id': svcSender,
        'content': svcContent
      };
      expect(extractFilterableFromTdMessage(svcMsg, '管理员', [])!.isService).assertTrue();
    });

    it('analyzeFilteredChatHistory 区分纯拦截静默已读与混合未读，并选出最近正常预览', 0, (): void => {
      const pureBlocked: FilteredHistoryItem[] = [
        { id: 300, isOutgoing: false, blocked: true, containsUnreadMention: true },
        { id: 200, isOutgoing: false, blocked: true, containsUnreadMention: false },
        { id: 100, isOutgoing: false, blocked: false, containsUnreadMention: false }
      ];
      const pureRes: FilteredHistoryAnalysis = analyzeFilteredChatHistory(pureBlocked, 100, 2, 30);
      expect(pureRes.firstNormalIndex).assertEqual(2);
      expect(pureRes.reachedReadWatermark).assertTrue();
      expect(pureRes.normalUnreadCount).assertEqual(0);
      expect(pureRes.blockedUnreadIds.length).assertEqual(2);
      expect(pureRes.maxBlockedUnreadId).assertEqual(300);
      expect(pureRes.blockedUnreadMentionIds[0]).assertEqual(300);
      expect(pureRes.canSilentRead).assertTrue();

      const mixed: FilteredHistoryItem[] = [
        { id: 300, isOutgoing: false, blocked: true, containsUnreadMention: false },
        { id: 200, isOutgoing: false, blocked: false, containsUnreadMention: false },
        { id: 100, isOutgoing: false, blocked: false, containsUnreadMention: false }
      ];
      const mixedRes: FilteredHistoryAnalysis = analyzeFilteredChatHistory(mixed, 100, 2, 30);
      expect(mixedRes.firstNormalIndex).assertEqual(1);
      expect(mixedRes.normalUnreadCount).assertEqual(1);
      expect(mixedRes.canSilentRead).assertFalse();

      // 未见到已读水位（超过整页）或还有页外未读（论坛其它话题）时绝不静默已读
      const truncated: FilteredHistoryItem[] = [
        { id: 500, isOutgoing: false, blocked: true, containsUnreadMention: false },
        { id: 400, isOutgoing: false, blocked: true, containsUnreadMention: false }
      ];
      expect(analyzeFilteredChatHistory(truncated, 100, 2, 2).canSilentRead).assertFalse();
      expect(analyzeFilteredChatHistory(pureBlocked, 100, 5, 30).canSilentRead).assertFalse();
    });

    it('computeFilteredUnreadCount 与 shouldSilentReadLiveBlocked 混合未读扣减及实时静默判定', 0, (): void => {
      expect(computeFilteredUnreadCount(3, 2, 1)).assertEqual(1);
      expect(computeFilteredUnreadCount(2, 5, 1)).assertEqual(1);
      expect(computeFilteredUnreadCount(2, 2, 0)).assertEqual(0);
      expect(computeFilteredUnreadCount(0, 1, 0)).assertEqual(0);

      expect(shouldSilentReadLiveBlocked(0, 100, 100, 100, 200)).assertTrue();
      expect(shouldSilentReadLiveBlocked(1, 100, 150, 150, 200)).assertFalse();
      expect(shouldSilentReadLiveBlocked(0, 100, 100, 150, 200)).assertFalse();
      expect(shouldSilentReadLiveBlocked(0, 200, 200, 200, 200)).assertFalse();
    });
  });
}
