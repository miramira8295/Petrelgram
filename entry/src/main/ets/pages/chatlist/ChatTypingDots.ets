import { CHAT_LIST_RENDER_ACTIVE_KEY } from '../../util/chatListRenderGate';

// 独立的输入动态三点叶子组件（V1 @Component，安全嵌套在 V1 @Reusable ChatRow 内）。
// 将 280ms 节奏更新严格隔离在 3 个 4.5vp 圆点内部，避免触发父级 ChatRow 整行重建；
// 启用 renderGroup(true) 缓存离屏纹理，减少动效/省电或切后台时立即停表静止。
@Component
export struct ChatTypingDots {
  @Prop dotColor: ResourceColor = '#07735A';
  @Prop @Watch('onAnimateChanged') animate: boolean = true;
  @State private phase: number = 0;
  private timer: number = -1;
  private alive: boolean = false;

  aboutToAppear(): void {
    this.alive = true;
    this.syncTimer();
  }

  aboutToDisappear(): void {
    this.alive = false;
    this.stopTimer();
  }

  private onAnimateChanged(): void {
    this.syncTimer();
  }

  private stopTimer(): void {
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
    this.phase = 0;
  }

  private syncTimer(): void {
    if (!this.alive || !this.animate) {
      this.stopTimer();
      return;
    }
    if (this.timer !== -1) {
      return;
    }
    this.timer = setInterval((): void => {
      if (!this.alive || !this.animate) {
        this.stopTimer();
        return;
      }
      if (!(AppStorage.get<boolean>(CHAT_LIST_RENDER_ACTIVE_KEY) ?? true)) {
        return;
      }
      this.phase = (this.phase + 1) % 3;
    }, 280);
  }

  private dotOpacity(index: number): number {
    if (!this.animate) {
      return 1;
    }
    if (this.phase === index) {
      return 1;
    }
    if ((this.phase + 2) % 3 === index) {
      return 0.65;
    }
    return 0.35;
  }

  private dotScale(index: number): number {
    if (!this.animate) {
      return 1;
    }
    if (this.phase === index) {
      return 1.12;
    }
    if ((this.phase + 2) % 3 === index) {
      return 0.92;
    }
    return 0.78;
  }

  build() {
    Row({ space: 2.5 }) {
      Circle({ width: 4.5, height: 4.5 })
        .fill(this.dotColor)
        .opacity(this.dotOpacity(0))
        .scale({ x: this.dotScale(0), y: this.dotScale(0) })
        .animation(this.animate ? { duration: 240, curve: Curve.EaseInOut } : { duration: 0 });
      Circle({ width: 4.5, height: 4.5 })
        .fill(this.dotColor)
        .opacity(this.dotOpacity(1))
        .scale({ x: this.dotScale(1), y: this.dotScale(1) })
        .animation(this.animate ? { duration: 240, curve: Curve.EaseInOut } : { duration: 0 });
      Circle({ width: 4.5, height: 4.5 })
        .fill(this.dotColor)
        .opacity(this.dotOpacity(2))
        .scale({ x: this.dotScale(2), y: this.dotScale(2) })
        .animation(this.animate ? { duration: 240, curve: Curve.EaseInOut } : { duration: 0 });
    }
    .alignItems(VerticalAlign.Center)
    .renderGroup(true)
    .accessibilityLevel('no');
  }
}
