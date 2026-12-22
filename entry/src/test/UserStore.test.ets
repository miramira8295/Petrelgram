import { describe, it, expect } from '@ohos/hypium';
import { TdClient } from '../main/ets/tdkit/TdClient';
import { TdObject, TdBridge } from '../main/ets/tdkit/TdTypes';
import { UserStore } from '../main/ets/store/UserStore';

class FakeBridge implements TdBridge {
  onReceive: (json: string) => void = (): void => {};
  sent: string[] = [];
  init(cb: (json: string) => void): void { this.onReceive = cb; }
  send(json: string): void { this.sent.push(json); }
}

function pushUser(bridge: FakeBridge, id: number, first: string, last: string): void {
  const user: TdObject = { '@type': 'user' };
  user['id'] = id; user['first_name'] = first; user['last_name'] = last;
  const u: TdObject = { '@type': 'updateUser' };
  u['user'] = user;
  bridge.onReceive(JSON.stringify(u));
}

function pushBot(bridge: FakeBridge, id: number, hasTopics: boolean, allowsUserTopics: boolean): void {
  const type: TdObject = { '@type': 'userTypeBot' };
  type['has_topics'] = hasTopics;
  type['allows_users_to_create_topics'] = allowsUserTopics;
  const user: TdObject = { '@type': 'user' };
  user['id'] = id; user['first_name'] = 'Bot'; user['last_name'] = '';
  user['type'] = type;
  const u: TdObject = { '@type': 'updateUser' };
  u['user'] = user;
  bridge.onReceive(JSON.stringify(u));
}

function pushUserWithPhoto(bridge: FakeBridge, id: number, smallFileId: number, animated: boolean): void {
  const small: TdObject = { '@type': 'file' };
  small['id'] = smallFileId;
  const photo: TdObject = { '@type': 'profilePhoto' };
  photo['small'] = small;
  photo['has_animation'] = animated;
  const user: TdObject = { '@type': 'user' };
  user['id'] = id; user['first_name'] = 'U'; user['last_name'] = '';
  user['profile_photo'] = photo;
  const u: TdObject = { '@type': 'updateUser' };
  u['user'] = user;
  bridge.onReceive(JSON.stringify(u));
}

export default function userStoreTest() {
  describe('UserStore', () => {
    it('caches_and_resolves', 0, () => {
      const bridge = new FakeBridge();
      const client = new TdClient(bridge);
      const users = new UserStore(client);
      client.start();
      pushUser(bridge, 42, 'Ada', 'Lovelace');
      expect(users.displayName(42)).assertEqual('Ada Lovelace');
    });
    it('unknown_empty', 0, () => {
      const bridge = new FakeBridge();
      const client = new TdClient(bridge);
      const users = new UserStore(client);
      client.start();
      expect(users.displayName(999)).assertEqual('');
    });
    it('first_only', 0, () => {
      const bridge = new FakeBridge();
      const client = new TdClient(bridge);
      const users = new UserStore(client);
      client.start();
      pushUser(bridge, 7, 'Cher', '');
      expect(users.displayName(7)).assertEqual('Cher');
    });
    // 群聊气泡左侧的头像要不要去取动态头像，先看这个标志（2026-09-17，issue #140）：
    // profilePhoto 只带 has_animation，真正的 MP4 要再取一次完整资料。
    it('records_whether_profile_photo_is_animated', 0, () => {
      const bridge = new FakeBridge();
      const client = new TdClient(bridge);
      const users = new UserStore(client);
      client.start();
      pushUserWithPhoto(bridge, 8, 101, true);
      pushUserWithPhoto(bridge, 9, 102, false);
      expect(users.hasAnimatedPhoto(8)).assertTrue();
      expect(users.hasAnimatedPhoto(9)).assertFalse();
      expect(users.hasAnimatedPhoto(404)).assertFalse();
      // 换成静态头像之后标志跟着变
      pushUserWithPhoto(bridge, 8, 103, false);
      expect(users.hasAnimatedPhoto(8)).assertFalse();
    // issue #206：开了话题模式的 Bot 私聊要按话题展示。
    it('records_bot_topic_mode', 0, () => {
      const bridge = new FakeBridge();
      const client = new TdClient(bridge);
      const users = new UserStore(client);
      client.start();
      pushBot(bridge, 11, true, true);
      pushBot(bridge, 12, true, false);
      pushBot(bridge, 13, false, false);
      expect(users.botHasTopics(11)).assertTrue();
      expect(users.botAllowsUserTopics(11)).assertTrue();
      expect(users.botHasTopics(12)).assertTrue();
      expect(users.botAllowsUserTopics(12)).assertFalse();
      expect(users.botHasTopics(13)).assertFalse();
      expect(users.botHasTopics(404)).assertFalse();
      // Bot 关掉话题模式后跟着变
      pushBot(bridge, 11, false, false);
      expect(users.botHasTopics(11)).assertFalse();
      expect(users.botAllowsUserTopics(11)).assertFalse();
    });
    });

    it('ensure_consumes_getUser_rpc_and_respects_online_expiry', 0, async () => {
      const bridge = new FakeBridge();
      const client = new TdClient(bridge);
      const users = new UserStore(client);
      const transitions: number[] = [];
      users.subscribeOnline((uid: number): void => { transitions.push(uid); });
      client.start();

      users.ensure(501);
      expect(bridge.sent.length).assertEqual(1);
      const req = JSON.parse(bridge.sent[0]) as TdObject;
      expect(req['@type']).assertEqual('getUser');
      expect(req['user_id']).assertEqual(501);
      const reply: TdObject = { '@type': 'user' };
      reply['id'] = 501;
      reply['first_name'] = 'Alice';
      reply['last_name'] = '';
      const onlineStatus: TdObject = { '@type': 'userStatusOnline' };
      onlineStatus['expires'] = Math.floor(Date.now() / 1000) + 60;
      reply['status'] = onlineStatus;
      reply['@extra'] = req['@extra'];
      bridge.onReceive(JSON.stringify(reply));
      await Promise.resolve();
      await Promise.resolve();
      expect(users.knows(501)).assertTrue();
      expect(users.isOnline(501)).assertTrue();
      expect(transitions.length).assertEqual(1);
      expect(transitions[0]).assertEqual(501);

      const expired: TdObject = { '@type': 'updateUserStatus' };
      expired['user_id'] = 501;
      const expiredStatus: TdObject = { '@type': 'userStatusOnline' };
      expiredStatus['expires'] = Math.floor(Date.now() / 1000) - 5;
      expired['status'] = expiredStatus;
      bridge.onReceive(JSON.stringify(expired));
      expect(users.isOnline(501)).assertFalse();
      expect(transitions.length).assertEqual(2);
      users.close();
    });
  });
}
