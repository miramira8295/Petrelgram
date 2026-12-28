import { HdsNavDestination } from '@kit.UIDesignKit';
import { getTdClient, getUserStore } from '../../tdkit/Globals';
import { TdError, TdObject, TdRequest } from '../../tdkit/TdTypes';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { avatarInitialOf } from '../../util/avatarInitial';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import { formatPreview } from '../../util/formatPreview';
import { logE } from '../../util/log';
import { str } from '../../util/strings';
import { showToast } from '../../util/toast';
import { unpinAllRequest } from '../../util/unpinAllRequest';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import { adaptiveSheetPreferTypeByWidth } from '../../util/adaptiveSheet';
import { AvatarView } from '../chatlist/AvatarView';
import {
  GA_HEADER_H, GaConfirmSheetBody, GaDivider, GaPageHeader, GaSectionHeader,
  gaDangerColor, gaErrorText, gaHorizontalPad, gaPageBg, gaSoftFill
} from './GroupAdminShared';

interface PinnedManageParam {
  chatId?: number;
}

interface PinnedPreviewRow {
  messageId: number;
  senderId: number;
  senderName: string;
  preview: string;
}

@Builder
export function GroupPinnedManagePageBuilder(): void {
  GroupPinnedManagePage();
}

@Component
export struct GroupPinnedManagePage {
  private navStack: NavPathStack | undefined = undefined;
  private readonly chatDestToken: number = allocChatDestToken();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;

  @State private loadState: string = 'loading';
  @State private rows: PinnedPreviewRow[] = [];
  @State private unpinAllOpen: boolean = false;
  @State private busy: boolean = false;
  @State private userEpoch: number = 0;

  private chatId: number = 0;
  private initialized: boolean = false;
  private active: boolean = false;
  private unsubUsers: (() => void) | null = null;

  aboutToAppear(): void {
    this.active = true;
    this.unsubUsers = getUserStore().subscribe((): void => {
      if (this.active) { this.userEpoch++; }
    });
  }

  aboutToDisappear(): void {
    this.active = false;
    markChatDestHidden(this.chatDestToken, true);
    this.unsubUsers?.();
    this.unsubUsers = null;
  }

  private handleReady(ctx: NavDestinationContext): void {
    this.navStack = ctx.pathStack;
    const param = ctx.pathInfo.param as PinnedManageParam | undefined;
    if (this.initialized && (param?.chatId ?? 0) === this.chatId) { return; }
    this.chatId = param?.chatId ?? 0;
    this.initialized = true;
    this.load();
  }

  private load(): void {
    if (this.chatId === 0) { this.loadState = 'error'; return; }
    this.loadState = 'loading';
    const req: TdRequest = { '@type': 'searchChatMessages' };
    req['chat_id'] = this.chatId;
    req['query'] = '';
    req['from_message_id'] = 0;
    req['offset'] = 0;
    req['limit'] = 50;
    req['filter'] = { '@type': 'searchMessagesFilterPinned' } as TdObject;
    getTdClient().send(req, 15000).then((res: TdObject): void => {
      if (!this.active) { return; }
      const raw = (res['messages'] as TdObject[] | undefined) ?? [];
      this.rows = raw.map((msg: TdObject): PinnedPreviewRow => {
        const sender = msg['sender_id'] as TdObject | undefined;
        const senderId = sender?.['@type'] === 'messageSenderUser'
          ? ((sender['user_id'] as number | undefined) ?? 0) : 0;
        if (senderId > 0) { getUserStore().ensure(senderId); }
        return {
          messageId: (msg['id'] as number | undefined) ?? 0,
          senderId,
          senderName: senderId > 0 ? getUserStore().displayName(senderId) : '',
          preview: formatPreview(msg, (key: string): string => str(key))
        };
      });
      this.loadState = 'ready';
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      logE(`GroupPinnedManagePage.load failed: ${err.message}`);
      this.loadState = 'error';
    });
  }

  private unpinOne(messageId: number): void {
    if (this.busy) { return; }
    this.busy = true;
    const req: TdRequest = { '@type': 'unpinChatMessage' };
    req['chat_id'] = this.chatId;
    req['message_id'] = messageId;
    getTdClient().send(req, 15000).then((): void => {
      if (!this.active) { return; }
      this.busy = false;
      this.rows = this.rows.filter((r: PinnedPreviewRow): boolean => r.messageId !== messageId);
      showToast(str('cp_unpinned'), 1400);
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.busy = false;
      showToast(gaErrorText(err.message, str('cp_unpin_failed')), 1700);
    });
  }

  private unpinAll(): void {
    const req = unpinAllRequest(this.chatId, 0, 0, 0);
    if (req === null || this.busy) { return; }
    this.busy = true;
    getTdClient().send(req, 15000).then((): void => {
      if (!this.active) { return; }
      this.busy = false;
      this.unpinAllOpen = false;
      this.rows = [];
      showToast(str('cp_unpin_all_done'), 1500);
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.busy = false;
      showToast(gaErrorText(err.message, str('cp_unpin_failed')), 1700);
    });
  }

  @Builder
  private confirmSheet() {
    GaConfirmSheetBody({
      title: str('ga_unpin_all_q'),
      message: str('ga_unpin_all_hint'),
      confirmText: str('ga_unpin_all'),
      danger: true,
      busy: this.busy,
      onCancel: (): void => { this.unpinAllOpen = false; },
      onConfirm: (): void => { this.unpinAll(); }
    });
  }

  private displaySender(row: PinnedPreviewRow): string {
    if (this.userEpoch >= 0 && row.senderId > 0) {
      const n = getUserStore().displayName(row.senderId);
      if (n !== '') { return n; }
    }
    return row.senderName !== '' ? row.senderName : str('ga_pinned_message');
  }

  build() {
    HdsNavDestination() {
      Stack({ alignContent: Alignment.Top }) {
        if (this.loadState === 'loading') {
          Column() { LoadingProgress().width(30).height(30).color(COLOR_PRIMARY); }
            .width('100%').height('100%').justifyContent(FlexAlign.Center);
        } else if (this.loadState === 'error') {
          Column({ space: 12 }) {
            Text($r('app.string.load_failed')).fontSize(15).fontColor(COLOR_TEXT_PRIMARY);
            Button($r('app.string.settings_retry')).onClick((): void => { this.load(); });
          }.width('100%').height('100%').justifyContent(FlexAlign.Center);
        } else if (this.rows.length === 0) {
          Column({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.pin')).fontSize(28).fontColor([COLOR_TEXT_SECONDARY]);
            Text($r('app.string.ga_no_pinned_messages'))
              .fontSize(15).fontColor(COLOR_TEXT_SECONDARY);
          }.width('100%').height('100%').justifyContent(FlexAlign.Center);
        } else {
          Scroll() {
            Column() {
              GaSectionHeader({ title: str('ga_pinned_count_title', String(this.rows.length)) });
              ForEach(this.rows, (row: PinnedPreviewRow, idx: number) => {
                Column() {
                  Row({ space: 12 }) {
                    AvatarView({
                      avatarPath: this.userEpoch < 0 || row.senderId <= 0 ? '' : getUserStore().avatarPath(row.senderId),
                      animPath: '',
                      animationPaused: true,
                      initials: avatarInitialOf(this.displaySender(row) || '?'),
                      colorSeed: row.senderId > 0 ? row.senderId : row.messageId,
                      avatarSize: 40
                    });
                    Column({ space: 2 }) {
                      Text(this.displaySender(row))
                        .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                      Text(row.preview)
                        .fontSize(13).fontColor(COLOR_TEXT_SECONDARY)
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                    }.alignItems(HorizontalAlign.Start).layoutWeight(1);
                    Text($r('app.string.ft_unpin'))
                      .fontSize(13).fontColor(COLOR_PRIMARY)
                      .padding({ left: 8, top: 6, bottom: 6 })
                      .onClick((): void => { this.unpinOne(row.messageId); });
                  }
                  .width('100%').padding({ top: 10, bottom: 10 });
                  if (idx < this.rows.length - 1) {
                    GaDivider({ indent: 52 });
                  }
                }
              }, (row: PinnedPreviewRow): string => `pin_${row.messageId}_${this.userEpoch}`);

              Button($r('app.string.ga_unpin_all'))
                .width('100%').height(46).fontSize(15.5).fontWeight(FontWeight.Medium)
                .fontColor(gaDangerColor(this.appDark))
                .backgroundColor(gaSoftFill('red', this.appDark))
                .borderRadius(23)
                .margin({ top: 20 })
                .onClick((): void => { this.unpinAllOpen = true; });
            }
            .width('100%')
            .padding({
              top: this.topSafe + GA_HEADER_H + 6,
              left: gaHorizontalPad(this.screenW),
              right: gaHorizontalPad(this.screenW),
              bottom: this.bottomSafe + 32
            });
          }
          .width('100%').height('100%').scrollBar(BarState.Off).align(Alignment.Top);
        }

        GaPageHeader({
          title: str('ga_pinned_messages'),
          busy: this.busy,
          onBack: (): void => { this.navStack?.pop(); }
        });
      }
      .width('100%').height('100%')
      .backgroundColor(gaPageBg(this.appDark))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .bindSheet($$this.unpinAllOpen, this.confirmSheet(), {
        height: SheetSize.FIT_CONTENT,
        dragBar: true,
        showClose: false,
        preferType: adaptiveSheetPreferTypeByWidth(this.screenW),
        enableHoverMode: true,
        backgroundColor: gaPageBg(this.appDark)
      });
    }
    .hideTitleBar(true)
    .onReady((ctx: NavDestinationContext): void => { this.handleReady(ctx); })
    .onShown((): void => { markChatDestShown(this.chatDestToken); })
    .onHidden((): void => { markChatDestHidden(this.chatDestToken, false); });
  }
}
