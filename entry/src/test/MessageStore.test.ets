import { describe, it, expect, afterEach } from '@ohos/hypium';
import { TdClient } from '../main/ets/tdkit/TdClient';
import { TdObject, TdBridge } from '../main/ets/tdkit/TdTypes';
import { UserStore } from '../main/ets/store/UserStore';
import { MessageStore } from '../main/ets/store/MessageStore';
import { MessageEntry } from '../main/ets/store/MessageEntry';
import { THUMBNAIL_PRIORITY, VISIBLE_THUMBNAIL_PRIORITY } from '../main/ets/util/downloadPriority';
import { transferCoordinator } from '../main/ets/services/TransferCoordinator';
import { resetFileDcHints, setFileDcHint } from '../main/ets/util/fileDcHint';
// 两条落点用例取的页大小不同：requested/resume 走 RESUME，让位给未读边界
// 之后走的是未读那条，取 AROUND。
import { INITIAL_AROUND_LIMIT, INITIAL_RESUME_LIMIT } from '../main/ets/util/chatPrefetch';

class FakeBridge implements TdBridge {
  onReceive: (json: string) => void = (): void => {};
  sent: string[] = [];
  init(cb: (json: string) => void): void { this.onReceive = cb; }
  send(json: string): void { this.sent.push(json); }
}
async function allowSendChecks(bridge: FakeBridge): Promise<void> {
  const request = bridge.sent.map((json: string): TdObject => JSON.parse(json) as TdObject)
    .filter((req: TdObject): boolean => req['@type'] === 'getChat').pop();
  expect(request !== undefined).assertTrue();
  bridge.onReceive(JSON.stringify({ '@type': 'chat', 'id': request!['chat_id'],
    'type': { '@type': 'chatTypePrivate', 'user_id': 1 } as TdObject, '@extra': request!['@extra'] } as TdObject));
  await new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 0); });
  const peer = bridge.sent.map((json: string): TdObject => JSON.parse(json) as TdObject)
    .filter((req: TdObject): boolean => req['@type'] === 'getUser').pop();
  expect(peer !== undefined).assertTrue();
  bridge.onReceive(JSON.stringify({ '@type': 'user', 'id': 1,
    'type': { '@type': 'userTypeRegular' } as TdObject, '@extra': peer!['@extra'] } as TdObject));
  await new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 0); });
}
const openedStores: MessageStore[] = [];
function setup(chatId: number, historyPageSize: number = 30): Array<Object> {
  const b = new FakeBridge(); const c = new TdClient(b); const u = new UserStore(c);
  const store = new MessageStore(c, u, chatId, 0, historyPageSize); c.start();
  openedStores.push(store);
  return [b, store];
}
function textMessage(id: number, chatId: number, outgoing: boolean, text: string): TdObject {
  const ft: TdObject = { '@type': 'formattedText' }; ft['text'] = text;
  const content: TdObject = { '@type': 'messageText' }; content['text'] = ft;
  const m: TdObject = { '@type': 'message' };
  m['id'] = id; m['chat_id'] = chatId; m['is_outgoing'] = outgoing; m['date'] = 100; m['content'] = content;
  return m;
}
function keyboardMessage(id: number, chatId: number, label: string): TdObject {
  const m = textMessage(id, chatId, false, 'choose');
  const button: TdObject = { '@type': 'keyboardButton' };
  button['text'] = label;
  button['type'] = { '@type': 'keyboardButtonTypeText' } as TdObject;
  const markup: TdObject = { '@type': 'replyMarkupShowKeyboard' };
  markup['rows'] = [[button]];
  markup['is_persistent'] = true;
  m['reply_markup'] = markup;
  return m;
}
function videoMessage(id: number, chatId: number, fileId: number, thumbId: number): TdObject {
  const source: TdObject = { '@type': 'file' };
  source['id'] = fileId;
  source['size'] = 1000;
  const thumbFile: TdObject = { '@type': 'file' };
  thumbFile['id'] = thumbId;
  const thumb: TdObject = { '@type': 'thumbnail' };
  thumb['file'] = thumbFile;
  thumb['width'] = 320;
  thumb['height'] = 180;
  const video: TdObject = { '@type': 'video' };
  video['video'] = source;
  video['thumbnail'] = thumb;
  video['width'] = 320;
  video['height'] = 180;
  const content: TdObject = { '@type': 'messageVideo' };
  content['video'] = video;
  const m: TdObject = { '@type': 'message' };
  m['id'] = id;
  m['chat_id'] = chatId;
  m['is_outgoing'] = false;
  m['date'] = 100;
  m['content'] = content;
  return m;
}
function photoMessage(id: number, chatId: number, thumbId: number, fullId: number): TdObject {
  const smallFile: TdObject = { '@type': 'file' };
  smallFile['id'] = thumbId - 1;
  smallFile['size'] = 5000;
  const smallSize: TdObject = { '@type': 'photoSize' };
  smallSize['type'] = 's';
  smallSize['photo'] = smallFile;
  smallSize['width'] = 200;
  smallSize['height'] = 200;
  const midFile: TdObject = { '@type': 'file' };
  midFile['id'] = thumbId;
  midFile['size'] = 30000;
  const midSize: TdObject = { '@type': 'photoSize' };
  midSize['type'] = 'm';
  midSize['photo'] = midFile;
  midSize['width'] = 900;
  midSize['height'] = 900;
  const fullFile: TdObject = { '@type': 'file' };
  fullFile['id'] = fullId;
  fullFile['size'] = 200000;
  const fullSize: TdObject = { '@type': 'photoSize' };
  fullSize['type'] = 'x';
  fullSize['photo'] = fullFile;
  fullSize['width'] = 1600;
  fullSize['height'] = 1600;
  const photo: TdObject = { '@type': 'photo' };
  photo['sizes'] = [smallSize, midSize, fullSize];
  const content: TdObject = { '@type': 'messagePhoto' };
  content['photo'] = photo;
  const m: TdObject = { '@type': 'message' };
  m['id'] = id;
  m['chat_id'] = chatId;
  m['is_outgoing'] = false;
  m['date'] = 100;
  m['content'] = content;
  return m;
}
function animationMessage(id: number, chatId: number, fileId: number, thumbId: number): TdObject {
  const source: TdObject = { '@type': 'file' };
  source['id'] = fileId;
  source['size'] = 1000;
  const thumbFile: TdObject = { '@type': 'file' };
  thumbFile['id'] = thumbId;
  const thumb: TdObject = { '@type': 'thumbnail' };
  thumb['file'] = thumbFile;
  thumb['width'] = 320;
  thumb['height'] = 180;
  const animation: TdObject = { '@type': 'animation' };
  animation['animation'] = source;
  animation['thumbnail'] = thumb;
  animation['width'] = 320;
  animation['height'] = 180;
  const content: TdObject = { '@type': 'messageAnimation' };
  content['animation'] = animation;
  const message: TdObject = { '@type': 'message' };
  message['id'] = id;
  message['chat_id'] = chatId;
  message['is_outgoing'] = false;
  message['date'] = 100;
  message['content'] = content;
  return message;
}
function voiceMessage(id: number, chatId: number, fileId: number, listened: boolean): TdObject {
  const source: TdObject = { '@type': 'file' };
  source['id'] = fileId;
  source['size'] = 1000;
  const voice: TdObject = { '@type': 'voiceNote' };
  voice['voice'] = source;
  voice['duration'] = 8;
  voice['mime_type'] = 'audio/ogg';
  voice['waveform'] = '//8=';
  const content: TdObject = { '@type': 'messageVoiceNote' };
  content['voice_note'] = voice;
  content['is_listened'] = listened;
  const message: TdObject = { '@type': 'message' };
  message['id'] = id;
  message['chat_id'] = chatId;
  message['is_outgoing'] = false;
  message['date'] = 100;
  message['content'] = content;
  return message;
}
function audioMessage(id: number, chatId: number, fileId: number, coverId: number): TdObject {
  const source: TdObject = { '@type': 'file' };
  source['id'] = fileId;
  source['size'] = 1000;
  const coverSource: TdObject = { '@type': 'file' };
  coverSource['id'] = coverId;
  const cover: TdObject = { '@type': 'thumbnail' };
  cover['file'] = coverSource;
  cover['width'] = 200;
  cover['height'] = 200;
  const audio: TdObject = { '@type': 'audio' };
  audio['audio'] = source;
  audio['album_cover_thumbnail'] = cover;
  audio['duration'] = 180;
  audio['title'] = 'Track';
  audio['performer'] = 'Artist';
  audio['file_name'] = 'track.mp3';
  audio['mime_type'] = 'audio/mpeg';
  const content: TdObject = { '@type': 'messageAudio' };
  content['audio'] = audio;
  const message: TdObject = { '@type': 'message' };
  message['id'] = id;
  message['chat_id'] = chatId;
  message['is_outgoing'] = false;
  message['date'] = 100;
  message['content'] = content;
  return message;
}
function documentMessage(
  id: number,
  chatId: number,
  fileId: number,
  localPath: string = ''
): TdObject {
  const source: TdObject = { '@type': 'file' };
  source['id'] = fileId;
  source['size'] = 1000;
  const local: TdObject = { '@type': 'localFile' };
  local['is_downloading_completed'] = localPath !== '';
  local['is_downloading_active'] = false;
  local['path'] = localPath;
  local['downloaded_size'] = localPath !== '' ? 1000 : 0;
  source['local'] = local;
  const document: TdObject = { '@type': 'document' };
  document['document'] = source;
  document['file_name'] = 'guide.pdf';
  document['mime_type'] = 'application/pdf';
  const content: TdObject = { '@type': 'messageDocument' };
  content['document'] = document;
  const message: TdObject = { '@type': 'message' };
  message['id'] = id;
  message['chat_id'] = chatId;
  message['is_outgoing'] = false;
  message['date'] = 100;
  message['content'] = content;
  return message;
}
function pollObject(chosenOption: number = -1, total: number = 0): TdObject {
  const question: TdObject = { '@type': 'formattedText' };
  question['text'] = '今天喝什么';
  const tea: TdObject = { '@type': 'pollOption' };
  tea['text'] = { '@type': 'formattedText', 'text': '茶' } as TdObject;
  tea['voter_count'] = chosenOption === 0 ? total : 0;
  tea['vote_percentage'] = chosenOption === 0 ? 100 : 0;
  tea['is_chosen'] = chosenOption === 0;
  tea['is_being_chosen'] = false;
  const coffee: TdObject = { '@type': 'pollOption' };
  coffee['text'] = { '@type': 'formattedText', 'text': '咖啡' } as TdObject;
  coffee['voter_count'] = chosenOption === 1 ? total : 0;
  coffee['vote_percentage'] = chosenOption === 1 ? 100 : 0;
  coffee['is_chosen'] = chosenOption === 1;
  coffee['is_being_chosen'] = false;
  const type: TdObject = { '@type': 'pollTypeRegular' };
  type['allow_multiple_answers'] = false;
  const poll: TdObject = { '@type': 'poll' };
  poll['id'] = 'poll-store-1';
  poll['question'] = question;
  poll['options'] = [tea, coffee];
  poll['total_voter_count'] = total;
  poll['is_anonymous'] = true;
  poll['type'] = type;
  poll['is_closed'] = false;
  return poll;
}
function pollMessage(id: number, chatId: number): TdObject {
  const content: TdObject = { '@type': 'messagePoll' };
  content['poll'] = pollObject();
  const message: TdObject = { '@type': 'message' };
  message['id'] = id;
  message['chat_id'] = chatId;
  message['is_outgoing'] = false;
  message['date'] = 100;
  message['content'] = content;
  return message;
}
// tgs 贴纸消息：source 是动画文件，thumbnail 是静态占位图。
function tgsStickerMessage(id: number, chatId: number, srcId: number, thumbId: number): TdObject {
  const source: TdObject = { '@type': 'file' };
  source['id'] = srcId;
  source['size'] = 20000;
  const thumbFile: TdObject = { '@type': 'file' };
  thumbFile['id'] = thumbId;
  const thumb: TdObject = { '@type': 'thumbnail' };
  thumb['file'] = thumbFile;
  thumb['format'] = { '@type': 'thumbnailFormatWebp' } as TdObject;
  const sticker: TdObject = { '@type': 'sticker' };
  sticker['sticker'] = source;
  sticker['thumbnail'] = thumb;
  sticker['width'] = 512;
  sticker['height'] = 512;
  sticker['emoji'] = '\u{1F600}';
  sticker['format'] = { '@type': 'stickerFormatTgs' } as TdObject;
  const content: TdObject = { '@type': 'messageSticker' };
  content['sticker'] = sticker;
  const m: TdObject = { '@type': 'message' };
  m['id'] = id; m['chat_id'] = chatId; m['is_outgoing'] = false; m['date'] = 100;
  m['content'] = content;
  return m;
}

function downloadCount(b: FakeBridge, fileId: number): number {
  let n = 0;
  for (const json of b.sent) {
    const request = JSON.parse(json) as TdObject;
    if (request['@type'] === 'downloadFile' && request['file_id'] === fileId) {
      n++;
    }
  }
  return n;
}

function pushNewMessage(b: FakeBridge, m: TdObject): void {
  const u: TdObject = { '@type': 'updateNewMessage' }; u['message'] = m;
  b.onReceive(JSON.stringify(u));
}
function extraOf(json: string): string {
  const o = JSON.parse(json) as TdObject; return (o['@extra'] as string | undefined) ?? '';
}
function feedChat(b: FakeBridge, chatId: number, asGroup: boolean = false): void {
  // find the getChat request and answer it with a minimal chat (no unread
  // anchor), so startInitialLoad() takes the plain loadHistory(0) path.
  let extra = '';
  for (const s of b.sent) {
    const o = JSON.parse(s) as TdObject;
    if (o['@type'] === 'getChat') { extra = extraOf(s); }
  }
  const chat: TdObject = { '@type': 'chat' };
  chat['id'] = chatId;
  chat['@extra'] = extra;
  if (asGroup) {
    // 回复键盘的尾部探测只对群聊生效，不带 type 的 chat 走不到那条分支。
    const type: TdObject = { '@type': 'chatTypeSupergroup' };
    type['supergroup_id'] = chatId;
    chat['type'] = type;
  }
  b.onReceive(JSON.stringify(chat));
}
function feedHistory(b: FakeBridge, msgs: TdObject[]): void {
  // find the getChatHistory request and answer it with a `messages` response
  let extra = '';
  for (const s of b.sent) {
    const o = JSON.parse(s) as TdObject;
    if (o['@type'] === 'getChatHistory') { extra = extraOf(s); }
  }
  const res: TdObject = { '@type': 'messages' }; res['total_count'] = msgs.length; res['messages'] = msgs; res['@extra'] = extra;
  b.onReceive(JSON.stringify(res));
}
function requestCount(b: FakeBridge, type: string): number {
  return b.sent.filter((json: string): boolean =>
    (JSON.parse(json) as TdObject)['@type'] === type).length;
}
function feedRequestError(b: FakeBridge, type: string, code: number, message: string): void {
  let extra = '';
  for (const json of b.sent) {
    const request = JSON.parse(json) as TdObject;
    if (request['@type'] === type) {
      extra = extraOf(json);
    }
  }
  const error: TdObject = { '@type': 'error' };
  error['code'] = code;
  error['message'] = message;
  error['@extra'] = extra;
  b.onReceive(JSON.stringify(error));
}
function ids(list: MessageEntry[]): number[] { return list.map((m: MessageEntry) => m.id); }

export default function messageStoreTest() {
  describe('MessageStore', () => {
    afterEach(() => {
      while (openedStores.length > 0) {
        openedStores.pop()!.close();
      }
      transferCoordinator.reset();
      resetFileDcHints();
    });

    it('打开和恢复会话不再批量清空未读提及', 0, () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open(); store.suspendOpenChat(); store.resumeOpenChat();
      const types = b.sent.map((raw: string): string => (JSON.parse(raw) as TdObject)['@type'] as string);
      expect(types.includes('readAllChatMentions')).assertFalse();
      expect(types.includes('readAllChatReactions')).assertTrue(); store.close();
    });
    it('跳回已读水位之前的提及仍按可见消息上报且不重复发送', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open(); feedChat(b, 5); await Promise.resolve();
      const mention = textMessage(10, 5, false, '@me'); mention['contains_unread_mention'] = true;
      feedHistory(b, [textMessage(20, 5, false, 'plain'), mention]); await Promise.resolve();
      store.markViewed(20); b.sent = [];
      store.markVisibleMentions([10, 20]); store.markVisibleMentions([10]);
      const views = b.sent.map((raw: string): TdObject => JSON.parse(raw) as TdObject)
        .filter((request: TdObject): boolean => request['@type'] === 'viewMessages');
      expect(views.length).assertEqual(1); expect((views[0]['message_ids'] as number[]).join(',')).assertEqual('10');
      expect((views[0]['source'] as TdObject)['@type']).assertEqual('messageSourceChatHistory'); store.close();
    });
    it('提及已读推送清除本地单条状态，其他提及仍保留', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open(); feedChat(b, 5); await Promise.resolve();
      const first = textMessage(10, 5, false, '@me'); first['contains_unread_mention'] = true;
      const second = textMessage(20, 5, false, '@me'); second['contains_unread_mention'] = true;
      feedHistory(b, [second, first]); await Promise.resolve();
      b.onReceive(JSON.stringify({ '@type': 'updateMessageMentionRead', 'chat_id': 5, message_id: 10, unread_mention_count: 1 }));
      expect(store.getMessages().find((m: MessageEntry): boolean => m.id === 10)!.containsUnreadMention).assertFalse();
      expect(store.getMessages().find((m: MessageEntry): boolean => m.id === 20)!.containsUnreadMention).assertTrue(); store.close();
    });
    it('可见提及上报失败后下次可重试', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open(); feedChat(b, 5); await Promise.resolve();
      const mention = textMessage(10, 5, false, '@me'); mention['contains_unread_mention'] = true;
      feedHistory(b, [mention]); await Promise.resolve(); b.sent = [];
      store.markVisibleMentions([10]);
      const request = JSON.parse(b.sent[0]) as TdObject;
      b.onReceive(JSON.stringify({ '@type': 'error', code: 500, message: 'offline', '@extra': request['@extra'] }));
      await Promise.resolve(); store.markVisibleMentions([10]); expect(b.sent.length).assertEqual(2); store.close();
    });

    it('open_sends_openchat_and_history', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5); // history is deferred until getChat resolves (unread anchor)
      // onChat() runs in a .then() microtask, not synchronously after feedChat.
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      const types = b.sent.map((s: string) => (JSON.parse(s) as TdObject)['@type']);
      expect(types.includes('openChat')).assertTrue();
      expect(types.includes('getChatHistory')).assertTrue();
    });
    // A remembered/message-link landing is aligned at the top of the viewport.
    // Bias its small first page toward newer rows so the area below the restored
    // row is already populated instead of appearing a few seconds later.
    it('requested_initial_landing_prefetches_a_full_trailing_viewport', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open(500, false, true);
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      const request = b.sent.map((json: string): TdObject => JSON.parse(json) as TdObject)
        .find((candidate: TdObject): boolean => candidate['@type'] === 'getChatHistory');
      expect(request !== undefined).assertTrue();
      expect(request !== undefined ? request['from_message_id'] : 0).assertEqual(500);
      // 从常量推导，别写死：首屏页大小调过一次（14 → 30），写死的期望值
      // 会在下一次调整时再炸一遍。对齐到目标行开头时偏移量恒为 -(limit - 1)。
      expect(request !== undefined ? request['offset'] : 0)
        .assertEqual(-(INITIAL_RESUME_LIMIT - 1));
      expect(request !== undefined ? request['limit'] : 0).assertEqual(INITIAL_RESUME_LIMIT);
      expect(store.isResumeLandingSelected()).assertTrue();
    });
    it('channel_message_link_opens_centered_window_without_eager_older_fill', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open(500);
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      const request = b.sent.map((json: string): TdObject => JSON.parse(json) as TdObject)
        .find((candidate: TdObject): boolean => candidate['@type'] === 'getChatHistory');
      expect(request !== undefined).assertTrue();
      expect(request !== undefined ? request['from_message_id'] : 0).assertEqual(500);
      expect(request !== undefined ? request['offset'] : 0).assertEqual(-7);
      expect(request !== undefined ? request['limit'] : 0).assertEqual(INITIAL_AROUND_LIMIT);
      expect(store.isResumeLandingSelected()).assertFalse();
      // Near-tail channel post: 10 older rows + target 500 + 1 newer row (12 < 30).
      // Because target already has >= 8 older rows above it, do not immediately
      // prepend older history during jump landing.
      const page: TdObject[] = [textMessage(501, 5, false, 'next'), textMessage(500, 5, false, 'target')];
      for (let i = 1; i <= 10; i++) {
        page.push(textMessage(500 - i, 5, false, `older-${i}`));
      }
      feedHistory(b, page);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.getInitialHistoryState()).assertEqual('ready');
      expect(requestCount(b, 'getChatHistory')).assertEqual(1);
      store.close();
    });
    it('cold_channel_message_link_retries_once_via_getMessage_when_anchor_omitted', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open(500);
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(requestCount(b, 'getChatHistory')).assertEqual(1);
      // Cold channel first reply omits target 500 and only returns newer neighbor 501.
      feedHistory(b, [textMessage(502, 5, false, 'm2'), textMessage(501, 5, false, 'm1')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.getInitialHistoryState()).assertEqual('loading');
      expect(store.getMessages().length).assertEqual(0);
      expect(requestCount(b, 'getMessage')).assertEqual(1);
      let getMsgExtra = '';
      for (const json of b.sent) {
        const req = JSON.parse(json) as TdObject;
        if (req['@type'] === 'getMessage') {
          expect(req['chat_id']).assertEqual(5);
          expect(req['message_id']).assertEqual(500);
          getMsgExtra = extraOf(json);
        }
      }
      const fetched = textMessage(500, 5, false, 'target');
      fetched['@extra'] = getMsgExtra;
      b.onReceive(JSON.stringify(fetched));
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(requestCount(b, 'getChatHistory')).assertEqual(2);
      const retryPage: TdObject[] = [textMessage(501, 5, false, 'm1'), textMessage(500, 5, false, 'target')];
      for (let i = 1; i <= 8; i++) {
        retryPage.push(textMessage(500 - i, 5, false, `older-${i}`));
      }
      feedHistory(b, retryPage);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.getInitialHistoryState()).assertEqual('ready');
      expect(ids(store.getMessages()).includes(500)).assertTrue();
      expect(requestCount(b, 'getMessage')).assertEqual(1);
      store.close();
    });
    it('cold_channel_message_link_missing_target_does_not_retry_loop', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open(500);
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(502, 5, false, 'm2'), textMessage(501, 5, false, 'm1')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(requestCount(b, 'getMessage')).assertEqual(1);
      feedRequestError(b, 'getMessage', 404, 'Not Found');
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(requestCount(b, 'getChatHistory')).assertEqual(2);
      feedHistory(b, [textMessage(502, 5, false, 'm2'), textMessage(501, 5, false, 'm1')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.getInitialHistoryState()).assertEqual('ready');
      expect(ids(store.getMessages()).join(',')).assertEqual('501,502');
      expect(requestCount(b, 'getMessage')).assertEqual(1);
      store.close();
    });
    it('remembered_landing_yields_to_a_new_unread_boundary', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open(500, false, true);
      let extra = '';
      for (const json of b.sent) {
        const request = JSON.parse(json) as TdObject;
        if (request['@type'] === 'getChat') {
          extra = extraOf(json);
        }
      }
      const chat: TdObject = { '@type': 'chat' };
      chat['id'] = 5;
      chat['unread_count'] = 3;
      chat['last_read_inbox_message_id'] = 200;
      chat['last_message'] = textMessage(800, 5, false, 'latest');
      chat['@extra'] = extra;
      b.onReceive(JSON.stringify(chat));
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      const request = b.sent.map((json: string): TdObject => JSON.parse(json) as TdObject)
        .find((candidate: TdObject): boolean => candidate['@type'] === 'getChatHistory');
      expect(request !== undefined).assertTrue();
      expect(request !== undefined ? request['from_message_id'] : 0).assertEqual(200);
      expect(request !== undefined ? request['offset'] : 0).assertEqual(-7);
      expect(request !== undefined ? request['limit'] : 0).assertEqual(INITIAL_AROUND_LIMIT);
      expect(store.isResumeLandingSelected()).assertFalse();
    });
    it('first_unread_skips_own_outgoing_messages', 0, async () => {
      // issue #101：last_read_inbox 只记收到的消息。自己刚发过 300/400 再收到
      // 500，「第一条未读」必须是 500，不能落在自己发的 300 上。
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      let extra = '';
      for (const json of b.sent) {
        const request = JSON.parse(json) as TdObject;
        if (request['@type'] === 'getChat') {
          extra = extraOf(json);
        }
      }
      const chat: TdObject = { '@type': 'chat' };
      chat['id'] = 5;
      chat['unread_count'] = 1;
      chat['last_read_inbox_message_id'] = 200;
      chat['last_message'] = textMessage(500, 5, false, 'incoming');
      chat['@extra'] = extra;
      b.onReceive(JSON.stringify(chat));
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [
        textMessage(500, 5, false, 'incoming'), textMessage(400, 5, true, 'mine 2'),
        textMessage(300, 5, true, 'mine 1'), textMessage(200, 5, false, 'read')
      ]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.getFirstUnreadId()).assertEqual(500);
    });
    it('history_loads_ascending', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      expect(store.getInitialHistoryState()).assertEqual('loading');
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(30, 5, false, 'c'), textMessage(20, 5, false, 'b'), textMessage(10, 5, false, 'a')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(ids(store.getMessages()).join(',')).assertEqual('10,20,30');
      expect(store.getInitialHistoryState()).assertEqual('ready');
    });
    // The suspended stretch is a blind spot: the process is frozen, messages
    // delivered meanwhile never pass through updateNewMessage. resumeOpenChat
    // refetches the newest page; if it does not overlap the loaded window the
    // pages between were never fetched, and merging would render the two runs
    // seamlessly glued with the middle silently missing (10:46 followed by
    // 10:57 on the device). Disjoint pages must replace the window.
    it('resume_after_suspend_replaces_disjoint_window', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(30, 5, false, 'c'), textMessage(20, 5, false, 'b'), textMessage(10, 5, false, 'a')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(ids(store.getMessages()).join(',')).assertEqual('10,20,30');
      store.suspendOpenChat();
      store.resumeOpenChat();
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      // The refetched newest page shares no id with the window: 40 was lost in
      // the gap, 50-70 arrived later.
      feedHistory(b, [textMessage(70, 5, false, 'g'), textMessage(60, 5, false, 'f'), textMessage(50, 5, false, 'e')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(ids(store.getMessages()).join(',')).assertEqual('50,60,70');
    });
    // The overlap case must keep merging: replacing the window on every resume
    // would throw away loaded history for no reason.
    it('resume_after_suspend_merges_overlapping_page', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(30, 5, false, 'c'), textMessage(20, 5, false, 'b'), textMessage(10, 5, false, 'a')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      store.suspendOpenChat();
      store.resumeOpenChat();
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      // One new message; the page still contains 20 and 30 — contiguous.
      feedHistory(b, [textMessage(40, 5, false, 'd'), textMessage(30, 5, false, 'c'), textMessage(20, 5, false, 'b')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(ids(store.getMessages()).join(',')).assertEqual('10,20,30,40');
    });
    // TDLib often answers the FIRST negative-offset getChatHistory from its
    // local cache only — nothing newer comes back even though newer messages
    // exist. Concluding "live tail" from that one answer froze newer-paging,
    // which users saw as unread messages never fully loading. The store must
    // retry once from the same anchor before believing the tail is real.
    it('newer_paging_retries_cache_only_first_answer', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(30, 5, false, 'c'), textMessage(20, 5, false, 'b'), textMessage(10, 5, false, 'a')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      // Jump mid-history so hasMoreNewer arms newer paging.
      store.loadAround(20);
      feedHistory(b, [textMessage(30, 5, false, 'c'), textMessage(20, 5, false, 'b'), textMessage(10, 5, false, 'a')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.loadNewer()).assertTrue();
      // Cache-only first answer: anchor and older, nothing newer.
      feedHistory(b, [textMessage(30, 5, false, 'c'), textMessage(20, 5, false, 'b')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      // The retry fired automatically; the server-backed page answers it.
      feedHistory(b, [textMessage(50, 5, false, 'e'), textMessage(40, 5, false, 'd'), textMessage(30, 5, false, 'c')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(ids(store.getMessages()).join(',')).assertEqual('10,20,30,40,50');
      expect(store.getHasMoreNewer()).assertTrue();
    });
    // 一整页更新的消息全在缺口之后时，store 会「整页收下、让窗口带着洞往前走」
    // （宁可留洞也不冻住）。那条分支原来**忘了把 newerLoadState 放回 idle**：
    // 请求发出时置了 'loading'，收下之后没人复位，顶上那颗"正在加载较新消息"的
    // 胶囊就永远关不掉——用户实报"一直加载较新的消息，关不掉了"。
    // 另外两条合并路径（inner-gap-trimmed / 正常合并）都有这一句，只有它没有。
    it('newer_page_taken_as_is_behind_a_gap_clears_the_loading_pill', 0, async () => {
      const S: number = 1048576; // TDLib 的消息 id 每条加 2^20，一步就是一条
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(30 * S, 5, false, 'c'), textMessage(20 * S, 5, false, 'b'),
        textMessage(10 * S, 5, false, 'a')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      // 跳到历史中间，向下分页才会上膛。
      store.loadAround(20 * S);
      feedHistory(b, [textMessage(30 * S, 5, false, 'c'), textMessage(20 * S, 5, false, 'b'),
        textMessage(10 * S, 5, false, 'a')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.loadNewer()).assertTrue();
      expect(store.getNewerLoadState()).assertEqual('loading');
      // 页里带着锚点自己（30），所以**页首连续性检查放行**（skipped=0，不会走
      // 整页重问那条路）；但更新的三条离锚点都在 98 步之外，一条都接不上。
      // 这正是真机日志里那一页的形状。
      feedHistory(b, [textMessage(130 * S, 5, false, 'g'), textMessage(129 * S, 5, false, 'f'),
        textMessage(128 * S, 5, false, 'e'), textMessage(30 * S, 5, false, 'c')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.getMessages().length).assertEqual(6);
      expect(ids(store.getMessages())[5]).assertEqual(130 * S);
      // 回归点：修之前这里是 'loading'，胶囊再也不会消失。
      expect(store.getNewerLoadState()).assertEqual('idle');
    });
    it('sole_local_join_notice_is_injected_and_read', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      let extra = '';
      for (const json of b.sent) {
        const request = JSON.parse(json) as TdObject;
        if (request['@type'] === 'getChat') { extra = extraOf(json); }
      }
      const sender: TdObject = { '@type': 'messageSenderUser' };
      sender['user_id'] = 7;
      const content: TdObject = { '@type': 'messageChatJoinByLink' };
      const join: TdObject = { '@type': 'message' };
      join['id'] = 100;
      join['chat_id'] = 5;
      join['sender_id'] = sender;
      join['is_outgoing'] = true;
      join['date'] = 100;
      join['content'] = content;
      const chat: TdObject = { '@type': 'chat' };
      chat['id'] = 5;
      chat['unread_count'] = 1;
      chat['last_read_inbox_message_id'] = 90;
      chat['last_message'] = join;
      chat['@extra'] = extra;
      b.onReceive(JSON.stringify(chat));
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, []); // TDLib omits the LOCAL service message from history.
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(ids(store.getMessages()).join(',')).assertEqual('100');
      expect(store.getMessages()[0].placeholderLabel).assertEqual('cp_joined_group');
      const view = b.sent.map((json: string): TdObject => JSON.parse(json) as TdObject)
        .find((request: TdObject): boolean => request['@type'] === 'viewMessages');
      expect(view !== undefined).assertTrue();
      expect(((view!['message_ids'] as number[] | undefined) ?? []).join(',')).assertEqual('100');
      expect(view!['force_read']).assertEqual(true);
    });
    it('empty_history_is_ready_and_stops_older_paging', 0, async () => {
      const arr = setup(5, 2); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedRequestError(b, 'getChatHistory', 404, 'Not Found');
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.getInitialHistoryState()).assertEqual('ready');
      expect(store.getInitialHistoryError()).assertEqual('');
      expect(store.getMessages().length).assertEqual(0);
      expect(store.getHasMoreOlder()).assertFalse();
      expect(store.getOlderLoadState()).assertEqual('end');
    });
    it('initial_publication_waits_for_transition_and_flushes_once', 0, async () => {
      const arr = setup(5, 1); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.deferInitialPublication(80);
      const snapshots: string[] = [];
      const unsub = store.subscribe((list: MessageEntry[]): void => {
        snapshots.push(ids(list).join(','));
      });
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(10, 5, false, 'ready')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.getInitialHistoryState()).assertEqual('ready');
      expect(store.getMessages().length).assertEqual(1);
      expect(snapshots.length).assertEqual(1);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 120));
      expect(snapshots.length).assertEqual(2);
      expect(snapshots[1]).assertEqual('10');
      unsub();
      store.close();
    });
    // 调度中枢批 1：滚动中 update 类发布冻结、停止冲刷；翻页类不受影响。
    it('scroll_freezes_update_publishes_until_flush', 0, async () => {
      const arr = setup(5, 3); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(10, 5, false, 'ready')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      let notifies: number = 0;
      const unsub = store.subscribe((): void => { notifies++; });
      // subscribe 会同步回放一次现值，冻结账从回放之后算起。
      notifies = 0;
      try {
        AppStorage.setOrCreate('chatScrollActive', true);
        pushNewMessage(b, textMessage(11, 5, false, 'arrives mid-scroll'));
        // 要越过两层：16ms 发布合并窗 + 入页安置窗（notifySoon 会把 update 压到
        // 安置期末尾才尝试发布，冻结检查在那之后才会命中）。安置窗 2026-11-06 由
        // 400ms 拉到 720ms（跨过 HdsNavigation 推入转场），这里跟着放到 800ms。
        await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 800));
        expect(notifies).assertEqual(0);
      } finally {
        // 断言失败也必须复位，否则冻结态会泄漏进后续所有用例。
        AppStorage.setOrCreate('chatScrollActive', false);
      }
      store.flushScrollDeferredUpdate();
      expect(notifies).assertEqual(1);
      // 冲刷后的快照必须携带滚动期间到达的消息。
      expect(store.getMessages().some((m: MessageEntry): boolean => m.id === 11)).assertTrue();
      // pending 已清：重复冲刷不再发布。
      store.flushScrollDeferredUpdate();
      expect(notifies).assertEqual(1);
      unsub();
      store.close();
    });

    it('closing_store_cancels_deferred_initial_publication', 0, async () => {
      const arr = setup(5, 1); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.deferInitialPublication(80);
      let publications: number = 0;
      const unsub = store.subscribe((): void => { publications++; });
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(10, 5, false, 'ready')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(publications).assertEqual(1);
      store.close();
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 120));
      expect(publications).assertEqual(1);
      unsub();
    });
    it('initial_history_error_can_retry_without_false_empty_state', 0, async () => {
      const arr = setup(5, 2); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedRequestError(b, 'getChatHistory', -1, 'request timeout');
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.getInitialHistoryState()).assertEqual('error');
      expect(store.getInitialHistoryError()).assertEqual('ms_timeout');
      const before = requestCount(b, 'getChatHistory');
      store.retryInitialHistory();
      expect(store.getInitialHistoryState()).assertEqual('loading');
      expect(requestCount(b, 'getChatHistory')).assertEqual(before + 1);
      feedHistory(b, []);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.getInitialHistoryState()).assertEqual('ready');
      expect(store.getInitialHistoryError()).assertEqual('');
    });
    it('older_page_error_retries_and_404_marks_history_end', 0, async () => {
      const arr = setup(5, 2); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [
        textMessage(20, 5, false, 'b'),
        textMessage(10, 5, false, 'a')
      ]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.getHasMoreOlder()).assertTrue();
      expect(store.loadOlder()).assertTrue();
      feedRequestError(b, 'getChatHistory', 500, 'server error');
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.getOlderLoadState()).assertEqual('error');
      expect(store.loadOlder()).assertFalse();
      const beforeRetry = requestCount(b, 'getChatHistory');
      store.retryOlder();
      expect(requestCount(b, 'getChatHistory')).assertEqual(beforeRetry + 1);
      feedRequestError(b, 'getChatHistory', 404, 'Not Found');
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.getOlderLoadState()).assertEqual('end');
      expect(store.getHasMoreOlder()).assertFalse();
      const atEnd = requestCount(b, 'getChatHistory');
      expect(store.loadOlder()).assertFalse();
      expect(requestCount(b, 'getChatHistory')).assertEqual(atEnd);
    });
    it('older_page_merges_without_duplicates_and_stays_sorted', 0, async () => {
      const arr = setup(5, 2); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(30, 5, false, 'c'), textMessage(20, 5, false, 'b')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.loadOlder()).assertTrue();
      // TDLib pages may overlap at the seam: the anchor message returns again.
      feedHistory(b, [textMessage(20, 5, false, 'b'), textMessage(10, 5, false, 'a')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(ids(store.getMessages()).join(',')).assertEqual('10,20,30');
    });
    it('older_prefetch_stays_hidden_until_the_page_is_consumed', 0, async () => {
      const arr = setup(5, 3); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(30, 5, false, 'c'), textMessage(20, 5, false, 'b'),
        textMessage(10, 5, false, 'a')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.prefetchOlder()).assertTrue();
      expect(store.getOlderLoadState()).assertEqual('idle');
      feedHistory(b, [textMessage(10, 5, false, 'a'), textMessage(5, 5, false, 'older')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(ids(store.getMessages()).join(',')).assertEqual('10,20,30');
      expect(store.loadOlder()).assertTrue();
      expect(ids(store.getMessages()).join(',')).assertEqual('5,10,20,30');
      store.close();
    });
    it('older_prefetch_keeps_two_pages_hidden_and_consumes_them_separately', 0, async () => {
      const arr = setup(5, 3); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(30, 5, false, 'c'), textMessage(20, 5, false, 'b'),
        textMessage(10, 5, false, 'a')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.prefetchOlder()).assertTrue();
      const requests: number = requestCount(b, 'getChatHistory');
      // pageSize=3: two pages share their boundary, so one idle request returns 5 rows.
      feedHistory(b, [textMessage(10, 5, false, 'a'), textMessage(9, 5, false, 'p1'),
        textMessage(8, 5, false, 'p1'), textMessage(7, 5, false, 'p2'),
        textMessage(6, 5, false, 'p2')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(ids(store.getMessages()).join(',')).assertEqual('10,20,30');

      expect(store.loadOlder()).assertTrue();
      expect(ids(store.getMessages()).join(',')).assertEqual('8,9,10,20,30');
      // The second page was already cached; promoting it must not start a request.
      expect(requestCount(b, 'getChatHistory')).assertEqual(requests);
      expect(store.loadOlder()).assertTrue();
      expect(ids(store.getMessages()).join(',')).assertEqual('6,7,8,9,10,20,30');
      store.close();
    });
    // 停稳时两页**合成一次发布**：一次前插、一次锚点、一次 prime。
    // 连发两次会让第二页撞上 anchorIndexFresh 的空窗（stale-index）而完全不补偿。
    it('two_staged_pages_publish_as_one_prepend', 0, async () => {
      const arr = setup(5, 3); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(30, 5, false, 'c'), textMessage(20, 5, false, 'b'),
        textMessage(10, 5, false, 'a')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.prefetchOlder()).assertTrue();
      const requests: number = requestCount(b, 'getChatHistory');
      // pageSize=3，一次预取回 5 条 → 切成 [10,9,8] 与 [8,7,6]（共用边界那条）
      feedHistory(b, [textMessage(10, 5, false, 'a'), textMessage(9, 5, false, 'p1'),
        textMessage(8, 5, false, 'p1'), textMessage(7, 5, false, 'p2'),
        textMessage(6, 5, false, 'p2')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));

      let notifies: number = 0;
      const unsub = store.subscribe((): void => { notifies++; });
      const baseline: number = notifies;
      expect(store.loadOlderMerged()).assertTrue();
      // 两页内容一次到齐，边界那条不重复，且**只发布一次**
      expect(ids(store.getMessages()).join(',')).assertEqual('6,7,8,9,10,20,30');
      expect(notifies - baseline).assertEqual(1);
      expect(requestCount(b, 'getChatHistory')).assertEqual(requests + 1);
      unsub();
      store.close();
    });

    it('merged_load_falls_back_to_a_single_page', 0, async () => {
      const arr = setup(5, 3); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(30, 5, false, 'c'), textMessage(20, 5, false, 'b'),
        textMessage(10, 5, false, 'a')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.prefetchOlder()).assertTrue();
      feedHistory(b, [textMessage(10, 5, false, 'a'), textMessage(9, 5, false, 'only')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));

      expect(store.loadOlderMerged()).assertTrue();
      expect(ids(store.getMessages()).join(',')).assertEqual('9,10,20,30');
      store.close();
    });

    it('merged_load_without_a_staged_page_still_requests', 0, async () => {
      const arr = setup(5, 3); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(30, 5, false, 'c'), textMessage(20, 5, false, 'b'),
        textMessage(10, 5, false, 'a')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      const before: number = requestCount(b, 'getChatHistory');
      expect(store.loadOlderMerged()).assertTrue();
      expect(requestCount(b, 'getChatHistory')).assertEqual(before + 1);
      store.close();
    });
    it('older_prefetch_is_promoted_when_the_user_reaches_top_while_loading', 0, async () => {
      const arr = setup(5, 3); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(30, 5, false, 'c'), textMessage(20, 5, false, 'b'),
        textMessage(10, 5, false, 'a')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.prefetchOlder()).assertTrue();
      const requests: number = requestCount(b, 'getChatHistory');
      expect(store.loadOlder()).assertTrue();
      expect(store.getOlderLoadState()).assertEqual('loading');
      expect(requestCount(b, 'getChatHistory')).assertEqual(requests);
      feedHistory(b, [textMessage(10, 5, false, 'a'), textMessage(5, 5, false, 'older')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(ids(store.getMessages()).join(',')).assertEqual('5,10,20,30');
      store.close();
    });
    it('promoting_an_older_prefetch_twice_notifies_only_once', 0, async () => {
      // jscrash 20260902143829 的回归钉：升级分支的 notify 是同步的，订阅回调
      // 里的补页逻辑会立刻再调 loadOlder——重复通知就是同帧自激环直到爆栈。
      const arr = setup(5, 3); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(30, 5, false, 'c'), textMessage(20, 5, false, 'b'),
        textMessage(10, 5, false, 'a')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.prefetchOlder()).assertTrue();
      let notifies: number = 0;
      const unsub = store.subscribe((): void => { notifies++; });
      const baseline: number = notifies;
      expect(store.loadOlder()).assertTrue();
      const afterFirst: number = notifies;
      expect(afterFirst > baseline).assertTrue();
      // 预取仍在飞时的第二、第三次调用：状态没变化，必须静默返回。
      expect(store.loadOlder()).assertTrue();
      expect(store.loadOlder()).assertTrue();
      expect(notifies).assertEqual(afterFirst);
      unsub();
      store.close();
    });
    it('jumping_away_clears_a_promoted_older_prefetch_state', 0, async () => {
      const arr = setup(5, 3); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(30, 5, false, 'c'), textMessage(20, 5, false, 'b'),
        textMessage(10, 5, false, 'a')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.prefetchOlder()).assertTrue();
      expect(store.loadOlder()).assertTrue();
      expect(store.getOlderLoadState()).assertEqual('loading');
      store.loadAround(20);
      expect(store.getOlderLoadState()).assertEqual('idle');
      store.close();
    });
    it('sender_name_backfill_publishes_once_not_per_message', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      const msgs: TdObject[] = [];
      for (let i = 5; i >= 1; i--) {
        const m = textMessage(i * 10, 5, false, `m${i}`);
        const sender: TdObject = { '@type': 'messageSenderUser' };
        sender['user_id'] = 42;
        m['sender_id'] = sender;
        msgs.push(m);
      }
      feedHistory(b, msgs);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      let notifies = 0;
      const unsub = store.subscribe((): void => { notifies++; });
      const baseline = notifies;
      const user: TdObject = { '@type': 'user' };
      user['id'] = 42; user['first_name'] = 'Bob';
      const upd: TdObject = { '@type': 'updateUser' };
      upd['user'] = user;
      b.onReceive(JSON.stringify(upd));
      // Past the full settle window (1s): right after initial history the
      // store holds ALL update publications and flushes once at window end —
      // which is exactly what this test exercises.
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 1100));
      const named = store.getMessages()
        .filter((m: MessageEntry): boolean => m.senderName === 'Bob').length;
      expect(named).assertEqual(5);
      // One coalesced publish for the whole backfill, not one per message.
      expect(notifies - baseline).assertEqual(1);
      unsub();
    });
    it('new_message_appends', 0, () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, textMessage(40, 5, false, 'new'));
      expect(ids(store.getMessages()).join(',')).assertEqual('40');
    });
    it('new_message_other_chat_ignored', 0, () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, textMessage(41, 99, false, 'other'));
      expect(store.getMessages().length).assertEqual(0);
    });
    it('keyboard_probe_recovers_markup_beyond_visible_history', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      let label = '';
      store.subscribeReplyKeyboard((kb) => {
        label = kb !== null && kb.rows.length > 0 && kb.rows[0].length > 0
          ? kb.rows[0][0].text : '';
      });
      store.open();
      feedChat(b, 5, true);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      // The visible latest page has no keyboard marker, so MessageStore starts
      // an independent tail probe rather than depending on rendered history.
      feedHistory(b, []);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [keyboardMessage(10, 5, '快捷操作')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(label).assertEqual('快捷操作');
    });
    it('send_succeeded_swaps_id', 0, () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, textMessage(1001, 5, true, 'hi')); // optimistic (temp id 1001, pending)
      const newMsg = textMessage(2002, 5, true, 'hi');
      const u: TdObject = { '@type': 'updateMessageSendSucceeded' }; u['message'] = newMsg; u['old_message_id'] = 1001;
      b.onReceive(JSON.stringify(u));
      expect(ids(store.getMessages()).join(',')).assertEqual('2002');
      expect(store.getMessages()[0].sendState).assertEqual('sent');
    });
    it('read_outbox_marks_read', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, textMessage(50, 5, true, 'x')); // outgoing, sent
      const u: TdObject = { '@type': 'updateChatReadOutbox' }; u['chat_id'] = 5; u['last_read_outbox_message_id'] = 50;
      b.onReceive(JSON.stringify(u));
      // The read watermark is applied inside the (now coalesced) publish.
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 30));
      expect(store.getMessages()[0].sendState).assertEqual('read');
    });
    it('edited_update_refreshes_edit_marker', 0, () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, textMessage(51, 5, true, 'x'));
      const u: TdObject = { '@type': 'updateMessageEdited' };
      u['chat_id'] = 5;
      u['message_id'] = 51;
      u['edit_date'] = 345;
      b.onReceive(JSON.stringify(u));
      expect(store.getMessages()[0].editDate).assertEqual(345);
    });
    it('delete_removes', 0, () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, textMessage(60, 5, false, 'y'));
      const u: TdObject = { '@type': 'updateDeleteMessages' }; u['chat_id'] = 5; u['message_ids'] = [60]; u['is_permanent'] = true;
      b.onReceive(JSON.stringify(u));
      expect(store.getMessages().length).assertEqual(0);
    });
    it('shared_video_file_updates_all_bubbles', 0, () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, videoMessage(80, 5, 900, 901));
      pushNewMessage(b, videoMessage(81, 5, 900, 902));
      store.requestVideoDownload(80);
      const local: TdObject = { '@type': 'localFile' };
      local['is_downloading_completed'] = true;
      local['path'] = '/data/video.mp4';
      local['downloaded_size'] = 1000;
      const file: TdObject = { '@type': 'file' };
      file['id'] = 900;
      file['size'] = 1000;
      file['local'] = local;
      const update: TdObject = { '@type': 'updateFile' };
      update['file'] = file;
      b.onReceive(JSON.stringify(update));
      expect(store.getMessages()[0].videoPath).assertEqual('/data/video.mp4');
      expect(store.getMessages()[1].videoPath).assertEqual('/data/video.mp4');
      expect(store.getMessages()[0].videoProgress).assertEqual(100);
      expect(store.getMessages()[1].videoProgress).assertEqual(100);
    });
    it('new_animation_prefetches_loop_source_when_autoplay_is_enabled', 0, () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, animationMessage(82, 5, 920, 921));
      const sourceRequested = b.sent.some((json: string): boolean => {
        const request = JSON.parse(json) as TdObject;
        return request['@type'] === 'downloadFile' && request['file_id'] === 920;
      });
      expect(store.getMessages()[0].isAnimation).assertTrue();
      expect(sourceRequested).assertTrue();
    });
    it('voice_listened_update_preserves_downloaded_file', 0, () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, voiceMessage(83, 5, 930, false));
      const local: TdObject = { '@type': 'localFile' };
      local['is_downloading_completed'] = true;
      local['path'] = '/data/voice.ogg';
      local['downloaded_size'] = 1000;
      const file: TdObject = { '@type': 'file' };
      file['id'] = 930;
      file['size'] = 1000;
      file['local'] = local;
      const fileUpdate: TdObject = { '@type': 'updateFile' };
      fileUpdate['file'] = file;
      b.onReceive(JSON.stringify(fileUpdate));
      expect(store.getMessages()[0].videoPath).assertEqual('/data/voice.ogg');

      store.markVoiceListened(83);
      expect(store.getMessages()[0].voiceListened).assertTrue();
      const opened: boolean = b.sent.some((json: string): boolean => {
        const request = JSON.parse(json) as TdObject;
        return request['@type'] === 'openMessageContent' && request['message_id'] === 83;
      });
      expect(opened).assertTrue();

      const updated: TdObject = voiceMessage(83, 5, 930, true)['content'] as TdObject;
      const contentUpdate: TdObject = { '@type': 'updateMessageContent' };
      contentUpdate['chat_id'] = 5;
      contentUpdate['message_id'] = 83;
      contentUpdate['new_content'] = updated;
      b.onReceive(JSON.stringify(contentUpdate));
      expect(store.getMessages()[0].voiceListened).assertTrue();
      expect(store.getMessages()[0].videoPath).assertEqual('/data/voice.ogg');
      expect(store.getMessages()[0].videoProgress).assertEqual(100);
    });
    it('sticker_source_is_requested_once_and_not_stormed', 0, () => {
      // issue #68 的回归位：贴纸源文件请求要去重，不能每次 requestPhotos 都
      // 重发一次（那是另一个方向的病：请求风暴）。真正的修复是超过 8s 的
      // 限速重发，时间相关那半没法在宿主测里等，这里钉住的是"短时间内只发
      // 一次"这一半。
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, tgsStickerMessage(90, 5, 960, 961));
      expect(store.getMessages()[0].contentType).assertEqual('sticker');
      expect(downloadCount(b, 960)).assertEqual(1);
      // 再来一条消息会再跑一遍 requestPhotos：贴纸不该被重新请求。
      pushNewMessage(b, textMessage(91, 5, false, 'hi'));
      expect(downloadCount(b, 960)).assertEqual(1);
    });

    it('audio_prefetches_cover_and_downloads_source_on_demand', 0, () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, audioMessage(84, 5, 940, 941));
      expect(store.getMessages()[0].contentType).assertEqual('audio');
      expect(store.getMessages()[0].audioTitle).assertEqual('Track');
      expect(store.getMessages()[0].audioPerformer).assertEqual('Artist');
      const coverRequested: boolean = b.sent.some((json: string): boolean => {
        const request = JSON.parse(json) as TdObject;
        return request['@type'] === 'downloadFile' && request['file_id'] === 941;
      });
      const sourceRequestedBeforeTap: boolean = b.sent.some((json: string): boolean => {
        const request = JSON.parse(json) as TdObject;
        return request['@type'] === 'downloadFile' && request['file_id'] === 940;
      });
      expect(coverRequested).assertTrue();
      expect(sourceRequestedBeforeTap).assertFalse();

      store.requestVideoDownload(84);
      expect(store.getMessages()[0].mediaDownloadActive).assertTrue();
      const sourceRequestedAfterTap: boolean = b.sent.some((json: string): boolean => {
        const request = JSON.parse(json) as TdObject;
        return request['@type'] === 'downloadFile' && request['file_id'] === 940;
      });
      expect(sourceRequestedAfterTap).assertTrue();

      const progressLocal: TdObject = { '@type': 'localFile' };
      progressLocal['is_downloading_completed'] = false;
      progressLocal['is_downloading_active'] = true;
      progressLocal['downloaded_size'] = 400;
      const progressFile: TdObject = { '@type': 'file' };
      progressFile['id'] = 940;
      progressFile['size'] = 1000;
      progressFile['local'] = progressLocal;
      const progressUpdate: TdObject = { '@type': 'updateFile' };
      progressUpdate['file'] = progressFile;
      b.onReceive(JSON.stringify(progressUpdate));
      expect(store.getMessages()[0].videoProgress).assertEqual(40);
      expect(store.getMessages()[0].mediaDownloadActive).assertTrue();

      const completedLocal: TdObject = { '@type': 'localFile' };
      completedLocal['is_downloading_completed'] = true;
      completedLocal['path'] = '/data/track.mp3';
      completedLocal['downloaded_size'] = 1000;
      const completedFile: TdObject = { '@type': 'file' };
      completedFile['id'] = 940;
      completedFile['size'] = 1000;
      completedFile['local'] = completedLocal;
      const completedUpdate: TdObject = { '@type': 'updateFile' };
      completedUpdate['file'] = completedFile;
      b.onReceive(JSON.stringify(completedUpdate));
      expect(store.getMessages()[0].videoPath).assertEqual('/data/track.mp3');
      expect(store.getMessages()[0].videoProgress).assertEqual(100);
      expect(store.getMessages()[0].mediaDownloadActive).assertFalse();
    });
    it('document_hydrates_cached_file_and_remote_file_stays_on_demand', 0, () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, documentMessage(85, 5, 950, '/data/guide.pdf'));
      const cached: MessageEntry = store.getMessages()[0];
      expect(cached.contentType).assertEqual('file');
      expect(cached.videoFileName).assertEqual('guide.pdf');
      expect(cached.videoMimeType).assertEqual('application/pdf');
      expect(cached.videoPath).assertEqual('/data/guide.pdf');
      expect(cached.videoProgress).assertEqual(100);

      pushNewMessage(b, documentMessage(86, 5, 951));
      const downloadedBeforeTap: boolean = b.sent.some((json: string): boolean => {
        const request = JSON.parse(json) as TdObject;
        return (request['@type'] === 'downloadFile' ||
          request['@type'] === 'addFileToDownloads') && request['file_id'] === 951;
      });
      expect(downloadedBeforeTap).assertFalse();
      store.requestVideoDownload(86, true);
      const registeredAfterTap: boolean = b.sent.some((json: string): boolean => {
        const request = JSON.parse(json) as TdObject;
        return request['@type'] === 'addFileToDownloads' &&
          request['file_id'] === 951 &&
          request['message_id'] === 86;
      });
      expect(registeredAfterTap).assertTrue();
      expect(store.getMessages()[1].mediaDownloadActive).assertTrue();
    });
    // 播放用的下载必须能停。曾经点开看一眼就等于永久注册进 TDLib 的下载管理
    // 器 + 永久豁免可见窗口取消，回到列表页视频还在后台跑。
    it('playback_download_is_cancelled_when_playback_is_released', 0, () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, videoMessage(200, 5, 960, 961));
      store.requestVideoForPlayback(200);

      // 为播放而下 => downloadFile，不进下载管理器
      const managed: boolean = b.sent.some((json: string): boolean => {
        const request = JSON.parse(json) as TdObject;
        return request['@type'] === 'addFileToDownloads' && request['file_id'] === 960;
      });
      expect(managed).assertFalse();
      const started: boolean = b.sent.some((json: string): boolean => {
        const request = JSON.parse(json) as TdObject;
        return request['@type'] === 'downloadFile' && request['file_id'] === 960;
      });
      expect(started).assertTrue();
      expect(store.getMessages()[0].mediaDownloadActive).assertTrue();

      store.releaseVideoPlayback(200);
      const cancelled: boolean = b.sent.some((json: string): boolean => {
        const request = JSON.parse(json) as TdObject;
        return request['@type'] === 'cancelDownloadFile' && request['file_id'] === 960;
      });
      expect(cancelled).assertTrue();
      expect(store.getMessages()[0].mediaDownloadActive).assertFalse();
      expect(store.getMessages()[0].videoProgress).assertEqual(0);
    });
    // 反过来：用户明确"保存/下载"的文件进了下载管理器，看完了不该顺手取消。
    it('managed_download_survives_playback_release', 0, () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, videoMessage(201, 5, 970, 971));
      store.requestVideoDownload(201, true);
      store.releaseVideoPlayback(201);
      const cancelled: boolean = b.sent.some((json: string): boolean => {
        const request = JSON.parse(json) as TdObject;
        return request['@type'] === 'cancelDownloadFile' && request['file_id'] === 970;
      });
      expect(cancelled).assertFalse();
      expect(store.getMessages()[0].mediaDownloadActive).assertTrue();
    });
    // 已经下完的不该被"看完了"清掉本地路径。
    it('completed_download_is_untouched_by_playback_release', 0, () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, videoMessage(202, 5, 980, 981));
      store.requestVideoForPlayback(202);
      const local: TdObject = { '@type': 'localFile' };
      local['is_downloading_completed'] = true;
      local['path'] = '/data/done.mp4';
      local['downloaded_size'] = 1000;
      const file: TdObject = { '@type': 'file' };
      file['id'] = 980;
      file['size'] = 1000;
      file['local'] = local;
      const update: TdObject = { '@type': 'updateFile' };
      update['file'] = file;
      b.onReceive(JSON.stringify(update));
      expect(store.getMessages()[0].videoPath).assertEqual('/data/done.mp4');

      store.releaseVideoPlayback(202);
      const cancelled: boolean = b.sent.some((json: string): boolean => {
        const request = JSON.parse(json) as TdObject;
        return request['@type'] === 'cancelDownloadFile' && request['file_id'] === 980;
      });
      expect(cancelled).assertFalse();
      expect(store.getMessages()[0].videoPath).assertEqual('/data/done.mp4');
    });
    it('poll_vote_is_deduplicated_and_update_poll_refreshes_results', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, pollMessage(87, 5));
      let completed = false;
      store.votePoll(87, [1], (ok: boolean): void => { completed = ok; });
      store.votePoll(87, [0], (): void => {});
      const voteRequests: TdObject[] = b.sent
        .map((json: string): TdObject => JSON.parse(json) as TdObject)
        .filter((request: TdObject): boolean => request['@type'] === 'setPollAnswer');
      expect(voteRequests.length).assertEqual(1);
      expect((voteRequests[0]['option_ids'] as number[])[0]).assertEqual(1);
      expect(store.getMessages()[0].pollVotePending).assertTrue();

      // TDLib can publish an intermediate updatePoll with is_being_chosen
      // before setPollAnswer resolves. Keep that option visibly pending and
      // block a second answer until the authoritative result arrives.
      const pendingPoll = pollObject();
      const pendingOptions = pendingPoll['options'] as TdObject[];
      pendingOptions[1]['is_being_chosen'] = true;
      const pendingUpdate: TdObject = { '@type': 'updatePoll' };
      pendingUpdate['poll'] = pendingPoll;
      b.onReceive(JSON.stringify(pendingUpdate));
      expect(store.getMessages()[0].pollVotePending).assertTrue();
      expect(store.getMessages()[0].pollOptions[1].isBeingChosen).assertTrue();

      const ok: TdObject = { '@type': 'ok' };
      ok['@extra'] = voteRequests[0]['@extra'];
      b.onReceive(JSON.stringify(ok));
      await new Promise<void>((resolve: (value: undefined) => void) =>
        setTimeout(() => resolve(undefined), 0));
      expect(completed).assertTrue();
      expect(store.getMessages()[0].pollVotePending).assertFalse();
      expect(store.getMessages()[0].pollOptions[1].isChosen).assertTrue();

      const update: TdObject = { '@type': 'updatePoll' };
      update['poll'] = pollObject(1, 4);
      b.onReceive(JSON.stringify(update));
      expect(store.getMessages()[0].pollTotalVoterCount).assertEqual(4);
      expect(store.getMessages()[0].pollOptions[1].votePercentage).assertEqual(100);
      expect(store.getMessages()[0].pollOptions[1].isChosen).assertTrue();
    });
    it('poll_member_restriction_rolls_back_and_explains_subscriber_rule', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, pollMessage(88, 5));
      let callbackError = '';
      store.votePoll(88, [0], (_ok: boolean, error: string): void => {
        callbackError = error;
      });
      expect(store.getMessages()[0].pollVotePending).assertTrue();
      feedRequestError(b, 'setPollAnswer', 406, 'POLL_MEMBER_RESTRICTED');
      await new Promise<void>((resolve: (value: undefined) => void) =>
        setTimeout(() => resolve(undefined), 0));
      const updated = store.getMessages()[0];
      expect(updated.pollVotePending).assertFalse();
      expect(updated.pollOptions[0].isChosen).assertFalse();
      expect(updated.pollVoteError).assertEqual(
        'ms_poll_subscribers_only'
      );
      expect(callbackError).assertEqual(updated.pollVoteError);
    });
    it('send_optimistically_adds_and_requests', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      const before = b.sent.length;
      store.send('hello');
      await allowSendChecks(b);
      const sentTypes = b.sent.slice(before).map((s: string) => (JSON.parse(s) as TdObject)['@type']);
      expect(sentTypes.includes('sendMessage')).assertTrue();
    });
    it('edit_text_sends_request_and_applies_result', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      const original = textMessage(90, 5, true, 'old text');
      feedHistory(b, [original]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      const before = b.sent.length;
      const pending = store.editTextAsync(90, 'new text');
      await Promise.resolve(); // formatted text preparation is async before the native edit request
      const sent = b.sent.slice(before)
        .map((s: string): TdObject => JSON.parse(s) as TdObject)
        .find((o: TdObject): boolean => o['@type'] === 'editMessageText');
      expect(sent !== undefined).assertTrue();
      expect(sent?.['message_id'] as number).assertEqual(90);
      const edited = textMessage(90, 5, true, 'new text');
      edited['edit_date'] = 200;
      edited['@extra'] = (sent?.['@extra'] as string | undefined) ?? '';
      b.onReceive(JSON.stringify(edited));
      await pending;
      expect(store.getMessages()[0].text).assertEqual('new text');
      expect(store.getMessages()[0].editDate).assertEqual(200);
    });
    it('edit_caption_sends_request_and_applies_result', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [videoMessage(91, 5, 300, 301)]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      const before = b.sent.length;
      const pending = store.editCaptionAsync(91, 'new caption');
      await Promise.resolve(); // formatted caption preparation is async
      const sent = b.sent.slice(before)
        .map((s: string): TdObject => JSON.parse(s) as TdObject)
        .find((o: TdObject): boolean => o['@type'] === 'editMessageCaption');
      expect(sent !== undefined).assertTrue();
      expect(sent?.['message_id'] as number).assertEqual(91);
      const edited = videoMessage(91, 5, 300, 301);
      const cap: TdObject = { '@type': 'formattedText' }; cap['text'] = 'new caption';
      (edited['content'] as TdObject)['caption'] = cap;
      edited['edit_date'] = 300;
      edited['@extra'] = (sent?.['@extra'] as string | undefined) ?? '';
      b.onReceive(JSON.stringify(edited));
      await pending;
      expect(store.getMessages()[0].text).assertEqual('new caption');
    });
    it('send_poll_regular_and_quiz', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      store.sendPoll('喝什么', ['茶', '咖啡'], true, false, 0);
      await allowSendChecks(b);
      let req = b.sent.map((json: string): TdObject => JSON.parse(json) as TdObject)
        .filter((o: TdObject): boolean => o['@type'] === 'sendMessage').pop();
      expect(req !== undefined).assertTrue();
      let content = req!['input_message_content'] as TdObject;
      expect(content['@type']).assertEqual('inputMessagePoll');
      expect(((content['question'] as TdObject)['text'] as string)).assertEqual('喝什么');
      // options 每项是 inputPollOption { text: FormattedText }，不是裸 formattedText。
      expect((content['options'] as TdObject[])
        .map((o: TdObject): string => ((o['text'] as TdObject)['text'] as string | undefined) ?? '')
        .join(','))
        .assertEqual('茶,咖啡');
      expect((content['options'] as TdObject[])[0]['@type']).assertEqual('inputPollOption');
      expect(content['is_anonymous']).assertEqual(true);
      // 输入侧的投票类型是 InputPollType 的实现（inputPollType*），不是输出侧
      // 的 PollType（pollType*）——两套类名各自独立，传错会被 TDLib 当未知类拒。
      expect((content['type'] as TdObject)['@type']).assertEqual('inputPollTypeRegular');
      store.sendPoll('1+1=?', ['2', '3'], false, true, 0);
      await allowSendChecks(b);
      req = b.sent.map((json: string): TdObject => JSON.parse(json) as TdObject)
        .filter((o: TdObject): boolean => o['@type'] === 'sendMessage').pop();
      content = req!['input_message_content'] as TdObject;
      const quizType = content['type'] as TdObject;
      expect(quizType['@type']).assertEqual('inputPollTypeQuiz');
      // 只有复数形式；单数 correct_option_id 在 1.8.65 里已不存在。
      expect(JSON.stringify(quizType['correct_option_ids'])).assertEqual('[0]');
      expect(content['is_anonymous']).assertEqual(false);
    });
    it('send_location_contact_audio_dice', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      const lastContent = (): TdObject => {
        const req = b.sent.map((json: string): TdObject => JSON.parse(json) as TdObject)
          .filter((o: TdObject): boolean => o['@type'] === 'sendMessage').pop();
        return req!['input_message_content'] as TdObject;
      };
      store.sendLocation(31.23, 121.47);
      await allowSendChecks(b);
      let content = lastContent();
      expect(content['@type']).assertEqual('inputMessageLocation');
      const location = content['location'] as TdObject;
      expect(location['latitude']).assertEqual(31.23);
      expect(location['longitude']).assertEqual(121.47);
      store.sendContact('8613800138000', '张', '三', 42);
      await allowSendChecks(b);
      content = lastContent();
      expect(content['@type']).assertEqual('inputMessageContact');
      const contact = content['contact'] as TdObject;
      expect(contact['phone_number']).assertEqual('8613800138000');
      expect(contact['first_name']).assertEqual('张');
      expect(contact['user_id']).assertEqual(42);
      store.sendAudio('/cache/a.mp3', '好歌');
      await allowSendChecks(b);
      content = lastContent();
      expect(content['@type']).assertEqual('inputMessageAudio');
      // 新版 td_api：audio 字段是 inputAudio 包装，内部才是 InputFile。
      const audioWrapper = content['audio'] as TdObject;
      expect(audioWrapper['@type']).assertEqual('inputAudio');
      expect(((audioWrapper['audio'] as TdObject)['path'] as string)).assertEqual('/cache/a.mp3');
      expect(((content['caption'] as TdObject)['text'] as string)).assertEqual('好歌');
      store.sendDice('🎯');
      await allowSendChecks(b);
      content = lastContent();
      expect(content['@type']).assertEqual('inputMessageDice');
      expect(content['emoji']).assertEqual('🎯');
    });
    // TDLib 1.8.71+ 中 video_note 使用 inputVideoNote 包装对象承载 file/duration/length。
    it('send_video_note_uses_input_video_note_wrapper_with_duration_and_length', 0, async () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      store.sendVideoNote('/cache/videonote_1.mp4', 12, 480);
      await allowSendChecks(b);
      const req = b.sent.map((json: string): TdObject => JSON.parse(json) as TdObject)
        .filter((o: TdObject): boolean => o['@type'] === 'sendMessage').pop();
      const content = req!['input_message_content'] as TdObject;
      expect(content['@type']).assertEqual('inputMessageVideoNote');
      const wrapper = content['video_note'] as TdObject;
      expect(wrapper['@type']).assertEqual('inputVideoNote');
      expect(wrapper['duration']).assertEqual(12);
      expect(wrapper['length']).assertEqual(480);
      const file = wrapper['video_note'] as TdObject;
      expect(file['@type']).assertEqual('inputFileLocal');
      expect(file['path'] as string).assertEqual('/cache/videonote_1.mp4');
      expect(req!['chat_id']).assertEqual(5);
    });
    it('live 到达的照片只下缩略图，不下高清', 0, () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, photoMessage(87, 5, 951, 952));
      const fullRequested = b.sent.some((json: string): boolean => {
        const request = JSON.parse(json) as TdObject;
        return request['@type'] === 'downloadFile' && request['file_id'] === 952;
      });
      expect(fullRequested).assertFalse();
      const thumbRequested = b.sent.some((json: string): boolean => {
        const request = JSON.parse(json) as TdObject;
        return request['@type'] === 'downloadFile' && request['file_id'] === 951;
      });
      expect(thumbRequested).assertTrue();
    });
    // I-1 回归：窗口内有多张带 photoFullFileId 的照片同时到达时（模拟查看
    // 器打开期间又收到新消息触发 requestPhotos 的场景），store 不该对任何
    // 一张发起高清下载——高清下载完全交给查看器自己对当前图驱动。
    it('窗口内多张照片同时在场，不对任何一张自动发起高清下载', 0, () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, photoMessage(90, 5, 961, 962));
      pushNewMessage(b, photoMessage(91, 5, 963, 964));
      pushNewMessage(b, photoMessage(92, 5, 965, 966));
      const fullIds = [962, 964, 966];
      for (const fullId of fullIds) {
        const fullRequested = b.sent.some((json: string): boolean => {
          const request = JSON.parse(json) as TdObject;
          return request['@type'] === 'downloadFile' && request['file_id'] === fullId;
        });
        expect(fullRequested).assertFalse();
      }
    });
    it('live 到达的视频不再自动整文件下载', 0, () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      pushNewMessage(b, videoMessage(88, 5, 2002, 2003));
      const videoDownloaded = b.sent.some((json: string): boolean => {
        const request = JSON.parse(json) as TdObject;
        return request['@type'] === 'downloadFile' && request['file_id'] === 2002;
      });
      expect(videoDownloaded).assertFalse();
    });
    it('close_unsubscribes', 0, () => {
      const arr = setup(5); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      store.close();
      pushNewMessage(b, textMessage(70, 5, false, 'z'));
      expect(store.getMessages().length).assertEqual(0);
      const types = b.sent.map((s: string) => (JSON.parse(s) as TdObject)['@type']);
      expect(types.includes('closeChat')).assertTrue();
    });
    it('channel_direct_message_send_is_scoped_to_the_selected_sender', 0, async () => {
      const b = new FakeBridge();
      const c = new TdClient(b);
      const store = new MessageStore(c, new UserStore(c), -1005, 0, 30, 0, 77);
      c.start();
      store.send('hello');
      await allowSendChecks(b);
      const request = b.sent.map((json: string): TdObject => JSON.parse(json) as TdObject)
        .find((item: TdObject): boolean => item['@type'] === 'sendMessage');
      expect(request !== undefined).assertTrue();
      const topic = request!['topic_id'] as TdObject;
      expect(topic['@type']).assertEqual('messageTopicDirectMessages');
      expect(topic['direct_messages_chat_topic_id']).assertEqual(77);
    });
    // ── 发送超时后去尾部对账 ─────────────────────────────────────────────
    //
    // 'request timeout' 是 TdClient 自己的定时器判的，不是 TDLib 的答复：消息多半
    // 已经发到服务器了，只是应答没在窗口内回来（切后台冻结是最常见的成因）。
    // 这时 sendAsync 的 .then 没跑过 ⇒ upsert 没执行 ⇒ 窗口里没有那条气泡，
    // 用户看到的就是「我自己发的消息看不到，退出再进就有了」。重取一次最新页，
    // 把「退出再进」就地做掉。
    it('send_timeout_refetches_the_newest_page', 0, async () => {
      const arr = setup(7); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 7);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(100, 7, false, 'hi')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      const before: number = requestCount(b, 'getChatHistory');
      store.send('hello');
      await allowSendChecks(b);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedRequestError(b, 'sendMessage', -1, 'request timeout');
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(requestCount(b, 'getChatHistory')).assertEqual(before + 1);
    });

    it('send_rejected_by_tdlib_does_not_refetch', 0, async () => {
      // TDLib 明确答复"不行"（正数错误码）时消息**没有**发出去，重取最新页
      // 既救不回什么，还会平白搅动视口。只有我们自己判的超时才对账。
      const arr = setup(8); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 8);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [textMessage(100, 8, false, 'hi')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      const before: number = requestCount(b, 'getChatHistory');
      store.send('hello');
      await allowSendChecks(b);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedRequestError(b, 'sendMessage', 400, 'CHAT_WRITE_FORBIDDEN');
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(requestCount(b, 'getChatHistory')).assertEqual(before);
    });

    it('置顶消息未读时亮起，全部读完后消失且不影响未读分隔线', 0, async () => {
      const arr = setup(9); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      let notifyCount: number = 0;
      store.subscribePinned((): void => { notifyCount++; });
      store.open();

      let chatExtra = '';
      let searchExtra = '';
      for (const s of b.sent) {
        const o = JSON.parse(s) as TdObject;
        if (o['@type'] === 'getChat') { chatExtra = extraOf(s); }
        if (o['@type'] === 'searchChatMessages') { searchExtra = extraOf(s); }
      }
      const chat: TdObject = { '@type': 'chat' };
      chat['id'] = 9;
      chat['last_read_inbox_message_id'] = 100;
      chat['unread_count'] = 2;
      chat['@extra'] = chatExtra;
      b.onReceive(JSON.stringify(chat));

      const pinsRes: TdObject = { '@type': 'foundChatMessages' };
      pinsRes['total_count'] = 3;
      pinsRes['messages'] = [
        textMessage(250, 9, true, '我发的置顶'),
        textMessage(200, 9, false, '最新置顶'),
        textMessage(150, 9, false, '较旧未读置顶')
      ];
      pinsRes['@extra'] = searchExtra;
      b.onReceive(JSON.stringify(pinsRes));
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      feedHistory(b, [
        textMessage(200, 9, false, '最新置顶'),
        textMessage(150, 9, false, '较旧未读置顶'),
        textMessage(100, 9, false, '已读消息')
      ]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));

      expect(store.getHasUnreadPinned()).assertTrue();
      expect(store.getFirstUnreadId()).assertEqual(150);

      // 只读完较旧那条未读置顶（150），更新的 200 仍未读 → 点保持亮着
      const beforeFirstRead: number = notifyCount;
      store.markViewed(150);
      let viewExtra = '';
      for (const s of b.sent) {
        const o = JSON.parse(s) as TdObject;
        if (o['@type'] === 'viewMessages') { viewExtra = extraOf(s); }
      }
      const ok1: TdObject = { '@type': 'ok' }; ok1['@extra'] = viewExtra;
      b.onReceive(JSON.stringify(ok1));
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.getHasUnreadPinned()).assertTrue();
      expect(notifyCount).assertEqual(beforeFirstRead);

      // 读完最新置顶（200）→ 点消失，同时首次未读锚点保持在 150 不动
      store.markViewed(200);
      for (const s of b.sent) {
        const o = JSON.parse(s) as TdObject;
        if (o['@type'] === 'viewMessages') { viewExtra = extraOf(s); }
      }
      const ok2: TdObject = { '@type': 'ok' }; ok2['@extra'] = viewExtra;
      b.onReceive(JSON.stringify(ok2));
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.getHasUnreadPinned()).assertFalse();
      expect(notifyCount > beforeFirstRead).assertTrue();
      expect(store.getFirstUnreadId()).assertEqual(150);
    });

    it('跨设备 updateChatReadInbox 读完置顶后红点立刻消失', 0, async () => {
      const arr = setup(10); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      let chatExtra = '';
      let searchExtra = '';
      for (const s of b.sent) {
        const o = JSON.parse(s) as TdObject;
        if (o['@type'] === 'getChat') { chatExtra = extraOf(s); }
        if (o['@type'] === 'searchChatMessages') { searchExtra = extraOf(s); }
      }
      const chat: TdObject = { '@type': 'chat' };
      chat['id'] = 10;
      chat['last_read_inbox_message_id'] = 100;
      chat['unread_count'] = 1;
      chat['@extra'] = chatExtra;
      b.onReceive(JSON.stringify(chat));

      const pinsRes: TdObject = { '@type': 'foundChatMessages' };
      pinsRes['total_count'] = 1;
      pinsRes['messages'] = [textMessage(180, 10, false, '未读置顶')];
      pinsRes['@extra'] = searchExtra;
      b.onReceive(JSON.stringify(pinsRes));
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(store.getHasUnreadPinned()).assertTrue();

      const readUpdate: TdObject = { '@type': 'updateChatReadInbox' };
      readUpdate['chat_id'] = 10;
      readUpdate['last_read_inbox_message_id'] = 180;
      readUpdate['unread_count'] = 0;
      b.onReceive(JSON.stringify(readUpdate));
      expect(store.getHasUnreadPinned()).assertFalse();
    });

    it('视口内缩略图以更高优先级排在缓冲区与视口中心优先下，且忽略窗外老消息', 0, async () => {
      transferCoordinator.reset();
      const arr = setup(5, 30); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      // Set viewport before history lands: visible [12..17], padded buffer [10..20], off-screen [1..9].
      store.setMediaWindow(10, 20, 12, 17);
      const msgs: TdObject[] = [];
      for (let id = 1; id <= 25; id++) {
        msgs.push(photoMessage(id, 5, 1000 + id * 10, 2000 + id * 10));
      }
      feedHistory(b, msgs);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      const dls = b.sent.map((j: string): TdObject => JSON.parse(j) as TdObject)
        .filter((req: TdObject): boolean => req['@type'] === 'downloadFile');
      expect(dls.length).assertEqual(6);
      // Visible center of [12..17] is 14 -> visible photos 12..17 all have priority 20 and precede buffer/off-screen.
      for (const req of dls) {
        const fid: number = req['file_id'] as number;
        const msgId: number = (fid - 1000) / 10;
        expect(msgId >= 12 && msgId <= 17).assertTrue();
        expect(req['priority']).assertEqual(VISIBLE_THUMBNAIL_PRIORITY);
      }
      expect(transferCoordinator.isViewportBusy()).assertTrue();
      store.close();
      transferCoordinator.reset();
    });

    it('滑出窗口的在途缩略图立即取消释放槽位，滑回时不命中 8 秒冷却', 0, async () => {
      transferCoordinator.reset();
      const arr = setup(5, 30); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      store.setMediaWindow(1, 6, 1, 6);
      const msgs: TdObject[] = [];
      for (let id = 1; id <= 20; id++) {
        msgs.push(photoMessage(id, 5, 1000 + id * 10, 2000 + id * 10));
      }
      feedHistory(b, msgs);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(downloadCount(b, 1010)).assertEqual(1);
      // Scroll away to [15..20] -> all 6 stale in-flight [1..6] must cancel and new viewport starts immediately.
      store.setMediaWindow(15, 20, 15, 20);
      const cancels: number[] = b.sent.map((j: string): TdObject => JSON.parse(j) as TdObject)
        .filter((req: TdObject): boolean => req['@type'] === 'cancelDownloadFile')
        .map((req: TdObject): number => req['file_id'] as number);
      expect(cancels.includes(1010) && cancels.includes(1060)).assertTrue();
      expect(downloadCount(b, 1150)).assertEqual(1);
      // Scroll right back to [1..6] -> must immediately re-request without 8s cooldown!
      store.setMediaWindow(1, 6, 1, 6);
      expect(downloadCount(b, 1010)).assertEqual(2);
      store.close();
      transferCoordinator.reset();
    });

    it('真正在屏的新缩略图立即抢占缓冲区占满的 6 个在途槽位', 0, async () => {
      transferCoordinator.reset();
      const arr = setup(5, 30); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      // Initially only padded buffer [1..6] (plus empty range for visible [25..26]): 6 slots filled by buffer priority 16.
      store.setMediaWindow(1, 26, 25, 26);
      const msgs: TdObject[] = [];
      for (let id = 1; id <= 6; id++) {
        msgs.push(photoMessage(id, 5, 1000 + id * 10, 2000 + id * 10));
      }
      feedHistory(b, msgs);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      const initialFirst = JSON.parse(b.sent.find((j: string): boolean =>
        (JSON.parse(j) as TdObject)['@type'] === 'downloadFile')!) as TdObject;
      expect(initialFirst['priority']).assertEqual(THUMBNAIL_PRIORITY);
      expect(transferCoordinator.isViewportBusy()).assertFalse();

      // Now a live visible photo (id=25) arrives inside the viewport while all 6 buffer slots are busy!
      pushNewMessage(b, photoMessage(25, 5, 1250, 2250));
      expect(downloadCount(b, 1250)).assertEqual(1);
      const cancels: TdObject[] = b.sent.map((j: string): TdObject => JSON.parse(j) as TdObject)
        .filter((req: TdObject): boolean => req['@type'] === 'cancelDownloadFile');
      expect(cancels.length >= 1).assertTrue();
      expect(transferCoordinator.isViewportBusy()).assertTrue();
      store.close();
      transferCoordinator.reset();
    });

    it('缩略图支持弱网降为 3 并发且多 DC 下绕过已饱和 DC', 0, async () => {
      transferCoordinator.reset();
      resetFileDcHints();
      const now: number = Date.now();
      transferCoordinator.downloadSpeed.recordFileBytes(777, 0, now - 1000);
      transferCoordinator.downloadSpeed.recordFileBytes(777, 100 * 1024, now);
      const arr = setup(6, 30); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 6);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      store.setMediaWindow(1, 10, 1, 10);
      const msgs: TdObject[] = [];
      for (let id = 1; id <= 8; id++) {
        setFileDcHint(1000 + id * 10, id <= 6 ? 1 : 2);
        msgs.push(photoMessage(id, 6, 1000 + id * 10, 2000 + id * 10));
      }
      feedHistory(b, msgs);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      const dlsSlow = b.sent.map((j: string): TdObject => JSON.parse(j) as TdObject)
        .filter((req: TdObject): boolean => req['@type'] === 'downloadFile')
        .map((req: TdObject): number => req['file_id'] as number);
      // Slow network: maxActive = 3, perDc = 2 -> first 2 from DC 1 (e.g. 1050/1060 near center) + 3rd jumps to DC 2 (1070 or 1080)
      expect(dlsSlow.length).assertEqual(3);
      expect(dlsSlow.some((fid: number): boolean => fid === 1070 || fid === 1080)).assertTrue();
      store.close();
      transferCoordinator.reset();
      resetFileDcHints();
    });

    it('全屏预览开启时冻结气泡缩略图派发并让出非焦点在途槽位，退出后自动恢复', 0, async () => {
      transferCoordinator.reset();
      const arr = setup(7, 30); const b = arr[0] as FakeBridge; const store = arr[1] as MessageStore;
      store.open();
      try {
        feedChat(b, 7);
        await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
        store.setMediaWindow(1, 4, 1, 4);
        const msgs: TdObject[] = [];
        for (let id = 1; id <= 4; id++) {
          msgs.push(photoMessage(id, 7, 1000 + id * 10, 2000 + id * 10));
        }
        feedHistory(b, msgs);
        await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
        expect(downloadCount(b, 1010)).assertEqual(1);
        expect(downloadCount(b, 1020)).assertEqual(1);

        // Focus file 1020 -> non-focused 1010..1040 except 1020 are evicted & requeued; 1020 stays untouched.
        transferCoordinator.beginFullscreenFocus('viewer', 1020);
        const cancels: number[] = b.sent.map((j: string): TdObject => JSON.parse(j) as TdObject)
          .filter((req: TdObject): boolean => req['@type'] === 'cancelDownloadFile')
          .map((req: TdObject): number => req['file_id'] as number);
        expect(cancels.includes(1010)).assertTrue();
        expect(cancels.includes(1020)).assertFalse();

        // New bubble photo arriving while viewer is focused must NOT trigger downloadFile yet.
        pushNewMessage(b, photoMessage(8, 7, 1080, 2080));
        expect(downloadCount(b, 1080)).assertEqual(0);

        // Ending fullscreen focus immediately resumes both new (1080) and evicted/requeued (1010) bubble thumbs.
        transferCoordinator.endFullscreenFocus('viewer');
        expect(downloadCount(b, 1080)).assertEqual(1);
        expect(downloadCount(b, 1010)).assertEqual(2);
      } finally {
        store.close();
        transferCoordinator.reset();
      }
    });

    it('同会话多实例共用 openChat 租约：一个挂起或关闭不会提前发 closeChat', 0, () => {
      const b = new FakeBridge();
      const c = new TdClient(b);
      const u = new UserStore(c);
      c.start();
      const primary = new MessageStore(c, u, 88, 0, 30);
      const liveFollower = new MessageStore(c, u, 88, 0, 30);
      openedStores.push(primary, liveFollower);

      primary.open();
      expect(requestCount(b, 'openChat')).assertEqual(1);
      expect(requestCount(b, 'closeChat')).assertEqual(0);

      // 直播互动以 passive + alwaysLatest 打开同一会话：共享引用计数，不重复发 openChat
      liveFollower.open(undefined, true, false, true);
      expect(requestCount(b, 'openChat')).assertEqual(1);
      expect(requestCount(b, 'closeChat')).assertEqual(0);

      // 主会话退到后台挂起 openChat：直播互动仍持有租约，不应向 TDLib 发送 closeChat
      primary.suspendOpenChat();
      expect(requestCount(b, 'closeChat')).assertEqual(0);

      // 主会话彻底关闭后，租约仍为 1
      primary.close();
      expect(requestCount(b, 'closeChat')).assertEqual(0);

      // 最后一个持有者挂起后，引用计数归零，发出 closeChat；恢复后再发 openChat
      liveFollower.suspendOpenChat();
      expect(requestCount(b, 'closeChat')).assertEqual(1);
      liveFollower.resumeOpenChat();
      expect(requestCount(b, 'openChat')).assertEqual(2);

      liveFollower.close();
      expect(requestCount(b, 'closeChat')).assertEqual(2);
    });

    it('alwaysLatest 模式跳过未读旧锚点，持续接收实时新消息且支持 refreshLatest 追新', 0, async () => {
      const arr = setup(99, 30);
      const b = arr[0] as FakeBridge;
      const store = arr[1] as MessageStore;
      let latest: MessageEntry[] = [];
      store.subscribe((list: MessageEntry[]): void => { latest = list; });

      store.open(undefined, true, false, true);
      expect(requestCount(b, 'openChat')).assertEqual(1);

      // 模拟大量未读历史（正常会话页会定位到 last_read_inbox_message_id 导致 hasMoreNewer=true）
      let getChatExtra = '';
      for (const s of b.sent) {
        const o = JSON.parse(s) as TdObject;
        if (o['@type'] === 'getChat') { getChatExtra = extraOf(s); }
      }
      const chat: TdObject = { '@type': 'chat' };
      chat['id'] = 99;
      chat['unread_count'] = 250;
      chat['last_read_inbox_message_id'] = 1000;
      chat['@extra'] = getChatExtra;
      b.onReceive(JSON.stringify(chat));
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));

      const historyReqs = b.sent.map((j: string): TdObject => JSON.parse(j) as TdObject)
        .filter((req: TdObject): boolean => req['@type'] === 'getChatHistory');
      expect(historyReqs.length).assertEqual(1);
      expect(historyReqs[0]['from_message_id']).assertEqual(0);

      feedHistory(b, [textMessage(5002, 99, false, 'm2'), textMessage(5001, 99, false, 'm1')]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(ids(latest).join(',')).assertEqual('5001,5002');

      // 实时新消息必须直接追加，不能被 hasMoreNewer 丢弃
      pushNewMessage(b, textMessage(5003, 99, false, 'live'));
      expect(ids(store.getMessages()).join(',')).assertEqual('5001,5002,5003');

      // 重连后 refreshLatest 补拉最新一页并立刻通知订阅者
      const beforeRefresh: number = requestCount(b, 'getChatHistory');
      store.refreshLatest();
      expect(requestCount(b, 'getChatHistory')).assertEqual(beforeRefresh + 1);
      const latestReq = b.sent.map((j: string): TdObject => JSON.parse(j) as TdObject)
        .filter((req: TdObject): boolean => req['@type'] === 'getChatHistory').pop();
      expect(latestReq !== undefined && latestReq!['from_message_id'] === 0).assertTrue();
      feedHistory(b, [
        textMessage(5004, 99, false, 'after-reconnect'),
        textMessage(5003, 99, false, 'live')
      ]);
      await new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
      expect(ids(latest).join(',')).assertEqual('5001,5002,5003,5004');
    });
  });
}
