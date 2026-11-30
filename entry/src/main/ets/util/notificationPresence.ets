// Navigation may show a new destination before the old one's hide/dispose callback.
let visibleOwner: number = 0;
let visibleSlotId: string = '';
let visibleChatId: number = 0;

export function showNoticeChat(owner: number, slotId: string, chatId: number): void {
  visibleOwner = owner;
  visibleSlotId = slotId;
  visibleChatId = chatId;
}

export function hideNoticeChat(owner: number): void {
  if (visibleOwner !== owner) { return; }
  visibleOwner = 0;
  visibleSlotId = '';
  visibleChatId = 0;
}

export function isVisibleNoticeChat(slotId: string, chatId: number): boolean {
  return chatId !== 0 && slotId === visibleSlotId && chatId === visibleChatId;
}
