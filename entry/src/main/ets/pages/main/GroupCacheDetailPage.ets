import { common } from '@kit.AbilityKit';
import {
  addProtectedGroupsPersistent, ensureProtectedChats, isGroupProtected, protectedGroupById,
  removeProtectedGroupPersistent, subscribeProtectedChats
} from '../../store/ProtectedChatsStore';
import { cacheRecordsForChat, ensureCacheRegistry } from '../../store/CacheRegistry';
import { CacheRecord } from '../../util/cacheRegistryModel';
import { DetailedStorageUsage, formatBytes, getDetailedStorageUsage } from '../../store/StorageApi';
import { getChatStore } from '../../tdkit/Globals';
import { ChatEntry, computeInitials } from '../../store/ChatEntry';
import { AvatarView } from '../chatlist/AvatarView';
import { KeyedListDataSource } from '../common/KeyedListDataSource';
import { RemoveProtectionConfirmSheet } from './DownloadProtectionSheets';
import { guardKey } from '../../util/keyGuard';
import { readableContentWidth } from '../../util/contentWidth';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { formatFileSize } from '../../util/formatFileSize';
import { formatTime } from '../../util/formatTime';
import { dcKindLabel } from '../../util/downloadCenterLabels';
import { DC_KIND_APK, DC_KIND_AUDIO, DC_KIND_PHOTO, DC_KIND_VIDEO, DC_KIND_VOICE } from '../../util/downloadCenterModel';
import { showToast } from '../../util/toast';
import { str } from '../../util/strings';
import {
  COLOR_DIVIDER, COLOR_PAGE_BG, COLOR_PRIMARY, COLOR_SURFACE,
  COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY
} from '../../util/theme';
import { logE } from '../../util/log';

// 单群缓存详情页：管理单个群的「永不清除」开关，查看当前群缓存占用及有明确来源记录的文件。
// 关闭保护会弹确认抽屉，且仅解除保护规则、绝不立即删除任何已缓存文件。

const SIDE_PADDING: number = 16;
const CARD_RADIUS: number = 18;

interface GroupCachedFileRow {
  fileId: number;
  name: string;
  kind: string;
  size: number;
  addedAt: number;
}

@Entry
@Component
struct GroupCacheDetailPage {
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @StorageProp('screenWidthVp') screenW: number = 360;
  @State private chatId: number = 0;
  @State private title: string = '';
  @State private initials: string = '?';
  @State private avatarPath: string = '';
  @State private memberCount: number = 0;
  @State private isArchived: boolean = false;
  @State private isChannel: boolean = false;
  @State private isPrivate: boolean = false;
  @State private isSavedMessages: boolean = false;
  @State private isProtected: boolean = false;
  @State private cacheBytes: number = -1;
  @State private fileCount: number = 0;
  @State private showRemoveSheet: boolean = false;
  @State private busy: boolean = false;
  private filesData: KeyedListDataSource<GroupCachedFileRow> =
    new KeyedListDataSource<GroupCachedFileRow>('group-cache-files');
  private unsubProtected: (() => void) | null = null;
  private active: boolean = false;

  aboutToAppear(): void {
    this.active = true;
    const raw = this.getUIContext().getRouter().getParams() as Record<string, Object> | undefined;
    if (raw !== undefined && raw !== null) {
      this.chatId = (raw['chatId'] as number | undefined) ?? 0;
      this.title = (raw['title'] as string | undefined) ?? '';
      this.avatarPath = (raw['avatarPath'] as string | undefined) ?? '';
      this.memberCount = (raw['memberCount'] as number | undefined) ?? 0;
      this.isArchived = (raw['isArchived'] as boolean | undefined) === true;
      this.isChannel = (raw['isChannel'] as boolean | undefined) === true;
      this.isPrivate = (raw['isPrivate'] as boolean | undefined) === true;
      this.isSavedMessages = (raw['isSavedMessages'] as boolean | undefined) === true;
    }
    this.hydrateMeta();
    this.unsubProtected = subscribeProtectedChats((): void => {
      if (this.active) { this.isProtected = isGroupProtected(this.chatId); }
    });
    ensureProtectedChats(this.ctx()).then((): void => {
      if (!this.active) { return; }
      this.hydrateMeta();
      this.isProtected = isGroupProtected(this.chatId);
    });
    this.loadCacheDetail();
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

  private hydrateMeta(): void {
    if (this.chatId === 0) { return; }
    const store = getChatStore();
    const selfId: number = store.selfUserId();
    const entry: ChatEntry | undefined = store.entryOf(this.chatId);
    const saved = protectedGroupById(this.chatId);
    const isSaved: boolean = this.isSavedMessages || (entry !== undefined && entry.isSavedMessages) ||
      (saved !== undefined && saved.isSavedMessages === true) || (selfId > 0 && this.chatId === selfId);
    this.isSavedMessages = isSaved;
    if (entry !== undefined) {
      if (entry.title !== '') { this.title = entry.title; }
      if (entry.avatarPath !== '') { this.avatarPath = entry.avatarPath; }
      const mc: number = store.supergroupMemberCount(this.chatId);
      if (mc > 0) { this.memberCount = mc; }
      this.isArchived = store.isArchived(this.chatId);
      this.isPrivate = isSaved || entry.kind === 'private';
      this.isChannel = !this.isPrivate && entry.kind === 'channel';
      this.initials = entry.initials !== '' ? entry.initials : computeInitials(this.title);
    } else if (saved !== undefined) {
      if (this.title === '') { this.title = saved.title; }
      if (this.avatarPath === '') { this.avatarPath = saved.avatarPath; }
      if (this.memberCount <= 0) { this.memberCount = saved.memberCount; }
      this.isArchived = saved.isArchived;
      this.isPrivate = isSaved || saved.isPrivate === true;
      this.isChannel = !this.isPrivate && saved.isChannel === true;
      this.initials = computeInitials(this.title);
    } else {
      if (isSaved) { this.isPrivate = true; }
      this.initials = computeInitials(this.title);
    }
    if (this.isSavedMessages) {
      this.title = str('cl_saved_messages');
      this.avatarPath = '';
      this.memberCount = 0;
    } else if (this.title === '') {
      this.title = str('storage_untitled_chat');
    }
    this.isProtected = isGroupProtected(this.chatId);
  }

  private loadCacheDetail(): void {
    if (this.chatId === 0) { return; }
    ensureCacheRegistry(this.ctx()).then((): void => {
      if (!this.active) { return; }
      const recs: CacheRecord[] = cacheRecordsForChat(this.chatId);
      const rows: GroupCachedFileRow[] = recs.map((r: CacheRecord): GroupCachedFileRow => ({
        fileId: r.fileId,
        name: r.name !== '' ? r.name : dcKindLabel(r.kind),
        kind: r.kind,
        size: r.size,
        addedAt: r.addedAt
      }));
      this.fileCount = rows.length;
      this.filesData.update(
        rows,
        rows.map((r: GroupCachedFileRow): string => `${r.fileId}`),
        rows.map((r: GroupCachedFileRow): string => `${r.fileId}|${r.size}|${r.addedAt}|${r.name}`)
      );
      if (this.cacheBytes < 0 && rows.length > 0) {
        let sum: number = 0;
        for (const r of rows) { sum += Math.max(0, r.size); }
        this.cacheBytes = sum;
      }
    }).catch((e: Object): void => {
      logE(`GroupCacheDetailPage.ensureCacheRegistry failed: ${JSON.stringify(e)}`);
    });

    getDetailedStorageUsage(100).then((usage: DetailedStorageUsage): void => {
      if (!this.active) { return; }
      const hit = usage.chats.find((c): boolean => c.chatId === this.chatId);
      this.cacheBytes = hit !== undefined ? hit.size : 0;
    }).catch((e: Object): void => {
      logE(`GroupCacheDetailPage.getDetailedStorageUsage failed: ${JSON.stringify(e)}`);
    });
  }

  private onToggleProtection(next: boolean): void {
    if (this.busy || this.chatId === 0) { return; }
    if (next === this.isProtected) { return; }
    if (!next) {
      this.showRemoveSheet = true;
      return;
    }
    this.busy = true;
    addProtectedGroupsPersistent(this.ctx(), [{
      chatId: this.chatId,
      title: this.title,
      avatarPath: this.avatarPath,
      memberCount: this.memberCount,
      isArchived: this.isArchived,
      isChannel: this.isChannel,
      isPrivate: this.isPrivate,
      isSavedMessages: this.isSavedMessages,
      addedAt: Date.now()
    }]).then((ok: boolean): void => {
      if (!this.active) { return; }
      this.busy = false;
      this.isProtected = isGroupProtected(this.chatId);
      showToast(ok ? str('pg_enabled_toast') : str('dc_action_failed'), 1800);
    }).catch((_e: Object): void => {
      if (!this.active) { return; }
      this.busy = false;
      this.isProtected = isGroupProtected(this.chatId);
      showToast(str('dc_action_failed'), 1800);
    });
  }

  private confirmRemoveProtection(): void {
    if (this.busy || this.chatId === 0) { return; }
    this.busy = true;
    removeProtectedGroupPersistent(this.ctx(), this.chatId).then((ok: boolean): void => {
      if (!this.active) { return; }
      this.busy = false;
      this.showRemoveSheet = false;
      this.isProtected = isGroupProtected(this.chatId);
      showToast(ok ? str('pg_removed_toast') : str('dc_action_failed'), 1800);
    }).catch((_e: Object): void => {
      if (!this.active) { return; }
      this.busy = false;
      this.showRemoveSheet = false;
      this.isProtected = isGroupProtected(this.chatId);
      showToast(str('dc_action_failed'), 1800);
    });
  }

  private subtitle(): string {
    const parts: string[] = [];
    if (this.isChannel) {
      parts.push(str('chat_header_kind_channel'));
      if (this.memberCount > 0) {
        parts.push(str('subtitle_subscribers', `${this.memberCount}`));
      }
    } else if (this.isPrivate || this.isSavedMessages) {
      parts.push(str('folder_icon_private'));
    } else if (this.memberCount > 0) {
      parts.push(str('pg_members_count', this.memberCount));
    }
    if (this.isArchived) {
      parts.push(str('pg_archived_tag'));
    }
    return parts.join(' · ');
  }

  private kindIcon(kind: string): Resource {
    if (kind === DC_KIND_VIDEO) { return $r('sys.symbol.video'); }
    if (kind === DC_KIND_PHOTO) { return $r('sys.symbol.picture'); }
    if (kind === DC_KIND_AUDIO) { return $r('sys.symbol.music_note_list'); }
    if (kind === DC_KIND_VOICE) { return $r('sys.symbol.mic'); }
    if (kind === DC_KIND_APK) { return $r('sys.symbol.square_grid_2x2'); }
    return $r('sys.symbol.doc_text');
  }

  onBackPress(): boolean {
    if (this.showRemoveSheet) {
      if (!this.busy) { this.showRemoveSheet = false; }
      return true;
    }
    return false;
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      Column() {
        Row({ space: 8 }) {
          Row() {
            SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(24).fontColor([COLOR_TEXT_PRIMARY]);
          }
          .width(42).height(42).borderRadius(21)
          .justifyContent(FlexAlign.Center)
          .onClick((): void => { this.getUIContext().getRouter().back(); });
          Text($r('app.string.pg_detail_title'))
            .fontSize(20).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
            .layoutWeight(1);
        }
        .width('100%').height(56)
        .padding({ left: 10, right: 14, top: this.topSafe })
        .alignItems(VerticalAlign.Center);

        List({ space: 12 }) {
          // 群头卡 + 永不清除开关
          ListItem() {
            Column({ space: 12 }) {
              Row({ space: 12 }) {
                AvatarView({
                  avatarPath: this.avatarPath,
                  initials: this.initials,
                  colorSeed: this.chatId,
                  avatarSize: 48,
                  savedMessages: this.isSavedMessages
                });
                Column({ space: 3 }) {
                  Text(this.title)
                    .fontSize(17).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                  if (this.subtitle() !== '') {
                    Text(this.subtitle())
                      .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                  }
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start);
              }
              .width('100%');

              Divider().strokeWidth('1px').color(COLOR_DIVIDER);

              Row({ space: 10 }) {
                SymbolGlyph($r('sys.symbol.checkmark_shield'))
                  .fontSize(20)
                  .fontColor([this.isProtected ? $r('app.color.dc_ok') : COLOR_TEXT_SECONDARY]);
                Column({ space: 2 }) {
                  Text($r('app.string.pg_never_clear'))
                    .fontSize(15).fontWeight(600).fontColor(COLOR_TEXT_PRIMARY);
                  Text($r('app.string.pg_never_clear_sub'))
                    .fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start);
                Toggle({ type: ToggleType.Switch, isOn: this.isProtected })
                  .selectedColor(COLOR_PRIMARY)
                  .enabled(!this.busy)
                  .onChange((next: boolean): void => { this.onToggleProtection(next); });
              }
              .width('100%');

              Divider().strokeWidth('1px').color(COLOR_DIVIDER);

              Row() {
                Text($r('app.string.pg_group_cache_size'))
                  .fontSize(14).fontColor(COLOR_TEXT_SECONDARY)
                  .layoutWeight(1);
                Text(this.cacheBytes < 0 ? '--' : formatBytes(this.cacheBytes))
                  .fontSize(15).fontWeight(600).fontColor(COLOR_TEXT_PRIMARY);
              }
              .width('100%');
            }
            .width('100%')
            .padding(16)
            .backgroundColor(COLOR_SURFACE)
            .borderRadius(CARD_RADIUS)
            .borderWidth('1px')
            .borderColor($r('app.color.dc_line'));
          }
          .width('100%').constraintSize({ maxWidth: this.cardMaxWidth() });

          // 已记录的群缓存文件列表
          if (this.fileCount === 0) {
            ListItem() {
              Column({ space: 8 }) {
                SymbolGlyph($r('sys.symbol.folder')).fontSize(36).fontColor([COLOR_TEXT_SECONDARY]).opacity(0.45);
                Text($r('app.string.pg_detail_empty_title'))
                  .fontSize(15).fontWeight(600).fontColor(COLOR_TEXT_PRIMARY);
                Text($r('app.string.pg_detail_empty_sub'))
                  .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center);
              }
              .width('100%')
              .padding({ left: 24, right: 24, top: 36, bottom: 36 })
              .backgroundColor(COLOR_SURFACE)
              .borderRadius(CARD_RADIUS)
              .borderWidth('1px')
              .borderColor($r('app.color.dc_line'))
              .alignItems(HorizontalAlign.Center);
            }
            .width('100%').constraintSize({ maxWidth: this.cardMaxWidth() });
          } else {
            ListItemGroup() {
              LazyForEach(this.filesData, (item: GroupCachedFileRow) => {
                ListItem() {
                  Row({ space: 12 }) {
                    Row() {
                      SymbolGlyph(this.kindIcon(item.kind)).fontSize(18).fontColor([COLOR_PRIMARY]);
                    }
                    .width(40).height(40).borderRadius(11)
                    .backgroundColor($r('app.color.surface_alt'))
                    .justifyContent(FlexAlign.Center);

                    Column({ space: 3 }) {
                      Text(item.name)
                        .fontSize(14.5).fontWeight(600).fontColor(COLOR_TEXT_PRIMARY)
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                      Text(`${item.size > 0 ? formatFileSize(item.size) : dcKindLabel(item.kind)}` +
                        (item.addedAt > 0
                          ? ` · ${formatTime(Math.floor(item.addedAt / 1000), Math.floor(Date.now() / 1000))}` : ''))
                        .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start);
                  }
                  .width('100%')
                  .padding({ left: 14, right: 14, top: 10, bottom: 10 })
                  .alignItems(VerticalAlign.Center);
                }
              }, (item: GroupCachedFileRow, index: number): string =>
                guardKey(this.filesData.keyTableId, index, `${item.fileId}|${item.size}|${item.addedAt}`));
            }
            .divider({ strokeWidth: '1px', color: COLOR_DIVIDER, startMargin: 66 })
            .width('100%').constraintSize({ maxWidth: this.cardMaxWidth() })
            .backgroundColor(COLOR_SURFACE)
            .borderRadius(CARD_RADIUS)
            .borderWidth('1px')
            .borderColor($r('app.color.dc_line'))
            .clip(true);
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
      .width('100%').height('100%');

      if (this.showRemoveSheet) {
        RemoveProtectionConfirmSheet({
          groupTitle: this.title,
          busy: this.busy,
          onDismiss: (): void => {
            this.showRemoveSheet = false;
            this.isProtected = isGroupProtected(this.chatId);
          },
          onConfirm: (): void => { this.confirmRemoveProtection(); }
        });
      }
    }
    .width('100%').height('100%')
    .backgroundColor(COLOR_PAGE_BG)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
  }
}
