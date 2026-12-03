import { describe, expect, it } from '@ohos/hypium';
import { TdObject } from '../main/ets/tdkit/TdTypes';
import { customEmojiIdOfStatus, emojiStatusExpirationOf } from '../main/ets/util/emojiStatus';
import {
  EMPTY_SENDER_STATUS_BADGE, SenderBadgeKind, SenderStatusBadge,
  customEmojiStatusAssetFor, publishCustomEmojiStatusAsset, publishSenderStatusMeta,
  resetSenderStatusChannel, resolveSenderStatusMeta, senderStatusBadgeFor,
  senderStatusKindFor, subscribeSenderStatus
} from '../main/ets/util/senderStatusChannel';
import { DrawnSenderStatusBinding } from '../main/ets/util/drawnSenderStatusBinding';
import {
  MAX_ANIMATED_STATUS_TRACKS, canAnimateSenderStatus,
  selectActiveStatusTrackKeys, senderStatusAnimationKey
} from '../main/ets/util/senderStatusAnimationPolicy';

export default function senderStatusChannelTest(): void {
  describe('senderStatusChannel', (): void => {
    it('解析新旧 TDLib 形状与升级礼物 emoji_status 及过期时间', 0, (): void => {
      const legacy: TdObject = { '@type': 'emojiStatus' };
      legacy['custom_emoji_id'] = '5368324170671202286';
      legacy['expiration_date'] = 1900000000;
      expect(customEmojiIdOfStatus(legacy)).assertEqual('5368324170671202286');
      expect(emojiStatusExpirationOf(legacy)).assertEqual(1900000000);

      const nestedType: TdObject = { '@type': 'emojiStatusTypeCustomEmoji' };
      nestedType['custom_emoji_id'] = '123456789';
      const modern: TdObject = { '@type': 'emojiStatus' };
      modern['type'] = nestedType;
      expect(customEmojiIdOfStatus(modern)).assertEqual('123456789');
      expect(emojiStatusExpirationOf(modern)).assertEqual(0);

      const giftType: TdObject = { '@type': 'emojiStatusTypeUpgradedGift' };
      giftType['model_custom_emoji_id'] = '99887766';
      const giftStatus: TdObject = { '@type': 'emojiStatus' };
      giftStatus['type'] = giftType;
      expect(customEmojiIdOfStatus(giftStatus)).assertEqual('99887766');
    });

    it('元数据决策：自定义表情优先、过期回落 Premium 星标、注销账号不展示', 0, (): void => {
      expect(resolveSenderStatusMeta(false, false, '', 0, 1000).kind).assertEqual('');
      expect(resolveSenderStatusMeta(false, true, '', 0, 1000).kind).assertEqual('star');
      const active = resolveSenderStatusMeta(false, true, '555', 2000, 1000);
      expect(active.kind).assertEqual('emoji');
      expect(active.customEmojiId).assertEqual('555');
      // 过期后回落到 Premium 星标
      expect(resolveSenderStatusMeta(false, true, '555', 900, 1000).kind).assertEqual('star');
      // 非会员的过期状态回落为空
      expect(resolveSenderStatusMeta(false, false, '555', 900, 1000).kind).assertEqual('');
      // 注销账号一律不展示
      expect(resolveSenderStatusMeta(true, true, '555', 0, 1000).kind).assertEqual('');
    });

    it('反向索引仅通知受影响用户，资源复用且切换表情不泄漏旧桶', 0, (): void => {
      resetSenderStatusChannel();
      const events1: SenderStatusBadge[] = [];
      const events2: SenderStatusBadge[] = [];
      const events3: SenderStatusBadge[] = [];
      const u1 = subscribeSenderStatus(101, (b: SenderStatusBadge): void => { events1.push(b); });
      const u2 = subscribeSenderStatus(102, (b: SenderStatusBadge): void => { events2.push(b); });
      const u3 = subscribeSenderStatus(103, (b: SenderStatusBadge): void => { events3.push(b); });

      publishSenderStatusMeta(101, false, true, 'ce_cat', 0, 1000);
      publishSenderStatusMeta(102, false, true, 'ce_cat', 0, 1000);
      publishSenderStatusMeta(103, false, true, '', 0, 1000);
      expect(events1.length).assertEqual(1);
      expect(events1[0].kind).assertEqual('emoji');
      expect(events1[0].path).assertEqual('');
      expect(events3.length).assertEqual(1);
      expect(events3[0].kind).assertEqual('star');

      // 自定义表情位图到位：只通知 101 和 102，不惊动 103
      publishCustomEmojiStatusAsset('ce_cat', '/cache/cat.webp', false, '🐱');
      expect(events1.length).assertEqual(2);
      expect(events1[1].path).assertEqual('/cache/cat.webp');
      expect(events2.length).assertEqual(2);
      expect(events2[1].path).assertEqual('/cache/cat.webp');
      expect(events3.length).assertEqual(1);

      // 新用户直接使用同一表情：同步命中已缓存路径
      publishSenderStatusMeta(104, false, true, 'ce_cat', 0, 1000);
      expect(senderStatusBadgeFor(104).path).assertEqual('/cache/cat.webp');
      expect(customEmojiStatusAssetFor('ce_cat')?.fallbackEmoji).assertEqual('🐱');

      // 101 切换到新表情后，旧表情再更新不再通知 101
      publishSenderStatusMeta(101, false, true, 'ce_app', 0, 1000);
      const before = events1.length;
      publishCustomEmojiStatusAsset('ce_cat', '/cache/cat_v2.webp', true, '🐱');
      expect(events1.length).assertEqual(before);
      expect(events2[events2.length - 1].path).assertEqual('/cache/cat_v2.webp');
      expect(events2[events2.length - 1].repaint).assertTrue();

      // 开关关闭时 senderStatusKindFor 返回空
      expect(senderStatusKindFor(103, true)).assertEqual('star');
      expect(senderStatusKindFor(103, false)).assertEqual('');

      u1(); u2(); u3();
      resetSenderStatusChannel();
      expect(senderStatusBadgeFor(101).kind).assertEqual(EMPTY_SENDER_STATUS_BADGE.kind);
    });

    it('DrawnSenderStatusBinding 仅在 kind 变化时回调，位图到位零重排', 0, (): void => {
      resetSenderStatusChannel();
      publishSenderStatusMeta(201, false, true, 'ce_1', 0, 1000);
      const binding = new DrawnSenderStatusBinding();
      const changes: SenderBadgeKind[] = [];
      const initial: SenderBadgeKind = binding.attach(201, (k: SenderBadgeKind): void => { changes.push(k); });
      expect(initial).assertEqual('emoji');

      // 图片下载完成不改变 kind：不触发任何布局回调
      publishCustomEmojiStatusAsset('ce_1', '/cache/ce_1.webp', false, '🔥');
      expect(changes.length).assertEqual(0);

      // 换一个自定义表情也不改变 kind：同样零布局回调
      publishSenderStatusMeta(201, false, true, 'ce_2', 0, 1000);
      expect(changes.length).assertEqual(0);

      // 清掉表情退回 Premium 星标：kind 从 emoji -> star，触发一次布局更新
      publishSenderStatusMeta(201, false, true, '', 0, 1000);
      expect(changes.length).assertEqual(1);
      expect(changes[0]).assertEqual('star');

      // 退订后不再回调
      binding.detach();
      publishSenderStatusMeta(201, false, false, '', 0, 1000);
      expect(changes.length).assertEqual(1);
      resetSenderStatusChannel();
    });

    it('通道透传动态表情源字段且补全动画文件不触发 kind 变化', 0, (): void => {
      resetSenderStatusChannel();
      publishSenderStatusMeta(301, false, true, 'ce_sparkle', 0, 1000);
      const binding = new DrawnSenderStatusBinding();
      const kindChanges: SenderBadgeKind[] = [];
      binding.attach(301, (k: SenderBadgeKind): void => { kindChanges.push(k); });

      const badges: SenderStatusBadge[] = [];
      const unsub = subscribeSenderStatus(301, (b: SenderStatusBadge): void => { badges.push(b); });

      // 阶段 1：先到静态缩略图
      publishCustomEmojiStatusAsset('ce_sparkle', '/cache/sparkle.webp', false, '✨');
      expect(badges.length).assertEqual(1);
      expect(badges[0].path).assertEqual('/cache/sparkle.webp');
      expect(badges[0].animPath).assertEqual('');
      expect(badges[0].animFormat).assertEqual('');

      // 阶段 2：补齐 TGS 动图源，订阅方收到完整资产，布局 kind 零变更
      publishCustomEmojiStatusAsset('ce_sparkle', '/cache/sparkle.webp', false, '✨',
        '/cache/sparkle.tgs', 'tgs', '');
      expect(badges.length).assertEqual(2);
      expect(badges[1].animPath).assertEqual('/cache/sparkle.tgs');
      expect(badges[1].animFormat).assertEqual('tgs');
      expect(kindChanges.length).assertEqual(0);

      // WebM 命中盘上帧缓存：animPath 为空但 animUid 非空即可开播
      publishCustomEmojiStatusAsset('ce_webm', '/cache/w.webp', true, '🔥', '', 'webm', 'uid_w1');
      publishSenderStatusMeta(302, false, true, 'ce_webm', 0, 1000);
      const b302 = senderStatusBadgeFor(302);
      expect(b302.animFormat).assertEqual('webm');
      expect(b302.animUid).assertEqual('uid_w1');
      expect(b302.repaint).assertTrue();

      unsub();
      binding.detach();
      resetSenderStatusChannel();
    });

    it('动态表情动画策略：键校验、总闸门控与并发名额优先保活补位', 0, (): void => {
      expect(senderStatusAnimationKey('', 'tgs', '/a.tgs', '')).assertEqual('');
      expect(senderStatusAnimationKey('123', 'webp', '/a.webp', '')).assertEqual('');
      expect(senderStatusAnimationKey('123', 'tgs', '', '')).assertEqual('');
      expect(senderStatusAnimationKey('123', 'tgs', '/a.tgs', '')).assertEqual('123|tgs|/a.tgs|');
      expect(senderStatusAnimationKey('123', 'webm', '', '')).assertEqual('');
      expect(senderStatusAnimationKey('123', 'webm', '', 'u1')).assertEqual('123|webm||u1');

      expect(canAnimateSenderStatus(false, false, false, true)).assertTrue();
      expect(canAnimateSenderStatus(true, false, false, true)).assertFalse();
      expect(canAnimateSenderStatus(false, true, false, true)).assertFalse();
      expect(canAnimateSenderStatus(false, false, true, true)).assertFalse();
      expect(canAnimateSenderStatus(false, false, false, false)).assertFalse();

      // 8 轨预算：超过上限按序截断，已有活跃轨道优先保活，离屏空出名额后自动补位
      expect(MAX_ANIMATED_STATUS_TRACKS).assertEqual(8);
      const allKeys: string[] = ['k1', 'k2', 'k3', 'k4', 'k5', 'k6', 'k7', 'k8', 'k9', 'k10'];
      const first: Set<string> = selectActiveStatusTrackKeys(allKeys, new Set<string>(), 3);
      expect(Array.from(first).join(',')).assertEqual('k1,k2,k3');

      // k1 离开后，k2/k3 保活，k4 自动补位
      const afterLeave: Set<string> = selectActiveStatusTrackKeys(
        ['k4', 'k5', 'k2', 'k3'], first, 3);
      expect(afterLeave.has('k2')).assertTrue();
      expect(afterLeave.has('k3')).assertTrue();
      expect(afterLeave.has('k4')).assertTrue();
      expect(afterLeave.has('k5')).assertFalse();
    });
  });
}
