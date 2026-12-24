import assert from 'node:assert/strict';
import fs from 'node:fs';

function read(path) {
  return fs.readFileSync(path, 'utf8');
}

let checks = 0;
function check(cond, msg) {
  assert.ok(cond, msg);
  checks++;
}

// 1. OverlayManager single-host architecture & zero-reflow motion
const host = read('entry/src/main/ets/pages/common/InAppBannerHost.ets');
check(host.includes('getOverlayManager()') && host.includes('addComponentContent'),
  'InAppBannerHost must mount via UIContext.getOverlayManager()');
check(host.includes('HitTestMode.Transparent') && host.includes('HitTestMode.Default'),
  'InAppBannerHost must use Transparent outer + Default card hit-testing');
check(/InAppBannerOverlayView\(\)\s*\n?\s*\.hitTestBehavior\(HitTestMode\.Transparent\)/.test(host),
  'buildInAppBannerOverlay must apply HitTestMode.Transparent directly on the wrapped component and outer Stack so touches outside the banner pass through');
check(host.includes('this.bannerTopSafeVp() + 8') && host.includes('MAX_BANNER_WIDTH_VP: number = 460'),
  'InAppBannerHost must anchor at raw system topSafe + 8vp and maxWidth 460vp');
check(!host.includes('@Builder\n  private bannerCard'),
  'InAppBannerHost must not pass mutable card object into a parameterized @Builder');
check(host.includes('this.pressedMessageId') && host.includes('setAccessibilityFocused'),
  'InAppBannerHost must lock pressed message ID and wire accessibility focus pause');
check(!host.includes('event.velocityY < -700'),
  'InAppBannerHost must not dismiss via overly sensitive velocity shortcut');
check(host.includes('SWIPE_DISMISS_VP: number = 24') && host.includes('TAP_SLOP_VP: number = 8'),
  'InAppBannerHost must enforce 24vp swipe dismiss and 8vp tap slop');
check(host.includes('renderGroup(this.animating || this.dragging)'),
  'InAppBannerHost must enable renderGroup only while animating or dragging');
check(host.includes('announceForAccessibility'),
  'InAppBannerHost must politely announce new banners for accessibility');
check(!host.includes('sys.symbol.megaphone'),
  'InAppBannerHost must not use unsupported megaphone symbol');

// 2. Model & Queue privacy/timing contracts
const model = read('entry/src/main/ets/util/inAppBannerModel.ets');
check(model.includes('mustMask') && model.includes('maskCardForPrivacy'),
  'inAppBannerModel must mask privacy cards upfront and mid-display');
const queue = read('entry/src/main/ets/util/inAppBannerQueue.ets');
check(queue.includes('BANNER_DEFAULT_MS: number = 4000') &&
  queue.includes('BANNER_MAX_DURATION_MS: number = 6000') &&
  queue.includes('BANNER_GAP_MS: number = 350') &&
  queue.includes('BANNER_RATE_WINDOW_MS: number = 12000') &&
  queue.includes('BANNER_MUTE_DISMISSED_MS: number = 10000'),
  'inAppBannerQueue must match all UED §06 timing & rate constants');

// 3. Foreground/OS mutual exclusion, disablePinned, and typed scope
const notifSvc = read('entry/src/main/ets/services/NotificationService.ets');
check(notifSvc.includes('shouldNotifyUnderSettings') && notifSvc.includes('disablePinnedFor'),
  'NotificationService must enforce disablePinned');
check(notifSvc.includes('isInteractiveForeground()') && notifSvc.includes('currentInAppBannerSink()'),
  'NotificationService must split interactive foreground to in-app banner sink');
check(notifSvc.includes('isForegroundUnfocused()') && notifSvc.includes('updateForumTopicInfo') &&
  notifSvc.includes('updateDirectMessagesChatTopic') && notifSvc.includes('updateChatHasProtectedContent'),
  'NotificationService must handle window-unfocused, topic names, DM read, and protected chats');
check(notifSvc.includes("avatarPath: allowPreview ? this.senderAvatarPath(message, chatId) : ''"),
  'NotificationService must strip avatarPath when preview is disabled');

const filter = read('entry/src/main/ets/util/notificationFilter.ets');
check(filter.includes('textEntityTypeSpoiler') && filter.includes('rawThreadRootId'),
  'notificationFilter must detect textEntityTypeSpoiler and keep discussion threads routed to normal chat');

const nav = read('entry/src/main/ets/services/InAppBannerNavigator.ets');
check(!nav.includes("params['threadRootId']"),
  'InAppBannerNavigator must not route group banners into comment threads');

// 4. Context, quiet blockers & Settings toggle
const ctx = read('entry/src/main/ets/services/InAppBannerContext.ets');
check(ctx.includes('isChatListVisiblyShown') && ctx.includes('isVisibleNoticeScope') && ctx.includes('openSheetCount'),
  'InAppBannerContext must check chatlist visibility, typed scope, and blocking sheets');
const settings = read('entry/src/main/ets/pages/main/NotificationSettingsPage.ets');
check(settings.includes('KEY_IN_APP_BANNER_ENABLED') && settings.includes('inAppBannerCard'),
  'NotificationSettingsPage must expose device-local In-App Banner toggle');
const indexPage = read('entry/src/main/ets/pages/Index.ets');
check(indexPage.includes('installInAppBannerHost()') && indexPage.includes('setAppAuthReady'),
  'Index must install InAppBannerHost and sync auth ready state');

// 5. All 20 locales have all 12 banner/settings keys
const locales = ['base', 'en_US', 'zh_Hant', 'ja', 'ko', 'vi', 'de', 'fr', 'es', 'it', 'pt', 'id', 'ms', 'th', 'ru', 'uk', 'tr', 'ar', 'fa', 'hi'];
const reqKeys = ['banner_mention_badge', 'banner_dm_suffix', 'banner_discussion_suffix', 'banner_count_n',
  'banner_dismiss_a11y', 'banner_msg_unavailable', 'banner_cannot_open', 'ns_in_app_section',
  'ns_in_app_banner', 'ns_in_app_banner_device_sub', 'ns_in_app_banner_desc', 'ns_priority_note'];
for (const loc of locales) {
  const doc = JSON.parse(read(`entry/src/main/resources/${loc}/element/string.json`));
  const set = new Set(doc.string.map(s => s.name));
  for (const k of reqKeys) {
    check(set.has(k), `Missing ${k} in ${loc}`);
  }
}

console.log(`IN-APP BANNER V8 CONTRACT: PASS (${checks} checks)`);
