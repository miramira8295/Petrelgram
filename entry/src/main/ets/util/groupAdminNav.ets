import { queuePendingNav } from './pendingNav';
import { NavStackLike, snapshotOf, stackOf } from './navStacks';
import { decidePush, PushOrigin, StackAction, StackFrame } from './splitRouting';
import { CHAT_TAB_INDEX, KEY_MAIN_TAB } from './chatNav';

// 群管理全链路 HdsNavDestination 路由常量（Decision 2A：走 chat 栈，兼容平板分栏与侧滑返回）。
export const GROUP_ADMIN_DEST: string = 'GroupAdminPage';
export const GROUP_JOIN_REQUESTS_DEST: string = 'GroupJoinRequestsPage';
export const GROUP_MEMBERS_MANAGE_DEST: string = 'GroupMembersManagePage';
export const GROUP_PERMISSIONS_DEST: string = 'GroupPermissionsPage';
export const GROUP_ADMINS_LIST_DEST: string = 'GroupAdminsListPage';
export const GROUP_INVITE_LINKS_DEST: string = 'GroupInviteLinksPage';
export const GROUP_INFO_EDIT_DEST: string = 'GroupInfoEditPage';
export const GROUP_AUTO_DELETE_DEST: string = 'GroupAutoDeletePage';
export const GROUP_PINNED_MANAGE_DEST: string = 'GroupPinnedManagePage';
export const MEMBER_TAG_DEST: string = 'MemberTagPage';
export const MEMBER_PROMOTE_DEST: string = 'MemberPromotePage';
export const MEMBER_RESTRICT_DEST: string = 'MemberRestrictPage';
export const GROUP_EVENT_LOG_DEST: string = 'GroupEventLogPage';
export const GROUP_SAFETY_DEST: string = 'GroupSafetyPage';
export const GROUP_REACTIONS_DEST: string = 'GroupReactionsPage';
export const GROUP_TOPICS_DISCUSSION_DEST: string = 'GroupTopicsDiscussionPage';
export const GROUP_OWNERSHIP_DEST: string = 'GroupOwnershipPage';

export interface GroupAdminRouteParams {
  chatId: number;
  initialTab?: string;
  inviteLink?: string;
  inviteLinkName?: string;
  userId?: number;
  memberName?: string;
  memberInitials?: string;
  memberAvatar?: string;
  memberStatus?: string;
  memberTag?: string;
  isChannel?: boolean;
  isForum?: boolean;
  isBasicGroup?: boolean;
}

export function groupAdminFrameKey(name: string, param: Object | undefined): string {
  if (param === undefined || param === null) {
    return '';
  }
  const bag = param as Record<string, Object>;
  const chatId = (bag['chatId'] as number | undefined) ?? 0;
  const userId = (bag['userId'] as number | undefined) ?? 0;
  const inviteLink = (bag['inviteLink'] as string | undefined) ?? '';
  const initialTab = (bag['initialTab'] as string | undefined) ?? '';
  return `ga:${name}:${chatId}:${userId}:${initialTab}:${inviteLink}`;
}

function pushGroupAdminDest(
  dest: string, params: Record<string, Object>, origin: PushOrigin = 'content'
): void {
  const stack: NavStackLike | undefined = stackOf('chat');
  if (stack === undefined) {
    AppStorage.setOrCreate<number>(KEY_MAIN_TAB, CHAT_TAB_INDEX);
    queuePendingNav({
      tab: 'chat',
      kind: `ga:${dest}`,
      dest,
      params,
      origin
    });
    return;
  }
  if (AppStorage.get<number>(KEY_MAIN_TAB) !== CHAT_TAB_INDEX) {
    AppStorage.setOrCreate<number>(KEY_MAIN_TAB, CHAT_TAB_INDEX);
  }
  const target: StackFrame = { name: dest, key: groupAdminFrameKey(dest, params) };
  const snap: StackFrame[] = snapshotOf(stack, groupAdminFrameKey);
  const action: StackAction = decidePush(snap, origin, target);
  if (action === 'skip') {
    return;
  }
  if (action === 'clearAndPush') {
    stack.clear(false);
  }
  stack.pushPath({ name: dest, param: params });
}

export function navigateToGroupAdmin(chatId: number, origin: PushOrigin = 'content'): void {
  if (chatId === 0) {
    return;
  }
  pushGroupAdminDest(GROUP_ADMIN_DEST, { 'chatId': chatId }, origin);
}

export function navigateToGroupAdminSub(
  dest: string, params: Record<string, Object>, origin: PushOrigin = 'content'
): void {
  pushGroupAdminDest(dest, params, origin);
}

export function navigateToGroupJoinRequests(
  chatId: number, inviteLink: string = '', inviteLinkName: string = '', origin: PushOrigin = 'content'
): void {
  if (chatId === 0) {
    return;
  }
  pushGroupAdminDest(GROUP_JOIN_REQUESTS_DEST, {
    'chatId': chatId,
    'inviteLink': inviteLink,
    'inviteLinkName': inviteLinkName
  }, origin);
}

export function navigateToMemberPromote(params: Record<string, Object>, origin: PushOrigin = 'content'): void {
  pushGroupAdminDest(MEMBER_PROMOTE_DEST, params, origin);
}

export function navigateToMemberRestrict(params: Record<string, Object>, origin: PushOrigin = 'content'): void {
  pushGroupAdminDest(MEMBER_RESTRICT_DEST, params, origin);
}

export function navigateToMemberTag(params: Record<string, Object>, origin: PushOrigin = 'content'): void {
  pushGroupAdminDest(MEMBER_TAG_DEST, params, origin);
}

function stackChatIdAt(stack: NavStackLike, index: number): number {
  const param = stack.getParamByIndex(index) as Record<string, Object> | undefined;
  return param !== undefined && param !== null ? ((param['chatId'] as number | undefined) ?? 0) : 0;
}

// 基础群升级为超级群后 chatId 变化：弹掉旧 chatId 对应的所有栈帧，并切到新会话的管理首页。
export function replaceChatStackForUpgradedGroup(oldChatId: number, newChatId: number): void {
  const stack: NavStackLike | undefined = stackOf('chat');
  if (stack === undefined || newChatId === 0) {
    return;
  }
  const names: string[] = stack.getAllPathName();
  for (let i: number = names.length - 1; i >= 0; i--) {
    if (stackChatIdAt(stack, i) === oldChatId) {
      stack.pop(false);
    } else {
      break;
    }
  }
  const chatParam: Record<string, Object> = { 'chatId': newChatId };
  stack.pushPath({ name: 'ChatPage', param: chatParam });
  const adminParam: Record<string, Object> = { 'chatId': newChatId };
  stack.pushPath({ name: GROUP_ADMIN_DEST, param: adminParam });
}

// 解散群组后清理 chat 栈顶所有指向该群的页面，直接回到首页列表。
export function popChatStackForDeletedGroup(chatId: number): void {
  const stack: NavStackLike | undefined = stackOf('chat');
  if (stack === undefined || chatId === 0) {
    return;
  }
  const names: string[] = stack.getAllPathName();
  for (let i: number = names.length - 1; i >= 0; i--) {
    if (stackChatIdAt(stack, i) === chatId) {
      stack.pop(false);
    } else {
      break;
    }
  }
}
