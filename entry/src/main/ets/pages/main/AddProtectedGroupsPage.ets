import { common } from '@kit.AbilityKit';
import {
  addProtectedGroupsPersistent, ensureProtectedChats, protectedChatIdSet
} from '../../store/ProtectedChatsStore';
import {
  isEligibleProtectedGroupKind, ProtectedGroupRecord
} from '../../util/protectedChatsModel';
import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { getChatStore } from '../../tdkit/Globals';
import { ChatEntry } from '../../store/ChatEntry';
import { AvatarView } from '../chatlist/AvatarView';
import { KeyedListDataSource } from '../common/KeyedListDataSource';
import { guardKey } from '../../util/keyGuard';
import { readableContentWidth } from '../../util/contentWidth';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { showToast } from '../../util/toast';
import { str } from '../../util/strings';
import {
  accentSoft, COLOR_DIVIDER, COLOR_ON_PRIMARY, COLOR_PAGE_BG, COLOR_PRIMARY,
  COLOR_SURFACE, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY
} from '../../util/theme';
import { logE } from '../../util/log';

// 添加例外页：拉取主列表 + 归档列表中全部私聊（含「我的收藏」与 Bot）、群组与频道（排除加密私聊，允许零缓存会话）。
// 清空搜索与切换类型筛选均保留已选；写入失败保留已选并显示内联警告与「重试添加」，绝不提前给成功反馈。

const SIDE_PADDING: number = 16;
const CARD_RADIUS: number = 18;
const FILTER_ALL: string = 'all';
const FILTER_PRIVATE: string = 'private';
const FILTER_GROUP: string = 'group';
const FILTER_CHANNEL: string = 'channel';

interface CandidateGroupRow {
  chatId: number;
  title: string;
  initials: string;
  avatarPath: string;
  memberCount: number;
  isArchived: boolean;
  isChannel: boolean;
  isPrivate: boolean;
  isSavedMessages: boolean;
  alreadyProtected: boolean;
  selected: boolean;
}

@Entry
@Component
struct AddProtectedGroupsPage {
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @StorageProp('screenWidthVp') screenW: number = 360;
  @State private loading: boolean = true;
  @State private saving: boolean = false;
  @State private saveFailed: boolean = false;
  @State private query: string = '';
  @State private kindFilter: string = FILTER_ALL;
  @State private hasAnyCandidates: boolean = false;
  @State private selectedCount: number = 0;
  @State private selectedChips: CandidateGroupRow[] = [];
  @State private filteredCount: number = 0;
  private allCandidates: CandidateGroupRow[] = [];
  private selectedIds: Set<number> = new Set<number>();
  private existingProtected: Set<number> = new Set<number>();
  private rowsData: KeyedListDataSource<CandidateGroupRow> =
    new KeyedListDataSource<CandidateGroupRow>('add-protected-groups');
  private readonly countFlipTransition: NumericTextTransition =
    new NumericTextTransition({ flipDirection: FlipDirection.UP, enableBlur: false });
  private active: boolean = false;

  aboutToAppear(): void {
    this.active = true;
    this.loadAllGroups();
  }

  aboutToDisappear(): void {
    this.active = false;
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private cardMaxWidth(): number {
    return readableContentWidth(this.screenW) - SIDE_PADDING * 2;
  }

  private async loadAllGroups(): Promise<void> {
    this.loading = true;
    try {
      await ensureProtectedChats(this.ctx());
      this.existingProtected = protectedChatIdSet();
      const store = getChatStore();
      await Promise.all([
        store.ensureFullyLoaded('main'),
        store.ensureFullyLoaded('archive')
      ]);
      if (!this.active) { return; }
      const seen = new Set<number>();
      const built: CandidateGroupRow[] = [];
      const selfId: number = store.selfUserId();
      const appendList = (entries: ChatEntry[], archived: boolean): void => {
        for (let i: number = 0; i < entries.length; i++) {
          const e = entries[i];
          if (seen.has(e.id) || !isEligibleProtectedGroupKind(e.kind)) {
            continue;
          }
          seen.add(e.id);
          const already: boolean = this.existingProtected.has(e.id);
          const isSaved: boolean = e.isSavedMessages || (selfId > 0 && e.id === selfId);
          const isPrivate: boolean = e.kind === 'private' || isSaved;
          built.push({
            chatId: e.id,
            title: isSaved ? str('cl_saved_messages') : (e.title !== '' ? e.title : str('storage_untitled_chat')),
            initials: e.initials,
            avatarPath: isSaved ? '' : e.avatarPath,
            memberCount: isPrivate ? 0 : store.supergroupMemberCount(e.id),
            isArchived: archived,
            isChannel: e.kind === 'channel',
            isPrivate,
            isSavedMessages: isSaved,
            alreadyProtected: already,
            selected: !already && this.selectedIds.has(e.id)
          });
        }
      };
      appendList(store.getChats('main'), false);
      appendList(store.getChats('archive'), true);
      if (selfId > 0) {
        const savedIdx: number = built.findIndex((r: CandidateGroupRow): boolean => r.isSavedMessages);
        if (savedIdx > 0) {
          const savedRow: CandidateGroupRow = built.splice(savedIdx, 1)[0];
          built.unshift(savedRow);
        } else if (savedIdx < 0) {
          const alreadySaved: boolean = this.existingProtected.has(selfId);
          built.unshift({
            chatId: selfId,
            title: str('cl_saved_messages'),
            initials: '★',
            avatarPath: '',
            memberCount: 0,
            isArchived: false,
            isChannel: false,
            isPrivate: true,
            isSavedMessages: true,
            alreadyProtected: alreadySaved,
            selected: !alreadySaved && this.selectedIds.has(selfId)
          });
        }
      }
      this.allCandidates = built;
      this.hasAnyCandidates = built.length > 0;
      this.rebuildFiltered();
    } catch (e) {
      logE(`AddProtectedGroupsPage.loadAllGroups failed: ${JSON.stringify(e)}`);
    } finally {
      if (this.active) {
        this.loading = false;
      }
    }
  }

  private toggleSelect(chatId: number): void {
    if (this.existingProtected.has(chatId) || this.saving) {
      return;
    }
    this.saveFailed = false;
    const next = new Set<number>(this.selectedIds);
    if (next.has(chatId)) {
      next.delete(chatId);
    } else {
      next.add(chatId);
    }
    this.selectedIds = next;
    this.selectedCount = next.size;
    this.rebuildFiltered();
  }

  private rebuildFiltered(): void {
    const needle: string = this.query.trim().toLowerCase();
    const visible: CandidateGroupRow[] = [];
    const chips: CandidateGroupRow[] = [];
    for (let i: number = 0; i < this.allCandidates.length; i++) {
      const c = this.allCandidates[i];
      const isSelected: boolean = !c.alreadyProtected && this.selectedIds.has(c.chatId);
      const updated: CandidateGroupRow = {
        chatId: c.chatId,
        title: c.title,
        initials: c.initials,
        avatarPath: c.avatarPath,
        memberCount: c.memberCount,
        isArchived: c.isArchived,
        isChannel: c.isChannel,
        isPrivate: c.isPrivate,
        isSavedMessages: c.isSavedMessages,
        alreadyProtected: c.alreadyProtected,
        selected: isSelected
      };
      if (isSelected) {
        chips.push(updated);
      }
      const matchesKind: boolean = this.kindFilter === FILTER_ALL ||
        (this.kindFilter === FILTER_PRIVATE ? c.isPrivate
          : (this.kindFilter === FILTER_CHANNEL ? c.isChannel : (!c.isChannel && !c.isPrivate)));
      if (matchesKind && (needle === '' || c.title.toLowerCase().indexOf(needle) >= 0)) {
        visible.push(updated);
      }
    }
    this.selectedChips = chips;
    this.filteredCount = visible.length;
    this.rowsData.update(
      visible,
      visible.map((r: CandidateGroupRow): string => `${r.chatId}`),
      visible.map((r: CandidateGroupRow): string =>
        `${r.chatId}|${r.selected ? 1 : 0}|${r.alreadyProtected ? 1 : 0}|${r.isChannel ? 1 : 0}|${r.isPrivate ? 1 : 0}|${r.isSavedMessages ? 1 : 0}|${r.title}|${r.avatarPath}`)
    );
  }

  private submitSelection(): void {
    if (this.saving || this.selectedIds.size === 0) {
      return;
    }
    const now: number = Date.now();
    const toAdd: ProtectedGroupRecord[] = [];
    for (let i: number = 0; i < this.allCandidates.length; i++) {
      const c = this.allCandidates[i];
      if (!c.alreadyProtected && this.selectedIds.has(c.chatId)) {
        toAdd.push({
          chatId: c.chatId,
          title: c.title,
          avatarPath: c.avatarPath,
          memberCount: c.memberCount,
          isArchived: c.isArchived,
          isChannel: c.isChannel,
          isPrivate: c.isPrivate,
          isSavedMessages: c.isSavedMessages,
          addedAt: now
        });
      }
    }
    if (toAdd.length === 0) { return; }
    this.saving = true;
    this.saveFailed = false;
    addProtectedGroupsPersistent(this.ctx(), toAdd).then((ok: boolean): void => {
      if (!this.active) { return; }
      this.saving = false;
      if (ok) {
        showToast(str('pg_added_n_toast', toAdd.length), 1800);
        this.getUIContext().getRouter().back();
      } else {
        // 写入失败：保留已选，展示内联警告和「重试添加 N 个群」，绝不提前展示成功态。
        this.saveFailed = true;
      }
    }).catch((_e: Object): void => {
      if (!this.active) { return; }
      this.saving = false;
      this.saveFailed = true;
    });
  }

  private subtitleOf(row: CandidateGroupRow): string {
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

  private selectFilter(next: string): void {
    if (this.kindFilter === next) { return; }
    this.kindFilter = next;
    this.rebuildFiltered();
  }

  @Builder
  private filterChip(value: string, label: Resource) {
    Text(label)
      .fontSize(13)
      .fontWeight(this.kindFilter === value ? 600 : 500)
      .fontColor(this.kindFilter === value ? COLOR_PRIMARY : COLOR_TEXT_SECONDARY)
      .padding({ left: 14, right: 14, top: 6, bottom: 6 })
      .backgroundColor(this.kindFilter === value ? accentSoft() : COLOR_SURFACE)
      .borderRadius(16)
      .borderWidth(this.kindFilter === value ? 0 : '1px')
      .borderColor($r('app.color.dc_line'))
      .onClick((): void => { this.selectFilter(value); });
  }

  private animateCount(): boolean {
    return powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180) > 0;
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

      Text($r('app.string.pg_add_title'))
        .fontSize(21).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
        .layoutWeight(1);
    }
    .width('100%').height(56)
    .padding({ left: 10, right: 14 })
    .alignItems(VerticalAlign.Center);
  }

  build() {
    Column() {
      Column() {
        this.header();
      }
      .width('100%')
      .padding({ top: this.topSafe });

      // 搜索框（清空关键词不丢失已选）
      Column() {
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
            this.rebuildFiltered();
          });
      }
      .width('100%')
      .constraintSize({ maxWidth: readableContentWidth(this.screenW) })
      .padding({ left: SIDE_PADDING, right: SIDE_PADDING, bottom: 10 });

      // 类型筛选（全部 / 私聊 / 群组 / 频道，切换不丢失已选）
      if (!this.loading && this.hasAnyCandidates) {
        Scroll() {
          Row({ space: 8 }) {
            this.filterChip(FILTER_ALL, $r('app.string.folder_icon_all'));
            this.filterChip(FILTER_PRIVATE, $r('app.string.folder_icon_private'));
            this.filterChip(FILTER_GROUP, $r('app.string.folder_icon_groups'));
            this.filterChip(FILTER_CHANNEL, $r('app.string.folder_icon_channels'));
          }
          .padding({ left: SIDE_PADDING, right: SIDE_PADDING, bottom: 10 });
        }
        .width('100%')
        .constraintSize({ maxWidth: readableContentWidth(this.screenW) })
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring);
      }

      // 已选会话胶囊条
      if (this.selectedChips.length > 0) {
        Scroll() {
          Row({ space: 8 }) {
            ForEach(this.selectedChips, (chip: CandidateGroupRow) => {
              Row({ space: 6 }) {
                AvatarView({
                  avatarPath: chip.avatarPath,
                  initials: chip.initials,
                  colorSeed: chip.chatId,
                  avatarSize: 22,
                  savedMessages: chip.isSavedMessages
                });
                Text(chip.title)
                  .fontSize(12.5).fontWeight(500).fontColor(COLOR_PRIMARY)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  .constraintSize({ maxWidth: 112 });
                SymbolGlyph($r('sys.symbol.xmark')).fontSize(11).fontColor([COLOR_PRIMARY]);
              }
              .padding({ left: 5, right: 9, top: 4, bottom: 4 })
              .backgroundColor(accentSoft())
              .borderRadius(16)
              .onClick((): void => { this.toggleSelect(chip.chatId); });
            }, (chip: CandidateGroupRow): string => `${chip.chatId}`);
          }
          .padding({ left: SIDE_PADDING, right: SIDE_PADDING, bottom: 10 });
        }
        .width('100%')
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring);
      }

      // 写入失败警告条
      if (this.saveFailed) {
        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
            .fontSize(16).fontColor([$r('app.color.dc_err')]);
          Text($r('app.string.pg_save_failed_inline'))
            .fontSize(12.5).fontColor($r('app.color.dc_err'))
            .layoutWeight(1);
        }
        .width('100%')
        .constraintSize({ maxWidth: this.cardMaxWidth() })
        .padding({ left: 12, right: 12, top: 9, bottom: 9 })
        .margin({ bottom: 10 })
        .backgroundColor($r('app.color.dc_err_soft'))
        .borderRadius(12);
      }

      if (this.loading) {
        Column({ space: 10 }) {
          LoadingProgress().width(30).height(30).color(COLOR_PRIMARY);
          Text($r('app.string.dc_loading')).fontSize(13.5).fontColor(COLOR_TEXT_SECONDARY);
        }
        .layoutWeight(1)
        .width('100%')
        .justifyContent(FlexAlign.Center);
      } else if (this.filteredCount === 0) {
        Column({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.person_2')).fontSize(40).fontColor([COLOR_TEXT_SECONDARY]).opacity(0.45);
          Text(this.query.trim() !== '' ? $r('app.string.dc_empty_title') : $r('app.string.pg_no_groups_available'))
            .fontSize(15).fontWeight(600).fontColor(COLOR_TEXT_PRIMARY);
          if (this.query.trim() !== '') {
            Button($r('app.string.dc_clear_search'))
              .height(34)
              .padding({ left: 16, right: 16 })
              .fontSize(13).fontWeight(600)
              .fontColor(COLOR_PRIMARY)
              .backgroundColor(accentSoft())
              .margin({ top: 6 })
              .onClick((): void => {
                this.query = '';
                this.rebuildFiltered();
              });
          }
        }
        .layoutWeight(1)
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ left: 24, right: 24 });
      } else {
        List() {
          ListItemGroup() {
            LazyForEach(this.rowsData, (row: CandidateGroupRow) => {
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

                  if (row.alreadyProtected) {
                    Text($r('app.string.pg_already_added'))
                      .fontSize(12).fontWeight(500).fontColor($r('app.color.dc_ok'))
                      .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                      .backgroundColor($r('app.color.dc_ok_soft'))
                      .borderRadius(10);
                  } else {
                    Row() {
                      if (row.selected) {
                        SymbolGlyph($r('sys.symbol.checkmark'))
                          .fontSize(12).fontWeight(FontWeight.Bold).fontColor([Color.White]);
                      }
                    }
                    .width(22).height(22).borderRadius(11)
                    .backgroundColor(row.selected ? COLOR_PRIMARY : Color.Transparent)
                    .borderWidth(row.selected ? 0 : 1.5)
                    .borderColor(COLOR_TEXT_SECONDARY)
                    .justifyContent(FlexAlign.Center);
                  }
                }
                .width('100%')
                .padding({ left: 14, right: 14, top: 10, bottom: 10 })
                .opacity(row.alreadyProtected ? 0.65 : 1)
                .alignItems(VerticalAlign.Center);
              }
              .enabled(!row.alreadyProtected)
              .onClick((): void => { this.toggleSelect(row.chatId); });
            }, (row: CandidateGroupRow, index: number): string =>
              guardKey(this.rowsData.keyTableId, index,
                `${row.chatId}|${row.selected ? 1 : 0}|${row.alreadyProtected ? 1 : 0}|${row.isChannel ? 1 : 0}|${row.isPrivate ? 1 : 0}|${row.isSavedMessages ? 1 : 0}|${row.title}|${row.avatarPath}`));
          }
          .divider({ strokeWidth: '1px', color: COLOR_DIVIDER, startMargin: 72 })
          .width('100%').constraintSize({ maxWidth: this.cardMaxWidth() })
          .backgroundColor(COLOR_SURFACE)
          .borderRadius(CARD_RADIUS)
          .borderWidth('1px')
          .borderColor($r('app.color.dc_line'))
          .clip(true);
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .cachedCount(4)
        .alignListItem(ListItemAlign.Center)
        .padding({ left: SIDE_PADDING, right: SIDE_PADDING })
        .contentEndOffset(16);
      }

      // 底部提交条
      Column() {
        Button() {
          Row({ space: 6 }) {
            if (this.saving) {
              LoadingProgress().width(16).height(16).color(COLOR_ON_PRIMARY);
            }
            Text(this.saveFailed
              ? str('pg_retry_add_prefix')
              : (this.selectedCount > 0 ? str('pg_add_n_prefix') : str('pg_add_pick_hint')))
              .fontSize(15.5).fontWeight(600).fontColor(COLOR_ON_PRIMARY);
            if (this.selectedCount > 0) {
              Text(`${this.selectedCount}`)
                .fontSize(15.5).fontWeight(700).fontColor(COLOR_ON_PRIMARY)
                .contentTransition(this.animateCount() ? this.countFlipTransition : undefined);
              Text($r('app.string.pg_add_n_suffix'))
                .fontSize(15.5).fontWeight(600).fontColor(COLOR_ON_PRIMARY);
            }
          }
        }
        .width('100%')
        .constraintSize({ maxWidth: this.cardMaxWidth() })
        .height(46)
        .borderRadius(23)
        .backgroundColor(this.selectedCount > 0 ? COLOR_PRIMARY : $r('app.color.dc_chip'))
        .enabled(this.selectedCount > 0 && !this.saving)
        .onClick((): void => { this.submitSelection(); });
      }
      .width('100%')
      .padding({ left: SIDE_PADDING, right: SIDE_PADDING, top: 10, bottom: 12 + this.bottomSafe })
      .alignItems(HorizontalAlign.Center)
      .backgroundColor(COLOR_SURFACE)
      .borderWidth({ top: '1px' })
      .borderColor($r('app.color.dc_line'));
    }
    .width('100%').height('100%')
    .backgroundColor(COLOR_PAGE_BG)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
  }
}
