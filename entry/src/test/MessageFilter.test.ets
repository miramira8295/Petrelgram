import { describe, expect, it } from '@ohos/hypium';
import {
  CompiledChatFilter, FilterableMessage, MAX_FILTER_AUTO_BACKFILL, MessageFilterConfig,
  MessageFilterRule, RuleUpdateResult, applyRuleUpdate,
  compileFilterForChat, messageMatchesFilter, normalizeUsernamePattern,
  parseMessageFilterConfig, serializeMessageFilterConfig, shouldAutoBackfillFilteredPage,
  validateFilterPattern
} from '../main/ets/util/messageFilter';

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
  });
}
