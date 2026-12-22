import { HdsNavDestination } from '@kit.UIDesignKit';
import { loadGroupAdminSnapshot, setChatAutoDeleteTime } from '../../store/ChatAdminApi';
import { TdError } from '../../tdkit/TdTypes';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import { logE } from '../../util/log';
import { str } from '../../util/strings';
import { showToast } from '../../util/toast';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import { AUTO_DELETE_PRESETS } from '../../util/chatPermissions';
import {
  GA_HEADER_H, GaDivider, GaPageHeader, GaSectionHeader, GaStatusNotice, gaAutoDeleteSummary,
  gaErrorText, gaHorizontalPad, gaIconFg, gaPageBg, gaSoftFill
} from './GroupAdminShared';

interface AutoDeleteParam {
  chatId?: number;
}

const AUTO_DELETE_SECONDS: number[] = AUTO_DELETE_PRESETS;

function autoDeleteLabels(): string[] {
  return AUTO_DELETE_PRESETS.map((s: number): string => gaAutoDeleteSummary(s));
}

@Builder
export function GroupAutoDeletePageBuilder(): void {
  GroupAutoDeletePage();
}

@Component
export struct GroupAutoDeletePage {
  private navStack: NavPathStack | undefined = undefined;
  private readonly chatDestToken: number = allocChatDestToken();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;

  @State private loadState: string = 'loading';
  @State private originalSeconds: number = 0;
  @State private selectedSeconds: number = 0;
  @State private rightsLocked: boolean = false;
  @State private saving: boolean = false;

  private chatId: number = 0;
  private initialized: boolean = false;
  private active: boolean = false;

  aboutToAppear(): void { this.active = true; }

  aboutToDisappear(): void {
    this.active = false;
    markChatDestHidden(this.chatDestToken, true);
  }

  private handleReady(ctx: NavDestinationContext): void {
    this.navStack = ctx.pathStack;
    const param = ctx.pathInfo.param as AutoDeleteParam | undefined;
    if (this.initialized && (param?.chatId ?? 0) === this.chatId) { return; }
    this.chatId = param?.chatId ?? 0;
    this.initialized = true;
    this.load();
  }

  private load(): void {
    if (this.chatId === 0) { this.loadState = 'error'; return; }
    this.loadState = 'loading';
    loadGroupAdminSnapshot(this.chatId).then((snap): void => {
      if (!this.active) { return; }
      this.originalSeconds = snap.autoDeleteTime;
      this.selectedSeconds = snap.autoDeleteTime;
      this.rightsLocked = !(snap.viewerIsCreator || snap.viewerRights.changeInfo);
      this.loadState = 'ready';
    }).catch((): void => {
      if (this.active) { this.loadState = 'error'; }
    });
  }

  private save(): void {
    if (this.saving || this.rightsLocked || this.selectedSeconds === this.originalSeconds) { return; }
    this.saving = true;
    setChatAutoDeleteTime(this.chatId, this.selectedSeconds).then((): void => {
      if (!this.active) { return; }
      this.saving = false;
      this.originalSeconds = this.selectedSeconds;
      showToast(this.selectedSeconds === 0
        ? str('cp_auto_delete_off')
        : str('cp_auto_delete_after', gaAutoDeleteSummary(this.selectedSeconds)), 1600);
      this.navStack?.pop();
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.saving = false;
      logE(`GroupAutoDeletePage.save failed: ${err.message}`);
      showToast(gaErrorText(err.message, str('cp_setting_failed_permission')), 1800);
    });
  }

  private isPreset(seconds: number): boolean {
    return AUTO_DELETE_SECONDS.indexOf(seconds) >= 0;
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
        } else {
          Scroll() {
            Column() {
              Column({ space: 10 }) {
                Stack({ alignContent: Alignment.Center }) {
                  SymbolGlyph($r('sys.symbol.clock'))
                    .fontSize(28).fontColor([gaIconFg('green', this.appDark)]);
                }
                .width(64).height(64).borderRadius(20)
                .backgroundColor(gaSoftFill('green', this.appDark));
                Text(this.selectedSeconds === 0
                  ? str('cp_auto_delete_off')
                  : str('ga_auto_delete_summary', gaAutoDeleteSummary(this.selectedSeconds)))
                  .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
                Text($r('app.string.ga_auto_delete_note'))
                  .fontSize(13).lineHeight(19).fontColor(COLOR_TEXT_SECONDARY)
                  .textAlign(TextAlign.Center).padding({ left: 16, right: 16 });
              }
              .width('100%').padding({ top: 18, bottom: 16 }).alignItems(HorizontalAlign.Center);

              if (this.rightsLocked) {
                Row() {
                  GaStatusNotice({
                    icon: 'sys.symbol.lock_fill',
                    tint: 'orange',
                    message: str('ga_no_permission')
                  });
                }.width('100%').padding({ bottom: 8 });
              }

              GaSectionHeader({ title: str('ga_retention_duration') });
              if (this.originalSeconds > 0 && !this.isPreset(this.originalSeconds)) {
                Column() {
                  Row() {
                    Text(gaAutoDeleteSummary(this.originalSeconds))
                      .fontSize(15.5)
                      .fontColor(COLOR_TEXT_PRIMARY)
                      .layoutWeight(1);
                    if (this.selectedSeconds === this.originalSeconds) {
                      SymbolGlyph($r('sys.symbol.checkmark'))
                        .fontSize(17).fontColor([gaIconFg('green', this.appDark)]);
                    }
                  }
                  .width('100%').height(54)
                  .opacity(this.rightsLocked ? 0.6 : 1)
                  .onClick((): void => {
                    if (!this.rightsLocked) { this.selectedSeconds = this.originalSeconds; }
                  });
                  GaDivider({ indent: 0 });
                }
              }
              ForEach(autoDeleteLabels(), (label: string, idx: number) => {
                Column() {
                  Row() {
                    Text(label)
                      .fontSize(15.5)
                      .fontColor(COLOR_TEXT_PRIMARY)
                      .layoutWeight(1);
                    if (this.selectedSeconds === AUTO_DELETE_SECONDS[idx]) {
                      SymbolGlyph($r('sys.symbol.checkmark'))
                        .fontSize(17).fontColor([gaIconFg('green', this.appDark)]);
                    }
                  }
                  .width('100%').height(54)
                  .opacity(this.rightsLocked ? 0.6 : 1)
                  .onClick((): void => {
                    if (!this.rightsLocked) { this.selectedSeconds = AUTO_DELETE_SECONDS[idx]; }
                  });
                  if (idx < AUTO_DELETE_SECONDS.length - 1) {
                    GaDivider({ indent: 0 });
                  }
                }
              }, (label: string, idx: number): string => `ad_${idx}_${label}_${this.selectedSeconds}_${this.rightsLocked}`);
            }
            .width('100%')
            .padding({
              top: this.topSafe + GA_HEADER_H + 8,
              left: gaHorizontalPad(this.screenW),
              right: gaHorizontalPad(this.screenW),
              bottom: this.bottomSafe + 32
            });
          }
          .width('100%').height('100%').scrollBar(BarState.Off).align(Alignment.Top);
        }

        GaPageHeader({
          title: str('cp_auto_delete_title'),
          actionText: this.loadState === 'ready' && !this.rightsLocked ? str('save') : '',
          actionEnabled: !this.rightsLocked && this.selectedSeconds !== this.originalSeconds && !this.saving,
          busy: this.saving,
          onBack: (): void => { this.navStack?.pop(); },
          onAction: (): void => { this.save(); }
        });
      }
      .width('100%').height('100%')
      .backgroundColor(gaPageBg(this.appDark))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
    }
    .hideTitleBar(true)
    .onReady((ctx: NavDestinationContext): void => { this.handleReady(ctx); })
    .onShown((): void => { markChatDestShown(this.chatDestToken); })
    .onHidden((): void => { markChatDestHidden(this.chatDestToken, false); });
  }
}
