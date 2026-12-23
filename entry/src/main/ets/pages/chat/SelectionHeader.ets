// Chat scroll surfaces use a translucent fill/outline, without compositor blur or shadows.
import { SymbolGlyphModifier } from '@kit.ArkUI';
import { COLOR_TEXT_PRIMARY } from '../../util/theme';
import { CHAT_HEADER_ACTION_SIZE, CHAT_HEADER_RADIUS } from './ChatHeader';
import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { overlayBackdropBlur, overlayGlassFill } from '../../util/overlayMaterial';
import { materialModifier } from '../../util/materialModifier';
import { SystemGlassSurface } from './SystemGlassSurface';
import { systemMaterialState } from '../../util/systemMaterialSetting';
import { str } from '../../util/strings';
import { CHAT_HEADER_BASE_HEIGHT } from '../../util/ChatChromeGeometry';
import { SelectionSession } from './SelectionSession';

// 多选态的顶栏：✕ 退出、已选计数、转发 / 复制 / 删除。
//
// 从 ChatPage 搬出来。四个动作全部回调给页面——转发要开选择器、复制要拼文本
// 进剪贴板、删除要弹确认框，都不是这里做得了的。
//
// 圆形胶囊的样子和 ChatHeader 的返回键同款（尺寸/圆角/阴影/玻璃都取自那边
// 导出的常量），删除键只是把图标染成红色，所以没有单独抽第三份。

const DESTRUCTIVE: ResourceColor = '#FF3B30';

// 状态管理 V2（B2 批）。迁的理由不在本层的性能：V1 的 @Component 既不能声明
// @Param、也订阅不了 @ObservedV2 对象的 @Trace，而后续批次要把多选态收进一个
// SelectionSession 控制器、让这个宿主自己在 build() 里直读它——不先换体系就无从
// 谈起。本次迁移本身零行为变更。
//
// B7 更正：上面预告的那一步已经落地——selectedCount 这个 @Param number 已被
// `selection: SelectionSession` 引用整体取代，本组件改在 build() 里直读
// `this.selection.count()`。@Require 而不带默认值：调用点（ChatPage）必须传，
// 引用由页面的字段初始化器 new 出来、全生命周期不变，所以 @Param 那层的
// `!==` 永不成立，本组件不会因为父组件重建而整体重刷——只在 count() 依赖的
// `this.selection.ids` 这个 @Trace 翻转时才重算。
@ComponentV2
export struct SelectionHeader {
  // 材质档位（厚度/光感）改变时重绘。overlayMaterial 是 util，订阅不了
  // AppStorage，只能由调用方订阅，同 LANGUAGE_EPOCH 的做法。
  // B2 迁移时更正：V2 没有 @StorageProp / @StorageLink 的等价物，改由 ChatPage
  // 透传（页面自己就持有这个纪元，来自 V1 外壳 ChatPageEntry 的订阅）。
  // 去掉了 private：@Param 要由父组件构造传参。
  @Param materialEpoch: number = 0;
  // @Prop → @Param：V1 的 @Prop 对复杂类型是深拷贝、@Param 是引用传递，这两个
  // 都是 number，两者等价。本组件内部一处也没写过它们，所以不需要 @Once。
  @Param topSafe: number = 0;
  // selectedCount: number → selection: SelectionSession（B7）。原来的标量在
  // 每次多选集合变化时都要先在 ChatPage 里重算一遍、再靠 @Param 的 `!==`
  // 传下来；现在直接收控制器引用，本组件自己在 build() 里读
  // `this.selection.count()`（对 `this.selection.ids` 这个 @Trace 的同步取值，
  // 依赖照常建立，同 TopBanners 的 hasContent()/liveShowing() 写法）。
  @Require @Param selection: SelectionSession;

  // @Event 而不是 @Param：调用点传的是内联箭头函数，页面每重建一次都是新闭包，
  // @Param 的 `!==` 恒不相等会让本层白刷一遍。@Event 不具备观测能力，正好复现
  // 迁移前普通字段的行为。空实现默认值保留，让组件能脱离父组件独立预览。
  @Event onExit: () => void = (): void => {};
  // 多选中也能进搜索（用户要求两者可同开）。只在单独多选、栏在顶部时显示；
  // 已经在搜索时这条栏挪到底部，不再带🔍。
  @Param showSearch: boolean = false;
  @Param titleButtonAvoidRightVp: number = 0;
  @Event onSearch: () => void = (): void => {};
  @Event onForward: () => void = (): void => {};
  // 多选保存（issue #199）：照片/视频进相册、文件进下载目录。
  @Event onSave: () => void = (): void => {};
  // 选中的消息里有还没下完的视频才出「后台缓存」（services/chatBackgroundCache）。
  @Param canBackgroundCache: boolean = false;
  @Event onBackgroundCache: () => void = (): void => {};
  @Event onCopy: () => void = (): void => {};
  @Event onDelete: () => void = (): void => {};
  @Local private barWidthVp: number = 390;

  private compactOverflow(): boolean {
    const extraCount: number = (this.showSearch ? 1 : 0) + (this.canBackgroundCache ? 1 : 0);
    return this.barWidthVp < 420 || extraCount > 0;
  }

  @Builder
  overflowMenu() {
    Menu() {
      if (this.showSearch) {
        MenuItem({
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.magnifyingglass')),
          content: $r('app.string.fw_search_action')
        }).onClick((): void => { this.onSearch(); });
      }
      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.arrow_down_circle')),
        content: $r('app.string.fw_save_to_device')
      }).onClick((): void => { this.onSave(); });
      if (this.canBackgroundCache) {
        MenuItem({
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.arrow_down_to_line')),
          content: $r('app.string.dc_background_cache')
        }).onClick((): void => { this.onBackgroundCache(); });
      }
      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.plus_square_on_square')),
        content: $r('app.string.copy')
      }).onClick((): void => { this.onCopy(); });
      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.trash')),
        content: $r('app.string.delete')
      })
        .contentFontColor(DESTRUCTIVE)
        .onClick((): void => { this.onDelete(); });
    }
  }

  // 底色交给系统材质层，按压只叠一层很淡的暗色 + 缩放（2026-11-18 统一改造）。
  @Styles
  actionNormalStyle() {
    .backgroundColor(Color.Transparent)
    .opacity(1)
    .scale({ x: 1, y: 1 })
  }

  @Styles
  actionPressedStyle() {
    .backgroundColor('#1F000000')
    .opacity(0.72)
    .scale({ x: 0.9, y: 0.9 })
  }

  @Builder
  capsule(symbol: string, tint: ResourceColor, onTap: () => void) {
    Stack() {
      // 玻璃由系统沉浸材质承载（Toggle 承载层），内容只画图标。
      // 2026-11-25：这里原先是 effectsEnabled: false（写死关材质），用户看到的就是
      // 一排没有玻璃的图标——多选栏在聊天页里，跟顶栏那两颗胶囊同一套开关，
      // 所以改成读 systemMaterialState.chatEnabled；关掉材质时才退回 plainOutline 描边。
      SystemGlassSurface({ surface: 'control', effectsEnabled: systemMaterialState.chatEnabled, plainOutline: true,
        radius: CHAT_HEADER_RADIUS,
        fixedWidth: CHAT_HEADER_ACTION_SIZE,
        fixedHeight: CHAT_HEADER_ACTION_SIZE
      }) {
        Row() {
          SymbolGlyph($r(symbol)).fontSize(22).fontColor([tint]);
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .borderRadius(CHAT_HEADER_RADIUS)
        .stateStyles({ normal: this.actionNormalStyle, pressed: this.actionPressedStyle })
        .animation({
          duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 120),
          curve: Curve.EaseOut
        });
      }
    }
    .width(CHAT_HEADER_ACTION_SIZE)
    .height(CHAT_HEADER_ACTION_SIZE)
    .borderRadius(CHAT_HEADER_RADIUS)
    .hoverEffect(HoverEffect.Highlight)
    .onClick((): void => { onTap(); });
  }

  build() {
    Row({ space: 8 }) {
      this.capsule('sys.symbol.xmark', COLOR_TEXT_PRIMARY, (): void => { this.onExit(); });
      Text(str('cp_selected_n', this.selection.count()))
        .fontSize(16).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
        .layoutWeight(1).margin({ left: 6 });
      if (this.compactOverflow()) {
        // 窄屏收拢次要项至「更多」，保留「转发」直达（对齐 Entry.png）
        this.capsule('sys.symbol.arrowshape_turn_up_right', COLOR_TEXT_PRIMARY,
          (): void => { this.onForward(); });
        Stack() {
          SystemGlassSurface({
            surface: 'control', effectsEnabled: systemMaterialState.chatEnabled, plainOutline: true,
            radius: CHAT_HEADER_RADIUS,
            fixedWidth: CHAT_HEADER_ACTION_SIZE,
            fixedHeight: CHAT_HEADER_ACTION_SIZE
          }) {
            Row() {
              SymbolGlyph($r('sys.symbol.dot_grid_2x2')).fontSize(20).fontColor([COLOR_TEXT_PRIMARY]);
            }
            .width('100%').height('100%').justifyContent(FlexAlign.Center)
            .borderRadius(CHAT_HEADER_RADIUS)
            .stateStyles({ normal: this.actionNormalStyle, pressed: this.actionPressedStyle })
            .animation({
              duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 120),
              curve: Curve.EaseOut
            });
          }
        }
        .width(CHAT_HEADER_ACTION_SIZE)
        .height(CHAT_HEADER_ACTION_SIZE)
        .borderRadius(CHAT_HEADER_RADIUS)
        .accessibilityText($r('app.string.fw_more_actions'))
        .bindMenu(this.overflowMenu());
      } else {
        if (this.showSearch) {
          this.capsule('sys.symbol.magnifyingglass', COLOR_TEXT_PRIMARY,
            (): void => { this.onSearch(); });
        }
        this.capsule('sys.symbol.arrow_down_circle', COLOR_TEXT_PRIMARY,
          (): void => { this.onSave(); });
        if (this.canBackgroundCache) {
          this.capsule('sys.symbol.arrow_down_to_line', COLOR_TEXT_PRIMARY,
            (): void => { this.onBackgroundCache(); });
        }
        this.capsule('sys.symbol.arrowshape_turn_up_right', COLOR_TEXT_PRIMARY,
          (): void => { this.onForward(); });
        this.capsule('sys.symbol.plus_square_on_square', COLOR_TEXT_PRIMARY,
          (): void => { this.onCopy(); });
        this.capsule('sys.symbol.trash', DESTRUCTIVE, (): void => { this.onDelete(); });
      }
    }
    .width('100%')
    .height(this.topSafe + CHAT_HEADER_BASE_HEIGHT)
    .padding({ left: 12, right: 12 + this.titleButtonAvoidRightVp, top: this.topSafe + 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
    .onAreaChange((_oldArea: Area, newArea: Area): void => {
      const w: number = Number(newArea.width);
      if (Number.isFinite(w) && w > 0 && Math.abs(w - this.barWidthVp) >= 4) {
        this.barWidthVp = w;
      }
    })
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.translate({ y: -5 }))
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
        curve: Curve.EaseOut
      }));
  }
}
