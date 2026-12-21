import { showToast } from '../util/toast';
import { executeChatListDelete } from '../services/ChatListDeletion';
import { promptAction, UIContext } from '@kit.ArkUI';
import { getActiveTdUserId, getChatStore, getFolderStore, getTdClient } from '../tdkit/Globals';
import { TdClient } from '../tdkit/TdClient';
import { TdObject, TdRequest, TdError } from '../tdkit/TdTypes';
import { chatListOf } from './ListKey';
import { serializeFolderMutation } from './FolderApi';
import { ChatKind } from './ChatEntry';
import { effectiveUnread, messageIdOf } from './chatEntryFactory';
import { deleteChatRevoke } from './ClearHistoryOptions';
import { str } from '../util/strings';
import { logE } from '../util/log';

// Every chat-list context-menu action, as a plain TDLib call. The UI never
// mutates the store directly — TDLib echoes each change back as an update
// (updateChatPosition / updateChatNotificationSettings / ...) and ChatStore
// re-renders from that, so the list stays consistent with the server.

// TDLib treats "muted forever" as this sentinel, NOT 0xFFFFFFFF (which
// overflows int32 and is rejected).
export const MUTE_FOREVER: number = 2147483647;

// 曾经怀疑 MUTE_FOREVER 这个哨兵值会被服务端拒绝（现象是本地先生效、约
// 400ms 后被回退成"跟随默认"），因此一度改用 366 天。后来确认：那个回退是
// **服务端对通知设置变更的限流** —— 短时间内连续修改多个会话就会触发，
// 隔一会儿再点同一个会话就能成功。和 mute_for 的取值无关。
// 所以恢复用哨兵值，"永久静音"才是真的永久，不会一年后自己解除。
export const MUTE_LONG: number = MUTE_FOREVER;

export interface MuteOption {
  label: string;
  seconds: number;
}

export function muteOptions(): MuteOption[] {
  return [
    { label: str('ca_mute_1h'), seconds: 3600 },
    { label: str('ca_mute_8h'), seconds: 8 * 3600 },
    { label: str('ca_mute_2d'), seconds: 2 * 24 * 3600 },
    { label: str('ca_mute_forever'), seconds: MUTE_LONG }
  ];
}

function fail(what: string, e: TdError): void {
  logE(`ChatActions.${what} failed: ${e.message}`);
  showToast(str('ca_action_failed_msg', e.message), 2000);
}

// TDLib 的 chat 级方法都要求该会话在当前运行期"已加载"，否则一律拒为
// Wrong chat identifier specified。会话列表很长时，多数会话并不在最近活跃的
// 那批，从列表长按触发的操作就会莫名失败。getChat 会把它从数据库读回内存。
//
// 只用在用户主动触发的一次性操作上 —— 多一次往返换确定性是划算的；
// 高频路径（比如滚动时的批量读取）不该走这里。
function withChat(chatId: number, what: string, run: () => Promise<TdObject>): void {
  const load: TdRequest = { '@type': 'getChat' };
  load['chat_id'] = chatId;
  getTdClient().send(load)
    .then((): Promise<TdObject> => run())
    .catch((e: TdError) => { fail(what, e); });
}

export function togglePin(listKey: string, chatId: number, pinned: boolean): void {
  withChat(chatId, 'togglePin', (): Promise<TdObject> => {
    const req: TdRequest = { '@type': 'toggleChatIsPinned' };
    req['chat_list'] = chatListOf(listKey);
    req['chat_id'] = chatId;
    req['is_pinned'] = pinned;
    return getTdClient().send(req);
  });
}

// chatNotificationSettings 是一个**整体**：它有 8 个 use_default_* 开关，
// 只发其中一两个字段时，其余在 JSON 转换里全部缺省为 false —— 等于顺带声明
// "提示音、预览、置顶、提及也都不跟随默认"，而它们的值字段又是空的。
// 服务端会拒绝这一整套非法组合：本地先生效，约 400ms 后被整体回退成跟随默认。
//
// 所以必须先读回当前设置，只覆盖要改的字段，再把完整对象发回去。
// getChat 同时解决了另一个问题：TDLib 只认当前运行期加载过的会话，
// 冷会话直接调用会被拒为 Wrong chat identifier specified。
export async function changeChatNotificationSettings(client: TdClient, chatId: number,
  change: (settings: TdObject, chat: TdObject) => boolean): Promise<boolean> {
  const load: TdRequest = { '@type': 'getChat' };
  load['chat_id'] = chatId;
  const chat = await client.send(load);
  const current = chat['notification_settings'] as TdObject | undefined;
  if (current === undefined) { throw new Error('Missing chat notification settings'); }
  const settings: TdObject = { '@type': 'chatNotificationSettings' };
  for (const key of Object.keys(current)) { settings[key] = current[key]; }
  if (getTdClient() !== client || !change(settings, chat)) { return false; }
  const req: TdRequest = { '@type': 'setChatNotificationSettings' };
  req['chat_id'] = chatId;
  req['notification_settings'] = settings;
  await client.send(req);
  return true;
}

function updateChatNotificationSettings(
  chatId: number, mutate: (settings: TdObject) => void, what: string
): Promise<boolean> {
  const client = getTdClient();
  return changeChatNotificationSettings(client, chatId, (settings: TdObject): boolean => {
    mutate(settings);
    return true;
  }).catch((e: TdError): boolean => {
    if (getTdClient() === client) { fail(what, e); }
    return false;
  });
}

// 恢复成"跟随作用域默认值"。撤销操作需要它 —— 如果原本就是跟随默认，
// 用 setMute 回写会留下一条显式设置，和撤销前的状态并不等价。
export function useDefaultMute(chatId: number): Promise<boolean> {
  return updateChatNotificationSettings(chatId, (settings: TdObject): void => {
    settings['use_default_mute_for'] = true;
    settings['mute_for'] = 0;
  }, 'useDefaultMute');
}

// seconds = 0 unmutes; 长期静音传 MUTE_LONG。
export function setMute(chatId: number, seconds: number): Promise<boolean> {
  return updateChatNotificationSettings(chatId, (settings: TdObject): void => {
    settings['use_default_mute_for'] = false;
    settings['mute_for'] = seconds;
  }, 'setMute');
}

// Reads everything up to the newest message and clears a manual unread flag.
export function markAsRead(chatId: number, lastMessageId: number): void {
  const client = getTdClient();
  if (lastMessageId !== 0) {
    const view: TdRequest = { '@type': 'viewMessages' };
    view['chat_id'] = chatId;
    view['message_ids'] = [lastMessageId];
    view['force_read'] = true;
    client.send(view).catch((e: TdError) => { fail('markAsRead', e); });
  }
  markUnread(chatId, false);
}

export interface ChatReadState {
  lastMessageId: number;
  unreadMessages: boolean;
  markedUnread: boolean;
  unreadMentions: boolean;
  unreadReactions: boolean;
  unreadPollVotes: boolean;
}

export function chatReadStateOf(chat: TdObject): ChatReadState {
  const rawLast = chat['last_message'];
  const lastMsg: TdObject | null = rawLast !== undefined && rawLast !== null ? rawLast as TdObject : null;
  const lastMessageId: number = messageIdOf(lastMsg);
  const rawUnread: number = (chat['unread_count'] as number | undefined) ?? 0;
  const lastReadInboxId: number = (chat['last_read_inbox_message_id'] as number | undefined) ?? 0;
  return {
    lastMessageId,
    unreadMessages: effectiveUnread(rawUnread, lastReadInboxId, lastMessageId) > 0 && lastMessageId > 0,
    markedUnread: (chat['is_marked_as_unread'] as boolean | undefined) === true,
    unreadMentions: ((chat['unread_mention_count'] as number | undefined) ?? 0) > 0,
    unreadReactions: ((chat['unread_reaction_count'] as number | undefined) ?? 0) > 0,
    unreadPollVotes: ((chat['unread_poll_vote_count'] as number | undefined) ?? 0) > 0
  };
}

export function chatNeedsMarkRead(state: ChatReadState): boolean {
  return state.unreadMessages || state.markedUnread || state.unreadMentions ||
    state.unreadReactions || state.unreadPollVotes;
}

// Loads the current TDLib chat record (cold chats cannot be marked read before
// getChat), verifies it still has unread state, and clears unread messages,
// manual unread flag, mentions, reactions and poll votes for this client only.
export async function markChatRead(client: TdClient, chatId: number,
  shouldContinue?: () => boolean): Promise<boolean> {
  const stillActive = (): boolean => getTdClient() === client && (shouldContinue === undefined || shouldContinue());
  const load: TdRequest = { '@type': 'getChat' };
  load['chat_id'] = chatId;
  const chat = await client.send(load);
  if (!stillActive()) { return false; }
  const state = chatReadStateOf(chat);
  if (!chatNeedsMarkRead(state)) { return false; }
  let changed = false;
  if (state.unreadMessages) {
    if (!stillActive()) { return changed; }
    const view: TdRequest = { '@type': 'viewMessages' };
    view['chat_id'] = chatId;
    view['message_ids'] = [state.lastMessageId];
    view['force_read'] = true;
    await client.send(view);
    changed = true;
  }
  if (state.markedUnread) {
    if (!stillActive()) { return changed; }
    const req: TdRequest = { '@type': 'toggleChatIsMarkedAsUnread' };
    req['chat_id'] = chatId;
    req['is_marked_as_unread'] = false;
    await client.send(req);
    changed = true;
  }
  if (state.unreadMentions) {
    if (!stillActive()) { return changed; }
    const req: TdRequest = { '@type': 'readAllChatMentions' };
    req['chat_id'] = chatId;
    await client.send(req);
    changed = true;
  }
  if (state.unreadReactions) {
    if (!stillActive()) { return changed; }
    const req: TdRequest = { '@type': 'readAllChatReactions' };
    req['chat_id'] = chatId;
    await client.send(req);
    changed = true;
  }
  if (state.unreadPollVotes) {
    if (!stillActive()) { return changed; }
    const req: TdRequest = { '@type': 'readAllChatPollVotes' };
    req['chat_id'] = chatId;
    await client.send(req);
    changed = true;
  }
  return changed;
}

export function markUnread(chatId: number, unread: boolean): void {
  withChat(chatId, 'markUnread', (): Promise<TdObject> => {
    const req: TdRequest = { '@type': 'toggleChatIsMarkedAsUnread' };
    req['chat_id'] = chatId;
    req['is_marked_as_unread'] = unread;
    return getTdClient().send(req);
  });
}

export function setArchived(chatId: number, archived: boolean): void {
  withChat(chatId, 'setArchived', (): Promise<TdObject> => {
    const req: TdRequest = { '@type': 'addChatToList' };
    req['chat_id'] = chatId;
    req['chat_list'] = chatListOf(archived ? 'archive' : 'main');
    return getTdClient().send(req);
  });
}

// TDLib has no "add chat to folder" call: the whole folder must be read,
// edited and written back.
export async function setInFolder(folderId: number, chatId: number, include: boolean): Promise<void> {
  try {
    await serializeFolderMutation(async (): Promise<void> => {
      const client = getTdClient();
      const get: TdRequest = { '@type': 'getChatFolder' };
      get['chat_folder_id'] = folderId;
      const folder = await client.send(get);
      const included = (folder['included_chat_ids'] as number[] | undefined) ?? [];
      const next = include
        ? (included.includes(chatId) ? included : [...included, chatId])
        : included.filter((id: number) => id !== chatId);
      const pinned = (folder['pinned_chat_ids'] as number[] | undefined) ?? [];
      const excluded = (folder['excluded_chat_ids'] as number[] | undefined) ?? [];
      const nextFolder: TdObject = folder;
      nextFolder['included_chat_ids'] = next;
      // Explicit inclusion and exclusion are mutually exclusive.
      if (include) {
        nextFolder['excluded_chat_ids'] = excluded.filter((id: number) => id !== chatId);
      } else {
        nextFolder['pinned_chat_ids'] = pinned.filter((id: number) => id !== chatId);
      }
      const edit: TdRequest = { '@type': 'editChatFolder' };
      edit['chat_folder_id'] = folderId;
      edit['folder'] = nextFolder;
      const info = await client.send(edit);
      getFolderStore().applyServerFolderInfo(info);
    });
    showToast(include ? str('ca_added_to_folder') : str('ca_removed_from_folder'), 1500);
  } catch (e) {
    fail('setInFolder', e as TdError);
  }
}

// 「添加到文件夹」那一项要展开的子菜单内容。
//
// 原来这一项弹的是系统 ActionSheet（底部动作面板），标题里拿 `✓` 拼字符串
// 表示已在其中。桌面端 Telegram 的做法是**就地展开子菜单**、勾选项带 ✓，
// 交互层级少一层，也不用把整个菜单收掉。这个函数只负责把"有哪些文件夹、
// 这个会话在不在里面"算成一张表，画法留给菜单自己。
export interface FolderChoice {
  id: number;
  title: string;
  checked: boolean;
}

export function chatFolderChoices(chatId: number): FolderChoice[] {
  return getFolderStore().getFolders().map((folder): FolderChoice => ({
    id: folder.id,
    title: folder.title,
    checked: getChatStore().isInFolder(folder.id, chatId)
  }));
}

// 就地切换：在里面就移出，不在就加入。返回切换之后的状态，调用方据此更新勾选。
export function toggleChatFolder(chatId: number, folderId: number): boolean {
  const next: boolean = !getChatStore().isInFolder(folderId, chatId);
  setInFolder(folderId, chatId, next);
  return next;
}

export function showChatFolderPicker(uiContext: UIContext, chatId: number): void {
  const folders = getFolderStore().getFolders();
  if (folders.length === 0) {
    uiContext.getPromptAction().showToast({
      message: str('cl_no_folders'), duration: 1600
    });
    return;
  }
  const sheets: SheetInfo[] = folders.map((folder): SheetInfo => {
    const included = getChatStore().isInFolder(folder.id, chatId);
    return {
      title: included ? `${folder.title}  ✓` : folder.title,
      action: (): void => {
        setInFolder(folder.id, chatId, !getChatStore().isInFolder(folder.id, chatId));
      }
    };
  });
  uiContext.showActionSheet({
    title: str('cl_add_to_folder'),
    message: '',
    sheets: sheets
  });
}

// revoke: 为所有人清空，而不是只为自己清空。两种做法各有前置条件，见
// ClearHistoryOptions —— 调用方必须先按 chat 的能力位挑，不能硬写。
export function clearHistory(chatId: number, revoke: boolean): void {
  withChat(chatId, 'clearHistory', (): Promise<TdObject> => {
    const req: TdRequest = { '@type': 'deleteChatHistory' };
    req['chat_id'] = chatId;
    req['remove_from_chat_list'] = false;
    req['revoke'] = revoke;
    return getTdClient().send(req);
  });
}

// 屏蔽私聊对方。私聊的 chat_id 就是对方的 user_id，所以可以直接用；密聊不行
// （chat_id 是密聊会话 id，不是用户 id），调用方只对 private 开放这个入口。
export function blockPrivateChatSender(chatId: number): Promise<void> {
  const sender: TdObject = { '@type': 'messageSenderUser' };
  sender['user_id'] = chatId;
  const req: TdRequest = { '@type': 'setMessageSenderBlockList' };
  req['sender_id'] = sender;
  req['block_list'] = { '@type': 'blockListMain' } as TdObject;
  return getTdClient().send(req).then((): void => {});
}

// 屏蔽并删除。先屏蔽再删除：反过来的话，删除到屏蔽之间对方新发的消息会把
// 会话重新拉回列表，看起来像"删了又冒出来"。
// revoke 固定为 false 是安全的：这个入口只对 private 开放（见 blockPrivateChatSender
// 的注释），而 TDLib 对 User 类型的会话恒有 can_be_deleted_only_for_self=true
// （MessagesManager::can_delete_dialog 的 DialogType::User 分支返回 {true, …}）。
export function blockAndDeleteChat(chatId: number): Promise<boolean> {
  return deleteChatFromList(chatId, false, true);
}

async function deleteChatFromList(chatId: number, revoke: boolean, block: boolean): Promise<boolean> {
  const client = getTdClient();
  const selfId = getActiveTdUserId();
  const active = (): boolean => getTdClient() === client && getActiveTdUserId() === selfId;
  try {
    return await executeChatListDelete(client, chatId, revoke, block, active);
  } catch (e) {
    if (active()) { fail(block ? 'blockAndDelete' : 'deleteChat', e as TdError); }
    return false;
  }
}

// 退出群组/频道，并让它从所有会话列表里消失。
//
// 【为什么不只是 leaveChat】超级群和频道退出后，TDLib 会因为「不再是成员」自己
// 把会话从各个列表里摘掉；**普通群（basic group）不会**——退出后会话照旧留着、
// 历史还能看，于是「所有」和各个文件夹里一直挂着它（用户实测：会话列表长按退出
// 群组，文件夹里还在）。官方客户端的「退出群组」对普通群其实是两步：leaveChat
// 之后再 deleteChatHistory(remove_from_chat_list)。这里照做。
//
// 第二步失败只记日志：人已经退出去了，不能报「退出失败」；残留的会话用户还能
// 手动删。类型用 TDLib 返回的 chat.type 判，调用方不用自己传。
export async function leaveChatFully(chatId: number): Promise<void> {
  const client = getTdClient();
  const get: TdRequest = { '@type': 'getChat' };
  get['chat_id'] = chatId;
  const chat: TdObject = await client.send(get);
  const leave: TdRequest = { '@type': 'leaveChat' };
  leave['chat_id'] = chatId;
  await client.send(leave);
  const type = chat['type'] as TdObject | undefined;
  if (type?.['@type'] !== 'chatTypeBasicGroup') {
    return;
  }
  const remove: TdRequest = { '@type': 'deleteChatHistory' };
  remove['chat_id'] = chatId;
  remove['remove_from_chat_list'] = true;
  remove['revoke'] = false;
  try {
    await client.send(remove);
  } catch (e) {
    logE(`ChatActions.leaveChatFully remove failed: ${(e as TdError).message}`);
  }
}

// Groups/channels are left; private and secret chats are deleted from the list.
// ChatListDeletion closes secret chats first and deletes their local history
// with revoke=false after closure; the flags below describe the pre-close state.
// revoke 由会话的能力位决定，不能硬写 false：活跃密聊在 TDLib 里是
// {can_be_deleted_only_for_self:false, can_be_deleted_for_all_users:true}
// （"active secret chats can be deleted only for both users"），带 revoke=false
// 会直接报 "Can't delete history of X only for self"。
export function leaveOrDeleteChat(
  chatId: number, kind: ChatKind,
  canDeleteOnlyForSelf: boolean, canDeleteForAllUsers: boolean
): Promise<boolean> {
  if (kind === 'basicGroup' || kind === 'supergroup' || kind === 'channel') {
    return leaveChatFully(chatId).then((): boolean => true).catch((e: TdError): boolean => {
      fail('leaveChat', e); return false;
    });
  }
  return deleteChatFromList(chatId, deleteChatRevoke(canDeleteOnlyForSelf, canDeleteForAllUsers), false);
}

// Menu label for the destructive last item, by chat kind.
export function leaveLabel(kind: ChatKind): string {
  if (kind === 'channel') {
    return str('cp_leave_channel');
  }
  if (kind === 'basicGroup' || kind === 'supergroup') {
    return str('cp_leave_group');
  }
  return str('ca_delete_chat');
}

// A full sentence per kind rather than a verb spliced out of leaveLabel(). The
// caller used to do label.substring(0, 2) to get "退出" / "删除" — a character
// slice of display text, which yields "De" the moment the label is English.
export function leaveConfirmMessage(kind: ChatKind, title: string): string {
  if (kind === 'channel') {
    return str('ca_confirm_leave_channel', title);
  }
  if (kind === 'basicGroup' || kind === 'supergroup') {
    return str('ca_confirm_leave_group', title);
  }
  return str('ca_confirm_delete_chat', title);
}
