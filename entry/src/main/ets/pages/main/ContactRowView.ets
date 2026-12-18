import { ContactItem } from '../../store/ContactsStore';
import { AvatarView } from '../chatlist/AvatarView';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY } from '../../util/theme';
import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { APPEARANCE_EPOCH } from '../../util/appearance';

// 联系人页的一行。原来是 ContactsPage 里的 @Builder，跟着 ForEach 一次性为每个联系人
// 建一棵；现在是可复用组件，LazyForEach 滚动时滚出去的行进复用池、滚进来的行从池里取。
//
// **只管画，不管交互。** 点击、按压、长按菜单都挂在页面 LazyForEach 的 ListItem 上：
// ListItem 随行 key 重建，闭包里拿到的永远是这一行当下的联系人；挂在复用组件里的回调
// 会跟着节点进池，复用后还攥着上一个联系人。
//
// **不挂常驻 .animation()。** 复用时每换一次数据就是一次重渲染，常驻 .animation 会让每次
// 重渲染都同步冲刷一次（2026-09-14 贴纸视频那次 trace 量过）。按压态的过渡改由页面在
// 按压那一刻 animateTo 驱动一次（ContactsPage.setPressedContact）。
@Reusable
@Component
export struct ContactRowView {
  @StorageProp(APPEARANCE_EPOCH) appearanceEpoch: number = 0;
  @Prop contact: ContactItem;
  @Prop pressed: boolean = false;
  // 正在为这个联系人开会话或删除。
  @Prop busy: boolean = false;

  // 强调色是 theme 里的活绑定，读一次 epoch 让 ArkUI 记下依赖。
  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  // 常态透明，使用页面共享面板的底色；按压使用全局浅柔高亮。
  private rowFill(): ResourceColor {
    return this.pressed ? $r('app.color.press_overlay') : Color.Transparent;
  }

  build() {
    Row({ space: 14 }) {
      AvatarView({
        avatarPath: this.contact.avatarPath,
        initials: this.contact.initials,
        colorSeed: this.contact.id,
        avatarSize: 48,
        isOnline: this.contact.online,
        onlineColor: $r('app.color.home_online_dot')
      });
      Column({ space: 3 }) {
        Text(this.contact.name)
          .fontSize(16.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        Text(this.contact.statusText)
          .fontSize(13.5)
          .fontWeight(this.contact.online ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.contact.online ? $r('app.color.home_online_text') : $r('app.color.home_preview_text'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);
      if (this.busy) {
        LoadingProgress()
          .width(18)
          .height(18)
          .color(this.accent())
          .transition(TransitionEffect.OPACITY
            .combine(TransitionEffect.scale({ x: 0.65, y: 0.65 }))
            .animation({
              duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 140),
              curve: Curve.EaseOut
            }));
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 64 })
    // 横向轴线对齐首页 ChatRow：左 17 + 头像 48 + 间距 14 = 文字起于 79vp。
    .padding({ left: 17, right: 17, top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.rowFill())
    .scale({ x: this.pressed ? 0.992 : 1, y: this.pressed ? 0.992 : 1 });
  }
}
