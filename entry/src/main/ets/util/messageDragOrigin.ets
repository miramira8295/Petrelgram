const ORIGIN_PREFIX: string = 'petrelgram-message-drag-v1:';
interface MessageDragOrigin { account: string; chatId: number; }
interface DragExtra { extraInfo?: string; }

export function messageDragOriginTag(account: string, chatId: number): string {
  if (account === '' || !Number.isFinite(chatId) || chatId === 0) { return ''; }
  const origin: MessageDragOrigin = { account, chatId };
  return ORIGIN_PREFIX + JSON.stringify(origin);
}

function parseOrigin(tag: string): MessageDragOrigin | null {
  if (tag.length > 4096 || !tag.startsWith(ORIGIN_PREFIX)) { return null; }
  try {
    const origin = JSON.parse(tag.substring(ORIGIN_PREFIX.length)) as MessageDragOrigin | null;
    if (origin !== null && typeof origin.account === 'string' && origin.account !== '' &&
      Number.isFinite(origin.chatId) && origin.chatId !== 0) { return origin; }
  } catch (_) {}
  return null;
}

export function isMessageDragTag(tag: string): boolean {
  return parseOrigin(tag) !== null;
}

export function isSameChatMessageDrag(tag: string, account: string, chatId: number): boolean {
  const origin = parseOrigin(tag);
  return origin !== null && origin.account === account && origin.chatId === chatId;
}

// ArkUI wraps DragItemInfo.extraInfo in the drop callback's JSON extraParams.
function dragExtraTag(extra?: string): string {
  if (!extra || extra.length > 8192) { return ''; }
  try {
    const parsed = JSON.parse(extra) as DragExtra | null;
    if (parsed !== null && typeof parsed.extraInfo === 'string') { return parsed.extraInfo; }
  } catch (_) {}
  return '';
}

export function isSameChatMessageDragExtra(extra: string | undefined, account: string, chatId: number): boolean {
  return isSameChatMessageDrag(dragExtraTag(extra), account, chatId);
}

// A file dragged out of SuperHub starts a new gesture and can retain the UDMF
// tag from the message that was originally placed there.
export function hasExternalDragSource(event: DragEvent, bundleName: string): boolean {
  try {
    const source = event.getDragSource();
    return bundleName !== '' && typeof source === 'string' && source.length > 0 && source !== bundleName;
  } catch (_) { return false; }
}

export function isMessageDragEvent(extra: string | undefined, externalSource: boolean): boolean {
  return isMessageDragTag(dragExtraTag(extra)) || (!externalSource && messageDragActive);
}

// 系统起拖路径上 extraParams 可能拿不到 extraInfo，进程内再留一条兜底信号：
// 消息拖拽进行中时聊天页同样不画接收提示。onDragEnd 可能不来，30 秒自动复位。
let messageDragActive: boolean = false;
let messageDragResetTimer: number = -1;

export function setMessageDragActive(active: boolean): void {
  messageDragActive = active;
  if (messageDragResetTimer !== -1) {
    clearTimeout(messageDragResetTimer);
    messageDragResetTimer = -1;
  }
  if (active) {
    messageDragResetTimer = setTimeout((): void => {
      messageDragActive = false;
      messageDragResetTimer = -1;
    }, 30000);
  }
}
