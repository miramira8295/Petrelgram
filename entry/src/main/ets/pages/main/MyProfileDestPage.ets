import { HdsNavDestination } from '@kit.UIDesignKit';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import { KEY_MAIN_TAB } from '../../util/chatNav';
import { collapseFloatingVideo } from '../../util/floatingVideoRuntime';
import { LEFT_PANE_SETTINGS, showLeftPane, splitLeftPaneEnabled } from '../../util/leftPaneState';
import { TAB_SETTINGS } from '../../util/mainTabIndex';
import { MyProfilePage } from './MyProfilePage';

// 从首页左上角头像推入「个人资料」页的 NavDestination 壳。
// 路由器（router_map.json）按名称动态构建本组件。
@Builder
export function MyProfilePageBuilder(): void {
  MyProfileDestPage();
}

@Component
export struct MyProfileDestPage {
  private navStack: NavPathStack | undefined = undefined;
  private readonly chatDestToken: number = allocChatDestToken();

  aboutToDisappear(): void {
    markChatDestHidden(this.chatDestToken, true);
  }

  build() {
    HdsNavDestination() {
      MyProfilePage({
        active: true,
        paneMode: false,
        onBack: (): void => { this.navStack?.pop(); },
        onOpenSettings: (): void => {
          this.navStack?.pop();
          if (splitLeftPaneEnabled()) {
            showLeftPane(LEFT_PANE_SETTINGS);
          } else {
            AppStorage.setOrCreate<number>(KEY_MAIN_TAB, TAB_SETTINGS);
          }
        }
      })
        .width('100%')
        .height('100%');
    }
    .hideTitleBar(true)
    .onBackPressed((): boolean => collapseFloatingVideo())
    .onReady((ctx: NavDestinationContext): void => {
      this.navStack = ctx.pathStack;
    })
    .onWillShow((): void => { markChatDestShown(this.chatDestToken); })
    .onShown((): void => { markChatDestShown(this.chatDestToken); })
    .onHidden((): void => { markChatDestHidden(this.chatDestToken); })
    .width('100%')
    .height('100%');
  }
}
