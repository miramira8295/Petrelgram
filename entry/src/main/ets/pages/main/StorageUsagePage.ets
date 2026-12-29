import { common } from '@kit.AbilityKit';
import { storageStatistics } from '@kit.CoreFileKit';
import { showToast } from '../../util/toast';
import {
  DetailedStorageUsage, StorageCategory, ChatStorageUsage, CacheClearWithFreedResult,
  formatBytes, getDetailedStorageUsage, clearCacheSelectionAndGetFreed,
  canClearStorageCategory, applyCacheLimit
} from '../../store/StorageApi';
import {
  canDestructiveCacheActionProceed, ensureProtectedChats, isGroupProtected,
  protectedChatsState, protectedChatsVersion, protectedGroups, subscribeProtectedChats
} from '../../store/ProtectedChatsStore';
import { ensureSavedLocalRegistry, savedLocalTotalBytes, subscribeSavedLocal } from '../../store/SavedLocalRegistry';
import { ProtectedGroupRecord } from '../../util/protectedChatsModel';
import { CACHE_LIMIT_DEFAULT, CACHE_LIMIT_UNLIMITED } from '../../store/CacheLimit';
import { KEY_CACHE_LIMIT, setNumber } from '../../store/AppSettings';
import { getChatStore } from '../../tdkit/Globals';
import { ChatEntry } from '../../store/ChatEntry';
import { TdError } from '../../tdkit/TdTypes';
import {
  COLOR_DIVIDER, COLOR_PAGE_BG, COLOR_PRIMARY, COLOR_SURFACE,
  COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, COLOR_ON_PRIMARY
} from '../../util/theme';
import { plural, str } from '../../util/strings';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { logE } from '../../util/log';
import { readableContentWidth } from '../../util/contentWidth';
import { edgeBlurRadiusOf } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_ON_DEFAULT, EDGE_BLUR_TOP_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM, KEY_EDGE_BLUR_OTHER_TOP,
  KEY_EDGE_BLUR_TOP_ON, edgeBlurOtherBottomOn, edgeBlurOtherTopOn
} from '../../util/edgeBlurSetting';
import { KeyedListDataSource } from '../common/KeyedListDataSource';
import { AvatarView } from '../chatlist/AvatarView';
import { DownloadCenterStorageCard } from './DownloadCenterStorageCard';
import {
  CacheLimitPickerSheet, ClearCacheConfirmSheet, ClearCacheResultSheet
} from './DownloadProtectionSheets';
import { guardKey } from '../../util/keyGuard';

// 存储使用情况页：与下载中心共用顶部「应用缓存 + 永不清除」卡片，
// 提供「普通缓存上限」抽屉、按类型 / 按会话分段切换；受保护群标注「永不清除」并跳转单群缓存详情，
// 按类型与全量清理均排除例外群、带版本快照校验与释放结果抽屉。

const CARD_RADIUS: number = 18;
const DANGER: string = '#D9534F';
const SIDE_PADDING: number = 14;

interface StorageChatItem {
  chatId: number;
  title: string;
  initials: string;
  avatarPath: string;
  size: number;
  count: number;
  isProtected: boolean;
  isSavedMessages: boolean;
}

function storageChatKey(item: StorageChatItem): string {
  return `${item.chatId}_${item.size}_${item.count}_${item.isProtected ? 1 : 0}_${item.isSavedMessages ? 1 : 0}_${item.title}_${item.avatarPath}`;
}

@Entry
@Component
struct StorageUsagePage {
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();
  @StorageProp(KEY_EDGE_BLUR_ON) private edgeBlurOn: boolean = EDGE_BLUR_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_TOP_ON) private edgeBlurTopOn: boolean = EDGE_BLUR_TOP_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_BOTTOM_ON) private edgeBlurBottomOn: boolean = EDGE_BLUR_BOTTOM_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_OTHER_TOP) private edgeBlurOtherTop: string = EDGE_BLUR_FOLLOW;
  @StorageProp(KEY_EDGE_BLUR_OTHER_BOTTOM) private edgeBlurOtherBottom: string = EDGE_BLUR_FOLLOW;
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @StorageProp('screenWidthVp') screenW: number = 360;
  @StorageProp(KEY_CACHE_LIMIT) private cacheLimit: number = CACHE_LIMIT_DEFAULT;

  @State @Watch('syncChatsData') usage: DetailedStorageUsage | null = null;
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State loadError: string = '';
  @State syncWarning: string = '';
  @State actionKey: string = '';
  @State private activeTab: string = 'type';
  @State private localBytes: number = 0;
  @State private freeBytes: number = -1;
  @State private protectedCount: number = 0;
  @State private protectedPreview: ProtectedGroupRecord[] = [];
  @State private protectedLoadError: boolean = false;

  // 抽屉状态
  @State private limitSheetOpen: boolean = false;
  @State private clearConfirmOpen: boolean = false;
  @State private clearConfirmTitle: string = '';
  @State private clearConfirmSummary: string = '';
  @State private clearScopeChanged: boolean = false;
  @State private clearResultOpen: boolean = false;
  @State private clearResultFreed: number = 0;
  @State private clearResultKnown: boolean = true;
  @State private listViewH: number = 0;

  private pendingClearKey: string = '';
  private pendingClearCategory: StorageCategory | null = null;
  private pendingClearChatId: number = 0;
  private clearSnapshotVersion: number = -1;
  private active: boolean = false;
  private sequence: number = 0;
  private unsubProtected: (() => void) | null = null;
  private unsubSaved: (() => void) | null = null;
  private chatsData: KeyedListDataSource<StorageChatItem> = new KeyedListDataSource<StorageChatItem>('storage-chats');

  @Styles
  actionNormalStyle() {
    .backgroundColor(Color.Transparent).opacity(1).scale({ x: 1, y: 1 })
  }

  @Styles
  actionPressedStyle() {
    .backgroundColor($r('app.color.surface_alt')).opacity(0.74).scale({ x: 0.94, y: 0.94 })
  }

  @Styles
  rowNormalStyle() {
    .backgroundColor(COLOR_SURFACE).scale({ x: 1, y: 1 })
  }

  @Styles
  rowPressedStyle() {
    .backgroundColor($r('app.color.surface_alt')).scale({ x: 0.99, y: 0.99 })
  }

  aboutToAppear(): void {
    this.active = true;
    this.unsubProtected = subscribeProtectedChats((): void => {
      if (this.active) { this.syncProtectedState(); }
    });
    ensureProtectedChats(this.ctx()).then((): void => {
      if (this.active) { this.syncProtectedState(); }
    });
    this.unsubSaved = subscribeSavedLocal((): void => {
      if (this.active) { this.localBytes = savedLocalTotalBytes(); }
    });
    ensureSavedLocalRegistry(this.ctx()).then((): void => {
      if (this.active) { this.localBytes = savedLocalTotalBytes(); }
    });
    this.syncProtectedState();
    this.loadFreeSpace();
    this.load(true);
  }

  onPageShow(): void {
    if (!this.active) { return; }
    this.syncProtectedState();
    this.loadFreeSpace();
    if (!this.loading && !this.refreshing) {
      this.load(false);
    }
  }

  aboutToDisappear(): void {
    this.active = false;
    this.sequence++;
    this.unsubProtected?.();
    this.unsubProtected = null;
    this.unsubSaved?.();
    this.unsubSaved = null;
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private syncProtectedState(): void {
    this.protectedLoadError = protectedChatsState() === 'error';
    const list: ProtectedGroupRecord[] = protectedGroups();
    this.protectedCount = list.length;
    this.protectedPreview = list.slice(0, 3);
    if (this.clearConfirmOpen && this.clearSnapshotVersion >= 0 &&
      protectedChatsVersion() !== this.clearSnapshotVersion) {
      this.clearScopeChanged = true;
    }
    this.syncChatsData();
  }

  private loadFreeSpace(): void {
    storageStatistics.getFreeSize().then((bytes: number): void => {
      if (this.active && Number.isFinite(bytes) && bytes >= 0) {
        this.freeBytes = bytes;
      }
    }).catch((_e: Object): void => {});
  }

  private load(initial: boolean): void {
    const current = ++this.sequence;
    if (initial && this.usage === null) { this.loading = true; this.loadError = ''; }
    else { this.refreshing = true; this.syncWarning = ''; }
    getDetailedStorageUsage(50).then((value: DetailedStorageUsage): void => {
      if (!this.active || current !== this.sequence) { return; }
      this.usage = value;
      this.loading = false;
      this.refreshing = false;
      this.loadError = '';
      this.syncWarning = '';
    }).catch((error: TdError): void => {
      if (!this.active || current !== this.sequence) { return; }
      this.loading = false;
      this.refreshing = false;
      if (this.usage === null) { this.loadError = str('storage_unreadable'); }
      else { this.syncWarning = str('storage_refresh_failed'); }
      logE(`StorageUsagePage.load failed: ${error.message}`);
    });
  }

  private isSavedChat(chatId: number): boolean {
    if (chatId === 0) { return false; }
    const store = getChatStore();
    const entry: ChatEntry | undefined = store.entryOf(chatId);
    const selfId: number = store.selfUserId();
    return (entry !== undefined && entry.isSavedMessages) || (selfId > 0 && chatId === selfId);
  }

  private titleOf(chatId: number): string {
    if (chatId === 0) { return str('storage_other_chats'); }
    if (this.isSavedChat(chatId)) { return str('cl_saved_messages'); }
    const entry: ChatEntry | undefined = getChatStore().entryOf(chatId);
    return entry !== undefined && entry.title !== '' ? entry.title : str('storage_untitled_chat');
  }

  private initialsOf(chatId: number): string {
    if (chatId === 0) { return str('storage_other_initials'); }
    const entry: ChatEntry | undefined = getChatStore().entryOf(chatId);
    return entry !== undefined ? entry.initials : '?';
  }

  private avatarOf(chatId: number): string {
    if (chatId === 0 || this.isSavedChat(chatId)) { return ''; }
    return getChatStore().entryOf(chatId)?.avatarPath ?? '';
  }

  private syncChatsData(): void {
    const chats: ChatStorageUsage[] = this.usage !== null ? this.usage.chats : [];
    const items: StorageChatItem[] = chats.map((c: ChatStorageUsage): StorageChatItem => ({
      chatId: c.chatId,
      title: this.titleOf(c.chatId),
      initials: this.initialsOf(c.chatId),
      avatarPath: this.avatarOf(c.chatId),
      size: c.size,
      count: c.count,
      isProtected: c.chatId !== 0 && isGroupProtected(c.chatId),
      isSavedMessages: this.isSavedChat(c.chatId)
    }));
    this.chatsData.update(
      items,
      items.map((i: StorageChatItem): string => `${i.chatId}`),
      items.map((i: StorageChatItem): string => storageChatKey(i))
    );
  }

  private cardMaxWidth(): number {
    return readableContentWidth(this.screenW) - SIDE_PADDING * 2;
  }

  private share(size: number): number {
    const total = this.usage !== null ? this.usage.size : 0;
    return total > 0 ? Math.max(0.02, Math.min(1, size / total)) : 0;
  }

  private selectCacheLimit(limitBytes: number): void {
    this.limitSheetOpen = false;
    if (this.cacheLimit === limitBytes) { return; }
    setNumber(KEY_CACHE_LIMIT, limitBytes);
    applyCacheLimit(limitBytes, this.ctx()).then((): void => {
      if (this.active) { this.load(false); }
    }).catch((error: TdError): void => {
      logE(`StorageUsagePage.applyCacheLimit failed: ${error.message}`);
    });
  }

  private openProtectedGroups(): void {
    this.clearConfirmOpen = false;
    this.getUIContext().getRouter().pushUrl({ url: 'pages/main/ProtectedGroupsPage' }).catch((e: Error): void => {
      logE(`StorageUsagePage.openProtectedGroups failed: ${e.message}`);
    });
  }

  private openGroupDetail(item: StorageChatItem): void {
    const store = getChatStore();
    const params: Record<string, Object> = {};
    params['chatId'] = item.chatId;
    params['title'] = item.title;
    params['avatarPath'] = item.avatarPath;
    const entry: ChatEntry | undefined = store.entryOf(item.chatId);
    params['memberCount'] = store.supergroupMemberCount(item.chatId);
    params['isArchived'] = store.isArchived(item.chatId);
    params['isChannel'] = entry?.kind === 'channel';
    params['isPrivate'] = item.isSavedMessages || entry?.kind === 'private';
    params['isSavedMessages'] = item.isSavedMessages;
    this.getUIContext().getRouter().pushUrl({
      url: 'pages/main/GroupCacheDetailPage',
      params
    }).catch((e: Error): void => {
      logE(`StorageUsagePage.openGroupDetail failed: ${e.message}`);
    });
  }

  private openClearConfirm(
    key: string, title: string, summary: string, category: StorageCategory | null, chatId: number
  ): void {
    if (this.actionKey !== '') { return; }
    if (!canDestructiveCacheActionProceed()) {
      showToast(str('pg_card_error_banner'), 2000);
      return;
    }
    this.pendingClearKey = key;
    this.pendingClearCategory = category;
    this.pendingClearChatId = chatId;
    this.clearConfirmTitle = title;
    this.clearConfirmSummary = summary;
    this.clearSnapshotVersion = protectedChatsVersion();
    this.clearScopeChanged = false;
    this.clearConfirmOpen = true;
  }

  private executePendingClear(): void {
    if (this.actionKey !== '') { return; }
    if (protectedChatsVersion() !== this.clearSnapshotVersion) {
      this.clearScopeChanged = true;
      return;
    }
    const key: string = this.pendingClearKey;
    const category: StorageCategory | null = this.pendingClearCategory;
    const chatId: number = this.pendingClearChatId;
    const requireValidChat: boolean = key.startsWith('chat_');
    this.actionKey = key;
    clearCacheSelectionAndGetFreed(category, chatId, requireValidChat).then(
      (res: CacheClearWithFreedResult): void => {
        if (!this.active) { return; }
        this.actionKey = '';
        this.clearConfirmOpen = false;
        this.clearResultFreed = res.freedBytes;
        this.clearResultKnown = res.freedKnown;
        this.clearResultOpen = true;
        this.loadFreeSpace();
        this.load(false);
      }
    ).catch((error: TdError): void => {
      if (!this.active) { return; }
      this.actionKey = '';
      this.clearConfirmOpen = false;
      logE(`StorageUsagePage.clear failed: ${error.message}`);
      showToast($r('app.string.clear_failed_retry'), 1700);
    });
  }

  onBackPress(): boolean {
    if (this.clearResultOpen) { this.clearResultOpen = false; return true; }
    if (this.clearConfirmOpen) {
      if (this.actionKey === '') { this.clearConfirmOpen = false; }
      return true;
    }
    if (this.limitSheetOpen) { this.limitSheetOpen = false; return true; }
    return false;
  }

  @Builder
  header() {
    Row({ space: 8 }) {
      Row() {
        SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(25).fontColor([COLOR_TEXT_PRIMARY]);
      }.width(44).height(44).borderRadius(22).justifyContent(FlexAlign.Center)
      .stateStyles({ normal: this.actionNormalStyle, pressed: this.actionPressedStyle })
      .onClick((): void => this.getUIContext().getRouter().back());
      Text($r('app.string.storage_title')).fontSize(22).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
        .layoutWeight(1);
      Row() {
        if (this.refreshing) { LoadingProgress().width(18).height(18).color(COLOR_PRIMARY); }
        else { SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(20).fontColor([COLOR_PRIMARY]); }
      }.width(44).height(44).borderRadius(22).justifyContent(FlexAlign.Center)
      .enabled(!this.loading && !this.refreshing && this.actionKey === '')
      .stateStyles({ normal: this.actionNormalStyle, pressed: this.actionPressedStyle })
      .onClick((): void => this.load(false));
    }.width('100%').height(56).padding({ left: 8, right: 8 }).alignItems(VerticalAlign.Center);
  }

  @Builder
  loadingState() {
    Column({ space: 12 }) {
      LoadingProgress().width(34).height(34).color(COLOR_PRIMARY);
      Text($r('app.string.storage_loading')).fontSize(15).fontColor(COLOR_TEXT_PRIMARY);
      Text($r('app.string.storage_loading_sub')).fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
    }.width('100%').padding({ top: 72, bottom: 72 }).backgroundColor(COLOR_SURFACE)
      .borderRadius(CARD_RADIUS);
  }

  @Builder
  errorState() {
    Column({ space: 10 }) {
      SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(34).fontColor([DANGER]);
      Text($r('app.string.storage_load_failed')).fontSize(18).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
      Text(this.loadError).fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
      Text($r('app.string.settings_reload')).fontSize(14).fontColor(COLOR_ON_PRIMARY)
        .padding({ left: 17, right: 17, top: 10, bottom: 10 })
        .backgroundColor(COLOR_PRIMARY).borderRadius(20).onClick((): void => this.load(true));
    }.width('100%').padding({ top: 54, bottom: 54 }).backgroundColor(COLOR_SURFACE)
      .borderRadius(CARD_RADIUS);
  }

  @Builder
  limitTriggerCard() {
    Row({ space: 10 }) {
      Column({ space: 2 }) {
        Text($r('app.string.pg_ordinary_limit_title'))
          .fontSize(15).fontWeight(600).fontColor(COLOR_TEXT_PRIMARY);
        Text($r('app.string.pg_ordinary_limit_short_sub'))
          .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start);

      Text(this.cacheLimit === CACHE_LIMIT_UNLIMITED
        ? str('ms_cache_unlimited') : formatBytes(this.cacheLimit))
        .fontSize(13.5).fontWeight(600).fontColor(COLOR_PRIMARY);
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([COLOR_TEXT_SECONDARY]);
    }
    .width('100%')
    .padding({ left: 16, right: 14, top: 13, bottom: 13 })
    .backgroundColor(COLOR_SURFACE)
    .borderRadius(CARD_RADIUS)
    .borderWidth('1px')
    .borderColor($r('app.color.dc_line'))
    .onClick((): void => { this.limitSheetOpen = true; });
  }

  @Builder
  segmentedTabs() {
    Row({ space: 6 }) {
      Row() {
        Text($r('app.string.network_by_type'))
          .fontSize(13.5).fontWeight(600)
          .fontColor(this.activeTab === 'type' ? COLOR_ON_PRIMARY : COLOR_TEXT_PRIMARY);
      }
      .layoutWeight(1).height(36).borderRadius(18)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(this.activeTab === 'type' ? COLOR_PRIMARY : Color.Transparent)
      .onClick((): void => { this.activeTab = 'type'; });

      Row() {
        Text($r('app.string.storage_by_chat'))
          .fontSize(13.5).fontWeight(600)
          .fontColor(this.activeTab === 'chat' ? COLOR_ON_PRIMARY : COLOR_TEXT_PRIMARY);
      }
      .layoutWeight(1).height(36).borderRadius(18)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(this.activeTab === 'chat' ? COLOR_PRIMARY : Color.Transparent)
      .onClick((): void => { this.activeTab = 'chat'; });
    }
    .width('100%')
    .padding(4)
    .backgroundColor($r('app.color.dc_chip'))
    .borderRadius(22);
  }

  @Builder
  categoryRow(item: StorageCategory) {
    Column({ space: 7 }) {
      Row() {
        Text(item.label).fontSize(15.5).fontWeight(500).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
        if (this.actionKey === `category_${item.key}`) {
          LoadingProgress().width(17).height(17).color(COLOR_PRIMARY).margin({ right: 10 });
        }
        Text(formatBytes(item.size)).fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
        if (canClearStorageCategory(item)) {
          Text($r('app.string.clear')).fontSize(13).fontWeight(600).fontColor(COLOR_PRIMARY).margin({ left: 12 });
        }
      }.width('100%');
      Stack({ alignContent: Alignment.Start }) {
        Row().width('100%').height(5).borderRadius(3).backgroundColor($r('app.color.surface_alt'));
        Row().width(`${Math.round(this.share(item.size) * 100)}%`).height(5).borderRadius(3)
          .backgroundColor(COLOR_PRIMARY);
      }.width('100%').height(5);
      Text(plural('storage_file_count', item.count, item.count)).fontSize(11.5).fontColor(COLOR_TEXT_SECONDARY).width('100%');
    }
    .width('100%').padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .enabled(this.actionKey === '' && canClearStorageCategory(item))
    .stateStyles({ normal: this.rowNormalStyle, pressed: this.rowPressedStyle })
    .onClick((): void => {
      this.openClearConfirm(
        `category_${item.key}`,
        str('storage_clear_category', item.label),
        str('storage_clear_category_confirm', formatBytes(item.size), item.label),
        item,
        0
      );
    });
  }

  @Builder
  categoriesCard() {
    Column() {
      if (this.usage !== null) {
        ForEach(this.usage.categories, (item: StorageCategory, index: number) => {
          if (index > 0) { Divider().strokeWidth('1px').color(COLOR_DIVIDER).margin({ left: 14 }); }
          this.categoryRow(item);
        }, (item: StorageCategory): string =>
          `${item.key}_${item.size}_${item.count}_${item.fileTypes.join(',')}_${item.label}`);
      }
    }
    .width('100%').backgroundColor(COLOR_SURFACE).borderRadius(CARD_RADIUS)
    .borderWidth('1px').borderColor($r('app.color.dc_line')).clip(true);
  }

  @Builder
  chatsCard() {
    ListItemGroup() {
      LazyForEach(this.chatsData, (item: StorageChatItem) => {
        ListItem() {
          StorageChatRow({
            chatId: item.chatId,
            title: item.title,
            initials: item.initials,
            avatarPath: item.avatarPath,
            sizeBytes: item.size,
            fileCount: item.count,
            isProtected: item.isProtected,
            isSavedMessages: item.isSavedMessages,
            busy: this.actionKey === `chat_${item.chatId}`
          });
        }
        .enabled(this.actionKey === '' && item.chatId !== 0)
        .opacity(item.chatId === 0 ? 0.72 : 1)
        .stateStyles({ normal: this.rowNormalStyle, pressed: this.rowPressedStyle })
        .onClick((): void => {
          if (item.chatId === 0) { return; }
          if (item.isProtected) {
            this.openGroupDetail(item);
          } else {
            this.openClearConfirm(
              `chat_${item.chatId}`,
              str('storage_clear_chat', item.title),
              str('storage_clear_chat_confirm', formatBytes(item.size)),
              null,
              item.chatId
            );
          }
        });
      }, (item: StorageChatItem, index: number): string =>
        guardKey(this.chatsData.keyTableId, index, storageChatKey(item)));
    }
    .divider({ strokeWidth: '1px', color: COLOR_DIVIDER, startMargin: 66 })
    .width('100%').constraintSize({ maxWidth: this.cardMaxWidth() })
    .backgroundColor(COLOR_SURFACE).borderRadius(CARD_RADIUS)
    .borderWidth('1px').borderColor($r('app.color.dc_line')).clip(true);
  }

  @Builder
  emptyState() {
    Column({ space: 9 }) {
      SymbolGlyph($r('sys.symbol.checkmark_circle')).fontSize(38).fontColor([COLOR_PRIMARY]);
      Text($r('app.string.storage_empty')).fontSize(18).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
      Text($r('app.string.storage_empty_sub'))
        .fontSize(13).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center);
    }.width('100%').padding({ top: 44, bottom: 44 }).backgroundColor(COLOR_SURFACE)
      .borderRadius(CARD_RADIUS);
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      List({ space: 12 }) {
        if (this.syncWarning !== '') {
          ListItem() {
            Text(this.syncWarning).fontSize(12).fontColor('#FF9500').width('100%')
              .padding(10).backgroundColor('#12FF9500').borderRadius(10);
          }
          .width('100%').constraintSize({ maxWidth: this.cardMaxWidth() });
        }

        if (this.loading && this.usage === null) {
          ListItem() {
            this.loadingState();
          }
          .width('100%').constraintSize({ maxWidth: this.cardMaxWidth() });
        } else if (this.loadError !== '' && this.usage === null) {
          ListItem() {
            this.errorState();
          }
          .width('100%').constraintSize({ maxWidth: this.cardMaxWidth() });
        } else if (this.usage !== null) {
          ListItem() {
            DownloadCenterStorageCard({
              cacheBytes: this.usage.size,
              localBytes: this.localBytes,
              freeBytes: this.freeBytes,
              ordinaryLimit: this.cacheLimit,
              clearing: this.actionKey === 'all',
              protectedCount: this.protectedCount,
              protectedPreview: this.protectedPreview,
              protectedLoadError: this.protectedLoadError,
              showStorageLink: false,
              onClear: (): void => {
                this.openClearConfirm('all', str('dc_clear_cache'), str('dc_clear_ordinary_desc'), null, 0);
              },
              onOpenProtectedGroups: (): void => { this.openProtectedGroups(); },
              onRetryProtected: (): void => {
                ensureProtectedChats(this.ctx(), true).then((): void => { this.syncProtectedState(); });
              }
            });
          }
          .width('100%').constraintSize({ maxWidth: this.cardMaxWidth() });

          ListItem() {
            this.limitTriggerCard();
          }
          .width('100%').constraintSize({ maxWidth: this.cardMaxWidth() });

          if (this.usage.size <= 0) {
            ListItem() {
              this.emptyState();
            }
            .width('100%').constraintSize({ maxWidth: this.cardMaxWidth() });
          } else {
            ListItem() {
              this.segmentedTabs();
            }
            .width('100%').constraintSize({ maxWidth: this.cardMaxWidth() });

            if (this.activeTab === 'type' && this.usage.categories.length > 0) {
              ListItem() {
                this.categoriesCard();
              }
              .width('100%').constraintSize({ maxWidth: this.cardMaxWidth() });
            } else if (this.activeTab === 'chat' && this.usage.chats.length > 0) {
              this.chatsCard();
            }
          }
        }
      }
      .width('100%').height('100%').scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring)
      .cachedCount(4)
      .alignListItem(ListItemAlign.Center)
      .padding({ left: SIDE_PADDING, right: SIDE_PADDING })
      .contentStartOffset(this.topSafe + 56 + 6)
      .contentEndOffset(this.bottomSafe + 24)
      .attributeModifier(this.edgeBlur.bind(
        edgeBlurRadiusOf(
          edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop) ||
          edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)
        ),
        this.listViewH,
        edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop),
        edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)
      ))
      .clip(false)
      .onAreaChange((_o: Area, n: Area): void => {
        const h: number = n.height as number;
        if (h > 0 && Math.abs(h - this.listViewH) > 0.5) { this.listViewH = h; }
      });

      Column() {
        this.header();
      }
      .width('100%')
      .padding({ top: this.topSafe })
      .hitTestBehavior(HitTestMode.Transparent);

      if (this.limitSheetOpen) {
        CacheLimitPickerSheet({
          currentLimit: this.cacheLimit,
          onDismiss: (): void => { this.limitSheetOpen = false; },
          onSelect: (limitBytes: number): void => { this.selectCacheLimit(limitBytes); }
        });
      }

      if (this.clearConfirmOpen) {
        ClearCacheConfirmSheet({
          title: this.clearConfirmTitle,
          clearSummary: this.clearConfirmSummary,
          protectedCount: this.protectedCount,
          showLocalKeep: true,
          scopeChanged: this.clearScopeChanged,
          busy: this.actionKey !== '',
          onDismiss: (): void => { this.clearConfirmOpen = false; },
          onOpenProtected: (): void => { this.openProtectedGroups(); },
          onReverify: (): void => {
            this.syncProtectedState();
            this.clearSnapshotVersion = protectedChatsVersion();
            this.clearScopeChanged = false;
          },
          onConfirm: (): void => { this.executePendingClear(); }
        });
      }

      if (this.clearResultOpen) {
        ClearCacheResultSheet({
          freedBytes: this.clearResultFreed,
          freedKnown: this.clearResultKnown,
          protectedCount: this.protectedCount,
          onDismiss: (): void => { this.clearResultOpen = false; }
        });
      }
    }
    .width('100%').height('100%').backgroundColor(COLOR_PAGE_BG)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
  }
}

@Reusable
@Component
struct StorageChatRow {
  @Prop chatId: number = 0;
  @Prop title: string = '';
  @Prop initials: string = '';
  @Prop avatarPath: string = '';
  @Prop sizeBytes: number = 0;
  @Prop fileCount: number = 0;
  @Prop isProtected: boolean = false;
  @Prop isSavedMessages: boolean = false;
  @Prop busy: boolean = false;

  build() {
    Row({ space: 12 }) {
      AvatarView({
        avatarPath: this.avatarPath,
        initials: this.initials,
        colorSeed: this.chatId,
        avatarSize: 42,
        savedMessages: this.isSavedMessages
      });
      Column({ space: 3 }) {
        Row({ space: 6 }) {
          Text(this.title).fontSize(15).fontWeight(500).fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1);
        }
        .width('100%');
        Row({ space: 6 }) {
          if (this.isProtected) {
            Row({ space: 3 }) {
              SymbolGlyph($r('sys.symbol.checkmark_shield')).fontSize(11).fontColor([$r('app.color.dc_ok')]);
              Text($r('app.string.pg_never_clear')).fontSize(10.5).fontWeight(600).fontColor($r('app.color.dc_ok'));
            }
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .backgroundColor($r('app.color.dc_ok_soft'))
            .borderRadius(6);
          }
          Text(plural('storage_file_count', this.fileCount, this.fileCount))
            .fontSize(11.5).fontColor(COLOR_TEXT_SECONDARY);
        }
        .alignItems(VerticalAlign.Center);
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start);

      if (this.busy) {
        LoadingProgress().width(17).height(17).color(COLOR_PRIMARY);
      } else {
        Text(formatBytes(this.sizeBytes)).fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
        if (this.isProtected) {
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(13).fontColor([COLOR_TEXT_SECONDARY]);
        }
      }
    }
    .width('100%').height(64).padding({ left: 14, right: 14 })
    .alignItems(VerticalAlign.Center);
  }
}
