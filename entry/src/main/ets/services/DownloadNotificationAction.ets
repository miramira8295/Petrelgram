import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { NOTIFICATION_ID_START, NOTIFICATION_ID_END } from '../util/downloadNotify';

export const MANUAL_DOWNLOAD_EVENT_SUFFIX: string = '.manualDownload.action';
const DOWNLOAD_ID_COUNT: number = NOTIFICATION_ID_END - NOTIFICATION_ID_START + 1;

export function downloadActionAgent(context: common.UIAbilityContext, noticeId: number, fileId: number,
  token: string, paused: boolean): Promise<WantAgent> {
  const bundle = context.abilityInfo.bundleName;
  const parameters: Record<string, Object> = {};
  parameters['fileId'] = fileId;
  parameters['token'] = token;
  parameters['action'] = paused ? 'resume' : 'pause';
  return wantAgent.getWantAgent({
    wants: [{ bundleName: bundle, action: bundle + MANUAL_DOWNLOAD_EVENT_SUFFIX, parameters: parameters }],
    actionType: wantAgent.OperationType.SEND_COMMON_EVENT, requestCode: noticeId + (paused ? DOWNLOAD_ID_COUNT : 0),
    actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
  });
}
