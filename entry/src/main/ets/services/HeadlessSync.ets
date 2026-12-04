import { common } from '@kit.AbilityKit';
import { flushPendingNotifications, initTdKit, getAuthService, getTdClient } from '../tdkit/Globals';
import { AuthStage } from '../tdkit/AuthService';
import { TdRequest, TdError } from '../tdkit/TdTypes';
import { initHeadlessSettings } from '../store/AppSettings';
import { ensureStringsFromContext } from '../util/strings';
import { logE, logI } from '../util/log';

// 延迟任务补收：主进程死亡时在扩展进程无头拉起 TDLib，等登录态就绪、
// 给通知管理器一个收集窗口（初始化时机由 Globals 装配的
// NotificationService 承担渲染），排干系统通知发布队列后干净关闭。
// 主进程仍活着时 TDLib 数据库被锁，Ready 永远不会到达 —— 超时静默退出，
// 消息由主进程自身处理。
const READY_TIMEOUT_MS: number = 20000;
const COLLECT_WINDOW_MS: number = 15000;
const DRAIN_TIMEOUT_MS: number = 5000;

export async function runHeadlessSync(context: common.Context): Promise<void> {
  // 扩展进程没有 UIAbility 维护前台标记、字符串源和本地通知开关：
  // 必须在 initTdKit 之前全部就绪，否则 str() 会退化输出原始 key（如 ns_new_message）、
  // TdWorkerBridge.init 也会把原始 key 灌进 worker，且本机分类通知开关会被忽略。
  AppStorage.setOrCreate('appIsForeground', false);
  ensureStringsFromContext(context.getApplicationContext());
  initHeadlessSettings(context);
  initTdKit(context, true);
  const client = getTdClient();
  const auth = getAuthService();
  if (client === undefined || auth === undefined) {
    logI('[HeadlessSync] TDLib runtime unavailable');
    return;
  }
  return new Promise<void>((resolve: (v: void) => void) => {
    let settled = false;
    let offAuth: (() => void) | null = null;
    const finish = (): void => {
      if (settled) {
        return;
      }
      settled = true;
      if (offAuth !== null) {
        offAuth();
        offAuth = null;
      }
      // 先排干 110ms 限频发布队列再发 close，避免窗口尾声到达的消息还没真正 publish 就随进程收掉。
      flushPendingNotifications(DRAIN_TIMEOUT_MS).catch((): void => {}).finally((): void => {
        // 请求 TDLib 干净关闭（binlog 落盘）；不等回执，进程随任务结束。
        if (getTdClient() === client) {
          const req: TdRequest = { '@type': 'close' };
          client.send(req).catch((e: TdError): void => {
            logE(`HeadlessSync.close failed: ${e.message}`);
          });
        }
        resolve();
      });
    };
    const timeout = setTimeout((): void => {
      logI('[HeadlessSync] ready timeout — main process likely alive, skip');
      finish();
    }, READY_TIMEOUT_MS);
    offAuth = auth.onStageChange((stage: AuthStage): void => {
      if (stage !== AuthStage.Ready || settled) {
        return;
      }
      clearTimeout(timeout);
      logI('[HeadlessSync] td ready — collecting notifications');
      setTimeout((): void => {
        logI('[HeadlessSync] collect window closed');
        finish();
      }, COLLECT_WINDOW_MS);
    });
  });
}
