// 媒体下载的优先级分档（TDLib downloadFile 取值 1..32，越大越先拿带宽）。
//
//   32  L0 正在全屏/行内播放的视频流分片、正在观看的动态/当前大图焦点
//   28  L1 当前打开查看器的原图、用户点击播放的语音/贴纸等即时焦点
//   24  L2 用户主动发起的保存/下载任务、气泡点击重试（下载中心）
//   20  L3a 当前真正停留在屏幕视口内的缩略图/照片预览
//   16  L3b 视口上下 ±3 行缓冲区的缩略图/会话头像，严格让位于真正在屏图
//   12  L4 可见视频气泡的起播预取（头 2MB + 必要尾块 + 扩充 20MB），低于可见图，高于会话内头像
//   10  L4b 会话内部发送者/联系人/评论者小头像（低于缩略图与视频起播预取）
//    8  L5 静默邻图/自动播放预取
//    4  L6 后台缓存（BackgroundCache）
//    2  L7 静默列表头像预取

export const AVATAR_DOWNLOAD_PRIORITY: number = 2;
export const BACKGROUND_CACHE_PRIORITY: number = 4;
export const MEDIA_PREFETCH_PRIORITY: number = 8;
export const CHAT_AVATAR_PRIORITY: number = 10;
export const VIDEO_HEAD_PREFETCH_PRIORITY: number = 12;
export const THUMBNAIL_PRIORITY: number = 16;
export const VISIBLE_THUMBNAIL_PRIORITY: number = 20;
export const MEDIA_USER_PRIORITY: number = 24;
export const MEDIA_FOCUS_PRIORITY: number = 28;
// 最高档。同样用于 VideoStreamSession 与 StoryViewerPage 的实时流媒体请求。
export const MEDIA_VIEWING_PRIORITY: number = 32;

// manage：进 TDLib 下载管理器，用户要「留下」这个文件。
// exempt：豁免可见窗口的自动取消，用户此刻正在「看」这个文件。
// 两者任一为真都说明有人在等，给 24；都为假才是背景预取。
export function mediaDownloadPriority(manage: boolean, exempt: boolean): number {
  return (manage || exempt) ? MEDIA_USER_PRIORITY : MEDIA_PREFETCH_PRIORITY;
}
