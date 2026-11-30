import { common, WantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { deviceInfo } from '@kit.BasicServicesKit';

export function supportsIndependentContinuousTasks(): boolean {
  return deviceInfo.sdkApiVersion >= 21;
}

// API 20 exposes one slot per ability. Keep the ownership check and the legacy
// context-wide operation together so a newly started task cannot take that slot in between.
let legacyQueue: Promise<void> = Promise.resolve();
function legacyOperation<T>(operation: () => Promise<T>): Promise<T> {
  const result = legacyQueue.then(operation);
  legacyQueue = result.then((): void => {}, (): void => {});
  return result;
}

function modeOf(name: string): backgroundTaskManager.BackgroundTaskMode {
  switch (name) {
    case 'dataTransfer': return backgroundTaskManager.BackgroundTaskMode.MODE_DATA_TRANSFER;
    case 'audioPlayback': return backgroundTaskManager.BackgroundTaskMode.MODE_AUDIO_PLAYBACK;
    case 'audioRecording': return backgroundTaskManager.BackgroundTaskMode.MODE_AUDIO_RECORDING;
    case 'location': return backgroundTaskManager.BackgroundTaskMode.MODE_LOCATION;
    case 'voip': return backgroundTaskManager.BackgroundTaskMode.MODE_VOIP;
    case 'taskKeeping': return backgroundTaskManager.BackgroundTaskMode.MODE_TASK_KEEPING;
    default: throw new Error('Unsupported continuous task mode: ' + name);
  }
}

function requestFor(modes: string[], agent: WantAgent, id: number): backgroundTaskManager.ContinuousTaskRequest {
  const request = new backgroundTaskManager.ContinuousTaskRequest();
  request.backgroundTaskModes = modes.map(modeOf);
  request.backgroundTaskSubmodes = modes.map((mode: string): backgroundTaskManager.BackgroundTaskSubmode =>
    mode === 'dataTransfer' ? backgroundTaskManager.BackgroundTaskSubmode.SUBMODE_LIVE_VIEW_NOTIFICATION :
      backgroundTaskManager.BackgroundTaskSubmode.SUBMODE_NORMAL_NOTIFICATION);
  request.wantAgent = agent;
  request.combinedTaskNotification = false;
  request.continuousTaskId = id;
  return request;
}

export function startContinuousTask(context: common.UIAbilityContext, modes: string[],
  agent: WantAgent): Promise<backgroundTaskManager.ContinuousTaskNotification> {
  if (supportsIndependentContinuousTasks()) {
    return backgroundTaskManager.startBackgroundRunning(context, requestFor(modes, agent, -1));
  }
  return legacyOperation(() => backgroundTaskManager.startBackgroundRunning(context, modes, agent));
}

// Some system builds omit continuousTaskId in the start response. Each of our
// independent requests has a separate notification, so it can identify its task.
export async function findContinuousTaskId(context: common.UIAbilityContext,
  task: backgroundTaskManager.ContinuousTaskNotification): Promise<number> {
  const id: number = task.continuousTaskId ?? -1;
  if (id < 0 && task.notificationId === -1) {
    throw new Error('No identifier for continuous task');
  }
  const tasks = await backgroundTaskManager.getAllContinuousTasks(context, true);
  const matched = tasks.filter((candidate: backgroundTaskManager.ContinuousTaskInfo): boolean =>
    id >= 0 ? candidate.continuousTaskId === id : candidate.notificationId === task.notificationId);
  if (matched.length > 1) { throw new Error('Ambiguous continuous task notification'); }
  return matched.length === 0 ? -1 : matched[0].continuousTaskId;
}

async function ownedId(context: common.UIAbilityContext,
  task: backgroundTaskManager.ContinuousTaskNotification): Promise<number> {
  const id: number = task.continuousTaskId ?? -1;
  return id >= 0 ? id : findContinuousTaskId(context, task);
}

export async function stopContinuousTask(context: common.UIAbilityContext,
  task: backgroundTaskManager.ContinuousTaskNotification): Promise<void> {
  if (!supportsIndependentContinuousTasks()) {
    return legacyOperation(async (): Promise<void> => {
      if (await findContinuousTaskId(context, task) >= 0) {
        await backgroundTaskManager.stopBackgroundRunning(context);
      }
    });
  }
  const id: number = await ownedId(context, task);
  if (id < 0) { return; }
  try {
    await backgroundTaskManager.stopBackgroundRunning(context, id);
  } catch (e) {
    // Cancellation can win the race with an explicit stop.
    if (await findContinuousTaskId(context, task) >= 0) { throw e as Error; }
  }
}

export async function updateContinuousTask(context: common.UIAbilityContext,
  task: backgroundTaskManager.ContinuousTaskNotification, modes: string[], agent: WantAgent):
  Promise<backgroundTaskManager.ContinuousTaskNotification | null> {
  if (!supportsIndependentContinuousTasks()) {
    return legacyOperation(async (): Promise<backgroundTaskManager.ContinuousTaskNotification | null> => {
      if (await findContinuousTaskId(context, task) < 0) { return null; }
      return backgroundTaskManager.updateBackgroundRunning(context, modes);
    });
  }
  const id: number = await ownedId(context, task);
  if (id < 0) { return null; }
  try {
    return await backgroundTaskManager.updateBackgroundRunning(context, requestFor(modes, agent, id));
  } catch (e) {
    if (await findContinuousTaskId(context, task) < 0) { return null; }
    throw e as Error;
  }
}
