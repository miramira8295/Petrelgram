import { describe, it, expect } from '@ohos/hypium';
import {
  classifyAuthError, isAuthKeyDuplicatedError, isInternalAuthError,
  needsAuthorizationReset, QR_CONFIRMATION_STATE
} from '../main/ets/util/authError';
import { TdClient } from '../main/ets/tdkit/TdClient';
import { TdBridge, TdError } from '../main/ets/tdkit/TdTypes';

class AuthErrorFakeBridge implements TdBridge {
  onRecv: ((json: string) => void) | null = null;
  lastExtra: string = '';
  init(onReceive: (json: string) => void): void { this.onRecv = onReceive; }
  send(json: string): void {
    const parsed = JSON.parse(json) as Record<string, Object>;
    this.lastExtra = (parsed['@extra'] as string | undefined) ?? '';
  }
}

export default function authErrorTextTest() {
  describe('authError', () => {
    // TDLib 的「Call to <method> unexpected」是它在抱怨自己的授权状态机对不上，
    // 用户既看不懂也无从下手。手机模拟器上实测能稳定复现两条：
    // 冷启动点扫码、以及扫码态下提交手机号。
    it('treats_call_to_unexpected_as_internal', 0, () => {
      expect(isInternalAuthError('Call to setAuthenticationPhoneNumber unexpected')).assertTrue();
      expect(isInternalAuthError('Call to requestQrCodeAuthentication unexpected')).assertTrue();
    });

    // 真实的服务端错误要原样透出去：它们是用户能据此行动的（换号码、等一等、
    // 去官方客户端解封），我们编一句「请稍后重试」反而把信息删掉了。
    it('passes_through_real_server_errors', 0, () => {
      expect(isInternalAuthError('PHONE_NUMBER_INVALID')).assertFalse();
      expect(isInternalAuthError('PHONE_NUMBER_BANNED')).assertFalse();
      expect(isInternalAuthError('FLOOD_WAIT_86400')).assertFalse();
      expect(isInternalAuthError('PHONE_CODE_INVALID')).assertFalse();
    });

    // 空串/异常输入不该被当成内部错误——那会把「没有错误」显示成一句提示。
    it('handles_empty_and_odd_input', 0, () => {
      expect(isInternalAuthError('')).assertFalse();
      expect(isInternalAuthError('   ')).assertFalse();
    });

    // 大小写与前后空白不该影响判定：TDLib 各版本的措辞有过出入。
    it('is_case_and_whitespace_insensitive', 0, () => {
      expect(isInternalAuthError('  CALL TO logOut UNEXPECTED  ')).assertTrue();
    });

    // 「unexpected」出现在真实服务端错误里的可能性：目前 Telegram 的错误码全是
    // 大写下划线常量，不含这个词。但判定收窄到「Call to ... unexpected」这个
    // 完整形状，比裸 indexOf('unexpected') 稳，免得哪天误伤。
    it('does_not_match_bare_unexpected', 0, () => {
      expect(isInternalAuthError('UNEXPECTED_SERVER_RESPONSE')).assertFalse();
    });

    // 扫码授权态是**持久化**的：TDLib 把它写进 td.binlog，之后每次冷启动都恢复，
    // setAuthenticationPhoneNumber 被永久拒绝，用户再也用不了手机号登录
    // （手机模拟器 hilog 实证：污染态 WaitTdlibParameters -> WaitOtherDeviceConfirmation，
    // 跳过 WaitPhoneNumber；干净态才走 WaitPhoneNumber）。
    // 唯一的出路是清掉本地授权数据重来，但那是破坏性的——所以判定必须**两个条件同时成立**。
    it('resets_only_when_stuck_in_qr_state_and_rejected', 0, () => {
      expect(needsAuthorizationReset(
        'Call to setAuthenticationPhoneNumber unexpected', QR_CONFIRMATION_STATE)).assertTrue();
    });

    // 同样的拒绝，但授权态不是扫码态——那是别的时机问题，重试就够了，不该清数据。
    it('does_not_reset_when_not_in_qr_state', 0, () => {
      expect(needsAuthorizationReset(
        'Call to setAuthenticationPhoneNumber unexpected',
        'authorizationStateWaitPhoneNumber')).assertFalse();
      expect(needsAuthorizationReset(
        'Call to setAuthenticationPhoneNumber unexpected', '')).assertFalse();
    });

    // 在扫码态下，但错误是真实的服务端错误——号码本身有问题，清数据解决不了，
    // 反而把用户的本地状态白白毁掉。
    it('does_not_reset_on_real_server_errors', 0, () => {
      expect(needsAuthorizationReset('PHONE_NUMBER_INVALID', QR_CONFIRMATION_STATE)).assertFalse();
      expect(needsAuthorizationReset('FLOOD_WAIT_86400', QR_CONFIRMATION_STATE)).assertFalse();
      expect(needsAuthorizationReset('PHONE_NUMBER_BANNED', QR_CONFIRMATION_STATE)).assertFalse();
    });

    // 空输入不该触发破坏性操作。
    it('does_not_reset_on_empty_input', 0, () => {
      expect(needsAuthorizationReset('', QR_CONFIRMATION_STATE)).assertFalse();
    });

    it('detects_auth_key_duplicated_error', 0, () => {
      expect(isAuthKeyDuplicatedError(406, 'AUTH_KEY_DUPLICATED')).assertTrue();
      expect(isAuthKeyDuplicatedError(406, '  auth_key_duplicated  ')).assertTrue();
      expect(isAuthKeyDuplicatedError(0, 'AUTH_KEY_DUPLICATED')).assertTrue();
      expect(isAuthKeyDuplicatedError(406, 'Error: AUTH_KEY_DUPLICATED')).assertTrue();
      expect(isAuthKeyDuplicatedError(401, 'AUTH_KEY_UNREGISTERED')).assertFalse();
      expect(isAuthKeyDuplicatedError(400, 'PHONE_NUMBER_INVALID')).assertFalse();
      expect(isAuthKeyDuplicatedError(406, '')).assertFalse();
    });

    it('tdclient_emits_errors_to_onError_observers_and_clears_on_dispose', 0, async () => {
      const bridge = new AuthErrorFakeBridge();
      const client = new TdClient(bridge);
      client.start();
      const seen: TdError[] = [];
      const off = client.onError((err: TdError): void => { seen.push(err); });
      const pending = client.send({ '@type': 'getMe' });
      bridge.onRecv?.(JSON.stringify({
        '@type': 'error', '@extra': bridge.lastExtra, code: 406, message: 'AUTH_KEY_DUPLICATED'
      }));
      let rejectedCode: number = 0;
      try {
        await pending;
      } catch (e) {
        rejectedCode = (e as TdError).code;
      }
      expect(rejectedCode).assertEqual(406);
      expect(seen.length).assertEqual(1);
      expect(seen[0].message).assertEqual('AUTH_KEY_DUPLICATED');
      off();
      bridge.onRecv?.(JSON.stringify({ '@type': 'error', code: 406, message: 'AUTH_KEY_DUPLICATED' }));
      expect(seen.length).assertEqual(1);
      client.dispose();
    });

    it('classifies_common_telegram_auth_errors_and_passes_through_unknown', 0, () => {
      expect(classifyAuthError('PHONE_NUMBER_INVALID').kind).assertEqual('phone_invalid');
      expect(classifyAuthError('PHONE_NUMBER_BANNED').kind).assertEqual('phone_banned');
      expect(classifyAuthError('PHONE_NUMBER_FLOOD').kind).assertEqual('phone_flood');
      expect(classifyAuthError('PHONE_CODE_INVALID').kind).assertEqual('code_invalid');
      expect(classifyAuthError('PHONE_CODE_EXPIRED').kind).assertEqual('code_expired');
      expect(classifyAuthError('PASSWORD_HASH_INVALID').kind).assertEqual('password_invalid');
      expect(classifyAuthError('PASSWORD_RECOVERY_EXPIRED').kind).assertEqual('recovery_expired');
      expect(classifyAuthError('PASSWORD_RECOVERY_NA').kind).assertEqual('recovery_na');
      expect(classifyAuthError('CODE_INVALID').kind).assertEqual('recovery_invalid');
      expect(classifyAuthError('Connection failed').kind).assertEqual('connection');
      expect(classifyAuthError('Call to setAuthenticationPhoneNumber unexpected').kind).assertEqual('internal');

      const flood1 = classifyAuthError('FLOOD_WAIT_120');
      expect(flood1.kind).assertEqual('flood_wait');
      expect(flood1.waitSeconds).assertEqual(120);

      const flood2 = classifyAuthError('Too Many Requests: retry after 45');
      expect(flood2.kind).assertEqual('flood_wait');
      expect(flood2.waitSeconds).assertEqual(45);

      expect(classifyAuthError('CUSTOM_UNKNOWN_SERVER_REASON').kind).assertEqual('passthrough');
    });
  });
}
