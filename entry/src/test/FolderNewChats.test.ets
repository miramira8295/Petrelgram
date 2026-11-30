import { describe, it, expect } from '@ohos/hypium';
import {
  DEFAULT_FOLDER_NEW_CHATS_PERIOD_SEC,
  FOLDER_NEW_CHATS_OPTION_NAME,
  MIN_FOLDER_NEW_CHATS_PERIOD_SEC,
  dedupeNewChatIds,
  isSubscribedShareableFolder,
  normalizeFolderNewChatsPeriodMs,
  parseFolderNewChatsPeriodOption,
  shouldCheckFolderNewChats
} from '../main/ets/util/folderNewChats';
import { TdObject } from '../main/ets/tdkit/TdTypes';

export default function folderNewChatsTest() {
  describe('folderNewChatsTest', () => {
    it('only checks shareable folders without user-owned invite links', 0, () => {
      expect(isSubscribedShareableFolder(true, false)).assertTrue();
      expect(isSubscribedShareableFolder(true, true)).assertFalse();
      expect(isSubscribedShareableFolder(false, false)).assertFalse();
      expect(isSubscribedShareableFolder(false, true)).assertFalse();
    });

    it('normalizes update period option with safe lower bound', 0, () => {
      expect(normalizeFolderNewChatsPeriodMs(0)).assertEqual(DEFAULT_FOLDER_NEW_CHATS_PERIOD_SEC * 1000);
      expect(normalizeFolderNewChatsPeriodMs(-10)).assertEqual(DEFAULT_FOLDER_NEW_CHATS_PERIOD_SEC * 1000);
      expect(normalizeFolderNewChatsPeriodMs(5)).assertEqual(MIN_FOLDER_NEW_CHATS_PERIOD_SEC * 1000);
      expect(normalizeFolderNewChatsPeriodMs(600)).assertEqual(600000);
    });

    it('parses chat_folder_new_chats_update_period from updateOption', 0, () => {
      const valid: TdObject = {
        '@type': 'updateOption',
        'name': FOLDER_NEW_CHATS_OPTION_NAME,
        'value': { '@type': 'optionValueInteger', 'value': '450' } as TdObject
      };
      expect(parseFolderNewChatsPeriodOption(valid)).assertEqual(450);

      const other: TdObject = {
        '@type': 'updateOption',
        'name': 'other_option',
        'value': { '@type': 'optionValueInteger', 'value': '120' } as TdObject
      };
      expect(parseFolderNewChatsPeriodOption(other)).assertNull();
    });

    it('respects cooldown period, in-flight guard, and force flag', 0, () => {
      const periodMs: number = 300000;
      expect(shouldCheckFolderNewChats(true, false, 0, 1000, periodMs, false)).assertTrue();
      expect(shouldCheckFolderNewChats(true, false, 1000, 1000 + 299999, periodMs, false)).assertFalse();
      expect(shouldCheckFolderNewChats(true, false, 1000, 1000 + 300000, periodMs, false)).assertTrue();
      expect(shouldCheckFolderNewChats(true, false, 1000, 1000 + 500000, periodMs, true)).assertFalse();
      expect(shouldCheckFolderNewChats(true, false, 1000, 1000 + 5000, periodMs, false, true)).assertTrue();
      expect(shouldCheckFolderNewChats(false, false, 0, 1000, periodMs, false, true)).assertFalse();
    });

    it('dedupes and drops zero chat ids', 0, () => {
      const cleaned: number[] = dedupeNewChatIds([100, 0, 200, 100, -1001, -1001]);
      expect(cleaned.length).assertEqual(3);
      expect(cleaned[0]).assertEqual(100);
      expect(cleaned[1]).assertEqual(200);
      expect(cleaned[2]).assertEqual(-1001);
    });
  });
}
