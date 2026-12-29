import { SymbolGlyphModifier } from '@kit.ArkUI';
import { navigationHaptics } from '../../services/NavigationHaptics';
import { getActiveTdAccountSlot, getTdClient } from '../../tdkit/Globals';
import { TdClient } from '../../tdkit/TdClient';
import { containerBlur, overlayMaterial } from '../../util/overlayMaterial';
import { isRightClickContextTrigger } from '../../util/mouseInteraction';
import { isFocusActivateKey, shouldConsumeFocusActivateKeyDown } from '../../util/focusKeyNav';

export type FolderTabAction = 'reorder' | 'edit' | 'mute' | 'markRead' | 'unread' | 'delete';

@Component
export struct FolderTabButton {
  folderId: number = 0;
  rail: boolean = false;
  @Prop canReorder: boolean = false;
  @Prop unreadOnly: boolean = false;
  @BuilderParam label: () => void;
  onFrame: (area: Area) => void = (): void => {};
  onSelect: () => void = (): void => {};
  onAction: (action: FolderTabAction, owner: TdClient) => void = (): void => {};
  @State private shown: boolean = false;
  @State private focused: boolean = false;
  private pressedSlot: string = '';
  private pressedOwner: TdClient | null = null;
  @StorageProp('appIsForeground') @Watch('visibilityChanged') private foreground: boolean = true;
  private consumed: boolean = false;
  private fingerDown: boolean = false;
  private startX: number = 0;
  private startY: number = 0;
  private pending: FolderTabAction | null = null;

  private touch(event: TouchEvent): void {
    if (this.shown || this.pending !== null) { return; }
    const point = event.touches[0];
    if (event.type === TouchType.Down && point) {
      if (event.touches.length !== 1) { this.cancelPress(); return; }
      this.startX = point.windowX;
      this.startY = point.windowY;
      this.pressedOwner = getTdClient();
      this.pressedSlot = getActiveTdAccountSlot();
      this.consumed = false;
      this.fingerDown = true;
    } else if (event.type === TouchType.Cancel || (event.type === TouchType.Move && point &&
      (event.touches.length !== 1 || Math.hypot(point.windowX - this.startX, point.windowY - this.startY) > 8))) {
      // A parent Scroll/List took the gesture. Ignore a late recognizer or click on release.
      this.cancelPress();
    } else if (event.type === TouchType.Up) {
      this.fingerDown = false;
    }
  }

  private tap(): void {
    if (!this.consumed && !this.shown && (!this.pressedOwner || this.sameOwner())) {
      this.onSelect();
    }
  }

  private sameOwner(): boolean {
    return this.pressedOwner === getTdClient() && this.pressedSlot === getActiveTdAccountSlot();
  }

  private cancelPress(): void {
    this.fingerDown = false;
    this.consumed = true;
    this.pressedOwner = null;
  }

  private visibilityChanged(): void {
    if (!this.foreground) { this.clearMenu(); }
  }

  private hold(): void {
    if (!this.fingerDown || this.consumed || !this.foreground || !this.pressedOwner || !this.sameOwner()) { return; }
    this.consumed = true;
    this.shown = true;
    navigationHaptics.play('folder');
  }

  private openByRightClick(): void {
    if (this.shown || this.pending !== null || !this.foreground) { return; }
    this.pressedOwner = getTdClient();
    this.pressedSlot = getActiveTdAccountSlot();
    this.fingerDown = false;
    this.consumed = true;
    this.shown = true;
  }

  private choose(action: FolderTabAction): void {
    if (!this.shown) { return; }
    this.pending = action;
    this.shown = false;
  }

  private dismissed(): void {
    const action = this.pending;
    const owner = this.pressedOwner;
    const valid = this.sameOwner();
    this.pending = null;
    this.shown = false;
    this.pressedOwner = null;
    if (action !== null && owner !== null && valid) { this.onAction(action, owner); }
  }

  private clearMenu(): void {
    this.pending = null;
    this.cancelPress();
    this.shown = false;
  }

  aboutToDisappear(): void { this.clearMenu(); }

  @Builder
  menu() {
    Menu() {
      if (this.canReorder) {
        MenuItem({ symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.line_3_horizontal')),
          content: $r('app.string.folder_menu_reorder') }).onClick((): void => this.choose('reorder'));
      }
      if (this.folderId > 0) {
        MenuItem({ symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.pencil_line')),
          content: $r('app.string.cf_edit') }).onClick((): void => this.choose('edit'));
        MenuItem({ symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.bell_slash')),
          content: $r('app.string.folder_menu_mute') }).onClick((): void => this.choose('mute'));
      }
      MenuItem({ symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.checkmark_circle')),
        content: $r('app.string.folder_menu_mark_read') }).onClick((): void => this.choose('markRead'));
      MenuItem({ symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.envelope')),
        content: this.unreadOnly ? $r('app.string.folder_show_all') : $r('app.string.folder_unread_only') })
        .onClick((): void => this.choose('unread'));
      if (this.folderId > 0) {
        MenuItem({ symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.trash')).fontColor([Color.Red]),
          content: $r('app.string.cf_delete') }).contentFontColor(Color.Red)
          .onClick((): void => this.choose('delete'));
      }
    }
  }

  build() {
    Column() { this.label(); }
      .backgroundColor(this.shown ? $r('app.color.surface') : Color.Transparent)
      .borderRadius(this.rail ? 12 : 14)
      .border({
        width: this.focused ? 1.5 : 0,
        color: $r('app.color.primary')
      })
      .focusable(true)
      .onFocus((): void => { this.focused = true; })
      .onBlur((): void => { this.focused = false; })
      .onKeyEvent((event: KeyEvent): boolean => {
        if (shouldConsumeFocusActivateKeyDown(event.keyCode, Number(event.type))) {
          return true;
        }
        if (isFocusActivateKey(event.keyCode, Number(event.type))) {
          this.tap();
          return true;
        }
        return false;
      })
      .onAreaChange((_old: Area, area: Area): void => this.onFrame(area))
      .onTouch((event: TouchEvent): void => this.touch(event))
      .onClick((): void => this.tap())
      .hoverEffect(HoverEffect.Highlight)
      .onMouse((event: MouseEvent): void => {
        if (isRightClickContextTrigger(event.button === MouseButton.Right, event.action === MouseAction.Release)) {
          event.stopPropagation();
          this.openByRightClick();
        }
      })
      .parallelGesture(LongPressGesture({ fingers: 1, duration: 420, repeat: false })
        .onAction((): void => this.hold()))
      .bindContextMenu(this.shown, this.menu(), {
        placement: this.rail ? Placement.RightTop : Placement.BottomLeft,
        preview: MenuPreviewMode.IMAGE,
        previewBorderRadius: this.rail ? 12 : 14,
        mask: { color: '#52000000' },
        modalMode: ModalMode.TARGET_WINDOW,
        backgroundBlurStyle: containerBlur('menu'),
        systemMaterial: overlayMaterial('menu'),
        hapticFeedbackMode: HapticFeedbackMode.DISABLED,
        onDisappear: (): void => this.dismissed()
      });
  }
}
