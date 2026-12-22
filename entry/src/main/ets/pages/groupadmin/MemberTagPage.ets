import { HdsNavDestination } from '@kit.UIDesignKit';
import { getMemberStatus, setMemberTag } from '../../store/ChatAdminApi';
import { TdError } from '../../tdkit/TdTypes';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { avatarInitialOf } from '../../util/avatarInitial';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import { logE } from '../../util/log';
import { str } from '../../util/strings';
import { showToast } from '../../util/toast';
import { COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK } from '../../util/theme';
import { AvatarView } from '../chatlist/AvatarView';
import {
  GA_HEADER_H, GaPageHeader, GaSectionHeader, gaDangerColor, gaErrorText,
  gaHorizontalPad, gaIconFg, gaPageBg, gaSoftFill, gaSurfaceBg
} from './GroupAdminShared';

interface MemberTagParam {
  chatId?: number;
  userId?: number;
  memberName?: string;
  memberInitials?: string;
  memberAvatar?: string;
  memberStatus?: string;
  memberTag?: string;
}

@Builder
export function MemberTagPageBuilder(): void {
  MemberTagPage();
}

@Component
export struct MemberTagPage {
  private navStack: NavPathStack | undefined = undefined;
  private readonly chatDestToken: number = allocChatDestToken();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;

  @State private memberName: string = '';
  @State private memberInitials: string = '?';
  @State private memberAvatar: string = '';
  @State private memberStatus: string = '';
  @State private originalTag: string = '';
  @State private draftTag: string = '';
  @State private saving: boolean = false;

  private chatId: number = 0;
  private userId: number = 0;
  private initialized: boolean = false;
  private active: boolean = false;

  aboutToAppear(): void { this.active = true; }

  aboutToDisappear(): void {
    this.active = false;
    markChatDestHidden(this.chatDestToken, true);
  }

  private handleReady(ctx: NavDestinationContext): void {
    this.navStack = ctx.pathStack;
    const param = ctx.pathInfo.param as MemberTagParam | undefined;
    if (this.initialized && (param?.chatId ?? 0) === this.chatId && (param?.userId ?? 0) === this.userId) {
      return;
    }
    this.chatId = param?.chatId ?? 0;
    this.userId = param?.userId ?? 0;
    this.memberName = param?.memberName ?? '';
    this.memberInitials = param?.memberInitials ?? avatarInitialOf(this.memberName || '?');
    this.memberAvatar = param?.memberAvatar ?? '';
    this.memberStatus = param?.memberStatus ?? '';
    this.originalTag = (param?.memberTag ?? '').trim();
    this.draftTag = this.originalTag;
    this.initialized = true;
    if (this.chatId !== 0 && this.userId > 0) {
      getMemberStatus(this.chatId, this.userId).then((info): void => {
        if (!this.active) { return; }
        const freshTag: string = info.tag.trim();
        const untouched: boolean = this.draftTag.trim() === this.originalTag;
        this.originalTag = freshTag;
        if (untouched) {
          this.draftTag = freshTag;
        }
      }).catch((): void => {});
    }
  }

  private save(nextValue: string): void {
    if (this.saving || this.chatId === 0 || this.userId === 0) { return; }
    this.saving = true;
    setMemberTag(this.chatId, this.userId, nextValue.trim()).then((): void => {
      if (!this.active) { return; }
      this.saving = false;
      this.originalTag = nextValue.trim();
      this.draftTag = nextValue.trim();
      showToast(str('ga_saved'), 1400);
      this.navStack?.pop();
    }).catch((err: TdError): void => {
      if (!this.active) { return; }
      this.saving = false;
      logE(`MemberTagPage.save failed: ${err.message}`);
      showToast(gaErrorText(err.message, str('ga_failed')), 1800);
    });
  }

  build() {
    HdsNavDestination() {
      Stack({ alignContent: Alignment.Top }) {
        Scroll() {
          Column() {
            // 成员头部卡
            Row({ space: 12 }) {
              AvatarView({
                avatarPath: this.memberAvatar,
                animPath: '',
                animationPaused: true,
                initials: this.memberInitials,
                colorSeed: this.userId,
                avatarSize: 48
              });
              Column({ space: 2 }) {
                Text(this.memberName)
                  .fontSize(16.5).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                if (this.memberStatus !== '') {
                  Text(this.memberStatus)
                    .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                }
              }.alignItems(HorizontalAlign.Start).layoutWeight(1);
              if (this.draftTag.trim() !== '') {
                Text(this.draftTag.trim())
                  .fontSize(11).fontWeight(FontWeight.Medium)
                  .fontColor(gaIconFg('green', this.appDark))
                  .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                  .borderRadius(8)
                  .backgroundColor(gaSoftFill('green', this.appDark));
              }
            }
            .width('100%').padding({ top: 10, bottom: 8 });

            GaSectionHeader({ title: str('ga_shown_in_group') });
            TextInput({ placeholder: str('ga_member_tag_hint'), text: this.draftTag })
              .maxLength(16)
              .fontSize(15.5)
              .height(48)
              .padding({ left: 14, right: 14 })
              .borderRadius(14)
              .backgroundColor(gaSurfaceBg(this.appDark))
              .onChange((v: string): void => { this.draftTag = v; });

            Text($r('app.string.ga_member_tag_note'))
              .fontSize(12).lineHeight(18).fontColor(COLOR_TEXT_SECONDARY)
              .width('100%').padding({ top: 8 });

            // 实时消息气泡预览
            GaSectionHeader({ title: str('ga_message_preview') });
            Row({ space: 10 }) {
              AvatarView({
                avatarPath: this.memberAvatar,
                animPath: '',
                animationPaused: true,
                initials: this.memberInitials,
                colorSeed: this.userId,
                avatarSize: 34
              });
              Column({ space: 4 }) {
                Row({ space: 6 }) {
                  Text(this.memberName)
                    .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                  if (this.draftTag.trim() !== '') {
                    Text(this.draftTag.trim())
                      .fontSize(10.5).fontWeight(FontWeight.Medium)
                      .fontColor(gaIconFg('green', this.appDark))
                      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                      .borderRadius(6)
                      .backgroundColor(gaSoftFill('green', this.appDark));
                  }
                }.alignItems(VerticalAlign.Center);
                Text($r('app.string.ga_tag_preview_sample'))
                  .fontSize(14).fontColor(COLOR_TEXT_PRIMARY);
              }.alignItems(HorizontalAlign.Start).layoutWeight(1);
            }
            .width('100%').padding(14).borderRadius(16)
            .backgroundColor(gaSurfaceBg(this.appDark))
            .alignItems(VerticalAlign.Top);

            if (this.originalTag !== '') {
              Button($r('app.string.ga_remove_tag'))
                .width('100%').height(44).fontSize(15).fontWeight(FontWeight.Medium)
                .fontColor(gaDangerColor(this.appDark))
                .backgroundColor(gaSurfaceBg(this.appDark))
                .borderRadius(22)
                .margin({ top: 20 })
                .enabled(!this.saving)
                .onClick((): void => { this.save(''); });
            }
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

        GaPageHeader({
          title: str('ga_member_tag'),
          actionText: str('save'),
          actionEnabled: this.draftTag.trim() !== this.originalTag && !this.saving,
          busy: this.saving,
          onBack: (): void => { this.navStack?.pop(); },
          onAction: (): void => { this.save(this.draftTag); }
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
