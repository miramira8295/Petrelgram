import { HdsNavDestination } from '@kit.UIDesignKit';
import {
  GroupAdminSnapshot, loadGroupAdminSnapshot, setChatProtectedContent,
  setSupergroupAggressiveAntiSpam, setSupergroupHiddenMembers
} from '../../store/ChatAdminApi';
import { TdError } from '../../tdkit/TdTypes';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import {
  GROUP_AUTO_DELETE_DEST, GROUP_EVENT_LOG_DEST, GROUP_MEMBERS_MANAGE_DEST,
  navigateToGroupAdminSub
} from '../../util/groupAdminNav';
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
  GA_HEADER_H, GaDivider, GaNavRow, GaPageHeader, GaSectionHeader, GaStatusNotice,
  GaToggleRow, gaAutoDeleteSummary, gaErrorText, gaHorizontalPad, gaPageBg
} from './GroupAdminShared';

interface SafetyParam {
  chatId?: number;
}

@Builder
export function GroupSafetyPageBuilder(): void {
  GroupSafetyPage();
}

@Component
export struct GroupSafetyPage {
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
  @State private draftAntiSpam: boolean = false;
  @State private draftHiddenMembers: boolean = false;
  @State private draftProtected: boolean = false;
  @State private scrollViewH: number = 0;
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();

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
    const param = ctx.pathInfo.param as SafetyParam | undefined;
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
      this.draftAntiSpam = snap.hasAggressiveAntiSpamEnabled;
      this.draftHiddenMembers = snap.hasHiddenMembers;
      this.draftProtected = snap.hasProtectedContent;
      this.loadState = 'ready';
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      logE(`GroupSafetyPage.load failed: ${err.message}`);
      this.loadState = 'error';
    });
  }

  private canEditProtected(): boolean {
    const snap = this.snapshot;
    return snap !== null && snap.viewerIsCreator;
  }

  private canAutoDelete(): boolean {
    const snap = this.snapshot;
    return snap !== null && (snap.viewerIsCreator || snap.viewerRights.changeInfo);
  }

  private canEditAnyToggle(): boolean {
    const snap = this.snapshot;
    return snap !== null && (
      snap.canToggleAggressiveAntiSpam || snap.canHideMembers || this.canEditProtected()
    );
  }

  private showEventLog(): boolean {
    const snap = this.snapshot;
    return snap !== null && snap.chatKind !== 'basic';
  }

  private canRestrict(): boolean {
    const snap = this.snapshot;
    return snap !== null && (snap.chatKind === 'supergroup' || snap.chatKind === 'channel') &&
      (snap.viewerIsCreator || snap.viewerRights.restrictMembers);
  }

  private isDirty(): boolean {
    const snap = this.snapshot;
    if (snap === null) { return false; }
    if (snap.canToggleAggressiveAntiSpam && this.draftAntiSpam !== snap.hasAggressiveAntiSpamEnabled) {
      return true;
    }
    if (snap.canHideMembers && this.draftHiddenMembers !== snap.hasHiddenMembers) {
      return true;
    }
    if (this.canEditProtected() && this.draftProtected !== snap.hasProtectedContent) {
      return true;
    }
    return false;
  }

  private async saveChanges(): Promise<void> {
    const snap = this.snapshot;
    if (this.saving || snap === null || !this.isDirty()) { return; }
    this.saving = true;
    const errors: string[] = [];
    if (snap.supergroupId > 0 && snap.canToggleAggressiveAntiSpam &&
      this.draftAntiSpam !== snap.hasAggressiveAntiSpamEnabled) {
      try {
        await setSupergroupAggressiveAntiSpam(snap.supergroupId, this.draftAntiSpam);
      } catch (e) {
        errors.push((e as TdError).message);
      }
    }
    if (snap.supergroupId > 0 && snap.canHideMembers &&
      this.draftHiddenMembers !== snap.hasHiddenMembers) {
      try {
        await setSupergroupHiddenMembers(snap.supergroupId, this.draftHiddenMembers);
      } catch (e) {
        errors.push((e as TdError).message);
      }
    }
    if (this.canEditProtected() && this.draftProtected !== snap.hasProtectedContent) {
      try {
        await setChatProtectedContent(this.chatId, this.draftProtected);
      } catch (e) {
        errors.push((e as TdError).message);
      }
    }
    if (!this.active) { return; }
    this.saving = false;
    if (errors.length > 0) {
      showToast(gaErrorText(errors[0], str('ga_failed')), 2000);
      this.load();
    } else {
      showToast(str('ga_saved'), 1400);
      this.load();
    }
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
              // 防止滥用
              if (this.snapshot.canToggleAggressiveAntiSpam || this.showEventLog()) {
                GaSectionHeader({ title: str('ga_safety_section_abuse') });
                if (this.snapshot.canToggleAggressiveAntiSpam) {
                  GaToggleRow({
                    icon: 'sys.symbol.checkmark_shield',
                    tint: 'green',
                    title: str('ga_safety_antispam'),
                    subtitle: str('ga_safety_antispam_sub'),
                    rowValue: this.draftAntiSpam,
                    rowEnabled: !this.saving,
                    showDivider: this.showEventLog(),
                    onToggle: (next: boolean): void => { this.draftAntiSpam = next; }
                  });
                }
                if (this.showEventLog()) {
                  GaNavRow({
                    icon: 'sys.symbol.clock',
                    tint: 'blue',
                    title: str('ga_safety_view_events'),
                    showDivider: false,
                    onTap: (): void => {
                      navigateToGroupAdminSub(GROUP_EVENT_LOG_DEST, { 'chatId': this.chatId });
                    }
                  });
                }
              }

              // 隐私
              if (this.snapshot.canHideMembers || this.canEditProtected()) {
                GaSectionHeader({ title: str('ga_safety_section_privacy') });
                if (this.snapshot.canHideMembers) {
                  GaToggleRow({
                    icon: 'sys.symbol.person_2',
                    tint: 'purple',
                    title: str('ga_safety_hide_members'),
                    subtitle: str('ga_safety_hide_members_sub'),
                    rowValue: this.draftHiddenMembers,
                    rowEnabled: !this.saving,
                    showDivider: this.canEditProtected(),
                    onToggle: (next: boolean): void => { this.draftHiddenMembers = next; }
                  });
                }
                if (this.canEditProtected()) {
                  GaToggleRow({
                    icon: 'sys.symbol.lock_fill',
                    tint: 'orange',
                    title: str('ga_safety_protected_content'),
                    subtitle: str('ga_safety_protected_content_sub'),
                    rowValue: this.draftProtected,
                    rowEnabled: !this.saving,
                    showDivider: false,
                    onToggle: (next: boolean): void => { this.draftProtected = next; }
                  });
                }
              }

              // 消息管理
              if (this.canAutoDelete() || this.canRestrict()) {
                GaSectionHeader({ title: str('ga_safety_section_messages') });
                if (this.canAutoDelete()) {
                  GaNavRow({
                    icon: 'sys.symbol.clock',
                    tint: 'blue',
                    title: str('cp_auto_delete_title'),
                    valueText: gaAutoDeleteSummary(this.snapshot.autoDeleteTime),
                    showDivider: this.canRestrict(),
                    onTap: (): void => {
                      navigateToGroupAdminSub(GROUP_AUTO_DELETE_DEST, { 'chatId': this.chatId });
                    }
                  });
                }
                if (this.canRestrict()) {
                  GaNavRow({
                    icon: 'sys.symbol.nosign',
                    tint: 'green',
                    title: this.snapshot.chatKind === 'channel' ? str('ga_tab_banned') : str('ga_restricted_and_banned'),
                    showDivider: false,
                    onTap: (): void => {
                      navigateToGroupAdminSub(GROUP_MEMBERS_MANAGE_DEST, {
                        'chatId': this.chatId,
                        'initialTab': this.snapshot?.chatKind === 'channel' ? 'banned' : 'restricted'
                      });
                    }
                  });
                }
              }

              Text(str('ga_safety_footer_note'))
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
          title: str('ga_safety_title'),
          actionText: this.loadState === 'ready' && this.canEditAnyToggle() ? str('save') : '',
          actionEnabled: this.isDirty() && !this.saving,
          busy: this.saving,
          onBack: (): void => { this.navStack?.pop(); },
          onAction: (): void => { this.saveChanges(); }
        });
      }
      .width('100%')
      .height('100%')
      .backgroundColor(gaPageBg(this.appDark))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
    }
    .hideTitleBar(true)
    .onReady((ctx: NavDestinationContext): void => { this.handleReady(ctx); })
    .onShown((): void => {
      markChatDestShown(this.chatDestToken);
      if (this.initialized && this.loadState === 'ready' && !this.isDirty()) {
        this.load();
      }
    })
    .onHidden((): void => { markChatDestHidden(this.chatDestToken, false); });
  }
}
