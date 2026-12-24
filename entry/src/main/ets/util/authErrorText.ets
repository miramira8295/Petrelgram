import { plural, str } from './strings';
import { classifyAuthError, ClassifiedAuthError } from './authError';

// 登录页要显示的错误文案。归类在 authError（纯函数、可单测），文案映射在这里
// （要碰资源管理器，进不了宿主单测），分成两个模块保持边界清晰。
//
// 常见 Telegram 授权错误映射为友好多语言提示；未命中的服务端错误原样透传，
// 避免吞掉用户可据此行动的真实原因。
export function authErrorText(raw: string): string {
  const classified: ClassifiedAuthError = classifyAuthError(raw);
  switch (classified.kind) {
    case 'internal':
      return str('lg_auth_retry_later');
    case 'phone_invalid':
      return str('lg_err_phone_invalid');
    case 'phone_banned':
      return str('lg_err_phone_banned');
    case 'phone_flood':
      return str('lg_err_phone_flood');
    case 'code_invalid':
      return str('lg_err_code_invalid');
    case 'code_expired':
      return str('lg_err_code_expired');
    case 'password_invalid':
      return str('lg_err_password_invalid');
    case 'recovery_invalid':
      return str('lg_err_recovery_invalid');
    case 'recovery_expired':
      return str('lg_err_recovery_expired');
    case 'recovery_na':
      return str('lg_err_recovery_na');
    case 'flood_wait':
      return classified.waitSeconds > 0
        ? plural('lg_err_flood_wait_in', classified.waitSeconds, classified.waitSeconds)
        : str('lg_err_flood_wait');
    case 'connection':
      return str('lg_err_connection_failed');
    default:
      return raw;
  }
}
