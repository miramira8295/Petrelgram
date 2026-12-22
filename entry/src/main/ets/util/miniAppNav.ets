import { pushUrl } from './uiContext';
import { showToast } from '../util/toast';
import { buildMessageMiniAppLaunch, MiniAppLaunch } from './miniAppModel';
import { MessageEntry } from '../store/MessageEntry';
import { getTdClient } from '../tdkit/Globals';
import { TdObject, TdRequest } from '../tdkit/TdTypes';
import { endLinkNav } from './linkTapGuard';
import { openMiniAppOverlay } from './miniAppRuntime';
import { logW } from './log';

let pushing: boolean = false;
let resolvingMessage: boolean = false;

export function openMiniAppPage(launch: MiniAppLaunch): void {
  if (openMiniAppOverlay(launch)) {
    endLinkNav();
    return;
  }
  if (pushing) { return; }
  pushing = true;
  pushUrl({ url: 'pages/web/MiniAppPage', params: launch }).catch((): void => {
    showToast($r('app.string.cp_cannot_open_miniapp'));
  }).finally((): void => {
    pushing = false;
    endLinkNav();
  });
}

export function openMessageMiniApp(
  chatId: number, message: MessageEntry | null, url: string, canWriteChat: boolean = true
): void {
  const direct: MiniAppLaunch | null = message === null ? null : buildMessageMiniAppLaunch(
    chatId, message.viaBotUserId ?? 0, message.senderIsUser, message.senderId, message.senderName, url, canWriteChat);
  if (direct !== null) {
    openMiniAppPage(direct);
    return;
  }
  if (message === null || message.id <= 0 || chatId === 0) {
    showToast($r('app.string.cp_cannot_open_miniapp'));
    return;
  }
  if (resolvingMessage) { return; }
  resolvingMessage = true;
  const request: TdRequest = { '@type': 'getMessage' };
  request['chat_id'] = chatId;
  request['message_id'] = message.id;
  getTdClient().send(request, 12000).then((raw: TdObject): void => {
    const sender = raw['sender_id'] as TdObject | undefined;
    const senderIsUser: boolean = sender?.['@type'] === 'messageSenderUser';
    const senderId: number = senderIsUser ? ((sender?.['user_id'] as number | undefined) ?? 0) : 0;
    const viaBotUserId: number = (raw['via_bot_user_id'] as number | undefined) ?? 0;
    const resolved: MiniAppLaunch | null = buildMessageMiniAppLaunch(
      chatId, viaBotUserId, senderIsUser, senderId, message.senderName, url, canWriteChat);
    if (resolved !== null) {
      openMiniAppPage(resolved);
    } else {
      logW(`[miniapp] message ${message.id} has no bot sender (viaBot=${viaBotUserId}, senderIsUser=${senderIsUser})`);
      showToast($r('app.string.cp_cannot_open_miniapp'));
    }
  }).catch((caught: Error): void => {
    logW(`[miniapp] getMessage ${message.id} failed: ${caught.message}`);
    showToast($r('app.string.cp_cannot_open_miniapp'));
  }).finally((): void => {
    resolvingMessage = false;
  });
}
