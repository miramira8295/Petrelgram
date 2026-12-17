import { describe, expect, it } from '@ohos/hypium';
import {
  canPreemptPip, decideHeadlessLivePipStopAction, normalizePipDimensions, pipCloseActionOf,
  pipPriorityOf, shouldBindLivePageSurface, shouldKeepVideoPlayingInBackground
} from '../main/ets/util/systemPipPolicy';

export default function systemPipPolicyTest() {
  describe('SystemPipPolicy', () => {
    it('通话优先级高于直播，直播高于视频播放', 0, () => {
      expect(pipPriorityOf('call_video')).assertEqual(300);
      expect(pipPriorityOf('call_voice')).assertEqual(300);
      expect(pipPriorityOf('live_video')).assertEqual(200);
      expect(pipPriorityOf('live_audio')).assertEqual(200);
      expect(pipPriorityOf('video')).assertEqual(100);
      expect(canPreemptPip(null, 'video')).assertTrue();
      expect(canPreemptPip('video', 'live_video')).assertTrue();
      expect(canPreemptPip('live_video', 'call_voice')).assertTrue();
      expect(canPreemptPip('call_video', 'live_video')).assertFalse();
      expect(canPreemptPip('live_audio', 'video')).assertFalse();
    });

    it('音频卡片与非正数尺寸使用稳定默认值', 0, () => {
      const audioDims = normalizePipDimensions(0, 0, true);
      expect(audioDims.width).assertEqual(640);
      expect(audioDims.height).assertEqual(360);

      const fallbackDims = normalizePipDimensions(-10, Number.NaN, false);
      expect(fallbackDims.width).assertEqual(1280);
      expect(fallbackDims.height).assertEqual(720);
    });

    it('极端纵横比与过小尺寸按系统画中画区间钳制', 0, () => {
      const ultraTall = normalizePipDimensions(100, 1000, false);
      expect(ultraTall.width >= 120).assertTrue();
      expect(ultraTall.height >= ultraTall.width).assertTrue();
      expect(ultraTall.height / ultraTall.width <= (21 / 9) + 0.02).assertTrue();

      const ultraWide = normalizePipDimensions(3000, 300, false);
      expect(ultraWide.width <= 1920).assertTrue();
      expect(ultraWide.width / ultraWide.height <= (21 / 9) + 0.02).assertTrue();
    });

    it('画中画激活时允许全屏视频切后台继续解码，内嵌气泡始终不保活', 0, () => {
      expect(shouldKeepVideoPlayingInBackground(true, false, true, true)).assertFalse();
      expect(shouldKeepVideoPlayingInBackground(false, false, false, true)).assertTrue();
      expect(shouldKeepVideoPlayingInBackground(false, true, false, true)).assertTrue();
      expect(shouldKeepVideoPlayingInBackground(false, false, false, false)).assertFalse();
      expect(shouldKeepVideoPlayingInBackground(false, false, true, false)).assertTrue();
      expect(shouldKeepVideoPlayingInBackground(false, true, true, false)).assertFalse();
    });

    it('按场景区分关闭画中画的行为：通话只隐藏、直播离开、视频暂停', 0, () => {
      expect(pipCloseActionOf('call_video')).assertEqual('hide_only');
      expect(pipCloseActionOf('call_voice')).assertEqual('hide_only');
      expect(pipCloseActionOf('live_video')).assertEqual('leave');
      expect(pipCloseActionOf('live_audio')).assertEqual('leave');
      expect(pipCloseActionOf('video')).assertEqual('pause');
    });

    it('无界面直播画中画停止时按标志位决定还原、退出或忽略', 0, () => {
      expect(decideHeadlessLivePipStopAction(true, false, false, false, false)).assertEqual('restore');
      expect(decideHeadlessLivePipStopAction(false, false, false, false, false)).assertEqual('leave');
      expect(decideHeadlessLivePipStopAction(true, true, false, false, false)).assertEqual('ignore');
      expect(decideHeadlessLivePipStopAction(false, true, false, false, false)).assertEqual('ignore');
      expect(decideHeadlessLivePipStopAction(true, false, true, false, false)).assertEqual('ignore');
      expect(decideHeadlessLivePipStopAction(false, false, true, false, false)).assertEqual('ignore');
      expect(decideHeadlessLivePipStopAction(true, false, false, true, false)).assertEqual('ignore');
      expect(decideHeadlessLivePipStopAction(false, false, false, true, false)).assertEqual('ignore');
      expect(decideHeadlessLivePipStopAction(true, false, false, false, true)).assertEqual('ignore');
      expect(decideHeadlessLivePipStopAction(false, false, false, false, true)).assertEqual('ignore');
    });

    it('页面视频 Surface 仅在未处于系统画中画时绑定', 0, () => {
      expect(shouldBindLivePageSurface(false)).assertTrue();
      expect(shouldBindLivePageSurface(true)).assertFalse();
    });
  });
}
