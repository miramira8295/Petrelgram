import { MEMBER_ROLE_ADMIN, MEMBER_ROLE_CREATOR } from './memberRole';

// 菜单项标识。用常量而不是下标，免得菜单顺序一变行为就跟着错位。
export const MEMBER_ACTION_PROMOTE: string = 'promote';
export const MEMBER_ACTION_TITLE: string = 'editTitle';
export const MEMBER_ACTION_RESTRICT: string = 'restrict';
export const MEMBER_ACTION_QUICK_MUTE: string = 'quickMute';
export const MEMBER_ACTION_UNRESTRICT: string = 'unrestrict';
export const MEMBER_ACTION_UNBAN: string = 'unban';
export const MEMBER_ACTION_BAN: string = 'ban';
export const MEMBER_ACTION_REMOVE: string = 'remove';
export const MEMBER_ACTION_DELETE_MESSAGES: string = 'deleteMessages';
export const MEMBER_ACTION_MANAGE: string = 'manage';
// 单独改头衔。官方 PC 端把它做成菜单里独立的一项，而不是埋进管理员权限面板
// ——改个称呼是高频小操作，不该每次都进那一大页开关。

// 长按成员时那份菜单该出哪几项。
//
// 逐项按权限判定，不用"有任意一项管理权限"这种粗粒度开关：只会封禁的管理员
// 不该看到提权，只会提权的不该看到踢人。点了才失败对管理员是最糟的体验。

export interface ViewerAdminRights {
  isCreator: boolean;
  canPromoteMembers: boolean;
  canRestrictMembers: boolean;
  canDeleteMessages: boolean;
  // 设置群成员标签（chatMemberTag）的权限，TDLib 字段 can_manage_tags。
  canManageTags: boolean;
}

export interface MemberMenuOptions {
  showPromote: boolean;
  // 对方已经是管理员时，同一个入口的文案是「编辑管理员权限」。
  promoteIsEdit: boolean;
  // 「编辑标签」——**群成员标签**（chatMemberTag），不是管理员头衔。任何
  // 成员都能被打标、全员可见，需要 can_manage_tags 权限。频道没有这功能。
  showEditTitle: boolean;
  showRestrict: boolean;
  showQuickMute: boolean;
  showUnrestrict: boolean;
  showUnban: boolean;
  showBan: boolean;
  showRemove: boolean;
  showDeleteMessages: boolean;
  anyVisible: boolean;
}

export function noMemberMenu(): MemberMenuOptions {
  return {
    showPromote: false, promoteIsEdit: false, showEditTitle: false,
    showRestrict: false, showQuickMute: false, showUnrestrict: false,
    showUnban: false, showBan: false, showRemove: false,
    showDeleteMessages: false, anyVisible: false
  };
}

export function memberMenuOptions(
  viewer: ViewerAdminRights, targetRole: string, isSelf: boolean, isChannel: boolean,
  isBasicGroup: boolean = false, targetCanBeEdited: boolean = true,
  targetIsRestricted: boolean = false, targetIsBanned: boolean = false,
  targetIsMember: boolean = true
): MemberMenuOptions {
  // 对自己动手没有意义（退群走别的入口），对群主动手谁也没这个权限。
  if (isSelf || targetRole === MEMBER_ROLE_CREATOR) {
    return noMemberMenu();
  }
  const isAdmin = targetRole === MEMBER_ROLE_ADMIN;
  const adminEditable = !isAdmin || viewer.isCreator || targetCanBeEdited;
  const canPromote = (viewer.isCreator || viewer.canPromoteMembers) && adminEditable && !targetIsBanned;
  const canRestrict = (viewer.isCreator || viewer.canRestrictMembers) && adminEditable;
  const canDelete = (viewer.isCreator || viewer.canDeleteMessages) && !isChannel && !isBasicGroup;
  // 只有超级群支持单人限制、限时禁言、永久封禁与按人清理历史。
  const showRestrict = canRestrict && !isChannel && !isBasicGroup && !targetIsBanned;
  const showQuickMute = showRestrict && !targetIsRestricted;
  const showUnrestrict = showRestrict && targetIsRestricted;
  const showBan = canRestrict && !isBasicGroup && !targetIsBanned;
  const showUnban = canRestrict && !isBasicGroup && targetIsBanned;
  const showRemove = canRestrict && !targetIsBanned && targetIsMember;
  const showEditTitle = (viewer.isCreator || viewer.canManageTags) && adminEditable && !isChannel && !targetIsBanned;
  return {
    showPromote: canPromote,
    promoteIsEdit: isAdmin,
    showEditTitle,
    showRestrict,
    showQuickMute,
    showUnrestrict,
    showUnban,
    showBan,
    showRemove,
    showDeleteMessages: canDelete,
    anyVisible: canPromote || showRestrict || showQuickMute || showUnrestrict ||
      showUnban || showBan || showRemove || canDelete || showEditTitle
  };
}

// ForEach 的 key 里要带上菜单形态：权限是异步读回来的，形态变了而 key 没变，
// 复用的行会一直挂着旧菜单。
export function memberMenuSignature(o: MemberMenuOptions): string {
  const bit = (v: boolean): string => v ? '1' : '0';
  return `${bit(o.showPromote)}${bit(o.promoteIsEdit)}${bit(o.showEditTitle)}` +
    `${bit(o.showRestrict)}${bit(o.showQuickMute)}${bit(o.showUnrestrict)}` +
    `${bit(o.showUnban)}${bit(o.showBan)}${bit(o.showRemove)}${bit(o.showDeleteMessages)}`;
}
