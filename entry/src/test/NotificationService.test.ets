import { showNoticeChat, hideNoticeChat } from '../main/ets/util/notificationPresence';
import { InAppBannerIncoming } from '../main/ets/util/inAppBannerModel';
import { registerInAppBannerSink } from '../main/ets/util/inAppBannerSink';
import { describe, it, expect } from '@ohos/hypium';
import { TdClient } from '../main/ets/tdkit/TdClient';
import { TdObject, TdBridge } from '../main/ets/tdkit/TdTypes';
import { UserStore } from '../main/ets/store/UserStore';
import { ChatStore } from '../main/ets/store/ChatStore';
import { buildChatEntry } from '../main/ets/store/chatEntryFactory';
import { CallSession } from '../main/ets/services/CallSession';
import { FileService } from '../main/ets/services/FileService';
import { NullCallMedia } from '../main/ets/services/CallMediaBridge';
import {
  AccountMessageNotices, NotificationService, NotificationPublisher, LocalNotice, CALL_NOTIFICATION_ID
} from '../main/ets/services/NotificationService';

class FakeBridge implements TdBridge {
  onReceive: (json: string) => void = (): void => {};
  sent: string[] = [];
  init(cb: (json: string) => void): void { this.onReceive = cb; }
  send(json: string): void { this.sent.push(json); }
}

class FakePublisher implements NotificationPublisher {
  published: LocalNotice[] = [];
  cancelled: number[] = [];
  publish(notice: LocalNotice): void { this.published.push(notice); }
  cancel(id: number): void { this.cancelled.push(id); }
  cancelMessages(_slotId: string): void {}
}

// 已加入的会话在 TDLib 里必然带 position。**用例里不能给空数组**——那模拟的是
// 「路过点进去、没有加入」的群，而通知那边现在正是靠"一个 position 都没有"
// 把它挡掉的（用户 2026-09-09：「路过点进去的群没有加入，但是之后有新消息
// 也会推送过来」）。
function joinedPositions(): TdObject[] {
  const list: TdObject = { '@type': 'chatListMain' };
  const p: TdObject = { '@type': 'chatPosition' };
  p['list'] = list;
  p['order'] = '100';
  p['is_pinned'] = false;
  return [p];
}

interface Env {
  bridge: FakeBridge;
  publisher: FakePublisher;
  service: NotificationService;
  foreground: boolean;
  chats: ChatStore;
}

function setup(slotId: string = 'primary', screenActive: boolean = true): Env {
  const b = new FakeBridge();
  const c = new TdClient(b);
  const users = new UserStore(c);
  const chats = new ChatStore(c, users);
  const publisher = new FakePublisher();
  const env: Env = { bridge: b, publisher: publisher, service: null!, foreground: false, chats };
  env.service = new NotificationService(c, chats, publisher, (): boolean => env.foreground, slotId, new AccountMessageNotices(), (): boolean => screenActive);
  c.start();
  // 提供会话标题
  const chat: TdObject = { '@type': 'chat' };
  chat['id'] = 5;
  chat['title'] = '工作群';
  chat['positions'] = joinedPositions();
  chat['unread_count'] = 0;
  const newChat: TdObject = { '@type': 'updateNewChat' };
  newChat['chat'] = chat;
  // 实体只来自 worker 投递（V1 的生产已删）：直接播种一份。
  chats.ingestForTest([buildChatEntry({ chat, previous: undefined, selfId: 0,
    senderName: (_m: TdObject | undefined): string => '' })],
    [{ key: 'main', ids: [5], pinned: [] }]);
  b.onReceive(JSON.stringify(newChat));
  return env;
}

function feedGroup(b: FakeBridge, groupId: number, chatId: number,
  added: TdObject[], removed: number[]): void {
  const u: TdObject = { '@type': 'updateNotificationGroup' };
  u['notification_group_id'] = groupId;
  u['chat_id'] = chatId;
  u['added_notifications'] = added;
  u['removed_notification_ids'] = removed;
  b.onReceive(JSON.stringify(u));
}

function messageNotification(id: number, text: string): TdObject {
  const ft: TdObject = { '@type': 'formattedText' };
  ft['text'] = text;
  const content: TdObject = { '@type': 'messageText' };
  content['text'] = ft;
  const message: TdObject = { '@type': 'message' };
  message['id'] = id * 100;
  message['chat_id'] = 5;
  message['date'] = 100;
  message['content'] = content;
  const type: TdObject = { '@type': 'notificationTypeNewMessage' };
  type['message'] = message;
  const notification: TdObject = { '@type': 'notification' };
  notification['id'] = id;
  notification['type'] = type;
  return notification;
}

function feedNewMessage(b: FakeBridge, chatId: number, messageId: number,
  text: string, outgoing: boolean): void {
  const ft: TdObject = { '@type': 'formattedText' };
  ft['text'] = text;
  const content: TdObject = { '@type': 'messageText' };
  content['text'] = ft;
  const message: TdObject = { '@type': 'message' };
  message['id'] = messageId;
  message['chat_id'] = chatId;
  message['date'] = 100;
  message['is_outgoing'] = outgoing;
  message['content'] = content;
  const u: TdObject = { '@type': 'updateNewMessage' };
  u['message'] = message;
  b.onReceive(JSON.stringify(u));
}

interface GroupEnv {
  bridge: FakeBridge;
  publisher: FakePublisher;
  service: NotificationService;
  foreground: boolean;
  chats: ChatStore;
}

// 群会话 + 挂上发信人来源。setup() 的会话没有 type，chatKindOf 判为 private，
// 走不到发信人分支。
function setupGroup(): GroupEnv {
  const b = new FakeBridge();
  const c = new TdClient(b);
  const users = new UserStore(c);
  const chats = new ChatStore(c, users);
  const files = new FileService(c, chats);
  const publisher = new FakePublisher();
  const env: GroupEnv = { bridge: b, publisher: publisher, service: null!, foreground: false, chats };
  env.service = new NotificationService(c, chats, publisher, (): boolean => env.foreground, 'primary', new AccountMessageNotices());
  env.service.attachSenderSources(users, files);
  c.start();
  const type: TdObject = { '@type': 'chatTypeSupergroup' };
  type['is_channel'] = false;
  const chat: TdObject = { '@type': 'chat' };
  chat['id'] = 5;
  chat['title'] = '技术群';
  chat['type'] = type;
  chat['positions'] = joinedPositions();
  chat['unread_count'] = 0;
  const newChat: TdObject = { '@type': 'updateNewChat' };
  newChat['chat'] = chat;
  // 实体只来自 worker 投递（V1 的生产已删）：直接播种一份。
  chats.ingestForTest([buildChatEntry({ chat, previous: undefined, selfId: 0,
    senderName: (_m: TdObject | undefined): string => '' })],
    [{ key: 'main', ids: [5], pinned: [] }]);
  b.onReceive(JSON.stringify(newChat));
  return env;
}

function feedUserWithPhoto(b: FakeBridge, userId: number, name: string, photoId: number): void {
  const small: TdObject = { '@type': 'file' };
  small['id'] = photoId;
  const photo: TdObject = { '@type': 'profilePhoto' };
  photo['small'] = small;
  const user: TdObject = { '@type': 'user' };
  user['id'] = userId;
  user['first_name'] = name;
  user['profile_photo'] = photo;
  const u: TdObject = { '@type': 'updateUser' };
  u['user'] = user;
  b.onReceive(JSON.stringify(u));
}

function feedFileCompleted(b: FakeBridge, fileId: number, path: string): void {
  const local: TdObject = { '@type': 'localFile' };
  local['is_downloading_completed'] = true;
  local['path'] = path;
  const file: TdObject = { '@type': 'file' };
  file['id'] = fileId;
  file['local'] = local;
  const u: TdObject = { '@type': 'updateFile' };
  u['file'] = file;
  b.onReceive(JSON.stringify(u));
}

function feedGroupMessage(b: FakeBridge, messageId: number, senderUserId: number,
  text: string): void {
  const ft: TdObject = { '@type': 'formattedText' };
  ft['text'] = text;
  const content: TdObject = { '@type': 'messageText' };
  content['text'] = ft;
  const sender: TdObject = { '@type': 'messageSenderUser' };
  sender['user_id'] = senderUserId;
  const message: TdObject = { '@type': 'message' };
  message['id'] = messageId;
  message['chat_id'] = 5;
  message['date'] = 100;
  message['is_outgoing'] = false;
  message['sender_id'] = sender;
  message['content'] = content;
  const u: TdObject = { '@type': 'updateNewMessage' };
  u['message'] = message;
  b.onReceive(JSON.stringify(u));
}

function sentOptions(b: FakeBridge): string[] {
  return b.sent.map((json: string): TdObject => JSON.parse(json) as TdObject)
    .filter((o: TdObject): boolean => o['@type'] === 'setOption')
    .map((o: TdObject): string => (o['name'] as string | undefined) ?? '');
}

export default function notificationServiceTest() {
  describe('NotificationService', () => {
    it('enables_td_notification_options', 0, () => {
      const env = setup();
      // 构造时 TDLib 可能尚未 init，故启用改由 enable() 在登录就绪后触发。
      expect(sentOptions(env.bridge).length).assertEqual(0);
      env.service.enable();
      const names = sentOptions(env.bridge);
      expect(names.indexOf('notification_group_count_max') >= 0).assertTrue();
      expect(names.indexOf('notification_group_size_max') >= 0).assertTrue();
      env.service.close();
    });
    it('new_message_publishes_when_background', 0, () => {
      const env = setup();
      env.foreground = false;
      feedNewMessage(env.bridge, 5, 4194304, '晚上开会', false);
      expect(env.publisher.published.length).assertEqual(1);
      const notice = env.publisher.published[0];
      expect(notice.chatId).assertEqual(5);
      expect(notice.title).assertEqual('工作群');
      expect(notice.text.indexOf('晚上开会') >= 0).assertTrue();
      expect(notice.isCall).assertFalse();
    });
    // 「路过点进去的群没有加入，但是之后有新消息也会推送过来」（用户 2026-09-09）。
    // 没加入的会话在 TDLib 里一个 position 都没有——它不属于任何 chat list，
    // 这是唯一可靠的"我没加入"信号（is_member 只有部分 chat type 才有）。
    it('previewed_chat_without_positions_never_notifies', 0, () => {
      const env = setup();
      env.foreground = false;
      // 另造一个会话：chat 对象有（点进去过，所以 TDLib 推过 updateNewChat），
      // 但 positions 是空的——没加入。
      const bare: TdObject = { '@type': 'chat' };
      bare['id'] = 6;
      bare['title'] = '路过的群';
      bare['positions'] = [];
      bare['unread_count'] = 0;
      const upd: TdObject = { '@type': 'updateNewChat' };
      upd['chat'] = bare;
      env.bridge.onReceive(JSON.stringify(upd));
      // 实体由 worker 投递：播种"点进去过"的那一份，但**不加入任何列表**。
      env.chats.ingestForTest([buildChatEntry({ chat: bare, previous: undefined, selfId: 0,
        senderName: (_m: TdObject | undefined): string => '' })]);

      feedNewMessage(env.bridge, 6, 4194304, '晚上开会', false);
      expect(env.publisher.published.length).assertEqual(0);
    });
    // 群消息的通知头像应该是发信人的，不是会话的 —— 一屏全是同一个群头像
    // 认不出谁在说话。头像还没下完时先回退会话头像并把它拉下来。
    it('group_message_uses_sender_avatar_once_downloaded', 0, () => {
      const env = setupGroup();
      env.foreground = false;
      feedUserWithPhoto(env.bridge, 77, '小李', 555);

      feedGroupMessage(env.bridge, 4194304, 77, '看一下这个 PR');
      expect(env.publisher.published.length).assertEqual(1);
      // 还没下完：回退会话头像（此处为空），但下载已经发出去了
      expect(env.publisher.published[0].avatarPath).assertEqual('');
      const requested: boolean = env.bridge.sent.some((json: string): boolean => {
        const request = JSON.parse(json) as TdObject;
        return request['@type'] === 'downloadFile' && request['file_id'] === 555;
      });
      expect(requested).assertTrue();
      // 正文点出是谁，否则换成陌生头像后更难认
      expect(env.publisher.published[0].text.indexOf('小李') >= 0).assertTrue();

      feedFileCompleted(env.bridge, 555, '/data/avatars/u77.jpg');
      feedGroupMessage(env.bridge, 8388608, 77, '合了');
      expect(env.publisher.published.length).assertEqual(2);
      expect(env.publisher.published[1].avatarPath).assertEqual('/data/avatars/u77.jpg');
    });
    // 私聊里发信人就是会话本身，不该绕远路，也不该给正文加名字前缀。
    it('private_message_keeps_chat_avatar_and_no_prefix', 0, () => {
      const env = setup();
      env.foreground = false;
      feedNewMessage(env.bridge, 5, 4194304, '在吗', false);
      expect(env.publisher.published.length).assertEqual(1);
      expect(env.publisher.published[0].text).assertEqual('在吗');
    });
    it('outgoing_message_does_not_publish', 0, () => {
      const env = setup();
      env.foreground = false;
      feedNewMessage(env.bridge, 5, 4194304, '我发的', true);
      expect(env.publisher.published.length).assertEqual(0);
    });
    it('foreground_routes_to_in_app_banner_never_local_os_notice', 0, () => {
      const received: InAppBannerIncoming[] = [];
      registerInAppBannerSink({
        isInteractiveForeground: (_slot: string, fg: boolean, lit: boolean): boolean => fg && lit,
        postIncoming: (inc: InAppBannerIncoming): void => { received.push(inc); },
        onMessageEdited: (): void => {},
        onMessagesDeleted: (): void => {},
        onReadWatermark: (): void => {},
        onPreviewDisabled: (): void => {}
      });
      try {
        const env = setup('primary');
        env.foreground = true;
        showNoticeChat(1, 'primary', 5);
        feedNewMessage(env.bridge, 5, 4194304, 'visible', false);
        expect(env.publisher.published.length).assertEqual(0);
        expect(received.length).assertEqual(0);
        showNoticeChat(2, 'primary', 6);
        hideNoticeChat(1);
        feedNewMessage(env.bridge, 5, 8388608, 'other chat', false);
        expect(env.publisher.published.length).assertEqual(0);
        expect(received.length).assertEqual(1);
        expect(received[0].route.chatId).assertEqual(5);
        hideNoticeChat(2);
        feedNewMessage(env.bridge, 5, 12582912, 'settings', false);
        expect(env.publisher.published.length).assertEqual(0);
        expect(received.length).assertEqual(2);
      } finally {
        registerInAppBannerSink(null);
      }
    });
    it('screen_off_or_other_account_allows_same_chat_notification', 0, () => {
      showNoticeChat(1, 'primary', 5);
      const locked = setup('primary', false);
      locked.foreground = true;
      feedNewMessage(locked.bridge, 5, 4194304, 'locked', false);
      const other = setup('other');
      other.foreground = false;
      feedNewMessage(other.bridge, 5, 4194304, 'other', false);
      expect(locked.publisher.published.length).assertEqual(1);
      expect(other.publisher.published.length).assertEqual(1);
      expect(locked.publisher.published[0].label === other.publisher.published[0].label).assertFalse();
      hideNoticeChat(1);
    });
    it('hidden_preview_strips_avatar_and_sender_on_local_notice', 0, () => {
      const env = setup('primary');
      env.foreground = false;
      const notifSettings: TdObject = {
        'use_default_mute_for': false, 'mute_for': 0,
        'use_default_show_preview': false, 'show_preview': false,
        'use_default_disable_mention_notifications': true, 'disable_mention_notifications': false,
        'use_default_disable_pinned_message_notifications': true, 'disable_pinned_message_notifications': false
      };
      const settings: TdObject = {
        '@type': 'updateChatNotificationSettings',
        'chat_id': 5,
        'notification_settings': notifSettings
      };
      env.bridge.onReceive(JSON.stringify(settings));
      feedNewMessage(env.bridge, 5, 4194304, 'top secret', false);
      expect(env.publisher.published.length).assertEqual(1);
      expect(env.publisher.published[0].avatarPath).assertEqual('');
      expect(env.publisher.published[0].senderPrefix).assertEqual('');
    });
    it('cache_eviction_keeps_unread_notice_until_permanent_delete', 0, () => {
      const env = setup();
      feedNewMessage(env.bridge, 5, 4194304, 'old', false);
      feedNewMessage(env.bridge, 5, 8388608, 'latest', false);
      expect(env.publisher.published[0].id).assertEqual(env.publisher.published[1].id);
      const remove: TdObject = { '@type': 'updateDeleteMessages', 'chat_id': 5,
        'message_ids': [8388608], 'from_cache': true, 'is_permanent': false };
      env.bridge.onReceive(JSON.stringify(remove));
      expect(env.publisher.cancelled.length).assertEqual(0);
      remove['is_permanent'] = true;
      env.bridge.onReceive(JSON.stringify(remove));
      expect(env.publisher.cancelled.length).assertEqual(1);
    });
    it('read_inbox_cancels_chat_notices', 0, () => {
      const env = setup();
      env.foreground = false;
      feedNewMessage(env.bridge, 5, 12582912, 'a', false);
      expect(env.publisher.published.length).assertEqual(1);
      const shownId: number = env.publisher.published[0].id;
      const read: TdObject = { '@type': 'updateChatReadInbox' };
      read['chat_id'] = 5;
      read['unread_count'] = 0;
      env.bridge.onReceive(JSON.stringify(read));
      expect(env.publisher.cancelled.join(',')).assertEqual(`${shownId}`);
    });
    // TDLib 的 removed_notification_ids 是它自己的通知 id，和我们发布的 id 无法
    // 映射，照着撤只会撤空——真机一次会话刷出 62 条 cancel failed；等 TDLib 的
    // 递增 id 越过 1000 撞进我们的区间，还会误关掉真正的通知。这条钉住「收到
    // 通知组移除时一条都不许撤」。
    it('notification_group_removals_never_cancel', 0, () => {
      const env = setup();
      env.foreground = false;
      feedNewMessage(env.bridge, 5, 12582912, 'a', false);
      expect(env.publisher.published.length).assertEqual(1);
      feedGroup(env.bridge, 1, 5, [messageNotification(150, 'hi')], [150, 151, 152]);
      expect(env.publisher.cancelled.length).assertEqual(0);
      // 真正的撤销机制（已读水位）不受影响。
      const read: TdObject = { '@type': 'updateChatReadInbox' };
      read['chat_id'] = 5;
      read['unread_count'] = 0;
      env.bridge.onReceive(JSON.stringify(read));
      expect(env.publisher.cancelled.length).assertEqual(1);
    });
    it('call_ringing_publishes_and_clears', 0, () => {
      // CallSession 用独立 bridge，避免与通知服务的 TdClient 事件混淆。
      const b2 = new FakeBridge();
      const c2 = new TdClient(b2);
      const call2 = new CallSession(c2, new UserStore(c2), new NullCallMedia());
      c2.start();
      const env2 = setup();
      env2.foreground = false;
      env2.service.attachCallSession(call2);
      const sender: TdObject = { '@type': 'callStatePending' };
      const callObj: TdObject = { '@type': 'call' };
      callObj['id'] = 21;
      callObj['user_id'] = 9;
      callObj['is_outgoing'] = false;
      callObj['is_video'] = true;
      callObj['state'] = sender;
      const upd: TdObject = { '@type': 'updateCall' };
      upd['call'] = callObj;
      b2.onReceive(JSON.stringify(upd));
      const published = env2.publisher.published
        .filter((n: LocalNotice): boolean => n.isCall);
      expect(published.length).assertEqual(1);
      expect(published[0].id).assertEqual(CALL_NOTIFICATION_ID);
      expect(published[0].text).assertEqual('ns_incoming_video_call');
      // 响铃结束 → 撤销
      callObj['state'] = { '@type': 'callStateDiscarded' } as TdObject;
      b2.onReceive(JSON.stringify(upd));
      expect(env2.publisher.cancelled.indexOf(CALL_NOTIFICATION_ID) >= 0).assertTrue();
    });
    // worker 镜像 200ms 尚未落地（或直连桥回退）时，仅凭先到达的 updateNewChat
    // 也必须给出真实会话名、群发信人前缀，并正确套用群级默认静音与改名更新。
    it('update_new_chat_before_worker_mirror_provides_title_sender_and_group_rules', 0, () => {
      const env = setupGroup();
      env.foreground = false;
      feedUserWithPhoto(env.bridge, 88, '小王', 0);
      const chatType: TdObject = { '@type': 'chatTypeSupergroup' };
      chatType['is_channel'] = false;
      const settings: TdObject = { '@type': 'chatNotificationSettings' };
      settings['use_default_mute_for'] = true;
      settings['mute_for'] = 0;
      const chat: TdObject = { '@type': 'chat' };
      chat['id'] = 50;
      chat['title'] = 'Hubstudio用户交流群';
      chat['type'] = chatType;
      chat['positions'] = joinedPositions();
      chat['notification_settings'] = settings;
      const newChat: TdObject = { '@type': 'updateNewChat' };
      newChat['chat'] = chat;
      // 刻意不调 env.chats.ingestForTest：模拟 ChatStore.mirror 尚未收到 worker 快照。
      env.bridge.onReceive(JSON.stringify(newChat));
      expect(env.chats.entryOf(50) === undefined).assertTrue();

      const ft: TdObject = { '@type': 'formattedText' };
      ft['text'] = '欢迎加入';
      const content: TdObject = { '@type': 'messageText' };
      content['text'] = ft;
      const sender: TdObject = { '@type': 'messageSenderUser' };
      sender['user_id'] = 88;
      const msg: TdObject = { '@type': 'message' };
      msg['id'] = 4194304;
      msg['chat_id'] = 50;
      msg['date'] = 100;
      msg['is_outgoing'] = false;
      msg['sender_id'] = sender;
      msg['content'] = content;
      const upd: TdObject = { '@type': 'updateNewMessage' };
      upd['message'] = msg;
      env.bridge.onReceive(JSON.stringify(upd));

      expect(env.publisher.published.length).assertEqual(1);
      expect(env.publisher.published[0].title).assertEqual('Hubstudio用户交流群');
      expect(env.publisher.published[0].text).assertEqual('小王: 欢迎加入');

      // 群改名 + 消息编辑 → 仍取最新群名，不回退 ns_new_message
      const rename: TdObject = { '@type': 'updateChatTitle' };
      rename['chat_id'] = 50;
      rename['title'] = 'Hubstudio交流群V2';
      env.bridge.onReceive(JSON.stringify(rename));
      const editFt: TdObject = { '@type': 'formattedText' };
      editFt['text'] = '欢迎加入（已编辑）';
      const editContent: TdObject = { '@type': 'messageText' };
      editContent['text'] = editFt;
      const edited: TdObject = { '@type': 'updateMessageContent' };
      edited['chat_id'] = 50;
      edited['message_id'] = 4194304;
      edited['new_content'] = editContent;
      env.bridge.onReceive(JSON.stringify(edited));
      expect(env.publisher.published.length).assertEqual(2);
      expect(env.publisher.published[1].title).assertEqual('Hubstudio交流群V2');
      expect(env.publisher.published[1].text).assertEqual('小王: 欢迎加入（已编辑）');

      // 群组分类默认静音 → 即使镜像仍为空，也必须按群而非私聊判定静音
      const scopeMute: TdObject = { '@type': 'updateScopeNotificationSettings' };
      scopeMute['scope'] = { '@type': 'notificationSettingsScopeGroupChats' } as TdObject;
      const mutedSettings: TdObject = { '@type': 'scopeNotificationSettings' };
      mutedSettings['mute_for'] = 3600;
      mutedSettings['show_preview'] = true;
      scopeMute['notification_settings'] = mutedSettings;
      env.bridge.onReceive(JSON.stringify(scopeMute));
      try {
        const msg2: TdObject = { '@type': 'message' };
        msg2['id'] = 8388608;
        msg2['chat_id'] = 50;
        msg2['date'] = 101;
        msg2['is_outgoing'] = false;
        msg2['sender_id'] = sender;
        msg2['content'] = content;
        const upd2: TdObject = { '@type': 'updateNewMessage' };
        upd2['message'] = msg2;
        env.bridge.onReceive(JSON.stringify(upd2));
        expect(env.publisher.published.length).assertEqual(2);
      } finally {
        const unmuted: TdObject = { '@type': 'scopeNotificationSettings' };
        unmuted['mute_for'] = 0;
        unmuted['show_preview'] = true;
        scopeMute['notification_settings'] = unmuted;
        env.bridge.onReceive(JSON.stringify(scopeMute));
      }
    });
    // 镜像尚未落地时，未加入（positions=[]）的群同样不许弹通知；加入/退群
    // 经 updateChatPosition 同步生效。
    it('unjoined_chat_without_mirror_is_blocked_and_position_updates_apply', 0, () => {
      const env = setup();
      env.foreground = false;
      const chat: TdObject = { '@type': 'chat' };
      chat['id'] = 60;
      chat['title'] = '路过群';
      chat['positions'] = [];
      const newChat: TdObject = { '@type': 'updateNewChat' };
      newChat['chat'] = chat;
      env.bridge.onReceive(JSON.stringify(newChat));
      expect(env.chats.entryOf(60) === undefined).assertTrue();

      feedNewMessage(env.bridge, 60, 4194304, '未加入时的消息', false);
      expect(env.publisher.published.length).assertEqual(0);

      // 加入主列表后恢复通知且显示真实群名
      const joinPos: TdObject = { '@type': 'chatPosition' };
      joinPos['list'] = { '@type': 'chatListMain' } as TdObject;
      joinPos['order'] = '100';
      const joinUpd: TdObject = { '@type': 'updateChatPosition' };
      joinUpd['chat_id'] = 60;
      joinUpd['position'] = joinPos;
      env.bridge.onReceive(JSON.stringify(joinUpd));
      feedNewMessage(env.bridge, 60, 8388608, '加入后的消息', false);
      expect(env.publisher.published.length).assertEqual(1);
      expect(env.publisher.published[0].title).assertEqual('路过群');

      // 移出列表（order='0'）后不再弹通知
      const leavePos: TdObject = { '@type': 'chatPosition' };
      leavePos['list'] = { '@type': 'chatListMain' } as TdObject;
      leavePos['order'] = '0';
      const leaveUpd: TdObject = { '@type': 'updateChatPosition' };
      leaveUpd['chat_id'] = 60;
      leaveUpd['position'] = leavePos;
      env.bridge.onReceive(JSON.stringify(leaveUpd));
      feedNewMessage(env.bridge, 60, 12582912, '退群后的消息', false);
      expect(env.publisher.published.length).assertEqual(1);
    });
    // 冷启动 mirror 已有会话但列表快照未到（hasChatLists=false）时，不吞通知；
    // 同期已知 positions=[] 的未加入群仍通过 trackedChats 拦截。
    it('cold_start_without_chat_lists_allows_joined_and_unknown_but_blocks_unjoined', 0, () => {
      const b = new FakeBridge();
      const c = new TdClient(b);
      const users = new UserStore(c);
      const chats = new ChatStore(c, users);
      const publisher = new FakePublisher();
      const service = new NotificationService(c, chats, publisher, (): boolean => false, 'primary',
        new AccountMessageNotices(), (): boolean => true);
      expect(service !== undefined).assertTrue();
      c.start();

      const chat88: TdObject = { '@type': 'chat' };
      chat88['id'] = 88;
      chat88['title'] = '冷启动群';
      chat88['positions'] = joinedPositions();
      const chat89: TdObject = { '@type': 'chat' };
      chat89['id'] = 89;
      chat89['title'] = '路过未加入群';
      chat89['positions'] = [];
      // 仅写入 mirror，不传 lists（模拟冷启动尚未收到 worker 列表快照）。
      chats.ingestForTest([
        buildChatEntry({ chat: chat88, previous: undefined, selfId: 0, senderName: (): string => '' }),
        buildChatEntry({ chat: chat89, previous: undefined, selfId: 0, senderName: (): string => '' })
      ], []);
      expect(chats.hasChatLists()).assertFalse();

      // chat88 在 mirror 里但未收列表快照：不应被误吞。
      feedNewMessage(b, 88, 4194304, '冷启动消息', false);
      expect(publisher.published.length).assertEqual(1);
      expect(publisher.published[0].title).assertEqual('冷启动群');

      // chat89 经 updateNewChat 明确声明 positions=[]：冷启动同样拦截。
      const newChat89: TdObject = { '@type': 'updateNewChat', 'chat': chat89 };
      b.onReceive(JSON.stringify(newChat89));
      feedNewMessage(b, 89, 4194304, '路过群消息', false);
      expect(publisher.published.length).assertEqual(1);

      // 列表快照到达后（仅含 chat88），不在任何列表的 chat89 仍被拦截。
      chats.ingestForTest([], [{ key: 'main', ids: [88], pinned: [] }]);
      expect(chats.hasChatLists()).assertTrue();
      feedNewMessage(b, 89, 8388608, '快照后仍拦截', false);
      expect(publisher.published.length).assertEqual(1);
    });
    // 其他设备已读（messageId <= lastReadInboxId）的消息重连补差时不能弹窗。
    it('already_read_message_never_publishes', 0, () => {
      const env = setup();
      env.foreground = false;
      const chat: TdObject = { '@type': 'chat' };
      chat['id'] = 70;
      chat['title'] = '已读会话';
      chat['positions'] = joinedPositions();
      chat['last_read_inbox_message_id'] = 8388608;
      const newChat: TdObject = { '@type': 'updateNewChat' };
      newChat['chat'] = chat;
      env.bridge.onReceive(JSON.stringify(newChat));

      feedNewMessage(env.bridge, 70, 4194304, '旧已读', false);
      feedNewMessage(env.bridge, 70, 8388608, '刚好已读', false);
      expect(env.publisher.published.length).assertEqual(0);

      feedNewMessage(env.bridge, 70, 12582912, '真正未读', false);
      expect(env.publisher.published.length).assertEqual(1);
      expect(env.publisher.published[0].title).assertEqual('已读会话');
    });
    // 静音群里只有 @提及 能穿透；置顶消息服从静音（用户 2026-12-05 报静音频道仍在通知）。
    it('muted_chat_allows_mentions_but_not_pins', 0, () => {
      const env = setupGroup();
      env.foreground = false;
      const applySettings = (disableMentions: boolean, disablePinned: boolean): void => {
        const s: TdObject = { '@type': 'chatNotificationSettings' };
        s['use_default_mute_for'] = false;
        s['mute_for'] = 2147483647;
        s['use_default_disable_mention_notifications'] = false;
        s['disable_mention_notifications'] = disableMentions;
        s['use_default_disable_pinned_message_notifications'] = false;
        s['disable_pinned_message_notifications'] = disablePinned;
        const upd: TdObject = { '@type': 'updateChatNotificationSettings' };
        upd['chat_id'] = 5;
        upd['notification_settings'] = s;
        env.bridge.onReceive(JSON.stringify(upd));
      };
      applySettings(false, false);

      // 普通消息被静音挡掉
      feedNewMessage(env.bridge, 5, 4194304, '普通群聊', false);
      expect(env.publisher.published.length).assertEqual(0);

      // @提及穿透静音
      const mentionFt: TdObject = { '@type': 'formattedText' };
      mentionFt['text'] = '@我 看一下';
      const mentionContent: TdObject = { '@type': 'messageText' };
      mentionContent['text'] = mentionFt;
      const mentionMsg: TdObject = { '@type': 'message' };
      mentionMsg['id'] = 8388608;
      mentionMsg['chat_id'] = 5;
      mentionMsg['is_outgoing'] = false;
      mentionMsg['contains_unread_mention'] = true;
      mentionMsg['content'] = mentionContent;
      const mentionUpd: TdObject = { '@type': 'updateNewMessage', 'message': mentionMsg };
      env.bridge.onReceive(JSON.stringify(mentionUpd));
      expect(env.publisher.published.length).assertEqual(1);

      // 置顶消息不再穿透静音：静音会话里置顶只改已有那条通知的内容，不新弹
      const pinContent: TdObject = { '@type': 'messagePinMessage', 'message_id': 8388608 };
      const pinMsg: TdObject = { '@type': 'message' };
      pinMsg['id'] = 12582912;
      pinMsg['chat_id'] = 5;
      pinMsg['is_outgoing'] = false;
      pinMsg['content'] = pinContent;
      const pinUpd: TdObject = { '@type': 'updateNewMessage', 'message': pinMsg };
      env.bridge.onReceive(JSON.stringify(pinUpd));
      expect(env.publisher.published.length).assertEqual(1);

      // 关掉提及穿透后，@提及 同样服从静音
      applySettings(true, true);
      mentionMsg['id'] = 16777216;
      env.bridge.onReceive(JSON.stringify(mentionUpd));
      expect(env.publisher.published.length).assertEqual(1);
    });
    // 定时静音到期自动恢复通知；单会话隐藏预览覆盖生效。
    it('timed_mute_expires_and_chat_preview_override_applies', 0, () => {
      let nowMs: number = 1000000;
      const b = new FakeBridge();
      const c = new TdClient(b);
      const users = new UserStore(c);
      const chats = new ChatStore(c, users);
      const publisher = new FakePublisher();
      const service = new NotificationService(c, chats, publisher, (): boolean => false, 'primary',
        new AccountMessageNotices(), (): boolean => true, (): number => nowMs);
      c.start();
      const settings: TdObject = { '@type': 'chatNotificationSettings' };
      settings['use_default_mute_for'] = false;
      settings['mute_for'] = 3600;
      settings['use_default_show_preview'] = false;
      settings['show_preview'] = false;
      const chat: TdObject = { '@type': 'chat' };
      chat['id'] = 80;
      chat['title'] = '私密联系人';
      chat['positions'] = joinedPositions();
      chat['notification_settings'] = settings;
      const newChatUpd: TdObject = { '@type': 'updateNewChat', 'chat': chat };
      b.onReceive(JSON.stringify(newChatUpd));

      nowMs += 1800 * 1000;
      feedNewMessage(b, 80, 4194304, '静音期内', false);
      expect(publisher.published.length).assertEqual(0);

      nowMs += 1801 * 1000;
      feedNewMessage(b, 80, 8388608, '静音已过期的机密正文', false);
      expect(publisher.published.length).assertEqual(1);
      expect(publisher.published[0].title).assertEqual('ns_new_message');
      expect(publisher.published[0].text).assertEqual('ns_new_message_body');
      service.close();
    });
    // 论坛话题的独立静音、隐藏预览与已读水位优先于会话级设置。
    it('forum_topic_mute_preview_and_read_watermark_override_chat', 0, () => {
      const env = setupGroup();
      env.foreground = false;
      const topicMuted: TdObject = { '@type': 'chatNotificationSettings' };
      topicMuted['use_default_mute_for'] = false;
      topicMuted['mute_for'] = 2147483647;
      const topicUpd1: TdObject = {
        '@type': 'updateForumTopic', 'chat_id': 5, 'forum_topic_id': 42,
        'last_read_inbox_message_id': 4194304, 'notification_settings': topicMuted
      };
      env.bridge.onReceive(JSON.stringify(topicUpd1));

      const feedTopicMsg = (id: number, topicId: number, text: string): void => {
        const ft: TdObject = { '@type': 'formattedText' };
        ft['text'] = text;
        const content: TdObject = { '@type': 'messageText' };
        content['text'] = ft;
        const topicRef: TdObject = { '@type': 'messageTopicForum', 'forum_topic_id': topicId };
        const m: TdObject = { '@type': 'message' };
        m['id'] = id;
        m['chat_id'] = 5;
        m['is_outgoing'] = false;
        m['topic_id'] = topicRef;
        m['content'] = content;
        const upd: TdObject = { '@type': 'updateNewMessage', 'message': m };
        env.bridge.onReceive(JSON.stringify(upd));
      };
      // 话题 42 静音 → 不弹；话题 99 跟随未静音群 → 弹
      feedTopicMsg(2097152, 42, '静音话题');
      expect(env.publisher.published.length).assertEqual(0);
      feedTopicMsg(3145728, 99, '正常话题');
      expect(env.publisher.published.length).assertEqual(1);

      // 话题 42 取消静音但关闭预览；id <= last_read_inbox_message_id(4194304) 仍拦住，更新的按隐藏预览弹
      const topicHidden: TdObject = { '@type': 'chatNotificationSettings' };
      topicHidden['use_default_mute_for'] = false;
      topicHidden['mute_for'] = 0;
      topicHidden['use_default_show_preview'] = false;
      topicHidden['show_preview'] = false;
      const topicUpd2: TdObject = {
        '@type': 'updateForumTopic', 'chat_id': 5, 'forum_topic_id': 42,
        'last_read_inbox_message_id': 4194304, 'notification_settings': topicHidden
      };
      env.bridge.onReceive(JSON.stringify(topicUpd2));
      feedTopicMsg(4194304, 42, '话题内已读');
      expect(env.publisher.published.length).assertEqual(1);
      feedTopicMsg(8388608, 42, '话题私密消息');
      expect(env.publisher.published.length).assertEqual(2);
      expect(env.publisher.published[1].title).assertEqual('ns_new_message');
      expect(env.publisher.published[1].text).assertEqual('ns_new_message_body');
    });
    // 退群/改群名/他人入群/定时未发等不该打扰；把自己拉入群应当提醒。
    it('silent_service_messages_suppressed_except_self_added', 0, () => {
      const env = setupGroup();
      env.foreground = false;
      const optVal: TdObject = { '@type': 'optionValueInteger', 'value': '777' };
      const myIdOpt: TdObject = { '@type': 'updateOption', 'name': 'my_id', 'value': optVal };
      env.bridge.onReceive(JSON.stringify(myIdOpt));
      const sendRaw = (id: number, content: TdObject, extra?: Record<string, Object>): void => {
        const m: TdObject = { '@type': 'message', 'id': id, 'chat_id': 5, 'is_outgoing': false, 'content': content };
        if (extra !== undefined) {
          for (const k of Object.keys(extra)) { m[k] = extra[k]; }
        }
        const upd: TdObject = { '@type': 'updateNewMessage', 'message': m };
        env.bridge.onReceive(JSON.stringify(upd));
      };
      sendRaw(4194304, { '@type': 'messageChatDeleteMember', 'user_id': 999 });
      sendRaw(8388608, { '@type': 'messageChatChangeTitle', 'title': '新群名' });
      sendRaw(12582912, { '@type': 'messageChatAddMembers', 'member_user_ids': [999] });
      const schedText: TdObject = { '@type': 'formattedText', 'text': '定时' };
      const schedContent: TdObject = { '@type': 'messageText', 'text': schedText };
      const schedState: TdObject = { '@type': 'messageSchedulingStateSendAtDate', 'send_date': 9999999999 };
      const schedExtra: Record<string, Object> = { 'scheduling_state': schedState };
      sendRaw(16777216, schedContent, schedExtra);
      expect(env.publisher.published.length).assertEqual(0);

      sendRaw(20971520, { '@type': 'messageChatAddMembers', 'member_user_ids': [777] });
      expect(env.publisher.published.length).assertEqual(1);
    });
    // enable() 拉取三类分类默认设置期间先到的消息必须缓冲，落定后按真实静音与预览规则放行/拦截。
    it('enable_buffers_messages_until_scope_settings_arrive', 0, async (): Promise<void> => {
      const env = setupGroup();
      env.foreground = false;
      const privateSettings: TdObject = { '@type': 'chatNotificationSettings', 'use_default_mute_for': true };
      const privateChat: TdObject = { '@type': 'chat' };
      privateChat['id'] = 9;
      privateChat['title'] = '好友';
      privateChat['positions'] = joinedPositions();
      privateChat['notification_settings'] = privateSettings;
      const newPrivateChat: TdObject = { '@type': 'updateNewChat', 'chat': privateChat };
      env.bridge.onReceive(JSON.stringify(newPrivateChat));

      env.service.enable();
      const reqs: TdObject[] = env.bridge.sent
        .map((j: string): TdObject => JSON.parse(j) as TdObject)
        .filter((o: TdObject): boolean => o['@type'] === 'getScopeNotificationSettings');
      expect(reqs.length).assertEqual(3);

      // 分类设置还没回来：两条消息都必须先缓冲，不能按默认值误弹/漏预览
      feedNewMessage(env.bridge, 5, 4194304, '静音群里的消息', false);
      feedNewMessage(env.bridge, 9, 4194304, '不显示预览的私聊', false);
      expect(env.publisher.published.length).assertEqual(0);

      try {
        for (const req of reqs) {
          const scope = req['scope'] as TdObject;
          const scopeType: string = (scope['@type'] as string | undefined) ?? '';
          const reply: TdObject = { '@type': 'scopeNotificationSettings', '@extra': req['@extra'] };
          if (scopeType === 'notificationSettingsScopeGroupChats') {
            reply['mute_for'] = 2147483647;
            reply['show_preview'] = true;
          } else if (scopeType === 'notificationSettingsScopePrivateChats') {
            reply['mute_for'] = 0;
            reply['show_preview'] = false;
          } else {
            reply['mute_for'] = 0;
            reply['show_preview'] = true;
          }
          env.bridge.onReceive(JSON.stringify(reply));
        }
        await new Promise<void>((resolve: () => void): void => {
          setTimeout(resolve, 0);
        });
        // 群已静音被拦，私聊按隐藏预览放行
        expect(env.publisher.published.length).assertEqual(1);
        expect(env.publisher.published[0].chatId).assertEqual(9);
        expect(env.publisher.published[0].title).assertEqual('ns_new_message');
        expect(env.publisher.published[0].text).assertEqual('ns_new_message_body');
      } finally {
        for (const scopeType of ['notificationSettingsScopePrivateChats',
          'notificationSettingsScopeGroupChats', 'notificationSettingsScopeChannelChats']) {
          const resetScope: TdObject = { '@type': scopeType };
          const resetSettings: TdObject = { '@type': 'scopeNotificationSettings', 'mute_for': 0, 'show_preview': true };
          const resetUpd: TdObject = {
            '@type': 'updateScopeNotificationSettings',
            'scope': resetScope,
            'notification_settings': resetSettings
          };
          env.bridge.onReceive(JSON.stringify(resetUpd));
        }
        env.service.close();
      }
    });
  });
}
