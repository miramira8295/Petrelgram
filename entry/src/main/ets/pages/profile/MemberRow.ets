import { SymbolGlyphModifier } from '@kit.ArkUI';
import { AvatarView } from '../chatlist/AvatarView';
import { MemberItem } from '../../store/ChatProfileStore';
import { MEMBER_ROLE_CREATOR, MEMBER_ROLE_NONE } from '../../util/memberRole';
import {
  MEMBER_ACTION_BAN, MEMBER_ACTION_DELETE_MESSAGES, MEMBER_ACTION_MANAGE, MEMBER_ACTION_PROMOTE,
  MEMBER_ACTION_REMOVE, MEMBER_ACTION_RESTRICT, MEMBER_ACTION_TITLE, MemberMenuOptions,
  noMemberMenu
} from '../../util/memberMenu';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY } from '../../util/theme';
import { isOnlineStatusText } from '../../util/formatUserStatus';
import { str } from '../../util/strings';
import { isRightClickContextTrigger } from '../../util/mouseInteraction';

// 成员列表里的一行 + 它的长按菜单。
//
// 单独成组件而不是留在 ChatProfilePage 的 ForEach 里：bindContextMenu 要的是
// 一个不带参数的 @Builder（带参数的 @Builder 内部 UI 不会随状态刷新），组件
// 里的 @Prop 才能让菜单跟着权限变化重建。
//
// 复用组件（2026-09-14）：成员列表改走 LazyForEach，大群滚动时行进出复用池。所以两个
// 回调都只收 userId——回调跟着复用节点走，不能像原来那样攥着建它时的那个成员。

@Reusable
@Component
export struct MemberRow {
  @Prop member: MemberItem;
  @Prop options: MemberMenuOptions = noMemberMenu();
  @Prop showDivider: boolean = false;
  onOpenProfile: (userId: number) => void = (): void => {};
  onAction: (userId: number, action: string) => void = (): void => {};
  @State private menuShown: boolean = false;

  aboutToReuse(): void {
    this.menuShown = false;
  }

  aboutToDisappear(): void {
    this.menuShown = false;
  }

  @Styles
  rowNormalStyle() {
    .backgroundColor(Color.Transparent)
  }

  @Styles
  rowPressedStyle() {
    .backgroundColor($r('app.color.press_overlay'))
  }

  // 标签文案：有自定义头衔就用它，否则按身份给默认词。
  private roleLabel(): string {
    if (this.member.roleTitle !== '') {
      return this.member.roleTitle;
    }
    return this.member.role === MEMBER_ROLE_CREATOR ? str('ga_creator') : str('ga_admin');
  }

  @Builder
  contextMenu() {
    Menu() {
      if (this.options.showPromote) {
        MenuItem({
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.person_badge_plus')),
          content: this.options.promoteIsEdit ? str('mm_edit_admin') : str('mm_promote')
        }).onClick((): void => { this.onAction(this.member.userId, MEMBER_ACTION_PROMOTE); });
      }
      // 「编辑标签」紧跟在提权后面：两者都是管理员相关，而改称呼比调权限
      // 高频得多，放前面少一次误点。
      if (this.options.showEditTitle) {
        MenuItem({
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.square_and_pencil')),
          content: str('ga_edit_title')
        }).onClick((): void => { this.onAction(this.member.userId, MEMBER_ACTION_TITLE); });
      }
      if (this.options.showRestrict) {
        MenuItem({
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.lock_fill')),
          content: str('mm_restrict')
        }).onClick((): void => { this.onAction(this.member.userId, MEMBER_ACTION_RESTRICT); });
      }
      if (this.options.showBan) {
        MenuItem({
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.nosign')),
          content: str('ga_ban_short')
        }).onClick((): void => { this.onAction(this.member.userId, MEMBER_ACTION_BAN); });
      }
      if (this.options.showRemove) {
        MenuItem({
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.xmark_circle')),
          content: str('ga_remove_member')
        }).onClick((): void => { this.onAction(this.member.userId, MEMBER_ACTION_REMOVE); });
      }
      if (this.options.showDeleteMessages) {
        MenuItem({
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.trash')),
          content: str('ga_delete_all')
        }).onClick((): void => { this.onAction(this.member.userId, MEMBER_ACTION_DELETE_MESSAGES); });
      }
    }
  }

  @Builder
  rowBody() {
    Row({ space: 12 }) {
      AvatarView({
        avatarPath: this.member.avatarPath, initials: this.member.initials,
        colorSeed: this.member.userId, avatarSize: 40
      });
      Column({ space: 2 }) {
        Text(this.member.name).fontSize(15.5).fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        Text(this.member.status).fontSize(13)
          .fontColor(isOnlineStatusText(this.member.status)
            ? $r('app.color.home_online_text') : $r('app.color.home_preview_text'));
      }.alignItems(HorizontalAlign.Start).layoutWeight(1);
      // 身份/成员标签。普通成员默认不挂（避免整列都是标签），但被打了
      // chatMemberTag 的成员例外——标签就是打给所有人看的。
      if (this.member.role !== MEMBER_ROLE_NONE || this.member.tag !== '') {
        Text(this.member.tag !== '' ? this.member.tag : this.roleLabel())
          .fontSize(11.5).fontColor(COLOR_PRIMARY)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: 96 })
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .backgroundColor($r('app.color.home_search_fill'))
          .borderRadius(10)
          .flexShrink(0);
      }
      if (this.options.anyVisible) {
        Button({ type: ButtonType.Circle }) {
          Column({ space: 3 }) {
            Row().width(3.4).height(3.4).borderRadius(1.7).backgroundColor($r('app.color.home_meta_text'));
            Row().width(3.4).height(3.4).borderRadius(1.7).backgroundColor($r('app.color.home_meta_text'));
            Row().width(3.4).height(3.4).borderRadius(1.7).backgroundColor($r('app.color.home_meta_text'));
          }
        }
        .width(32)
        .height(32)
        .backgroundColor(Color.Transparent)
        .accessibilityText(str('ga_manage_member'))
        .onClick((): void => { this.onAction(this.member.userId, MEMBER_ACTION_MANAGE); });
      } else {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(13).fontColor([$r('app.color.home_meta_text')]);
      }
    }
    .width('100%').constraintSize({ minHeight: 61 })
    .padding({ left: 16, right: 14, top: 10, bottom: 10 })
    .alignItems(VerticalAlign.Center)
    .stateStyles({ normal: this.rowNormalStyle, pressed: this.rowPressedStyle })
    .hoverEffect(HoverEffect.Highlight)
    .onClick((): void => { this.onOpenProfile(this.member.userId); });
  }

  build() {
    Column() {
      // 一项管理权限都没有就不挂菜单：空菜单比没有菜单更让人困惑。菜单只能
      // 整块挂上或不挂，所以这里分两支，而不是给 bindContextMenu 传开关。
      if (this.options.anyVisible) {
        Column() {
          this.rowBody();
        }
        .width('100%')
        .parallelGesture(
          LongPressGesture({ fingers: 1, repeat: false, duration: 420 })
            .onAction((): void => { this.menuShown = true; })
        )
        .onMouse((event: MouseEvent): void => {
          if (isRightClickContextTrigger(event.button === MouseButton.Right, event.action === MouseAction.Release)) {
            event.stopPropagation();
            this.menuShown = true;
          }
        })
        .bindContextMenu(this.menuShown, this.contextMenu, {
          onDisappear: (): void => { this.menuShown = false; }
        });
      } else {
        this.rowBody();
      }
      if (this.showDivider) {
        Divider().color($r('app.color.home_row_divider')).strokeWidth(0.5)
          .margin({ left: 68, right: 16 });
      }
    }.width('100%');
  }
}
