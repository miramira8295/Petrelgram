import { DEBUG_DRAWN_KEYS } from '../main/ets/util/debugDrawnRenderer';
import { describe, expect, it } from '@ohos/hypium';
import {
  chatEnv, mirrorChatEnvKey, mirroredChatEnvKeys, seedChatEnvFromStorage
} from '../main/ets/util/chatEnvMirror';
import {
  KEY_TEXT_SIZE, KEY_BUBBLE_RADIUS, KEY_REDUCE_ANIM, KEY_POWER_ACTIVE,
  KEY_POWER_CHAT_EFFECTS, KEY_POWER_EFFECT_MESSAGE, KEY_POWER_EFFECT_REACTION,
  KEY_POWER_EMOJI, KEY_POWER_EMOJI_REACTIONS, KEY_MSG_GESTURE,
  KEY_POWER_EMOJI_CHAT, KEY_POWER_STICKERS, KEY_POWER_STICKER_AUTOPLAY,
  KEY_POWER_AUTOPLAY_GIF, KEY_POWER_STICKER_LOOP, KEY_POWER_EMOJI_STATUS,
  KEY_POWER_AUTOPLAY_VIDEO, KEY_TRANSLATE_REPLACE_ORIGINAL, KEY_POWER_ANIMATED_AVATAR
} from '../main/ets/store/AppSettings';
import { LINK_NAV_BUSY_KEY } from '../main/ets/util/linkTapGuard';
import { APPEARANCE_EPOCH } from '../main/ets/util/appearance';
// 气泡玻璃的开关源头已从「气泡材质」换成「界面模糊质感」（见 chatEnvMirror
// 里 bubbleMaterialOn 那段注释）。
// 气泡走自己的开关：整体那一面（KEY_SURFACE_GLASS_ON）不进这条镜像。
import { KEY_BUBBLE_GLASS_ON } from '../main/ets/util/surfaceGlass';
import { LANGUAGE_EPOCH } from '../main/ets/util/appLanguage';
import { MATERIAL_EPOCH } from '../main/ets/util/overlayMaterial';
import { CHAT_CONTENT_WIDTH_KEY } from '../main/ets/util/chatContentWidth';
import { KEY_WIDTH_BREAKPOINT } from '../main/ets/util/layoutBreakpoint';

export default function chatEnvMirrorTest() {
  describe('chatEnvMirror', () => {
    it('字面量键与真常量一致（镜像不引常量是为了免循环依赖，靠这里兜底）', 0, (): void => {
      const keys = mirroredChatEnvKeys();
      const constants: string[] = [
        APPEARANCE_EPOCH, MATERIAL_EPOCH, LANGUAGE_EPOCH, KEY_BUBBLE_GLASS_ON,
        CHAT_CONTENT_WIDTH_KEY, 'keyboardHeightVp', 'screenWidthVp', 'screenHeightVp',
        'cutoutLeftSafeWidth', 'cutoutRightSafeWidth',
        KEY_TEXT_SIZE, KEY_BUBBLE_RADIUS, KEY_REDUCE_ANIM, KEY_POWER_ACTIVE,
        KEY_POWER_CHAT_EFFECTS, KEY_POWER_EFFECT_MESSAGE, KEY_POWER_EFFECT_REACTION,
        KEY_POWER_EMOJI, KEY_POWER_EMOJI_REACTIONS, KEY_MSG_GESTURE,
        KEY_POWER_EMOJI_CHAT, KEY_POWER_STICKERS, KEY_POWER_STICKER_AUTOPLAY,
        KEY_POWER_AUTOPLAY_GIF, KEY_POWER_AUTOPLAY_VIDEO, KEY_POWER_STICKER_LOOP, KEY_POWER_EMOJI_STATUS,
        KEY_TRANSLATE_REPLACE_ORIGINAL, 'appIsForeground', LINK_NAV_BUSY_KEY, KEY_POWER_ANIMATED_AVATAR,
        KEY_WIDTH_BREAKPOINT, ...DEBUG_DRAWN_KEYS
      ];
      expect(keys.length).assertEqual(constants.length);
      for (const constant of constants) {
        expect(keys.indexOf(constant) >= 0).assertTrue();
      }
    });
    it('自绘开关独立镜像并从持久设置恢复', 0, (): void => {
      for (const key of DEBUG_DRAWN_KEYS) { mirrorChatEnvKey(key, true); }
      for (let i = 0; i < DEBUG_DRAWN_KEYS.length; i++) {
        const key = DEBUG_DRAWN_KEYS[i];
        AppStorage.setOrCreate(key, false);
        seedChatEnvFromStorage();
        const states: boolean[] = [chatEnv.drawnEnabled, chatEnv.drawnText, chatEnv.drawnSingle,
          chatEnv.drawnAlbum, chatEnv.drawnPlain, chatEnv.drawnRich, chatEnv.drawnAlbumCanvas, chatEnv.drawnAlbumStaging];
        for (let j = 0; j < states.length; j++) { expect(states[j]).assertEqual(j !== i); }
        AppStorage.setOrCreate(key, true); mirrorChatEnvKey(key, true);
      }
    });
    it('按键写入落到对应字段', 0, (): void => {
      mirrorChatEnvKey(KEY_TEXT_SIZE, 19);
      expect(chatEnv.msgTextSize).assertEqual(19);
      mirrorChatEnvKey(KEY_POWER_ACTIVE, true);
      expect(chatEnv.powerSaving).assertTrue();
      mirrorChatEnvKey(KEY_MSG_GESTURE, 'classic');
      expect(chatEnv.gestureScheme).assertEqual('classic');
      mirrorChatEnvKey(KEY_TRANSLATE_REPLACE_ORIGINAL, true);
      expect(chatEnv.translateReplaceOriginal).assertTrue();
      // 群聊气泡左侧的动态头像跟省电设置里「播放动图头像」走（issue #140）。
      mirrorChatEnvKey(KEY_POWER_ANIMATED_AVATAR, false);
      expect(chatEnv.animatedAvatar).assertFalse();
      mirrorChatEnvKey(APPEARANCE_EPOCH, 7);
      expect(chatEnv.appearanceEpoch).assertEqual(7);
      mirrorChatEnvKey('cutoutLeftSafeWidth', 36);
      mirrorChatEnvKey('cutoutRightSafeWidth', 18);
      expect(chatEnv.cutoutLeftSafeWidth).assertEqual(36);
      expect(chatEnv.cutoutRightSafeWidth).assertEqual(18);
      mirrorChatEnvKey('cutoutLeftSafeWidth', 0);
      mirrorChatEnvKey('cutoutRightSafeWidth', 0);
      // 未列管的键静默忽略，不抛不写。
      mirrorChatEnvKey('someUnrelatedKey', 42);
      expect(chatEnv.msgTextSize).assertEqual(19);
    });
    it('播种读 AppStorage 现值，缺失的键保持原样', 0, (): void => {
      AppStorage.setOrCreate(KEY_BUBBLE_RADIUS, 13);
      mirrorChatEnvKey(KEY_TEXT_SIZE, 15);
      seedChatEnvFromStorage();
      expect(chatEnv.bubbleRadius).assertEqual(13);
    });
  });
}
