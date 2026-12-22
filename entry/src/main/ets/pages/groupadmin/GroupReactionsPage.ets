import { HdsNavDestination } from '@kit.UIDesignKit';
import {
  GroupAdminSnapshot, loadGroupAdminSnapshot, setChatAvailableReactions
} from '../../store/ChatAdminApi';
import { TdError, TdObject } from '../../tdkit/TdTypes';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import {
  AvailableReactionsMode, STANDARD_REACTION_EMOJIS
} from '../../util/groupEventModel';
import { logE } from '../../util/log';
import { str } from '../../util/strings';
import { showToast } from '../../util/toast';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_ON_DEFAULT, EDGE_BLUR_TOP_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM, KEY_EDGE_BLUR_OTHER_TOP,
  KEY_EDGE_BLUR_TOP_ON, edgeBlurOtherBottomOn, edgeBlurOtherTopOn
} from '../../util/edgeBlurSetting';
import { edgeBlurRadiusOf } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';
import {
  GA_HEADER_H, GA_ROW_H, GaDivider, GaPageHeader, GaSectionHeader, GaStatusNotice,
  gaErrorText, gaHorizontalPad, gaIconFg, gaPageBg, gaSoftFill, gaSurfaceBg
} from './GroupAdminShared';

interface ReactionsParam {
  chatId?: number;
}

@Builder
export function GroupReactionsPageBuilder(): void {
  GroupReactionsPage();
}

@Component
export struct GroupReactionsPage {
  private navStack: NavPathStack | undefined = undefined;
  private readonly chatDestToken: number = allocChatDestToken();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;
  @StorageProp(KEY_EDGE_BLUR_ON) private edgeBlurOn: boolean = EDGE_BLUR_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_TOP_ON) private edgeBlurTopOn: boolean = EDGE_BLUR_TOP_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_BOTTOM_ON) private edgeBlurBottomOn: boolean = EDGE_BLUR_BOTTOM_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_OTHER_TOP) private edgeBlurOtherTop: string = EDGE_BLUR_FOLLOW;
  @StorageProp(KEY_EDGE_BLUR_OTHER_BOTTOM) private edgeBlurOtherBottom: string = EDGE_BLUR_FOLLOW;

  @State private loadState: string = 'loading';
  @State private saving: boolean = false;
  @State private snapshot: GroupAdminSnapshot | null = null;
  @State private draftMode: AvailableReactionsMode = 'all';
  @State private draftEmojis: string[] = [];
  @State private extraReactions: TdObject[] = [];
  @State private rightsLocked: boolean = false;
  @State private allChoices: string[] = STANDARD_REACTION_EMOJIS.slice();
  @State private scrollViewH: number = 0;
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();

  private origMode: AvailableReactionsMode = 'all';
  private origEmojis: string[] = [];
  private origMaxCount: number = 0;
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
    const param = ctx.pathInfo.param as ReactionsParam | undefined;
    if (this.initialized && (param?.chatId ?? 0) === this.chatId) { return; }
    this.chatId = param?.chatId ?? 0;
    this.initialized = true;
    this.load();
  }

  private edgeBlurTopActive(): boolean {
    return edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop);
  }

  private edgeBlurBottomActive(): boolean {
    return edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom);
  }

  private load(): void {
    if (this.chatId === 0) { this.loadState = 'error'; return; }
    this.loadState = 'loading';
    loadGroupAdminSnapshot(this.chatId).then((snap: GroupAdminSnapshot): void => {
      if (!this.active) { return; }
      this.snapshot = snap;
      this.origMode = snap.availableReactions.mode;
      this.origEmojis = snap.availableReactions.emojis.slice();
      this.origMaxCount = snap.availableReactions.maxReactionCount;
      this.extraReactions = (snap.availableReactions.extraReactions ?? []).slice();
      this.rightsLocked = !(snap.viewerIsCreator || snap.viewerRights.changeInfo);
      this.draftMode = this.origMode;
      this.draftEmojis = this.origEmojis.slice();
      const merged: string[] = STANDARD_REACTION_EMOJIS.slice();
      for (const emoji of this.origEmojis) {
        if (merged.indexOf(emoji) < 0) {
          merged.push(emoji);
        }
      }
      this.allChoices = merged;
      this.loadState = 'ready';
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      logE(`GroupReactionsPage.load failed: ${err.message}`);
      this.loadState = 'error';
    });
  }

  private isDirty(): boolean {
    if (this.draftMode !== this.origMode) { return true; }
    if (this.draftMode !== 'some') { return false; }
    if (this.draftEmojis.length !== this.origEmojis.length) { return true; }
    for (const emoji of this.draftEmojis) {
      if (this.origEmojis.indexOf(emoji) < 0) { return true; }
    }
    return false;
  }

  private toggleEmoji(emoji: string): void {
    const idx: number = this.draftEmojis.indexOf(emoji);
    if (idx >= 0) {
      this.draftEmojis = this.draftEmojis.filter((item: string): boolean => item !== emoji);
    } else {
      this.draftEmojis = [...this.draftEmojis, emoji];
    }
  }

  private save(): void {
    if (this.saving || this.rightsLocked || !this.isDirty()) { return; }
    const effectiveMode: AvailableReactionsMode =
      this.draftMode === 'some' && this.draftEmojis.length === 0 && this.extraReactions.length === 0
        ? 'none' : this.draftMode;
    this.saving = true;
    setChatAvailableReactions(this.chatId, effectiveMode, this.draftEmojis, this.origMaxCount, this.extraReactions)
      .then((): void => {
        if (!this.active) { return; }
        this.saving = false;
        this.origMode = effectiveMode;
        this.draftMode = effectiveMode;
        this.origEmojis = effectiveMode === 'some' ? this.draftEmojis.slice() : [];
        if (effectiveMode !== 'some') {
          this.draftEmojis = [];
          this.extraReactions = [];
        }
        showToast(str('ga_saved'), 1400);
        this.navStack?.pop();
      })
      .catch((err: TdError): void => {
        if (!this.active) { return; }
        this.saving = false;
        logE(`GroupReactionsPage.save failed: ${err.message}`);
        showToast(gaErrorText(err.message, str('ga_failed')), 1800);
      });
  }

  @Builder
  private modeRow(mode: AvailableReactionsMode, label: string, showDivider: boolean) {
    Column() {
      Row() {
        Text(label)
          .fontSize(15.5)
          .fontWeight(this.draftMode === mode ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(COLOR_TEXT_PRIMARY)
          .layoutWeight(1);
        if (this.draftMode === mode) {
          SymbolGlyph($r('sys.symbol.checkmark'))
            .fontSize(17)
            .fontColor([gaIconFg('green', this.appDark)]);
        }
      }
      .width('100%')
      .height(GA_ROW_H)
      .alignItems(VerticalAlign.Center)
      .opacity(this.rightsLocked ? 0.6 : 1)
      .onClick((): void => {
        if (this.rightsLocked) { return; }
        this.draftMode = mode;
        if (mode === 'some' && this.draftEmojis.length === 0 && this.extraReactions.length === 0) {
          this.draftEmojis = STANDARD_REACTION_EMOJIS.slice(0, 7);
        }
      });

      if (showDivider) {
        GaDivider({ indent: 0 });
      }
    }
    .width('100%');
  }

  build() {
    HdsNavDestination() {
      Stack({ alignContent: Alignment.Top }) {
        if (this.loadState === 'loading') {
          Column() { LoadingProgress().width(30).height(30).color(COLOR_PRIMARY); }
            .width('100%').height('100%').justifyContent(FlexAlign.Center);
        } else if (this.loadState === 'error' || this.snapshot === null) {
          Column({ space: 12 }) {
            GaStatusNotice({
              icon: 'sys.symbol.exclamationmark_triangle',
              tint: 'orange',
              message: str('ga_load_failed_short'),
              actionText: str('settings_retry'),
              onAction: (): void => { this.load(); }
            });
          }
          .width('100%').height('100%').justifyContent(FlexAlign.Center)
          .padding({ left: gaHorizontalPad(this.screenW), right: gaHorizontalPad(this.screenW) });
        } else {
          Scroll() {
            Column() {
              if (this.rightsLocked) {
                Row() {
                  GaStatusNotice({
                    icon: 'sys.symbol.lock_fill',
                    tint: 'orange',
                    message: str('ga_no_permission')
                  });
                }.width('100%').padding({ bottom: 8 });
              }
              GaSectionHeader({ title: str('ga_reactions_members_can') });
              this.modeRow('all', str('ga_reactions_all'), true);
              this.modeRow('some', str('ga_reactions_some'), true);
              this.modeRow('none', str('ga_reactions_none'), false);

              if (this.draftMode === 'some') {
                if (this.extraReactions.length > 0) {
                  Row() {
                    GaStatusNotice({
                      icon: 'sys.symbol.info_circle',
                      tint: 'neutral',
                      message: str('ga_custom_reactions_preserved', String(this.extraReactions.length))
                    });
                  }.width('100%').padding({ top: 10 });
                }
                GaSectionHeader({
                  title: str('ga_reactions_selected_count', String(this.draftEmojis.length))
                });
                Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
                  ForEach(this.allChoices, (emoji: string) => {
                    Stack({ alignContent: Alignment.Center }) {
                      Text(emoji).fontSize(26);
                    }
                    .width(50)
                    .height(50)
                    .margin({ right: 8, bottom: 8 })
                    .borderRadius(14)
                    .backgroundColor(this.draftEmojis.indexOf(emoji) >= 0
                      ? gaSoftFill('green', this.appDark)
                      : gaSurfaceBg(this.appDark))
                    .border({
                      width: this.draftEmojis.indexOf(emoji) >= 0 ? 1.5 : 0,
                      color: this.draftEmojis.indexOf(emoji) >= 0 ? COLOR_PRIMARY : Color.Transparent
                    })
                    .opacity(this.rightsLocked ? 0.6 : 1)
                    .onClick((): void => {
                      if (!this.rightsLocked) { this.toggleEmoji(emoji); }
                    });
                  }, (emoji: string): string =>
                    `rx_${emoji}_${this.draftEmojis.indexOf(emoji) >= 0 ? 1 : 0}_${this.rightsLocked ? 1 : 0}`);
                }
                .width('100%')
                .padding({ top: 4 });
              }

              Text(str('ga_reactions_footer_note'))
                .fontSize(12)
                .lineHeight(18)
                .fontColor(COLOR_TEXT_SECONDARY)
                .width('100%')
                .padding({ top: 18, bottom: 8 });
            }
            .width('100%')
            .padding({
              top: this.topSafe + GA_HEADER_H + 6,
              left: gaHorizontalPad(this.screenW),
              right: gaHorizontalPad(this.screenW),
              bottom: this.bottomSafe + 32
            });
          }
          .width('100%')
          .height('100%')
          .scrollBar(BarState.Off)
          .align(Alignment.Top)
          .onAreaChange((_old: Area, area: Area): void => {
            const h: number = Number(area.height);
            if (h > 0 && Math.abs(h - this.scrollViewH) > 0.5) { this.scrollViewH = h; }
          })
          .attributeModifier(this.edgeBlur.bind(
            edgeBlurRadiusOf(this.edgeBlurTopActive() || this.edgeBlurBottomActive()),
            this.scrollViewH, this.edgeBlurTopActive(), this.edgeBlurBottomActive()));
        }

        GaPageHeader({
          title: str('ga_reactions_title'),
          actionText: this.loadState === 'ready' && !this.rightsLocked ? str('save') : '',
          actionEnabled: !this.rightsLocked && this.isDirty() && !this.saving,
          busy: this.saving,
          onBack: (): void => { this.navStack?.pop(); },
          onAction: (): void => { this.save(); }
        });
      }
      .width('100%')
      .height('100%')
      .backgroundColor(gaPageBg(this.appDark))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
    }
    .hideTitleBar(true)
    .onReady((ctx: NavDestinationContext): void => { this.handleReady(ctx); })
    .onShown((): void => { markChatDestShown(this.chatDestToken); })
    .onHidden((): void => { markChatDestHidden(this.chatDestToken, false); });
  }
}
