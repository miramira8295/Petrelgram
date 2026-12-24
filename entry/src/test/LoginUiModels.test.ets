import { describe, expect, it } from '@ohos/hypium';
import {
  formatLocalPhoneForDisplay, isValidLocalPhoneLength,
  maskPhoneNumberForDisplay, parseInternationalPhoneInput, stripNonDigits
} from '../main/ets/util/loginPhoneFormat';
import {
  codeDeliveryPresentation, computeCodeGridMetrics, isTextCodeType,
  isVariableNumericCodeType, noResendSecondaryHintKey, resendActionKey,
  resendCountdownPluralKey
} from '../main/ets/util/loginCodePresentation';
import { computeLoginLayout } from '../main/ets/util/loginLayoutModel';

export default function loginUiModelsTest() {
  describe('loginUiModels', () => {
    it('formats_china_mainland_phone_3_4_4_and_preserves_other_regions', 0, () => {
      expect(formatLocalPhoneForDisplay('10000000628', 'CN', '86')).assertEqual('100 0000 0628');
      expect(formatLocalPhoneForDisplay('1000000', 'CN', '86')).assertEqual('100 0000');
      expect(formatLocalPhoneForDisplay('91234567', 'HK', '852')).assertEqual('9123 4567');
      expect(formatLocalPhoneForDisplay('4155550199', 'US', '1')).assertEqual('415 555 0199');
      // 禁止将 3-4-4 分组规则套给其他无明确分组习惯的地区
      expect(formatLocalPhoneForDisplay('79123456789', 'DE', '49')).assertEqual('79123456789');
      expect(stripNonDigits('+86 100-0000 0628', 15)).assertEqual('8610000000628');
      expect(isValidLocalPhoneLength('123')).assertFalse();
      expect(isValidLocalPhoneLength('1234')).assertTrue();
      expect(isValidLocalPhoneLength('123456789012345')).assertTrue();
      expect(isValidLocalPhoneLength('1234567890123456')).assertFalse();
    });

    it('masks_e164_phone_preserving_country_code_and_tail', 0, () => {
      expect(maskPhoneNumberForDisplay('+8610000000628')).assertEqual('+86 100 •••• 0628');
      expect(maskPhoneNumberForDisplay('+14155550199')).assertEqual('+1 415 •••• 0199');
      expect(maskPhoneNumberForDisplay('+85291234567')).assertEqual('+852 91 •••• 4567');
      expect(maskPhoneNumberForDisplay('')).assertEqual('');
    });

    it('maps_all_code_delivery_channels_to_expected_artwork_and_copy', 0, () => {
      const tg = codeDeliveryPresentation('authenticationCodeTypeTelegramMessage', '+8610000000628', '', 5, '');
      expect(tg.artwork).assertEqual('device');
      expect(tg.titleKey).assertEqual('lg_enter_code');
      expect(tg.descKey).assertEqual('lg_code_other_device');
      expect(tg.targetLine).assertEqual('+86 100 •••• 0628');
      expect(tg.isTextInput).assertFalse();

      const sms = codeDeliveryPresentation('authenticationCodeTypeSms', '+8610000000628', '', 6, '');
      expect(sms.titleKey).assertEqual('lg_code_title_sms');
      expect(sms.descKey).assertEqual('lg_code_sms_sent_label');
      expect(sms.isTextInput).assertFalse();

      const smsWord = codeDeliveryPresentation('authenticationCodeTypeSmsWord', '+8610000000628', '', 5, 'b');
      expect(smsWord.titleKey).assertEqual('lg_code_title_sms_text');
      expect(smsWord.descKey).assertEqual('lg_code_sms_text_hint_letter');
      expect(smsWord.descArg).assertEqual('b');
      expect(smsWord.isTextInput).assertTrue();
      expect(smsWord.inputMode).assertEqual('text');

      const smsPhrase = codeDeliveryPresentation('authenticationCodeTypeSmsPhrase', '+8610000000628', '', 5, 'hello');
      expect(smsPhrase.titleKey).assertEqual('lg_code_title_sms_text');
      expect(smsPhrase.descKey).assertEqual('lg_code_sms_text_hint_word');
      expect(smsPhrase.descArg).assertEqual('hello');
      expect(smsPhrase.inputMode).assertEqual('text');
      expect(isTextCodeType('authenticationCodeTypeSmsPhrase')).assertTrue();
      expect(isTextCodeType('authenticationCodeTypeSms')).assertFalse();

      const flash = codeDeliveryPresentation('authenticationCodeTypeFlashCall', '+8610000000628', '+7900*', 5, '', false);
      expect(flash.artwork).assertEqual('call');
      expect(flash.inputMode).assertEqual('numeric_variable');
      expect(isVariableNumericCodeType('authenticationCodeTypeFlashCall', false)).assertTrue();
      expect(isVariableNumericCodeType('authenticationCodeTypeCall', false)).assertFalse();

      const mail = codeDeliveryPresentation('authenticationCodeTypeEmailAddress', '', 'x•••@example.com', 8, '');
      expect(mail.artwork).assertEqual('mail');
      expect(mail.titleKey).assertEqual('lg_code_title_email');
      expect(mail.targetLine).assertEqual('x•••@example.com');

      const missed = codeDeliveryPresentation('authenticationCodeTypeMissedCall', '+8610000000628', '+123', 4, '');
      expect(missed.artwork).assertEqual('call');
      expect(missed.titleKey).assertEqual('lg_code_title_missed_call');
      expect(missed.descKey).assertEqual('lg_code_missed_call_digits');
      expect(missed.descArg).assertEqual('4');

      const frag = codeDeliveryPresentation('authenticationCodeTypeFragment', '+8610000000628', '', 5, '');
      expect(frag.descKey).assertEqual('lg_code_fragment');
    });

    it('computes_code_grid_metrics_and_resend_keys', 0, () => {
      const m5 = computeCodeGridMetrics(5, false);
      const m6 = computeCodeGridMetrics(6, false);
      const m8Narrow = computeCodeGridMetrics(8, true);
      expect(m5.gapVp).assertEqual(10);
      expect(m6.gapVp).assertEqual(8);
      expect(m8Narrow.gapVp).assertEqual(4);
      expect(m8Narrow.cellHeightVp).assertEqual(46);

      expect(resendCountdownPluralKey('authenticationCodeTypeSms')).assertEqual('lg_resend_in_sms');
      expect(resendCountdownPluralKey('authenticationCodeTypeCall')).assertEqual('lg_resend_in_call');
      expect(resendCountdownPluralKey('authenticationCodeTypeFlashCall')).assertEqual('lg_resend_in_flash_call');
      expect(resendCountdownPluralKey('authenticationCodeTypeMissedCall')).assertEqual('lg_resend_in_missed_call');
      expect(resendCountdownPluralKey('authenticationCodeTypeTelegramMessage')).assertEqual('lg_resend_in_telegram');
      expect(resendActionKey('authenticationCodeTypeSms')).assertEqual('lg_use_sms');
      expect(resendActionKey('authenticationCodeTypeCall')).assertEqual('lg_use_call');
      expect(resendActionKey('authenticationCodeTypeFlashCall')).assertEqual('lg_use_flash_call');
      expect(resendActionKey('authenticationCodeTypeMissedCall')).assertEqual('lg_use_missed_call');
      expect(noResendSecondaryHintKey('authenticationCodeTypeTelegramMessage')).assertEqual('lg_use_other_device');
      expect(noResendSecondaryHintKey('authenticationCodeTypeEmailAddress')).assertEqual('');
    });

    it('parses_explicit_international_paste_without_truncating_local_numbers', 0, () => {
      const codes: string[] = ['86', '852', '1', '44'];
      const sameRegion = parseInternationalPhoneInput('+86 100 0000 0628', codes, '86');
      expect(sameRegion.matchedCallingCode).assertEqual('86');
      expect(sameRegion.localDigits).assertEqual('10000000628');
      expect(sameRegion.switchedRegion).assertFalse();

      const switched = parseInternationalPhoneInput('+852 2800 0000', codes, '86');
      expect(switched.matchedCallingCode).assertEqual('852');
      expect(switched.localDigits).assertEqual('28000000');
      expect(switched.switchedRegion).assertTrue();

      const doubleZero = parseInternationalPhoneInput('00852 2800 0000', codes, '86');
      expect(doubleZero.matchedCallingCode).assertEqual('852');
      expect(doubleZero.localDigits).assertEqual('28000000');
      expect(doubleZero.switchedRegion).assertTrue();

      // 纯本地号码前几位恰好等于区号也不得截断
      const plainLocal = parseInternationalPhoneInput('8610000000', codes, '86');
      expect(plainLocal.matchedCallingCode).assertEqual('');
      expect(plainLocal.localDigits).assertEqual('8610000000');
      expect(plainLocal.switchedRegion).assertFalse();
    });

    it('adapts_login_layout_for_narrow_tablet_and_keyboard', 0, () => {
      const normal = computeLoginLayout({
        screenWidthVp: 402, screenHeightVp: 844, keyboardHeightVp: 0,
        topSafeVp: 44, bottomSafeVp: 28, hasTopChrome: true
      });
      expect(normal.sidePaddingVp).assertEqual(26);
      expect(normal.primaryButtonHeightVp).assertEqual(54);
      expect(normal.heroVisible).assertTrue();
      expect(normal.qrSizeVp).assertEqual(252);

      const narrowKb = computeLoginLayout({
        screenWidthVp: 320, screenHeightVp: 640, keyboardHeightVp: 280,
        topSafeVp: 36, bottomSafeVp: 20, hasTopChrome: true
      });
      expect(narrowKb.isNarrow).assertTrue();
      expect(narrowKb.sidePaddingVp).assertEqual(17);
      expect(narrowKb.primaryButtonHeightVp).assertEqual(48);
      expect(narrowKb.heroVisible).assertFalse();

      const tablet = computeLoginLayout({
        screenWidthVp: 1024, screenHeightVp: 768, keyboardHeightVp: 0,
        topSafeVp: 28, bottomSafeVp: 20, hasTopChrome: true
      });
      expect(tablet.isWide).assertTrue();
      expect(tablet.maxFormWidthVp).assertEqual(430);
    });
  });
}
