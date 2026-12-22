import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { openTelegramLink } from './openTelegramLink';
import { logChatNavFailure, navigateToChat } from './chatNav';
import { isTelegramInternalUrl } from './linkNav';

// Incoming deep links arrive as tg:// URIs (a browser https://t.me link can't
// hand off to a third-party client — see module.json5). Map the tg:// forms
// onto the t.me URL shape openTelegramLink already routes, then reuse that one
// shared router so deep links behave exactly like tapping an in-message link.

// Value of `key` in a `a=1&b=2` query string, URI-decoded ('' if absent).
function queryParam(query: string, key: string): string {
  for (const pair of query.split('&')) {
    const eq = pair.indexOf('=');
    if (eq < 0) {
      continue;
    }
    if (pair.substring(0, eq) === key) {
      try {
        return decodeURIComponent(pair.substring(eq + 1));
      } catch (e) {
        return pair.substring(eq + 1);
      }
    }
  }
  return '';
}

// —— tg://openmessage ——
//
// 给自建 Web Push 中转服务用的跳转入口：推送里带上这个 URL，点通知就能直接
// 落到具体会话。参数名刻意和 Telegram 推送 payload 的 `custom` 字段一一对应，
// 中转服务原样抄过来即可，不需要懂下面这些换算。
//
//   tg://openmessage?from_id=<用户id>&msg_id=<服务端消息id>     私聊
//   tg://openmessage?chat_id=<基础群id>&msg_id=<...>            基础群
//   tg://openmessage?channel_id=<频道id>&msg_id=<...>           超级群/频道
//
// `user_id` 是 `from_id` 的别名（真实 Telegram 客户端用这个名字）。msg_id 可
// 省略，省略时只打开会话不跳转到具体消息。
//
// 换算依据 TDLib 源码，push 的 custom 给的是原始 id，td_api 用的是另一套：
//   DialogId.h:27          ZERO_CHANNEL_ID = -1000000000000
//   MessageId.h:27         SERVER_ID_SHIFT = 20
const ZERO_CHANNEL_ID: number = -1000000000000;
// 注意必须用乘法：JS 的位运算是 32 位的，`<< 20` 会直接溢出。
const SERVER_MESSAGE_ID_SCALE: number = 1048576; // 1 << 20

export interface OpenMessageTarget {
  chatId: number;
  messageId: number; // td_api 消息 id（已换算）；0 表示只打开会话
}

// 严格的十进制整数解析：queryParam 拿到的是任意用户输入，parseInt 会把
// "12abc" 读成 12，这里不接受这种。
function intParam(query: string, key: string): number {
  const raw = queryParam(query, key).trim();
  if (raw === '' || !/^-?\d+$/.test(raw)) {
    return 0;
  }
  const value = Number(raw);
  return Number.isSafeInteger(value) ? value : 0;
}

export function parseOpenMessageLink(uri: string): OpenMessageTarget | null {
  if (!uri.startsWith('tg://')) {
    return null;
  }
  const rest = uri.substring('tg://'.length);
  const q = rest.indexOf('?');
  if (q < 0 || rest.substring(0, q) !== 'openmessage') {
    return null;
  }
  const query = rest.substring(q + 1);

  let chatId: number = 0;
  const channelId: number = intParam(query, 'channel_id');
  const basicGroupId: number = intParam(query, 'chat_id');
  const userId: number = intParam(query, 'from_id') !== 0
    ? intParam(query, 'from_id') : intParam(query, 'user_id');
  if (channelId > 0) {
    chatId = ZERO_CHANNEL_ID - channelId;
  } else if (basicGroupId > 0) {
    chatId = -basicGroupId;
  } else if (userId > 0) {
    chatId = userId;
  } else {
    return null;
  }

  const serverMessageId: number = intParam(query, 'msg_id');
  const messageId: number = serverMessageId > 0 ? serverMessageId * SERVER_MESSAGE_ID_SCALE : 0;
  return { chatId, messageId };
}

// tg://resolve?domain=foo&post=12 → https://t.me/foo/12
// tg://resolve?domain=foo         → https://t.me/foo
// tg://join?invite=HASH           → https://t.me/+HASH
// tg://user?id=123 and anything else are left untouched — openTelegramLink
// handles tg://user directly and falls back to the browser for the rest.
// 系统递过来的可能是 `tg:resolve?domain=x` —— **没有双斜杠**。
//
// 这在 URI 语法上完全合法：`//` 只有在有 authority 段时才需要，而 tg 链接
// 的 authority 是空的，华为浏览器（或系统的 want 规范化）会把它省掉。实测
// want.uri = "tg:resolve?domain=Petrelgram"。
//
// 下游所有解析都假设 `tg://`，所以在最外层补齐一次，而不是让每个调用点各自
// 判断两种形态（linkNav 里已经出现过 `startsWith('tg:resolve')` 这种窄补丁，
// 就是这么来的）。
// 一条消息对外分享时该给什么链接。
//
// TDLib 的 getMessageLink 对**公开**频道/群返回 `https://t.me/<name>/<id>`，
// 对私有会话返回 `https://t.me/c/<internal>/<id>`——后者只有本客户端能解析，
// 发给别人是死链。所以私有会话改写成本客户端自己的 `tg://openmessage`，
// 参数名与推送契约一致（见上面 openmessage 那段），保证粘贴回本应用能直达。
export interface ShareableMessageLink {
  link: string;
  // true = 只能在 Petrelgram 内打开
  internal: boolean;
}

export function shareableMessageLink(chatId: number, tdMessageId: number,
  serverLink: string): ShareableMessageLink {
  if (serverLink === '') {
    return { link: '', internal: false };
  }
  if (serverLink.indexOf('t.me/c/') < 0) {
    return { link: serverLink, internal: false };
  }
  const serverId: number = Math.floor(tdMessageId / SERVER_MESSAGE_ID_SCALE);
  if (serverId <= 0 || chatId === 0) {
    return { link: '', internal: false };
  }
  // 与 parseOpenMessageLink 的三条分支一一对应：超级群/频道、基础群、私聊。
  const scope: string = chatId < ZERO_CHANNEL_ID
    ? `channel_id=${ZERO_CHANNEL_ID - chatId}`
    : (chatId < 0 ? `chat_id=${-chatId}` : `user_id=${chatId}`);
  return { link: `tg://openmessage?${scope}&msg_id=${serverId}`, internal: true };
}

export function normalizeTgScheme(uri: string): string {
  if (uri.startsWith('tg://') || !uri.startsWith('tg:')) {
    return uri;
  }
  return `tg://${uri.substring('tg:'.length)}`;
}

export function tgSchemeToUrl(rawUri: string): string {
  const uri = normalizeTgScheme(rawUri);
  if (!uri.startsWith('tg://')) {
    return uri;
  }
  const rest = uri.substring('tg://'.length);
  const q = rest.indexOf('?');
  const action = q >= 0 ? rest.substring(0, q) : rest;
  const query = q >= 0 ? rest.substring(q + 1) : '';
  if (action === 'resolve') {
    const domain = queryParam(query, 'domain');
    if (domain === '') {
      return uri;
    }
    const post = queryParam(query, 'post');
    const restParts: string[] = [];
    for (const pair of query.split('&')) {
      if (pair === '') { continue; }
      const eq = pair.indexOf('=');
      const key = eq >= 0 ? pair.substring(0, eq) : pair;
      if (key === 'domain' || key === 'post') { continue; }
      restParts.push(pair);
    }
    const base = post !== '' ? `https://t.me/${domain}/${post}` : `https://t.me/${domain}`;
    return restParts.length > 0 ? `${base}?${restParts.join('&')}` : base;
  }
  if (action === 'join') {
    const invite = queryParam(query, 'invite');
    return invite !== '' ? `https://t.me/+${invite}` : uri;
  }
  return uri;
}

// 这个 uri 是不是「我们真的要当链接打开」的那种。
//
// 【为什么需要它】原来的守卫只判 `uri === ''`，而系统把**点击通知**这个动作
// 也编码进 want.uri 交给我们：实测 `abilityEvent:clickAlertMessage`（伴随
// parameters 里的 _push_notifyid / isCallBySCB）。它非空，于是被当成深链一路
// 送进 Telegram 链接解析器，最后只能弹一句"无法识别该 Telegram 链接"——
// 用户点的是通知，通知里根本没有链接（2026-09-16 真机日志定位，issue #184）。
//
// 【为什么是白名单不是黑名单】module.json5 里为 viewData + browsable 声明的
// scheme **只有 tg 一个**；https://t.me 无法交到第三方客户端（App Linking 要
// 在 t.me 上放验证文件，那是 Telegram 的域名）。所以合法形态是可穷举的，
// 而系统事件 uri 有多少种我们并不知道，黑名单必漏。
//
// t.me 家族与 @用户名 一并放行：它们不会由系统递进来，但应用内/其它入口若
// 复用这条判据，语义要一致。
export function isHandledDeepLinkUri(rawUri: string): boolean {
  const uri: string = normalizeTgScheme(rawUri.trim());
  if (uri === '') {
    return false;
  }
  return uri.startsWith('tg://') || isTelegramInternalUrl(uri);
}

// Route a raw incoming deep-link URI into the app.
export function handleIncomingLink(context: common.UIAbilityContext, rawUri: string): void {
  const uri = normalizeTgScheme(rawUri.trim());
  if (uri === '') {
    return;
  }
  // openmessage 走本地路由而不是 t.me —— 它带的是数字 id，没有对应的公开链接
  // 形式（私聊和无用户名的群根本没有 t.me 地址）。
  const target = parseOpenMessageLink(uri);
  if (target !== null) {
    const params: Record<string, Object> = { 'chatId': target.chatId };
    if (target.messageId > 0) {
      params['jumpTo'] = target.messageId;
    }
    navigateToChat(params).catch(logChatNavFailure);
    return;
  }
  // allowBrowser=false: a deep link that fails to resolve must NOT re-open the
  // system browser — that bounces browser → app → browser. Fail with a toast.
  openTelegramLink(context, tgSchemeToUrl(uri), false);
}
