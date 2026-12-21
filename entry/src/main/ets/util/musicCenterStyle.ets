import { MusicCoverColors, musicCoverColors, trackKeyOf } from './musicTrackModel';
import { MusicTrack } from './musicTrackModel';

// 音乐中心 V8 共用样式工具：全部映射到仓库既有主题色资源，
// 零 blur / backdropBlur，完整跟随深浅模式与自定义强调色。

// 页面主底色：浅色为纯白（对应 V8 设计稿连续白底），深色为深灰蓝（page_bg）。
export function musicPageBg(dark: boolean): ResourceColor {
  return dark ? $r('app.color.page_bg') : $r('app.color.surface');
}

// 轻量填充底色：空态占位、次级按钮、搜索框、图标底板。
export function musicSoftFill(): ResourceColor {
  return $r('app.color.surface_alt');
}

// 细分隔线：浅/深色下都可见（勿用深色下近乎不可见的 divider）。
export function musicDividerColor(): ResourceColor {
  return $r('app.color.home_row_divider');
}

// 封面：曲目键散列出的一对颜色，斜向渐变。没有曲目时给一块中性灰，不留空洞。
export function musicCoverGradient(track: MusicTrack | null): LinearGradient {
  const colors: MusicCoverColors = track !== null
    ? musicCoverColors(trackKeyOf(track))
    : { from: '#9aa3b2', to: '#4c5566' };
  return { angle: 135, colors: [[colors.from, 0.0], [colors.to, 1.0]] } as LinearGradient;
}

// 合集封面是「最多四格」的马赛克，每格就是一首歌的封面色；格子不够时用浅底填充。
// 传的是曲目键而不是曲目：合集里存的本来就是键（见 musicCollectionModel）。
export function musicKeyGradient(trackKey: string): LinearGradient {
  const colors: MusicCoverColors = musicCoverColors(trackKey);
  return { angle: 135, colors: [[colors.from, 0.0], [colors.to, 1.0]] } as LinearGradient;
}

// 空格子：中性浅底。
export function musicEmptyTileFill(): ResourceColor {
  return $r('app.color.surface_alt');
}
