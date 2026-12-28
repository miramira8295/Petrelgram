import { showToast } from '../../util/toast';
import { pasteboard } from '@kit.BasicServicesKit';
import { promptAction, router } from '@kit.ArkUI';
import { TdError } from '../../tdkit/TdTypes';
import {
  FolderChatSummary, FolderInviteLinkData, createFolderInviteLink,
  deleteFolderInviteLink, editFolderInviteLink, getChatsForFolderInviteLink,
  getFolderChatSummaries, getFolderInviteLinks, getFolderNewChats,
  processFolderNewChats
} from '../../store/FolderApi';
import {
  COLOR_DIVIDER, COLOR_PAGE_BG, COLOR_PRIMARY, COLOR_SURFACE,
  COLOR_TEXT_PRIMARY, COLOR_ICON_SECONDARY, COLOR_TEXT_SECONDARY, COLOR_ON_PRIMARY
} from '../../util/theme';
import { AvatarView } from '../chatlist/AvatarView';
import { FolderChatPickRow } from './FolderChatPickRow';
import { KeyedListDataSource } from '../common/KeyedListDataSource';
import { guardKey } from '../../util/keyGuard';
import { BLUR_MAX_VP, edgeBlurRadiusOf } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_ON_DEFAULT, EDGE_BLUR_TOP_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM, KEY_EDGE_BLUR_OTHER_TOP,
  KEY_EDGE_BLUR_TOP_ON, edgeBlurOtherBottomOn, edgeBlurOtherTopOn
} from '../../util/edgeBlurSetting';
import { plural, str } from '../../util/strings';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { containerBlur, overlayMaterial, MATERIAL_EPOCH } from '../../util/overlayMaterial';
import { logE } from '../../util/log';
import { contentSideGutter } from '../../util/contentWidth';
import { adaptiveSheetPreferTypeByWidth } from '../../util/adaptiveSheet';
import { SHEET_CLOSE_RESERVE_VP } from '../../util/sheetChrome';

interface FolderInviteParams {
  folderId: number;
  title: string;
}

const CARD_RADIUS: number = 14;
const DANGER: string = '#E64646';

@Entry
@Component
struct FolderInviteLinksPage {
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();
  @StorageProp(KEY_EDGE_BLUR_ON) private edgeBlurOn: boolean = EDGE_BLUR_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_TOP_ON) private edgeBlurTopOn: boolean = EDGE_BLUR_TOP_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_BOTTOM_ON) private edgeBlurBottomOn: boolean = EDGE_BLUR_BOTTOM_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_OTHER_TOP) private edgeBlurOtherTop: string = EDGE_BLUR_FOLLOW;
  @StorageProp(KEY_EDGE_BLUR_OTHER_BOTTOM) private edgeBlurOtherBottom: string = EDGE_BLUR_FOLLOW;
  // 材质档位（厚度/光感）改变时重绘。overlayMaterial 是 util，订阅不了
  // AppStorage，只能由调用方订阅，同 LANGUAGE_EPOCH 的做法。
  @StorageProp(MATERIAL_EPOCH) private materialEpoch: number = 0;
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  // 窗口宽（不是屏幕宽），限宽用。平板上把一列拉满 2880px 眼睛要横扫一行。
  @StorageProp('screenWidthVp') screenW: number = 360;
  @State folderId: number = 0;
  @State title: string = '';
  @State loadState: string = 'loading';
  @State private listViewH: number = 0;
  @State warning: string = '';
  @State links: FolderInviteLinkData[] = [];
  @State @Watch('syncEligibleData') eligibleChats: FolderChatSummary[] = [];
  @State @Watch('syncNewChatsData') newChats: FolderChatSummary[] = [];
  // 两个选会话面板各自的 LazyForEach 数据源。
  private eligibleData: KeyedListDataSource<FolderChatSummary> = new KeyedListDataSource<FolderChatSummary>('folder-invite-eligible');
  private newChatsData: KeyedListDataSource<FolderChatSummary> = new KeyedListDataSource<FolderChatSummary>('folder-invite-new');
  @State operationKey: string = '';
  @State editorOpen: boolean = false;
  @State editingLink: string = '';
  @State linkName: string = '';
  @State selectedChatIds: number[] = [];
  @State newChatsOpen: boolean = false;
  @State selectedNewChatIds: number[] = [];
  private active: boolean = false;
  private loadSequence: number = 0;

  @Styles
  pressNormal() {
    .opacity(1).scale({ x: 1, y: 1 }).backgroundColor(Color.Transparent)
  }

  @Styles
  pressDown() {
    .opacity(0.7).scale({ x: 0.97, y: 0.97 }).backgroundColor($r('app.color.surface_alt'))
  }

  aboutToAppear(): void {
    this.active = true;
    const params = this.getUIContext().getRouter().getParams() as FolderInviteParams | undefined;
    this.folderId = params?.folderId ?? 0;
    this.title = params?.title ?? '';
    this.load();
  }

  aboutToDisappear(): void {
    this.active = false;
    this.loadSequence++;
  }

  private load(): void {
    const sequence = ++this.loadSequence;
    this.loadState = 'loading';
    this.warning = '';
    if (this.folderId <= 0) { this.loadState = 'error'; return; }
    Promise.all([
      getFolderInviteLinks(this.folderId),
      getChatsForFolderInviteLink(this.folderId),
      getFolderNewChats(this.folderId).catch((): number[] => [])
    ]).then((values: [FolderInviteLinkData[], number[], number[]]): Promise<FolderChatSummary[][]> => {
      if (!this.active || sequence !== this.loadSequence) { return Promise.resolve([[], []]); }
      this.links = values[0];
      return Promise.all([
        getFolderChatSummaries(values[1]), getFolderChatSummaries(values[2])
      ]);
    }).then((summaries: FolderChatSummary[][]): void => {
      if (!this.active || sequence !== this.loadSequence) { return; }
      this.eligibleChats = summaries[0];
      this.newChats = summaries[1];
      this.selectedNewChatIds = summaries[1].map((chat: FolderChatSummary): number => chat.id);
      this.loadState = 'ready';
    }).catch((error: TdError): void => {
      if (!this.active || sequence !== this.loadSequence) { return; }
      this.loadState = 'error';
      this.warning = str('fl_load_failed_soft');
      logE(`FolderInviteLinksPage.load failed: ${error.message}`);
    });
  }

  private copy(link: string): void {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, link);
    pasteboard.getSystemPasteboard().setData(data).then((): void => {
      showToast($r('app.string.link_copied'), 1400);
    }).catch((): void => {
      showToast($r('app.string.copy_failed'), 1500);
    });
  }

  private openCreate(): void {
    if (this.operationKey !== '') { return; }
    if (this.eligibleChats.length === 0) {
      this.warning = str('fl_eligibility');
      return;
    }
    this.editingLink = '';
    this.linkName = '';
    this.selectedChatIds = this.eligibleChats.map((chat: FolderChatSummary): number => chat.id);
    this.editorOpen = true;
  }

  private openEdit(link: FolderInviteLinkData): void {
    if (this.operationKey !== '') { return; }
    this.editingLink = link.inviteLink;
    this.linkName = link.name;
    this.selectedChatIds = link.chatIds.slice();
    this.editorOpen = true;
  }

  private syncEligibleData(): void {
    this.eligibleData.update(this.eligibleChats,
      this.eligibleChats.map((c: FolderChatSummary): string => `${c.id}`),
      this.eligibleChats.map((c: FolderChatSummary): string => `${c.id}_${c.title}_${c.avatarPath}`));
  }

  private syncNewChatsData(): void {
    this.newChatsData.update(this.newChats,
      this.newChats.map((c: FolderChatSummary): string => `${c.id}`),
      this.newChats.map((c: FolderChatSummary): string => `${c.id}_${c.title}_${c.avatarPath}`));
  }

  private toggleChat(id: number): void {
    this.selectedChatIds = this.selectedChatIds.indexOf(id) >= 0
      ? this.selectedChatIds.filter((value: number): boolean => value !== id)
      : [...this.selectedChatIds, id];
  }

  private saveLink(): void {
    if (this.operationKey !== '' || this.selectedChatIds.length === 0) {
      if (this.selectedChatIds.length === 0) { this.warning = str('fl_pick_one'); }
      return;
    }
    const key = this.editingLink === '' ? 'create' : 'edit';
    this.operationKey = key;
    const task: Promise<FolderInviteLinkData> = this.editingLink === ''
      ? createFolderInviteLink(this.folderId, this.linkName.trim(), this.selectedChatIds)
      : editFolderInviteLink(this.folderId, this.editingLink, this.linkName.trim(), this.selectedChatIds);
    task.then((saved: FolderInviteLinkData): void => {
      if (!this.active) { return; }
      const index = this.links.findIndex((link: FolderInviteLinkData): boolean =>
        link.inviteLink === (this.editingLink === '' ? saved.inviteLink : this.editingLink));
      if (index < 0) { this.links = [...this.links, saved]; }
      else { const next = this.links.slice(); next[index] = saved; this.links = next; }
      this.operationKey = '';
      this.editorOpen = false;
      this.warning = '';
      showToast(key === 'create' ? $r('app.string.fl_created') : $r('app.string.fl_updated'), 1500);
    }).catch((error: TdError): void => {
      if (!this.active) { return; }
      this.operationKey = '';
      this.warning = error.message.indexOf('PREMIUM') >= 0
        ? str('fl_limit_reached') : str('fl_save_failed');
      showToast(this.warning, 1900);
      logE(`FolderInviteLinksPage.saveLink failed: ${error.message}`);
    });
  }

  private confirmDelete(link: FolderInviteLinkData): void {
    this.getUIContext().getPromptAction().showDialog({
      title: $r('app.string.fl_delete'), message: $r('app.string.fl_delete_confirm'),
      buttons: [
        { text: $r('app.string.cancel'), color: COLOR_TEXT_SECONDARY as string },
        { text: $r('app.string.delete'), color: DANGER }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse): void => {
      if (result.index !== 1 || this.operationKey !== '') { return; }
      this.operationKey = `delete_${link.inviteLink}`;
      deleteFolderInviteLink(this.folderId, link.inviteLink).then((): void => {
        if (!this.active) { return; }
        this.links = this.links.filter((item: FolderInviteLinkData): boolean => item.inviteLink !== link.inviteLink);
        this.operationKey = '';
        showToast($r('app.string.fl_deleted'), 1500);
      }).catch((error: TdError): void => {
        if (!this.active) { return; }
        this.operationKey = '';
        this.warning = str('fl_delete_failed');
        logE(`FolderInviteLinksPage.delete failed: ${error.message}`);
      });
    }).catch((): void => {});
  }

  private toggleNewChat(id: number): void {
    this.selectedNewChatIds = this.selectedNewChatIds.indexOf(id) >= 0
      ? this.selectedNewChatIds.filter((value: number): boolean => value !== id)
      : [...this.selectedNewChatIds, id];
  }

  private addNewChats(): void {
    if (this.operationKey !== '' || this.selectedNewChatIds.length === 0) { return; }
    this.operationKey = 'new_chats';
    processFolderNewChats(this.folderId, this.selectedNewChatIds).then((): void => {
      if (!this.active) { return; }
      const selected = this.selectedNewChatIds.slice();
      this.newChats = this.newChats.filter((chat: FolderChatSummary): boolean => selected.indexOf(chat.id) < 0);
      this.selectedNewChatIds = [];
      this.newChatsOpen = false;
      this.operationKey = '';
      showToast($r('app.string.fl_new_chats_added'), 1700);
    }).catch((error: TdError): void => {
      if (!this.active) { return; }
      this.operationKey = '';
      this.warning = str('fl_join_partial');
      logE(`FolderInviteLinksPage.newChats failed: ${error.message}`);
    });
  }

  @Builder
  header() {
    Row({ space: 6 }) {
      Row() { SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(25).fontColor([COLOR_TEXT_PRIMARY]); }
        .width(44).height(44).borderRadius(22).justifyContent(FlexAlign.Center)
        .stateStyles({ normal: this.pressNormal, pressed: this.pressDown }).onClick((): void => this.getUIContext().getRouter().back());
      Column({ space: 1 }) {
        Text($r('app.string.fl_title')).fontSize(22).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
        Text(this.title).fontSize(11).fontColor(COLOR_TEXT_SECONDARY).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
      }.layoutWeight(1).alignItems(HorizontalAlign.Start);
      if (this.operationKey !== '') { LoadingProgress().width(19).height(19).color(COLOR_PRIMARY).margin({ right: 13 }); }
    }.width('100%').height(56).padding({ left: 8, right: 8 });
  }

  @Builder
  linkMenu(link: FolderInviteLinkData) {
    Menu() {
      MenuItem({ content: $r('app.string.fl_edit_link') }).onClick((): void => this.openEdit(link));
      MenuItem({ content: $r('app.string.fl_copy_link') }).onClick((): void => this.copy(link.inviteLink));
      MenuItem({ content: $r('app.string.fl_delete_link') }).onClick((): void => this.confirmDelete(link));
    }
  }

  @Builder
  linkRow(link: FolderInviteLinkData) {
    Row({ space: 12 }) {
      Row() { Text('🔗').fontSize(20); }.width(42).height(42).borderRadius(14)
        .justifyContent(FlexAlign.Center).backgroundColor('#165B8FF9');
      Column({ space: 3 }) {
        Text(link.name !== '' ? link.name : $r('app.string.fl_links')).fontSize(16).fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        Text(str('fl_chats_and_link', link.chatIds.length, link.inviteLink))
          .fontSize(11).fontColor(COLOR_TEXT_SECONDARY).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
      }.layoutWeight(1).alignItems(HorizontalAlign.Start).onClick((): void => this.copy(link.inviteLink));
      Row() { SymbolGlyph($r('sys.symbol.more')).fontSize(19).fontColor([COLOR_ICON_SECONDARY]); }
        .width(40).height(40).borderRadius(20).justifyContent(FlexAlign.Center)
        .stateStyles({ normal: this.pressNormal, pressed: this.pressDown })
        .bindMenu(this.linkMenu(link), { systemMaterial: overlayMaterial('menu') });
    }.width('100%').padding(14).backgroundColor(COLOR_SURFACE).borderRadius(CARD_RADIUS);
  }

  @Builder
  readyContent() {
    Scroll() {
      Column({ space: 14 }) {
        if (this.warning !== '') {
          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(17).fontColor(['#E68A00']);
            Text(this.warning).fontSize(12).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1);
          }.width('100%').padding(12).backgroundColor('#16E68A00').borderRadius(12);
        }
        if (this.newChats.length > 0) {
          Row({ space: 12 }) {
            Text('✨').fontSize(22);
            Column({ space: 2 }) {
              Text(plural('fl_new_chats', this.newChats.length, this.newChats.length)).fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
              Text($r('app.string.fl_new_chats_sub')).fontSize(11).fontColor(COLOR_TEXT_SECONDARY);
            }.layoutWeight(1).alignItems(HorizontalAlign.Start);
            Text($r('app.string.view')).fontSize(14).fontColor(COLOR_PRIMARY).onClick((): void => { this.newChatsOpen = true; });
          }.width('100%').padding(14).backgroundColor('#125B8FF9').borderRadius(CARD_RADIUS);
        }
        Text($r('app.string.fl_link')).fontSize(14).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_SECONDARY)
          .width('100%').padding({ left: 4 });
        if (this.links.length === 0) {
          Column({ space: 7 }) {
            Text('🔗').fontSize(38);
            Text($r('app.string.fl_empty')).fontSize(17).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
            Text($r('app.string.fl_empty_sub'))
              .fontSize(12).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center);
          }.width('100%').padding({ top: 28, bottom: 28 }).backgroundColor(COLOR_SURFACE).borderRadius(CARD_RADIUS);
        } else {
          ForEach(this.links, (link: FolderInviteLinkData) => { this.linkRow(link); },
            (link: FolderInviteLinkData): string => link.inviteLink);
        }
        Row({ space: 9 }) {
          SymbolGlyph($r('sys.symbol.plus_circle')).fontSize(20).fontColor([COLOR_PRIMARY]);
          Text($r('app.string.fl_create')).fontSize(16).fontColor(COLOR_PRIMARY).layoutWeight(1);
        }.width('100%').padding(14).backgroundColor(COLOR_SURFACE).borderRadius(CARD_RADIUS)
          .stateStyles({ normal: this.pressNormal, pressed: this.pressDown }).onClick((): void => this.openCreate());
        Text($r('app.string.fl_create_note'))
          .fontSize(11).fontColor(COLOR_TEXT_SECONDARY).padding({ left: 8, right: 8 });
      }
      .width('100%')
      // 限宽做在内容列的内边距上而不是 Scroll 的宽度上：Scroll 仍铺满窗口，
      // 两侧让出来的留白因此还在它的命中区里，手指按在留白上照样能滚页面。
      // 手机上 contentSideGutter 恒为 0，两个值逐像素等于改动前的 12。
      .padding({
        left: 12 + contentSideGutter(this.screenW),
        right: 12 + contentSideGutter(this.screenW),
        top: this.topSafe + 56 + 12,
        bottom: this.bottomSafe + 24
      });
    }.width('100%').height('100%').scrollBar(BarState.Off).align(Alignment.Top)
    .attributeModifier(this.edgeBlur.bind(edgeBlurRadiusOf(edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop) || edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)), this.listViewH, edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop), edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)))
    .clip(false)
    .onAreaChange((_o: Area, n: Area): void => {
      const h: number = n.height as number;
      if (h > 0 && Math.abs(h - this.listViewH) > 0.5) { this.listViewH = h; }
    });
  }

  @Builder
  linkEditorSheet() {
    Column() {
      Row() {
        Column({ space: 2 }) {
          Text(this.editingLink === '' ? $r('app.string.fl_create') : $r('app.string.fl_edit'))
            .fontSize(19).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
          Text(plural('fl_selected_chats', this.selectedChatIds.length, this.selectedChatIds.length)).fontSize(11).fontColor(COLOR_TEXT_SECONDARY);
        }.layoutWeight(1).alignItems(HorizontalAlign.Start);
        Text($r('app.string.save')).fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY)
          .width(52).height(38).textAlign(TextAlign.Center).onClick((): void => this.saveLink());
      }
      // 右侧留出系统关闭按钮的位置，否则「保存」被它盖住（issue #124 同形状）。
      .width('100%')
      .padding({ left: 16, right: 10 + SHEET_CLOSE_RESERVE_VP, top: 12, bottom: 8 });
      TextInput({ placeholder: $r('app.string.fl_link_name'), text: this.linkName })
        .fontSize(15).maxLength(32).height(44).margin({ left: 16, right: 16, bottom: 8 })
        .padding({ left: 12, right: 12 }).backgroundColor(COLOR_PAGE_BG).borderRadius(12)
        .onChange((value: string): void => { this.linkName = value; });
      List() {
        // LazyForEach + 复用行（FolderChatPickRow），复选框只显示，点击挂在 ListItem 上。
        LazyForEach(this.eligibleData, (chat: FolderChatSummary) => {
          ListItem() {
            FolderChatPickRow({
              chat: chat, checked: this.selectedChatIds.indexOf(chat.id) >= 0, avatarSize: 38
            });
          }
          .onClick((): void => this.toggleChat(chat.id));
        }, (chat: FolderChatSummary, index: number): string =>
          guardKey(this.eligibleData.keyTableId, index, `${chat.id}_${chat.title}_${chat.avatarPath}`));
      }.layoutWeight(1).width('100%').scrollBar(BarState.Off).cachedCount(4);
      Text($r('app.string.fl_only_selected')).fontSize(11).fontColor(COLOR_TEXT_SECONDARY)
        .padding({ top: 8, bottom: this.bottomSafe + 10 });
    }.width('100%').height('100%');
  }

  @Builder
  newChatsSheet() {
    Column() {
      Text($r('app.string.fl_new_chats_title')).fontSize(19).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
        .padding({ top: 14, bottom: 6 });
      Text($r('app.string.fl_pick_to_join')).fontSize(12).fontColor(COLOR_TEXT_SECONDARY).padding({ bottom: 8 });
      List() {
        // LazyForEach + 复用行。原来复选框自己带 onChange：复用节点换数据时 isOn 被程序改写
        // 也会触发它，会把另一个会话勾上。改成与另外两处一致——复选框只显示，点整行切换。
        LazyForEach(this.newChatsData, (chat: FolderChatSummary) => {
          ListItem() {
            FolderChatPickRow({
              chat: chat, checked: this.selectedNewChatIds.indexOf(chat.id) >= 0, avatarSize: 38
            });
          }
          .onClick((): void => this.toggleNewChat(chat.id));
        }, (chat: FolderChatSummary, index: number): string =>
          guardKey(this.newChatsData.keyTableId, index, `${chat.id}_${chat.title}_${chat.avatarPath}`));
      }.layoutWeight(1).width('100%').scrollBar(BarState.Off).cachedCount(4);
      Text(plural('fl_add_chats', this.selectedNewChatIds.length, this.selectedNewChatIds.length)).fontSize(16).fontWeight(FontWeight.Medium)
        .fontColor(COLOR_ON_PRIMARY).textAlign(TextAlign.Center)
        // width('100%') 不能和横向 margin 同时用：百分比宽先按父宽定值，margin 再叠在
        // 外部，总宽 = 父宽 + left + right，右端会被裁掉。宽度改用 calc 扣掉左右 margin。
        .width('calc(100% - 32vp)')
        .padding({ top: 12, bottom: 12 }).backgroundColor(COLOR_PRIMARY).borderRadius(12)
        .margin({ left: 16, right: 16, top: 8, bottom: this.bottomSafe + 10 })
        .enabled(this.selectedNewChatIds.length > 0).onClick((): void => this.addNewChats());
    }.width('100%').height('100%');
  }

  build() {
    // header 画在内容层之上、不占布局高度：滚动区从屏幕最上沿开始铺垫，
    // 顶部那条渐变模糊才有东西可糊（内容穿过 header 底下）。
    Stack({ alignContent: Alignment.Top }) {
      if (this.loadState === 'loading') {
        Column() { LoadingProgress().width(34).height(34).color(COLOR_PRIMARY); }
          .width('100%').height('100%').justifyContent(FlexAlign.Center);
      } else if (this.loadState === 'error') {
        Column({ space: 10 }) {
          Text($r('app.string.fl_load_failed')).fontSize(17).fontColor(COLOR_TEXT_PRIMARY);
          Text($r('app.string.settings_reload')).fontSize(14).fontColor(COLOR_PRIMARY).onClick((): void => this.load());
        }.width('100%').height('100%').justifyContent(FlexAlign.Center);
      } else { this.readyContent(); }
      Column() {
        this.header();
      }
      .width('100%')
      .padding({ top: this.topSafe })
      .hitTestBehavior(HitTestMode.Transparent)
    }.width('100%').height('100%').backgroundColor(COLOR_PAGE_BG)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .bindSheet($$this.editorOpen, this.linkEditorSheet(), {
        height: '82%', preferType: adaptiveSheetPreferTypeByWidth(this.screenW), enableHoverMode: true,
        backgroundColor: COLOR_SURFACE, dragBar: true, blurStyle: containerBlur('dialog'), systemMaterial: overlayMaterial('dialog')
      })
      .bindSheet($$this.newChatsOpen, this.newChatsSheet(), {
        height: '72%', preferType: adaptiveSheetPreferTypeByWidth(this.screenW), enableHoverMode: true,
        backgroundColor: COLOR_SURFACE, dragBar: true, blurStyle: containerBlur('dialog'), systemMaterial: overlayMaterial('dialog')
      });
  }
}
