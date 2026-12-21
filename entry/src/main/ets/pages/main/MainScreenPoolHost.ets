import { IReusePool, UIUtils } from '@kit.ArkUI';
import { MainScreen } from './MainScreen';
import { ReusableMessageBubble } from '../chat/ReusableMessageBubble';
import {
  attachRootMessageReusePool,
  detachRootMessageReusePool,
  globalReusePoolAvailable
} from '../../util/messageReusePool';

/**
 * API 26+ 会话气泡全局复用池根宿主。
 *
 * 将 `ReusableMessageBubble` 的 `shared` 全局复用池上提到 `MainScreen` 外层：
 *   - ChatPage pop 退场时，气泡只做轻量 `aboutToRecycle` 回收到本池，避免在退场尾帧
 *     同步析构 19 棵消息子树；
 *   - 各会话页仍通过 `chatPage${scope}_` 前缀隔离 reuseId，防止分栏/堆叠下跨页互借；
 *   - ChatPage `aboutToDisappear` 后约 220ms 异步驱逐该 scope，并在 800ms 后归还默认值，
 *     不常驻保留已退出会话的节点。
 *   - API 20~25 设备由 `Index.ets` 的 `globalReusePoolAvailable()` 分支直接渲染 `MainScreen`。
 */
@Component({
  reusePool: 'shared',
  poolAccepts: [ReusableMessageBubble],
  freezeWhenInactive: false
})
export struct MainScreenPoolHost {
  private rootPool: IReusePool | undefined = undefined;

  aboutToAppear(): void {
    if (!globalReusePoolAvailable()) {
      return;
    }
    try {
      const pool: IReusePool | undefined = UIUtils.getCustomComponentContext(this).getReusePool();
      if (pool !== undefined) {
        this.rootPool = pool;
        attachRootMessageReusePool(pool, ReusableMessageBubble);
      }
    } catch (_err) {
      this.rootPool = undefined;
    }
  }

  aboutToDisappear(): void {
    if (this.rootPool !== undefined) {
      detachRootMessageReusePool(this.rootPool);
      this.rootPool = undefined;
    }
  }

  build() {
    MainScreen();
  }
}
