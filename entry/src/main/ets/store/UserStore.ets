import { isDeletedUser } from '../util/deletedUser';
import { str } from '../util/strings';
import { TdClient } from '../tdkit/TdClient';
import { TdObject, TdRequest, TdError } from '../tdkit/TdTypes';
import { logE } from '../util/log';
import { photoHasAnimation } from '../util/photoAnimation';
import { BotTopicFlags, botTopicFlagsOf } from '../util/botTopicMode';
import { senderAvatarFor, senderChannelKey } from '../util/senderAvatarChannel';
import { invalidateSenderAnimation } from '../util/senderAnimationChannel';
import { customEmojiIdOfStatus, emojiStatusExpirationOf } from '../util/emojiStatus';
import { publishSenderStatusMeta } from '../util/senderStatusChannel';

// Names and profile-photo file ids for users, filled from updateUser pushes and,
// for users TDLib never pushed, by asking for them once (see ensure).
export class UserStore {
  private client: TdClient;
  private deleted: Set<number> = new Set<number>();
  private bots: Set<number> = new Set<number>();
  private onlineUsers: Set<number> = new Set<number>();
  private onlineExpires: Map<number, number> = new Map<number, number>();
  private onlineExpiryTimer: number = -1;
  private onlineExpiryDeadlineSec: number = 0;
  private names: Map<number, string> = new Map();
  private usernames: Map<number, string[]> = new Map();
  private photos: Map<number, number> = new Map();
  private accents: Map<number, number> = new Map(); // accent_color_id per user
  private premiumUsers: Set<number> = new Set();
  private emojiStatusIds: Map<number, string> = new Map();
  private emojiStatusExpiry: Map<number, number> = new Map();
  // profile_photo.has_animation：群聊气泡左侧要不要去取动态头像（issue #140）。
  private animated: Set<number> = new Set();
  // 开了话题模式的 Bot / 其中允许用户自己建话题的（issue #206）。
  private topicBots: Set<number> = new Set();
  private userTopicBots: Set<number> = new Set();
  private requested: Set<number> = new Set();  // getUser sent
  private refreshing: Set<number> = new Set(); // active refreshUser RPC
  private listeners: Array<() => void> = [];
  private onlineListeners: Array<(userId: number) => void> = [];

  subscribe(listener: () => void): () => void {
    this.listeners = [...this.listeners, listener];
    return (): void => {
      this.listeners = this.listeners.filter((item: () => void): boolean => item !== listener);
    };
  }

  subscribeOnline(listener: (userId: number) => void): () => void {
    this.onlineListeners = [...this.onlineListeners, listener];
    return (): void => {
      this.onlineListeners = this.onlineListeners.filter((item: (userId: number) => void): boolean => item !== listener);
    };
  }

  private emitOnlineChanged(userId: number): void {
    for (const listener of this.onlineListeners) {
      listener(userId);
    }
  }

  close(): void {
    if (this.onlineExpiryTimer !== -1) {
      clearTimeout(this.onlineExpiryTimer);
      this.onlineExpiryTimer = -1;
    }
    this.onlineExpiryDeadlineSec = 0;
    this.refreshing.clear();
  }

  private notify(): void {
    for (const listener of this.listeners) {
      listener();
    }
  }

  avatarPath(userId: number): string {
    return senderAvatarFor(senderChannelKey(userId, true));
  }

  constructor(client: TdClient) {
    this.client = client;
    client.onUpdate('updateUser', (u: TdObject) => this.onUser(u));
    client.onUpdate('updateUserStatus', (u: TdObject) => this.onUserStatus(u));
  }

  displayName(userId: number): string {
    return this.deleted.has(userId) ? str('deleted_account') : this.names.get(userId) ?? '';
  }

  usernamesOf(userId: number): string[] {
    return this.usernames.get(userId) ?? [];
  }

  primaryUsername(userId: number): string {
    const list: string[] = this.usernames.get(userId) ?? [];
    return list.length > 0 ? list[0] : '';
  }

  isDeleted(userId: number): boolean { return this.deleted.has(userId); }

  isOnline(userId: number): boolean {
    if (this.deleted.has(userId) || this.bots.has(userId) || !this.onlineUsers.has(userId)) {
      return false;
    }
    const exp: number = this.onlineExpires.get(userId) ?? 0;
    if (exp > 0 && exp <= Math.floor(Date.now() / 1000)) {
      this.onlineUsers.delete(userId);
      this.onlineExpires.delete(userId);
      return false;
    }
    return true;
  }

  // Small profile-photo file id for a user (0 if none / not yet known).
  photoFileId(userId: number): number {
    return this.photos.get(userId) ?? 0;
  }

  // 头像是不是动态的。profilePhoto 只带这个标志，MP4 要另取完整资料。
  hasAnimatedPhoto(userId: number): boolean {
    return this.animated.has(userId);
  }

  // Bot 私聊开没开话题模式。
  botHasTopics(userId: number): boolean {
    return this.topicBots.has(userId);
  }

  // 用户能不能在这个 Bot 的私聊里自己建/删话题。
  botAllowsUserTopics(userId: number): boolean {
    return this.userTopicBots.has(userId);
  }

  knows(userId: number): boolean {
    return this.names.has(userId);
  }

  // Telegram name accent color id (-1 when the user isn't known yet).
  accentColorId(userId: number): number {
    return this.accents.get(userId) ?? -1;
  }

  isPremium(userId: number): boolean {
    return !this.deleted.has(userId) && this.premiumUsers.has(userId);
  }

  emojiStatusId(userId: number): string {
    if (this.deleted.has(userId)) {
      return '';
    }
    const id: string = this.emojiStatusIds.get(userId) ?? '';
    if (id === '') {
      return '';
    }
    const exp: number = this.emojiStatusExpiry.get(userId) ?? 0;
    if (exp > 0 && exp <= Math.floor(Date.now() / 1000)) {
      return '';
    }
    return id;
  }

  // TDLib only pushes updateUser for users it has surfaced to us. Senders in a
  // chat we reached some other way (global search) may never be pushed, leaving
  // their name and avatar blank forever. Pull them once — the getUser reply
  // arrives as an updateUser and lands in onUser like any other. Gated on the
  // photo rather than the name: a stripped-down user carries a name but no
  // photo, and gating on the name would skip exactly the users that need this.
  ensure(userId: number): void {
    if (userId <= 0 || (this.photos.get(userId) ?? 0) > 0 || this.requested.has(userId)) {
      return;
    }
    this.requested.add(userId);
    const req: TdRequest = { '@type': 'getUser' };
    req['user_id'] = userId;
    this.client.send(req).then((user: TdObject): void => {
      this.applyUser(user);
    }).catch((e: TdError) => {
      this.requested.delete(userId);
      logE(`UserStore.getUser(${userId}) failed: ${e.message}`);
    });
  }

  refreshUser(userId: number): void {
    if (userId <= 0 || this.refreshing.has(userId)) {
      return;
    }
    this.refreshing.add(userId);
    const req: TdRequest = { '@type': 'getUser' };
    req['user_id'] = userId;
    this.client.send(req).then((user: TdObject): void => {
      this.refreshing.delete(userId);
      this.applyUser(user);
    }).catch((e: TdError) => {
      this.refreshing.delete(userId);
      logE(`UserStore.refreshUser(${userId}) failed: ${e.message}`);
    });
  }

  // chatPhoto / profilePhoto both expose the thumbnail under `small`.
  private smallFileId(photo: TdObject | undefined): number {
    if (photo === undefined) {
      return 0;
    }
    const small = photo['small'] as TdObject | undefined;
    return small !== undefined ? ((small['id'] as number | undefined) ?? 0) : 0;
  }

  private onUser(update: TdObject): void {
    const user = update['user'] as TdObject | undefined;
    if (user === undefined) {
      return;
    }
    this.applyUser(user);
  }

  private applyUser(user: TdObject): void {
    const id = user['id'] as number | undefined;
    if (id === undefined) {
      return;
    }
    const wasOnline: boolean = this.isOnline(id);
    if (isDeletedUser(user)) { this.deleted.add(id); } else { this.deleted.delete(id); }
    const userType = user['type'] as TdObject | undefined;
    if ((userType?.['@type'] as string | undefined) === 'userTypeBot') {
      this.bots.add(id);
    } else {
      this.bots.delete(id);
    }
    this.applyUserStatus(id, user['status'] as TdObject | undefined);
    const first = (user['first_name'] as string | undefined) ?? '';
    const last = (user['last_name'] as string | undefined) ?? '';
    this.names.set(id, `${first} ${last}`.trim());
    const unameObj = user['usernames'] as TdObject | undefined;
    const collected: string[] = [];
    if (unameObj !== undefined) {
      const editable: string = (unameObj['editable_username'] as string | undefined) ?? '';
      if (editable !== '') {
        collected.push(editable.toLowerCase());
      }
      const active = unameObj['active_usernames'] as string[] | undefined;
      if (active !== undefined) {
        for (const u of active) {
          const low: string = u.toLowerCase();
          if (low !== '' && collected.indexOf(low) < 0) {
            collected.push(low);
          }
        }
      }
    }
    if (collected.length > 0) {
      this.usernames.set(id, collected);
    } else {
      this.usernames.delete(id);
    }
    const profilePhoto = this.deleted.has(id) ? undefined : user['profile_photo'] as TdObject | undefined;
    const photoId: number = this.smallFileId(profilePhoto);
    const previousPhotoId: number | undefined = this.photos.get(id);
    this.photos.set(id, photoId);
    if (photoHasAnimation(profilePhoto)) {
      this.animated.add(id);
    } else {
      this.animated.delete(id);
    }
    if (previousPhotoId !== undefined && previousPhotoId !== photoId) {
      // 换了头像：已经取到的动态头像是旧的。
      invalidateSenderAnimation(senderChannelKey(id, true));
    }
    this.accents.set(id, (user['accent_color_id'] as number | undefined) ?? -1);
    const isDeleted: boolean = this.deleted.has(id);
    const isPremium: boolean = !isDeleted && user['is_premium'] === true;
    const statusObj = isDeleted ? undefined : user['emoji_status'] as TdObject | undefined;
    const statusEmojiId: string = customEmojiIdOfStatus(statusObj);
    const statusExpiry: number = emojiStatusExpirationOf(statusObj);
    if (isPremium) {
      this.premiumUsers.add(id);
    } else {
      this.premiumUsers.delete(id);
    }
    if (statusEmojiId !== '') {
      this.emojiStatusIds.set(id, statusEmojiId);
      if (statusExpiry > 0) {
        this.emojiStatusExpiry.set(id, statusExpiry);
      } else {
        this.emojiStatusExpiry.delete(id);
      }
    } else {
      this.emojiStatusIds.delete(id);
      this.emojiStatusExpiry.delete(id);
    }
    publishSenderStatusMeta(id, isDeleted, isPremium, statusEmojiId, statusExpiry);
    const topicFlags: BotTopicFlags = botTopicFlagsOf(user);
    if (topicFlags.hasTopics) {
      this.topicBots.add(id);
    } else {
      this.topicBots.delete(id);
    }
    if (topicFlags.allowsUserTopics) {
      this.userTopicBots.add(id);
    } else {
      this.userTopicBots.delete(id);
    }
    if (this.isOnline(id) !== wasOnline) {
      this.emitOnlineChanged(id);
    }
    this.notify();
  }

  isBot(userId: number): boolean {
    return this.bots.has(userId);
  }

  private onUserStatus(update: TdObject): void {
    const id = (update['user_id'] as number | undefined) ?? 0;
    if (id <= 0) {
      return;
    }
    if (this.applyUserStatus(id, update['status'] as TdObject | undefined)) {
      this.emitOnlineChanged(id);
    }
    this.notify();
  }

  private applyUserStatus(userId: number, status: TdObject | undefined): boolean {
    const wasOnline: boolean = this.isOnline(userId);
    if ((status?.['@type'] as string | undefined) === 'userStatusOnline') {
      const expires: number = (status?.['expires'] as number | undefined) ?? 0;
      const nowSec: number = Math.floor(Date.now() / 1000);
      if (expires > 0 && expires <= nowSec) {
        this.onlineUsers.delete(userId);
        this.onlineExpires.delete(userId);
      } else {
        this.onlineUsers.add(userId);
        if (expires > 0) {
          this.onlineExpires.set(userId, expires);
          this.scheduleOnlineExpiry();
        } else {
          this.onlineExpires.delete(userId);
        }
      }
    } else {
      this.onlineUsers.delete(userId);
      this.onlineExpires.delete(userId);
    }
    return this.isOnline(userId) !== wasOnline;
  }

  private scheduleOnlineExpiry(): void {
    const nowSec: number = Math.floor(Date.now() / 1000);
    let earliest: number = 0;
    this.onlineExpires.forEach((exp: number): void => {
      if (exp > 0 && (earliest === 0 || exp < earliest)) {
        earliest = exp;
      }
    });
    if (earliest === 0) {
      if (this.onlineExpiryTimer !== -1) {
        clearTimeout(this.onlineExpiryTimer);
        this.onlineExpiryTimer = -1;
        this.onlineExpiryDeadlineSec = 0;
      }
      return;
    }
    if (this.onlineExpiryTimer !== -1 && this.onlineExpiryDeadlineSec <= earliest) {
      return;
    }
    if (this.onlineExpiryTimer !== -1) {
      clearTimeout(this.onlineExpiryTimer);
    }
    this.onlineExpiryDeadlineSec = earliest;
    const delayMs: number = Math.max(500, (earliest - nowSec) * 1000 + 250);
    this.onlineExpiryTimer = setTimeout((): void => {
      this.onlineExpiryTimer = -1;
      this.onlineExpiryDeadlineSec = 0;
      this.pruneExpiredOnline();
    }, delayMs);
  }

  private pruneExpiredOnline(): void {
    const nowSec: number = Math.floor(Date.now() / 1000);
    const expired: number[] = [];
    this.onlineExpires.forEach((exp: number, uid: number): void => {
      if (exp > 0 && exp <= nowSec) {
        expired.push(uid);
      }
    });
    for (const uid of expired) {
      this.onlineExpires.delete(uid);
      this.onlineUsers.delete(uid);
    }
    this.scheduleOnlineExpiry();
    if (expired.length > 0) {
      for (const uid of expired) {
        this.emitOnlineChanged(uid);
      }
      this.notify();
    }
  }
}
