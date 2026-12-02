// 「谁回应了」名单：点气泡表情条末尾的「>」，在它旁边弹出，按表情分组列出
// 回应人（#211 第 3 条）：
//   ❤️ 3
//     [头像] aaa
//     [头像] bbbb
//   👍 2
//     [头像] djdoq
//
// 原来只有「长按某个表情胶囊 → 系统对话框里一列纯文字名字」，入口藏得深、也没头像。
// 外观与文件夹选单（JoinFolderMenu）同一套菜单材质和行尺寸，名单多了自己滚。
import { ComponentContent, UIContext } from '@kit.ArkUI';
import { getChatStore, getTdClient, getUserStore } from '../../tdkit/Globals';
import { TdError, TdObject, TdRequest } from '../../tdkit/TdTypes';
import { ReactionInfo } from '../../store/MessageEntry';
import { reactionDisplayLabel, reactionKeyFrom } from '../../util/reactions';
import { ReactorGroup, ReactorRow, groupReactors } from '../../util/reactorGroups';
import { containerBlur, overlayMaterial } from '../../util/overlayMaterial';
import { COLOR_TEXT_SECONDARY } from '../../util/theme';
import { REACTOR_ROW_HEIGHT, ReactorSenderRow } from './ReactorSenderRow';
import { str } from '../../util/strings';
import { logE } from '../../util/log';

const REACTORS_MENU_MAX_H: number = 360;
const REACTORS_MENU_WIDTH: number = 240;
// getMessageAddedReactions 单次上限是 100。再多的人很少见，也不适合塞进菜单。
const REACTORS_LIMIT: number = 100;
// 行高估算，弹出那一刻用来定死菜单高度（菜单尺寸只在弹出时量一次，之后内容变高
// 会被裁掉——ChatHeaderMenu 实测过）。与下面 builder 里的 padding/尺寸对应。
const EST_PAD_V: number = 12;
const EST_HEADER_H: number = 34;
const EST_DIVIDER_H: number = 9;
const EST_MORE_H: number = 30;

interface ReactorsGroupView {
  key: string;
  label: string;       // unicode 表情本身；自定义表情没有可显示字符时是文字说明
  imagePath: string;   // 自定义表情已下载的位图，'' = 用 label
  count: number;       // 这个表情的真实总数（来自消息本身，不受单次拉取上限影响）
  rows: ReactorRow[];
}

interface ReactorsMenuParams {
  groups: ReactorsGroupView[];
  more: number;        // 没拉回来的人数（总数超过单次上限时）
  status: 'loading' | 'ready' | 'empty' | 'error';
  height: number;      // 弹出时定死的高度
}

@Builder
function reactorsMenuLayer(params: ReactorsMenuParams) {
  Scroll() {
    Column() {
      ForEach(params.groups, (g: ReactorsGroupView, gi: number): void => {
        if (gi > 0) {
          Divider().color($r('app.color.divider')).strokeWidth(0.7).margin({ top: 4, bottom: 4 });
        }
        Row({ space: 6 }) {
          if (g.imagePath !== '') {
            Image(g.imagePath).width(18).height(18).objectFit(ImageFit.Contain).draggable(false);
          } else {
            Text(g.label).fontSize(16);
          }
          Text(`${g.count}`).fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
        }
        .width('100%').padding({ left: 14, right: 14, top: 8, bottom: 4 })
        .alignItems(VerticalAlign.Center);
        ForEach(g.rows, (r: ReactorRow): void => {
          ReactorSenderRow({ row: r });
        }, (r: ReactorRow): string => `${r.userId}:${r.chatId}`);
      }, (g: ReactorsGroupView): string => g.key);
      if (params.status === 'loading') {
        Row({ space: 8 }) {
          LoadingProgress().width(18).height(18).color(COLOR_TEXT_SECONDARY);
          Text($r('app.string.chat_header_loading')).fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
        }
        .width('100%').height(EST_MORE_H).justifyContent(FlexAlign.Center);
      } else if (params.status === 'empty' || params.status === 'error') {
        Text(params.status === 'empty' ? $r('app.string.cp_no_details') : $r('app.string.cp_no_reaction_details'))
          .fontSize(13).fontColor(COLOR_TEXT_SECONDARY).width('100%').padding({ left: 14, right: 14, top: 6, bottom: 6 });
      }
      if (params.more > 0) {
        Text(`+${params.more}`).fontSize(13).fontColor(COLOR_TEXT_SECONDARY)
          .width('100%').padding({ left: 14, right: 14, top: 6, bottom: 6 });
      }
    }
    .width('100%');
  }
  .width(REACTORS_MENU_WIDTH)
  .height(params.height)
  .padding({ top: 6, bottom: 6 })
  .scrollBar(BarState.Off)
  .align(Alignment.Top);
}

// TDLib 的 ReactionType → util/reactions 的 key。
function keyOfType(type: TdObject | undefined): string {
  if (type === undefined) {
    return '';
  }
  if (type['@type'] === 'reactionTypeCustomEmoji') {
    return reactionKeyFrom('', (type['custom_emoji_id'] as string | undefined) ?? '');
  }
  if (type['@type'] === 'reactionTypePaid') {
    return reactionKeyFrom('', '', true);
  }
  return (type['emoji'] as string | undefined) ?? '';
}

function senderRow(key: string, userId: number, chatId: number, date?: number): ReactorRow {
  const name = userId > 0 ? getUserStore().displayName(userId) : getChatStore().entryOf(chatId)?.title;
  return { reactionKey: key, userId, chatId, date,
    name: name || (userId > 0 ? str('cp_user_id', userId) : str('cp_anonymous')) };
}

function rowOf(added: TdObject): ReactorRow | null {
  const key = keyOfType(added['type'] as TdObject | undefined);
  const sender = added['sender_id'] as TdObject | undefined;
  if (key === '' || sender === undefined) { return null; }
  const user = sender['@type'] === 'messageSenderUser';
  if (!user && sender['@type'] !== 'messageSenderChat') { return null; }
  const id = (sender[user ? 'user_id' : 'chat_id'] as number | undefined) ?? 0;
  if (!Number.isSafeInteger(id) || (user ? id <= 0 : id === 0)) { return null; }
  return senderRow(key, user ? id : 0, user ? 0 : id, added['date'] as number | undefined);
}

function imagePathOf(info: ReactionInfo): string {
  // 本地路径要带 file:// 才认，同 MessageBubble.reactionImageSource。
  if (info.customEmojiPath === '') {
    return '';
  }
  return info.customEmojiPath.startsWith('/') ? `file://${info.customEmojiPath}` : info.customEmojiPath;
}

// 只有消息明确允许查看名单时，才使用它自带的近期回应人作首屏预览。
function summaryGroups(reactions: ReactionInfo[], preview: boolean): ReactorsGroupView[] {
  return reactions.map((r: ReactionInfo): ReactorsGroupView => {
    const key = reactionKeyFrom(r.emoji, r.customEmojiId, r.isPaid);
    const rows: ReactorRow[] = [];
    if (preview && r.canGetAddedReactions === true) {
      for (const sender of r.recentSenders ?? []) {
        rows.push(senderRow(key, sender.user ? sender.id : 0, sender.user ? 0 : sender.id));
      }
    }
    return { key: `summary:${key}`, label: reactionDisplayLabel(key), imagePath: imagePathOf(r), count: r.count, rows };
  });
}

// 按本地人数估一个高度，名单到了刚好装得下；封顶后交给滚动。
function estimateHeight(reactions: ReactionInfo[]): number {
  let people: number = 0;
  for (const r of reactions) {
    people += r.count;
  }
  const rows: number = Math.min(people, REACTORS_LIMIT);
  const groups: number = Math.max(1, reactions.length);
  const h: number = EST_PAD_V + groups * EST_HEADER_H + (groups - 1) * EST_DIVIDER_H +
    Math.max(1, rows) * REACTOR_ROW_HEIGHT + (people > REACTORS_LIMIT ? EST_MORE_H : 0);
  return Math.min(REACTORS_MENU_MAX_H, h);
}

// 名单到货后的分组：顺序按表情条的顺序（弹出前后不跳），表情条上没有的排在后面。
function resolvedGroups(groups: ReactorGroup[], reactions: ReactionInfo[]): ReactorsGroupView[] {
  const views: ReactorsGroupView[] = [];
  const remaining = new Map<string, ReactorGroup>();
  for (const group of groups) { remaining.set(group.reactionKey, group); }
  for (const r of reactions) {
    const key = reactionKeyFrom(r.emoji, r.customEmojiId, r.isPaid);
    const rows = remaining.get(key)?.rows ?? [];
    remaining.delete(key);
    views.push({ key: `result:${key}`, label: reactionDisplayLabel(key), imagePath: imagePathOf(r),
      count: Math.max(r.count, rows.length), rows });
  }
  remaining.forEach((g: ReactorGroup, key: string): void => {
    views.push({ key: `result:${key}`, label: reactionDisplayLabel(key), imagePath: '',
      count: g.rows.length, rows: g.rows });
  });
  return views;
}

// 首屏和服务端结果使用不同的分组 key。ForEach 会复用同键的子树，旧组的 rows
// 是点开那一刻的快照。每次打开都向本次的客户端查询，人数相同也可能换过人。
export function openReactorsMenu(uiContext: UIContext, chatId: number, messageId: number,
  anchorId: string, reactions: ReactionInfo[]): void {
  const height = estimateHeight(reactions);
  const restricted = reactions.some((r: ReactionInfo): boolean => r.canGetAddedReactions === false);
  const menu = showMenu(uiContext, anchorId, {
    groups: summaryGroups(reactions, !restricted), more: 0, status: restricted ? 'empty' : 'loading', height
  });
  if (menu === null || restricted) { return; }

  const client = getTdClient();
  const req: TdRequest = { '@type': 'getMessageAddedReactions' };
  req['chat_id'] = chatId;
  req['message_id'] = messageId;
  req['offset'] = '';
  req['limit'] = REACTORS_LIMIT;
  client.send(req, 10000).then((result: TdObject): void => {
    if (!menu.alive() || getTdClient() !== client) { return; }
    const added = (result['reactions'] as TdObject[] | undefined) ?? [];
    const total = (result['total_count'] as number | undefined) ?? added.length;
    const rows: ReactorRow[] = [];
    for (const item of added) {
      const row = rowOf(item);
      if (row !== null) { rows.push(row); }
    }
    menu.update({ groups: resolvedGroups(groupReactors(rows), reactions),
      more: rows.length > 0 ? Math.max(0, total - added.length) : 0,
      status: rows.length > 0 ? 'ready' : 'empty', height });
  }).catch((e: TdError): void => {
    if (!menu.alive() || getTdClient() !== client) { return; }
    logE(`ReactorsMenu fetch failed: ${e.message}`);
    menu.update({ groups: resolvedGroups([], reactions), more: 0, status: 'error', height });
  });
}

interface OpenReactorsMenu {
  update: (params: ReactorsMenuParams) => void;
  alive: () => boolean;
}

function showMenu(uiContext: UIContext, anchorId: string, params: ReactorsMenuParams): OpenReactorsMenu | null {
  try {
    const content: ComponentContent<ReactorsMenuParams> =
      new ComponentContent(uiContext, wrapBuilder(reactorsMenuLayer), params);
    let alive: boolean = true;
    uiContext.getPromptAction().openMenu(content, { id: anchorId }, {
      mask: false,
      placement: Placement.BottomLeft,
      // 与 ChatHeaderMenu / JoinFolderMenu 同一套：模糊是基底、材质在支持时叠上。
      backgroundBlurStyle: containerBlur('menu'),
      systemMaterial: overlayMaterial('menu'),
      onDidDisappear: (): void => {
        alive = false;
        content.dispose();
      }
    }).catch((error: Object): void => {
      alive = false;
      content.dispose();
      logE(`ReactorsMenu open failed: ${error}`);
    });
    return {
      update: (next: ReactorsMenuParams): void => {
        if (alive) {
          content.update(next);
        }
      },
      alive: (): boolean => alive
    };
  } catch (error) {
    logE(`ReactorsMenu create failed: ${error}`);
    return null;
  }
}
