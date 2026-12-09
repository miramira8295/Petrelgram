import { afterEach, describe, it, expect } from '@ohos/hypium';
import { transferCoordinator } from '../main/ets/services/TransferCoordinator';
import { TdClient } from '../main/ets/tdkit/TdClient';
import { TdObject, TdBridge } from '../main/ets/tdkit/TdTypes';
import { UserStore } from '../main/ets/store/UserStore';
import { MessageStore } from '../main/ets/store/MessageStore';
import { MessageEntry, ReactionInfo, buildMessageEntry, reactionsFromInteraction } from '../main/ets/store/MessageEntry';
import {
  AvailableReactionSet, ReactionKey, customEmojiReactionKey, isCustomEmojiReactionKey,
  parseAvailableReactions, parseReactionKey, reactionDisplayLabel, reactionKeyFrom, reactionTypeOf
} from '../main/ets/util/reactions';
import { customEmojiThumbFileId } from '../main/ets/util/customEmojiThumbs';

class FakeBridge implements TdBridge {
  onReceive: (json: string) => void = (): void => {};
  sent: string[] = [];
  init(cb: (json: string) => void): void { this.onReceive = cb; }
  send(json: string): void { this.sent.push(json); }
}

const openedStores: MessageStore[] = [];
function setup(chatId: number): Array<Object> {
  const b = new FakeBridge();
  const c = new TdClient(b);
  const u = new UserStore(c);
  const store = new MessageStore(c, u, chatId, 0, 30);
  openedStores.push(store);
  c.start();
  return [b, store];
}

function extraOf(json: string): string {
  const o = JSON.parse(json) as TdObject;
  return (o['@extra'] as string | undefined) ?? '';
}

function feedChat(b: FakeBridge, chatId: number): void {
  let extra = '';
  for (const s of b.sent) {
    const o = JSON.parse(s) as TdObject;
    if (o['@type'] === 'getChat') { extra = extraOf(s); }
  }
  const chat: TdObject = { '@type': 'chat' };
  chat['id'] = chatId;
  chat['@extra'] = extra;
  b.onReceive(JSON.stringify(chat));
}

function feedHistory(b: FakeBridge, msgs: TdObject[]): void {
  let extra = '';
  for (const s of b.sent) {
    const o = JSON.parse(s) as TdObject;
    if (o['@type'] === 'getChatHistory') { extra = extraOf(s); }
  }
  const res: TdObject = { '@type': 'messages' };
  res['total_count'] = msgs.length;
  res['messages'] = msgs;
  res['@extra'] = extra;
  b.onReceive(JSON.stringify(res));
}

function tick(): Promise<void> {
  return new Promise<void>((r: (v: undefined) => void) => setTimeout(() => r(undefined), 0));
}

function textMessage(id: number, chatId: number, text: string): TdObject {
  const ft: TdObject = { '@type': 'formattedText' };
  ft['text'] = text;
  const content: TdObject = { '@type': 'messageText' };
  content['text'] = ft;
  const m: TdObject = { '@type': 'message' };
  m['id'] = id;
  m['chat_id'] = chatId;
  m['is_outgoing'] = false;
  m['date'] = 100;
  m['content'] = content;
  return m;
}

function customEmojiReactionUpdate(chatId: number, messageId: number, ceId: string): TdObject {
  const type: TdObject = { '@type': 'reactionTypeCustomEmoji' };
  type['custom_emoji_id'] = ceId;
  const reaction: TdObject = { '@type': 'messageReaction' };
  reaction['type'] = type;
  reaction['total_count'] = 3;
  reaction['is_chosen'] = true;
  const reactions: TdObject = { '@type': 'messageReactions' };
  reactions['reactions'] = [reaction];
  const ii: TdObject = { '@type': 'messageInteractionInfo' };
  ii['reactions'] = reactions;
  const u: TdObject = { '@type': 'updateMessageInteractionInfo' };
  u['chat_id'] = chatId;
  u['message_id'] = messageId;
  u['interaction_info'] = ii;
  return u;
}

function availableReactionOf(typeName: string, value: string): TdObject {
  const type: TdObject = { '@type': typeName };
  if (typeName === 'reactionTypeEmoji') {
    type['emoji'] = value;
  } else {
    type['custom_emoji_id'] = value;
  }
  const item: TdObject = { '@type': 'availableReaction' };
  item['type'] = type;
  item['needs_premium'] = false;
  return item;
}

function sentOfType(b: FakeBridge, type: string): TdObject[] {
  return b.sent.map((json: string): TdObject => JSON.parse(json) as TdObject)
    .filter((request: TdObject): boolean => request['@type'] === type);
}

function customEmojiEntity(offset: number, length: number, ceId: string): TdObject {
  const type: TdObject = { '@type': 'textEntityTypeCustomEmoji' };
  type['custom_emoji_id'] = ceId;
  const entity: TdObject = { '@type': 'textEntity' };
  entity['offset'] = offset;
  entity['length'] = length;
  entity['type'] = type;
  return entity;
}

function formattedTextOf(text: string, entities: TdObject[]): TdObject {
  const ft: TdObject = { '@type': 'formattedText' };
  ft['text'] = text;
  ft['entities'] = entities;
  return ft;
}

function checklistTaskOf(id: number, text: string, entities: TdObject[], completionDate: number): TdObject {
  const task: TdObject = { '@type': 'checklistTask' };
  task['id'] = id;
  task['text'] = formattedTextOf(text, entities);
  task['completion_date'] = completionDate;
  return task;
}

function checklistContentOf(title: TdObject, tasks: TdObject[]): TdObject {
  const list: TdObject = { '@type': 'checklist' };
  list['title'] = title;
  list['tasks'] = tasks;
  list['others_can_add_tasks'] = true;
  list['others_can_mark_tasks_as_done'] = true;
  const content: TdObject = { '@type': 'messageChecklist' };
  content['list'] = list;
  return content;
}

function checklistMessage(id: number, chatId: number, title: TdObject, tasks: TdObject[]): TdObject {
  const m: TdObject = { '@type': 'message' };
  m['id'] = id;
  m['chat_id'] = chatId;
  m['is_outgoing'] = false;
  m['date'] = 100;
  m['content'] = checklistContentOf(title, tasks);
  return m;
}

function replyCustomEmojiSticker(
  b: FakeBridge,
  ceId: string,
  fileId: number,
  path: string,
  needsRepainting: boolean,
  nonRasterThumbId: number = 0
): boolean {
  const requests: TdObject[] = sentOfType(b, 'getCustomEmojiStickers');
  let target: TdObject | undefined = undefined;
  for (const req of requests) {
    const ids = (req['custom_emoji_ids'] as string[] | undefined) ?? [];
    if (ids.includes(ceId)) {
      target = req;
    }
  }
  if (target === undefined) {
    return false;
  }
  const local: TdObject = { '@type': 'localFile' };
  local['path'] = path;
  local['is_downloading_completed'] = true;
  const file: TdObject = { '@type': 'file' };
  file['id'] = fileId;
  file['local'] = local;
  const fullType: TdObject = { '@type': 'stickerFullTypeCustomEmoji' };
  fullType['custom_emoji_id'] = ceId;
  fullType['needs_repainting'] = needsRepainting;
  const format: TdObject = { '@type': 'stickerFormatWebp' };
  const sticker: TdObject = { '@type': 'sticker' };
  sticker['format'] = format;
  sticker['full_type'] = fullType;
  sticker['sticker'] = file;
  if (nonRasterThumbId !== 0) {
    const tLocal: TdObject = { '@type': 'localFile' };
    tLocal['path'] = '/bad.tgs';
    tLocal['is_downloading_completed'] = true;
    const tFile: TdObject = { '@type': 'file' };
    tFile['id'] = nonRasterThumbId;
    tFile['local'] = tLocal;
    const tFmt: TdObject = { '@type': 'thumbnailFormatTgs' };
    const thumb: TdObject = { '@type': 'thumbnail' };
    thumb['format'] = tFmt;
    thumb['file'] = tFile;
    sticker['thumbnail'] = thumb;
  }
  const response: TdObject = { '@type': 'stickers' };
  response['stickers'] = [sticker];
  response['@extra'] = target['@extra'];
  b.onReceive(JSON.stringify(response));
  return true;
}

export default function customEmojiReactionsTest() {
  describe('CustomEmojiReactions', () => {
    afterEach(() => {
      while (openedStores.length > 0) {
        openedStores.pop()!.close();
      }
      transferCoordinator.reset();
    });
    it('reaction_key_round_trips_for_both_reaction_types', 0, () => {
      const customKey: string = customEmojiReactionKey('5789098845777254222');
      expect(customKey).assertEqual('ce:5789098845777254222');
      expect(isCustomEmojiReactionKey(customKey)).assertTrue();
      expect(isCustomEmojiReactionKey('👍')).assertFalse();
      const parsedCustom: ReactionKey = parseReactionKey(customKey);
      expect(parsedCustom.customEmojiId).assertEqual('5789098845777254222');
      expect(parsedCustom.emoji).assertEqual('');
      const parsedStandard: ReactionKey = parseReactionKey('👍');
      expect(parsedStandard.emoji).assertEqual('👍');
      expect(parsedStandard.customEmojiId).assertEqual('');
      expect(reactionKeyFrom('👍', '')).assertEqual('👍');
      expect(reactionKeyFrom('', '42')).assertEqual('ce:42');
      expect(reactionDisplayLabel('ce:42')).assertEqual('reactions_custom_emoji');
      expect(reactionDisplayLabel('👍')).assertEqual('👍');
    });

    it('reaction_type_keeps_custom_emoji_id_as_string', 0, () => {
      const custom: TdObject = reactionTypeOf('ce:5789098845777254222');
      expect(custom['@type']).assertEqual('reactionTypeCustomEmoji');
      // int64 必须以字符串下发，转成 number 会在 2^53 之上丢精度。
      expect(typeof custom['custom_emoji_id']).assertEqual('string');
      expect(JSON.stringify(custom))
        .assertEqual('{"@type":"reactionTypeCustomEmoji","custom_emoji_id":"5789098845777254222"}');
      const standard: TdObject = reactionTypeOf('👍');
      expect(JSON.stringify(standard))
        .assertEqual('{"@type":"reactionTypeEmoji","emoji":"👍"}');
    });

    it('available_reactions_split_by_type_and_dedupe', 0, () => {
      const result: TdObject = { '@type': 'availableReactions' };
      result['top_reactions'] = [
        availableReactionOf('reactionTypeEmoji', '👍'),
        availableReactionOf('reactionTypeCustomEmoji', '111')
      ];
      result['recent_reactions'] = [
        availableReactionOf('reactionTypeEmoji', '👍'),
        availableReactionOf('reactionTypeCustomEmoji', '111'),
        availableReactionOf('reactionTypeCustomEmoji', '222'),
        availableReactionOf('reactionTypeCustomEmoji', '0')
      ];
      result['allow_custom_emoji'] = true;
      const parsed: AvailableReactionSet = parseAvailableReactions(result);
      expect(parsed.emojis.join(',')).assertEqual('👍');
      expect(parsed.customEmojiIds.join(',')).assertEqual('111,222');
      expect(parsed.allowCustomEmoji).assertTrue();
    });

    it('available_reactions_default_to_no_custom_emoji', 0, () => {
      const result: TdObject = { '@type': 'availableReactions' };
      result['top_reactions'] = [availableReactionOf('reactionTypeEmoji', '🔥')];
      const parsed: AvailableReactionSet = parseAvailableReactions(result);
      expect(parsed.allowCustomEmoji).assertFalse();
      expect(parsed.customEmojiIds.length).assertEqual(0);
    });

    it('interaction_info_parses_custom_emoji_reactions', 0, () => {
      const type: TdObject = { '@type': 'reactionTypeCustomEmoji' };
      type['custom_emoji_id'] = '777';
      const custom: TdObject = { '@type': 'messageReaction' };
      custom['type'] = type;
      custom['total_count'] = 2;
      custom['is_chosen'] = true;
      const standardType: TdObject = { '@type': 'reactionTypeEmoji' };
      standardType['emoji'] = '👍';
      const standard: TdObject = { '@type': 'messageReaction' };
      standard['type'] = standardType;
      standard['total_count'] = 5;
      standard['is_chosen'] = false;
      const reactions: TdObject = { '@type': 'messageReactions' };
      reactions['reactions'] = [standard, custom];
      const ii: TdObject = { '@type': 'messageInteractionInfo' };
      ii['reactions'] = reactions;
      const parsed: ReactionInfo[] = reactionsFromInteraction(ii);
      expect(parsed.length).assertEqual(2);
      expect(parsed[0].emoji).assertEqual('👍');
      expect(parsed[0].customEmojiId).assertEqual('');
      expect(parsed[1].emoji).assertEqual('');
      expect(parsed[1].customEmojiId).assertEqual('777');
      expect(parsed[1].count).assertEqual(2);
      expect(parsed[1].isChosen).assertTrue();
      expect(parsed[1].customEmojiPath).assertEqual('');
    });

    it('set_reaction_sends_custom_emoji_add_request', 0, async () => {
      const arr = setup(5);
      const b = arr[0] as FakeBridge;
      const store = arr[1] as MessageStore;
      store.setReaction(42, 'ce:998877', false);
      const requests: TdObject[] = sentOfType(b, 'addMessageReaction');
      expect(requests.length).assertEqual(1);
      const req: TdObject = requests[0];
      expect(req['chat_id']).assertEqual(5);
      expect(req['message_id']).assertEqual(42);
      expect(req['is_big']).assertEqual(false);
      expect(req['update_recent_reactions']).assertEqual(true);
      const type = req['reaction_type'] as TdObject;
      expect(type['@type']).assertEqual('reactionTypeCustomEmoji');
      expect(type['custom_emoji_id']).assertEqual('998877');
      expect(sentOfType(b, 'removeMessageReaction').length).assertEqual(0);
    });

    it('set_reaction_removes_chosen_custom_emoji', 0, async () => {
      const arr = setup(5);
      const b = arr[0] as FakeBridge;
      const store = arr[1] as MessageStore;
      store.setReaction(42, 'ce:998877', true);
      const requests: TdObject[] = sentOfType(b, 'removeMessageReaction');
      expect(requests.length).assertEqual(1);
      const type = requests[0]['reaction_type'] as TdObject;
      expect(type['@type']).assertEqual('reactionTypeCustomEmoji');
      expect(type['custom_emoji_id']).assertEqual('998877');
      expect(sentOfType(b, 'addMessageReaction').length).assertEqual(0);
    });

    it('set_reaction_still_sends_plain_emoji_type', 0, async () => {
      const arr = setup(5);
      const b = arr[0] as FakeBridge;
      const store = arr[1] as MessageStore;
      store.setReaction(42, '👍', false);
      const type = sentOfType(b, 'addMessageReaction')[0]['reaction_type'] as TdObject;
      expect(type['@type']).assertEqual('reactionTypeEmoji');
      expect(type['emoji']).assertEqual('👍');
    });

    it('custom_emoji_reaction_triggers_sticker_resolution', 0, async () => {
      const arr = setup(5);
      const b = arr[0] as FakeBridge;
      const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await tick();
      feedHistory(b, [textMessage(10, 5, 'hi')]);
      await tick();
      b.onReceive(JSON.stringify(customEmojiReactionUpdate(5, 10, '5555')));
      await tick();
      const entry: MessageEntry = store.getMessages()[0];
      expect(entry.reactions.length).assertEqual(1);
      expect(entry.reactions[0].customEmojiId).assertEqual('5555');
      // 位图还没到，气泡靠 customEmojiPath === '' 渲染占位。
      expect(entry.reactions[0].customEmojiPath).assertEqual('');
      const requests: TdObject[] = sentOfType(b, 'getCustomEmojiStickers');
      expect(requests.length).assertEqual(1);
      expect(((requests[0]['custom_emoji_ids'] as string[] | undefined) ?? []).join(','))
        .assertEqual('5555');
    });

    it('inline template metadata reaches the message with its cached thumbnail', 0, async () => {
      const arr = setup(5);
      const b = arr[0] as FakeBridge;
      const store = arr[1] as MessageStore;
      store.open(); feedChat(b, 5); await tick();
      const message = textMessage(10, 5, '🎬 clip');
      const content = message['content'] as TdObject;
      const ft = content['text'] as TdObject;
      const type: TdObject = { '@type': 'textEntityTypeCustomEmoji' };
      type['custom_emoji_id'] = '5555';
      const entity: TdObject = { '@type': 'textEntity' };
      entity['offset'] = 0; entity['length'] = 2; entity['type'] = type;
      ft['entities'] = [entity];
      feedHistory(b, [message]); await tick();
      const request = sentOfType(b, 'getCustomEmojiStickers')[0];
      expect(request !== undefined).assertTrue();
      const local: TdObject = { '@type': 'localFile' };
      local['path'] = '/template.webp'; local['is_downloading_completed'] = true;
      const file: TdObject = { '@type': 'file' };
      file['id'] = 91; file['local'] = local;
      const fullType: TdObject = { '@type': 'stickerFullTypeCustomEmoji' };
      fullType['custom_emoji_id'] = '5555'; fullType['needs_repainting'] = true;
      const format: TdObject = { '@type': 'stickerFormatWebp' };
      const sticker: TdObject = { '@type': 'sticker' };
      sticker['format'] = format; sticker['full_type'] = fullType; sticker['sticker'] = file;
      const response: TdObject = { '@type': 'stickers' };
      response['stickers'] = [sticker]; response['@extra'] = request['@extra'];
      b.onReceive(JSON.stringify(response));
      await new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 100); });
      const entry = store.getMessages()[0];
      expect(entry.inlineCustomEmojiIds[0]).assertEqual('5555');
      expect(entry.inlineCustomEmojiPaths[0]).assertEqual('/template.webp');
      expect(entry.inlineCustomEmojiRepaint[0]).assertTrue();
      store.close();
    });

    it('thumb_file_id_prefers_thumbnail_then_static_webp', 0, () => {
      const thumbFile: TdObject = { '@type': 'file' };
      thumbFile['id'] = 91;
      const thumb: TdObject = { '@type': 'thumbnail' };
      thumb['file'] = thumbFile;
      const source: TdObject = { '@type': 'file' };
      source['id'] = 17;
      const animated: TdObject = { '@type': 'sticker' };
      animated['format'] = { '@type': 'stickerFormatTgs' } as TdObject;
      animated['sticker'] = source;
      animated['thumbnail'] = thumb;
      expect(customEmojiThumbFileId(animated)).assertEqual(91);

      const staticWebp: TdObject = { '@type': 'sticker' };
      staticWebp['format'] = { '@type': 'stickerFormatWebp' } as TdObject;
      staticWebp['sticker'] = source;
      expect(customEmojiThumbFileId(staticWebp)).assertEqual(17);

      // 无缩略图的 TGS/WEBM 拿不到可直接渲染的位图。
      const animatedNoThumb: TdObject = { '@type': 'sticker' };
      animatedNoThumb['format'] = { '@type': 'stickerFormatWebm' } as TdObject;
      animatedNoThumb['sticker'] = source;
      expect(customEmojiThumbFileId(animatedNoThumb)).assertEqual(0);

      // 非位图缩略图（如 thumbnailFormatTgs）必须跳过：静态 WEBP 退回本体，动画贴纸返回 0。
      const tgsThumbFmt: TdObject = { '@type': 'thumbnailFormatTgs' };
      const tgsThumb: TdObject = { '@type': 'thumbnail' };
      tgsThumb['format'] = tgsThumbFmt;
      tgsThumb['file'] = thumbFile;
      const webpWithTgsThumb: TdObject = { '@type': 'sticker' };
      const webpFmt: TdObject = { '@type': 'stickerFormatWebp' };
      webpWithTgsThumb['format'] = webpFmt;
      webpWithTgsThumb['sticker'] = source;
      webpWithTgsThumb['thumbnail'] = tgsThumb;
      expect(customEmojiThumbFileId(webpWithTgsThumb)).assertEqual(17);

      const tgsWithTgsThumb: TdObject = { '@type': 'sticker' };
      const tgsFmt: TdObject = { '@type': 'stickerFormatTgs' };
      tgsWithTgsThumb['format'] = tgsFmt;
      tgsWithTgsThumb['sticker'] = source;
      tgsWithTgsThumb['thumbnail'] = tgsThumb;
      expect(customEmojiThumbFileId(tgsWithTgsThumb)).assertEqual(0);

      const webpThumbFmt: TdObject = { '@type': 'thumbnailFormatWebp' };
      const webpThumb: TdObject = { '@type': 'thumbnail' };
      webpThumb['format'] = webpThumbFmt;
      webpThumb['file'] = thumbFile;
      const tgsWithWebpThumb: TdObject = { '@type': 'sticker' };
      tgsWithWebpThumb['format'] = tgsFmt;
      tgsWithWebpThumb['sticker'] = source;
      tgsWithWebpThumb['thumbnail'] = webpThumb;
      expect(customEmojiThumbFileId(tgsWithWebpThumb)).assertEqual(91);
    });

    it('checklist_custom_emojis_hydrate_and_survive_content_updates', 0, async () => {
      const arr = setup(5);
      const b = arr[0] as FakeBridge;
      const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await tick();

      const title = formattedTextOf('🎆🎆', [
        customEmojiEntity(0, 2, '7001'),
        customEmojiEntity(2, 2, '7002')
      ]);
      const task1 = checklistTaskOf(1, '🎆🎆 link', [
        customEmojiEntity(0, 2, '7002'),
        customEmojiEntity(2, 2, '7001')
      ], 0);
      feedHistory(b, [checklistMessage(10, 5, title, [task1])]);
      await tick();

      let entry: MessageEntry = store.getMessages()[0];
      expect(entry.contentType).assertEqual('checklist');
      expect(entry.inlineCustomEmojiIds.join(',')).assertEqual('7001,7002');
      // 7002 同时验证：thumbnailFormatTgs 非位图缩略图会被跳过，改用 WEBP 本体。
      expect(replyCustomEmojiSticker(b, '7001', 901, '/ce_7001.webp', false)).assertTrue();
      expect(replyCustomEmojiSticker(b, '7002', 902, '/ce_7002.webp', true, 999)).assertTrue();
      await new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 100); });

      entry = store.getMessages()[0];
      expect(entry.inlineCustomEmojiPaths.join(',')).assertEqual('/ce_7001.webp,/ce_7002.webp');
      expect(entry.inlineCustomEmojiRepaint[0]).assertFalse();
      expect(entry.inlineCustomEmojiRepaint[1]).assertTrue();

      // 勾选任务 1 并新增含新自定义表情 7003 的任务 2，触发 updateMessageContent。
      const task1Done = checklistTaskOf(1, '🎆🎆 link', [
        customEmojiEntity(0, 2, '7002'),
        customEmojiEntity(2, 2, '7001')
      ], 1700000000);
      const task2 = checklistTaskOf(2, '🎆 extra', [
        customEmojiEntity(0, 2, '7003')
      ], 0);
      const upd: TdObject = { '@type': 'updateMessageContent' };
      upd['chat_id'] = 5;
      upd['message_id'] = 10;
      upd['new_content'] = checklistContentOf(title, [task1Done, task2]);
      b.onReceive(JSON.stringify(upd));
      await tick();

      entry = store.getMessages()[0];
      expect(entry.inlineCustomEmojiIds.join(',')).assertEqual('7001,7002,7003');
      // 已缓存的 7001/7002 必须立即保留，不能闪回烟花占位。
      expect(entry.inlineCustomEmojiPaths[0]).assertEqual('/ce_7001.webp');
      expect(entry.inlineCustomEmojiPaths[1]).assertEqual('/ce_7002.webp');
      expect(entry.inlineCustomEmojiPaths[2]).assertEqual('');
      expect(entry.inlineCustomEmojiRepaint[1]).assertTrue();
      // 新出现的 7003 应自动发起解析并在回包后水合。
      expect(replyCustomEmojiSticker(b, '7003', 903, '/ce_7003.webp', false)).assertTrue();
      await new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 100); });

      entry = store.getMessages()[0];
      expect(entry.inlineCustomEmojiPaths.join(',')).assertEqual('/ce_7001.webp,/ce_7002.webp,/ce_7003.webp');
      store.close();
    });

    it('poll_game_and_link_preview_extract_inline_custom_emojis', 0, () => {
      const b = new FakeBridge();
      const c = new TdClient(b);
      const u = new UserStore(c);

      // Poll: question + description + option + quiz explanation
      const opt1: TdObject = { '@type': 'pollOption' };
      opt1['text'] = formattedTextOf('🎆 opt', [customEmojiEntity(0, 2, '8003')]);
      opt1['voter_count'] = 0;
      opt1['vote_percentage'] = 0;
      opt1['is_chosen'] = false;
      opt1['is_being_chosen'] = false;
      const pollType: TdObject = { '@type': 'pollTypeQuiz' };
      pollType['correct_option_id'] = 0;
      pollType['explanation'] = formattedTextOf('🎆 why', [customEmojiEntity(0, 2, '8004')]);
      const poll: TdObject = { '@type': 'poll' };
      poll['id'] = '501';
      poll['question'] = formattedTextOf('🎆 q', [customEmojiEntity(0, 2, '8001')]);
      poll['options'] = [opt1];
      poll['total_voter_count'] = 0;
      poll['is_anonymous'] = true;
      poll['type'] = pollType;
      poll['is_closed'] = false;
      const pollContent: TdObject = { '@type': 'messagePoll' };
      pollContent['poll'] = poll;
      pollContent['description'] = formattedTextOf('🎆 desc', [customEmojiEntity(0, 2, '8002')]);
      const pollMsg: TdObject = { '@type': 'message' };
      pollMsg['id'] = 21; pollMsg['chat_id'] = 5; pollMsg['is_outgoing'] = false; pollMsg['date'] = 100;
      pollMsg['content'] = pollContent;
      const pollEntry: MessageEntry = buildMessageEntry(pollMsg, u);
      expect(pollEntry.inlineCustomEmojiIds.join(',')).assertEqual('8001,8002,8003,8004');

      // Link preview description
      const lp: TdObject = { '@type': 'linkPreview' };
      lp['url'] = 'https://example.com';
      lp['title'] = 'Title';
      lp['description'] = formattedTextOf('🎆 preview', [customEmojiEntity(0, 2, '8102')]);
      const textContent: TdObject = { '@type': 'messageText' };
      textContent['text'] = formattedTextOf('🎆 body', [customEmojiEntity(0, 2, '8101')]);
      textContent['link_preview'] = lp;
      const linkMsg: TdObject = { '@type': 'message' };
      linkMsg['id'] = 22; linkMsg['chat_id'] = 5; linkMsg['is_outgoing'] = false; linkMsg['date'] = 100;
      linkMsg['content'] = textContent;
      const linkEntry: MessageEntry = buildMessageEntry(linkMsg, u);
      expect(linkEntry.inlineCustomEmojiIds.join(',')).assertEqual('8101,8102');

      // Game text
      const game: TdObject = { '@type': 'game' };
      game['id'] = '99'; game['short_name'] = 'g'; game['title'] = 'G'; game['description'] = 'D';
      game['text'] = formattedTextOf('🎆 score', [customEmojiEntity(0, 2, '8201')]);
      const gameContent: TdObject = { '@type': 'messageGame' };
      gameContent['game'] = game;
      const gameMsg: TdObject = { '@type': 'message' };
      gameMsg['id'] = 23; gameMsg['chat_id'] = 5; gameMsg['is_outgoing'] = false; gameMsg['date'] = 100;
      gameMsg['content'] = gameContent;
      const gameEntry: MessageEntry = buildMessageEntry(gameMsg, u);
      expect(gameEntry.inlineCustomEmojiIds.join(',')).assertEqual('8201');
    });

    it('older_history_batch_notes_and_resolves_custom_emojis', 0, async () => {
      const arr = setup(5);
      const b = arr[0] as FakeBridge;
      const store = arr[1] as MessageStore;
      store.open();
      feedChat(b, 5);
      await tick();

      // 首页普通文本消息，消费掉 customEmojiFullScanPending。
      feedHistory(b, [textMessage(20, 5, 'plain')]);
      await tick();
      expect(sentOfType(b, 'getCustomEmojiStickers').length).assertEqual(0);

      // 向上翻页拉取旧历史，经 upsertBatch 入库核对清单消息，必须登记并解析其中的自定义表情。
      store.loadOlder();
      await tick();
      const title = formattedTextOf('🎆 old', [customEmojiEntity(0, 2, '9001')]);
      feedHistory(b, [checklistMessage(10, 5, title, [])]);
      await tick();

      expect(replyCustomEmojiSticker(b, '9001', 910, '/ce_9001.webp', false)).assertTrue();
      await new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 100); });
      const older = store.getMessages().find((m: MessageEntry): boolean => m.id === 10);
      expect(older !== undefined).assertTrue();
      expect(older!.inlineCustomEmojiIds.join(',')).assertEqual('9001');
      expect(older!.inlineCustomEmojiPaths.join(',')).assertEqual('/ce_9001.webp');
      store.close();
    });
  });
}
