import { TdClient } from '../tdkit/TdClient';
import { GroupCallParticipantInfo, GroupCallVideoSource } from '../tdkit/GroupCallTypes';
import { TdObject, TdRequest } from '../tdkit/TdTypes';
import { str } from '../util/strings';
import { logE, logI } from '../util/log';

export type GroupCallParticipantsListener = (participants: GroupCallParticipantInfo[]) => void;

function encodedSourceGroups(videoInfo: TdObject): string {
  const groups = (videoInfo['source_groups'] as TdObject[] | undefined) ?? [];
  return groups.map((group: TdObject): string => {
    const semantics = (group['semantics'] as string | undefined) ?? '';
    const ids = ((group['source_ids'] as number[] | undefined) ?? []).join(',');
    return `${semantics}=${ids}`;
  }).join(';');
}

function senderKey(sender: TdObject): string {
  const type = (sender['@type'] as string | undefined) ?? 'unknown';
  if (type === 'messageSenderUser') {
    return `user:${(sender['user_id'] as number | undefined) ?? 0}`;
  }
  return `chat:${(sender['chat_id'] as number | undefined) ?? 0}`;
}

function senderId(sender: TdObject): number {
  return (sender['@type'] as string | undefined) === 'messageSenderUser'
    ? ((sender['user_id'] as number | undefined) ?? 0)
    : ((sender['chat_id'] as number | undefined) ?? 0);
}

function normalizedAudioSourceId(sourceId: number): number {
  return sourceId > 2147483647 ? sourceId - 4294967296 : sourceId;
}

function initialsOf(name: string): string {
  const parts = name.trim().split(' ').filter((part: string): boolean => part !== '');
  if (parts.length === 0) { return '?'; }
  if (parts.length === 1) { return parts[0].substring(0, 1).toUpperCase(); }
  return `${parts[0].substring(0, 1)}${parts[parts.length - 1].substring(0, 1)}`.toUpperCase();
}

// Owns TDLib's incremental participant updates. TDLib removes a participant
// by sending an empty `order`, so keeping this in a map avoids stale video
// subscriptions and duplicate rows when the same participant changes state.
export class GroupCallParticipantsStore {
  private static readonly REMOVAL_GRACE_MS: number = 1200;
  private client: TdClient;
  private groupCallId: number;
  private participants: Map<string, GroupCallParticipantInfo> = new Map();
  private pendingRemovals: Map<string, number> = new Map();
  private names: Map<string, string> = new Map();
  private avatars: Map<string, string> = new Map();
  private avatarFileToKey: Map<number, string> = new Map();
  private resolvingNames: Set<string> = new Set();
  private listeners: GroupCallParticipantsListener[] = [];
  private offParticipant: (() => void) | null = null;
  private offGroupCall: (() => void) | null = null;
  private offFile: (() => void) | null = null;
  private revisionSequence: number = 0;
  private reportedParticipantCount: number = -1;
  private recoveryTimer: number = -1;
  private disposed: boolean = false;

  constructor(client: TdClient, groupCallId: number) {
    this.client = client;
    this.groupCallId = groupCallId;
    this.offParticipant = client.onUpdate(
      'updateGroupCallParticipant', (update: TdObject): void => this.onParticipant(update)
    );
    this.offGroupCall = client.onUpdate(
      'updateGroupCall', (update: TdObject): void => this.onGroupCall(update)
    );
    this.offFile = client.onUpdate(
      'updateFile', (update: TdObject): void => this.onFile(update)
    );
  }

  subscribe(listener: GroupCallParticipantsListener): () => void {
    this.listeners = [...this.listeners, listener];
    listener(this.snapshot());
    return (): void => {
      this.listeners = this.listeners.filter(
        (current: GroupCallParticipantsListener): boolean => current !== listener
      );
    };
  }

  async load(limit: number = 100): Promise<void> {
    const request: TdRequest = { '@type': 'loadGroupCallParticipants' };
    request['group_call_id'] = this.groupCallId;
    request['limit'] = limit;
    await this.client.send(request);
  }

  // The decoded PCM callback is the fastest and most reliable source of
  // speaking state. TDLib returns the sender for that SSRC, so apply the state
  // locally instead of waiting for a second update round-trip. This also
  // revives a participant whose audio SSRC changed during mute/unmute.
  applyAudioActivity(audioSourceId: number, speaking: boolean, sender?: TdObject): void {
    const normalizedSource = normalizedAudioSourceId(audioSourceId);
    let key = '';
    if (sender !== undefined) {
      key = senderKey(sender);
    } else {
      for (const candidate of this.participants.values()) {
        if (normalizedAudioSourceId(candidate.audioSourceId) === normalizedSource ||
          normalizedAudioSourceId(candidate.screenSharingAudioSourceId) === normalizedSource) {
          key = candidate.key;
          break;
        }
      }
    }
    if (key === '') { return; }
    let participant = this.participants.get(key);
    if (participant === undefined) {
      if (!speaking || sender === undefined) { return; }
      const type = (sender['@type'] as string | undefined) ?? '';
      const id = senderId(sender);
      const name = this.names.get(key) ??
        (type === 'messageSenderUser' ? str('cp_user_id', id) : str('gcp_channel_id', id));
      participant = {
        key,
        revision: ++this.revisionSequence,
        audioSourceId: normalizedSource,
        screenSharingAudioSourceId: 0,
        senderId: id,
        senderType: type,
        name,
        initials: initialsOf(name),
        colorSeed: id,
        order: `activity:${Date.now()}`,
        isCurrentUser: false,
        isSpeaking: true,
        isMuted: false,
        videoSources: []
      };
      this.participants.set(key, participant);
      this.resolveName(key, type, id);
    } else {
      const wasPrimarySource = normalizedAudioSourceId(participant.audioSourceId) === normalizedSource;
      const nextMuted = speaking ? false : participant.isMuted;
      const sources = participant.videoSources.map(
        (source: GroupCallVideoSource): GroupCallVideoSource => ({
          endpointId: source.endpointId,
          participantKey: source.participantKey,
          name: source.name,
          audioSourceId: source.isScreenSharing || wasPrimarySource
            ? source.audioSourceId : normalizedSource,
          sourceGroups: source.sourceGroups,
          isPaused: source.isPaused,
          isScreenSharing: source.isScreenSharing,
          isSpeaking: speaking,
          isMuted: nextMuted
        })
      );
      participant = {
        key: participant.key,
        revision: ++this.revisionSequence,
        audioSourceId: normalizedSource,
        screenSharingAudioSourceId: participant.screenSharingAudioSourceId,
        senderId: participant.senderId,
        senderType: participant.senderType,
        name: participant.name,
        initials: participant.initials,
        colorSeed: participant.colorSeed,
        order: participant.order,
        isCurrentUser: participant.isCurrentUser,
        isSpeaking: speaking,
        isMuted: nextMuted,
        videoSources: sources,
        avatarPath: participant.avatarPath ?? (this.avatars.get(key) ?? ''),
        canUnmuteSelf: participant.canUnmuteSelf ?? true,
        isHandRaised: participant.isHandRaised ?? false,
        volumeLevel: participant.volumeLevel ?? 10000,
        canBeMutedForAllUsers: participant.canBeMutedForAllUsers ?? false,
        canBeUnmutedForAllUsers: participant.canBeUnmutedForAllUsers ?? false
      };
      this.participants.set(key, participant);
    }
    if (speaking) { this.cancelRemoval(key); }
    logI(
      `[GroupCallParticipants] PCM key=${key} source=${normalizedSource} speaking=${speaking}`
    );
    this.emit();
  }

  dispose(): void {
    this.disposed = true;
    if (this.offParticipant !== null) {
      this.offParticipant();
      this.offParticipant = null;
    }
    if (this.offGroupCall !== null) {
      this.offGroupCall();
      this.offGroupCall = null;
    }
    if (this.offFile !== null) {
      this.offFile();
      this.offFile = null;
    }
    if (this.recoveryTimer !== -1) { clearTimeout(this.recoveryTimer); this.recoveryTimer = -1; }
    for (const timerId of this.pendingRemovals.values()) {
      if (timerId >= 0) { clearTimeout(timerId); }
    }
    this.pendingRemovals.clear();
    this.listeners = [];
    this.participants.clear();
    this.names.clear();
    this.avatars.clear();
    this.avatarFileToKey.clear();
    this.resolvingNames.clear();
  }

  private onParticipant(update: TdObject): void {
    if ((update['group_call_id'] as number | undefined) !== this.groupCallId) { return; }
    const raw = update['participant'] as TdObject | undefined;
    if (raw === undefined) { return; }
    const sender = raw['participant_id'] as TdObject | undefined;
    if (sender === undefined) { return; }
    const key = senderKey(sender);
    const order = (raw['order'] as string | undefined) ?? '';
    if (order === '') {
      this.scheduleRemoval(key);
      return;
    }
    this.cancelRemoval(key);
    const type = (sender['@type'] as string | undefined) ?? '';
    const id = senderId(sender);
    const previous = this.participants.get(key);
    const fallback = type === 'messageSenderUser' ? str('cp_user_id', id) : str('gcp_channel_id', id);
    const name = this.names.get(key) ?? (previous !== undefined ? previous.name : fallback);
    const isSpeaking = (raw['is_speaking'] as boolean | undefined) ?? false;
    const isMuted = ((raw['is_muted_for_all_users'] as boolean | undefined) ?? false) ||
      ((raw['is_muted_for_current_user'] as boolean | undefined) ?? false);
    const audioSourceId = (raw['audio_source_id'] as number | undefined) ?? 0;
    const screenSharingAudioSourceId =
      (raw['screen_sharing_audio_source_id'] as number | undefined) ?? 0;
    const revision = ++this.revisionSequence;
    logI(
      `[GroupCallParticipants] update key=${key} revision=${revision} muted=${isMuted} ` +
      `speaking=${isSpeaking} audioSource=${audioSourceId} order=${order}`
    );
    const sources: GroupCallVideoSource[] = [];
    this.appendVideoSource(
      sources, raw['video_info'] as TdObject | undefined, key, name,
      audioSourceId, false, isSpeaking, isMuted
    );
    this.appendVideoSource(
      sources, raw['screen_sharing_video_info'] as TdObject | undefined, key, name,
      screenSharingAudioSourceId !== 0 ? screenSharingAudioSourceId : audioSourceId,
      true, isSpeaking, isMuted
    );
    this.participants.set(key, {
      key,
      revision,
      audioSourceId,
      screenSharingAudioSourceId,
      senderId: id,
      senderType: type,
      name,
      initials: initialsOf(name),
      colorSeed: id,
      order,
      isCurrentUser: (raw['is_current_user'] as boolean | undefined) ?? false,
      isSpeaking,
      isMuted,
      videoSources: sources,
      avatarPath: this.avatars.get(key) ?? (previous?.avatarPath ?? ''),
      canUnmuteSelf: (raw['can_unmute_self'] as boolean | undefined) ?? true,
      isHandRaised: (raw['is_hand_raised'] as boolean | undefined) ?? false,
      volumeLevel: (raw['volume_level'] as number | undefined) ?? 10000,
      canBeMutedForAllUsers: (raw['can_be_muted_for_all_users'] as boolean | undefined) ?? false,
      canBeUnmutedForAllUsers: (raw['can_be_unmuted_for_all_users'] as boolean | undefined) ?? false
    });
    this.emit();
    this.resolveName(key, type, id);
  }

  private appendVideoSource(
    target: GroupCallVideoSource[], info: TdObject | undefined, participantKey: string,
    name: string, audioSourceId: number, screen: boolean, speaking: boolean, muted: boolean
  ): void {
    if (info === undefined) { return; }
    const endpointId = (info['endpoint_id'] as string | undefined) ?? '';
    if (endpointId === '') { return; }
    target.push({
      endpointId,
      participantKey,
      name: screen ? str('gcp_screen_of', name) : name,
      audioSourceId,
      sourceGroups: encodedSourceGroups(info),
      isPaused: (info['is_paused'] as boolean | undefined) ?? false,
      isScreenSharing: screen,
      isSpeaking: speaking,
      isMuted: muted
    });
  }

  private resolveName(key: string, type: string, id: number): void {
    if (id === 0 || this.names.has(key) || this.resolvingNames.has(key)) { return; }
    this.resolvingNames.add(key);
    const request: TdRequest = { '@type': type === 'messageSenderUser' ? 'getUser' : 'getChat' };
    if (type === 'messageSenderUser') {
      request['user_id'] = id;
    } else {
      request['chat_id'] = id;
    }
    this.client.send(request).then((object: TdObject): void => {
      this.resolvingNames.delete(key);
      if (this.disposed) { return; }
      let name = '';
      let avatarFileId = 0;
      let avatarLocalPath = '';
      if (type === 'messageSenderUser') {
        const first = (object['first_name'] as string | undefined) ?? '';
        const last = (object['last_name'] as string | undefined) ?? '';
        name = `${first} ${last}`.trim();
        const pp = object['profile_photo'] as TdObject | undefined;
        const small = pp?.['small'] as TdObject | undefined;
        avatarFileId = (small?.['id'] as number | undefined) ?? 0;
        const local = small?.['local'] as TdObject | undefined;
        if (local?.['is_downloading_completed'] === true) {
          avatarLocalPath = (local['path'] as string | undefined) ?? '';
        }
      } else {
        name = (object['title'] as string | undefined) ?? '';
        const photo = object['photo'] as TdObject | undefined;
        const small = photo?.['small'] as TdObject | undefined;
        avatarFileId = (small?.['id'] as number | undefined) ?? 0;
        const local = small?.['local'] as TdObject | undefined;
        if (local?.['is_downloading_completed'] === true) {
          avatarLocalPath = (local['path'] as string | undefined) ?? '';
        }
      }
      if (avatarLocalPath !== '') {
        this.avatars.set(key, avatarLocalPath);
      } else if (avatarFileId > 0) {
        this.requestAvatar(avatarFileId, key);
      }
      const old = this.participants.get(key);
      if (name !== '') {
        this.names.set(key, name);
      }
      if (old === undefined) { return; }
      const nextName = name !== '' ? name : old.name;
      const nextAvatar = avatarLocalPath !== '' ? avatarLocalPath : (this.avatars.get(key) ?? (old.avatarPath ?? ''));
      if (nextName === old.name && nextAvatar === (old.avatarPath ?? '')) { return; }
      const sources = old.videoSources.map((source: GroupCallVideoSource): GroupCallVideoSource => ({
        endpointId: source.endpointId,
        participantKey: source.participantKey,
        name: source.isScreenSharing ? str('gcp_screen_of', nextName) : nextName,
        audioSourceId: source.audioSourceId,
        sourceGroups: source.sourceGroups,
        isPaused: source.isPaused,
        isScreenSharing: source.isScreenSharing,
        isSpeaking: source.isSpeaking,
        isMuted: source.isMuted
      }));
      this.participants.set(key, {
        key: old.key,
        revision: ++this.revisionSequence,
        audioSourceId: old.audioSourceId,
        screenSharingAudioSourceId: old.screenSharingAudioSourceId,
        senderId: old.senderId,
        senderType: old.senderType,
        name: nextName,
        initials: initialsOf(nextName),
        colorSeed: old.colorSeed,
        order: old.order,
        isCurrentUser: old.isCurrentUser,
        isSpeaking: old.isSpeaking,
        isMuted: old.isMuted,
        videoSources: sources,
        avatarPath: nextAvatar,
        canUnmuteSelf: old.canUnmuteSelf ?? true,
        isHandRaised: old.isHandRaised ?? false,
        volumeLevel: old.volumeLevel ?? 10000,
        canBeMutedForAllUsers: old.canBeMutedForAllUsers ?? false,
        canBeUnmutedForAllUsers: old.canBeUnmutedForAllUsers ?? false
      });
      this.emit();
    }).catch((error: Error): void => {
      this.resolvingNames.delete(key);
      logE(`GroupCallParticipantsStore.resolveName(${key}): ${error.message}`);
    });
  }

  private requestAvatar(fileId: number, key: string): void {
    if (fileId <= 0 || this.avatarFileToKey.has(fileId)) { return; }
    this.avatarFileToKey.set(fileId, key);
    const req: TdRequest = { '@type': 'downloadFile' };
    req['file_id'] = fileId;
    req['priority'] = 1;
    req['offset'] = 0;
    req['limit'] = 0;
    req['synchronous'] = false;
    this.client.send(req).then((file: TdObject): void => {
      this.applyAvatarFile(fileId, key, file);
    }).catch((): void => {
      this.avatarFileToKey.delete(fileId);
    });
  }

  private onFile(update: TdObject): void {
    const file = update['file'] as TdObject | undefined;
    if (file === undefined) { return; }
    const fileId = (file['id'] as number | undefined) ?? 0;
    const key = this.avatarFileToKey.get(fileId);
    if (key !== undefined) {
      this.applyAvatarFile(fileId, key, file);
    }
  }

  private applyAvatarFile(fileId: number, key: string, file: TdObject): void {
    const local = file['local'] as TdObject | undefined;
    if (local?.['is_downloading_completed'] !== true) { return; }
    const path = (local['path'] as string | undefined) ?? '';
    if (path === '') { return; }
    this.avatarFileToKey.delete(fileId);
    this.avatars.set(key, path);
    const old = this.participants.get(key);
    if (old === undefined || old.avatarPath === path) { return; }
    this.participants.set(key, {
      key: old.key,
      revision: ++this.revisionSequence,
      audioSourceId: old.audioSourceId,
      screenSharingAudioSourceId: old.screenSharingAudioSourceId,
      senderId: old.senderId,
      senderType: old.senderType,
      name: old.name,
      initials: old.initials,
      colorSeed: old.colorSeed,
      order: old.order,
      isCurrentUser: old.isCurrentUser,
      isSpeaking: old.isSpeaking,
      isMuted: old.isMuted,
      videoSources: old.videoSources,
      avatarPath: path,
      canUnmuteSelf: old.canUnmuteSelf ?? true,
      isHandRaised: old.isHandRaised ?? false,
      volumeLevel: old.volumeLevel ?? 10000,
      canBeMutedForAllUsers: old.canBeMutedForAllUsers ?? false,
      canBeUnmutedForAllUsers: old.canBeUnmutedForAllUsers ?? false
    });
    this.emit();
  }

  private snapshot(): GroupCallParticipantInfo[] {
    const rows = Array.from(this.participants.values());
    rows.sort((a: GroupCallParticipantInfo, b: GroupCallParticipantInfo): number => {
      if (a.order === b.order) { return a.key.localeCompare(b.key); }
      return a.order > b.order ? -1 : 1;
    });
    return rows;
  }

  private onGroupCall(update: TdObject): void {
    const groupCall = update['group_call'] as TdObject | undefined;
    if (groupCall === undefined ||
      (groupCall['id'] as number | undefined) !== this.groupCallId) { return; }
    this.reportedParticipantCount = (groupCall['participant_count'] as number | undefined) ??
      this.reportedParticipantCount;
    logI(
      `[GroupCallParticipants] count=${this.reportedParticipantCount} cached=${this.participants.size} ` +
      `pending=${this.pendingRemovals.size}`
    );
    this.reconcileRemovals();
    const isJoined = (groupCall['is_joined'] as boolean | undefined) ?? false;
    if (isJoined && this.reportedParticipantCount > this.participants.size) {
      this.scheduleRecoveryLoad();
    }
  }

  private scheduleRemoval(key: string): void {
    const participant = this.participants.get(key);
    if (participant === undefined) {
      logI(`[GroupCallParticipants] ignore removal for unknown key=${key}`);
      return;
    }
    this.cancelRemoval(key);

    // Telegram can briefly publish an empty order while a participant toggles
    // audio and immediately rejoins. Drop stale videoSources immediately so
    // dead video tiles do not linger, and remove the row once the grace timer
    // expires even in >100-participant rooms where reportedParticipantCount
    // exceeds the local cache size.
    const revision = ++this.revisionSequence;
    this.participants.set(key, {
      key: participant.key,
      revision,
      audioSourceId: participant.audioSourceId,
      screenSharingAudioSourceId: participant.screenSharingAudioSourceId,
      senderId: participant.senderId,
      senderType: participant.senderType,
      name: participant.name,
      initials: participant.initials,
      colorSeed: participant.colorSeed,
      order: participant.order,
      isCurrentUser: participant.isCurrentUser,
      isSpeaking: false,
      isMuted: true,
      videoSources: [],
      avatarPath: participant.avatarPath ?? '',
      canUnmuteSelf: participant.canUnmuteSelf ?? true,
      isHandRaised: false,
      volumeLevel: participant.volumeLevel ?? 10000,
      canBeMutedForAllUsers: participant.canBeMutedForAllUsers ?? false,
      canBeUnmutedForAllUsers: participant.canBeUnmutedForAllUsers ?? false
    });
    logI(
      `[GroupCallParticipants] removal pending key=${key} revision=${revision} ` +
      `graceMs=${GroupCallParticipantsStore.REMOVAL_GRACE_MS}`
    );
    this.emit();

    const timerId = setTimeout((): void => {
      if (this.disposed || this.pendingRemovals.get(key) !== timerId) { return; }
      this.pendingRemovals.delete(key);
      if (this.participants.delete(key)) {
        logI(
          `[GroupCallParticipants] removed after grace key=${key} ` +
          `count=${this.reportedParticipantCount} cached=${this.participants.size}`
        );
        this.emit();
      }
    }, GroupCallParticipantsStore.REMOVAL_GRACE_MS);
    this.pendingRemovals.set(key, timerId);
    this.scheduleRecoveryLoad(true);
  }

  private cancelRemoval(key: string): void {
    const timerId = this.pendingRemovals.get(key);
    if (timerId === undefined) { return; }
    if (timerId >= 0) { clearTimeout(timerId); }
    this.pendingRemovals.delete(key);
    logI(`[GroupCallParticipants] removal cancelled by active update key=${key}`);
  }

  private reconcileRemovals(): void {
    if (this.reportedParticipantCount < 0) { return; }
    let excess = this.participants.size - this.reportedParticipantCount;
    if (excess <= 0) { return; }
    let changed = false;
    for (const key of this.pendingRemovals.keys()) {
      if (excess <= 0) { break; }
      const timerId = this.pendingRemovals.get(key);
      if (timerId !== undefined && timerId >= 0) { clearTimeout(timerId); }
      this.pendingRemovals.delete(key);
      if (this.participants.delete(key)) {
        excess -= 1;
        changed = true;
        logI(
          `[GroupCallParticipants] removed confirmed leaver key=${key} ` +
          `count=${this.reportedParticipantCount}`
        );
      }
    }
    if (changed) { this.emit(); }
  }

  private scheduleRecoveryLoad(force: boolean = false): void {
    if (this.recoveryTimer !== -1) { return; }
    this.recoveryTimer = setTimeout((): void => {
      this.recoveryTimer = -1;
      if (this.disposed || (!force && this.reportedParticipantCount <= this.participants.size)) { return; }
      logI(
        `[GroupCallParticipants] recovery load count=${this.reportedParticipantCount} ` +
        `cached=${this.participants.size}`
      );
      this.load(100).catch((error: Error): void => {
        logE(`[GroupCallParticipants] recovery load failed: ${error.message}`);
      });
    }, 300);
  }

  private emit(): void {
    const value = this.snapshot();
    for (const listener of this.listeners) { listener(value); }
  }
}
