import * as fs from 'fs';
import * as path from 'path';
import { hvigor } from '@ohos/hvigor';
import { hapTasks, OhosHapContext, OhosPluginId } from '@ohos/hvigor-ohos-plugin';

function extractCredString(source: string, name: string): string {
  const lineRe = new RegExp(`^\\s*(?:export\\s+)?const\\s+${name}\\b[^=]*=\\s*(['"])((?:\\\\.|(?!\\1).)*)\\1`);
  for (const line of source.split(/\r?\n/)) {
    if (/^\s*\/\//.test(line)) {
      continue;
    }
    const match = lineRe.exec(line);
    if (match) {
      return match[2].trim();
    }
  }
  return '';
}

function checkPushRelayCredentials(modulePath: string, strict: boolean): void {
  const credsPath = path.join(modulePath, 'src/main/ets/tdkit/ApiCredentials.ets');
  if (!fs.existsSync(credsPath)) {
    const msg =
      `[Petrelgram] Missing ${credsPath}; MeoW push, HMS relay, and crash reporting will be disabled.`;
    if (strict) {
      throw new Error(
        `${msg} Copy ApiCredentials.template.ets to ApiCredentials.ets and fill in pushRelayBase/pushRelayToken.`
      );
    }
    console.warn(`WARNING: ${msg}`);
    return;
  }

  const source = fs.readFileSync(credsPath, 'utf8');
  const relayBase = extractCredString(source, 'pushRelayBase');
  const relayToken = extractCredString(source, 'pushRelayToken');
  if (relayBase === '' || relayToken === '') {
    const missing = [
      relayBase === '' ? 'pushRelayBase' : '',
      relayToken === '' ? 'pushRelayToken' : '',
    ].filter(Boolean).join(', ');
    const msg =
      `[Petrelgram] ${missing} empty in ApiCredentials.ets; MeoW push, HMS relay, and crash reporting will be disabled in this release build. ` +
      'Run `node scripts/verify-release-package.mjs` or pass `-p petrelRequirePushRelay=true` before publishing.';
    if (strict) {
      throw new Error(msg);
    }
    console.warn(`WARNING: ${msg}`);
  }
}

// A phone rejects the entire HAP if it requests this permission without the
// signing profile's ACL. Enable it only for builds signed with that entitlement.
hvigor.afterNodeEvaluate(node => {
  if (hvigor.getParameter().getExtParam('petrelTaskKeepingAcl') !== 'true') {
    const context = node.getContext(OhosPluginId.OHOS_HAP_PLUGIN) as OhosHapContext;
    const manifest = context.getModuleJsonOpt();
    const permissions = manifest.module.requestPermissions;
    if (permissions) {
      manifest.module.requestPermissions = permissions.filter(
        permission => permission.name !== 'ohos.permission.KEEP_BACKGROUND_RUNNING_SYSTEM');
      context.setModuleJsonOpt(manifest);
    }
  }

  const buildMode = hvigor.getParameter().getExtParam('buildMode');
  const requirePushRelay = hvigor.getParameter().getExtParam('petrelRequirePushRelay') === 'true';
  if (buildMode === 'release' || requirePushRelay) {
    checkPushRelayCredentials(node.getNodePath(), requirePushRelay);
  }
});

export default { system: hapTasks, plugins: [] };
