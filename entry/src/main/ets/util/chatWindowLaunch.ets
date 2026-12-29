import { HEIGHT_BP_LG, HEIGHT_BP_SM, WIDTH_BP_MD } from './layoutBreakpoint';

// 应用内多窗（全景多窗 / 分屏同屏双开会话）契约与资格判定（纯逻辑，可宿主单测）。
export const CHAT_WINDOW_ABILITY_NAME: string = 'ChatWindowAbility';
export const CHAT_WINDOW_MODULE_NAME: string = 'entry';
export const CHAT_WINDOW_PARAM_CHAT_ID: string = 'chatWindowChatId';
export const CHAT_WINDOW_PARAM_TITLE: string = 'chatWindowTitle';

export interface ChatWindowLaunchParams {
  chatId: number;
  title: string;
}

export function buildChatWindowParameters(chatId: number, title: string): Record<string, Object> {
  const params: Record<string, Object> = {};
  params[CHAT_WINDOW_PARAM_CHAT_ID] = chatId;
  params[CHAT_WINDOW_PARAM_TITLE] = title;
  return params;
}

export function parseChatWindowParams(params: Record<string, Object> | undefined): ChatWindowLaunchParams {
  if (params === undefined) {
    return { chatId: 0, title: '' };
  }
  const rawId: Object | undefined = params[CHAT_WINDOW_PARAM_CHAT_ID];
  const rawTitle: Object | undefined = params[CHAT_WINDOW_PARAM_TITLE];
  const chatId: number = typeof rawId === 'number' && Number.isFinite(rawId) ? rawId : 0;
  const title: string = typeof rawTitle === 'string' ? rawTitle : '';
  return { chatId, title };
}

// 华为官方文档《MultiWindowEntryInAPP》支持形态：
//   · 双折叠：展开态（md × md）
//   · 三折叠：双屏态（md × md）、三屏态横屏（lg × sm）
//   · 平板 / PC：横屏态（lg/xl × sm/md）
// 独立子窗内不再套娃显示，直板机横屏（md × sm）与竖屏手机（sm）不显示。
export function supportsInAppMultiWindow(
  widthBp: number,
  heightBp: number,
  standaloneWindow: boolean
): boolean {
  if (standaloneWindow) {
    return false;
  }
  if (widthBp < WIDTH_BP_MD || heightBp === HEIGHT_BP_LG) {
    return false;
  }
  return !(widthBp === WIDTH_BP_MD && heightBp === HEIGHT_BP_SM);
}
