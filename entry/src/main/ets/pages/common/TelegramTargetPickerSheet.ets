import { ComponentContent, UIContext } from '@kit.ArkUI';
import { FolderInfo } from '../../store/FolderStore';
import { ChatEntry, ChatKind, chatKindOf } from '../../store/ChatEntry';
import { getChatStore, getFolderStore, getTdClient } from '../../tdkit/Globals';
import { TdError, TdObject, TdRequest } from '../../tdkit/TdTypes';
import { ALL_FOLDER_ID, forwardListKey } from '../../util/forwardFolders';
import { ShareRow } from '../../util/shareSearch';
import { localShareRows, pickerChatRows, searchShareRows } from '../../services/ShareChatSearch';
import { TargetFolderTabs } from './TargetFolderTabs';
import { TargetGrid, TargetGridModel } from './TargetGrid';
import { AdminRights, adminRightsFromTd, adminRightsToTd } from '../../util/adminRights';
import {
  TelegramTargetPickerRequest,
  adminRightsSummaryKeys,
  canAddBotToChannelByStatus,
  canAddBotToGroupByStatus,
  formatInlineDraft,
  matchesInlineChatTypes,
  mergeRequestedAdminRights
} from '../../util/telegramTargetPicker';
import { registerTelegramTargetPicker } from '../../util/openTelegramLink';
import { logChatNavFailure, navigateToChat } from '../../util/chatNav';
import { currentUIContext, showDialog } from '../../util/uiContext';
import { showToast } from '../../util/toast';
import { str } from '../../util/strings';
import { logE, logW } from '../../util/log';
import { COLOR_ICON_SECONDARY, COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY } from '../../util/theme';

const SEARCH_DEBOUNCE_MS: number = 220;
const FILTER_BATCH_SIZE: number = 6;
const WINDOW_STEP: number = 60;

interface PickerDialogArgs {
  request: TelegramTargetPickerRequest;
  onClose: () => void;
  onPickChat: (chatId: number, title: string) => void;
}

class PickerDialogController {
  private content: ComponentContent<PickerDialogArgs> | null = null;
  private context: UIContext | null = null;
  private closing: boolean = false;

  open(request: TelegramTargetPickerRequest): void {
    const ui: UIContext | null = currentUIContext();
    if (ui === null) { return; }
    this.close();
    this.context = ui;
    this.closing = false;
    const args: PickerDialogArgs = {
      request,
      onClose: (): void => { this.close(); },
      onPickChat: (chatId: number, title: string): void => {
        this.close();
        executePickedAction(request, chatId, title);
      }
    };
    const content = new ComponentContent<PickerDialogArgs>(ui, wrapBuilder(buildTelegramTargetPicker), args);
    this.content = content;
    ui.getPromptAction().openCustomDialog(content, {
      alignment: DialogAlignment.Bottom,
      isModal: true,
      autoCancel: true,
      onWillDismiss: (action: DismissDialogAction): void => {
        action.dismiss();
      },
      onDidDisappear: (): void => {
        if (this.content === content) {
          this.content = null;
          this.context = null;
          this.closing = false;
        }
        content.dispose();
      }
    }).catch((error: Object): void => {
      logE(`[TargetPicker] openCustomDialog failed: ${error}`);
      if (this.content === content) {
        this.content = null;
        this.context = null;
        this.closing = false;
      }
      content.dispose();
    });
  }

  close(): void {
    if (this.closing || this.content === null || this.context === null) { return; }
    this.closing = true;
    const content = this.content;
    const ui = this.context;
    ui.getPromptAction().closeCustomDialog(content).catch((): void => {
      if (this.content === content) {
        this.content = null;
        this.context = null;
        this.closing = false;
      }
      content.dispose();
    });
  }
}

const dialogController: PickerDialogController = new PickerDialogController();

async function fetchExistingAdminRights(chatId: number, userId: number): Promise<AdminRights | null> {
  try {
    const req: TdRequest = { '@type': 'getChatMember' };
    req['chat_id'] = chatId;
    const sender: TdObject = { '@type': 'messageSenderUser', 'user_id': userId };
    req['member_id'] = sender;
    const member: TdObject = await getTdClient().send(req, 12000);
    const status: TdObject | undefined = member['status'] as TdObject | undefined;
    const stType: string = (status?.['@type'] as string | undefined) ?? '';
    if (stType === 'chatMemberStatusAdministrator') {
      return adminRightsFromTd(status?.['rights'] as TdObject | undefined);
    }
    return null;
  } catch (_err) {
    return null;
  }
}

function formatRightsBullets(rights: AdminRights, isChannel: boolean): string {
  const keys: string[] = adminRightsSummaryKeys(rights, isChannel);
  if (keys.length === 0) { return ''; }
  return keys.map((k: string): string => `• ${str(k)}`).join('\n');
}

function isAlreadyParticipantError(msg: string): boolean {
  const upper: string = msg.toUpperCase();
  return upper.indexOf('USER_ALREADY_PARTICIPANT') >= 0 || upper.indexOf('ALREADY_PARTICIPANT') >= 0;
}

async function addBotMember(chatId: number, botUserId: number): Promise<void> {
  const req: TdRequest = { '@type': 'addChatMember' };
  req['chat_id'] = chatId;
  req['user_id'] = botUserId;
  req['forward_limit'] = 0;
  try {
    await getTdClient().send(req, 15000);
  } catch (caught) {
    const err = caught as TdError;
    if (!isAlreadyParticipantError(err.message ?? '')) {
      throw caught as Error;
    }
  }
}

async function setBotAdmin(chatId: number, botUserId: number, rights: AdminRights): Promise<void> {
  const status: TdObject = { '@type': 'chatMemberStatusAdministrator' };
  status['rights'] = adminRightsToTd(rights);
  const req: TdRequest = { '@type': 'setChatMemberStatus' };
  req['chat_id'] = chatId;
  req['member_id'] = { '@type': 'messageSenderUser', 'user_id': botUserId } as TdObject;
  req['status'] = status;
  await getTdClient().send(req, 15000);
}

async function sendBotStartInChat(chatId: number, botUserId: number, parameter: string): Promise<void> {
  if (parameter === '') { return; }
  const req: TdRequest = { '@type': 'sendBotStartMessage' };
  req['bot_user_id'] = botUserId;
  req['chat_id'] = chatId;
  req['parameter'] = parameter;
  try {
    await getTdClient().send(req, 15000);
  } catch (caught) {
    const err = caught as TdError;
    logW(`[TargetPicker] sendBotStartMessage failed: ${err.code} ${err.message}`);
  }
}

async function executeAddBotToChat(request: TelegramTargetPickerRequest, chatId: number, chatTitle: string): Promise<void> {
  const botUserId: number = request.botUserId ?? 0;
  const botName: string = (request.botTitle ?? '') !== '' ? (request.botTitle ?? '') : (request.botUsername ?? '');
  const isChannel: boolean = request.mode === 'bot_to_channel';
  const requireAdmin: boolean = isChannel || request.hasRequestedRights === true;
  if (botUserId <= 0 || chatId === 0) {
    showToast(str('tglink_add_bot_failed'), 1800);
    return;
  }
  try {
    if (requireAdmin) {
      const existing: AdminRights | null = await fetchExistingAdminRights(chatId, botUserId);
      const merged: AdminRights = mergeRequestedAdminRights(existing, request.requestedRights ?? null, isChannel);
      const bullets: string = formatRightsBullets(merged, isChannel);
      const confirmed = await showDialog({
        title: str('tglink_add_bot_confirm_title'),
        message: str('tglink_add_bot_confirm_message', botName, chatTitle, bullets),
        buttons: [
          { text: str('cancel'), color: '#707579' },
          { text: str('tglink_add_bot_confirm_btn'), color: '#3390ec' }
        ]
      });
      if (confirmed.index !== 1) { return; }
      try {
        await setBotAdmin(chatId, botUserId, merged);
      } catch (_firstErr) {
        await addBotMember(chatId, botUserId);
        await setBotAdmin(chatId, botUserId, merged);
      }
    } else {
      await addBotMember(chatId, botUserId);
    }
    if (!isChannel) {
      await sendBotStartInChat(chatId, botUserId, request.startParameter ?? '');
    }
    showToast(str('tglink_add_bot_success', chatTitle), 1800);
    navigateToChat({ 'chatId': chatId }, 'content').catch(logChatNavFailure);
  } catch (caught) {
    const err = caught as TdError;
    logE(`[TargetPicker] add bot failed chat=${chatId} bot=${botUserId}: ${err.code} ${err.message}`);
    showToast(str('tglink_add_bot_failed'), 2000);
  }
}

function executePickedAction(request: TelegramTargetPickerRequest, chatId: number, chatTitle: string): void {
  if (request.mode === 'share_draft') {
    const params: Record<string, Object> = { 'chatId': chatId };
    if ((request.draftText ?? '') !== '') {
      params['draftText'] = request.draftText ?? '';
    }
    navigateToChat(params, 'content').catch(logChatNavFailure);
    return;
  }
  if (request.mode === 'inline_query') {
    const draft: string = formatInlineDraft(request.botUsername ?? '', request.query ?? '');
    const params: Record<string, Object> = { 'chatId': chatId, 'draftText': draft };
    navigateToChat(params, 'content').catch(logChatNavFailure);
    return;
  }
  executeAddBotToChat(request, chatId, chatTitle);
}

@Component
struct TelegramTargetPickerView {
  request: TelegramTargetPickerRequest = { mode: 'share_draft' };
  onClose: () => void = (): void => {};
  onPickChat: (chatId: number, title: string) => void = (): void => {};

  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @State private query: string = '';
  @State private folderId: number = ALL_FOLDER_ID;
  @State private folders: FolderInfo[] = [];
  @State private loading: boolean = true;
  @State private loadFailed: boolean = false;
  @State private hasRows: boolean = false;
  private gridModel: TargetGridModel = new TargetGridModel();
  private eligibilityCache: Map<number, boolean> = new Map<number, boolean>();
  private unsubFolders: (() => void) | null = null;
  private searchTimer: number = -1;
  private seq: number = 0;
  private visibleWindow: number = WINDOW_STEP;
  private lastRows: ShareRow[] = [];

  aboutToAppear(): void {
    this.unsubFolders = getFolderStore().subscribe((folders: FolderInfo[]): void => {
      this.folders = folders;
      if (this.folderId !== ALL_FOLDER_ID && !folders.some((f: FolderInfo): boolean => f.id === this.folderId)) {
        this.folderId = ALL_FOLDER_ID;
        this.reload();
      }
    });
    this.reload();
  }

  aboutToDisappear(): void {
    this.seq++;
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    this.unsubFolders?.();
    this.unsubFolders = null;
  }

  private titleText(): string {
    if (this.request.mode === 'bot_to_group') { return str('tglink_add_bot_group_title'); }
    if (this.request.mode === 'bot_to_channel') { return str('tglink_add_bot_channel_title'); }
    if (this.request.mode === 'share_draft') { return str('tglink_share_draft_title'); }
    return str('tglink_pick_chat_title');
  }

  private subtitleText(): string {
    if (this.request.mode === 'bot_to_group' || this.request.mode === 'bot_to_channel') {
      const name: string = (this.request.botTitle ?? '') !== ''
        ? (this.request.botTitle ?? '')
        : `@${this.request.botUsername ?? ''}`;
      return str('tglink_add_bot_subtitle', name);
    }
    if (this.request.mode === 'share_draft') {
      return (this.request.draftText ?? '').trim();
    }
    return formatInlineDraft(this.request.botUsername ?? '', this.request.query ?? '').trim();
  }

  private emptyText(): string {
    if (this.query.trim() !== '') { return str('fw_no_match'); }
    if (this.request.mode === 'bot_to_group') { return str('tglink_add_bot_no_groups'); }
    if (this.request.mode === 'bot_to_channel') { return str('tglink_add_bot_no_channels'); }
    return str('fw_empty');
  }

  private listKeys(): string[] {
    return this.folderId === ALL_FOLDER_ID ? ['main', 'archive'] : [forwardListKey(this.folderId)];
  }

  private collectCandidates(): ShareRow[] {
    const trimmed: string = this.query.trim();
    if (trimmed !== '') {
      return localShareRows(trimmed, this.folderId, true);
    }
    const store = getChatStore();
    const seen: Set<number> = new Set<number>();
    const entries: ChatEntry[] = [];
    for (const key of this.listKeys()) {
      for (const chat of store.getChats(key)) {
        if (chat.id !== 0 && !seen.has(chat.id)) {
          seen.add(chat.id);
          entries.push(chat);
        }
      }
    }
    return pickerChatRows(entries);
  }

  private async isRowEligible(row: ShareRow): Promise<boolean> {
    const cached: boolean | undefined = this.eligibilityCache.get(row.chatId);
    if (cached !== undefined) { return cached; }
    const store = getChatStore();
    const entry: ChatEntry | undefined = store.entryOf(row.chatId);
    const mode = this.request.mode;
    const client = getTdClient();
    let ok: boolean = false;
    try {
      if (mode === 'share_draft') {
        ok = true;
      } else if (mode === 'bot_to_group') {
        if (entry !== undefined && entry.kind !== 'basicGroup' && entry.kind !== 'supergroup') {
          ok = false;
        } else {
          const chatReq: TdRequest = { '@type': 'getChat' };
          chatReq['chat_id'] = row.chatId;
          const chat: TdObject = await client.send(chatReq, 10000);
          const type: TdObject | undefined = chat['type'] as TdObject | undefined;
          const tName: string = (type?.['@type'] as string | undefined) ?? '';
          const isBasic: boolean = tName === 'chatTypeBasicGroup';
          const isGroup: boolean = isBasic || (tName === 'chatTypeSupergroup' && type?.['is_channel'] !== true);
          if (isGroup && type !== undefined) {
            const gReq: TdRequest = { '@type': isBasic ? 'getBasicGroup' : 'getSupergroup' };
            gReq[isBasic ? 'basic_group_id' : 'supergroup_id'] = type[isBasic ? 'basic_group_id' : 'supergroup_id'];
            const group: TdObject = await client.send(gReq, 10000);
            const usernames: TdObject | undefined = group['usernames'] as TdObject | undefined;
            const activeUsernames: string[] = (usernames?.['active_usernames'] as string[] | undefined) ?? [];
            const isPublicSupergroup: boolean = !isBasic && activeUsernames.length > 0;
            ok = canAddBotToGroupByStatus(
              group['status'] as TdObject | undefined,
              chat['permissions'] as TdObject | undefined,
              isPublicSupergroup,
              this.request.hasRequestedRights === true
            );
          }
        }
      } else if (mode === 'bot_to_channel') {
        if (entry !== undefined && entry.kind !== 'channel') {
          ok = false;
        } else {
          const chatReq: TdRequest = { '@type': 'getChat' };
          chatReq['chat_id'] = row.chatId;
          const chat: TdObject = await client.send(chatReq, 10000);
          const type: TdObject | undefined = chat['type'] as TdObject | undefined;
          if (type?.['@type'] === 'chatTypeSupergroup' && type['is_channel'] === true) {
            const gReq: TdRequest = { '@type': 'getSupergroup' };
            gReq['supergroup_id'] = type['supergroup_id'];
            const group: TdObject = await client.send(gReq, 10000);
            ok = canAddBotToChannelByStatus(group['status'] as TdObject | undefined);
          }
        }
      } else {
        const types: string[] = this.request.chatTypes ?? [];
        if (types.length === 0) {
          ok = true;
        } else {
          let kind: ChatKind;
          if (entry !== undefined) {
            kind = entry.kind;
          } else {
            const chatReq: TdRequest = { '@type': 'getChat' };
            chatReq['chat_id'] = row.chatId;
            const chat: TdObject = await client.send(chatReq, 10000);
            kind = chatKindOf(chat['type'] as TdObject | undefined);
          }
          if (kind === 'private' || kind === 'secret') {
            if (types.indexOf('users') >= 0 && types.indexOf('bots') >= 0) {
              ok = true;
            } else {
              const uReq: TdRequest = { '@type': 'getUser' };
              uReq['user_id'] = row.chatId;
              const user: TdObject = await client.send(uReq, 8000);
              const uType: TdObject | undefined = user['type'] as TdObject | undefined;
              ok = matchesInlineChatTypes(kind, uType?.['@type'] === 'userTypeBot', types);
            }
          } else {
            ok = matchesInlineChatTypes(kind, false, types);
          }
        }
      }
    } catch (_err) {
      ok = false;
    }
    this.eligibilityCache.set(row.chatId, ok);
    return ok;
  }

  private async filterAndPublish(candidates: ShareRow[], seq: number): Promise<void> {
    const filtered: ShareRow[] = [];
    for (let i = 0; i < candidates.length; i += FILTER_BATCH_SIZE) {
      if (seq !== this.seq) { return; }
      const batch: ShareRow[] = candidates.slice(i, i + FILTER_BATCH_SIZE);
      const flags: boolean[] = await Promise.all(batch.map((r: ShareRow): Promise<boolean> => this.isRowEligible(r)));
      if (seq !== this.seq) { return; }
      for (let j = 0; j < batch.length; j++) {
        if (flags[j]) { filtered.push(batch[j]); }
      }
      if (filtered.length > 0 && (i === 0 || filtered.length >= 12)) {
        this.lastRows = filtered.slice(0, this.visibleWindow);
        this.gridModel.setRows(this.lastRows);
        this.hasRows = this.lastRows.length > 0;
        this.loading = false;
      }
    }
    if (seq !== this.seq) { return; }
    this.lastRows = filtered.slice(0, this.visibleWindow);
    this.gridModel.setRows(this.lastRows);
    this.hasRows = this.lastRows.length > 0;
    this.loading = false;
  }

  private reload(): void {
    const seq: number = ++this.seq;
    this.loading = true;
    this.loadFailed = false;
    const store = getChatStore();
    Promise.all(this.listKeys().map((k: string): Promise<boolean> => store.ensureLoaded(k)))
      .then(async (): Promise<void> => {
        if (seq !== this.seq) { return; }
        const trimmed: string = this.query.trim();
        const rows: ShareRow[] = trimmed !== ''
          ? await searchShareRows(trimmed, this.folderId, true)
          : this.collectCandidates();
        if (seq !== this.seq) { return; }
        await this.filterAndPublish(rows, seq);
      }).catch((err: Object): void => {
        if (seq !== this.seq) { return; }
        logE(`[TargetPicker] reload failed: ${err}`);
        this.loading = false;
        this.loadFailed = !this.hasRows;
      });
  }

  private loadMore(): void {
    this.visibleWindow += WINDOW_STEP;
    const seq: number = ++this.seq;
    const store = getChatStore();
    Promise.all(this.listKeys().map((k: string): Promise<boolean> => store.loadMore(k)))
      .then((): void => {
        if (seq !== this.seq) { return; }
        const rows: ShareRow[] = this.collectCandidates();
        this.filterAndPublish(rows, seq);
      }).catch((): void => {});
  }

  private onQueryChange(value: string): void {
    this.query = value;
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    const seq: number = ++this.seq;
    const trimmed: string = value.trim();
    if (trimmed === '') {
      this.reload();
      return;
    }
    this.loading = true;
    this.searchTimer = setTimeout((): void => {
      this.searchTimer = -1;
      searchShareRows(trimmed, this.folderId, true).then((rows: ShareRow[]): void => {
        if (seq !== this.seq) { return; }
        this.filterAndPublish(rows, seq);
      }).catch((): void => {
        if (seq === this.seq) { this.loading = false; }
      });
    }, SEARCH_DEBOUNCE_MS);
  }

  private onPick(chatId: number): void {
    let title: string = getChatStore().entryOf(chatId)?.title ?? '';
    if (title === '') {
      for (let i = 0; i < this.lastRows.length; i++) {
        if (this.lastRows[i].chatId === chatId) {
          title = this.lastRows[i].title;
          break;
        }
      }
    }
    this.onPickChat(chatId, title);
  }

  build() {
    Column() {
      Column().width('100%').layoutWeight(1).onClick((): void => { this.onClose(); });
      Column({ space: 10 }) {
        Row() {
          Row().width(40).height(4).borderRadius(2).backgroundColor('#D0D0D0');
        }.width('100%').justifyContent(FlexAlign.Center);

        Row() {
          Column({ space: 2 }) {
            Text(this.titleText())
              .fontSize(17).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
            if (this.subtitleText() !== '') {
              Text(this.subtitleText())
                .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
            }
          }.alignItems(HorizontalAlign.Start).layoutWeight(1);

          Row() {
            SymbolGlyph($r('sys.symbol.xmark')).fontSize(16).fontColor([COLOR_ICON_SECONDARY]);
          }
          .width(34).height(34).borderRadius(17).justifyContent(FlexAlign.Center)
          .accessibilityText(str('tglink_close'))
          .onClick((): void => { this.onClose(); });
        }.width('100%');

        TextInput({ text: this.query, placeholder: $r('app.string.fw_search') })
          .width('100%').height(40)
          .padding({ left: 14, right: 14 })
          .backgroundColor($r('app.color.surface_alt')).borderRadius(20)
          .onChange((value: string): void => { this.onQueryChange(value); });

        if (this.folders.length > 0) {
          TargetFolderTabs({
            folders: this.folders,
            folderId: this.folderId,
            onSelect: (id: number): void => {
              if (id !== this.folderId) {
                this.folderId = id;
                this.reload();
              }
            }
          });
        }

        if (this.loading && !this.hasRows) {
          Column({ space: 10 }) {
            LoadingProgress().width(26).height(26).color(COLOR_PRIMARY);
            Text($r('app.string.fw_loading')).fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
          }.layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
        } else if (this.loadFailed && !this.hasRows) {
          Column({ space: 10 }) {
            Text($r('app.string.fw_load_failed')).fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
            Button($r('app.string.settings_retry')).onClick((): void => { this.reload(); });
          }.layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
        } else if (!this.hasRows) {
          Column({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.magnifyingglass'))
              .fontSize(28).fontColor([COLOR_ICON_SECONDARY]);
            Text(this.emptyText()).fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
          }.layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
        } else {
          TargetGrid({
            model: this.gridModel,
            onToggle: (id: number): void => { this.onPick(id); },
            onMore: (): void => { this.loadMore(); }
          }).layoutWeight(1).width('100%');
        }
      }
      .width('calc(100% - 16vp)').height('72%')
      .padding({ left: 12, right: 12, top: 10, bottom: 12 + this.bottomSafe })
      .backgroundColor($r('app.color.surface')).borderRadius(20)
      .shadow({ radius: 12, color: '#26000000', offsetX: 0, offsetY: -2 })
      .margin({ left: 8, right: 8, bottom: 8 });
    }
    .width('100%').height('100%')
    .backgroundColor(Color.Transparent);
  }
}

@Builder
function buildTelegramTargetPicker(args: PickerDialogArgs) {
  TelegramTargetPickerView({
    request: args.request,
    onClose: args.onClose,
    onPickChat: args.onPickChat
  });
}

export function openTelegramTargetPicker(request: TelegramTargetPickerRequest): void {
  dialogController.open(request);
}

export function installTelegramTargetPicker(): void {
  registerTelegramTargetPicker((request: TelegramTargetPickerRequest): void => {
    dialogController.open(request);
  });
}
