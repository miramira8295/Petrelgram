import { describe, expect, it } from '@ohos/hypium';
import { TdObject } from '../main/ets/tdkit/TdTypes';
import {
  AUTO_DELETE_PRESETS, SLOW_MODE_PRESETS, allPermissions, canCreateForumTopic,
  withAllMedia
} from '../main/ets/util/chatPermissions';
import { messageDeleteRevoke } from '../main/ets/util/messageModeration';

export default function adminReviewFixesTest() {
  describe('adminReviewFixes', () => {
    it('SLOW_MODE_PRESETS includes 5s and AUTO_DELETE_PRESETS includes 1y', 0, () => {
      expect(SLOW_MODE_PRESETS.indexOf(5) >= 0).assertTrue();
      expect(SLOW_MODE_PRESETS.indexOf(0) >= 0).assertTrue();
      expect(SLOW_MODE_PRESETS.indexOf(3600) >= 0).assertTrue();
      expect(AUTO_DELETE_PRESETS.indexOf(31536000) >= 0).assertTrue();
      expect(AUTO_DELETE_PRESETS.indexOf(86400) >= 0).assertTrue();
    });

    it('withAllMedia keeps addLinkPreviews false when sendMessages is false', 0, () => {
      const base = allPermissions(false);
      const updated = withAllMedia(base, true);
      expect(updated.sendPhotos).assertTrue();
      expect(updated.addLinkPreviews).assertFalse();

      const withText = allPermissions(false);
      withText.sendMessages = true;
      const updatedWithText = withAllMedia(withText, true);
      expect(updatedWithText.addLinkPreviews).assertTrue();
    });

    it('canCreateForumTopic matches creator/admin/member/restricted/left/banned', 0, () => {
      const allowPerms = allPermissions(false);
      allowPerms.createTopics = true;
      const denyPerms = allPermissions(false);

      const creator: TdObject = { '@type': 'chatMemberStatusCreator', 'is_member': true };
      expect(canCreateForumTopic(creator, denyPerms)).assertTrue();

      const adminManage: TdObject = {
        '@type': 'chatMemberStatusAdministrator',
        'rights': { 'can_manage_topics': true } as TdObject
      };
      expect(canCreateForumTopic(adminManage, denyPerms)).assertTrue();

      const adminNoManage: TdObject = {
        '@type': 'chatMemberStatusAdministrator',
        'rights': { 'can_manage_topics': false } as TdObject
      };
      expect(canCreateForumTopic(adminNoManage, allowPerms)).assertTrue();
      expect(canCreateForumTopic(adminNoManage, denyPerms)).assertFalse();

      const member: TdObject = { '@type': 'chatMemberStatusMember' };
      expect(canCreateForumTopic(member, allowPerms)).assertTrue();
      expect(canCreateForumTopic(member, denyPerms)).assertFalse();

      const restrictedAllowed: TdObject = {
        '@type': 'chatMemberStatusRestricted',
        'is_member': true,
        'permissions': { 'can_create_topics': true } as TdObject
      };
      const restrictedDenied: TdObject = {
        '@type': 'chatMemberStatusRestricted',
        'is_member': true,
        'permissions': { 'can_create_topics': false } as TdObject
      };
      const restrictedLeft: TdObject = {
        '@type': 'chatMemberStatusRestricted',
        'is_member': false,
        'permissions': { 'can_create_topics': true } as TdObject
      };
      expect(canCreateForumTopic(restrictedAllowed, allowPerms)).assertTrue();
      expect(canCreateForumTopic(restrictedAllowed, denyPerms)).assertFalse();
      expect(canCreateForumTopic(restrictedDenied, allowPerms)).assertFalse();
      expect(canCreateForumTopic(restrictedLeft, allowPerms)).assertFalse();

      expect(canCreateForumTopic({ '@type': 'chatMemberStatusLeft' }, allowPerms)).assertFalse();
      expect(canCreateForumTopic({ '@type': 'chatMemberStatusBanned' }, allowPerms)).assertFalse();
      expect(canCreateForumTopic(undefined, allowPerms)).assertFalse();
    });

    it('messageDeleteRevoke respects scope and deleteAll consistently', 0, () => {
      expect(messageDeleteRevoke({ self: true, all: true }, false, false)).assertFalse();
      expect(messageDeleteRevoke({ self: true, all: true }, true, false)).assertTrue();
      expect(messageDeleteRevoke({ self: true, all: true }, false, true)).assertTrue();
      expect(messageDeleteRevoke({ self: false, all: true }, false, false)).assertTrue();
      expect(messageDeleteRevoke({ self: true, all: false }, true, false)).assertFalse();
    });
  });
}
