import { describe, expect, it } from '@ohos/hypium';
import {
  ACCENT_DEFAULT_DARK, BUBBLE_IN_DEFAULT_DARK, KEY_ACCENT_CUSTOM_ON, KEY_ACCENT_HEX,
  KEY_ACCENT_HEX_DARK, SYSTEM_PRIMARY_DARK, SYSTEM_PRIMARY_LIGHT,
  activePrimaryHex, hexOrDefault, modeKey, resolveBubbleColors
} from '../main/ets/util/appearance';
import { KEY_APP_DARK } from '../main/ets/util/theme';
import { AccentColorStore } from '../main/ets/store/AccentColorStore';
import { TdClient } from '../main/ets/tdkit/TdClient';
import { TdBridge, TdObject } from '../main/ets/tdkit/TdTypes';

class AccentFakeBridge implements TdBridge {
  onReceive: (json: string) => void = (): void => {};
  sent: TdObject[] = [];
  init(cb: (json: string) => void): void { this.onReceive = cb; }
  send(json: string): void {
    const req = JSON.parse(json) as TdObject;
    this.sent.push(req);
    const type = req['@type'] as string;
    const extra = req['@extra'] as string;
    if (type === 'getMe') {
      this.onReceive(JSON.stringify({
        '@type': 'user',
        '@extra': extra,
        'accent_color_id': 2,
        'profile_accent_color_id': 5,
        'background_custom_emoji_id': '999001',
        'profile_background_custom_emoji_id': '888002'
      }));
    } else {
      this.onReceive(JSON.stringify({ '@type': 'ok', '@extra': extra }));
    }
  }
}

class AccentFailGetMeBridge implements TdBridge {
  onReceive: (json: string) => void = (): void => {};
  sent: TdObject[] = [];
  init(cb: (json: string) => void): void { this.onReceive = cb; }
  send(json: string): void {
    const req = JSON.parse(json) as TdObject;
    this.sent.push(req);
    const extra = req['@extra'] as string;
    this.onReceive(JSON.stringify({
      '@type': 'error',
      '@extra': extra,
      'code': 500,
      'message': 'NETWORK_ERROR'
    }));
  }
}

export default function appearanceTest() {
  describe('appearance', () => {
    it('modeKey 深色加 Dark 后缀', 0, (): void => {
      expect(modeKey('accentHex', false)).assertEqual('accentHex');
      expect(modeKey('accentHex', true)).assertEqual('accentHexDark');
    });
    it('非法 hex 回落默认', 0, (): void => {
      expect(hexOrDefault(undefined, ACCENT_DEFAULT_DARK)).assertEqual('#57A8F2');
      expect(hexOrDefault('', ACCENT_DEFAULT_DARK)).assertEqual('#57A8F2');
      expect(hexOrDefault('#12345', BUBBLE_IN_DEFAULT_DARK)).assertEqual('#182533');
      expect(hexOrDefault('#abcdef', '#000000')).assertEqual('#ABCDEF');
    });
    it('按模式取气泡色并配文字色', 0, (): void => {
      const c = resolveBubbleColors(true, '#E1FFC7', '#2B5278', '#FFFFFF', '#182533');
      expect(c.out).assertEqual('#2B5278');
      expect(c.inn).assertEqual('#182533');
      expect(c.textOut).assertEqual('#FFFFFF');
      expect(c.textIn).assertEqual('#FFFFFF');
      const l = resolveBubbleColors(false, '#E1FFC7', '#2B5278', '#FFFFFF', '#182533');
      expect(l.out).assertEqual('#E1FFC7');
      expect(l.textIn).assertEqual('#000000');
    });
    it('activePrimaryHex 区分自定义开关与深浅系统主色', 0, (): void => {
      const prevOn = AppStorage.get<boolean>(KEY_ACCENT_CUSTOM_ON);
      const prevDark = AppStorage.get<boolean>(KEY_APP_DARK);
      const prevLight = AppStorage.get<string>(KEY_ACCENT_HEX);
      const prevDarkHex = AppStorage.get<string>(KEY_ACCENT_HEX_DARK);
      try {
        AppStorage.setOrCreate(KEY_ACCENT_CUSTOM_ON, false);
        AppStorage.setOrCreate(KEY_ACCENT_HEX, '#FF0000');
        AppStorage.setOrCreate(KEY_ACCENT_HEX_DARK, '#00FF00');
        AppStorage.setOrCreate(KEY_APP_DARK, false);
        expect(activePrimaryHex()).assertEqual(SYSTEM_PRIMARY_LIGHT);
        AppStorage.setOrCreate(KEY_APP_DARK, true);
        expect(activePrimaryHex()).assertEqual(SYSTEM_PRIMARY_DARK);
        AppStorage.setOrCreate(KEY_ACCENT_CUSTOM_ON, true);
        expect(activePrimaryHex()).assertEqual('#00FF00');
        AppStorage.setOrCreate(KEY_APP_DARK, false);
        expect(activePrimaryHex()).assertEqual('#FF0000');
      } finally {
        AppStorage.setOrCreate(KEY_ACCENT_CUSTOM_ON, prevOn ?? false);
        AppStorage.setOrCreate(KEY_APP_DARK, prevDark ?? false);
        AppStorage.setOrCreate(KEY_ACCENT_HEX, prevLight ?? '');
        AppStorage.setOrCreate(KEY_ACCENT_HEX_DARK, prevDarkHex ?? '');
      }
    });
    it('AccentColorStore 修改颜色保留原有自定义表情 ID', 0, async (): Promise<void> => {
      const bridge = new AccentFakeBridge();
      const client = new TdClient(bridge);
      client.start();
      const store = new AccentColorStore(client);
      await store.setNameAccentColor(3);
      const nameReq = bridge.sent.find((r: TdObject): boolean => r['@type'] === 'setAccentColor');
      expect(nameReq !== undefined).assertTrue();
      expect(nameReq!['background_custom_emoji_id'] as string).assertEqual('999001');
      await store.setProfileAccentColor(4);
      const profReq = bridge.sent.find((r: TdObject): boolean => r['@type'] === 'setProfileAccentColor');
      expect(profReq !== undefined).assertTrue();
      expect(profReq!['profile_background_custom_emoji_id'] as string).assertEqual('888002');
    });
    it('P1-05 getMe 失败时拒绝提交账号颜色以免覆盖自定义表情 ID', 0, async (): Promise<void> => {
      const bridge = new AccentFailGetMeBridge();
      const client = new TdClient(bridge);
      client.start();
      const store = new AccentColorStore(client);
      let nameRejected: boolean = false;
      try {
        await store.setNameAccentColor(3);
      } catch (_e) {
        nameRejected = true;
      }
      expect(nameRejected).assertTrue();
      let profRejected: boolean = false;
      try {
        await store.setProfileAccentColor(4);
      } catch (_e) {
        profRejected = true;
      }
      expect(profRejected).assertTrue();
      expect(store.hasLoadedEmojiIds()).assertFalse();
      expect(bridge.sent.find((r: TdObject): boolean => r['@type'] === 'setAccentColor') === undefined).assertTrue();
      expect(bridge.sent.find((r: TdObject): boolean => r['@type'] === 'setProfileAccentColor') === undefined).assertTrue();
    });
  });
}
