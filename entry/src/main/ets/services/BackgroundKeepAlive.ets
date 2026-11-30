import { abilityAccessCtrl, common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { geoLocationManager } from '@kit.LocationKit';
import {
  KEY_BACKGROUND_KEEP_ALIVE_MODE, KEEP_ALIVE_LOCATION,
  KEEP_ALIVE_OFF, KEEP_ALIVE_TASK_KEEPING, normalizeKeepAliveMode, saveBackgroundKeepAliveMode
} from '../store/AppSettings';
import { logE } from '../util/log';
import { findContinuousTaskId, startContinuousTask, stopContinuousTask,
  supportsIndependentContinuousTasks } from './ContinuousTask';

export interface KeepAliveResult {
  code: number;
  reason: string;
}

export const KEEP_ALIVE_REASON_UNSUPPORTED: string = 'unsupported';
export const KEEP_ALIVE_REASON_PERMISSION: string = 'permission';
export const KEEP_ALIVE_REASON_LOCATION_OFF: string = 'locationOff';
const SUCCESS: KeepAliveResult = { code: 0, reason: '' };

interface KeepAliveOwner {
  context: common.UIAbilityContext;
  ready: Promise<void>;
  revision: number;
}

interface ActiveKeepAliveTask {
  owner: KeepAliveOwner;
  mode: string;
  task: backgroundTaskManager.ContinuousTaskNotification;
  location: ((location: geoLocationManager.Location) => void) | null;
}

class BackgroundKeepAlive {
  private owner: KeepAliveOwner | null = null;
  private active: ActiveKeepAliveTask | null = null;
  private pending: Promise<void> = Promise.resolve();
  private listening: boolean = false;

  // Each Ability owns its teardown callback. Even if onDestroy arrives late it
  // cannot stop the replacement Ability's task or change the saved choice.
  attach(context: common.UIAbilityContext, settingsReady: Promise<void>): () => void {
    const owner: KeepAliveOwner = { context, ready: settingsReady, revision: 0 };
    this.owner = owner;
    if (supportsIndependentContinuousTasks() && !this.listening) {
      try {
        backgroundTaskManager.on('continuousTaskCancel', this.onCancel);
        this.listening = true;
      } catch (e) { logE(`[BackgroundKeepAlive] subscribe cancellation: ${e.message}`); }
    }
    this.enqueue<void>(async (): Promise<void> => {
      if (this.active !== null && this.active.owner !== owner) { await this.releaseTask(); }
    });
    settingsReady.then((): void => {
      if (this.owner !== owner || owner.revision !== 0) { return; }
      const mode = normalizeKeepAliveMode(AppStorage.get<string>(KEY_BACKGROUND_KEEP_ALIVE_MODE) ?? '');
      if (mode !== KEEP_ALIVE_OFF) {
        this.enqueue<KeepAliveResult>((): Promise<KeepAliveResult> => this.apply(owner, 0, mode));
      }
    }).catch((e: Error): void => { logE(`[BackgroundKeepAlive] load preference: ${e.message}`); });
    return (): void => {
      if (this.owner !== owner) { return; }
      this.owner = null;
      if (this.listening) {
        try { backgroundTaskManager.off('continuousTaskCancel', this.onCancel); }
        catch (e) { logE(`[BackgroundKeepAlive] unsubscribe cancellation: ${e.message}`); }
        this.listening = false;
      }
      this.enqueue<void>(async (): Promise<void> => {
        if (this.active?.owner === owner) { await this.releaseTask(); }
      });
    };
  }

  canUseTaskKeeping(): boolean {
    const owner = this.owner;
    if (owner === null || !supportsIndependentContinuousTasks()) { return false; }
    if (deviceInfo.deviceType === deviceInfo.DeviceTypes.TYPE_2IN1) { return true; }
    try {
      return abilityAccessCtrl.createAtManager().checkAccessTokenSync(owner.context.applicationInfo.accessTokenId,
        'ohos.permission.KEEP_BACKGROUND_RUNNING_SYSTEM') === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (e) {
      // Let the task manager decide if the token cannot be inspected.
      logE(`[BackgroundKeepAlive] read task permission: ${e.message}`);
      return true;
    }
  }

  setMode(mode: string): Promise<KeepAliveResult> {
    const owner = this.owner;
    if (owner === null) { return Promise.resolve<KeepAliveResult>({ code: -1, reason: 'inactive' }); }
    const revision = ++owner.revision;
    const target = normalizeKeepAliveMode(mode);
    // An explicit Off survives termination while the platform is cancelling.
    if (target === KEEP_ALIVE_OFF) { saveBackgroundKeepAliveMode(KEEP_ALIVE_OFF); }
    return owner.ready.then((): Promise<KeepAliveResult> =>
      this.enqueue<KeepAliveResult>((): Promise<KeepAliveResult> => this.apply(owner, revision, target)));
  }

  private async apply(owner: KeepAliveOwner, revision: number, mode: string): Promise<KeepAliveResult> {
    if (this.owner !== owner || owner.revision !== revision) { return SUCCESS; }
    let location: ((location: geoLocationManager.Location) => void) | null = null;
    try {
      if (this.active?.owner === owner && this.active.mode === mode) {
        saveBackgroundKeepAliveMode(mode);
        return SUCCESS;
      }
      if ((mode !== KEEP_ALIVE_OFF && !supportsIndependentContinuousTasks()) ||
        (mode === KEEP_ALIVE_TASK_KEEPING && !this.canUseTaskKeeping())) {
        saveBackgroundKeepAliveMode(this.active?.mode ?? KEEP_ALIVE_OFF);
        return { code: 9800005, reason: KEEP_ALIVE_REASON_UNSUPPORTED };
      }
      if (mode === KEEP_ALIVE_LOCATION && !geoLocationManager.isLocationEnabled()) {
        saveBackgroundKeepAliveMode(this.active?.mode ?? KEEP_ALIVE_OFF);
        return { code: 3301100, reason: KEEP_ALIVE_REASON_LOCATION_OFF };
      }
      await this.releaseTask();
      if (this.owner !== owner || owner.revision !== revision) { return SUCCESS; }
      if (mode !== KEEP_ALIVE_OFF) {
        const agent = await this.buildAgent(owner.context);
        if (this.owner !== owner || owner.revision !== revision) { return SUCCESS; }
        if (mode === KEEP_ALIVE_LOCATION) { location = this.subscribeLocation(); }
        const task = await startContinuousTask(owner.context, [mode], agent);
        this.active = { owner, mode, task, location };
      }
      if (this.owner === owner && owner.revision === revision) { saveBackgroundKeepAliveMode(mode); }
      return SUCCESS;
    } catch (e) {
      this.unsubscribeLocation(location);
      // A failed stop leaves the existing task available for another attempt.
      if (this.owner === owner && owner.revision === revision) {
        saveBackgroundKeepAliveMode(this.active?.mode ?? KEEP_ALIVE_OFF);
      }
      const error = e as BusinessError;
      logE(`[BackgroundKeepAlive] select ${mode}: ${error.code} ${error.message}`);
      if (mode === KEEP_ALIVE_TASK_KEEPING && (error.code === 201 || error.code === 9800005)) {
        return { code: error.code, reason: KEEP_ALIVE_REASON_UNSUPPORTED };
      }
      if (mode === KEEP_ALIVE_LOCATION && error.code === 201) {
        return { code: error.code, reason: KEEP_ALIVE_REASON_PERMISSION };
      }
      if (mode === KEEP_ALIVE_LOCATION && error.code === 3301100) {
        return { code: error.code, reason: KEEP_ALIVE_REASON_LOCATION_OFF };
      }
      return { code: error.code ?? -1, reason: 'failed' };
    }
  }

  private async releaseTask(): Promise<void> {
    const active = this.active;
    if (active === null) { return; }
    try {
      await stopContinuousTask(active.owner.context, active.task);
      this.active = null;
    } finally {
      if (this.active === null || this.owner !== active.owner) {
        this.unsubscribeLocation(active.location);
        active.location = null;
      }
    }
  }

  private onCancel = (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
    const owner = this.owner;
    this.enqueue<void>(async (): Promise<void> => {
      const active = this.active;
      if (owner === null || this.owner !== owner || active === null || active.owner !== owner) { return; }
      const id = active.task.continuousTaskId;
      if (id === undefined || id < 0) {
        if (await findContinuousTaskId(owner.context, active.task) >= 0) { return; }
      } else if (id !== info.id) { return; }
      this.unsubscribeLocation(active.location);
      this.active = null;
      if (this.owner === owner) { saveBackgroundKeepAliveMode(KEEP_ALIVE_OFF); }
    });
  };

  private enqueue<T>(action: () => Promise<T>): Promise<T> {
    const result = this.pending.then(action);
    this.pending = result.then((): void => {}, (e: Error): void => {
      logE(`[BackgroundKeepAlive] ${e.message}`);
    });
    return result;
  }

  private subscribeLocation(): (location: geoLocationManager.Location) => void {
    const request: geoLocationManager.LocationRequest = {
      priority: geoLocationManager.LocationRequestPriority.LOW_POWER,
      scenario: geoLocationManager.LocationRequestScenario.NO_POWER,
      timeInterval: 60
    };
    const callback = (_location: geoLocationManager.Location): void => {};
    geoLocationManager.on('locationChange', request, callback);
    return callback;
  }

  private unsubscribeLocation(callback: ((location: geoLocationManager.Location) => void) | null): void {
    if (callback === null) { return; }
    try { geoLocationManager.off('locationChange', callback); }
    catch (e) { logE(`[BackgroundKeepAlive] unsubscribe location: ${e.message}`); }
  }

  private buildAgent(context: common.UIAbilityContext): Promise<WantAgent> {
    const info: wantAgent.WantAgentInfo = {
      wants: [{ bundleName: context.abilityInfo.bundleName, abilityName: context.abilityInfo.name }],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 7301,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    };
    return wantAgent.getWantAgent(info);
  }
}

export const backgroundKeepAlive: BackgroundKeepAlive = new BackgroundKeepAlive();
