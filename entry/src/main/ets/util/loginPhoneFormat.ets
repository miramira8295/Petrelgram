// 登录手机号纯函数：本地号码清洗、按地区排版展示、验证码页脱敏显示。
// 不依赖 ArkUI/资源管理器，可直接进入本地 Hypium 单测。

export const MIN_LOCAL_PHONE_DIGITS: number = 4;
export const MAX_LOCAL_PHONE_DIGITS: number = 15;

export interface InternationalPhoneParseResult {
  matchedCallingCode: string;
  localDigits: string;
  switchedRegion: boolean;
}

export function stripNonDigits(raw: string, maxLen: number = MAX_LOCAL_PHONE_DIGITS): string {
  const digits: string = raw.replace(/[^0-9]/g, '');
  if (maxLen <= 0 || digits.length <= maxLen) {
    return digits;
  }
  return digits.substring(0, maxLen);
}

// 解析用户粘贴或系统自动填充的号码：
// - 仅当原文显式带有国际前缀（+ 或 00）时才拆分区号，绝不擅自截断纯本地号码；
// - 区号按长度降序匹配，优先使用实时国家表，回退到内置常见区号表。
export function parseInternationalPhoneInput(
  raw: string,
  callingCodes: string[],
  currentCallingCode: string
): InternationalPhoneParseResult {
  const trimmed: string = raw.trim();
  const hasPlusPrefix: boolean = trimmed.startsWith('+');
  const hasDoubleZeroPrefix: boolean = !hasPlusPrefix && trimmed.startsWith('00');
  if (!hasPlusPrefix && !hasDoubleZeroPrefix) {
    return {
      matchedCallingCode: '',
      localDigits: stripNonDigits(raw, MAX_LOCAL_PHONE_DIGITS),
      switchedRegion: false
    };
  }
  const withoutPrefix: string = hasPlusPrefix ? trimmed.substring(1) : trimmed.substring(2);
  const allDigits: string = stripNonDigits(withoutPrefix, 20);
  if (allDigits === '') {
    return { matchedCallingCode: '', localDigits: '', switchedRegion: false };
  }

  // 合并可用区号并按长度降序去重，确保 852/886 等长区号先于短区号匹配。
  const pool: string[] = [];
  const seen: Set<string> = new Set<string>();
  const addCode = (c: string): void => {
    const clean: string = stripNonDigits(c, 5);
    if (clean !== '' && !seen.has(clean)) {
      seen.add(clean);
      pool.push(clean);
    }
  };
  if (currentCallingCode !== '') {
    addCode(currentCallingCode);
  }
  for (let i = 0; i < callingCodes.length; i++) {
    addCode(callingCodes[i]);
  }
  for (let i = 0; i < KNOWN_CALLING_CODES.length; i++) {
    addCode(KNOWN_CALLING_CODES[i]);
  }
  pool.sort((a: string, b: string): number => b.length - a.length);

  for (let i = 0; i < pool.length; i++) {
    const candidate: string = pool[i];
    if (allDigits.startsWith(candidate) && allDigits.length > candidate.length) {
      const local: string = stripNonDigits(allDigits.substring(candidate.length), MAX_LOCAL_PHONE_DIGITS);
      return {
        matchedCallingCode: candidate,
        localDigits: local,
        switchedRegion: currentCallingCode !== '' && candidate !== currentCallingCode
      };
    }
  }
  return {
    matchedCallingCode: '',
    localDigits: stripNonDigits(allDigits, MAX_LOCAL_PHONE_DIGITS),
    switchedRegion: false
  };
}

export function isValidLocalPhoneLength(digits: string): boolean {
  return digits.length >= MIN_LOCAL_PHONE_DIGITS && digits.length <= MAX_LOCAL_PHONE_DIGITS;
}

function groupByPattern(digits: string, groups: number[]): string {
  if (digits === '') {
    return '';
  }
  const parts: string[] = [];
  let cursor: number = 0;
  for (let i = 0; i < groups.length && cursor < digits.length; i++) {
    const size: number = groups[i];
    parts.push(digits.substring(cursor, Math.min(digits.length, cursor + size)));
    cursor += size;
  }
  if (cursor < digits.length) {
    parts.push(digits.substring(cursor));
  }
  return parts.join(' ');
}

// 按国家/地区规则排版本地号码。仅对有明确常见分组习惯的地区分组，
// 禁止把同一分组规则套给所有地区（见 UED §05 #2）。
export function formatLocalPhoneForDisplay(
  digits: string, iso2: string, callingCode: string
): string {
  const clean: string = stripNonDigits(digits, MAX_LOCAL_PHONE_DIGITS);
  if (clean === '') {
    return '';
  }
  const upperIso: string = iso2.toUpperCase();
  if (upperIso === 'CN' || callingCode === '86') {
    return groupByPattern(clean, [3, 4, 4]);
  }
  if (upperIso === 'HK' || upperIso === 'MO' || upperIso === 'SG' ||
    callingCode === '852' || callingCode === '853' || callingCode === '65') {
    return groupByPattern(clean, [4, 4]);
  }
  if (upperIso === 'US' || upperIso === 'CA' || callingCode === '1') {
    return groupByPattern(clean, [3, 3, 4]);
  }
  if (upperIso === 'TW' || callingCode === '886') {
    return groupByPattern(clean, [3, 3, 3]);
  }
  return clean;
}

// 常见国际区号列表（长度优先匹配），用于把 TDLib 返回的完整号码拆出区号与本地号。
const KNOWN_CALLING_CODES: string[] = [
  '852', '853', '886', '880', '971', '966', '972', '380', '351', '358', '420', '234', '254',
  '86', '65', '60', '81', '82', '66', '84', '63', '62', '91', '90', '44', '33', '49', '39',
  '34', '31', '32', '41', '43', '46', '47', '45', '48', '30', '52', '55', '54', '56', '57',
  '61', '64', '27', '20', '92',
  '1', '7'
];

// 将完整国际号码脱敏为易识别的目标串（如 +86 100 •••• 0628），
// 大字号/窄屏下优先保留区号与尾号。
export function maskPhoneNumberForDisplay(rawPhone: string): string {
  const trimmed: string = rawPhone.trim();
  if (trimmed === '') {
    return '';
  }
  const digits: string = stripNonDigits(trimmed, 20);
  if (digits.length < 6) {
    return trimmed.startsWith('+') ? trimmed : `+${digits}`;
  }
  let code: string = '';
  let local: string = digits;
  for (let i = 0; i < KNOWN_CALLING_CODES.length; i++) {
    const candidate: string = KNOWN_CALLING_CODES[i];
    if (digits.startsWith(candidate) && digits.length - candidate.length >= 5) {
      code = candidate;
      local = digits.substring(candidate.length);
      break;
    }
  }
  const prefixLen: number = local.length >= 9 ? 3 : (local.length >= 7 ? 2 : 1);
  const suffixLen: number = local.length >= 8 ? 4 : (local.length >= 6 ? 3 : 2);
  if (local.length <= prefixLen + suffixLen) {
    return code !== '' ? `+${code} ${local}` : `+${digits}`;
  }
  const head: string = local.substring(0, prefixLen);
  const tail: string = local.substring(local.length - suffixLen);
  const maskedLocal: string = `${head} •••• ${tail}`;
  return code !== '' ? `+${code} ${maskedLocal}` : `+${maskedLocal}`;
}
