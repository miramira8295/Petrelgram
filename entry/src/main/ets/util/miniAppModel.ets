import { TdObject, TdRequest } from '../tdkit/TdTypes';
import { miniAppUrlOf } from './webAppUrl';

export interface MiniAppLaunch {
  kind: string; // web (openWebApp), keyboard (getWebAppUrl), attach (openWebApp start://), main (getMainWebApp), link (getWebAppLinkUrl)
  chatId: number;
  botUserId: number;
  title: string;
  url?: string;
  shortName?: string;
  startParameter?: string;
  buttonText?: string;
}

export interface MiniAppResult {
  url: string;
  launchId: string;
  requireSameOrigin: boolean;
}

export function isSameMiniAppLaunch(current: MiniAppLaunch | null, next: MiniAppLaunch): boolean {
  if (current === null) { return false; }
  if (current.botUserId <= 0 || current.botUserId !== next.botUserId) { return false; }
  if (current.kind !== next.kind) { return false; }
  const curUrl: string = (current.url ?? '').trim();
  const nextUrl: string = (next.url ?? '').trim();
  const curShort: string = (current.shortName ?? '').trim();
  const nextShort: string = (next.shortName ?? '').trim();
  const curStart: string = (current.startParameter ?? '').trim();
  const nextStart: string = (next.startParameter ?? '').trim();
  if (curUrl !== nextUrl) { return false; }
  if (curShort !== nextShort) { return false; }
  if (curStart !== nextStart) { return false; }
  if (current.kind === 'web' || current.kind === 'attach' || current.kind === 'main') {
    return current.chatId === next.chatId;
  }
  return true;
}

export function resolveMessageMiniAppBotId(
  viaBotUserId: number, senderIsUser: boolean, senderId: number
): number {
  if (viaBotUserId > 0) { return viaBotUserId; }
  if (senderIsUser && senderId > 0) { return senderId; }
  return 0;
}

export function buildMessageMiniAppLaunch(
  chatId: number, viaBotUserId: number, senderIsUser: boolean, senderId: number,
  senderName: string, url: string, canWriteChat: boolean = true
): MiniAppLaunch | null {
  const botUserId: number = resolveMessageMiniAppBotId(viaBotUserId, senderIsUser, senderId);
  const cleanUrl: string = miniAppUrlOf(url);
  if (botUserId <= 0 || miniAppOrigin(cleanUrl) === '') { return null; }
  return {
    kind: canWriteChat && chatId !== 0 ? 'web' : 'keyboard',
    chatId,
    botUserId,
    title: viaBotUserId > 0 ? '' : senderName,
    url: cleanUrl
  };
}

export function isWebAppWriteAccessError(message: string): boolean {
  return /write|right|channel|secret|forbidden|can't send|not enough/i.test(message);
}

// Only HTTPS Mini Apps receive the native bridge. Do not accept credentials,
// escaped hosts or browser-normalized backslashes in a trust boundary.
export function miniAppOrigin(value: string): string {
  if (/[\\\s\u0000-\u001f]/.test(value)) { return ''; }
  const match = /^https:\/\/([a-z0-9.-]+|\[[0-9a-f:]+\])(:[0-9]+)?(?=[/?#]|$)/i.exec(value);
  if (match === null) { return ''; }
  const port = match[2] ?? '';
  if (port !== '' && (Number(port.substring(1)) < 1 || Number(port.substring(1)) > 65535)) { return ''; }
  return `https://${match[1].toLowerCase()}${port === ':443' ? '' : port}`;
}

export function miniAppTheme(dark: boolean): Record<string, string> {
  return {
    'bg_color': dark ? '#18222d' : '#ffffff', 'text_color': dark ? '#ffffff' : '#17212b',
    'hint_color': dark ? '#a3abb4' : '#707579', 'link_color': '#3390ec',
    'button_color': '#3390ec', 'button_text_color': '#ffffff',
    'secondary_bg_color': dark ? '#111921' : '#f1f3f5',
    'header_bg_color': dark ? '#18222d' : '#ffffff',
    'bottom_bar_bg_color': dark ? '#18222d' : '#ffffff',
    'accent_text_color': '#3390ec', 'section_bg_color': dark ? '#18222d' : '#ffffff',
    'section_header_text_color': '#3390ec', 'subtitle_text_color': dark ? '#a3abb4' : '#707579',
    'destructive_text_color': '#e53935', 'section_separator_color': dark ? '#283440' : '#e5e7eb'
  };
}

function isAttachWebAppUrl(url: string): boolean {
  return url === '' || url.startsWith('start://') || miniAppOrigin(url) !== '';
}

function keyboardWebAppRequestUrl(url: string): string {
  if (url === '' || url.startsWith('start://') || url.endsWith('#kb') || url.endsWith('#iq')) {
    return url;
  }
  // TDLib RequestSimpleWebViewQuery (getWebAppUrl) 要求非空 HTTPS 地址带 #kb/#iq 标记，
  // 否则直接报 400 Invalid URL specified；发送前 TDLib 会剥掉末尾 3 字符再请求服务端。
  return `${url}#kb`;
}

export function miniAppRequest(launch: MiniAppLaunch, dark: boolean): TdRequest {
  if (launch.botUserId <= 0) { throw new Error('Invalid Mini App peer'); }
  const request: TdRequest = { '@type': 'openWebApp' };
  if (launch.kind === 'keyboard') {
    const rawUrl: string = launch.url ?? '';
    if (!isAttachWebAppUrl(rawUrl)) { throw new Error('Invalid Mini App launch'); }
    request['@type'] = 'getWebAppUrl';
    request['bot_user_id'] = launch.botUserId;
    request['url'] = keyboardWebAppRequestUrl(rawUrl);
  } else {
    if (launch.chatId === 0) { throw new Error('Invalid Mini App peer'); }
    if (launch.kind === 'main') { request['@type'] = 'getMainWebApp'; }
    else if (launch.kind === 'link') {
      request['@type'] = 'getWebAppLinkUrl';
      request['web_app_short_name'] = launch.shortName ?? '';
      request['allow_write_access'] = false;
    } else if (launch.kind === 'attach') {
      if (!isAttachWebAppUrl(launch.url ?? '')) { throw new Error('Invalid Mini App launch'); }
    } else if (launch.kind !== 'web' || miniAppOrigin(launch.url ?? '') === '') {
      throw new Error('Invalid Mini App launch');
    }
    request['chat_id'] = launch.chatId;
    request['bot_user_id'] = launch.botUserId;
    if (launch.kind === 'web' || launch.kind === 'attach') { request['url'] = launch.url ?? ''; }
    else { request['start_parameter'] = launch.startParameter ?? ''; }
  }
  const colors = miniAppTheme(dark);
  const names: Record<string, string> = {
    'bg_color': 'background_color', 'secondary_bg_color': 'secondary_background_color',
    'header_bg_color': 'header_background_color', 'bottom_bar_bg_color': 'bottom_bar_background_color',
    'section_bg_color': 'section_background_color'
  };
  const theme: TdObject = { '@type': 'themeParameters' };
  for (const key of Object.keys(colors)) {
    theme[names[key] ?? key] = parseInt(colors[key].substring(1), 16);
  }
  const mode: TdObject = { '@type': 'webAppOpenModeFullSize' };
  const parameters: TdObject = { '@type': 'webAppOpenParameters',
    'application_name': 'Petrel', 'theme': theme, 'mode': mode };
  request['parameters'] = parameters;
  return request;
}

export function miniAppResult(info: TdObject): MiniAppResult {
  // getWebAppLinkUrl/getWebAppUrl return WebAppUrl directly; openWebApp/getMainWebApp wrap it in url.
  const rawUrl: Object | undefined = info['url'] as Object | undefined;
  const url = miniAppUrlOf(rawUrl);
  let requireSameOrigin = false;
  if (rawUrl !== undefined && rawUrl !== null && typeof rawUrl === 'object') {
    requireSameOrigin = (rawUrl as TdObject)['require_same_origin'] === true;
  } else if (typeof info['require_same_origin'] === 'boolean') {
    requireSameOrigin = info['require_same_origin'] as boolean;
  }
  return { url, launchId: `${info['launch_id'] ?? ''}`, requireSameOrigin };
}

// Own the launch id even if the page closes while openWebApp is in flight.
export class MiniAppSession {
  private generation: number = 0;
  private launchId: string = '';
  private send: (request: TdRequest) => Promise<TdObject>;
  private release: (id: string) => void;
  constructor(send: (request: TdRequest) => Promise<TdObject>, release: (id: string) => void) {
    this.send = send;
    this.release = release;
  }

  async open(launch: MiniAppLaunch, dark: boolean): Promise<MiniAppResult | null> {
    this.close();
    const generation = this.generation;
    let response: TdObject;
    try {
      response = await this.send(miniAppRequest(launch, dark));
    } catch (caught) {
      const msg: string = (caught as Error)?.message ?? `${caught}`;
      const canFallback = (launch.kind === 'web' && miniAppOrigin(launch.url ?? '') !== '') ||
        (launch.kind === 'attach' && isAttachWebAppUrl(launch.url ?? ''));
      if (generation === this.generation && canFallback && isWebAppWriteAccessError(msg)) {
        const fallback: MiniAppLaunch = {
          kind: 'keyboard', chatId: launch.chatId, botUserId: launch.botUserId,
          title: launch.title, url: launch.url
        };
        response = await this.send(miniAppRequest(fallback, dark));
      } else {
        throw caught as Error;
      }
    }
    const result = miniAppResult(response);
    if (generation !== this.generation || miniAppOrigin(result.url) === '') {
      if (result.launchId !== '' && result.launchId !== '0') { this.release(result.launchId); }
      if (generation !== this.generation) { return null; }
      throw new Error('Invalid Mini App response');
    }
    this.launchId = result.launchId;
    return result;
  }

  close(): void {
    this.generation++;
    const id = this.launchId;
    this.launchId = '';
    if (id !== '' && id !== '0') { this.release(id); }
  }
}
