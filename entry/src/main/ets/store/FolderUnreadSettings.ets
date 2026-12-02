import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { logE } from '../util/log';

// Folder ids are scoped to a Telegram user. A local login slot can be reused
// by a different user after logout.
export function readUnreadFolders(context: common.Context | undefined, userId: number): string[] {
  if (context === undefined || userId <= 0) { return []; }
  try {
    const store = preferences.getPreferencesSync(context, { name: 'folder_unread_filters' });
    const saved = store.getSync(String(userId), '[]') as string;
    const keys = JSON.parse(saved) as string[];
    return Array.isArray(keys) ? keys : [];
  } catch (error) {
    logE(`readUnreadFolders failed: ${error}`);
    return [];
  }
}

export function saveUnreadFolders(context: common.Context | undefined, userId: number, keys: string[]): void {
  if (context === undefined || userId <= 0) { return; }
  try {
    const store = preferences.getPreferencesSync(context, { name: 'folder_unread_filters' });
    store.putSync(String(userId), JSON.stringify(keys));
    store.flushSync();
  } catch (error) {
    logE(`saveUnreadFolders failed: ${error}`);
  }
}
