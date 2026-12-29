// 附件面板里有哪些格子、每格长什么样。
//
// 抽出来是因为原先 ChatPage.attachMenuItems() 把三件事揉在一起：有哪些项、
// 每项显示什么、点了做什么。改成面板之后前两件要给一个纯展示组件用，第三件
// 留在 ChatPage；会话类型和投票能力也能脱离 UI 单测。

// 面板格子的标识。分发靠它，所以这份表是全集——列表里冒出表外的 key，
// 就是一个点了没反应的格子。
export const ATTACH_KEYS: string[] = [
  'media', 'file', 'audio', 'videoNote', 'location', 'contact',
  'poll', 'dice', 'checklist', 'markdown', 'voiceCall', 'videoCall', 'handwrite'
];

export interface AttachAction {
  key: string;
  // sys.symbol 的名字。**缺名不会报错，会静默画成空白**——music_note 和
  // chart_bar 就是这么空了一版才被截图抓到。新符号必须先在项目里找到已有的
  // 使用点，或者上机看过再用。
  icon: string;
  label: Resource;
  // 图标圆底的颜色。取 AVATAR_PALETTE 同族的实色，和头像占位色是一套观感。
  tint: string;
}

// 顺序是这份列表最要紧的东西——面板是肌肉记忆，用户记的是位置不是文字。
//
// 第一行：把一份现成的东西发出去。
// 第二行：现场构造一条结构化消息。
//
// 投票按会话类型隐藏；清单与 Markdown 长帖在其后，原有前六项保持位置。
const ORDER: AttachAction[] = [
  { key: 'media', icon: 'sys.symbol.picture', label: $r('app.string.cp_photo_or_video'), tint: '#65AADD' },
  { key: 'file', icon: 'sys.symbol.doc', label: $r('app.string.storage_file'), tint: '#7BC862' },
  { key: 'audio', icon: 'sys.symbol.speaker_wave_2', label: $r('app.string.storage_audio'), tint: '#EFA92E' },
  { key: 'videoNote', icon: 'sys.symbol.video', label: $r('app.string.cp_video_message'), tint: '#6EC9CB' },
  { key: 'location', icon: 'sys.symbol.map', label: $r('app.string.loc_location'), tint: '#E17076' },
  { key: 'contact', icon: 'sys.symbol.person', label: $r('app.string.tab_contacts'), tint: '#A695E7' },
  { key: 'poll', icon: 'sys.symbol.data_proportion', label: $r('app.string.poll_word'), tint: '#EE7AAE' },
  { key: 'checklist', icon: 'sys.symbol.checkmark_circle', label: $r('app.string.checklist_title'), tint: '#65AADD' },
  { key: 'markdown', icon: 'sys.symbol.doc', label: $r('app.string.compose_markdown_rich'), tint: '#7BC862' },
  { key: 'dice', icon: 'sys.symbol.gamecontroller', label: $r('app.string.cp_dice'), tint: '#FAA774' },
  { key: 'voiceCall', icon: 'sys.symbol.phone_fill', label: $r('app.string.cp_voice_call'), tint: '#31C48D' },
  { key: 'videoCall', icon: 'sys.symbol.video_fill', label: $r('app.string.cp_video_call'), tint: '#4E8DF5' },
  { key: 'handwrite', icon: 'sys.symbol.pencil_line', label: $r('app.string.cp_handwrite'), tint: '#9B7BF7' }
];

// TDLib 允许群、频道、机器人私聊及收藏夹发投票；普通私聊仍不允许；通话仅限可呼叫的私聊；
// 手写涂鸦仅在支持 Pen Kit（三折叠 Mate XTs/XT 2、平板等）的设备上显示。
function allowed(action: AttachAction, isGroup: boolean, isChannel: boolean, privatePollAllowed: boolean,
  privateCallAllowed: boolean, stylusSupported: boolean): boolean {
  if (action.key === 'checklist') { return !isChannel; }
  if (action.key === 'poll') {
    return isGroup || isChannel || privatePollAllowed;
  }
  if (action.key === 'voiceCall' || action.key === 'videoCall') {
    return !isGroup && !isChannel && privateCallAllowed;
  }
  if (action.key === 'handwrite') {
    return stylusSupported;
  }
  return true;
}

// 这个会话能用的格子，按固定顺序。
export function attachActions(isGroup: boolean, isChannel: boolean, privatePollAllowed: boolean = false,
  privateCallAllowed: boolean = false, stylusSupported: boolean = false): AttachAction[] {
  return ORDER.filter((a: AttachAction): boolean =>
    allowed(a, isGroup, isChannel, privatePollAllowed, privateCallAllowed, stylusSupported));
}
