// 置顶条默认显隐的持久化键。设置页那一行与聊天菜单项落到这一条；
// 唯一写入口是 AppSettings.setBoolean(key, value)（AppStorage + @Trace 镜像 + 磁盘）。
// 聊天页顶栏箭头只做当前会话临时展开/收起（LiveTopCardController.togglePinnedSessionVisibility），
// 不改写本键。
export const KEY_HIDE_PINNED_DEFAULT: string = 'hidePinnedByDefault';

@ObservedV2
export class PinnedVisibilityDefaults {
  @Trace private hiddenValue: boolean = true;
  @Trace revision: number = 0;

  get hidden(): boolean {
    return this.hiddenValue;
  }

  set hidden(value: boolean) {
    if (this.hiddenValue !== value) {
      this.hiddenValue = value;
      this.revision++;
    }
  }
}

export const pinnedVisibilityDefaults: PinnedVisibilityDefaults = new PinnedVisibilityDefaults();

// 置顶条的默认显隐是一个全局开关；按会话的临时展开/收起由 LiveTopCardController
// 在当前会话内存中维护，不落盘、也不再读旧版本遗留的 per-chat preferences。
// 所有会话默认统一读 pinnedVisibilityDefaults.hidden，全局写只走 AppSettings.setBoolean。
//
// 旧版本写进 pinned_visibility 这个 preferences 文件的 per-chat 记录不做清理，
// 也不再被读——它们不会复活，只是留在磁盘上。
@ObservedV2
export class PinnedVisibility {
  get hidden(): boolean {
    return pinnedVisibilityDefaults.hidden;
  }

  get revision(): number {
    return pinnedVisibilityDefaults.revision;
  }
}
