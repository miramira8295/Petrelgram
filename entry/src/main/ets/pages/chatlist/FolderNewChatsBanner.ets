import { FolderChatSummary, getFolderChatSummaries } from '../../store/FolderApi';
import { FOLDER_NEW_CHATS_EPOCH, getFolderNewChatsStore } from '../../store/FolderNewChatsStore';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { str } from '../../util/strings';
import { showToast } from '../../util/toast';
import { COLOR_ICON_SECONDARY, COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY } from '../../util/theme';
import { AvatarView } from './AvatarView';
import { avatarInitialOf } from '../../util/avatarInitial';
import { TdError } from '../../tdkit/TdTypes';
import { logE } from '../../util/log';
import { KEY_WIDTH_BREAKPOINT, WIDTH_BP_SM } from '../../util/layoutBreakpoint';
import { adaptiveSheetPreferType } from '../../util/adaptiveSheet';

// 订阅链接文件夹（t.me/addlist/...）新会话提醒横幅与勾选加入 Sheet。
// 仅在存在待加入的新会话时渲染，对普通文件夹零渲染开销。
@Component
export struct FolderNewChatsBanner {
  @Prop @Watch('syncPending') folderId: number = 0;
  @Prop folderTitle: string = '';
  @StorageProp(FOLDER_NEW_CHATS_EPOCH) @Watch('syncPending') private epoch: number = 0;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp(KEY_WIDTH_BREAKPOINT) private widthBp: number = WIDTH_BP_SM;

  @State private pendingIds: number[] = [];
  @State private sheetOpen: boolean = false;
  @State private loadingSummaries: boolean = false;
  @State private summaries: FolderChatSummary[] = [];
  @State private selectedIds: number[] = [];
  @State private busy: boolean = false;

  aboutToAppear(): void {
    this.syncPending();
  }

  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  private syncPending(): void {
    this.pendingIds = this.folderId > 0 ? getFolderNewChatsStore().pendingChatIds(this.folderId) : [];
  }

  private openSheet(): void {
    if (this.pendingIds.length === 0 || this.busy) {
      return;
    }
    const ids: number[] = this.pendingIds.slice();
    this.selectedIds = ids.slice();
    this.summaries = [];
    this.loadingSummaries = true;
    this.sheetOpen = true;
    getFolderChatSummaries(ids).then((rows: FolderChatSummary[]): void => {
      this.summaries = rows;
      this.selectedIds = rows.map((r: FolderChatSummary): number => r.id);
      this.loadingSummaries = false;
    }).catch((err: TdError): void => {
      this.loadingSummaries = false;
      logE(`FolderNewChatsBanner.summaries failed: ${err.message}`);
    });
  }

  private toggleChat(id: number): void {
    if (this.busy) {
      return;
    }
    this.selectedIds = this.selectedIds.indexOf(id) >= 0
      ? this.selectedIds.filter((v: number): boolean => v !== id)
      : [...this.selectedIds, id];
  }

  private submitSelection(): void {
    if (this.busy || this.folderId <= 0) {
      return;
    }
    const ids: number[] = this.selectedIds.slice();
    this.busy = true;
    getFolderNewChatsStore().processSelected(this.folderId, ids).then((): void => {
      this.busy = false;
      this.sheetOpen = false;
      showToast(ids.length > 0 ? $r('app.string.fl_new_chats_added') : $r('app.string.fnc_dismissed'), 1700);
    }).catch((err: TdError): void => {
      this.busy = false;
      showToast($r('app.string.fl_join_partial'), 1900);
      logE(`FolderNewChatsBanner.submit failed: ${err.message}`);
    });
  }

  private dismissBanner(): void {
    if (this.busy || this.folderId <= 0) {
      return;
    }
    this.busy = true;
    getFolderNewChatsStore().dismiss(this.folderId).then((): void => {
      this.busy = false;
      showToast($r('app.string.fnc_dismissed'), 1500);
    }).catch((err: TdError): void => {
      this.busy = false;
      logE(`FolderNewChatsBanner.dismiss failed: ${err.message}`);
    });
  }

  @Builder
  private newChatsSheet() {
    Column({ space: 12 }) {
      Column({ space: 4 }) {
        Text(this.langEpoch < 0 ? '' : str('fnc_sheet_title', this.folderTitle))
          .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%');
        Text(this.langEpoch < 0 ? '' : str('fnc_sheet_sub', String(this.pendingIds.length)))
          .fontSize(13).fontColor(COLOR_TEXT_SECONDARY)
          .width('100%');
      }.width('100%');

      if (this.loadingSummaries) {
        Row() {
          LoadingProgress().width(28).height(28).color(this.accent());
        }
        .width('100%').height(140).justifyContent(FlexAlign.Center);
      } else {
        List() {
          ForEach(this.summaries, (chat: FolderChatSummary, idx: number) => {
            ListItem() {
              Column() {
                if (idx > 0) {
                  Divider().color($r('app.color.divider')).strokeWidth(0.6).margin({ left: 56 });
                }
                Row({ space: 12 }) {
                  AvatarView({
                    avatarPath: chat.avatarPath,
                    animPath: '',
                    animationPaused: true,
                    initials: avatarInitialOf(chat.title),
                    colorSeed: chat.id,
                    avatarSize: 42
                  });
                  Column({ space: 2 }) {
                    Text(chat.title)
                      .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%');
                    if (chat.kind !== '') {
                      Text(chat.kind)
                        .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                        .width('100%');
                    }
                  }.layoutWeight(1);
                  SymbolGlyph(this.selectedIds.indexOf(chat.id) >= 0
                    ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
                    .fontSize(22)
                    .fontColor([this.selectedIds.indexOf(chat.id) >= 0 ? this.accent() : COLOR_ICON_SECONDARY]);
                }
                .width('100%').padding({ top: 9, bottom: 9 })
                .alignItems(VerticalAlign.Center)
                .onClick((): void => { this.toggleChat(chat.id); });
              }
            }
          }, (chat: FolderChatSummary): string => `${chat.id}_${this.selectedIds.indexOf(chat.id) >= 0}`);
        }
        .width('100%').constraintSize({ maxHeight: 340 })
        .scrollBar(BarState.Off);
      }

      Button(this.busy
        ? str('processing_short')
        : (this.selectedIds.length > 0
          ? str('fnc_add_selected', String(this.selectedIds.length))
          : str('fnc_ignore_update')))
        .width('100%').height(46)
        .fontSize(15).fontWeight(FontWeight.Medium).fontColor(Color.White)
        .backgroundColor(this.selectedIds.length > 0 ? this.accent() : COLOR_TEXT_SECONDARY)
        .borderRadius(23)
        .enabled(!this.busy && !this.loadingSummaries)
        .onClick((): void => { this.submitSelection(); });
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 16, bottom: this.bottomSafe + 20 });
  }

  build() {
    Column() {
      if (this.pendingIds.length > 0) {
        Row({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.plus_circle_fill'))
            .fontSize(20).fontColor([this.accent()]);
          Text(this.langEpoch < 0 ? '' : str('fnc_banner_text', String(this.pendingIds.length)))
            .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1);
          Text($r('app.string.fnc_view'))
            .fontSize(13).fontWeight(FontWeight.Medium).fontColor(Color.White)
            .backgroundColor(this.accent())
            .borderRadius(14)
            .padding({ left: 12, right: 12, top: 5, bottom: 5 })
            .onClick((): void => { this.openSheet(); });
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(15).fontColor([COLOR_ICON_SECONDARY])
            .padding(4)
            .accessibilityText($r('app.string.close'))
            .onClick((): void => { this.dismissBanner(); });
        }
        .width('calc(100% - 20vp)')
        .padding({ left: 12, right: 10, top: 9, bottom: 9 })
        .margin({ left: 10, right: 10, top: 6, bottom: 4 })
        .backgroundColor($r('app.color.surface'))
        .borderRadius(14)
        .border({ width: 0.7, color: $r('app.color.divider') })
        .alignItems(VerticalAlign.Center)
        .onClick((): void => { this.openSheet(); });
      }
    }
    .width('100%')
    .bindSheet($$this.sheetOpen, this.newChatsSheet(), {
      height: SheetSize.FIT_CONTENT,
      preferType: adaptiveSheetPreferType(this.widthBp),
      enableHoverMode: true,
      dragBar: true,
      backgroundColor: $r('app.color.surface'),
      onDisappear: (): void => { this.sheetOpen = false; }
    });
  }
}
