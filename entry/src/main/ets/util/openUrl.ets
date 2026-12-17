import { common, OpenLinkOptions, Want } from '@kit.AbilityKit';
import { logE, logW } from './log';

export function normalizeExternalUrl(url: string): string {
  const target = url.trim();
  if (target === '' || /^[A-Za-z][A-Za-z0-9+.-]*:/.test(target)) {
    return target;
  }
  return `https://${target}`;
}

export function isHttpOrHttpsUrl(url: string): boolean {
  const lower: string = url.trim().toLowerCase();
  return lower.startsWith('https://') || lower.startsWith('http://');
}

export function isHttpsUrl(url: string): boolean {
  return url.trim().toLowerCase().startsWith('https://');
}

// Authority-style links (https://, http://, custom scheme://...) go through UIAbilityContext.openLink
// so HarmonyOS checks App Linking first and falls back to Deep Linking / browsers; non-authority
// system URIs (tel:, mailto:, geo:, sms:) lack // and must continue directly via startAbility.
export function shouldUseOpenLinkFirst(target: string): boolean {
  return /^[A-Za-z][A-Za-z0-9+.-]*:\/\//.test(target.trim());
}

export function buildExternalWant(target: string): Want {
  if (isHttpOrHttpsUrl(target)) {
    return {
      action: 'ohos.want.action.viewData',
      entities: ['entity.system.browsable'],
      uri: target
    };
  }
  return {
    action: 'ohos.want.action.viewData',
    uri: target
  };
}

// Try strictly verified App Linking for HTTPS URLs without popping failure dialogs when no app matches.
export function tryOpenAppLinking(
  context: common.UIAbilityContext,
  url: string
): Promise<boolean> {
  const target: string = normalizeExternalUrl(url);
  if (target === '' || context === undefined || !isHttpsUrl(target)) {
    return Promise.resolve(false);
  }
  const options: OpenLinkOptions = { appLinkingOnly: true };
  try {
    return context.openLink(target, options).then((): boolean => true).catch((_e: Object): boolean => false);
  } catch (_e) {
    return Promise.resolve(false);
  }
}

// Open a tapped link (web URL / custom scheme / mailto / tel / geo) in an external app or browser.
export function openUrl(
  context: common.UIAbilityContext,
  url: string,
  onFailed: () => void = (): void => {},
  onOpened: () => void = (): void => {}
): void {
  if (url.trim() === '' || context === undefined) {
    return;
  }
  // Bare web addresses (www.example.com / example.com, no scheme) can't be
  // opened by viewData as-is — prepend https:// so the system recognizes them.
  // Any standards-compliant URI scheme (mailto:, tel:, geo:, tg:, …) is
  // already complete and must be left untouched.
  const target = normalizeExternalUrl(url);
  const startWithWant = (): void => {
    context.startAbility(buildExternalWant(target)).then((): void => {
      onOpened();
    }).catch((e: Object) => {
      logE(`openUrl failed for ${target}: ${JSON.stringify(e)}`);
      onFailed();
    });
  };
  if (shouldUseOpenLinkFirst(target)) {
    const options: OpenLinkOptions = { appLinkingOnly: false };
    try {
      context.openLink(target, options).then((): void => {
        onOpened();
      }).catch((e: Object) => {
        logW(`openUrl.openLink failed for ${target}, fallback to startAbility: ${JSON.stringify(e)}`);
        startWithWant();
      });
    } catch (e) {
      logW(`openUrl.openLink threw for ${target}, fallback to startAbility: ${JSON.stringify(e)}`);
      startWithWant();
    }
    return;
  }
  startWithWant();
}
