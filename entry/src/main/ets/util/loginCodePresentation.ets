// 验证码页呈现模型（纯函数）：按 TDLib code_info 决定标题、说明、目标行、
// 专属插画、输入形态（数字方格 vs 短信单词/短语文本）、方格尺寸与重发文案键。

import { maskPhoneNumberForDisplay } from './loginPhoneFormat';

export type LoginArtworkKind = 'device' | 'mail' | 'call' | 'lock' | 'user';
export type CodeInputMode = 'grid' | 'text' | 'numeric_variable';

export interface CodeDeliveryPresentation {
  artwork: LoginArtworkKind;
  titleKey: string;
  descKey: string;
  descArg: string;
  targetLine: string;
  isTextInput: boolean;
  inputMode: CodeInputMode;
}

export interface CodeGridMetrics {
  gapVp: number;
  cellHeightVp: number;
  fontSizeFp: number;
  radiusVp: number;
}

export function isTextCodeType(codeType: string): boolean {
  return codeType === 'authenticationCodeTypeSmsWord' ||
    codeType === 'authenticationCodeTypeSmsPhrase';
}

// FlashCall 仅下发 pattern 而无固定位数，不能按默认 5 格截断或自动提交。
export function isVariableNumericCodeType(codeType: string, hasFixedLength: boolean = false): boolean {
  return codeType === 'authenticationCodeTypeFlashCall' && !hasFixedLength;
}

export function codeArtworkKind(codeType: string): LoginArtworkKind {
  if (codeType === 'authenticationCodeTypeEmailAddress') {
    return 'mail';
  }
  if (codeType === 'authenticationCodeTypeCall' ||
    codeType === 'authenticationCodeTypeFlashCall' ||
    codeType === 'authenticationCodeTypeMissedCall') {
    return 'call';
  }
  return 'device';
}

export function codeDeliveryPresentation(
  codeType: string,
  phoneNumber: string,
  destination: string,
  codeLength: number,
  firstHint: string,
  hasFixedLength: boolean = true
): CodeDeliveryPresentation {
  const maskedPhone: string = maskPhoneNumberForDisplay(phoneNumber);
  const artwork: LoginArtworkKind = codeArtworkKind(codeType);

  switch (codeType) {
    case 'authenticationCodeTypeTelegramMessage':
      return {
        artwork,
        titleKey: 'lg_enter_code',
        descKey: 'lg_code_other_device',
        descArg: '',
        targetLine: maskedPhone,
        isTextInput: false,
        inputMode: 'grid'
      };
    case 'authenticationCodeTypeSms':
    case 'authenticationCodeTypeFirebaseAndroid':
      return {
        artwork,
        titleKey: 'lg_code_title_sms',
        descKey: 'lg_code_sms_sent_label',
        descArg: '',
        targetLine: maskedPhone,
        isTextInput: false,
        inputMode: 'grid'
      };
    case 'authenticationCodeTypeSmsWord':
      return {
        artwork,
        titleKey: 'lg_code_title_sms_text',
        descKey: firstHint !== '' ? 'lg_code_sms_text_hint_letter' : 'lg_code_sms_text_hint',
        descArg: firstHint,
        targetLine: maskedPhone,
        isTextInput: true,
        inputMode: 'text'
      };
    case 'authenticationCodeTypeSmsPhrase':
      return {
        artwork,
        titleKey: 'lg_code_title_sms_text',
        descKey: firstHint !== '' ? 'lg_code_sms_text_hint_word' : 'lg_code_sms_text_hint',
        descArg: firstHint,
        targetLine: maskedPhone,
        isTextInput: true,
        inputMode: 'text'
      };
    case 'authenticationCodeTypeEmailAddress':
      return {
        artwork,
        titleKey: 'lg_code_title_email',
        descKey: destination !== '' ? 'lg_code_email_sent_label' : 'lg_code_email',
        descArg: '',
        targetLine: destination,
        isTextInput: false,
        inputMode: 'grid'
      };
    case 'authenticationCodeTypeCall':
      return {
        artwork,
        titleKey: 'lg_code_title_call',
        descKey: 'lg_code_call_hint',
        descArg: '',
        targetLine: maskedPhone,
        isTextInput: false,
        inputMode: 'grid'
      };
    case 'authenticationCodeTypeFlashCall':
      return {
        artwork,
        titleKey: 'lg_code_title_flash_call',
        descKey: 'lg_code_flash_call_hint',
        descArg: '',
        targetLine: destination !== '' ? destination : maskedPhone,
        isTextInput: false,
        inputMode: isVariableNumericCodeType(codeType, hasFixedLength) ? 'numeric_variable' : 'grid'
      };
    case 'authenticationCodeTypeMissedCall':
      return {
        artwork,
        titleKey: 'lg_code_title_missed_call',
        descKey: codeLength > 0 ? 'lg_code_missed_call_digits' : 'lg_code_missed_call_hint',
        descArg: codeLength > 0 ? `${codeLength}` : '',
        targetLine: maskedPhone,
        isTextInput: false,
        inputMode: 'grid'
      };
    case 'authenticationCodeTypeFragment':
      return {
        artwork,
        titleKey: 'lg_enter_code',
        descKey: 'lg_code_fragment',
        descArg: '',
        targetLine: maskedPhone,
        isTextInput: false,
        inputMode: 'grid'
      };
    default:
      return {
        artwork,
        titleKey: 'lg_enter_code',
        descKey: maskedPhone !== '' ? 'lg_code_sent_generic' : 'lg_code_telegram_or_sms',
        descArg: '',
        targetLine: maskedPhone,
        isTextInput: false,
        inputMode: 'grid'
      };
  }
}

// 倒计时文案按 next_type 精确区分（语音电话 / 闪呼 / 未接来电 / 短信 / Telegram）。
export function resendCountdownPluralKey(nextCodeType: string): string {
  switch (nextCodeType) {
    case 'authenticationCodeTypeSms':
    case 'authenticationCodeTypeSmsWord':
    case 'authenticationCodeTypeSmsPhrase':
      return 'lg_resend_in_sms';
    case 'authenticationCodeTypeCall':
      return 'lg_resend_in_call';
    case 'authenticationCodeTypeFlashCall':
      return 'lg_resend_in_flash_call';
    case 'authenticationCodeTypeMissedCall':
      return 'lg_resend_in_missed_call';
    case 'authenticationCodeTypeTelegramMessage':
      return 'lg_resend_in_telegram';
    default:
      return 'lg_resend_in';
  }
}

export function resendActionKey(nextCodeType: string): string {
  switch (nextCodeType) {
    case 'authenticationCodeTypeTelegramMessage':
      return 'lg_use_telegram';
    case 'authenticationCodeTypeSms':
    case 'authenticationCodeTypeSmsWord':
    case 'authenticationCodeTypeSmsPhrase':
      return 'lg_use_sms';
    case 'authenticationCodeTypeCall':
      return 'lg_use_call';
    case 'authenticationCodeTypeFlashCall':
      return 'lg_use_flash_call';
    case 'authenticationCodeTypeMissedCall':
      return 'lg_use_missed_call';
    default:
      return 'lg_resend';
  }
}

// 无下一渠道时，应用内消息补充第二行引导；其他渠道仅显示单行「此方式暂不支持重发」。
export function noResendSecondaryHintKey(codeType: string): string {
  if (codeType === 'authenticationCodeTypeTelegramMessage') {
    return 'lg_use_other_device';
  }
  return '';
}

// 按验证码位数与窗口宽度计算网格尺寸，确保 4–8 位在 320vp 窄屏与大字号下都不换行不溢出。
export function computeCodeGridMetrics(codeLength: number, isNarrow: boolean): CodeGridMetrics {
  const clamped: number = Math.max(4, Math.min(8, codeLength));
  if (clamped <= 5) {
    return {
      gapVp: isNarrow ? 8 : 10,
      cellHeightVp: isNarrow ? 54 : 62,
      fontSizeFp: isNarrow ? 24 : 27,
      radiusVp: 14
    };
  }
  if (clamped === 6) {
    return {
      gapVp: isNarrow ? 6 : 8,
      cellHeightVp: isNarrow ? 50 : 56,
      fontSizeFp: isNarrow ? 22 : 25,
      radiusVp: 13
    };
  }
  return {
    gapVp: isNarrow ? 4 : 6,
    cellHeightVp: isNarrow ? 46 : 50,
    fontSizeFp: isNarrow ? 20 : 22,
    radiusVp: 11
  };
}
