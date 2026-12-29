import { describe, expect, it } from '@ohos/hypium';
import {
  FOLD_STATUS_EXPANDED, FOLD_STATUS_EXPANDED_WITH_SECOND_EXPANDED,
  FOLD_STATUS_EXPANDED_WITH_SECOND_HALF_FOLDED, FOLD_STATUS_FOLDED,
  FOLD_STATUS_HALF_FOLDED, FOLD_STATUS_UNKNOWN,
  computeFoldHoverMetrics, isHalfFoldHoverStatus, shouldReopenCameraOnFoldStatus
} from '../main/ets/util/foldHover';
import {
  computeGridRestoreIndex, computeListRestoreIndex, shouldRestoreViewportAnchorOnWidthChange
} from '../main/ets/util/foldContinuity';
import {
  CHAT_WINDOW_PARAM_CHAT_ID, CHAT_WINDOW_PARAM_TITLE,
  buildChatWindowParameters, parseChatWindowParams, supportsInAppMultiWindow
} from '../main/ets/util/chatWindowLaunch';
import {
  buildExternalCardFormData, formatExternalUnreadBadge,
  parseExternalWidgetSnapshot, serializeExternalWidgetSnapshot
} from '../main/ets/util/externalWidgetSnapshot';
import {
  handwriteDraftFilePath, handwriteImageFilePath, isValidHandwriteRect
} from '../main/ets/util/handwriteExport';
import {
  KEY_CODE_DPAD_CENTER, KEY_CODE_ENTER, KEY_CODE_ESCAPE, KEY_CODE_SPACE,
  KEY_TYPE_DOWN, KEY_TYPE_UP,
  isFocusActivateKey, isFocusEscapeKey, shouldConsumeFocusActivateKeyDown
} from '../main/ets/util/focusKeyNav';
import { HEIGHT_BP_LG, HEIGHT_BP_MD, HEIGHT_BP_SM, WIDTH_BP_LG, WIDTH_BP_MD, WIDTH_BP_SM } from '../main/ets/util/layoutBreakpoint';
import { attachActions, AttachAction } from '../main/ets/util/attachActions';
import { attachPermission } from '../main/ets/util/sendPermissions';

export default function foldableAdaptTest(): void {
  describe('FoldableAdapt', (): void => {
    it('shouldReopenCameraOnFoldStatus covers bi-fold and tri-fold M/G transitions', 0, (): void => {
      expect(shouldReopenCameraOnFoldStatus(FOLD_STATUS_FOLDED, FOLD_STATUS_EXPANDED)).assertTrue();
      expect(shouldReopenCameraOnFoldStatus(FOLD_STATUS_EXPANDED, FOLD_STATUS_FOLDED)).assertTrue();
      expect(shouldReopenCameraOnFoldStatus(FOLD_STATUS_FOLDED, FOLD_STATUS_HALF_FOLDED)).assertTrue();
      // Tri-fold M-state <-> G-state (FoldDisplayMode stays FULL, only FoldStatus changes)
      expect(shouldReopenCameraOnFoldStatus(
        FOLD_STATUS_EXPANDED, FOLD_STATUS_EXPANDED_WITH_SECOND_EXPANDED)).assertTrue();
      expect(shouldReopenCameraOnFoldStatus(
        FOLD_STATUS_EXPANDED_WITH_SECOND_EXPANDED, FOLD_STATUS_EXPANDED)).assertTrue();
      expect(shouldReopenCameraOnFoldStatus(
        FOLD_STATUS_EXPANDED_WITH_SECOND_HALF_FOLDED, FOLD_STATUS_EXPANDED_WITH_SECOND_EXPANDED)).assertTrue();
      // Same status or unknown should not reopen
      expect(shouldReopenCameraOnFoldStatus(FOLD_STATUS_EXPANDED, FOLD_STATUS_EXPANDED)).assertFalse();
      expect(shouldReopenCameraOnFoldStatus(FOLD_STATUS_EXPANDED, FOLD_STATUS_UNKNOWN)).assertFalse();
    });

    it('computeFoldHoverMetrics detects horizontal crease and ignores vertical book crease', 0, (): void => {
      expect(isHalfFoldHoverStatus(FOLD_STATUS_HALF_FOLDED)).assertTrue();
      expect(isHalfFoldHoverStatus(FOLD_STATUS_EXPANDED)).assertFalse();
      const pxToVp = (px: number): number => px / 3;
      const hover = computeFoldHoverMetrics(
        FOLD_STATUS_HALF_FOLDED,
        [{ left: 0, top: 1050, width: 2224, height: 120 }],
        2220,
        pxToVp
      );
      expect(hover.isHover).assertTrue();
      expect(hover.creaseTopVp).assertEqual(350);
      expect(hover.creaseHeightVp).assertEqual(40);
      expect(hover.lowerTopVp).assertEqual(390);
      expect(hover.lowerHeightVp).assertEqual(350);

      // Vertical crease (book posture) must not trigger upper/lower hover
      const book = computeFoldHoverMetrics(
        FOLD_STATUS_HALF_FOLDED,
        [{ left: 1050, top: 0, width: 120, height: 2496 }],
        2496,
        pxToVp
      );
      expect(book.isHover).assertFalse();
    });

    it('foldContinuity helpers gate width jumps and clamp list/grid restore indices', 0, (): void => {
      expect(shouldRestoreViewportAnchorOnWidthChange(0, 390)).assertFalse();
      expect(shouldRestoreViewportAnchorOnWidthChange(390, 395)).assertFalse();
      expect(shouldRestoreViewportAnchorOnWidthChange(350, 712)).assertTrue();
      expect(shouldRestoreViewportAnchorOnWidthChange(712, 428)).assertTrue();

      expect(computeListRestoreIndex(0, 20, 1)).assertEqual(-1);
      expect(computeListRestoreIndex(5, 20, 1)).assertEqual(6);
      expect(computeListRestoreIndex(50, 10, 0)).assertEqual(9);
      expect(computeGridRestoreIndex(0, 10)).assertEqual(-1);
      expect(computeGridRestoreIndex(12, 30)).assertEqual(12);
      expect(computeGridRestoreIndex(99, 30)).assertEqual(29);
    });

    it('chatWindowLaunch builds/parses params and gates panoramic multi-window support', 0, (): void => {
      const params: Record<string, Object> = buildChatWindowParameters(123456, 'Petrelgram');
      expect(params[CHAT_WINDOW_PARAM_CHAT_ID]).assertEqual(123456);
      expect(params[CHAT_WINDOW_PARAM_TITLE]).assertEqual('Petrelgram');
      const parsed = parseChatWindowParams(params);
      expect(parsed.chatId).assertEqual(123456);
      expect(parsed.title).assertEqual('Petrelgram');
      expect(parseChatWindowParams(undefined).chatId).assertEqual(0);

      // Mate X unfolded (md/md) & Mate XT G-state (lg/sm) support in-app multi-window
      expect(supportsInAppMultiWindow(WIDTH_BP_MD, HEIGHT_BP_MD, false)).assertTrue();
      expect(supportsInAppMultiWindow(WIDTH_BP_LG, HEIGHT_BP_SM, false)).assertTrue();
      // Already standalone, portrait phone, landscape phone (#125), tall portrait tablet -> false
      expect(supportsInAppMultiWindow(WIDTH_BP_LG, HEIGHT_BP_SM, true)).assertFalse();
      expect(supportsInAppMultiWindow(WIDTH_BP_SM, HEIGHT_BP_LG, false)).assertFalse();
      expect(supportsInAppMultiWindow(WIDTH_BP_MD, HEIGHT_BP_SM, false)).assertFalse();
      expect(supportsInAppMultiWindow(WIDTH_BP_MD, HEIGHT_BP_LG, false)).assertFalse();
    });

    it('externalWidgetSnapshot round-trips unread count and formats circle card data', 0, (): void => {
      expect(formatExternalUnreadBadge(0)).assertEqual('0');
      expect(formatExternalUnreadBadge(15)).assertEqual('15');
      expect(formatExternalUnreadBadge(142)).assertEqual('99+');
      const raw: string = serializeExternalWidgetSnapshot({
        unreadTotal: 120,
        chats: [
          { chatId: 101, title: 'Alice', unread: 5, preview: 'Hello' },
          { chatId: 102, title: 'Bob', unread: 2, preview: 'Hi' },
          { chatId: 103, title: 'Charlie', unread: 1, preview: 'Dropped' }
        ],
        updatedAtMs: 1700000000000
      });
      const restored = parseExternalWidgetSnapshot(raw);
      expect(restored.unreadTotal).assertEqual(120);
      expect(restored.chats.length).assertEqual(2);
      expect(restored.chats[0].title).assertEqual('Alice');
      const formData = buildExternalCardFormData(restored);
      expect(formData['unreadBadge']).assertEqual('99+');
      expect(formData['topChatId']).assertEqual(101);
      expect(parseExternalWidgetSnapshot('{broken').unreadTotal).assertEqual(0);
    });

    it('handwriteExport validates content rects and builds cache paths + stylus attach action', 0, (): void => {
      expect(isValidHandwriteRect(0, 0, 0, 0)).assertFalse();
      expect(isValidHandwriteRect(10, 20, 10, 80)).assertFalse();
      expect(isValidHandwriteRect(10, 20, 300, 400)).assertTrue();
      expect(handwriteDraftFilePath('/tmp/cache/', 1234)).assertEqual('/tmp/cache/handwrite_note_1234');
      expect(handwriteImageFilePath('/tmp/cache', 1234)).assertEqual('/tmp/cache/handwrite_sketch_1234.jpg');

      const withStylus: AttachAction[] = attachActions(false, false, false, false, true);
      expect(withStylus.some((a: AttachAction): boolean => a.key === 'handwrite')).assertTrue();
      expect(attachPermission('handwrite')).assertEqual('sendPhotos');
    });

    it('focusKeyNav recognizes Enter/Space/DPadCenter activate and Escape keys', 0, (): void => {
      expect(isFocusActivateKey(KEY_CODE_ENTER, KEY_TYPE_UP)).assertTrue();
      expect(isFocusActivateKey(KEY_CODE_SPACE, KEY_TYPE_UP)).assertTrue();
      expect(isFocusActivateKey(KEY_CODE_DPAD_CENTER, KEY_TYPE_UP)).assertTrue();
      expect(isFocusActivateKey(KEY_CODE_ENTER, KEY_TYPE_DOWN)).assertFalse();
      expect(shouldConsumeFocusActivateKeyDown(KEY_CODE_ENTER, KEY_TYPE_DOWN)).assertTrue();
      expect(isFocusEscapeKey(KEY_CODE_ESCAPE, KEY_TYPE_UP)).assertTrue();
      expect(isFocusEscapeKey(KEY_CODE_ESCAPE, KEY_TYPE_DOWN)).assertFalse();
    });
  });
}
