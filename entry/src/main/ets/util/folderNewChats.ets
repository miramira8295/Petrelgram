import { TdObject } from '../tdkit/TdTypes';

// 订阅链接文件夹（t.me/addlist/...）新会话提醒的纯逻辑：
// 1. 仅对他人分享且自己未创建邀请链接的文件夹生效（isShareable && !hasMyInviteLinks）；
// 2. 遵循 TDLib 下发的 chat_folder_new_chats_update_period 冷却周期，避免重复请求；
// 3. 去重与有效性清洗，零 ArkUI 依赖，便于 Hypium 单元测试。

export const FOLDER_NEW_CHATS_OPTION_NAME: string = 'chat_folder_new_chats_update_period';
export const DEFAULT_FOLDER_NEW_CHATS_PERIOD_SEC: number = 300;
export const MIN_FOLDER_NEW_CHATS_PERIOD_SEC: number = 30;

export function isSubscribedShareableFolder(
  isShareable: boolean,
  hasMyInviteLinks: boolean
): boolean {
  return isShareable && !hasMyInviteLinks;
}

export function normalizeFolderNewChatsPeriodMs(periodSec: number): number {
  if (!Number.isFinite(periodSec) || periodSec <= 0) {
    return DEFAULT_FOLDER_NEW_CHATS_PERIOD_SEC * 1000;
  }
  const clamped: number = Math.max(MIN_FOLDER_NEW_CHATS_PERIOD_SEC, Math.floor(periodSec));
  return clamped * 1000;
}

export function parseFolderNewChatsPeriodOption(update: TdObject): number | null {
  if ((update['name'] as string | undefined) !== FOLDER_NEW_CHATS_OPTION_NAME) {
    return null;
  }
  const valObj = update['value'] as TdObject | undefined;
  if (valObj === undefined || (valObj['@type'] as string | undefined) !== 'optionValueInteger') {
    return null;
  }
  const raw = valObj['value'];
  let parsed: number = 0;
  if (typeof raw === 'number') {
    parsed = raw;
  } else if (typeof raw === 'string') {
    parsed = Number(raw);
  }
  if (!Number.isFinite(parsed) || parsed <= 0) {
    return null;
  }
  return Math.floor(parsed);
}

export function shouldCheckFolderNewChats(
  isShareable: boolean,
  hasMyInviteLinks: boolean,
  lastCheckedAt: number,
  nowMs: number,
  periodMs: number,
  inFlight: boolean,
  force: boolean = false
): boolean {
  if (!isSubscribedShareableFolder(isShareable, hasMyInviteLinks) || inFlight) {
    return false;
  }
  if (force || lastCheckedAt <= 0) {
    return true;
  }
  return (nowMs - lastCheckedAt) >= periodMs;
}

export function dedupeNewChatIds(chatIds: number[]): number[] {
  const out: number[] = [];
  const seen: Set<number> = new Set<number>();
  for (const id of chatIds) {
    if (typeof id === 'number' && Number.isFinite(id) && id !== 0 && !seen.has(id)) {
      seen.add(id);
      out.push(id);
    }
  }
  return out;
}
