import { TdClient } from '../tdkit/TdClient';
import { TdRequest } from '../tdkit/TdTypes';
import { logE } from './log';

// 按 TdClient + chatId 引用计数的 openChat / closeChat 租约：
// 当 ChatPage 与 RTMP 直播互动面板同时订阅同一个超级群/频道时，
// 仅在 0→1 时发送 openChat、1→0 时发送 closeChat，既保证直播页独立打开或切回前台时
// TDLib 持续高频推送频道实时消息，又不会提前关闭底层 ChatPage 的 openChat 状态。
const openChatCounts: WeakMap<TdClient, Map<number, number>> = new WeakMap();

function countsFor(client: TdClient): Map<number, number> {
  let map = openChatCounts.get(client);
  if (map === undefined) {
    map = new Map<number, number>();
    openChatCounts.set(client, map);
  }
  return map;
}

function sendChatLifecycle(client: TdClient, type: string, chatId: number): void {
  const req: TdRequest = { '@type': type };
  req['chat_id'] = chatId;
  client.send(req).catch((e: Error): void => {
    logE(`openChatLease.${type}(${chatId}) failed: ${e.message}`);
  });
}

export function acquireOpenChatLease(client: TdClient, chatId: number): () => void {
  if (chatId === 0) {
    return (): void => {};
  }
  const map = countsFor(client);
  const prev: number = map.get(chatId) ?? 0;
  map.set(chatId, prev + 1);
  if (prev === 0) {
    sendChatLifecycle(client, 'openChat', chatId);
  }
  let released: boolean = false;
  return (): void => {
    if (released) {
      return;
    }
    released = true;
    const current: number = map.get(chatId) ?? 0;
    if (current <= 1) {
      map.delete(chatId);
      if (current === 1) {
        sendChatLifecycle(client, 'closeChat', chatId);
      }
    } else {
      map.set(chatId, current - 1);
    }
  };
}
