import { getTdClient } from '../tdkit/Globals';
import { TdError, TdObject, TdRequest } from '../tdkit/TdTypes';
import { str } from '../util/strings';
import {
  AdminRights, adminRightsFromTd, adminRightsToTd, allAdminRights, isActiveCreatorStatus
} from '../util/adminRights';
import {
  GroupPermissions, allPermissions, defaultPermissions, permissionsFromTd, permissionsToTd
} from '../util/chatPermissions';
import {
  AvailableReactionsMode, AvailableReactionsState, ChatEventItem, TransferEligibility,
  buildAvailableReactionsTd, buildChatEventLogFilters, parseAvailableReactionsState,
  parseChatEvent, parseTransferEligibility
} from '../util/groupEventModel';

// Group / channel administration. Every call goes straight to TDLib; the
// server rejects anything the current user lacks rights for, so the UI only
// hides what it knows is unavailable and surfaces server errors verbatim.

export type AdminChatKind = 'basic' | 'supergroup' | 'channel';

// 一位成员当前的状态。提权/限制面板都必须先读它再回填，绝不能凭空写一组
// 权限上去——那会把对方原有的头衔和勾选冲掉。
export interface MemberStatusInfo {
  type: string;            // chatMemberStatus* 的 @type，'' 表示读不到
  customTitle: string;
  tag: string;
  canBeEdited: boolean;
  rights: AdminRights;
  permissions: GroupPermissions;
  isMember: boolean;
  restrictedUntil: number; // 绝对秒级时间戳，0 = 永久
  bannedUntil: number;     // 绝对秒级时间戳，0 = 永久
  joinedDate: number;
}

export interface AdminRow {
  userId: number;
  isCreator: boolean;
  customTitle: string;
  canBeEdited: boolean;
}

export interface InviteLinkRow {
  link: string;
  name: string;
  creatorUserId: number;
  date: number;
  editDate: number;
  expirationDate: number;
  memberLimit: number;
  memberCount: number;
  pendingJoinRequestCount: number;
  createsJoinRequest: boolean;
  isRevoked: boolean;
  isPrimary: boolean;
}

export interface InviteLinkPage {
  links: InviteLinkRow[];
  totalCount: number;
  hasMore: boolean;
}

export interface InviteLinkCreatorCount {
  userId: number;
  inviteLinkCount: number;
  revokedInviteLinkCount: number;
}

export interface InviteLinkMemberRow {
  userId: number;
  joinedChatDate: number;
  viaChatFolderInviteLink: boolean;
  approverUserId: number;
}

export interface InviteLinkMembersPage {
  members: InviteLinkMemberRow[];
  totalCount: number;
  hasMore: boolean;
}

export interface JoinRequestRow {
  userId: number;
  date: number;
  bio: string;
}

export interface JoinRequestsPage {
  requests: JoinRequestRow[];
  totalCount: number;
  hasMore: boolean;
}

export interface SupergroupMemberRow {
  userId: number;
  tag: string;
  statusType: string;
  isMember: boolean;
  canBeEdited: boolean;
  isCreator: boolean;
  isAdmin: boolean;
  restrictedUntil: number;
  bannedUntil: number;
  joinedDate: number;
}

export interface SupergroupMembersPage {
  members: SupergroupMemberRow[];
  totalCount: number;
  hasMore: boolean;
}

export interface GroupAdminSnapshot {
  chatId: number;
  selfUserId: number;
  chatKind: AdminChatKind;
  supergroupId: number;
  basicGroupId: number;
  isForum: boolean;
  title: string;
  description: string;
  username: string;
  avatarFileId: number;
  memberCount: number;
  adminCount: number;
  restrictedCount: number;
  bannedCount: number;
  slowModeDelay: number;
  autoDeleteTime: number;
  joinByRequest: boolean;
  isAllHistoryAvailable: boolean;
  canGetMembers: boolean;
  permissions: GroupPermissions;
  viewerIsCreator: boolean;
  viewerStatusType: string;
  viewerRights: AdminRights;
  pendingJoinRequestsCount: number;
  pendingJoinRequestUserIds: number[];
  primaryInviteLink: string;
  hasProtectedContent: boolean;
  availableReactions: AvailableReactionsState;
  hasForumTabs: boolean;
  joinToSendMessages: boolean;
  hasHiddenMembers: boolean;
  canHideMembers: boolean;
  hasAggressiveAntiSpamEnabled: boolean;
  canToggleAggressiveAntiSpam: boolean;
  linkedChatId: number;
  fullInfoLoaded?: boolean;
  fullInfoError?: string;
  canBeDeletedForAllUsers?: boolean;
  hasMultipleUsernames?: boolean;
}

export interface ChatEventLogPage {
  events: ChatEventItem[];
  hasMore: boolean;
  lastEventId: string;
}

export interface DiscussionChatOption {
  chatId: number;
  title: string;
  username: string;
  avatarFileId: number;
  memberCount: number;
  isBasicGroup?: boolean;
  isAllHistoryAvailable?: boolean;
}

export async function setChatTitle(chatId: number, title: string): Promise<void> {
  const request: TdRequest = { '@type': 'setChatTitle' };
  request['chat_id'] = chatId;
  request['title'] = title;
  await getTdClient().send(request, 15000);
}

export async function setChatDescription(chatId: number, description: string): Promise<void> {
  const request: TdRequest = { '@type': 'setChatDescription' };
  request['chat_id'] = chatId;
  request['description'] = description;
  await getTdClient().send(request, 15000);
}

export async function setChatPhotoFromFile(chatId: number, path: string): Promise<void> {
  const inputFile: TdObject = { '@type': 'inputFileLocal' };
  inputFile['path'] = path;
  const photo: TdObject = { '@type': 'inputChatPhotoStatic' };
  photo['photo'] = inputFile;
  const request: TdRequest = { '@type': 'setChatPhoto' };
  request['chat_id'] = chatId;
  request['photo'] = photo;
  await getTdClient().send(request, 30000);
}

export async function setChatPermissions(
  chatId: number, permissions: GroupPermissions
): Promise<void> {
  const request: TdRequest = { '@type': 'setChatPermissions' };
  request['chat_id'] = chatId;
  request['permissions'] = permissionsToTd(permissions);
  await getTdClient().send(request, 15000);
}

export async function setSlowMode(chatId: number, seconds: number): Promise<void> {
  const request: TdRequest = { '@type': 'setChatSlowModeDelay' };
  request['chat_id'] = chatId;
  request['slow_mode_delay'] = seconds;
  await getTdClient().send(request, 15000);
}

export async function getAdministrators(chatId: number): Promise<AdminRow[]> {
  // getChatAdministrators 走 TDLib 本地缓存，会又旧又缺：真机对过账——官方端
  // 刚给成员设的头衔，这里的名单既没有那个人、连老管理员的头衔都是空串。
  // 超级群改走 getSupergroupMembers(administratorsFilter)，它强制到服务器取，
  // status 里的 custom_title 是新鲜的。普通群没有这条通道，保留缓存路径
  // （普通群本来也没有头衔一说）。
  const chatReq: TdRequest = { '@type': 'getChat' };
  chatReq['chat_id'] = chatId;
  const chat = await getTdClient().send(chatReq, 15000);
  const type = chat['type'] as TdObject | undefined;
  const supergroupId: number = type !== undefined &&
    ((type['@type'] as string | undefined) ?? '') === 'chatTypeSupergroup'
    ? ((type['supergroup_id'] as number | undefined) ?? 0) : 0;
  if (supergroupId > 0) {
    const req: TdRequest = { '@type': 'getSupergroupMembers' };
    req['supergroup_id'] = supergroupId;
    req['filter'] = { '@type': 'supergroupMembersFilterAdministrators' } as TdObject;
    req['offset'] = 0;
    req['limit'] = 200;
    const res = await getTdClient().send(req, 15000);
    return ((res['members'] as TdObject[] | undefined) ?? []).map(
      (m: TdObject): AdminRow => {
        const sender = m['member_id'] as TdObject | undefined;
        const status = m['status'] as TdObject | undefined;
        const statusType: string = status !== undefined
          ? ((status['@type'] as string | undefined) ?? '') : '';
        const outerTag: string = ((m['tag'] as string | undefined) ?? '').trim();
        const fallbackTitle: string = status !== undefined
          ? ((status['custom_title'] as string | undefined) ?? '').trim() : '';
        return {
          userId: sender !== undefined ? ((sender['user_id'] as number | undefined) ?? 0) : 0,
          isCreator: statusType === 'chatMemberStatusCreator',
          customTitle: outerTag !== '' ? outerTag : fallbackTitle,
          canBeEdited: statusType !== 'chatMemberStatusCreator' && (status?.['can_be_edited'] === true)
        };
      }).filter((r: AdminRow): boolean => r.userId > 0);
  }
  const req: TdRequest = { '@type': 'getChatAdministrators' };
  req['chat_id'] = chatId;
  const pair: TdObject[] = await Promise.all([
    getTdClient().send({ '@type': 'getMe' } as TdRequest, 15000).catch((): TdObject => ({})),
    getTdClient().send(req, 15000)
  ]);
  const meRes: TdObject = pair[0];
  const result: TdObject = pair[1];
  const selfUserId: number = (meRes['id'] as number | undefined) ?? 0;
  const bgId: number = (type?.['basic_group_id'] as number | undefined) ?? 0;
  let viewerIsCreator: boolean = false;
  if (bgId > 0) {
    const bgReq: TdRequest = { '@type': 'getBasicGroup' };
    bgReq['basic_group_id'] = bgId;
    const bg = await getTdClient().send(bgReq, 10000).catch((): TdObject => ({}));
    viewerIsCreator = isActiveCreatorStatus(bg['status'] as TdObject | undefined);
  }
  return ((result['administrators'] as TdObject[] | undefined) ?? []).map(
    (row: TdObject): AdminRow => {
      const uid = (row['user_id'] as number | undefined) ?? 0;
      const isCreator = (row['is_owner'] as boolean | undefined) ?? false;
      return {
        userId: uid,
        isCreator,
        customTitle: (row['custom_title'] as string | undefined) ?? '',
        canBeEdited: !isCreator && viewerIsCreator && uid !== selfUserId
      };
    }
  );
}

function memberSender(userId: number): TdObject {
  const sender: TdObject = { '@type': 'messageSenderUser' };
  sender['user_id'] = userId;
  return sender;
}

// 读出一位成员当前的状态。提权/限制面板开场就调它——先读后写是这条路径上
// 唯一安全的做法：TDLib 的 setChatMemberStatus 是整体覆盖，没有"只改一项"。
export async function getMemberStatus(
  chatId: number, userId: number
): Promise<MemberStatusInfo> {
  const request: TdRequest = { '@type': 'getChatMember' };
  request['chat_id'] = chatId;
  request['member_id'] = memberSender(userId);
  const result = await getTdClient().send(request, 15000);
  const status = result['status'] as TdObject | undefined;
  const type = (status?.['@type'] as string | undefined) ?? '';
  const isCreator = type === 'chatMemberStatusCreator';
  const outerTag = ((result['tag'] as string | undefined) ?? '').trim();
  const fallbackTitle = ((status?.['custom_title'] as string | undefined) ?? '').trim();
  const resolvedTag = outerTag !== '' ? outerTag : fallbackTitle;
  return {
    type,
    customTitle: resolvedTag,
    tag: resolvedTag,
    canBeEdited: !isCreator && (status?.['can_be_edited'] === true),
    rights: isCreator
      ? allAdminRights(true)
      : adminRightsFromTd(status?.['rights'] as TdObject | undefined),
    // 只有 restricted 带 permissions；其余状态下这个字段没有意义，交给
    // 调用方拿群默认权限兜底。
    permissions: type === 'chatMemberStatusRestricted'
      ? permissionsFromTd(status?.['permissions'] as TdObject | undefined)
      : allPermissions(true),
    isMember: type === 'chatMemberStatusRestricted'
      ? ((status?.['is_member'] as boolean | undefined) ?? false)
      : (isCreator
        ? (status?.['is_member'] !== false)
        : (type === 'chatMemberStatusMember' || type === 'chatMemberStatusAdministrator')),
    restrictedUntil: (status?.['restricted_until_date'] as number | undefined) ?? 0,
    bannedUntil: (status?.['banned_until_date'] as number | undefined) ?? 0,
    joinedDate: (result['joined_chat_date'] as number | undefined) ?? 0
  };
}

export async function promoteMemberStatusOnly(
  chatId: number, userId: number, rights: AdminRights
): Promise<void> {
  const status: TdObject = { '@type': 'chatMemberStatusAdministrator' };
  status['rights'] = adminRightsToTd(rights);
  const request: TdRequest = { '@type': 'setChatMemberStatus' };
  request['chat_id'] = chatId;
  request['member_id'] = memberSender(userId);
  request['status'] = status;
  await getTdClient().send(request, 15000);
}

// 提为管理员 / 改管理员权限。TDLib 1.8.72 已从 chatMemberStatusAdministrator 移除
// custom_title，改用外层 chatMember.tag + setChatMemberTag；这里按变化单独写入标签。
export async function promoteMember(
  chatId: number, userId: number, customTitle: string, rights: AdminRights,
  previousTitle?: string
): Promise<void> {
  await promoteMemberStatusOnly(chatId, userId, rights);
  const nextTitle = customTitle.trim();
  const prevTitle = (previousTitle ?? '').trim();
  if (nextTitle !== prevTitle) {
    await setMemberTag(chatId, userId, nextTitle);
  }
}

// 群成员标签（chatMemberTag）。和管理员头衔是两套东西：任何成员都能被打标，
// 全员可见，由带 can_manage_tags 权限的管理员设置；0-16 字符、不支持表情，
// 超限或带表情服务端会拒。空串即清除。
export async function setMemberTag(
  chatId: number, userId: number, tag: string
): Promise<void> {
  const request: TdRequest = { '@type': 'setChatMemberTag' };
  request['chat_id'] = chatId;
  request['user_id'] = userId;
  request['tag'] = tag.trim();
  await getTdClient().send(request, 15000);
}

export async function demoteMember(chatId: number, userId: number): Promise<void> {
  const status: TdObject = { '@type': 'chatMemberStatusMember' };
  const request: TdRequest = { '@type': 'setChatMemberStatus' };
  request['chat_id'] = chatId;
  request['member_id'] = memberSender(userId);
  request['status'] = status;
  await getTdClient().send(request, 15000);
}

// 限制一位成员。untilDate = 0 表示永久；isMember=false 会把人踢出去，所以
// 面板上一律传 true——限制的语义是"留在群里但受限"。
export async function restrictMember(
  chatId: number, userId: number, permissions: GroupPermissions,
  untilDate: number, isMember: boolean
): Promise<void> {
  const status: TdObject = { '@type': 'chatMemberStatusRestricted' };
  status['is_member'] = isMember;
  status['restricted_until_date'] = untilDate;
  status['permissions'] = permissionsToTd(permissions);
  const request: TdRequest = { '@type': 'setChatMemberStatus' };
  request['chat_id'] = chatId;
  request['member_id'] = memberSender(userId);
  request['status'] = status;
  await getTdClient().send(request, 15000);
}

export async function banMember(
  chatId: number, userId: number, revokeMessages: boolean
): Promise<void> {
  const request: TdRequest = { '@type': 'banChatMember' };
  request['chat_id'] = chatId;
  request['member_id'] = memberSender(userId);
  request['banned_until_date'] = 0; // 0 = forever
  request['revoke_messages'] = revokeMessages;
  await getTdClient().send(request, 15000);
}

// 移出群组：把成员状态设成 left。
//
// 和 banMember 是两件事——banChatMember 是**永久封禁**（进黑名单，加不回来），
// 这里只是把人请出去，之后还能重新加入或被邀请。管理员日常要的是后者。
export async function removeMember(chatId: number, userId: number): Promise<void> {
  const status: TdObject = { '@type': 'chatMemberStatusLeft' };
  const request: TdRequest = { '@type': 'setChatMemberStatus' };
  request['chat_id'] = chatId;
  request['member_id'] = memberSender(userId);
  request['status'] = status;
  await getTdClient().send(request, 15000);
}

export async function deleteMessagesFromSender(chatId: number, userId: number): Promise<void> {
  const request: TdRequest = { '@type': 'deleteChatMessagesBySender' };
  request['chat_id'] = chatId;
  request['sender_id'] = memberSender(userId);
  await getTdClient().send(request, 20000);
}

// Add existing contacts to a group. TDLib returns the users it could not add
// (privacy settings) instead of failing the whole call.
export async function addMembers(chatId: number, userIds: number[]): Promise<number> {
  const request: TdRequest = { '@type': 'addChatMembers' };
  request['chat_id'] = chatId;
  request['user_ids'] = userIds;
  const result = await getTdClient().send(request, 20000);
  const failed = (result['failed_to_add_members'] as TdObject[] | undefined) ?? [];
  return userIds.length - failed.length;
}

// Public username for a supergroup/channel ('' makes it private).
export async function setPublicUsername(supergroupId: number, username: string): Promise<void> {
  const request: TdRequest = { '@type': 'setSupergroupUsername' };
  request['supergroup_id'] = supergroupId;
  request['username'] = username;
  await getTdClient().send(request, 15000);
}

export async function checkUsernameAvailable(chatId: number, username: string): Promise<string> {
  const request: TdRequest = { '@type': 'checkChatUsername' };
  request['chat_id'] = chatId;
  request['username'] = username;
  const result = await getTdClient().send(request, 12000);
  const type = (result['@type'] as string | undefined) ?? '';
  if (type === 'checkChatUsernameResultOk') { return ''; }
  if (type === 'checkChatUsernameResultUsernameInvalid') { return str('ca_username_invalid'); }
  if (type === 'checkChatUsernameResultUsernameOccupied') { return str('ae_username_taken'); }
  if (type === 'checkChatUsernameResultPublicChatsTooMany') { return str('ca_public_limit'); }
  if (type === 'checkChatUsernameResultPublicGroupsUnavailable') { return str('ca_cannot_public'); }
  return str('ca_username_unavailable');
}

// Bulk-delete every message in a date range (admins only).
export async function deleteMessagesByDate(
  chatId: number, minDate: number, maxDate: number
): Promise<void> {
  const request: TdRequest = { '@type': 'deleteChatMessagesByDate' };
  request['chat_id'] = chatId;
  request['min_date'] = minDate;
  request['max_date'] = maxDate;
  request['revoke'] = true;
  await getTdClient().send(request, 20000);
}

function parseInviteLinkRow(row: TdObject): InviteLinkRow {
  return {
    link: (row['invite_link'] as string | undefined) ?? '',
    name: (row['name'] as string | undefined) ?? '',
    creatorUserId: (row['creator_user_id'] as number | undefined) ?? 0,
    date: (row['date'] as number | undefined) ?? 0,
    editDate: (row['edit_date'] as number | undefined) ?? 0,
    expirationDate: (row['expiration_date'] as number | undefined) ?? 0,
    memberLimit: (row['member_limit'] as number | undefined) ?? 0,
    memberCount: (row['member_count'] as number | undefined) ?? 0,
    pendingJoinRequestCount: (row['pending_join_request_count'] as number | undefined) ?? 0,
    createsJoinRequest: (row['creates_join_request'] as boolean | undefined) ?? false,
    isRevoked: (row['is_revoked'] as boolean | undefined) ?? false,
    isPrimary: (row['is_primary'] as boolean | undefined) ?? false
  };
}

async function resolveCreatorUserId(creatorUserId: number): Promise<number> {
  if (creatorUserId > 0) {
    return creatorUserId;
  }
  const me = await getTdClient().send({ '@type': 'getMe' } as TdRequest, 12000);
  return (me['id'] as number | undefined) ?? 0;
}

export async function getInviteLinksPage(
  chatId: number, creatorUserId: number, isRevoked: boolean = false,
  offsetDate: number = 0, offsetInviteLink: string = '', limit: number = 50
): Promise<InviteLinkPage> {
  const resolvedCreator = await resolveCreatorUserId(creatorUserId);
  const request: TdRequest = { '@type': 'getChatInviteLinks' };
  request['chat_id'] = chatId;
  request['creator_user_id'] = resolvedCreator;
  request['is_revoked'] = isRevoked;
  request['offset_date'] = offsetDate;
  request['offset_invite_link'] = offsetInviteLink;
  request['limit'] = limit;
  const result = await getTdClient().send(request, 15000);
  const links = ((result['invite_links'] as TdObject[] | undefined) ?? []).map(parseInviteLinkRow);
  const totalCount = (result['total_count'] as number | undefined) ?? links.length;
  return { links, totalCount, hasMore: links.length >= limit };
}

export async function getInviteLinks(chatId: number, creatorUserId: number): Promise<InviteLinkRow[]> {
  const page = await getInviteLinksPage(chatId, creatorUserId, false, 0, '', 50);
  return page.links;
}

export async function getInviteLinkCounts(chatId: number): Promise<InviteLinkCreatorCount[]> {
  const request: TdRequest = { '@type': 'getChatInviteLinkCounts' };
  request['chat_id'] = chatId;
  const result = await getTdClient().send(request, 15000);
  return ((result['invite_link_counts'] as TdObject[] | undefined) ?? []).map(
    (row: TdObject): InviteLinkCreatorCount => ({
      userId: (row['user_id'] as number | undefined) ?? 0,
      inviteLinkCount: (row['invite_link_count'] as number | undefined) ?? 0,
      revokedInviteLinkCount: (row['revoked_invite_link_count'] as number | undefined) ?? 0
    })
  ).filter((item: InviteLinkCreatorCount): boolean => item.userId > 0);
}

export async function createInviteLinkFull(
  chatId: number, name: string, expirationDate: number, memberLimit: number, needsApproval: boolean
): Promise<InviteLinkRow> {
  const request: TdRequest = { '@type': 'createChatInviteLink' };
  request['chat_id'] = chatId;
  request['name'] = name.trim();
  request['expiration_date'] = expirationDate > 0 ? expirationDate : 0;
  request['member_limit'] = needsApproval ? 0 : memberLimit;
  request['creates_join_request'] = needsApproval;
  const result = await getTdClient().send(request, 15000);
  return parseInviteLinkRow(result);
}

export async function createInviteLink(
  chatId: number, name: string, memberLimit: number, needsApproval: boolean
): Promise<string> {
  const row = await createInviteLinkFull(chatId, name, 0, memberLimit, needsApproval);
  return row.link;
}

export async function editInviteLink(
  chatId: number, link: string, name: string, expirationDate: number,
  memberLimit: number, needsApproval: boolean
): Promise<InviteLinkRow> {
  const request: TdRequest = { '@type': 'editChatInviteLink' };
  request['chat_id'] = chatId;
  request['invite_link'] = link;
  request['name'] = name.trim();
  request['expiration_date'] = expirationDate > 0 ? expirationDate : 0;
  request['member_limit'] = needsApproval ? 0 : memberLimit;
  request['creates_join_request'] = needsApproval;
  const result = await getTdClient().send(request, 15000);
  return parseInviteLinkRow(result);
}

export async function revokeInviteLink(chatId: number, link: string): Promise<void> {
  const request: TdRequest = { '@type': 'revokeChatInviteLink' };
  request['chat_id'] = chatId;
  request['invite_link'] = link;
  await getTdClient().send(request, 15000);
}

// A2: 重置主邀请链接（旧主链接立即失效并生成新主链接）。
export async function replacePrimaryInviteLink(chatId: number): Promise<InviteLinkRow> {
  const request: TdRequest = { '@type': 'replacePrimaryChatInviteLink' };
  request['chat_id'] = chatId;
  const result = await getTdClient().send(request, 15000);
  return parseInviteLinkRow(result);
}

// A2: 查看通过指定邀请链接加入的成员。
export async function getInviteLinkMembers(
  chatId: number, link: string, offsetJoinedDate: number = 0,
  offsetUserId: number = 0, limit: number = 50
): Promise<InviteLinkMembersPage> {
  const request: TdRequest = { '@type': 'getChatInviteLinkMembers' };
  request['chat_id'] = chatId;
  request['invite_link'] = link;
  request['limit'] = limit;
  if (offsetJoinedDate > 0 && offsetUserId > 0) {
    const offsetMember: TdObject = { '@type': 'chatInviteLinkMember' };
    offsetMember['user_id'] = offsetUserId;
    offsetMember['joined_chat_date'] = offsetJoinedDate;
    request['offset_member'] = offsetMember;
  }
  const result = await getTdClient().send(request, 15000);
  const members = ((result['members'] as TdObject[] | undefined) ?? []).map(
    (row: TdObject): InviteLinkMemberRow => ({
      userId: (row['user_id'] as number | undefined) ?? 0,
      joinedChatDate: (row['joined_chat_date'] as number | undefined) ?? 0,
      viaChatFolderInviteLink: (row['via_chat_folder_invite_link'] as boolean | undefined) ?? false,
      approverUserId: (row['approver_user_id'] as number | undefined) ?? 0
    })
  ).filter((item: InviteLinkMemberRow): boolean => item.userId > 0);
  const totalCount = (result['total_count'] as number | undefined) ?? members.length;
  return { members, totalCount, hasMore: members.length >= limit };
}

// A2: 删除单条已撤销链接。
export async function deleteRevokedInviteLink(chatId: number, link: string): Promise<void> {
  const request: TdRequest = { '@type': 'deleteRevokedChatInviteLink' };
  request['chat_id'] = chatId;
  request['invite_link'] = link;
  await getTdClient().send(request, 15000);
}

// A2: 清空某创建者全部已撤销链接。
export async function deleteAllRevokedInviteLinks(chatId: number, creatorUserId: number): Promise<void> {
  const resolvedCreator = await resolveCreatorUserId(creatorUserId);
  const request: TdRequest = { '@type': 'deleteAllRevokedChatInviteLinks' };
  request['chat_id'] = chatId;
  request['creator_user_id'] = resolvedCreator;
  await getTdClient().send(request, 15000);
}

export async function getJoinRequestsPage(
  chatId: number, inviteLink: string = '', query: string = '',
  offsetDate: number = 0, offsetUserId: number = 0, limit: number = 50
): Promise<JoinRequestsPage> {
  const request: TdRequest = { '@type': 'getChatJoinRequests' };
  request['chat_id'] = chatId;
  request['invite_link'] = inviteLink;
  request['query'] = query;
  request['limit'] = limit;
  if (offsetDate > 0 && offsetUserId > 0) {
    const offsetReq: TdObject = { '@type': 'chatJoinRequest' };
    offsetReq['user_id'] = offsetUserId;
    offsetReq['date'] = offsetDate;
    offsetReq['bio'] = '';
    request['offset_request'] = offsetReq;
  }
  const result = await getTdClient().send(request, 15000);
  const requests = ((result['requests'] as TdObject[] | undefined) ?? []).map(
    (row: TdObject): JoinRequestRow => ({
      userId: (row['user_id'] as number | undefined) ?? 0,
      date: (row['date'] as number | undefined) ?? 0,
      bio: (row['bio'] as string | undefined) ?? ''
    })
  ).filter((item: JoinRequestRow): boolean => item.userId > 0);
  const totalCount = (result['total_count'] as number | undefined) ?? requests.length;
  return { requests, totalCount, hasMore: requests.length >= limit };
}

export async function getJoinRequests(chatId: number): Promise<JoinRequestRow[]> {
  const page = await getJoinRequestsPage(chatId, '', '', 0, 0, 50);
  return page.requests;
}

export async function processJoinRequest(
  chatId: number, userId: number, approve: boolean
): Promise<void> {
  const request: TdRequest = { '@type': 'processChatJoinRequest' };
  request['chat_id'] = chatId;
  request['user_id'] = userId;
  request['approve'] = approve;
  await getTdClient().send(request, 15000);
}

// A1: 一键批量通过或拒绝待处理入群申请（按指定链接或全部）。
export async function processAllJoinRequests(
  chatId: number, inviteLink: string, approve: boolean
): Promise<void> {
  const request: TdRequest = { '@type': 'processChatJoinRequests' };
  request['chat_id'] = chatId;
  request['invite_link'] = inviteLink;
  request['approve'] = approve;
  await getTdClient().send(request, 20000);
}

export async function unrestrictMember(chatId: number, userId: number, isMember: boolean): Promise<void> {
  const status: TdObject = { '@type': isMember ? 'chatMemberStatusMember' : 'chatMemberStatusLeft' };
  const request: TdRequest = { '@type': 'setChatMemberStatus' };
  request['chat_id'] = chatId;
  request['member_id'] = memberSender(userId);
  request['status'] = status;
  await getTdClient().send(request, 15000);
}

export async function unbanMember(chatId: number, userId: number): Promise<void> {
  const status: TdObject = { '@type': 'chatMemberStatusLeft' };
  const request: TdRequest = { '@type': 'setChatMemberStatus' };
  request['chat_id'] = chatId;
  request['member_id'] = memberSender(userId);
  request['status'] = status;
  await getTdClient().send(request, 15000);
}

export async function getSupergroupMembersPage(
  supergroupId: number, filterKind: string, query: string = '',
  offset: number = 0, limit: number = 50
): Promise<SupergroupMembersPage> {
  const req: TdRequest = { '@type': 'getSupergroupMembers' };
  req['supergroup_id'] = supergroupId;
  let filterObj: TdObject;
  if (filterKind === 'restricted') {
    filterObj = { '@type': 'supergroupMembersFilterRestricted', 'query': query };
  } else if (filterKind === 'banned') {
    filterObj = { '@type': 'supergroupMembersFilterBanned', 'query': query };
  } else if (filterKind === 'administrators') {
    filterObj = { '@type': 'supergroupMembersFilterAdministrators' };
  } else if (filterKind === 'search' && query.trim() !== '') {
    filterObj = { '@type': 'supergroupMembersFilterSearch', 'query': query.trim() };
  } else {
    filterObj = { '@type': 'supergroupMembersFilterRecent' };
  }
  req['filter'] = filterObj;
  req['offset'] = offset;
  req['limit'] = limit;
  const res = await getTdClient().send(req, 15000);
  const members = ((res['members'] as TdObject[] | undefined) ?? []).map((m: TdObject): SupergroupMemberRow => {
    const sender = m['member_id'] as TdObject | undefined;
    const status = m['status'] as TdObject | undefined;
    const statusType = (status?.['@type'] as string | undefined) ?? '';
    const isCreator = statusType === 'chatMemberStatusCreator';
    const isAdmin = statusType === 'chatMemberStatusAdministrator';
    const isMember = statusType === 'chatMemberStatusRestricted'
      ? ((status?.['is_member'] as boolean | undefined) ?? false)
      : (isCreator ? (status?.['is_member'] !== false)
        : (statusType === 'chatMemberStatusMember' || isAdmin));
    const outerTag = ((m['tag'] as string | undefined) ?? '').trim();
    const fallbackTitle = ((status?.['custom_title'] as string | undefined) ?? '').trim();
    return {
      userId: sender !== undefined ? ((sender['user_id'] as number | undefined) ?? 0) : 0,
      tag: outerTag !== '' ? outerTag : fallbackTitle,
      statusType,
      isMember,
      canBeEdited: !isCreator && (status?.['can_be_edited'] === true),
      isCreator,
      isAdmin,
      restrictedUntil: (status?.['restricted_until_date'] as number | undefined) ?? 0,
      bannedUntil: (status?.['banned_until_date'] as number | undefined) ?? 0,
      joinedDate: (m['joined_chat_date'] as number | undefined) ?? 0
    };
  }).filter((r: SupergroupMemberRow): boolean => r.userId > 0);
  const totalCount = (res['total_count'] as number | undefined) ?? members.length;
  return { members, totalCount, hasMore: members.length >= limit };
}

export async function setJoinByRequest(supergroupId: number, enabled: boolean): Promise<void> {
  const req: TdRequest = { '@type': 'toggleSupergroupJoinByRequest' };
  req['supergroup_id'] = supergroupId;
  req['join_by_request'] = enabled;
  await getTdClient().send(req, 15000);
}

export async function setAllHistoryAvailable(supergroupId: number, enabled: boolean): Promise<void> {
  const req: TdRequest = { '@type': 'toggleSupergroupIsAllHistoryAvailable' };
  req['supergroup_id'] = supergroupId;
  req['is_all_history_available'] = enabled;
  await getTdClient().send(req, 15000);
}

export async function setChatAutoDeleteTime(chatId: number, seconds: number): Promise<void> {
  const req: TdRequest = { '@type': 'setChatMessageAutoDeleteTime' };
  req['chat_id'] = chatId;
  req['message_auto_delete_time'] = seconds;
  await getTdClient().send(req, 15000);
}

// A3: 隐藏/显示综合（General）话题
export async function toggleGeneralForumTopicHidden(chatId: number, hidden: boolean): Promise<void> {
  const req: TdRequest = { '@type': 'toggleGeneralForumTopicIsHidden' };
  req['chat_id'] = chatId;
  req['is_hidden'] = hidden;
  await getTdClient().send(req, 15000);
}

// A3: 调整话题置顶顺序
export async function setPinnedForumTopics(chatId: number, topicIds: number[]): Promise<void> {
  const req: TdRequest = { '@type': 'setPinnedForumTopics' };
  req['chat_id'] = chatId;
  req['forum_topic_ids'] = topicIds;
  await getTdClient().send(req, 15000);
}

export async function loadGroupAdminSnapshot(chatId: number): Promise<GroupAdminSnapshot> {
  const client = getTdClient();
  const chatReq: TdRequest = { '@type': 'getChat' };
  chatReq['chat_id'] = chatId;
  const pair: TdObject[] = await Promise.all([
    client.send({ '@type': 'getMe' } as TdRequest, 15000),
    client.send(chatReq, 15000)
  ]);
  const selfUserId: number = (pair[0]['id'] as number | undefined) ?? 0;
  const chat: TdObject = pair[1];
  const typeObj = chat['type'] as TdObject | undefined;
  const rawType: string = (typeObj?.['@type'] as string | undefined) ?? '';
  const isSuper = rawType === 'chatTypeSupergroup';
  const supergroupId = isSuper ? ((typeObj?.['supergroup_id'] as number | undefined) ?? 0) : 0;
  const basicGroupId = !isSuper ? ((typeObj?.['basic_group_id'] as number | undefined) ?? 0) : 0;
  const pendingInfo = chat['pending_join_requests'] as TdObject | undefined;
  const photoObj = chat['photo'] as TdObject | undefined;
  const smallPhoto = photoObj?.['small'] as TdObject | undefined;
  const snapshot: GroupAdminSnapshot = {
    chatId,
    selfUserId,
    chatKind: isSuper ? ((typeObj?.['is_channel'] === true) ? 'channel' : 'supergroup') : 'basic',
    supergroupId,
    basicGroupId,
    isForum: false,
    title: (chat['title'] as string | undefined) ?? '',
    description: '',
    username: '',
    avatarFileId: (smallPhoto?.['id'] as number | undefined) ?? 0,
    memberCount: 0,
    adminCount: 0,
    restrictedCount: 0,
    bannedCount: 0,
    slowModeDelay: 0,
    autoDeleteTime: (chat['message_auto_delete_time'] as number | undefined) ?? 0,
    joinByRequest: false,
    isAllHistoryAvailable: false,
    canGetMembers: false,
    permissions: chat['permissions'] !== undefined
      ? permissionsFromTd(chat['permissions'] as TdObject | undefined)
      : defaultPermissions(),
    viewerIsCreator: false,
    viewerStatusType: '',
    viewerRights: allAdminRights(false),
    pendingJoinRequestsCount: (pendingInfo?.['total_count'] as number | undefined) ?? 0,
    pendingJoinRequestUserIds: (pendingInfo?.['user_ids'] as number[] | undefined) ?? [],
    primaryInviteLink: '',
    hasProtectedContent: chat['has_protected_content'] === true,
    availableReactions: parseAvailableReactionsState(chat['available_reactions'] as TdObject | undefined),
    hasForumTabs: false,
    joinToSendMessages: false,
    hasHiddenMembers: false,
    canHideMembers: false,
    hasAggressiveAntiSpamEnabled: false,
    canToggleAggressiveAntiSpam: false,
    linkedChatId: 0,
    fullInfoLoaded: true,
    fullInfoError: '',
    canBeDeletedForAllUsers: (chat['can_be_deleted_for_all_users'] as boolean | undefined) ?? false,
    hasMultipleUsernames: false
  };
  if (supergroupId > 0) {
    const sgReq: TdRequest = { '@type': 'getSupergroup' };
    sgReq['supergroup_id'] = supergroupId;
    const fullReq: TdRequest = { '@type': 'getSupergroupFullInfo' };
    fullReq['supergroup_id'] = supergroupId;
    let fiFailedMsg: string = '';
    const sgPair: TdObject[] = await Promise.all([
      client.send(sgReq, 15000),
      client.send(fullReq, 15000).catch((err: TdError): TdObject => {
        fiFailedMsg = err.message || 'load_failed';
        return {};
      })
    ]);
    const sg = sgPair[0];
    const fi = sgPair[1];
    snapshot.fullInfoLoaded = fiFailedMsg === '';
    snapshot.fullInfoError = fiFailedMsg;
    snapshot.chatKind = sg['is_channel'] === true ? 'channel' : 'supergroup';
    snapshot.isForum = sg['is_forum'] === true;
    snapshot.hasForumTabs = sg['has_forum_tabs'] === true;
    snapshot.joinByRequest = sg['join_by_request'] === true;
    snapshot.joinToSendMessages = sg['join_to_send_messages'] === true;
    snapshot.memberCount = (sg['member_count'] as number | undefined) ?? 0;
    const usernames = sg['usernames'] as TdObject | undefined;
    const editable = (usernames?.['editable_username'] as string | undefined) ?? '';
    const activeNames = (usernames?.['active_usernames'] as string[] | undefined) ?? [];
    snapshot.username = editable !== '' ? editable : (activeNames.length > 0 ? activeNames[0] : '');
    snapshot.hasMultipleUsernames = activeNames.length > 1;
    const status = sg['status'] as TdObject | undefined;
    snapshot.viewerStatusType = (status?.['@type'] as string | undefined) ?? '';
    snapshot.viewerIsCreator = isActiveCreatorStatus(status);
    snapshot.viewerRights = snapshot.viewerIsCreator
      ? allAdminRights(true)
      : (snapshot.viewerStatusType === 'chatMemberStatusAdministrator'
        ? adminRightsFromTd(status?.['rights'] as TdObject | undefined)
        : allAdminRights(false));
    snapshot.description = (fi['description'] as string | undefined) ?? '';
    const fiMemberCount = (fi['member_count'] as number | undefined) ?? 0;
    if (fiMemberCount > 0) { snapshot.memberCount = fiMemberCount; }
    snapshot.adminCount = (fi['administrator_count'] as number | undefined) ?? 0;
    snapshot.restrictedCount = (fi['restricted_count'] as number | undefined) ?? 0;
    snapshot.bannedCount = (fi['banned_count'] as number | undefined) ?? 0;
    snapshot.slowModeDelay = (fi['slow_mode_delay'] as number | undefined) ?? 0;
    snapshot.isAllHistoryAvailable = fi['is_all_history_available'] === true;
    snapshot.canGetMembers = fi['can_get_members'] === true;
    snapshot.hasHiddenMembers = fi['has_hidden_members'] === true;
    snapshot.canHideMembers = fi['can_hide_members'] === true;
    snapshot.hasAggressiveAntiSpamEnabled = fi['has_aggressive_anti_spam_enabled'] === true;
    snapshot.canToggleAggressiveAntiSpam = fi['can_toggle_aggressive_anti_spam'] === true;
    snapshot.linkedChatId = (fi['linked_chat_id'] as number | undefined) ?? 0;
    const inviteObj = fi['invite_link'] as TdObject | undefined;
    snapshot.primaryInviteLink = (inviteObj?.['invite_link'] as string | undefined) ?? '';
  } else if (basicGroupId > 0) {
    const bgReq: TdRequest = { '@type': 'getBasicGroup' };
    bgReq['basic_group_id'] = basicGroupId;
    const fullReq: TdRequest = { '@type': 'getBasicGroupFullInfo' };
    fullReq['basic_group_id'] = basicGroupId;
    let fiFailedMsg: string = '';
    const bgPair: TdObject[] = await Promise.all([
      client.send(bgReq, 15000),
      client.send(fullReq, 15000).catch((err: TdError): TdObject => {
        fiFailedMsg = err.message || 'load_failed';
        return {};
      })
    ]);
    const bg = bgPair[0];
    const fi = bgPair[1];
    snapshot.fullInfoLoaded = fiFailedMsg === '';
    snapshot.fullInfoError = fiFailedMsg;
    snapshot.chatKind = 'basic';
    snapshot.memberCount = (bg['member_count'] as number | undefined) ?? 0;
    snapshot.canGetMembers = true;
    const status = bg['status'] as TdObject | undefined;
    snapshot.viewerStatusType = (status?.['@type'] as string | undefined) ?? '';
    snapshot.viewerIsCreator = isActiveCreatorStatus(status);
    snapshot.viewerRights = snapshot.viewerIsCreator
      ? allAdminRights(true)
      : (snapshot.viewerStatusType === 'chatMemberStatusAdministrator'
        ? adminRightsFromTd(status?.['rights'] as TdObject | undefined)
        : allAdminRights(false));
    snapshot.description = (fi['description'] as string | undefined) ?? '';
    const members = (fi['members'] as TdObject[] | undefined) ?? [];
    if (members.length > 0 && snapshot.memberCount === 0) { snapshot.memberCount = members.length; }
    snapshot.adminCount = members.filter((m: TdObject): boolean => {
      const ms = (m['status'] as TdObject | undefined)?.['@type'] as string | undefined;
      return ms === 'chatMemberStatusCreator' || ms === 'chatMemberStatusAdministrator';
    }).length;
    const inviteObj = fi['invite_link'] as TdObject | undefined;
    snapshot.primaryInviteLink = (inviteObj?.['invite_link'] as string | undefined) ?? '';
  }
  return snapshot;
}

// ─── Batch 2: 进阶群治理（升级、日志、安全、回应、话题讨论、转让与解散）───

export async function upgradeBasicGroupToSupergroup(chatId: number): Promise<number> {
  const req: TdRequest = { '@type': 'upgradeBasicGroupChatToSupergroupChat' };
  req['chat_id'] = chatId;
  const res = await getTdClient().send(req, 20000);
  return (res['id'] as number | undefined) ?? 0;
}

export async function getChatEventLogPage(
  chatId: number, query: string = '', fromEventId: string = '0',
  limit: number = 30, filterPreset: string = 'all', userIds: number[] = []
): Promise<ChatEventLogPage> {
  const req: TdRequest = { '@type': 'getChatEventLog' };
  req['chat_id'] = chatId;
  req['query'] = query.trim();
  req['from_event_id'] = fromEventId !== '' ? fromEventId : '0';
  req['limit'] = limit;
  req['filters'] = buildChatEventLogFilters(filterPreset);
  req['user_ids'] = userIds;
  const res = await getTdClient().send(req, 20000);
  const events: ChatEventItem[] = ((res['events'] as TdObject[] | undefined) ?? []).map(parseChatEvent);
  const lastEventId: string = events.length > 0 ? events[events.length - 1].id : '0';
  return { events, hasMore: events.length >= limit && lastEventId !== '0', lastEventId };
}

export async function reportAntiSpamFalsePositive(
  supergroupId: number, messageId: number
): Promise<void> {
  const req: TdRequest = { '@type': 'reportSupergroupAntiSpamFalsePositive' };
  req['supergroup_id'] = supergroupId;
  req['message_id'] = messageId;
  await getTdClient().send(req, 15000);
}

export async function setSupergroupHiddenMembers(
  supergroupId: number, enabled: boolean
): Promise<void> {
  const req: TdRequest = { '@type': 'toggleSupergroupHasHiddenMembers' };
  req['supergroup_id'] = supergroupId;
  req['has_hidden_members'] = enabled;
  await getTdClient().send(req, 15000);
}

export async function setSupergroupAggressiveAntiSpam(
  supergroupId: number, enabled: boolean
): Promise<void> {
  const req: TdRequest = { '@type': 'toggleSupergroupHasAggressiveAntiSpamEnabled' };
  req['supergroup_id'] = supergroupId;
  req['has_aggressive_anti_spam_enabled'] = enabled;
  await getTdClient().send(req, 15000);
}

export async function setChatProtectedContent(
  chatId: number, enabled: boolean
): Promise<void> {
  const req: TdRequest = { '@type': 'toggleChatHasProtectedContent' };
  req['chat_id'] = chatId;
  req['has_protected_content'] = enabled;
  await getTdClient().send(req, 15000);
}

export async function setChatAvailableReactions(
  chatId: number, mode: AvailableReactionsMode, emojis: string[], maxCount: number,
  extraReactions: TdObject[] = []
): Promise<void> {
  const req: TdRequest = { '@type': 'setChatAvailableReactions' };
  req['chat_id'] = chatId;
  req['available_reactions'] = buildAvailableReactionsTd(mode, emojis, maxCount, extraReactions);
  await getTdClient().send(req, 15000);
}

export async function setSupergroupIsForum(
  supergroupId: number, isForum: boolean, hasForumTabs: boolean
): Promise<void> {
  const req: TdRequest = { '@type': 'toggleSupergroupIsForum' };
  req['supergroup_id'] = supergroupId;
  req['is_forum'] = isForum;
  req['has_forum_tabs'] = hasForumTabs;
  await getTdClient().send(req, 15000);
}

export async function setSupergroupJoinToSend(
  supergroupId: number, enabled: boolean
): Promise<void> {
  const req: TdRequest = { '@type': 'toggleSupergroupJoinToSendMessages' };
  req['supergroup_id'] = supergroupId;
  req['join_to_send_messages'] = enabled;
  await getTdClient().send(req, 15000);
}

export async function getSuitableDiscussionChats(): Promise<DiscussionChatOption[]> {
  const client = getTdClient();
  const res = await client.send({ '@type': 'getSuitableDiscussionChats' } as TdRequest, 15000);
  const ids: number[] = (res['chat_ids'] as number[] | undefined) ?? [];
  const options: DiscussionChatOption[] = [];
  for (const cid of ids) {
    try {
      const chatReq: TdRequest = { '@type': 'getChat' };
      chatReq['chat_id'] = cid;
      const chat = await client.send(chatReq, 10000);
      const photo = chat['photo'] as TdObject | undefined;
      const small = photo?.['small'] as TdObject | undefined;
      const typeObj = chat['type'] as TdObject | undefined;
      const isBasicGroup: boolean = ((typeObj?.['@type'] as string | undefined) ?? '') === 'chatTypeBasicGroup';
      let username: string = '';
      let memberCount: number = 0;
      let isAllHistoryAvailable: boolean = true;
      const sgId: number = (typeObj?.['supergroup_id'] as number | undefined) ?? 0;
      if (sgId > 0) {
        const sgReq: TdRequest = { '@type': 'getSupergroup' };
        sgReq['supergroup_id'] = sgId;
        const fiReq: TdRequest = { '@type': 'getSupergroupFullInfo' };
        fiReq['supergroup_id'] = sgId;
        const pair: TdObject[] = await Promise.all([
          client.send(sgReq, 10000).catch((): TdObject => ({})),
          client.send(fiReq, 10000).catch((): TdObject => ({}))
        ]);
        const sg: TdObject = pair[0];
        const fi: TdObject = pair[1];
        const un = sg['usernames'] as TdObject | undefined;
        const editable = (un?.['editable_username'] as string | undefined) ?? '';
        const actives = (un?.['active_usernames'] as string[] | undefined) ?? [];
        username = editable !== '' ? editable : (actives.length > 0 ? actives[0] : '');
        memberCount = (sg['member_count'] as number | undefined) ?? 0;
        isAllHistoryAvailable = fi['is_all_history_available'] !== false;
      } else if (isBasicGroup) {
        isAllHistoryAvailable = false;
      }
      options.push({
        chatId: cid,
        title: (chat['title'] as string | undefined) ?? `${cid}`,
        username,
        avatarFileId: (small?.['id'] as number | undefined) ?? 0,
        memberCount,
        isBasicGroup,
        isAllHistoryAvailable
      });
    } catch (_) {
      // 跳过单个无法读取的候选群。
    }
  }
  return options;
}

export async function setChatDiscussionGroup(
  chatId: number, discussionChatId: number
): Promise<void> {
  const req: TdRequest = { '@type': 'setChatDiscussionGroup' };
  req['chat_id'] = chatId;
  req['discussion_chat_id'] = discussionChatId;
  await getTdClient().send(req, 15000);
}

export async function checkCanTransferOwnership(): Promise<TransferEligibility> {
  const res = await getTdClient().send({ '@type': 'canTransferOwnership' } as TdRequest, 15000);
  return parseTransferEligibility(res);
}

export async function transferChatOwnership(
  chatId: number, userId: number, password: string
): Promise<void> {
  const req: TdRequest = { '@type': 'transferChatOwnership' };
  req['chat_id'] = chatId;
  req['user_id'] = userId;
  req['password'] = password;
  await getTdClient().send(req, 20000);
}

export async function dissolveGroup(chatId: number): Promise<void> {
  const req: TdRequest = { '@type': 'deleteChat' };
  req['chat_id'] = chatId;
  await getTdClient().send(req, 20000);
}
