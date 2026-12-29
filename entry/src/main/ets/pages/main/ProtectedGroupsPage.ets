import { common } from '@kit.AbilityKit';
import {
  ensureProtectedChats, protectedChatsState, protectedGroups, subscribeProtectedChats,
  syncProtectedGroupMetadata
} from '../../store/ProtectedChatsStore';
import { ProtectedGroupRecord, ProtectedLoadState } from '../../util/protectedChatsModel';
import { DetailedStorageUsage, formatBytes, getDetailedStorageUsage } from '../../store/StorageApi';
import { getChatStore } from '../../tdkit/Globals';
import { ChatEntry, computeInitials } from '../../store/ChatEntry';
import { AvatarView } from '../chatlist/AvatarView';
import { KeyedListDataSource } from '../common/KeyedListDataSource';
import { guardKey } from '../../util/keyGuard';
import { readableContentWidth } from '../../util/contentWidth';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { str } from '../../util/strings';
import {
  accentSoft, COLOR_DIVIDER, COLOR_ON_PRIMARY, COLOR_PAGE_BG, COLOR_PRIMARY,
  COLOR_SURFACE, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY
} from '../../util/theme';
import { logE } from '../../util/log';

// 例外群（永不清除）管理页：展示当前账号槽位下所有受保护的群聊。
// 支持 >=5 群自动展开搜索框、fail-safe 读取失败兜底重试、以及点进单群缓存详情页。

const SIDE_PADDING: number = 16;
const CARD_RADIUS: number = 18;
const SEARCH_THRESHOLD: number = 5;

interface ProtectedGroupRow {
  chatId: number;
  title: string;
  initials: string;
  avatarPath: string;
  memberCount: number;
  isArchived: boolean;
  isChannel: boolean;
  isPrivate: boolean;
  isSavedMessages: boolean;
  cacheBytes: number;
}

@Entry
@Component
struct ProtectedGroupsPage {
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @StorageProp('screenWidthVp') screenW: number = 360;
  @State private loadState: ProtectedLoadState = 'loading';
  @State private totalCount: number = 0;
  @State private filteredCount: number = 0;
  @State private query: string = '';
  @State private retrying: boolean = false;
  private allGroups: ProtectedGroupRecord[] = [];
  private sizeByChat: Map<number, number> = new Map<number, number>();
  private rowsData: KeyedListDataSource<ProtectedGroupRow> =
    new KeyedListDataSource<ProtectedGroupRow>('protected-groups');
  private unsubProtected: (() => void) | null = null;
  private active: boolean = false;

  aboutToAppear(): void {
    this.active = true;
    this.unsubProtected = subscribeProtectedChats((): void => {
      if (this.active) { this.refreshFromStore(); }
    });
    ensureProtectedChats(this.ctx()).then((): void => {
      if (!this.active) { return; }
      this.syncMetadataFromChatStore();
      this.refreshFromStore();
    });
    this.refreshFromStore();
    this.loadChatSizes();
  }

  onPageShow(): void {
    if (!this.active) { return; }
    this.syncMetadataFromChatStore();
    this.refreshFromStore();
    this.loadChatSizes();
  }

  aboutToDisappear(): void {
    this.active = false;
    this.unsubProtected?.();
    this.unsubProtected = null;
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private cardMaxWidth(): number {
    return readableContentWidth(this.screenW) - SIDE_PADDING * 2;
  }

  private syncMetadataFromChatStore(): void {
    const store = getChatStore();
    const selfId: number = store.selfUserId();
    const list: ProtectedGroupRecord[] = protectedGroups();
    for (let i: number = 0; i < list.length; i++) {
      const rec = list[i];
      const entry: ChatEntry | undefined = store.entryOf(rec.chatId);
      const isSaved: boolean = (entry !== undefined && entry.isSavedMessages) ||
        rec.isSavedMessages === true || (selfId > 0 && rec.chatId === selfId);
      if (entry === undefined && !isSaved) { continue; }
      const isPrivate: boolean = isSaved || (entry !== undefined ? entry.kind === 'private' : rec.isPrivate === true);
      const isChannel: boolean = !isPrivate && (entry !== undefined ? entry.kind === 'channel' : rec.isChannel === true);
      const members: number = isPrivate ? 0 : store.supergroupMemberCount(rec.chatId);
      const archived: boolean = entry !== undefined ? store.isArchived(rec.chatId) : rec.isArchived;
      syncProtectedGroupMetadata(
        rec.chatId,
        isSaved ? str('cl_saved_messages') : (entry !== undefined && entry.title !== '' ? entry.title : rec.title),
        isSaved ? '' : (entry !== undefined && entry.avatarPath !== '' ? entry.avatarPath : rec.avatarPath),
        members > 0 ? members : rec.memberCount,
        archived,
        isChannel,
        isPrivate,
        isSaved
      );
    }
  }

  private loadChatSizes(): void {
    getDetailedStorageUsage(100).then((usage: DetailedStorageUsage): void => {
      if (!this.active) { return; }
      const next = new Map<number, number>();
      for (const c of usage.chats) {
        if (c.chatId !== 0) { next.set(c.chatId, c.size); }
      }
      this.sizeByChat = next;
      this.rebuildRows();
    }).catch((e: Object): void => {
      logE(`ProtectedGroupsPage.loadChatSizes failed: ${JSON.stringify(e)}`);
    });
  }

  private refreshFromStore(): void {
    this.loadState = protectedChatsState();
    this.allGroups = protectedGroups();
    this.totalCount = this.allGroups.length;
    if (this.totalCount < SEARCH_THRESHOLD && this.query !== '') {
      this.query = '';
    }
    this.rebuildRows();
  }

  private rebuildRows(): void {
    const store = getChatStore();
    const selfId: number = store.selfUserId();
    const needle: string = this.query.trim().toLowerCase();
    const rows: ProtectedGroupRow[] = [];
    for (let i: number = 0; i < this.allGroups.length; i++) {
      const rec = this.allGroups[i];
      const entry: ChatEntry | undefined = store.entryOf(rec.chatId);
      const isSaved: boolean = (entry !== undefined && entry.isSavedMessages) ||
        rec.isSavedMessages === true || (selfId > 0 && rec.chatId === selfId);
      const title: string = isSaved
        ? str('cl_saved_messages')
        : (entry !== undefined && entry.title !== ''
          ? entry.title : (rec.title !== '' ? rec.title : str('storage_untitled_chat')));
      if (needle !== '' && title.toLowerCase().indexOf(needle) < 0) {
        continue;
      }
      const isPrivate: boolean = isSaved || (entry !== undefined ? entry.kind === 'private' : (rec.isPrivate === true));
      const isChannel: boolean = !isPrivate && (entry !== undefined ? entry.kind === 'channel' : (rec.isChannel === true));
      const avatarPath: string = isSaved
        ? '' : (entry !== undefined && entry.avatarPath !== '' ? entry.avatarPath : rec.avatarPath);
      const memberCount: number = isPrivate ? 0 : (store.supergroupMemberCount(rec.chatId) || rec.memberCount);
      const isArchived: boolean = entry !== undefined ? store.isArchived(rec.chatId) : rec.isArchived;
      rows.push({
        chatId: rec.chatId,
        title,
        initials: entry !== undefined && entry.initials !== '' ? entry.initials : computeInitials(title),
        avatarPath,
        memberCount,
        isArchived,
        isChannel,
        isPrivate,
        isSavedMessages: isSaved,
        cacheBytes: this.sizeByChat.get(rec.chatId) ?? -1
      });
    }
    this.filteredCount = rows.length;
    this.rowsData.update(
      rows,
      rows.map((r: ProtectedGroupRow): string => `${r.chatId}`),
      rows.map((r: ProtectedGroupRow): string =>
        `${r.chatId}|${r.title}|${r.avatarPath}|${r.memberCount}|${r.isArchived ? 1 : 0}|${r.isChannel ? 1 : 0}|${r.isPrivate ? 1 : 0}|${r.isSavedMessages ? 1 : 0}|${r.cacheBytes}`)
    );
  }

  private retryLoad(): void {
    if (this.retrying) { return; }
    this.retrying = true;
    ensureProtectedChats(this.ctx(), true).finally((): void => {
      if (!this.active) { return; }
      this.retrying = false;
      this.syncMetadataFromChatStore();
      this.refreshFromStore();
    });
  }

  private openAddGroups(): void {
    this.getUIContext().getRouter().pushUrl({ url: 'pages/main/AddProtectedGroupsPage' }).catch((e: Error): void => {
      logE(`ProtectedGroupsPage.openAddGroups failed: ${e.message}`);
    });
  }

  private openGroupDetail(row: ProtectedGroupRow): void {
    const params: Record<string, Object> = {};
    params['chatId'] = row.chatId;
    params['title'] = row.title;
    params['avatarPath'] = row.avatarPath;
    params['memberCount'] = row.memberCount;
    params['isArchived'] = row.isArchived;
    params['isChannel'] = row.isChannel;
    params['isPrivate'] = row.isPrivate;
    params['isSavedMessages'] = row.isSavedMessages;
    this.getUIContext().getRouter().pushUrl({
      url: 'pages/main/GroupCacheDetailPage',
      params
    }).catch((e: Error): void => {
      logE(`ProtectedGroupsPage.openGroupDetail failed: ${e.message}`);
    });
  }

  private subtitleOf(row: ProtectedGroupRow): string {
    const parts: string[] = [];
    if (row.isChannel) {
      parts.push(str('chat_header_kind_channel'));
      if (row.memberCount > 0) {
        parts.push(str('subtitle_subscribers', `${row.memberCount}`));
      }
    } else if (row.isPrivate || row.isSavedMessages) {
      parts.push(str('folder_icon_private'));
    } else if (row.memberCount > 0) {
      parts.push(str('pg_members_count', row.memberCount));
    }
    if (row.isArchived) {
      parts.push(str('pg_archived_tag'));
    }
    return parts.join(' · ');
  }

  @Builder
  private header() {
    Row({ space: 8 }) {
      Row() {
        SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(24).fontColor([COLOR_TEXT_PRIMARY]);
      }
      .width(42).height(42).borderRadius(21)
      .justifyContent(FlexAlign.Center)
      .onClick((): void => { this.getUIContext().getRouter().back(); });

      Text($r('app.string.pg_title'))
        .fontSize(21).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
        .layoutWeight(1);

      if (this.loadState === 'ready') {
        Row() {
          SymbolGlyph($r('sys.symbol.plus')).fontSize(20).fontColor([COLOR_PRIMARY]);
        }
        .width(40).height(40).borderRadius(20)
        .backgroundColor(accentSoft())
        .justifyContent(FlexAlign.Center)
        .accessibilityText($r('app.string.pg_add_btn'))
        .onClick((): void => { this.openAddGroups(); });
      }
    }
    .width('100%').height(56)
    .padding({ left: 10, right: 14 })
    .alignItems(VerticalAlign.Center);
  }

  @Builder
  private heroCard() {
    Column({ space: 10 }) {
      Row({ space: 12 }) {
        Row() {
          SymbolGlyph($r('sys.symbol.checkmark_shield'))
            .fontSize(24).fontColor([$r('app.color.dc_ok')]);
        }
        .width(46).height(46).borderRadius(23)
        .backgroundColor($r('app.color.dc_ok_soft'))
        .justifyContent(FlexAlign.Center)
        Column({ space: 3 }) {
          Text($r('app.string.pg_hero_title'))
            .fontSize(16.5).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
          Text($r('app.string.pg_hero_sub'))
            .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start);
      }
      .width('100%');

      if (this.loadState === 'ready') {
        Button() {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.plus')).fontSize(15).fontColor([COLOR_ON_PRIMARY]);
            Text($r('app.string.pg_add_btn')).fontSize(14.5).fontWeight(600).fontColor(COLOR_ON_PRIMARY);
          }
        }
        .width('100%')
        .height(42)
        .borderRadius(21)
        .backgroundColor(COLOR_PRIMARY)
        .onClick((): void => { this.openAddGroups(); });
      }
    }
    .width('100%')
    .padding(16)
    .backgroundColor(COLOR_SURFACE)
    .borderRadius(CARD_RADIUS)
    .borderWidth('1px')
    .borderColor($r('app.color.dc_line'));
  }

  @Builder
  private errorCard() {
    Column({ space: 10 }) {
      Row() {
        SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
          .fontSize(24).fontColor([$r('app.color.dc_warn')]);
      }
      .width(48).height(48).borderRadius(24)
      .backgroundColor($r('app.color.dc_warn_soft'))
      .justifyContent(FlexAlign.Center)
      Text($r('app.string.pg_load_error_title'))
        .fontSize(16).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
      Text($r('app.string.pg_load_error_desc'))
        .fontSize(13).fontColor(COLOR_TEXT_SECONDARY)
        .textAlign(TextAlign.Center);
      Button() {
        Row({ space: 6 }) {
          if (this.retrying) {
            LoadingProgress().width(16).height(16).color(COLOR_ON_PRIMARY);
          }
          Text($r('app.string.pg_reload_btn')).fontSize(14.5).fontWeight(600).fontColor(COLOR_ON_PRIMARY);
        }
      }
      .height(40)
      .padding({ left: 22, right: 22 })
      .borderRadius(20)
      .backgroundColor(COLOR_PRIMARY)
      .enabled(!this.retrying)
      .onClick((): void => { this.retryLoad(); });
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 28, bottom: 28 })
    .backgroundColor(COLOR_SURFACE)
    .borderRadius(CARD_RADIUS)
    .borderWidth('1px')
    .borderColor($r('app.color.dc_line'))
    .alignItems(HorizontalAlign.Center);
  }

  @Builder
  private emptyCard() {
    Column({ space: 8 }) {
      SymbolGlyph($r('sys.symbol.checkmark_shield')).fontSize(38).fontColor([COLOR_TEXT_SECONDARY]).opacity(0.45);
      Text(this.query.trim() !== '' ? $r('app.string.dc_empty_title') : $r('app.string.pg_empty_title'))
        .fontSize(15).fontWeight(600).fontColor(COLOR_TEXT_PRIMARY);
      Text(this.query.trim() !== '' ? $r('app.string.dc_empty_sub') : $r('app.string.pg_empty_sub'))
        .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center);
    }
    .width('100%')
    .padding({ left: 24, right: 24, top: 38, bottom: 38 })
    .backgroundColor(COLOR_SURFACE)
    .borderRadius(CARD_RADIUS)
    .borderWidth('1px')
    .borderColor($r('app.color.dc_line'))
    .alignItems(HorizontalAlign.Center);
  }

  build() {
    Column() {
      Column() {
        this.header();
      }
      .width('100%')
      .padding({ top: this.topSafe });

      List({ space: 12 }) {
        ListItem() {
          this.heroCard();
        }
        .width('100%').constraintSize({ maxWidth: this.cardMaxWidth() });

        if (this.loadState === 'error') {
          ListItem() {
            this.errorCard();
          }
          .width('100%').constraintSize({ maxWidth: this.cardMaxWidth() });
        } else if (this.loadState === 'loading') {
          ListItem() {
            Column({ space: 10 }) {
              LoadingProgress().width(30).height(30).color(COLOR_PRIMARY);
              Text($r('app.string.dc_loading')).fontSize(13.5).fontColor(COLOR_TEXT_SECONDARY);
            }
            .width('100%').padding({ top: 44, bottom: 44 })
            .backgroundColor(COLOR_SURFACE).borderRadius(CARD_RADIUS);
          }
          .width('100%').constraintSize({ maxWidth: this.cardMaxWidth() });
        } else {
          if (this.totalCount >= SEARCH_THRESHOLD) {
            ListItem() {
              Search({ value: this.query, placeholder: $r('app.string.pg_search_hint') })
                .width('100%')
                .height(40)
                .backgroundColor(COLOR_SURFACE)
                .borderRadius(12)
                .borderWidth('1px')
                .borderColor($r('app.color.dc_line'))
                .placeholderColor(COLOR_TEXT_SECONDARY)
                .fontColor(COLOR_TEXT_PRIMARY)
                .textFont({ size: 14 })
                .cancelButton({ style: CancelButtonStyle.INPUT })
                .onChange((val: string): void => {
                  this.query = val;
                  this.rebuildRows();
                });
            }
            .width('100%').constraintSize({ maxWidth: this.cardMaxWidth() });
          }

          if (this.filteredCount === 0) {
            ListItem() {
              this.emptyCard();
            }
            .width('100%').constraintSize({ maxWidth: this.cardMaxWidth() });
          } else {
            ListItemGroup() {
              LazyForEach(this.rowsData, (row: ProtectedGroupRow) => {
                ListItem() {
                  Row({ space: 12 }) {
                    AvatarView({
                      avatarPath: row.avatarPath,
                      initials: row.initials,
                      colorSeed: row.chatId,
                      avatarSize: 46,
                      savedMessages: row.isSavedMessages
                    });
                    Column({ space: 3 }) {
                      Text(row.title)
                        .fontSize(15.5).fontWeight(600).fontColor(COLOR_TEXT_PRIMARY)
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                      if (this.subtitleOf(row) !== '') {
                        Text(this.subtitleOf(row))
                          .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
                          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                      }
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start);

                    if (row.cacheBytes > 0) {
                      Text(formatBytes(row.cacheBytes))
                        .fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
                    }
                    SymbolGlyph($r('sys.symbol.chevron_right'))
                      .fontSize(14).fontColor([COLOR_TEXT_SECONDARY]);
                  }
                  .width('100%')
                  .padding({ left: 14, right: 14, top: 11, bottom: 11 })
                  .alignItems(VerticalAlign.Center);
                }
                .onClick((): void => { this.openGroupDetail(row); });
              }, (row: ProtectedGroupRow, index: number): string =>
                guardKey(this.rowsData.keyTableId, index,
                  `${row.chatId}|${row.title}|${row.avatarPath}|${row.memberCount}|${row.isArchived ? 1 : 0}|${row.isChannel ? 1 : 0}|${row.isPrivate ? 1 : 0}|${row.isSavedMessages ? 1 : 0}|${row.cacheBytes}`));
            }
            .divider({ strokeWidth: '1px', color: COLOR_DIVIDER, startMargin: 72 })
            .width('100%').constraintSize({ maxWidth: this.cardMaxWidth() })
            .backgroundColor(COLOR_SURFACE)
            .borderRadius(CARD_RADIUS)
            .borderWidth('1px')
            .borderColor($r('app.color.dc_line'))
            .clip(true);
          }
        }
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .cachedCount(4)
      .alignListItem(ListItemAlign.Center)
      .padding({ left: SIDE_PADDING, right: SIDE_PADDING })
      .contentStartOffset(4)
      .contentEndOffset(this.bottomSafe + 24);
    }
    .width('100%').height('100%')
    .backgroundColor(COLOR_PAGE_BG)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
  }
}
