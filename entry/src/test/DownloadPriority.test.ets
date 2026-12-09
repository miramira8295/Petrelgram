import { describe, expect, it } from '@ohos/hypium';
import {
  AVATAR_DOWNLOAD_PRIORITY, BACKGROUND_CACHE_PRIORITY, CHAT_AVATAR_PRIORITY, MEDIA_FOCUS_PRIORITY,
  MEDIA_PREFETCH_PRIORITY, MEDIA_USER_PRIORITY, MEDIA_VIEWING_PRIORITY, THUMBNAIL_PRIORITY,
  VIDEO_HEAD_PREFETCH_PRIORITY, VISIBLE_THUMBNAIL_PRIORITY, mediaDownloadPriority
} from '../main/ets/util/downloadPriority';

export default function downloadPriorityTest() {
  describe('downloadPriority', () => {
    // 这条钉住本次回归：点开要看的视频走 exempt=true / manage=false，
    // 过去按 manage 挑优先级，发出去的是预取档 8。
    it('为看而下（exempt）拿用户档，不是预取档', 0, () => {
      expect(mediaDownloadPriority(false, true)).assertEqual(MEDIA_USER_PRIORITY);
    });

    it('为存而下（manage）拿用户档', 0, () => {
      expect(mediaDownloadPriority(true, false)).assertEqual(MEDIA_USER_PRIORITY);
    });

    it('又看又存也只是用户档', 0, () => {
      expect(mediaDownloadPriority(true, true)).assertEqual(MEDIA_USER_PRIORITY);
    });

    it('两者都不是才是背景预取', 0, () => {
      expect(mediaDownloadPriority(false, false)).assertEqual(MEDIA_PREFETCH_PRIORITY);
    });

    // 分档严格有序：流媒体(32) > 焦点(28) > 用户保存(24) > 在屏缩略图(20) > 缓冲缩略图(16) > 视频预取(12) > 会话头像(10) > 静默预取(8) > 后台缓存(4) > 列表头像(2)
    it('用户档高于缩略图档，缩略图档高于预取档', 0, () => {
      expect(MEDIA_VIEWING_PRIORITY > MEDIA_FOCUS_PRIORITY).assertTrue();
      expect(MEDIA_FOCUS_PRIORITY > MEDIA_USER_PRIORITY).assertTrue();
      expect(MEDIA_USER_PRIORITY > VISIBLE_THUMBNAIL_PRIORITY).assertTrue();
      expect(VISIBLE_THUMBNAIL_PRIORITY > THUMBNAIL_PRIORITY).assertTrue();
      expect(THUMBNAIL_PRIORITY > VIDEO_HEAD_PREFETCH_PRIORITY).assertTrue();
      expect(VIDEO_HEAD_PREFETCH_PRIORITY > CHAT_AVATAR_PRIORITY).assertTrue();
      expect(CHAT_AVATAR_PRIORITY > MEDIA_PREFETCH_PRIORITY).assertTrue();
      expect(MEDIA_PREFETCH_PRIORITY > BACKGROUND_CACHE_PRIORITY).assertTrue();
      expect(BACKGROUND_CACHE_PRIORITY > AVATAR_DOWNLOAD_PRIORITY).assertTrue();
    });

    it('分档都落在 TDLib 的 1..32 区间内', 0, () => {
      const tiers: number[] = [
        AVATAR_DOWNLOAD_PRIORITY, BACKGROUND_CACHE_PRIORITY, MEDIA_PREFETCH_PRIORITY,
        CHAT_AVATAR_PRIORITY, VIDEO_HEAD_PREFETCH_PRIORITY, THUMBNAIL_PRIORITY,
        VISIBLE_THUMBNAIL_PRIORITY, MEDIA_USER_PRIORITY, MEDIA_FOCUS_PRIORITY, MEDIA_VIEWING_PRIORITY
      ];
      for (const t of tiers) {
        expect(t >= 1 && t <= 32).assertTrue();
      }
    });
  });
}
