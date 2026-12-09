import { describe, expect, it } from '@ohos/hypium';
import {
  defaultSendByEnterForDevice, isRightClickContextTrigger, shouldSuppressTouchFollow
} from '../main/ets/util/mouseInteraction';

export default function mouseInteractionTest(): void {
  describe('MouseInteraction', () => {
    it('仅鼠标右键抬起时触发上下文菜单', 0, (): void => {
      expect(isRightClickContextTrigger(true, true)).assertTrue();
      expect(isRightClickContextTrigger(true, false)).assertFalse();
      expect(isRightClickContextTrigger(false, true)).assertFalse();
      expect(isRightClickContextTrigger(false, false)).assertFalse();
    });

    it('鼠标事件抑制按压跟手偏移，触控保持放行', 0, (): void => {
      expect(shouldSuppressTouchFollow(true)).assertTrue();
      expect(shouldSuppressTouchFollow(false)).assertFalse();
    });

    it('仅 2in1 默认开启回车发送，手机与平板默认关闭', 0, (): void => {
      expect(defaultSendByEnterForDevice('2in1')).assertTrue();
      expect(defaultSendByEnterForDevice('phone')).assertFalse();
      expect(defaultSendByEnterForDevice('tablet')).assertFalse();
      expect(defaultSendByEnterForDevice('')).assertFalse();
    });
  });
}
