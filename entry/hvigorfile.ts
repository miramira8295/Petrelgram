import { hvigor } from '@ohos/hvigor';
import { hapTasks, OhosHapContext, OhosPluginId } from '@ohos/hvigor-ohos-plugin';

// A phone rejects the entire HAP if it requests this permission without the
// signing profile's ACL. Enable it only for builds signed with that entitlement.
hvigor.afterNodeEvaluate(node => {
  if (hvigor.getParameter().getExtParam('petrelTaskKeepingAcl') === 'true') { return; }
  const context = node.getContext(OhosPluginId.OHOS_HAP_PLUGIN) as OhosHapContext;
  const manifest = context.getModuleJsonOpt();
  const permissions = manifest.module.requestPermissions;
  if (permissions) {
    manifest.module.requestPermissions = permissions.filter(
      permission => permission.name !== 'ohos.permission.KEEP_BACKGROUND_RUNNING_SYSTEM');
    context.setModuleJsonOpt(manifest);
  }
});

export default { system: hapTasks, plugins: [] };
