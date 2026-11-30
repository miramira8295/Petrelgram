import { showNoticeChat, hideNoticeChat } from '../main/ets/util/notificationPresence';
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
  cancelGroup(_groupName: string): void {}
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
    it('foreground_suppresses_only_visible_chat_on_lit_screen', 0, () => {
      const env = setup('primary');
      env.foreground = true;
      showNoticeChat(1, 'primary', 5);
      feedNewMessage(env.bridge, 5, 4194304, 'visible', false);
      expect(env.publisher.published.length).assertEqual(0);
      showNoticeChat(2, 'primary', 6);
      hideNoticeChat(1);
      feedNewMessage(env.bridge, 5, 8388608, 'other chat', false);
      expect(env.publisher.published.length).assertEqual(1);
      hideNoticeChat(2);
      feedNewMessage(env.bridge, 5, 12582912, 'settings', false);
      expect(env.publisher.published.length).assertEqual(2);
    });
    it('screen_off_or_other_account_allows_same_chat_notification', 0, () => {
      showNoticeChat(1, 'primary', 5);
      const locked = setup('primary', false);
      locked.foreground = true;
      feedNewMessage(locked.bridge, 5, 4194304, 'locked', false);
      const other = setup('other');
      other.foreground = true;
      feedNewMessage(other.bridge, 5, 4194304, 'other', false);
      expect(locked.publisher.published.length).assertEqual(1);
      expect(other.publisher.published.length).assertEqual(1);
      expect(locked.publisher.published[0].label === other.publisher.published[0].label).assertFalse();
      hideNoticeChat(1);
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
  });
}
