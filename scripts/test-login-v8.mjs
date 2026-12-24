// Verification suite for the Petrel Login UED + Group 14 upgrade.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const root = process.cwd();
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8');

// 1. All 5 rasterized @3x artwork PNGs exist with valid PNG signatures.
const pngSig = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
for (const name of ['device', 'mail', 'call', 'lock', 'user']) {
  const buf = fs.readFileSync(path.join(root, `entry/src/main/resources/base/media/login_art_${name}.png`));
  assert.ok(buf.subarray(0, 8).equals(pngSig), `login_art_${name}.png must be a valid PNG`);
}

// 2. Structural & performance invariants across the 5 login pages.
const loginPages = [
  'entry/src/main/ets/pages/login/PhoneNumberPage.ets',
  'entry/src/main/ets/pages/login/CodePage.ets',
  'entry/src/main/ets/pages/login/QrLoginPage.ets',
  'entry/src/main/ets/pages/login/PasswordPage.ets',
  'entry/src/main/ets/pages/login/RegisterPage.ets'
];
for (const rel of loginPages) {
  const src = read(rel);
  assert.doesNotMatch(src, /lg_back_to_account/, `${rel} must not render a duplicate back-to-account button`);
  assert.doesNotMatch(src, /top:\s*this\.topSafe\s*\+/, `${rel} must not double-pad topSafeHeight`);
  assert.doesNotMatch(src, /#263390EC|#FF3B30|#34C759/i, `${rel} must use themed color resources instead of hardcoded literals`);
  assert.match(src, /computeLoginLayout\(/, `${rel} must use computeLoginLayout for responsive window/keyboard adaptation`);
  assert.match(src, /APPEARANCE_EPOCH/, `${rel} must subscribe to APPEARANCE_EPOCH`);
  assert.match(src, /app\.color\.login_bg/, `${rel} must use login_bg background`);
}

// 3. Key feature & performance checks per page.
const phoneSrc = read('entry/src/main/ets/pages/login/PhoneNumberPage.ets');
assert.match(phoneSrc, /LazyForEach\(/, 'Country picker must use LazyForEach');
assert.match(phoneSrc, /ContentType\.PHONE_NUMBER/, 'PhoneNumberPage must declare PHONE_NUMBER autofill ContentType');
assert.doesNotMatch(phoneSrc, /setTimeout\([\s\S]{0,80}800\)/, 'Country picker must not retain the 800ms click lockout');
assert.match(phoneSrc, /parseInternationalPhoneInput\(/, 'PhoneNumberPage must parse explicit international paste/autofill');
assert.match(phoneSrc, /pendingAction/, 'PhoneNumberPage must separate phone and QR pending states');
assert.match(phoneSrc, /failedAction/, 'PhoneNumberPage must separate phone and QR failed retry states');

const codeSrc = read('entry/src/main/ets/pages/login/CodePage.ets');
assert.match(codeSrc, /isTextCodeType\(/, 'CodePage must support SmsWord/SmsPhrase text input mode');
assert.match(codeSrc, /isVariableNumericCodeType\(/, 'CodePage must handle variable-length FlashCall without premature auto-submit');
assert.match(codeSrc, /returnToPhoneFromCode\(/, 'CodePage must support confirmed change-phone return');
assert.match(codeSrc, /openChangePhoneSheet\(/, 'CodePage must cancel auto-submit when opening change-phone sheet');
assert.match(codeSrc, /clearAllTimers\(/, 'CodePage must clear all timers on unmount');
assert.match(codeSrc, /runLoginShakeKeyframe\(/, 'CodePage must run keyframe shake on invalid code');

const qrSrc = read('entry/src/main/ets/pages/login/QrLoginPage.ets');
assert.match(qrSrc, /\.release\(\)/, 'QrLoginPage must release old/final PixelMaps');
assert.match(qrSrc, /lg_qr_step2_fmt/, 'QrLoginPage must interpolate activeSessions connect-desktop label');

const pwSrc = read('entry/src/main/ets/pages/login/PasswordPage.ets');
assert.match(pwSrc, /ContentType\.PASSWORD/, 'PasswordPage must declare PASSWORD autofill ContentType');
assert.match(pwSrc, /requestPasswordRecovery\(/, 'PasswordPage must wire pre-login password recovery');
assert.match(pwSrc, /recoverPassword\(/, 'PasswordPage must wire recoverAuthenticationPassword');
assert.match(pwSrc, /confirmNewPassword/, 'PasswordPage recovery must require confirming new password by default');
assert.match(pwSrc, /confirmRemoveTwoStep\(/, 'PasswordPage 2FA removal must require separate confirmation');

const regSrc = read('entry/src/main/ets/pages/login/RegisterPage.ets');
assert.match(regSrc, /ContentType\.PERSON_FIRST_NAME/, 'RegisterPage must declare PERSON_FIRST_NAME ContentType');
assert.match(regSrc, /termsSheet\(/, 'RegisterPage must present Terms of Service in a scrollable bindSheet');

const heroSrc = read('entry/src/main/ets/pages/login/LoginHero.ets');
assert.match(heroSrc, /renderGroup\(true\)/, 'LoginHero must cache artwork with renderGroup(true)');
assert.match(heroSrc, /KEY_POWER_SMOOTH_TRANSITIONS/, 'LoginHero must respect reduced-motion / power-saving gate');

const indexSrc = read('entry/src/main/ets/pages/Index.ets');
assert.match(indexSrc, /loginStageTransition\(/, 'Index.ets must use declarative TransitionEffect for login stage changes');

// 4. Verify all 20 locales have all new login strings & plurals.
const locales = [
  'base', 'en_US', 'zh_Hant', 'ja', 'ko', 'vi', 'de', 'fr', 'it', 'es',
  'pt', 'id', 'ms', 'th', 'ru', 'uk', 'tr', 'ar', 'fa', 'hi'
];
const requiredStrings = [
  'lg_login_title', 'lg_get_code', 'lg_retry', 'lg_qr_sign_in_other', 'lg_clear_search',
  'lg_country_empty_title', 'lg_country_empty_hint', 'lg_qr_generating', 'lg_qr_auto_refresh',
  'lg_code_title_sms', 'lg_code_title_sms_text', 'lg_code_title_email', 'lg_code_title_call',
  'lg_code_title_flash_call', 'lg_code_title_missed_call', 'lg_change_phone', 'lg_change_phone_confirm',
  'lg_forgot_password', 'lg_recovery_title', 'lg_recovery_submit', 'lg_recovery_set_and_sign_in',
  'lg_recovery_remove_2fa', 'lg_recovery_remove_confirm', 'lg_err_recovery_na',
  'lg_preparing_qr', 'lg_retry_qr', 'lg_region_auto_switched', 'lg_resending',
  'lg_code_sms_text_hint_word', 'lg_use_flash_call', 'lg_use_missed_call', 'lg_qr_step2_fmt',
  'lg_read_terms', 'lg_terms_sheet_title',
  'lg_err_phone_invalid', 'lg_err_code_invalid', 'lg_err_code_expired', 'lg_err_password_invalid',
  'lg_err_flood_wait', 'lg_err_connection_failed'
];
const requiredPlurals = [
  'lg_resend_in_sms', 'lg_resend_in_call', 'lg_resend_in_flash_call', 'lg_resend_in_missed_call',
  'lg_resend_in_telegram', 'lg_err_flood_wait_in'
];
for (const loc of locales) {
  const sArr = JSON.parse(read(`entry/src/main/resources/${loc}/element/string.json`)).string;
  const sSet = new Set(sArr.map((x) => x.name));
  for (const k of requiredStrings) {
    assert.ok(sSet.has(k), `${loc}/string.json missing ${k}`);
  }
  const pArr = JSON.parse(read(`entry/src/main/resources/${loc}/element/plural.json`)).plural;
  const pSet = new Set(pArr.map((x) => x.name));
  for (const k of requiredPlurals) {
    assert.ok(pSet.has(k), `${loc}/plural.json missing ${k}`);
  }
}

console.log('PASS: Login UED + Group 14 invariants, performance guards, artworks, and 20-locale coverage.');
