import { Want } from '@kit.AbilityKit';
import { FormExtensionAbility, formBindingData, formInfo, formProvider } from '@kit.FormKit';
import {
  ExternalWidgetSnapshot, buildExternalCardFormData
} from '../util/externalWidgetSnapshot';
import {
  readWidgetSnapshotFromDir, trackWidgetFormId, untrackWidgetFormId
} from '../services/ExternalWidgetSync';

// 小折叠外屏圆形卡片（Pocket / Nova Flip）与桌面 2×2 未读卡片提供方。
// FormExtensionAbility 生命周期要求 10 秒内快速返回，此处仅直读主进程落盘的轻量 JSON 快照。
export default class ExternalUnreadFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const params: Record<string, Object> | undefined =
      want.parameters !== undefined ? (want.parameters as Record<string, Object>) : undefined;
    const rawId: Object | undefined =
      params !== undefined ? params[formInfo.FormParam.IDENTITY_KEY] : undefined;
    const formId: string = typeof rawId === 'string' ? rawId : '';
    const filesDir: string = this.context.filesDir;
    if (formId !== '') {
      trackWidgetFormId(filesDir, formId);
    }
    const snapshot: ExternalWidgetSnapshot = readWidgetSnapshotFromDir(filesDir);
    return formBindingData.createFormBindingData(buildExternalCardFormData(snapshot));
  }

  onUpdateForm(formId: string): void {
    const snapshot: ExternalWidgetSnapshot = readWidgetSnapshotFromDir(this.context.filesDir);
    const binding: formBindingData.FormBindingData =
      formBindingData.createFormBindingData(buildExternalCardFormData(snapshot));
    formProvider.updateForm(formId, binding).catch((): void => {});
  }

  onRemoveForm(formId: string): void {
    untrackWidgetFormId(this.context.filesDir, formId);
  }

  onAcquireFormState(_want: Want): formInfo.FormState {
    return formInfo.FormState.READY;
  }
}
