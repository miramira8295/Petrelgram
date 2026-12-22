import { describe, expect, it } from '@ohos/hypium';
import { TdObject, TdRequest } from '../main/ets/tdkit/TdTypes';
import { InlineBtn, parseInlineKeyboard } from '../main/ets/store/MessageEntry';
import { KB_TEXT, KB_WEB_APP, parseReplyKeyboard } from '../main/ets/store/ReplyKeyboard';
import { inlineButtonKey, inlineButtonRowKey } from '../main/ets/util/inlineButtonKey';
import {
  MiniAppLaunch, MiniAppSession, buildMessageMiniAppLaunch, isSameMiniAppLaunch,
  miniAppOrigin, miniAppRequest, miniAppResult, resolveMessageMiniAppBotId
} from '../main/ets/util/miniAppModel';
import {
  MiniAppBridge, classifyMiniAppNavigation, miniAppBootstrap, miniAppBridgePermission,
  miniAppButton, miniAppCustomMethodResultScript, miniAppReceiveScript,
  parseMiniAppChatTypes, parseMiniAppEvent, resolveMiniAppTelegramUrl
} from '../main/ets/util/miniAppBridge';
import {
  MiniAppFloatBounds, clampMiniAppFloatPos, computeMiniAppSnap,
  defaultMiniAppFloatPos, dockedMiniAppFloatPos, expandedMiniAppFloatPos,
  snapMiniAppFloatPos
} from '../main/ets/util/miniAppFloating';
import {
  closeMiniAppOverlay, handleMiniAppBackPress, hasActiveMiniAppOverlay,
  isMiniAppOverlayMinimized, minimizeMiniAppOverlay, openMiniAppOverlay,
  registerMiniAppHost, restoreMiniAppOverlay
} from '../main/ets/util/miniAppRuntime';

function launch(kind: string = 'web'): MiniAppLaunch {
  return { kind, chatId: 7, botUserId: 7, title: 'Test', url: 'https://app.example/open',
    shortName: 'shop', startParameter: 'gift_123' };
}

function info(id: string, url: string = 'https://app.example/#tgWebAppData=signed'): TdObject {
  const nested: TdObject = { 'url': url, 'require_same_origin': true };
  return { '@type': 'webAppInfo', 'launch_id': id, 'url': nested };
}

class PendingMiniApp {
  resolve: (value: TdObject) => void = (_value: TdObject): void => {};
  promise: Promise<TdObject> = new Promise<TdObject>((resolve): void => { this.resolve = resolve; });
}

export default function miniAppTest() {
  describe('MiniApp', () => {
    it('消息WebApp保留专用动作，普通链接和回调不变', 0, () => {
      const markup = JSON.parse('{"@type":"replyMarkupInlineKeyboard","rows":[[' +
        '{"text":"Open","type":{"@type":"inlineKeyboardButtonTypeWebApp","url":"https://app.example"}},' +
        '{"text":"Site","type":{"@type":"inlineKeyboardButtonTypeUrl","url":"https://site.example"}},' +
        '{"text":"Next","type":{"@type":"inlineKeyboardButtonTypeCallback","data":"YQ=="}}]]}') as TdObject;
      const row = parseInlineKeyboard(markup)[0];
      expect(row[0].webAppUrl).assertEqual('https://app.example');
      expect(row[0].url).assertEqual('');
      expect(row[0].callbackData).assertEqual('');
      expect(row[1].url).assertEqual('https://site.example');
      expect(row[1].webAppUrl).assertEqual('');
      expect(row[2].callbackData).assertEqual('YQ==');
    });

    it('WebApp地址兼容对象形状，未知动作不会误作链接', 0, () => {
      const markup = JSON.parse('{"@type":"replyMarkupInlineKeyboard","rows":[[' +
        '{"text":"App","type":{"@type":"inlineKeyboardButtonTypeWebApp","url":{"url":"https://app.example"}}},' +
        '{"text":"Other","type":{"@type":"futureType","url":"https://other.example"}}]]}') as TdObject;
      const row = parseInlineKeyboard(markup)[0];
      expect(row[0].webAppUrl).assertEqual('https://app.example');
      expect(row[1].webAppUrl).assertEqual('');
      expect(row[1].url).assertEqual('');
    });

    it('同名WebApp换地址会更新内外层按钮键', 0, () => {
      const first: InlineBtn = { text: 'Open', url: '', webAppUrl: 'https://a.example', callbackData: '', isGame: false, style: '' };
      const second: InlineBtn = { text: 'Open', url: '', webAppUrl: 'https://b.example', callbackData: '', isGame: false, style: '' };
      expect(inlineButtonKey(0, 0, first) === inlineButtonKey(0, 0, second)).assertFalse();
      expect(inlineButtonRowKey(0, [first]) === inlineButtonRowKey(0, [second])).assertFalse();
    });

    it('消息入口请求openWebApp并携带主题', 0, () => {
      const request = miniAppRequest(launch(), true);
      expect(request['@type']).assertEqual('openWebApp');
      expect(request['chat_id']).assertEqual(7);
      expect(request['bot_user_id']).assertEqual(7);
      expect(request['url']).assertEqual('https://app.example/open');
      const parameters = request['parameters'] as TdObject;
      expect(parameters['application_name']).assertEqual('Petrel');
      expect((parameters['theme'] as TdObject)['background_color']).assertEqual(0x18222d);
    });

    it('主应用保留start参数', 0, () => {
      const request = miniAppRequest(launch('main'), false);
      expect(request['@type']).assertEqual('getMainWebApp');
      expect(request['start_parameter']).assertEqual('gift_123');
    });

    it('具名应用不隐式授予发送消息权限', 0, () => {
      const request = miniAppRequest(launch('link'), false);
      expect(request['@type']).assertEqual('getWebAppLinkUrl');
      expect(request['web_app_short_name']).assertEqual('shop');
      expect(request['allow_write_access']).assertFalse();
    });

    it('启动结果兼容新旧URL结构且不改签名数据', 0, () => {
      expect(miniAppResult(info('9007199254740993')).launchId).assertEqual('9007199254740993');
      expect(miniAppResult(info('1')).url).assertEqual('https://app.example/#tgWebAppData=signed');
      const old: TdObject = { 'url': 'https://app.example/old' };
      expect(miniAppResult(old).url).assertEqual('https://app.example/old');
    });

    it('HTTPS源规范化并保留非默认端口', 0, () => {
      expect(miniAppOrigin('https://APP.example:443/path?q=1#data')).assertEqual('https://app.example');
      expect(miniAppOrigin('https://app.example:8443/path')).assertEqual('https://app.example:8443');
      expect(miniAppOrigin('https://[::1]:8443/path')).assertEqual('https://[::1]:8443');
    });

    it('桥接拒绝不安全或混淆来源', 0, () => {
      for (const url of ['http://app.example', 'javascript:alert(1)', 'file:///etc/passwd',
        'https://app.example@evil.example/', 'https://app.example\\@evil.example/',
        'https://app.example:0', 'https://app.example:65536', ' https://app.example', 'https://app.example\n']) {
        expect(miniAppOrigin(url)).assertEqual('');
      }
    });

    it('桥接权限只允许启动源的HTTPS和端口', 0, () => {
      const root = JSON.parse(miniAppBridgePermission('https://app.example:8443/private#secret')) as TdObject;
      const permission = root['javascriptProxyPermission'] as TdObject;
      const rule = (permission['urlPermissionList'] as TdObject[])[0];
      expect(rule['host']).assertEqual('app.example');
      expect(rule['port']).assertEqual('8443');
      expect(rule['scheme']).assertEqual('https');
      expect(miniAppBridgePermission('https://app.example/#secret').includes('secret')).assertFalse();
    });

    it('关闭后才返回的启动也会释放且不展示', 0, async (): Promise<void> => {
      const pending = new PendingMiniApp();
      const closed: string[] = [];
      const session = new MiniAppSession((_r: TdRequest) => pending.promise, (id: string): void => { closed.push(id); });
      const opening = session.open(launch(), false);
      session.close();
      pending.resolve(info('123'));
      expect(await opening).assertNull();
      expect(closed.join(',')).assertEqual('123');
    });

    it('反复关闭只释放一次当前会话', 0, async (): Promise<void> => {
      const closed: string[] = [];
      const session = new MiniAppSession((_r: TdRequest) => Promise.resolve(info('123')),
        (id: string): void => { closed.push(id); });
      await session.open(launch(), false);
      session.close(); session.close();
      expect(closed.join(',')).assertEqual('123');
    });

    it('新启动不被旧响应覆盖', 0, async (): Promise<void> => {
      const old = new PendingMiniApp();
      const next = new PendingMiniApp();
      let calls = 0;
      const closed: string[] = [];
      const session = new MiniAppSession((_r: TdRequest) => ++calls === 1 ? old.promise : next.promise,
        (id: string): void => { closed.push(id); });
      const first = session.open(launch(), false);
      const second = session.open(launch(), false);
      next.resolve(info('2'));
      expect((await second)?.launchId).assertEqual('2');
      old.resolve(info('1'));
      expect(await first).assertNull();
      session.close();
      expect(closed.join(',')).assertEqual('1,2');
    });

    it('非法响应地址也会回收已创建会话', 0, async (): Promise<void> => {
      const closed: string[] = [];
      const session = new MiniAppSession((_r: TdRequest) => Promise.resolve(info('3', 'javascript:alert(1)')),
        (id: string): void => { closed.push(id); });
      let rejected = false;
      try { await session.open(launch(), false); } catch (_) { rejected = true; }
      expect(rejected).assertTrue();
      expect(closed.join(',')).assertEqual('3');
    });

    it('无launchId的主应用不发送closeWebApp', 0, async (): Promise<void> => {
      const closed: string[] = [];
      const session = new MiniAppSession((_r: TdRequest) => Promise.resolve(info('')),
        (id: string): void => { closed.push(id); });
      await session.open(launch('main'), false); session.close();
      expect(closed.length).assertEqual(0);
    });

    it('桥接容忍空数据并拒绝错误JSON与超长数据', 0, () => {
      expect(parseMiniAppEvent('web_app_ready', '')?.name).assertEqual('web_app_ready');
      expect(parseMiniAppEvent('web_app_ready', '""')?.name).assertEqual('web_app_ready');
      expect(parseMiniAppEvent('web_app_ready', 'null')?.name).assertEqual('web_app_ready');
      expect(parseMiniAppEvent('web_app_ready', '{')).assertNull();
      expect(parseMiniAppEvent('web_app_ready', '[]')).assertNull();
      expect(parseMiniAppEvent('web_app_ready', '"text"')).assertNull();
      expect(parseMiniAppEvent('other', '{}')).assertNull();
      expect(parseMiniAppEvent('web_app_ready', ' '.repeat(32769))).assertNull();
    });

    it('销毁桥接后不再调用页面', 0, () => {
      let received = 0;
      const bridge = new MiniAppBridge((): void => { received++; });
      bridge.postEvent('web_app_ready', '{}'); bridge.dispose(); bridge.postEvent('web_app_close', '{}');
      expect(received).assertEqual(1);
    });

    it('网页不能用错误布尔值显示按钮或注入颜色', 0, () => {
      const hidden = miniAppButton({ 'text': 'Pay', 'is_visible': 'true', 'color': 'url(evil)' });
      expect(hidden.visible).assertFalse();
      expect(hidden.color).assertEqual('#3390ec');
      const button = miniAppButton({ 'text': ' Continue ', 'is_visible': true, 'is_active': false });
      expect(button.text).assertEqual('Continue');
      expect(button.visible).assertTrue();
      expect(button.active).assertFalse();
      expect(miniAppButton({ 'text': ' ', 'is_visible': true }).visible).assertFalse();
    });

    it('回传事件安全编码引号和换行', 0, () => {
      const script = miniAppReceiveScript('popup_closed', { 'button_id': '\");evil();//\n' });
      expect(script.includes('\\"')).assertTrue();
      expect(script.includes('\\n')).assertTrue();
      expect(script.includes('receiveEvent("popup_closed",')).assertTrue();
    });

    it('消息内联WebApp优先使用viaBotUserId且只读频道走getWebAppUrl', 0, () => {
      expect(resolveMessageMiniAppBotId(99, true, 12)).assertEqual(99);
      expect(resolveMessageMiniAppBotId(0, true, 77)).assertEqual(77);
      expect(resolveMessageMiniAppBotId(0, false, -1001)).assertEqual(0);
      const readOnly = buildMessageMiniAppLaunch(-1001, 99, false, -1001, 'Channel',
        'menu://https://lottery.example/play', false);
      expect(readOnly !== null).assertTrue();
      expect(readOnly?.kind).assertEqual('keyboard');
      expect(readOnly?.botUserId).assertEqual(99);
      expect(readOnly?.title).assertEqual('');
      expect(readOnly?.url).assertEqual('https://lottery.example/play');
      const direct = buildMessageMiniAppLaunch(55, 0, true, 77, 'LotteryBot',
        'https://lottery.example/play', true);
      expect(direct?.kind).assertEqual('web');
      expect(direct?.botUserId).assertEqual(77);
      expect(direct?.title).assertEqual('LotteryBot');
    });

    it('回复键盘WebApp请求getWebAppUrl并补齐TDLib的#kb标记', 0, () => {
      const req = miniAppRequest({
        kind: 'keyboard', chatId: 0, botUserId: 7, title: 'Lottery',
        url: 'https://app.example/draw', buttonText: '抽奖'
      }, false);
      expect(req['@type']).assertEqual('getWebAppUrl');
      expect(req['bot_user_id']).assertEqual(7);
      expect(req['chat_id'] === undefined).assertTrue();
      expect(req['url']).assertEqual('https://app.example/draw#kb');
      const alreadyTagged = miniAppRequest({
        kind: 'keyboard', chatId: 0, botUserId: 7, title: 'Lottery',
        url: 'https://app.example/draw#kb'
      }, false);
      expect(alreadyTagged['url']).assertEqual('https://app.example/draw#kb');
      let threw = false;
      try {
        miniAppRequest({ kind: 'keyboard', chatId: 0, botUserId: 7, title: '', url: 'http://app.example/draw' }, false);
      } catch (_) { threw = true; }
      expect(threw).assertTrue();
    });

    it('openWebApp无写权限时自动降级getWebAppUrl并解析requireSameOrigin', 0, async (): Promise<void> => {
      const seenTypes: string[] = [];
      const seenUrls: string[] = [];
      const session = new MiniAppSession((req: TdRequest): Promise<TdObject> => {
        seenTypes.push(`${req['@type'] ?? ''}`);
        seenUrls.push(`${req['url'] ?? ''}`);
        if (seenTypes.length === 1) {
          return Promise.reject(new Error('Have no write access to the chat'));
        }
        const webAppUrl: TdObject = {
          '@type': 'webAppUrl', 'url': 'https://cdn.example/game#tgWebAppData=signed', 'require_same_origin': false
        };
        return Promise.resolve(webAppUrl);
      }, (_id: string): void => {});
      const result = await session.open(launch('web'), false);
      expect(seenTypes.join(',')).assertEqual('openWebApp,getWebAppUrl');
      expect(seenUrls[1]).assertEqual('https://app.example/open#kb');
      expect(result?.url).assertEqual('https://cdn.example/game#tgWebAppData=signed');
      expect(result?.requireSameOrigin).assertFalse();
      expect(miniAppResult(info('9')).requireSameOrigin).assertTrue();
    });

    it('附件菜单start://链接可构造openWebApp且兼容降级', 0, () => {
      const req = miniAppRequest({
        kind: 'attach', chatId: 7, botUserId: 7, title: 'Lottery', url: 'start://draw_42'
      }, false);
      expect(req['@type']).assertEqual('openWebApp');
      expect(req['url']).assertEqual('start://draw_42');
      const kbReq = miniAppRequest({
        kind: 'keyboard', chatId: 0, botUserId: 7, title: 'Lottery', url: 'start://draw_42'
      }, false);
      expect(kbReq['@type']).assertEqual('getWebAppUrl');
      expect(kbReq['url']).assertEqual('start://draw_42');
    });

    it('回复键盘解析keyboardButtonTypeWebApp并剥离menu://前缀', 0, () => {
      const msg = JSON.parse('{"id":10,"reply_markup":{"@type":"replyMarkupShowKeyboard","rows":[[' +
        '{"text":"打开抽奖","type":{"@type":"keyboardButtonTypeWebApp","url":"menu://https://draw.example/app#kb"}},' +
        '{"text":"帮助","type":{"@type":"keyboardButtonTypeText"}}]]}}') as TdObject;
      const kb = parseReplyKeyboard(msg);
      expect(kb !== null).assertTrue();
      expect(kb?.rows[0][0].type).assertEqual(KB_WEB_APP);
      expect(kb?.rows[0][0].url).assertEqual('https://draw.example/app#kb');
      expect(kb?.rows[0][1].type).assertEqual(KB_TEXT);
      expect(kb?.rows[0][1].url).assertEqual('');
    });

    it('自定义方法结果保留CloudStorage结构并安全转义行分隔符', 0, () => {
      const ok = miniAppCustomMethodResultScript('r1', '{"score":"100","ok":true}');
      expect(ok.includes('receiveEvent("custom_method_invoked",{"req_id":"r1","result":{"score":"100","ok":true}})')).assertTrue();
      const empty = miniAppCustomMethodResultScript('r2', '');
      expect(empty.includes('"result":null')).assertTrue();
      const sep = miniAppCustomMethodResultScript('r3', '"a\u2028b\u2029c"');
      expect(sep.includes('\\u2028')).assertTrue();
      expect(sep.includes('\\u2029')).assertTrue();
      const boot = miniAppBootstrap();
      expect(boot.includes('window.top!==window')).assertTrue();
      expect(boot.includes("window.location.protocol!=='https:'")).assertTrue();
    });

    it('单实例启动判据识别同一小程序并区分不同参数或机器人', 0, () => {
      const a = launch('web');
      expect(isSameMiniAppLaunch(null, a)).assertFalse();
      expect(isSameMiniAppLaunch(a, launch('web'))).assertTrue();
      expect(isSameMiniAppLaunch(a, launch('main'))).assertFalse();
      const diffUrl: MiniAppLaunch = { kind: 'web', chatId: 7, botUserId: 7, title: 'T', url: 'https://app.example/other' };
      expect(isSameMiniAppLaunch(a, diffUrl)).assertFalse();
      const diffBot: MiniAppLaunch = { kind: 'web', chatId: 7, botUserId: 8, title: 'T', url: 'https://app.example/open' };
      expect(isSameMiniAppLaunch(a, diffBot)).assertFalse();
      const linkA: MiniAppLaunch = { kind: 'link', chatId: 1, botUserId: 9, title: 'T', shortName: 's', startParameter: 'p' };
      const linkB: MiniAppLaunch = { kind: 'link', chatId: 2, botUserId: 9, title: 'T', shortName: 's', startParameter: 'p' };
      expect(isSameMiniAppLaunch(linkA, linkB)).assertTrue();
    });

    it('小程序内链规范化与导航分类覆盖iframe和自定义scheme', 0, () => {
      expect(resolveMiniAppTelegramUrl('/mybot?start=login_1')).assertEqual('https://t.me/mybot?start=login_1');
      expect(resolveMiniAppTelegramUrl('mybot?start=login_1')).assertEqual('https://t.me/mybot?start=login_1');
      expect(resolveMiniAppTelegramUrl('tg:resolve?domain=mybot&start=1')).assertEqual('tg://resolve?domain=mybot&start=1');
      expect(resolveMiniAppTelegramUrl('https://t.me/+hash')).assertEqual('https://t.me/+hash');
      expect(resolveMiniAppTelegramUrl('//evil.example/x')).assertEqual('');
      expect(resolveMiniAppTelegramUrl('javascript:alert(1)')).assertEqual('');

      expect(classifyMiniAppNavigation('tg://resolve?domain=bot', false)).assertEqual('telegram');
      expect(classifyMiniAppNavigation('tg:resolve?domain=bot', false)).assertEqual('telegram');
      expect(classifyMiniAppNavigation('https://t.me/bot?startgroup=1', true)).assertEqual('telegram');
      expect(classifyMiniAppNavigation('https://cdn.example/frame', false)).assertEqual('allow');
      expect(classifyMiniAppNavigation('https://app.example/next', true)).assertEqual('allow');
      expect(classifyMiniAppNavigation('http://plain.example', true)).assertEqual('external_web');
      expect(classifyMiniAppNavigation('ton://transfer/abc', true)).assertEqual('external_scheme');
      expect(classifyMiniAppNavigation('javascript:alert(1)', true)).assertEqual('block');
      expect(classifyMiniAppNavigation('file:///etc/passwd', true)).assertEqual('block');
    });

    it('inline chat_types 仅保留合法类型并去重', 0, () => {
      const parsed = parseMiniAppChatTypes(['users', 'GROUPS', 'invalid', 'users', 'channels', 'bots', 42] as Object);
      expect(parsed.join(',')).assertEqual('users,groups,channels,bots');
      expect(parseMiniAppChatTypes(undefined).length).assertEqual(0);
    });

    it('悬浮胶囊默认位置、键盘避让与左右吸边数学正确', 0, () => {
      const bounds: MiniAppFloatBounds = {
        screenW: 360, screenH: 800, topSafe: 40, bottomSafe: 28, keyboardH: 0,
        pillW: 148, pillH: 46, marginX: 12, topExtra: 10, bottomExtra: 84
      };
      const def = defaultMiniAppFloatPos(bounds);
      expect(def.x).assertEqual(200);
      expect(def.y).assertEqual(642);
      const snappedLeft = snapMiniAppFloatPos(40, 300, bounds);
      expect(snappedLeft.x).assertEqual(12);
      expect(snappedLeft.y).assertEqual(300);
      const snappedRight = snapMiniAppFloatPos(220, -20, bounds);
      expect(snappedRight.x).assertEqual(200);
      expect(snappedRight.y).assertEqual(50);
      const kbBounds: MiniAppFloatBounds = {
        screenW: 360, screenH: 800, topSafe: 40, bottomSafe: 28, keyboardH: 300,
        pillW: 148, pillH: 46, marginX: 12, topExtra: 10, bottomExtra: 84
      };
      const clampedKb = clampMiniAppFloatPos(200, 642, kbBounds);
      expect(clampedKb.y).assertEqual(442);

      const leftExp = expandedMiniAppFloatPos('left', 320, bounds);
      expect(leftExp.x).assertEqual(12);
      expect(leftExp.y).assertEqual(320);
      const rightExp = expandedMiniAppFloatPos('right', 900, bounds);
      expect(rightExp.x).assertEqual(200);
      expect(rightExp.y).assertEqual(642);

      const leftDock = dockedMiniAppFloatPos('left', 320, bounds, 44);
      expect(leftDock.x).assertEqual(0);
      expect(leftDock.y).assertEqual(320);
      const rightDock = dockedMiniAppFloatPos('right', 700, kbBounds, 44);
      expect(rightDock.x).assertEqual(316);
      expect(rightDock.y).assertEqual(442);

      // Centerline snap without fling
      const midRight = computeMiniAppSnap(150, 300, 0, bounds);
      expect(midRight.side).assertEqual('right');
      expect(midRight.x).assertEqual(200);
      expect(midRight.dockImmediately).assertFalse();
      // High-velocity fling crosses centerline
      const flingLeft = computeMiniAppSnap(200, 300, -600, bounds);
      expect(flingLeft.side).assertEqual('left');
      expect(flingLeft.x).assertEqual(12);
      expect(flingLeft.dockImmediately).assertFalse();
      // Pushing onto edge docks immediately
      const pushLeft = computeMiniAppSnap(1, 300, -20, bounds);
      expect(pushLeft.side).assertEqual('left');
      expect(pushLeft.dockImmediately).assertTrue();
      const pushRight = computeMiniAppSnap(211, 300, 20, bounds);
      expect(pushRight.side).assertEqual('right');
      expect(pushRight.dockImmediately).assertTrue();
    });

    it('miniAppRuntime 注册、拦截、最小化与注销闭环正确', 0, () => {
      let opened: boolean = false;
      let minimized: boolean = false;
      let backHits: number = 0;
      const off = registerMiniAppHost({
        open: (_l: MiniAppLaunch): boolean => { opened = true; minimized = false; return true; },
        minimize: (): void => { minimized = true; },
        restore: (): void => { minimized = false; },
        close: (): void => { opened = false; minimized = false; },
        handleBackPress: (): boolean => {
          if (!opened || minimized) { return false; }
          backHits++;
          return true;
        },
        isOpen: (): boolean => opened,
        isMinimized: (): boolean => minimized
      });
      expect(openMiniAppOverlay(launch('web'))).assertTrue();
      expect(hasActiveMiniAppOverlay()).assertTrue();
      expect(isMiniAppOverlayMinimized()).assertFalse();
      expect(handleMiniAppBackPress()).assertTrue();
      expect(backHits).assertEqual(1);
      minimizeMiniAppOverlay();
      expect(isMiniAppOverlayMinimized()).assertTrue();
      expect(handleMiniAppBackPress()).assertFalse();
      restoreMiniAppOverlay();
      expect(isMiniAppOverlayMinimized()).assertFalse();
      closeMiniAppOverlay();
      expect(hasActiveMiniAppOverlay()).assertFalse();
      off();
      expect(openMiniAppOverlay(launch('web'))).assertFalse();
    });
  });
}
