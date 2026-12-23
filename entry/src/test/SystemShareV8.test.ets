import { describe, expect, it } from '@ohos/hypium';
import {
  classifyRecord, previewOf, SharedItem, SharedPayload, SharedRecordLike
} from '../main/ets/util/sharedContent';
import {
  clearChatStagedMediaCount, computeShareCapacityPlan, computeSharePrimaryAction,
  knownChatStagedMediaCount, needsSingleTargetCapacityConfirm, readableSharedItemName,
  reportChatStagedMediaCount, summarizeSharedPayload, trimPayloadForSingleStage
} from '../main/ets/util/shareSheetModel';
import {
  captionForDirectSend, planShare
} from '../main/ets/util/shareStaging';
import {
  ShareTargetClaimStatus, isQuickShareRecovery, markQuickShareRecovery, notifyShareTargeted,
  onShareTargeted, parseShareContactId, stashPendingShare, takePendingShare
} from '../main/ets/services/ShareInbox';

function mkItem(kind: 'image' | 'video' | 'file' | 'audio', name: string, title: string = ''): SharedItem {
  return {
    kind,
    uri: `/data/storage/el2/base/cache/share_in/${name}`,
    text: '',
    title,
    sourceUri: `file://media/Photo/${name}`
  };
}

export default function systemShareV8Test(): void {
  describe('SystemShareV8', (): void => {
    it('classifies_local_text_files_as_file_not_plain_text_uri', 0, (): void => {
      const txtFile: SharedRecordLike = {
        utd: 'general.plain-text',
        uri: 'file://docs/storage/Users/currentUser/notes.txt',
        content: '',
        title: 'notes.txt'
      };
      const mdFile: SharedRecordLike = {
        utd: 'general.markdown',
        uri: '/data/storage/el2/base/cache/readme.md',
        content: '',
        title: 'readme.md'
      };
      const realText: SharedRecordLike = {
        utd: 'general.plain-text',
        content: 'hello world'
      };
      const webLink: SharedRecordLike = {
        utd: 'general.hyperlink',
        uri: 'https://telegram.org/blog',
        content: ''
      };
      expect(classifyRecord(txtFile, '')).assertEqual('file');
      expect(classifyRecord(mdFile, '')).assertEqual('file');
      expect(classifyRecord(realText, '')).assertEqual('text');
      expect(classifyRecord(webLink, '')).assertEqual('link');
    });

    it('summarizes_payload_and_hides_sandbox_paths', 0, (): void => {
      const fileItem: SharedItem = mkItem('file', '1700000000_Report%20Q4.pdf', '');
      expect(readableSharedItemName(fileItem)).assertEqual('1700000000_Report Q4.pdf');
      expect(readableSharedItemName(fileItem).indexOf('/data/storage')).assertEqual(-1);

      const titledItem: SharedItem = mkItem('file', 'raw.bin', 'Quarterly Report.pdf');
      expect(readableSharedItemName(titledItem)).assertEqual('Quarterly Report.pdf');

      const mixedPayload: SharedPayload = {
        caption: '请看附件 https://example.com',
        media: [
          mkItem('file', 'spec.pdf', 'spec.pdf'),
          mkItem('image', 'a.jpg', 'a.jpg'),
          mkItem('video', 'b.mp4', 'b.mp4')
        ]
      };
      const summary = summarizeSharedPayload(mixedPayload);
      expect(summary.category).assertEqual('mixed');
      expect(summary.isMixed).assertTrue();
      expect(summary.hasLink).assertTrue();
      expect(summary.fileCount).assertEqual(1);
      expect(summary.photoCount).assertEqual(1);
      expect(summary.videoCount).assertEqual(1);
      expect(summary.immediateMedia.length).assertEqual(1);
      expect(summary.stageableMedia.length).assertEqual(2);
    });

    it('computes_all_nine_dynamic_primary_button_states', 0, (): void => {
      const photos3: SharedPayload = {
        caption: '',
        media: [mkItem('image', '1.jpg'), mkItem('image', '2.jpg'), mkItem('image', '3.jpg')]
      };
      const sum3 = summarizeSharedPayload(photos3);

      // 1. disabled
      const sDisabled = computeSharePrimaryAction(sum3, 0, false, false, false, null);
      expect(sDisabled.kind).assertEqual('disabled');
      expect(sDisabled.enabled).assertFalse();

      // 2. edit (single chat, stageable <= 9)
      const sEdit = computeSharePrimaryAction(sum3, 1, false, false, false, null);
      expect(sEdit.kind).assertEqual('edit');
      expect(sEdit.labelKey).assertEqual('ss_btn_enter_chat_edit');

      // 3. direct_send (multi chat)
      const sDirect = computeSharePrimaryAction(sum3, 2, false, false, false, null);
      expect(sDirect.kind).assertEqual('direct_send');
      expect(sDirect.hintKey).assertEqual('ss_hint_multi_direct');
      expect(sDirect.hintCount).assertEqual(0);

      // 4. send_files (single chat, files only)
      const filesOnly = summarizeSharedPayload({
        caption: '',
        media: [mkItem('file', 'a.pdf')]
      });
      const sFiles = computeSharePrimaryAction(filesOnly, 1, false, false, false, null);
      expect(sFiles.kind).assertEqual('send_files');
      expect(sFiles.labelKey).assertEqual('ss_btn_send_file');

      // 5. send_audios (single chat, audio only)
      const audioOnly = summarizeSharedPayload({
        caption: '',
        media: [mkItem('audio', 'a.mp3')]
      });
      const sAudio = computeSharePrimaryAction(audioOnly, 1, false, false, false, null);
      expect(sAudio.kind).assertEqual('send_audios');
      expect(sAudio.labelKey).assertEqual('ss_btn_send_audio');

      // 6. send_files_and_edit (single chat, mixed within capacity)
      const mixedOk = summarizeSharedPayload({
        caption: 'hi',
        media: [mkItem('file', 'a.pdf'), mkItem('image', '1.jpg')]
      });
      const sMixed = computeSharePrimaryAction(mixedOk, 1, false, false, false, null);
      expect(sMixed.kind).assertEqual('send_files_and_edit');
      expect(sMixed.labelKey).assertEqual('ss_btn_send_files_and_continue');

      // 7. confirm_capacity (single chat, > 9 or known staged overflow)
      const sCapOverflow = computeSharePrimaryAction(sum3, 1, false, false, false, 7);
      expect(sCapOverflow.kind).assertEqual('confirm_capacity');
      expect(sCapOverflow.labelKey).assertEqual('ss_btn_confirm_photos');

      // 8. retry_send (active multi task with retryable failures)
      const sRetry = computeSharePrimaryAction(sum3, 2, true, false, true, null);
      expect(sRetry.kind).assertEqual('retry_send');
      expect(sRetry.labelKey).assertEqual('ss_btn_retry_send');

      // 9. check_chat (active multi task with uncertain only)
      const sCheck = computeSharePrimaryAction(sum3, 1, true, true, false, null);
      expect(sCheck.kind).assertEqual('check_chat');
      expect(sCheck.labelKey).assertEqual('ss_btn_open_chat_check');
    });

    it('handles_capacity_plan_zero_slots_and_mixed_caption_trim', 0, (): void => {
      const photos12: SharedItem[] = [];
      for (let i: number = 1; i <= 12; i++) {
        photos12.push(mkItem('image', `p${i}.jpg`));
      }
      const sum12 = summarizeSharedPayload({ caption: '', media: photos12 });
      expect(needsSingleTargetCapacityConfirm(sum12, null)).assertTrue();
      const planUnknown = computeShareCapacityPlan(sum12, null);
      expect(planUnknown.existingKnown).assertFalse();
      expect(planUnknown.willAdd.length).assertEqual(9);
      expect(planUnknown.willDrop.length).assertEqual(3);
      expect(planUnknown.zeroSlots).assertFalse();

      // Multi-target with 12 photos uses multi-batch direct hint with count 12
      const sMulti12 = computeSharePrimaryAction(sum12, 2, false, false, false, null);
      expect(sMulti12.hintKey).assertEqual('ss_hint_multi_batch_direct');
      expect(sMulti12.hintCount).assertEqual(12);

      // Known 9 existing staged slots in mixed payload -> zeroSlots + mixedCaptionNeedsConfirm
      const mixedFull: SharedPayload = {
        caption: 'keep with photos only',
        media: [mkItem('file', 'doc.pdf'), mkItem('image', 'x.jpg')]
      };
      const sumMixed = summarizeSharedPayload(mixedFull);
      const planZero = computeShareCapacityPlan(sumMixed, 9);
      expect(planZero.existingKnown).assertTrue();
      expect(planZero.zeroSlots).assertTrue();
      expect(planZero.willAdd.length).assertEqual(0);
      expect(planZero.mixedCaptionNeedsConfirm).assertTrue();

      // Trimming with dropCaptionWhenNoStageable keeps only files and clears caption
      const trimmedFilesOnly = trimPayloadForSingleStage(mixedFull, 0, true);
      expect(trimmedFilesOnly.media.length).assertEqual(1);
      expect(trimmedFilesOnly.media[0].kind).assertEqual('file');
      expect(trimmedFilesOnly.caption).assertEqual('');
    });

    it('tracks_active_chat_staged_count_and_share_inbox_signals', 0, (): void => {
      clearChatStagedMediaCount(9001);
      expect(knownChatStagedMediaCount(9001) === null).assertTrue();
      reportChatStagedMediaCount(9001, 5);
      expect(knownChatStagedMediaCount(9001)).assertEqual(5);
      reportChatStagedMediaCount(9001, 0);
      expect(knownChatStagedMediaCount(9001) === null).assertTrue();

      let gotChatId: number = 0;
      let gotAutoSend: boolean = false;
      const off = onShareTargeted((chatId: number, autoSend: boolean): void => {
        gotChatId = chatId;
        gotAutoSend = autoSend;
      });
      notifyShareTargeted(42, true);
      expect(gotChatId).assertEqual(42);
      expect(gotAutoSend).assertTrue();
      off();

      markQuickShareRecovery(true);
      expect(isQuickShareRecovery()).assertTrue();
      markQuickShareRecovery(false);
      expect(isQuickShareRecovery()).assertFalse();
    });

    it('enforces_review_20261223_batch_account_capacity_order_and_preview_safety', 0, (): void => {
      // §02: contact ID parsing with account slot + batch/account guarded takePendingShare
      const tagged = parseShareContactId('slot_1:-10042');
      expect(tagged.accountSlotId).assertEqual('slot_1');
      expect(tagged.chatId).assertEqual(-10042);
      const legacy = parseShareContactId('42');
      expect(legacy.accountSlotId).assertEqual('');
      expect(legacy.chatId).assertEqual(42);

      const batchA: number = stashPendingShare({ caption: 'A', media: [] }, 'slotA');
      const batchB: number = stashPendingShare({ caption: 'B', media: [] }, 'slotA');
      expect(takePendingShare(batchA, 'slotA') === null).assertTrue();
      expect(takePendingShare(batchB, 'slotB') === null).assertTrue();
      const gotB = takePendingShare(batchB, 'slotA');
      expect(gotB !== null && gotB.caption === 'B').assertTrue();

      // §04: per-owner staged count isolation (destroying second page must not clear root page)
      clearChatStagedMediaCount(9002);
      reportChatStagedMediaCount(9002, 8, 'chat:root1');
      reportChatStagedMediaCount(9002, 2, 'chat:dup2');
      expect(knownChatStagedMediaCount(9002)).assertEqual(2);
      clearChatStagedMediaCount(9002, 'chat:dup2');
      expect(knownChatStagedMediaCount(9002)).assertEqual(8);
      clearChatStagedMediaCount(9002, 'chat:root1');
      expect(knownChatStagedMediaCount(9002) === null).assertTrue();

      // §04 + §07: original immediate order (audio1 -> pdf2 -> audio3) & no silent caption fallback
      const orderedPayload: SharedPayload = {
        caption: 'mixed note',
        media: [
          mkItem('audio', 'a1.mp3', 'a1.mp3'),
          mkItem('file', 'd2.pdf', 'd2.pdf'),
          mkItem('audio', 'a3.mp3', 'a3.mp3'),
          mkItem('image', 'p1.jpg', 'p1.jpg')
        ]
      };
      const planBlocked = planShare(orderedPayload, 9, false);
      expect(planBlocked.immediate.length).assertEqual(3);
      expect(planBlocked.immediate[0].kind).assertEqual('audio');
      expect(planBlocked.immediate[1].kind).assertEqual('file');
      expect(planBlocked.immediate[2].kind).assertEqual('audio');
      expect(planBlocked.draft).assertEqual('');
      expect(captionForDirectSend(orderedPayload, planBlocked)).assertEqual('');

      // §07: previewOf strips cache path title
      const pathTitlePayload: SharedPayload = {
        caption: '',
        media: [mkItem('file', 'doc.pdf', '/data/storage/el2/base/cache/share_in/Report%201.pdf')]
      };
      expect(previewOf(pathTitlePayload)).assertEqual('Report 1.pdf');

      // §08: topmost listener claims first & editing state propagates
      const order: string[] = [];
      const offOld = onShareTargeted((): ShareTargetClaimStatus => {
        order.push('old');
        return 'claimed';
      });
      const offTop = onShareTargeted((): ShareTargetClaimStatus => {
        order.push('top');
        return 'editing';
      });
      // Top is editing, old claims only if top didn't claim — test editing alone first
      offOld();
      expect(notifyShareTargeted(42, false)).assertEqual('editing');
      offTop();

      // §11: video overflow uses ss_btn_confirm_media
      const videos10: SharedItem[] = [];
      for (let i: number = 1; i <= 10; i++) {
        videos10.push(mkItem('video', `v${i}.mp4`));
      }
      const sumV10 = summarizeSharedPayload({ caption: '', media: videos10 });
      const actV10 = computeSharePrimaryAction(sumV10, 1, false, false, false, null);
      expect(actV10.kind).assertEqual('confirm_capacity');
      expect(actV10.labelKey).assertEqual('ss_btn_confirm_media');
    });
  });
}
