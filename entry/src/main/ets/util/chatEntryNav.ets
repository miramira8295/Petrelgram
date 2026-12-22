import { getChatStore } from '../tdkit/Globals';
import { navigateToChat } from './chatNav';
import { shouldOpenDirectMessagesInbox } from './directMessagesInbox';
import { navigateToDirectMessagesTopics } from './profileNav';
import { PushOrigin } from './splitRouting';

export function openConversationTarget(
  params: Record<string, Object>,
  origin: PushOrigin = 'navbar'
): Promise<void> {
  const chatId = (params['chatId'] as number | undefined) ?? 0;
  const store = getChatStore();
  if (chatId !== 0 && shouldOpenDirectMessagesInbox(params, store.isAdministeredDirectMessagesGroup(chatId))) {
    const paramTitle = (params['title'] as string | undefined) ?? '';
    const title = paramTitle !== '' ? paramTitle : (store.entryOf(chatId)?.title ?? '');
    const directParams: Record<string, Object> = { 'chatId': chatId, 'title': title };
    navigateToDirectMessagesTopics(directParams, origin);
    return Promise.resolve();
  }
  return navigateToChat(params, origin);
}
