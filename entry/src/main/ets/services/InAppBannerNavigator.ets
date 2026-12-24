import { getActiveTdAccountSlot, getChatStore, getTdClient } from '../tdkit/Globals';
import { TdError, TdObject, TdRequest } from '../tdkit/TdTypes';
import { InAppBannerRoute } from '../util/inAppBannerModel';
import { CHAT_TAB_INDEX, KEY_MAIN_TAB, logChatNavFailure, navigateToChat } from '../util/chatNav';
import { stackOf } from '../util/navStacks';
import {
  HEIGHT_BP_LG, KEY_HEIGHT_BREAKPOINT, KEY_WINDOW_PORTRAIT, KEY_WIDTH_BREAKPOINT,
  WIDTH_BP_SM, isSplitByBreakpoint
} from '../util/layoutBreakpoint';
import { KEY_FORCE_SINGLE_COLUMN } from '../store/AppSettings';
import { currentUIContext } from '../util/uiContext';
import {
  hasBlockingQuietReason, isAppWindowFocused, setPendingBannerReturnTab
} from './InAppBannerContext';
import { showToast } from '../util/toast';
import { str } from '../util/strings';
import { logE, logW } from '../util/log';

// 应用内横幅点击路由协调器（对齐 UED §07 与走查修复）：
//   1. 点击瞬间冻结账号、前台周期与环境上下文；异步校验完成后若发生切号、失焦、
//      跨前台周期或进入分享/通话/直播等阻塞态，静默中止，绝不强行切页；
//   2. 严格区分失败语义：仅当明确消息已删除且会话仍可访问时，降级进入会话并提示
//      「这条消息已不可用」；权限拒绝或网络超时一律留在当前页并提示「暂时无法打开这条消息」；
//   3. 正常群/讨论群统一进入正常会话详情（不带 threadRootId，绝不误入「评论」子页），
//      仅论坛话题携带 forumTopicId、频道私信携带 directMessagesTopicId；
//   4. 单栏处于会话 / 搜索 / 归档 / 话题列表等压栈页时使用 origin='content' 压栈保留原页
//      （返回保留原草稿、滚动位置或搜索词与结果位置）；跨页签（联系人/设置）登记一次性返回页签；
//   5. 独立 router 整页先协商返回并确认已回到主导航再压栈，避免绕过未保存确认对话框。

let navigating: boolean = false;
const ROUTER_BACK_SETTLE_MS: number = 90;

function isMessageNotFoundError(err: Object): boolean {
  const tdErr = err as TdError;
  const code: number = typeof tdErr.code === 'number' ? tdErr.code : 0;
  const msg: string = typeof tdErr.message === 'string' ? tdErr.message.toLowerCase() : '';
  if (code === 404) { return true; }
  return msg.indexOf('not found') >= 0 ||
    msg.indexOf('message_id_invalid') >= 0 ||
    msg.indexOf('message_not_found') >= 0;
}

function isPermissionOrTimeoutError(err: Object): boolean {
  const tdErr = err as TdError;
  const code: number = typeof tdErr.code === 'number' ? tdErr.code : 0;
  const msg: string = typeof tdErr.message === 'string' ? tdErr.message.toLowerCase() : '';
  if (code === 403 || code === 401 || code === 408 || code === 504) { return true; }
  return msg.indexOf('forbidden') >= 0 ||
    msg.indexOf('private') >= 0 ||
    msg.indexOf('not_participant') >= 0 ||
    msg.indexOf('timeout') >= 0 ||
    msg.indexOf('timed out') >= 0 ||
    msg.indexOf('network') >= 0;
}

function waitMs(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void): void => {
    setTimeout((): void => { resolve(); }, ms);
  });
}

export async function openInAppBannerRoute(route: InAppBannerRoute): Promise<void> {
  if (navigating || route.chatId === 0) {
    return;
  }
  const activeSlot: string = getActiveTdAccountSlot();
  if (route.slotId !== '' && activeSlot !== route.slotId) {
    return;
  }
  const startFgEpoch: number = AppStorage.get<number>('appForegroundEpoch') ?? 0;
  if (!isAppWindowFocused() || hasBlockingQuietReason()) {
    return;
  }

  navigating = true;
  try {
    const client = getTdClient();
    let messageAvailable: boolean = route.messageId > 0;
    let chatAccessible: boolean = false;
    let messageNotFound: boolean = false;
    let accessOrTimeoutFailed: boolean = false;

    if (route.messageId > 0) {
      const req: TdRequest = { '@type': 'getMessage' };
      req['chat_id'] = route.chatId;
      req['message_id'] = route.messageId;
      try {
        const res: TdObject = await client.send(req);
        const returnedId: number = (res['id'] as number | undefined) ?? 0;
        if (returnedId > 0) {
          messageAvailable = true;
          chatAccessible = true;
        } else {
          messageAvailable = false;
          messageNotFound = true;
        }
      } catch (e) {
        messageAvailable = false;
        if (isPermissionOrTimeoutError(e as Object)) {
          accessOrTimeoutFailed = true;
        } else if (isMessageNotFoundError(e as Object)) {
          messageNotFound = true;
        } else {
          // 未知错误保守处理，不将其误判为“消息已删除”
          accessOrTimeoutFailed = true;
        }
      }
    }

    if (accessOrTimeoutFailed) {
      // 异步返回后先核对操作环境未变更再弹轻提示
      if (isTapEnvironmentStillValid(route.slotId, startFgEpoch)) {
        showToast(str('banner_cannot_open'), 1800);
      }
      return;
    }

    if (!chatAccessible) {
      const chatReq: TdRequest = { '@type': 'getChat' };
      chatReq['chat_id'] = route.chatId;
      try {
        const chatRes: TdObject = await client.send(chatReq);
        chatAccessible = ((chatRes['id'] as number | undefined) ?? 0) === route.chatId;
      } catch (e) {
        chatAccessible = false;
        if (!isPermissionOrTimeoutError(e as Object) && !messageNotFound) {
          const cached = getChatStore().entryOf(route.chatId);
          chatAccessible = cached !== undefined;
        }
      }
    }

    // 异步复核期间若发生切号、跨前台周期、失焦或进入分享/通话/直播等阻塞态，静默中止。
    if (!isTapEnvironmentStillValid(route.slotId, startFgEpoch)) {
      return;
    }

    if (!chatAccessible) {
      showToast(str('banner_cannot_open'), 1800);
      return;
    }

    // 若当前在独立 router 整页之上，先正常请求返回并确认真正退回主路由后再改内部栈，
    // 防止绕过独立页自身的未保存确认（如文件夹编辑页）。
    const ui = currentUIContext();
    const routerLen: number = ui !== null ? Number(ui.getRouter().getLength()) : 0;
    if (Number.isFinite(routerLen) && routerLen > 1) {
      if (ui === null) {
        showToast(str('banner_cannot_open'), 1800);
        return;
      }
      try {
        ui.getRouter().back();
      } catch (e) {
        logE(`[InAppBannerNav] router.back failed: ${e}`);
        showToast(str('banner_cannot_open'), 1800);
        return;
      }
      await waitMs(ROUTER_BACK_SETTLE_MS);
      if (!isTapEnvironmentStillValid(route.slotId, startFgEpoch)) {
        return;
      }
      const afterLen: number = Number(ui.getRouter().getLength());
      if (Number.isFinite(afterLen) && afterLen > 1) {
        // 独立页拦截了返回（如弹出未保存确认）或未回到主导航：不篡改底页栈。
        logW(`[InAppBannerNav] standalone router page remained active (len=${afterLen}), aborting nav`);
        return;
      }
    }

    const params: Record<string, Object> = {};
    params['chatId'] = route.chatId;
    if (route.directMessagesTopicId !== 0) {
      params['directMessagesTopicId'] = route.directMessagesTopicId;
    } else if (route.forumTopicId > 0) {
      params['forumTopicId'] = route.forumTopicId;
    }
    // 明确不传 threadRootId（群/讨论群统一进入正常会话详情，避免误入「评论」子页），
    // 且绝不把来源页的 draftText 带入目标会话。
    if (messageAvailable && route.messageId > 0) {
      params['jumpTo'] = route.messageId;
    }

    const split: boolean = isSplitByBreakpoint(
      AppStorage.get<number>(KEY_WIDTH_BREAKPOINT) ?? WIDTH_BP_SM,
      AppStorage.get<number>(KEY_HEIGHT_BREAKPOINT) ?? HEIGHT_BP_LG,
      AppStorage.get<boolean>(KEY_FORCE_SINGLE_COLUMN) ?? false,
      AppStorage.get<boolean>(KEY_WINDOW_PORTRAIT) ?? true
    );
    const prevTab: number = AppStorage.get<number>(KEY_MAIN_TAB) ?? CHAT_TAB_INDEX;
    const chatStack = stackOf('chat');
    const hasChatStackPage: boolean = chatStack !== undefined && chatStack.size() > 0;
    // 单栏在会话/搜索/归档/话题列表等子页时走 'content' 压栈，返回保留原页（含草稿与搜索词）；
    // 从联系人/设置等非消息页签进入时记录一次性返回页签。
    let origin: 'navbar' | 'content' = 'navbar';
    if (!split) {
      if (prevTab === CHAT_TAB_INDEX && hasChatStackPage) {
        origin = 'content';
      } else if (prevTab !== CHAT_TAB_INDEX) {
        setPendingBannerReturnTab(prevTab, route.chatId);
        origin = hasChatStackPage ? 'content' : 'navbar';
      }
    }
    await navigateToChat(params, origin).catch(logChatNavFailure);
    if (!messageAvailable && messageNotFound) {
      showToast(str('banner_msg_unavailable'), 1800);
    }
  } finally {
    navigating = false;
  }
}

function isTapEnvironmentStillValid(expectedSlotId: string, startFgEpoch: number): boolean {
  if (expectedSlotId !== '' && getActiveTdAccountSlot() !== expectedSlotId) {
    return false;
  }
  const curFgEpoch: number = AppStorage.get<number>('appForegroundEpoch') ?? 0;
  if (startFgEpoch > 0 && curFgEpoch > 0 && curFgEpoch !== startFgEpoch) {
    return false;
  }
  if (!isAppWindowFocused()) {
    return false;
  }
  if (hasBlockingQuietReason()) {
    return false;
  }
  return true;
}
