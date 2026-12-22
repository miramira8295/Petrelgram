import { MiniAppLaunch } from '../../util/miniAppModel';
import { openMiniAppOverlay } from '../../util/miniAppRuntime';
import { COLOR_PAGE_BG } from '../../util/theme';

// Legacy router compatibility shell. New launches mount directly in MiniAppOverlayHost
// so Mini Apps survive navigation and keep executing when minimized to a floating capsule.
@Entry
@Component
struct MiniAppPage {
  aboutToAppear(): void {
    const launch = this.getUIContext().getRouter().getParams() as MiniAppLaunch | undefined;
    if (launch !== undefined && launch !== null && launch.botUserId > 0) {
      openMiniAppOverlay(launch);
    }
    this.getUIContext().getRouter().back();
  }

  build() {
    Column()
      .width('100%')
      .height('100%')
      .backgroundColor(COLOR_PAGE_BG);
  }
}
