import { showToast } from '../../util/toast';
import { router, promptAction } from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { openUrl } from '../../util/openUrl';
import { refreshWebBridge } from '../../store/ProxyApi';
import { webBrowserTarget } from '../../util/webBrowserNav';
import { normalizeTelegramLink, isTelegramInternalUrl } from '../../util/linkNav';
import { normalizeTgScheme } from '../../util/deepLink';
import { handleMiniAppBackPress } from '../../util/miniAppRuntime';
import { openTelegramLink } from '../../util/openTelegramLink';
import {
  COLOR_PAGE_BG, COLOR_PRIMARY, COLOR_SURFACE, COLOR_TEXT_PRIMARY, COLOR_ICON_SECONDARY, COLOR_TEXT_SECONDARY,
  KEY_APP_DARK
} from '../../util/theme';
import { overlayMaterial, MATERIAL_EPOCH } from '../../util/overlayMaterial';
import { logE } from '../../util/log';

interface BrowserParams {
  url?: string;
  gameMode?: boolean;
  title?: string;
}

const GAME_PROXY_BOOTSTRAP: string =
  'window.TelegramGameProxy=window.TelegramGameProxy||{shareScore:function(){}};';

function hostOf(url: string): string {
  let rest = url;
  const scheme = rest.indexOf('://');
  if (scheme >= 0) { rest = rest.substring(scheme + 3); }
  const slash = rest.indexOf('/');
  return slash >= 0 ? rest.substring(0, slash) : rest;
}

@Entry
@Component
struct InAppBrowserPage {
  // 材质档位（厚度/光感）改变时重绘。overlayMaterial 是 util，订阅不了
  // AppStorage，只能由调用方订阅，同 LANGUAGE_EPOCH 的做法。
  @StorageProp(MATERIAL_EPOCH) private materialEpoch: number = 0;
  // Web 深色跟 App 的深浅色走（issue #181）：KEY_APP_DARK 由 EntryAbility 在颜色模式变化时写，
  // 系统深色和 App 内「夜间模式」都覆盖。
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @State pageTitle: string = '';
  @State currentUrl: string = '';
  @State progress: number = 0;
  @State loadFailed: boolean = false;
  @State gameMode: boolean = false;
  private controller: webview.WebviewController = new webview.WebviewController();
  private initialUrl: string = '';

  aboutToAppear(): void {
    // 代理可能在后台被自动切换换掉，开页面前让桥跟一次（内部失败只记日志）。
    refreshWebBridge();
    const params = this.getUIContext().getRouter().getParams() as BrowserParams | undefined;
    this.initialUrl = webBrowserTarget(params?.url ?? '');
    this.currentUrl = this.initialUrl;
    this.gameMode = params?.gameMode === true;
    this.pageTitle = (params?.title ?? '').trim();
  }

  onBackPress(): boolean {
    if (handleMiniAppBackPress()) {
      return true;
    }
    try {
      if (this.controller.accessBackward()) {
        this.controller.backward();
        return true;
      }
    } catch (caught) {
      const error = caught as BusinessError;
      logE(`InAppBrowser back failed: ${error.code} ${error.message}`);
    }
    return false;
  }

  // Telegram resources tapped inside a web page belong back in the app; only
  // real web navigation stays inside this WebView.
  private interceptTelegram(url: string): boolean {
    if (isTelegramInternalUrl(url)) {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const target: string = normalizeTgScheme(url);
      this.getUIContext().getRouter().back();
      openTelegramLink(context, target, false);
      return true;
    }
    // 非 http(s) 的私有 scheme（baiduboxapp:// 一类的拉起自家 App 跳转）不能
    // 交给 Web 组件——它渲染不了，主框架直接判失败，整页变成错误态（issue #77
    // 百度网盘正是这么挂的）。转交系统试着拉起对应应用，拉不起来就地忽略，
    // 网页本身留在原地。
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      openUrl(this.getUIContext().getHostContext() as common.UIAbilityContext, url, (): void => {});
      return true;
    }
    return false;
  }

  private openExternally(): void {
    const target = this.currentUrl !== '' ? this.currentUrl : this.initialUrl;
    openUrl(this.getUIContext().getHostContext() as common.UIAbilityContext, target, (): void => {
      showToast($r('app.string.web_no_browser'), 1800);
    });
  }

  private copyLink(): void {
    const target = this.currentUrl !== '' ? this.currentUrl : this.initialUrl;
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, target);
    pasteboard.getSystemPasteboard().setData(data).then((): void => {
      showToast($r('app.string.link_copied'), 1400);
    }).catch((error: BusinessError): void => {
      logE(`InAppBrowser copy failed: ${error.code} ${error.message}`);
      showToast($r('app.string.copy_failed'), 1400);
    });
  }

  private reload(): void {
    this.loadFailed = false;
    try {
      this.controller.refresh();
    } catch (caught) {
      const error = caught as BusinessError;
      logE(`InAppBrowser reload failed: ${error.code} ${error.message}`);
    }
  }

  @Builder
  moreMenu() {
    Menu() {
      MenuItem({ content: $r('app.string.web_reload') })
        .onClick((): void => this.reload());
      MenuItem({ content: $r('app.string.fl_copy_link') })
        .onClick((): void => this.copyLink());
      MenuItem({ content: $r('app.string.web_open_external') })
        .onClick((): void => this.openExternally());
    }
  }

  @Builder
  header() {
    Row({ space: 6 }) {
      Button() {
        SymbolGlyph($r('sys.symbol.xmark')).fontSize(20).fontColor([COLOR_TEXT_PRIMARY]);
      }.width(40).height(40).borderRadius(20).backgroundColor(Color.Transparent)
      .onClick((): void => { this.getUIContext().getRouter().back(); });
      Column({ space: 1 }) {
        Text(this.pageTitle !== '' ? this.pageTitle : $r('app.string.web_page'))
          .fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        Text(hostOf(this.currentUrl)).fontSize(11).fontColor(COLOR_TEXT_SECONDARY)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
      }.layoutWeight(1).alignItems(HorizontalAlign.Start);
      Button() {
        SymbolGlyph($r('sys.symbol.dot_grid_2x2')).fontSize(20).fontColor([COLOR_TEXT_PRIMARY]);
      }.width(40).height(40).borderRadius(20).backgroundColor(Color.Transparent)
      .bindMenu(this.moreMenu(), { systemMaterial: overlayMaterial('menu') });
    }
    .width('100%')
    // 顶栏自己吃掉状态栏那一条：高度加上 topSafe、内容用 padding 顶下来，
    // 于是那条由**顶栏的底色**来画，和顶栏浑然一体。
    //
    // 之前是根容器 padding 把整页推下来，那条归根容器画、是 page_bg，而顶栏
    // 是 surface —— 两个颜色紧挨着，看着仍然不沉浸（issue #7 原话："状态栏
    // 跟顶栏的颜色是不一样的"）。
    .height(50 + this.topSafe)
    .padding({ left: 6, right: 6, top: this.topSafe })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(COLOR_SURFACE);
  }

  build() {
    Column() {
      this.header();
      if (this.progress < 100 && !this.loadFailed) {
        Progress({ value: this.progress, total: 100, type: ProgressType.Linear })
          .width('100%').height(2).color(COLOR_PRIMARY);
      }
      Stack({ alignContent: Alignment.Center }) {
        Web({ src: this.initialUrl, controller: this.controller })
          // ArkWeb 深色默认关闭（官方《Web 深色模式适配》）。On 时网页的
          // @media(prefers-color-scheme: dark) 生效；forceDarkAccess 只在深色开启时起作用，
          // 对没写深色样式的网页做反色，已声明 color-scheme: dark 的网页不会被改。
          // 背景色跟着切，旋转/改尺寸时漏出来的底不再是白的。
          .darkMode(this.appDark ? WebDarkMode.On : WebDarkMode.Off)
          .forceDarkAccess(!this.gameMode)
          .backgroundColor(COLOR_PAGE_BG)
          .domStorageAccess(true)
          .javaScriptOnDocumentStart(this.gameMode ? [{ script: GAME_PROXY_BOOTSTRAP, scriptRules: ['*'] }] : [])
          // 百度系站点按 UA 分流，认不出的 UA 直接给错误页/白页。ArkWeb 默认
          // UA 带着 ArkWeb 标识，不在它们的白名单里——去掉自有标识、对齐主流
          // 移动端 Chrome 的形状，站点才走正常的移动版路径。
          .onControllerAttached((): void => {
            try {
              const ua: string = this.controller.getUserAgent();
              this.controller.setCustomUserAgent(
                ua.replace(/ArkWeb\/[\d.]+ /, '').replace('Mobile ', 'Mobile Safari/537.36 '));
            } catch (e) {
              // UA 设不上就用默认——大多数站点仍可用，不值得让整页失败。
            }
          })
          // target=_blank / window.open 的链接在本窗口继续开，而不是无声吞掉
          // ——没有这一段，网盘里"打开/下载"一类按钮点了没反应。
          .multiWindowAccess(false)
          .javaScriptAccess(true)
          .onlineImageAccess(true)
          .onLoadIntercept((event): boolean => {
            const url = event.data.getRequestUrl();
            return this.interceptTelegram(url);
          })
          .onPageBegin((event): void => {
            if (event) {
              this.currentUrl = event.url;
              this.loadFailed = false;
            }
          })
          .onTitleReceive((event): void => {
            if (event && event.title.trim() !== '') { this.pageTitle = event.title; }
          })
          .onProgressChange((event): void => {
            if (event) { this.progress = event.newProgress; }
          })
          .onErrorReceive((event): void => {
            // Only a main-frame failure means the page is unusable; subresource
            // errors (ads, trackers) fire this too and must not blank the page.
            if (event && event.request.isMainFrame()) {
              this.loadFailed = true;
            }
          })
          .width('100%').height('100%');

        if (this.loadFailed) {
          Column({ space: 12 }) {
            SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
              .fontSize(46).fontColor([COLOR_ICON_SECONDARY]);
            Text($r('app.string.web_load_failed')).fontSize(16).fontColor(COLOR_TEXT_PRIMARY);
            Button($r('app.string.settings_reload')).height(38).fontSize(14)
              .onClick((): void => this.reload());
          }.width('100%').height('100%').justifyContent(FlexAlign.Center)
          .backgroundColor(COLOR_PAGE_BG);
        }
      }.layoutWeight(1).width('100%');
    }
    .width('100%').height('100%')
    .backgroundColor(COLOR_PAGE_BG)
    // 少了 expandSafeArea 时，页面的布局区停在安全区边界，状态栏那一条不归
    // 页面画，露出的是窗口底色——看着就是"没沉浸"。padding 只负责把内容让开
    // 那一条，铺不铺满是另一回事，两个都要有。其余页面都是这么写的。
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    // 顶部不再由这里让开——那一条交给顶栏自己画（见上面的说明）。底部照旧。
    .padding({ bottom: this.bottomSafe });
  }
}
