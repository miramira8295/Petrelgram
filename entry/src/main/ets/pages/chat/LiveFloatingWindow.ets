import { pushUrl } from '../../util/uiContext';
import { abilityAccessCtrl, common } from '@kit.AbilityKit';
import { PiPWindow } from '@kit.ArkUI';
import { systemPipManager, SystemPipOwnerConfig } from '../../services/SystemPipManager';
import { GroupCallParticipantsStore } from '../../store/GroupCallParticipantsStore';
import { LiveStreamStore } from '../../store/LiveStreamStore';
import { liveStreamBackgroundTask } from '../../services/LiveStreamBackgroundTask';
import { TgcallsGroupSession } from '../../services/TgcallsGroupSession';
import {
  GroupCallParticipantInfo, GroupCallStreamInfo, GroupCallVideoSource, LiveStreamState
} from '../../tdkit/GroupCallTypes';
import { GroupCallMessageEntry } from '../../store/GroupCallMessageStore';
import { MessageEntry } from '../../store/MessageEntry';
import { LiveInteractionEntry } from '../../util/liveInteractionPresentation';
import {
  getGroupCall, leaveGroupCall, setGroupCallParticipantIsSpeaking,
  toggleGroupCallParticipantIsMuted
} from '../../tdkit/GroupCallApi';
import { getTdClient } from '../../tdkit/Globals';
import { TdError, TdObject } from '../../tdkit/TdTypes';
import { groupCallGone } from '../../util/liveCallState';
import { setLiveStreamKeepScreenOn } from './LiveViewerUi';
import { decideHeadlessLivePipStopAction } from '../../util/systemPipPolicy';
import { str } from '../../util/strings';
import { logE } from '../../util/log';

const HEALTH_INTERVAL_MS: number = 5000;
const RECONNECT_GRACE_MS: number = 5000;

export interface FloatingLiveDescriptor {
  groupCallId: number;
  chatId: number;
  isRtmp: boolean;
  title: string;
  participantCount: number;
  primarySource: GroupCallVideoSource | null;
}

export interface FloatingLiveUiSnapshot {
  channelAvatarPath?: string;
  channelMemberCount?: number;
  channelCanSendMessages?: boolean;
  channelMessages?: MessageEntry[];
  groupCallMessages?: GroupCallMessageEntry[];
  participants?: GroupCallParticipantInfo[];
  interactionMessages?: LiveInteractionEntry[];
}

// In-memory ownership packet. It never crosses a process boundary and contains
// the same live session object, so minimizing/restoring does not join again.
export interface FloatingLiveSessionHandoff {
  descriptor: FloatingLiveDescriptor;
  session: TgcallsGroupSession;
  liveState: LiveStreamState;
  isMuted: boolean;
  mediaConnected: boolean;
  hasJoinedOnce: boolean;
  visualReady: boolean;
  videoAspectRatio: number;
  localVideoMode: number;
  localVideoActive: boolean;
  desiredLocalVideoMode: number;
  screenShareActive: boolean;
  screenShareDesired: boolean;
  uiSnapshot?: FloatingLiveUiSnapshot;
}

interface PipSurfaceBinding {
  surfaceId: string;
  width: number;
  height: number;
}

function cloneSource(source: GroupCallVideoSource | null): GroupCallVideoSource | null {
  if (source === null) { return null; }
  return {
    endpointId: source.endpointId,
    participantKey: source.participantKey,
    name: source.name,
    audioSourceId: source.audioSourceId,
    sourceGroups: source.sourceGroups,
    isPaused: source.isPaused,
    isScreenSharing: source.isScreenSharing,
    isSpeaking: source.isSpeaking,
    isMuted: source.isMuted
  };
}

function copyLiveState(state: LiveStreamState): LiveStreamState {
  return {
    title: state.title,
    isActive: state.isActive,
    isRtmpStream: state.isRtmpStream,
    isJoined: state.isJoined,
    needRejoin: state.needRejoin,
    canSendMessages: state.canSendMessages,
    areMessagesAllowed: state.areMessagesAllowed,
    participantCount: state.participantCount,
    streams: state.streams,
    error: state.error,
    canBeManaged: state.canBeManaged ?? false,
    isOwned: state.isOwned ?? false,
    canToggleAreMessagesAllowed: state.canToggleAreMessagesAllowed ?? false,
    muteNewParticipants: state.muteNewParticipants ?? false,
    canToggleMuteNewParticipants: state.canToggleMuteNewParticipants ?? false,
    scheduledStartDate: state.scheduledStartDate ?? 0,
    enabledStartNotification: state.enabledStartNotification ?? false,
    recordDuration: state.recordDuration ?? 0,
    isVideoRecorded: state.isVideoRecorded ?? false,
    canDeleteMessages: state.canDeleteMessages ?? false
  };
}

function uniqueVideoChannelIds(streams: GroupCallStreamInfo[]): number[] {
  const seen: Set<number> = new Set();
  const result: number[] = [];
  for (const stream of streams) {
    if (stream.channelId !== 0 && !seen.has(stream.channelId)) {
      seen.add(stream.channelId);
      result.push(stream.channelId);
    }
  }
  return result;
}

export class LiveFloatingWindowController {
  private descriptor: FloatingLiveDescriptor | null = null;
  private active: boolean = false;
  private title: string = '';
  private participantCount: number = 0;
  private status: string = str('lfw_switching');
  private hasVideo: boolean = false;
  private recovering: boolean = false;
  private visualReady: boolean = false;
  private ended: boolean = false;
  private isMuted: boolean = true;
  private selfParticipantId: TdObject | null = null;
  private selfCanUnmute: boolean = true;
  private abilityContext: common.UIAbilityContext | null = null;
  private session: TgcallsGroupSession | null = null;
  private liveStore: LiveStreamStore | null = null;
  private participantStore: GroupCallParticipantsStore | null = null;
  private offLive: (() => void) | null = null;
  private offParticipants: (() => void) | null = null;
  private primarySource: GroupCallVideoSource | null = null;
  private requestedEndpoint: string = '';
  private pipSurfaceBinding: PipSurfaceBinding | null = null;
  private boundPipSurfaceKey: string = '';
  private generation: number = 0;
  private hasJoinedOnce: boolean = false;
  private reconnectTimer: number = -1;
  private healthTimer: number = -1;
  private refreshInFlight: boolean = false;
  private seamlessLiveState: LiveStreamState | null = null;
  private seamlessMediaConnected: boolean = false;
  private seamlessLocalVideoMode: number = 0;
  private seamlessLocalVideoActive: boolean = false;
  private seamlessDesiredLocalVideoMode: number = 0;
  private seamlessScreenShareActive: boolean = false;
  private seamlessScreenShareDesired: boolean = false;
  private seamlessVideoAspectRatio: number = 0;
  private seamlessUiSnapshot: FloatingLiveUiSnapshot | undefined = undefined;
  private pipActive: boolean = false;
  private startingPip: boolean = false;
  private restoringToFullPage: boolean = false;
  private takingSession: boolean = false;
  private closing: boolean = false;

  isVisible(): boolean {
    return this.descriptor !== null && this.active;
  }

  isShowing(groupCallId: number, isRtmp: boolean): boolean {
    return this.isVisible() && this.descriptor?.groupCallId === groupCallId &&
      this.descriptor?.isRtmp === isRtmp;
  }

  async startSystemPipSeamless(
    abilityContext: common.UIAbilityContext,
    handoff: FloatingLiveSessionHandoff
  ): Promise<boolean> {
    if (!systemPipManager.isSupported() || this.isVisible() || handoff.descriptor.groupCallId <= 0) {
      return false;
    }
    const descriptor = handoff.descriptor;
    this.abilityContext = abilityContext;
    this.descriptor = {
      groupCallId: descriptor.groupCallId,
      chatId: descriptor.chatId,
      isRtmp: descriptor.isRtmp,
      title: descriptor.title,
      participantCount: descriptor.participantCount,
      primarySource: cloneSource(descriptor.primarySource)
    };
    this.primarySource = cloneSource(descriptor.primarySource);
    this.requestedEndpoint = descriptor.isRtmp
      ? (uniqueVideoChannelIds(handoff.liveState.streams).length > 0 ? 'unified' : '')
      : (descriptor.primarySource?.endpointId ?? '');
    this.seamlessLiveState = copyLiveState(handoff.liveState);
    this.seamlessMediaConnected = handoff.mediaConnected;
    this.seamlessLocalVideoMode = handoff.localVideoMode;
    this.seamlessLocalVideoActive = handoff.localVideoActive;
    this.seamlessDesiredLocalVideoMode = handoff.desiredLocalVideoMode;
    this.seamlessScreenShareActive = handoff.screenShareActive;
    this.seamlessScreenShareDesired = handoff.screenShareDesired;
    this.seamlessVideoAspectRatio = handoff.videoAspectRatio;
    this.seamlessUiSnapshot = handoff.uiSnapshot;
    this.hasJoinedOnce = handoff.hasJoinedOnce;
    this.title = descriptor.title !== '' ? descriptor.title : str('lfw_live');
    this.participantCount = descriptor.participantCount;
    this.status = handoff.visualReady
      ? (this.requestedEndpoint !== '' ? str('lfw_playing') : str('lfw_audio_playing'))
      : str('lfw_switching');
    this.hasVideo = this.requestedEndpoint !== '';
    this.recovering = !handoff.mediaConnected;
    this.visualReady = handoff.visualReady;
    this.ended = !handoff.liveState.isActive;
    this.isMuted = handoff.isMuted;

    this.session = handoff.session;
    this.active = true;
    this.startingPip = true;
    this.restoringToFullPage = false;
    this.takingSession = false;
    this.closing = false;
    this.pipActive = false;
    this.pipSurfaceBinding = null;
    this.boundPipSurfaceKey = '';

    const config = this.buildSystemPipConfig();
    const started = config !== null
      ? await systemPipManager.startManual('live_floating', config)
      : false;
    this.startingPip = false;

    if (!started) {
      this.closing = true;
      await systemPipManager.unregisterAsync('live_floating');
      this.session = null;
      this.requestedEndpoint = '';
      this.hasJoinedOnce = false;
      this.seamlessLiveState = null;
      this.resetFields();
      return false;
    }

    if (!this.active || this.session !== handoff.session) {
      return false;
    }
    this.startSeamlessRuntime();
    setLiveStreamKeepScreenOn(abilityContext, true);
    liveStreamBackgroundTask.start(abilityContext, !handoff.isMuted, true, this.title);
    this.bindPipSurface();
    this.syncSystemPip();
    return true;
  }

  resumeMedia(): void {
    if (!this.isVisible()) { return; }
    this.session?.resumeMedia();
    if (this.primarySource !== null && !this.descriptor?.isRtmp) {
      this.session?.setVideoChannel(
        this.primarySource.endpointId,
        this.primarySource.audioSourceId,
        this.primarySource.sourceGroups
      );
    }
    this.bindPipSurface();
    this.refreshGroupCall();
  }

  async closeForAccountSwitch(): Promise<void> {
    this.closing = true;
    await systemPipManager.unregisterAsync('live_floating');
    const groupCallId = this.descriptor?.groupCallId ?? 0;
    const abilityContext = this.abilityContext;
    if (abilityContext !== null) {
      setLiveStreamKeepScreenOn(abilityContext, false);
    }
    this.stopRuntime();
    this.resetFields();
    liveStreamBackgroundTask.stop();
    if (groupCallId <= 0) { return; }
    try {
      await leaveGroupCall(getTdClient(), groupCallId);
    } catch (caught) {
      const error = caught as Error;
      logE(`LiveFloating.accountSwitch leave failed: ${error.message}`);
    }
  }

  async prepareForOpeningFullPage(): Promise<void> {
    if (this.descriptor === null) { return; }
    this.closing = true;
    await systemPipManager.unregisterAsync('live_floating');
    const groupCallId = this.descriptor?.groupCallId ?? 0;
    const abilityContext = this.abilityContext;
    if (abilityContext !== null) {
      setLiveStreamKeepScreenOn(abilityContext, false);
    }
    this.stopRuntime();
    this.resetFields();
    liveStreamBackgroundTask.stop();
    if (groupCallId <= 0) { return; }
    try {
      await leaveGroupCall(getTdClient(), groupCallId);
    } catch (caught) {
      const error = caught as Error;
      logE(`LiveFloating.prepareForOpening leave failed: ${error.message}`);
    }
  }

  async restoreFullPage(skipUnregisterAwait: boolean = false): Promise<void> {
    const descriptor = this.descriptor;
    if (descriptor === null || this.restoringToFullPage || this.takingSession || this.closing) { return; }
    this.restoringToFullPage = true;
    const title = this.title;
    const participantCount = this.participantCount;
    if (!skipUnregisterAwait) {
      await systemPipManager.unregisterAsync('live_floating');
    }
    const params: Record<string, Object> = {
      'groupCallId': descriptor.groupCallId,
      'chatId': descriptor.chatId,
      'initialTitle': title,
      'initialParticipantCount': participantCount
    };
    try {
      await pushUrl({
        url: descriptor.isRtmp
          ? 'pages/chat/RtmpLiveStreamViewerPage' : 'pages/chat/LiveStreamViewerPage',
        params
      });
    } catch (caught) {
      logE(`LiveFloating.restore failed: ${caught}`);
      if (this.descriptor?.groupCallId === descriptor.groupCallId) {
        this.restoringToFullPage = false;
        this.dismissAndLeave();
      }
    }
  }

  takeSeamlessSession(
    groupCallId: number, isRtmp: boolean
  ): FloatingLiveSessionHandoff | null {
    const descriptor = this.descriptor;
    const session = this.session;
    const liveState = this.seamlessLiveState;
    if (descriptor === null || session === null || liveState === null ||
      descriptor.groupCallId !== groupCallId || descriptor.isRtmp !== isRtmp) {
      return null;
    }
    this.takingSession = true;
    const packet: FloatingLiveSessionHandoff = {
      descriptor: {
        groupCallId: descriptor.groupCallId,
        chatId: descriptor.chatId,
        isRtmp: descriptor.isRtmp,
        title: this.title,
        participantCount: this.participantCount,
        primarySource: cloneSource(this.primarySource)
      },
      session,
      liveState: copyLiveState(liveState),
      isMuted: this.isMuted,
      mediaConnected: this.seamlessMediaConnected,
      hasJoinedOnce: this.hasJoinedOnce,
      visualReady: this.visualReady,
      videoAspectRatio: this.seamlessVideoAspectRatio,
      localVideoMode: this.seamlessLocalVideoMode,
      localVideoActive: this.seamlessLocalVideoActive,
      desiredLocalVideoMode: this.seamlessDesiredLocalVideoMode,
      screenShareActive: this.seamlessScreenShareActive,
      screenShareDesired: this.seamlessScreenShareDesired,
      uiSnapshot: this.seamlessUiSnapshot
    };
    if (this.requestedEndpoint !== '' && this.pipSurfaceBinding !== null) {
      session.setVideoSurface(this.requestedEndpoint, '0');
    }
    if (!descriptor.isRtmp && this.seamlessLocalVideoActive) {
      session.setLocalVideoSurface('0');
    }
    session.setListeners();
    systemPipManager.unregister('live_floating');
    this.session = null;
    this.stopRuntime();
    this.resetFields();
    return packet;
  }

  private resetFields(): void {
    this.descriptor = null;
    this.abilityContext = null;
    this.primarySource = null;
    this.pipSurfaceBinding = null;
    this.boundPipSurfaceKey = '';
    this.pipActive = false;
    this.active = false;
    this.ended = false;
    this.startingPip = false;
    this.restoringToFullPage = false;
    this.takingSession = false;
    this.closing = false;
    this.selfParticipantId = null;
    this.selfCanUnmute = true;
  }

  private dismissAndLeave(): void {
    if (this.closing || (!this.active && this.descriptor === null && this.session === null)) {
      return;
    }
    this.closing = true;
    const groupCallId = this.descriptor?.groupCallId ?? 0;
    const abilityContext = this.abilityContext;
    systemPipManager.unregister('live_floating');
    if (abilityContext !== null) {
      setLiveStreamKeepScreenOn(abilityContext, false);
    }
    this.stopRuntime();
    this.resetFields();
    liveStreamBackgroundTask.stop();
    if (groupCallId > 0) {
      leaveGroupCall(getTdClient(), groupCallId).catch((caught: Error): void => {
        logE(`LiveFloating.dismiss leave failed: ${caught.message}`);
      });
    }
  }

  private startSeamlessRuntime(): void {
    const descriptor = this.descriptor;
    const session = this.session;
    if (descriptor === null || session === null || descriptor.groupCallId <= 0) { return; }
    const sequence = ++this.generation;
    const client = getTdClient();
    this.liveStore = new LiveStreamStore(client, descriptor.groupCallId);
    this.offLive = this.liveStore.subscribe(
      (state: LiveStreamState): void => this.onLiveState(state)
    );
    if (!descriptor.isRtmp) {
      this.participantStore = new GroupCallParticipantsStore(client, descriptor.groupCallId);
      this.offParticipants = this.participantStore.subscribe(
        (participants: GroupCallParticipantInfo[]): void => this.onParticipants(participants)
      );
    }
    session.setListeners(
      (connected: boolean): void => this.onNetworkState(session, sequence, connected),
      (audioSourceId: number, speaking: boolean): void => {
        if (this.isCurrent(session, sequence)) {
          this.onFloatingAudioActivity(session, audioSourceId, speaking);
        }
      },
      (streams: GroupCallStreamInfo[], unified: boolean): void => {
        if (this.isCurrent(session, sequence) && descriptor.isRtmp && unified) {
          this.configureRtmpStreams(streams);
        }
      },
      (received: boolean): void => {
        if (!this.isCurrent(session, sequence) || !descriptor.isRtmp) { return; }
        if (received && this.hasVideo) { this.visualReady = true; }
        this.setPlaybackState(
          received ? (this.hasVideo ? str('lfw_playing') : str('lfw_audio_playing')) : str('lfw_buffering'),
          this.hasVideo,
          !received
        );
      },
      (mode: number, active: boolean, _error: number): void => {
        if (!this.isCurrent(session, sequence)) { return; }
        if (mode === 3) {
          this.seamlessScreenShareActive = active;
          this.seamlessScreenShareDesired = active;
          return;
        }
        this.seamlessLocalVideoMode = mode;
        this.seamlessLocalVideoActive = active;
        if (active) {
          this.seamlessDesiredLocalVideoMode = mode;
        } else if (mode === this.seamlessDesiredLocalVideoMode) {
          this.seamlessDesiredLocalVideoMode = 0;
        }
      },
      (_endpointId: string, width: number, height: number): void => {
        if (!this.isCurrent(session, sequence) || width <= 0 || height <= 0) { return; }
        this.seamlessVideoAspectRatio = width / height;
        this.visualReady = true;
        this.syncSystemPip();
      }
    );
    this.healthTimer = setInterval((): void => {
      this.session?.resumeMedia();
      this.bindPipSurface();
      this.refreshGroupCall();
    }, HEALTH_INTERVAL_MS);
    if (descriptor.isRtmp) {
      this.configureRtmpStreams(this.seamlessLiveState?.streams ?? []);
    } else {
      if (this.primarySource !== null) { this.configurePrimarySource(this.primarySource); }
      this.participantStore?.load(100).catch((caught: Error): void => {
        logE(`LiveFloating.loadParticipants failed: ${caught.message}`);
      });
    }
    session.resumeMedia();
    this.bindPipSurface();
    this.refreshGroupCall();
  }

  private stopRuntime(): void {
    this.generation += 1;
    this.clearReconnectTimer();
    if (this.healthTimer !== -1) {
      clearInterval(this.healthTimer);
      this.healthTimer = -1;
    }
    if (this.offParticipants !== null) {
      this.offParticipants();
      this.offParticipants = null;
    }
    this.participantStore?.dispose();
    this.participantStore = null;
    if (this.offLive !== null) {
      this.offLive();
      this.offLive = null;
    }
    this.liveStore?.dispose();
    this.liveStore = null;
    if (this.session !== null) {
      this.session.clearVideo();
      this.session.stop();
      this.session = null;
    }
    this.requestedEndpoint = '';
    this.pipSurfaceBinding = null;
    this.boundPipSurfaceKey = '';
    this.hasJoinedOnce = false;
    this.refreshInFlight = false;
    this.seamlessLiveState = null;
    this.seamlessMediaConnected = false;
    this.seamlessLocalVideoMode = 0;
    this.seamlessLocalVideoActive = false;
    this.seamlessDesiredLocalVideoMode = 0;
    this.seamlessScreenShareActive = false;
    this.seamlessScreenShareDesired = false;
    this.seamlessVideoAspectRatio = 0;
    this.seamlessUiSnapshot = undefined;
  }

  private isCurrent(session: TgcallsGroupSession, sequence: number): boolean {
    return this.descriptor !== null && this.session === session && this.generation === sequence;
  }

  private onNetworkState(
    session: TgcallsGroupSession, sequence: number, connected: boolean
  ): void {
    if (!this.isCurrent(session, sequence)) { return; }
    this.seamlessMediaConnected = connected;
    if (connected) {
      this.clearReconnectTimer();
      session.resumeMedia();
      this.bindPipSurface();
      this.setPlaybackState(
        this.hasVideo ? str('lfw_playing') : str('lfw_audio_playing'),
        this.hasVideo,
        false
      );
      return;
    }
    if (this.hasJoinedOnce) {
      this.setPlaybackState(str('lfw_recovering'), this.hasVideo, true);
      this.scheduleReconnect(RECONNECT_GRACE_MS);
    }
  }

  private onLiveState(state: LiveStreamState): void {
    if (this.descriptor === null) { return; }
    const next = copyLiveState(state);
    if (next.streams.length === 0 && this.seamlessLiveState !== null &&
      this.seamlessLiveState.streams.length > 0) {
      next.streams = this.seamlessLiveState.streams;
    }
    this.seamlessLiveState = next;
    this.title = state.title !== '' ? state.title : this.title;
    this.participantCount = state.participantCount;
    if (!state.isActive && this.hasJoinedOnce) {
      this.clearReconnectTimer();
      this.ended = true;
      this.recovering = false;
      this.status = str('lfw_ended');
      this.dismissAndLeave();
      return;
    }
    if (state.needRejoin || (this.hasJoinedOnce && !state.isJoined)) {
      this.ended = false;
      this.setPlaybackState(str('lfw_rejoining'), this.hasVideo, true);
      this.scheduleReconnect(500);
      return;
    }
    this.ended = false;
    this.syncSystemPip();
  }

  private onParticipants(participants: GroupCallParticipantInfo[]): void {
    const current = participants.find(
      (participant: GroupCallParticipantInfo): boolean => participant.isCurrentUser
    );
    if (current !== undefined) {
      if (current.senderType === 'messageSenderUser') {
        const sender: TdObject = { '@type': 'messageSenderUser' };
        sender['user_id'] = current.senderId;
        this.selfParticipantId = sender;
      } else if (current.senderType === 'messageSenderChat') {
        const sender: TdObject = { '@type': 'messageSenderChat' };
        sender['chat_id'] = current.senderId;
        this.selfParticipantId = sender;
      }
      this.selfCanUnmute = current.canUnmuteSelf ?? true;
    }
    if (current !== undefined && current.isMuted !== this.isMuted) {
      this.isMuted = current.isMuted;
      this.session?.setMuted(current.isMuted);
      liveStreamBackgroundTask.setRecording(!current.isMuted);
      this.syncSystemPip();
    }
    const sources: GroupCallVideoSource[] = [];
    for (const participant of participants) {
      for (const source of participant.videoSources) { sources.push(source); }
    }
    if (sources.length === 0) {
      if (this.primarySource === null) {
        this.setPlaybackState(str('lfw_audio_playing'), false, this.recovering);
      }
      return;
    }
    sources.sort((left: GroupCallVideoSource, right: GroupCallVideoSource): number => {
      if (left.isScreenSharing !== right.isScreenSharing) {
        return left.isScreenSharing ? -1 : 1;
      }
      if (left.isSpeaking !== right.isSpeaking) { return left.isSpeaking ? -1 : 1; }
      return left.endpointId.localeCompare(right.endpointId);
    });
    const previousEndpoint = this.primarySource?.endpointId ?? '';
    const retained = sources.find(
      (source: GroupCallVideoSource): boolean => source.endpointId === previousEndpoint
    );
    this.configurePrimarySource(retained ?? sources[0]);
  }

  private onFloatingAudioActivity(
    session: TgcallsGroupSession, audioSourceId: number, speaking: boolean
  ): void {
    if (this.session !== session || audioSourceId === 0) { return; }
    this.participantStore?.applyAudioActivity(audioSourceId, speaking);
    const descriptor = this.descriptor;
    if (descriptor === null || descriptor.isRtmp) { return; }
    setGroupCallParticipantIsSpeaking(
      getTdClient(), descriptor.groupCallId, audioSourceId, speaking
    ).then((sender): void => {
      if (this.session === session) {
        this.participantStore?.applyAudioActivity(audioSourceId, speaking, sender);
      }
    }).catch((caught: Error): void => {
      logE(`LiveFloating.set speaking failed: ${caught.message}`);
    });
  }

  private configurePrimarySource(source: GroupCallVideoSource): void {
    const session = this.session;
    if (session === null) {
      this.primarySource = cloneSource(source);
      return;
    }
    if (this.requestedEndpoint !== '' && this.requestedEndpoint !== source.endpointId) {
      session.setVideoSurface(this.requestedEndpoint, '0');
      session.removeVideoChannel(this.requestedEndpoint);
    }
    this.primarySource = cloneSource(source);
    this.requestedEndpoint = source.endpointId;
    session.setVideoChannel(source.endpointId, source.audioSourceId, source.sourceGroups);
    this.hasVideo = true;
    this.bindPipSurface();
    this.syncSystemPip();
  }

  private configureRtmpStreams(streams: GroupCallStreamInfo[]): void {
    if (this.seamlessLiveState !== null) {
      const next = copyLiveState(this.seamlessLiveState);
      next.streams = streams;
      this.seamlessLiveState = next;
    }
    const ids = uniqueVideoChannelIds(streams);
    if (ids.length === 0) {
      if (this.requestedEndpoint !== '') {
        this.session?.setVideoSurface(this.requestedEndpoint, '0');
      }
      this.requestedEndpoint = '';
      this.visualReady = false;
      this.setPlaybackState(str('lfw_waiting_host'), false, this.recovering);
      return;
    }
    this.requestedEndpoint = 'unified';
    this.session?.setVideoChannel('unified', 0, `SIM=${ids.join(',')}`);
    this.hasVideo = true;
    this.bindPipSurface();
    this.syncSystemPip();
  }

  private bindPipSurface(force: boolean = false): void {
    if (!this.pipActive || this.pipSurfaceBinding === null ||
      this.requestedEndpoint === '' || this.session === null) {
      return;
    }
    const key: string = `${this.requestedEndpoint}:${this.pipSurfaceBinding.surfaceId}:` +
      `${this.pipSurfaceBinding.width}x${this.pipSurfaceBinding.height}`;
    if (!force && this.boundPipSurfaceKey === key) {
      return;
    }
    this.boundPipSurfaceKey = key;
    this.session.setVideoSurface(
      this.requestedEndpoint,
      this.pipSurfaceBinding.surfaceId,
      this.pipSurfaceBinding.width,
      this.pipSurfaceBinding.height
    );
  }

  private scheduleReconnect(delayMs: number): void {
    if (this.descriptor === null || this.ended || this.reconnectTimer !== -1) { return; }
    this.reconnectTimer = setTimeout((): void => {
      this.reconnectTimer = -1;
      if (this.descriptor === null || this.ended) { return; }
      this.session?.resumeMedia();
      this.bindPipSurface();
      this.refreshGroupCall();
      this.setPlaybackState(str('lfw_still_down'), this.hasVideo, true);
    }, Math.max(0, delayMs));
  }

  private clearReconnectTimer(): void {
    if (this.reconnectTimer !== -1) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = -1;
    }
  }

  private async refreshGroupCall(): Promise<void> {
    const descriptor = this.descriptor;
    if (descriptor === null || this.refreshInFlight) { return; }
    this.refreshInFlight = true;
    try {
      const groupCall = await getGroupCall(getTdClient(), descriptor.groupCallId);
      if (this.descriptor?.groupCallId === descriptor.groupCallId) {
        this.liveStore?.applyGroupCall(groupCall);
      }
    } catch (caught) {
      const err = caught as TdError;
      if (groupCallGone(err.code ?? 0) && this.descriptor?.groupCallId === descriptor.groupCallId) {
        this.clearReconnectTimer();
        this.ended = true;
        this.recovering = false;
        this.status = str('lfw_ended');
        this.dismissAndLeave();
        return;
      }
      logE(`LiveFloating.refresh failed: ${err.message}`);
    } finally {
      this.refreshInFlight = false;
    }
  }

  private setPlaybackState(status: string, hasVideo: boolean, recovering: boolean): void {
    this.status = status;
    this.hasVideo = hasVideo;
    this.recovering = recovering;
    this.syncSystemPip();
  }

  private buildSystemPipConfig(): SystemPipOwnerConfig | null {
    const descriptor = this.descriptor;
    const session = this.session;
    if (descriptor === null || session === null || !this.active || this.ended) {
      return null;
    }
    const hasVideo = this.hasVideo && this.requestedEndpoint !== '';
    const ratio = this.seamlessVideoAspectRatio > 0 ? this.seamlessVideoAspectRatio : (16 / 9);
    const onAttachPipSurface = (surfaceId: string, width: number, height: number): void => {
      this.pipSurfaceBinding = { surfaceId, width, height };
      this.bindPipSurface();
    };
    const onPipSizeChanged = (width: number, height: number): void => {
      if (this.pipSurfaceBinding !== null && width > 0 && height > 0) {
        this.pipSurfaceBinding = {
          surfaceId: this.pipSurfaceBinding.surfaceId,
          width,
          height
        };
        this.bindPipSurface();
      }
    };
    const onDetachPipSurface = (): void => {
      if (this.requestedEndpoint !== '') {
        this.session?.setVideoSurface(this.requestedEndpoint, '0');
      }
      this.pipSurfaceBinding = null;
      this.boundPipSurfaceKey = '';
      this.pipActive = false;
    };
    const onPipRestoreStarting = (): void => {
      // 在 PiP 进入 ABOUT_TO_RESTORE 时即刻推入直播页，避免等 STOPPED 后露底闪回聊天页再重推。
      this.restoreFullPage(true);
    };
    const onPipActiveChanged = (active: boolean, restored: boolean): void => {
      this.pipActive = active;
      if (active) {
        this.bindPipSurface();
      } else {
        this.pipSurfaceBinding = null;
        this.boundPipSurfaceKey = '';
        const action = decideHeadlessLivePipStopAction(
          restored, this.startingPip, this.restoringToFullPage, this.takingSession, this.closing
        );
        if (action === 'restore') {
          this.restoreFullPage();
        } else if (action === 'leave') {
          this.dismissAndLeave();
        }
      }
    };
    const onPipDismissed = (): void => {
      this.dismissAndLeave();
    };
    if (descriptor.isRtmp) {
      return {
        ownerId: 'live_floating',
        kind: hasVideo ? 'live_video' : 'live_audio',
        templateType: PiPWindow.PiPTemplateType.VIDEO_LIVE,
        controlGroups: [],
        contentWidth: hasVideo ? Math.round(720 * Math.max(0.5, ratio)) : 640,
        contentHeight: hasVideo ? 720 : 360,
        autoStartEnabled: true,
        audioCard: hasVideo ? undefined : {
          title: this.title,
          subtitle: this.status,
          badge: 'LIVE',
          accentColor: '#FF78DFBF'
        },
        onAttachPipSurface,
        onPipSizeChanged,
        onDetachPipSurface,
        onPipRestoreStarting,
        onPipActiveChanged,
        onPipDismissed
      };
    }
    return {
      ownerId: 'live_floating',
      kind: hasVideo ? 'live_video' : 'live_audio',
      templateType: PiPWindow.PiPTemplateType.VIDEO_MEETING,
      controlGroups: [
        PiPWindow.VideoMeetingControlGroup.MICROPHONE_SWITCH,
        PiPWindow.VideoMeetingControlGroup.HANG_UP_BUTTON
      ],
      contentWidth: hasVideo ? Math.round(720 * Math.max(0.5, ratio)) : 640,
      contentHeight: hasVideo ? 720 : 360,
      autoStartEnabled: true,
      audioCard: hasVideo ? undefined : {
        title: this.title,
        subtitle: this.status,
        badge: 'AUDIO',
        accentColor: '#FF78DFBF'
      },
      initialControlStatuses: [
        {
          controlType: PiPWindow.PiPControlType.MICROPHONE_SWITCH,
          status: this.isMuted ? PiPWindow.PiPControlStatus.CLOSE : PiPWindow.PiPControlStatus.OPEN
        }
      ],
      onAttachPipSurface,
      onPipSizeChanged,
      onDetachPipSurface,
      onPipRestoreStarting,
      onPipActiveChanged,
      onPipDismissed,
      onControlEvent: (event: PiPWindow.ControlEventParam): void => {
        if (event.controlType === PiPWindow.PiPControlType.MICROPHONE_SWITCH) {
          this.handlePipMicToggle();
        } else if (event.controlType === PiPWindow.PiPControlType.HANG_UP_BUTTON) {
          this.dismissAndLeave();
        }
      }
    };
  }

  private async handlePipMicToggle(): Promise<void> {
    const cur = this.session;
    const desc = this.descriptor;
    if (cur === null || desc === null) { return; }
    const next = !this.isMuted;
    if (!next) {
      if (!this.selfCanUnmute) {
        this.syncSystemPip();
        return;
      }
      const ctx = this.abilityContext;
      if (ctx !== null) {
        try {
          const atManager = abilityAccessCtrl.createAtManager();
          const grant = await atManager.checkAccessToken(
            ctx.applicationInfo.accessTokenId, 'ohos.permission.MICROPHONE'
          );
          if (grant !== abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
            this.syncSystemPip();
            return;
          }
        } catch (_) {
          this.syncSystemPip();
          return;
        }
      }
    }
    if (!cur.setMuted(next)) { return; }
    this.isMuted = next;
    liveStreamBackgroundTask.setRecording(!next);
    this.syncSystemPip();
    if (this.selfParticipantId !== null) {
      toggleGroupCallParticipantIsMuted(
        getTdClient(), desc.groupCallId, this.selfParticipantId, next
      ).catch((err: TdError): void => {
        logE(`LiveFloating.pipMute sync failed: ${err.message}`);
      });
    }
  }

  private syncSystemPip(): void {
    const config = this.buildSystemPipConfig();
    if (config === null) {
      systemPipManager.unregister('live_floating');
      return;
    }
    systemPipManager.registerOrUpdate(config);
  }
}

export const floatingLiveWindow: LiveFloatingWindowController =
  new LiveFloatingWindowController();
