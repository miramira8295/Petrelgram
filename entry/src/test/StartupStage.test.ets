import { describe, expect, it } from '@ohos/hypium';
import { AuthStage } from '../main/ets/tdkit/AuthService';
import { backToAccountTopPadding, indexRootTopPadding, isStartupStage } from '../main/ets/util/startupStage';

export default function startupStageTest() {
  describe('startupStage', () => {
    it('Init 就是启动画面那一段', 0, () => {
      expect(isStartupStage(AuthStage.Init, false)).assertTrue();
    });

    it('切账号不算启动画面', 0, () => {
      // 切账号时 stage 也会被打回 Init（bindAuthService 那一行），但那时窗口
      // 已经在前台、系统启动窗早就没了。这时候铺一张全屏启动图是错的。
      expect(isStartupStage(AuthStage.Init, true)).assertFalse();
    });

    it('所有有界面的阶段都不算', 0, () => {
      const staged: AuthStage[] = [
        AuthStage.WaitPhone, AuthStage.WaitQrCode, AuthStage.WaitCode,
        AuthStage.WaitPassword, AuthStage.WaitRegistration,
        AuthStage.Ready, AuthStage.LoggedOut
      ];
      for (let i = 0; i < staged.length; i++) {
        expect(isStartupStage(staged[i], false)).assertFalse();
      }
    });

    it('切账号时这些阶段也一样不算', 0, () => {
      expect(isStartupStage(AuthStage.Ready, true)).assertFalse();
      expect(isStartupStage(AuthStage.WaitPhone, true)).assertFalse();
    });

    it('Init 非切换态：根容器顶边距为 0，返回原账号按钮自行补足 topSafe', 0, () => {
      expect(indexRootTopPadding(AuthStage.Init, false, 39)).assertEqual(0);
      expect(backToAccountTopPadding(AuthStage.Init, false, 39)).assertEqual(45);
      expect(backToAccountTopPadding(AuthStage.Init, false, 39, 8)).assertEqual(47);
    });

    it('登录阶段根容器与返回原账号按钮顶边距不重复叠加', 0, () => {
      const loginStages: AuthStage[] = [
        AuthStage.WaitPhone, AuthStage.WaitQrCode, AuthStage.WaitCode,
        AuthStage.WaitPassword, AuthStage.WaitRegistration, AuthStage.LoggedOut
      ];
      for (let i = 0; i < loginStages.length; i++) {
        const rootTop: number = indexRootTopPadding(loginStages[i], false, 39);
        const btnTop: number = backToAccountTopPadding(loginStages[i], false, 39);
        expect(rootTop).assertEqual(39);
        expect(btnTop).assertEqual(6);
        expect(rootTop + btnTop).assertEqual(45);
      }
    });

    it('Ready 态根容器顶边距为 0，负数 topSafe 安全钳制为 0', 0, () => {
      expect(indexRootTopPadding(AuthStage.Ready, false, 39)).assertEqual(0);
      expect(indexRootTopPadding(AuthStage.WaitPhone, false, -10)).assertEqual(0);
      expect(backToAccountTopPadding(AuthStage.Init, false, -10)).assertEqual(6);
    });
  });
}
