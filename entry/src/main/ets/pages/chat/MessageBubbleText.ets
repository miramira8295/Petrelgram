import { DrawnRichTextBlock } from './DrawnRichTextBlock';
import { InlineCustomEmojiPaint } from '../../util/inlineCustomEmojiPaint';
import { InlineEmojiColorFilters } from './InlineEmojiColorFilter';
import { drawing } from '@kit.ArkGraphics2D';
import { InlineCaptionCache, InlineCaptionRun } from '../../util/inlineCaptionData';
import { MessageTextInput, MessageTextMode, MessageTextPresentation, MessageTextLayout } from '../../util/messageTextInput';
import { MessageEntry } from '../../store/MessageEntry';
import { TdObject } from '../../tdkit/TdTypes';
import { ChatEnvMirror, chatEnv } from '../../util/chatEnvMirror';
import { BUBBLE_AVATAR_GUTTER_VP, BUBBLE_ROW_SIDE_VP, messageBubbleMaxWidth } from '../../util/mediaBox';
import { formatClockTime } from '../../util/formatTime';
import { isUnformattedPlainText, parseFormattedText, richSegmentKey, RichSegment, RichRun } from '../../util/richText';
import { animationDurationFor, persistentAnimationDurationFor, scrollActiveNow } from '../../util/scrollEffects';
import { COLOR_PRIMARY, COLOR_ICON_SECONDARY, COLOR_TEXT_SECONDARY, bubbleTextFor } from '../../util/theme';
import { languageDisplayName } from '../../services/TranslationService';
import { str } from '../../util/strings';
import { viewsReserve } from '../../util/viewCountChannel';
import { translationReplacesOriginal } from '../../util/translationMode';
import { timeLayerMinWidth } from '../../util/timeLayerWidth';
import { MessageBubbleActions } from './ReusableMessageBubble';
import { linkTextHidesUrl } from '../../util/messageLinkAction';
import { MessageBubbleContext } from './MessageBubbleShell';
import { DrawnRichLink, DrawnRichSourceCache, drawnRichSegmentSource } from '../../util/drawnRichTextPolicy';
import { textMeasureEnvironment } from '../../util/textMeasureCache';
import { DrawnRichTextLayout, DrawnRichTextLayouts } from './DrawnRichTextLayout';
import { DrawnRichTextView } from './DrawnRichTextView';
import { logW } from '../../util/log';

// 单媒体气泡里说明文字/昵称/时间的左右内边距（vp）。图片贴边，文字往里收。
const CAPTION_SIDE_PADDING: number = 8;
// Never mutate this shared empty array. User interactions replace their local
// arrays; ordinary captions can reset to the same reference without allocating.
const EMPTY_TEXT_INTERACTION_KEYS: ReadonlyArray<string> = [];

interface RichRunsBuilderParams {
  runs: RichRun[];
  maxWidth: number;
  isLastSegment: boolean;
}

interface RichContentBuilderParams {
  text: string;
  entities: TdObject[];
  maxWidth: number;
}


@Styles
function msgLinkRunNormalStyle() { .opacity(1) }

@Styles
function msgLinkRunPressedStyle() { .opacity(0.52) }

// 消息正文和媒体配文共用的富文本渲染能力，包含剧透/可展开引用和翻译。
// 无独立通道订阅；只读取公共壳已播种的时间/翻译状态。
@ComponentV2
export struct MessageBubbleText {
  @Require @Param context: MessageBubbleContext;
  @Require @Param presentation: MessageTextPresentation;
  private get input(): MessageTextInput { return this.presentation.input; }
  private get msg(): MessageEntry { return this.presentation.msg; }
  private get data(): MessageTextLayout { return this.presentation.layout; }
  private get text(): string { return this.input.text; }
  private get entities(): TdObject[] { return this.input.entities; }
  private get maxWidth(): number { return this.input.maxWidth; }
  private get mode(): MessageTextMode { return this.input.mode; }
  private env: ChatEnvMirror = chatEnv;

  @Require @Param actions: MessageBubbleActions;

  @Local revealedSpoilerKeys: ReadonlyArray<string> = EMPTY_TEXT_INTERACTION_KEYS;

  @Local expandedQuoteKeys: ReadonlyArray<string> = EMPTY_TEXT_INTERACTION_KEYS;
  @Local private drawnSpoilersRevealed: boolean = false;
  @Local private drawnExpandedBlocks: ReadonlyArray<number> | undefined = undefined;
  private textRowId: number = 0;
  private previousText: string = '';
  private drawnSource: DrawnRichSourceCache = new DrawnRichSourceCache();
  private drawnLayouts: DrawnRichTextLayouts | null = null;
  private drawnFailureLogged: boolean = false;

  @Computed
  private get drawnTextLayout(): DrawnRichTextLayout | null {
    if (this.env.drawnEnabled === false || this.env.drawnRich === false || (this.mode !== 'body' && this.mode !== 'caption') || this.env.bubbleMaterialOn ||
      this.msg.translatedText !== '' || this.context.translationStatus !== null) { return null; }
    const textEnvironment: string = `${this.env.langEpoch}:${textMeasureEnvironment.epoch}`;
    try {
      const source = this.drawnSource.prepare(this.text, this.entities);
      if (source === null) { return null; }
      // Preserve the existing animated busy-link rendering. Source membership
      // is O(1), and leaving busy state reuses the cached paragraph/geometry.
      if (this.drawnLayouts === null) { this.drawnLayouts = new DrawnRichTextLayouts(); }
      const maxWidthVp: number = this.mode === 'caption' ? this.captionMaxW() : this.maxWidth;
      const minWidthVp: number = maxWidthVp > 0
        ? Math.min(this.measuredTimeLayerWidth(), maxWidthVp) : this.measuredTimeLayerWidth();
      return this.drawnLayouts.prepare(this.getUIContext(), {
        source, spoilersRevealed: this.drawnSpoilersRevealed, expandedBlocks: this.drawnExpandedBlocks, maxWidthVp,
        minWidthVp,
        fontSize: this.env.msgTextSize, reserve: this.timeReserveInText() ? this.timeReserve() : '',
        foreground: bubbleTextFor(this.msg.isOutgoing), accent: this.accent(),
        environment: `${this.env.appearanceEpoch}:${textEnvironment}`
      });
    } catch (_error) {
      if (!this.drawnFailureLogged) {
        this.drawnFailureLogged = true;
        logW(`DrawnRichText: layout unavailable, using native text: ${(_error as Error)?.message ?? String(_error)}`);
      }
      return null;
    }
  }

  private tapDrawnLink(link: DrawnRichLink): void {
    if (this.context.gestureClaimed) { return; }
    this.context.gestureClaimed = true;
    if (link.action === 'spoiler') { this.drawnSpoilersRevealed = true; return; }
    if (link.action === 'copy') { this.actions.onCopyCode(link.label); return; }
    if (link.action === 'quote' && link.blockOffset !== undefined) {
      const next: number[] = [];
      let found: boolean = false;
      for (const offset of this.drawnExpandedBlocks ?? []) {
        if (offset === link.blockOffset) { found = true; } else { next.push(offset); }
      }
      if (!found) { next.push(link.blockOffset); }
      this.drawnExpandedBlocks = next; return;
    }
    this.actions.onLinkTap(link.url, link.hidesUrl);
  }

  aboutToAppear(): void { this.rememberTextSource(); }

  aboutToReuse(): void { this.rememberTextSource(); }

  private rememberTextSource(): void {
    this.textRowId = this.msg.rowId;
    this.previousText = this.text;
  }

  private accent(): ResourceColor {
    return this.env.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  private bubbleMaxW(): number {
    // 只有群聊来信才有头像位；发出的消息和私聊来信按 0 算，能宽出 44vp。
    return messageBubbleMaxWidth(this.data.contentWidth, this.avatarReserve(), this.msg, this.data.splitLayout === true);
  }

  private inlineMaxW(): number {
    return this.bubbleMaxW() - 16;
  }

  private captionMaxW(): number {
    // 两侧内边距要从可用宽度里扣掉，否则文字会溢出气泡。
    return Math.max(0, this.captionMaxWInner() - CAPTION_SIDE_PADDING * 2);
  }

  private captionMinW(): number {
    // ArkUI constraintSize 里 minWidth > maxWidth 时 minWidth 会盖过 maxWidth；
    // 频道评论行把 commentsRowW 撑到 inlineMaxW 时，必须钳在 captionMaxW 内，
    // 否则配文向两侧各溢出 8vp 把左右留白吃光（issue #252）。
    return Math.min(this.measuredTimeLayerWidth(), this.captionMaxW());
  }

  private translationMaxW(): number {
    return this.mode === 'caption' ? this.captionMaxW() : this.inlineMaxW();
  }

  private captionMaxWInner(): number {
    return this.maxWidth > 0 ? Math.min(this.maxWidth, this.inlineMaxW()) : this.inlineMaxW();
  }

  private avatarReserve(): number {
    return this.data.isGroup && !this.msg.isOutgoing ? BUBBLE_AVATAR_GUTTER_VP : 0;
  }

  private effectDuration(duration: number): number {
    return animationDurationFor(
      this.env.chatEffects && this.env.messageEffects && !this.env.powerSaving,
      scrollActiveNow(), duration);
  }

  private persistentEffectDuration(duration: number): number {
    return persistentAnimationDurationFor(
      this.env.chatEffects, this.env.messageEffects, this.env.powerSaving, duration);
  }

  private linkRunBackground(run: RichRun): ResourceColor {
    if (this.env.linkNavBusy === run.url) {
      return $r('app.color.select_highlight');
    }
    // 【代码体底色必须是半透明叠加，不能是不透明底色】
    // 原来用的是 surface_alt——那是**页面级**底色（深色 #2B3A4C），而气泡底是
    // bubble_in #182533 / bubble_out #2B5278，三个色值互不相干。不透明底盖上去
    // 明度差一眼看得出，于是标签"浮"在气泡上，用户原话：像打了个补丁。
    // code_surface 是 6% 黑 / 10% 白的叠加层，落在哪种气泡上都只是薄薄提亮/压暗
    // 一档，跟着气泡走。
    return run.code ? $r('app.color.code_surface') : Color.Transparent;
  }

  private messageTimeText(): string {
    return formatClockTime(this.msg.date);
  }

  private timeReserve(): string {
    const editReserve = this.msg.editDate > 0 ? '         ' : '';
    return `${viewsReserve(this.context.liveViews)}${editReserve}  ${this.messageTimeText()}${this.msg.isOutgoing ? '   ' : ''}`;
  }

  private richRunDecoration(run: RichRun): TextDecorationType {
    if (run.strike) {
      return TextDecorationType.LineThrough;
    }
    return run.underline ? TextDecorationType.Underline : TextDecorationType.None;
  }

  private spoilerKey(run: RichRun): string {
    return `${run.offset}_${run.text.length}`;
  }

  private spoilerRevealed(run: RichRun): boolean {
    return this.revealedSpoilerKeys.indexOf(this.spoilerKey(run)) >= 0;
  }

  private revealSpoiler(run: RichRun): void {
    const key = this.spoilerKey(run);
    if (this.revealedSpoilerKeys.indexOf(key) < 0) {
      this.revealedSpoilerKeys = [...this.revealedSpoilerKeys, key];
    }
  }

  private quoteKey(segment: RichSegment): string {
    return `${segment.offset}_${segment.text.length}`;
  }

  private quoteExpanded(segment: RichSegment): boolean {
    return this.expandedQuoteKeys.indexOf(this.quoteKey(segment)) >= 0;
  }

  private toggleQuote(segment: RichSegment): void {
    const key = this.quoteKey(segment);
    if (this.quoteExpanded(segment)) {
      this.expandedQuoteKeys = this.expandedQuoteKeys.filter((item: string): boolean => item !== key);
    } else {
      this.expandedQuoteKeys = [...this.expandedQuoteKeys, key];
    }
  }

  private emojiPaint: InlineCustomEmojiPaint = new InlineCustomEmojiPaint();
  private emojiFilters: InlineEmojiColorFilters = new InlineEmojiColorFilters();

  private inlineEmojiPaint(): InlineCustomEmojiPaint {
    return this.emojiPaint.prepare(this.msg.inlineCustomEmojiIds,
      this.msg.inlineCustomEmojiPaths, this.msg.inlineCustomEmojiRepaint);
  }

  private inlineCustomEmojiSource(customEmojiId: string): string {
    return this.inlineEmojiPaint().source(customEmojiId);
  }

  private inlineCustomEmojiFilter(run: RichRun): ColorFilter | drawing.ColorFilter {
    return this.emojiFilters.get(this.inlineEmojiPaint().needsRepainting(run.customEmojiId),
      run.link || run.url !== '' ? this.accent() : bubbleTextFor(this.msg.isOutgoing), this.env.appearanceEpoch);
  }

  private codeTextSize(): number {
    return Math.max(12, this.env.msgTextSize - 2);
  }

  private contiguousCodeText(runs: RichRun[], index: number): string {
    const current: RichRun | undefined = runs[index];
    if (current === undefined || !current.code || current.url !== '' ||
      (current.spoiler && !this.spoilerRevealed(current))) {
      return '';
    }
    let left: number = index;
    while (left > 0) {
      const prev: RichRun = runs[left - 1];
      if (!prev.code || prev.url !== '' || (prev.spoiler && !this.spoilerRevealed(prev)) ||
        prev.offset + prev.text.length !== runs[left].offset) { break; }
      left--;
    }
    let right: number = index;
    while (right + 1 < runs.length) {
      const next: RichRun = runs[right + 1];
      if (!next.code || next.url !== '' || (next.spoiler && !this.spoilerRevealed(next)) ||
        runs[right].offset + runs[right].text.length !== next.offset) { break; }
      right++;
    }
    if (left === right) { return current.text; }
    const parts: string[] = [];
    for (let k: number = left; k <= right; k++) { parts.push(runs[k].text); }
    return parts.join('');
  }

  private contiguousCaptionCodeText(index: number): string {
    const items: ReadonlyArray<InlineCaptionRun> = this.inlineCaptionCache.runs();
    const current: RichRun | undefined = items[index]?.run;
    if (current === undefined || !current.code || current.url !== '' ||
      (current.spoiler && !this.spoilerRevealed(current))) {
      return '';
    }
    let left: number = index;
    while (left > 0) {
      const prev: RichRun = items[left - 1].run;
      if (!prev.code || prev.url !== '' || (prev.spoiler && !this.spoilerRevealed(prev)) ||
        prev.offset + prev.text.length !== items[left].run.offset) { break; }
      left--;
    }
    let right: number = index;
    while (right + 1 < items.length) {
      const next: RichRun = items[right + 1].run;
      if (!next.code || next.url !== '' || (next.spoiler && !this.spoilerRevealed(next)) ||
        items[right].run.offset + items[right].run.text.length !== next.offset) { break; }
      right++;
    }
    if (left === right) { return current.text; }
    const parts: string[] = [];
    for (let k: number = left; k <= right; k++) { parts.push(items[k].run.text); }
    return parts.join('');
  }

  @Builder
  richInlineRun(run: RichRun, copyText: string = '') {
    // Spoiler masking has priority over every nested style, including custom
    // emoji. Otherwise an emoji inside a spoiler is visible before reveal.
    if (run.spoiler && !this.spoilerRevealed(run)) {
      Span(run.text)
        .fontWeight(run.bold ? FontWeight.Bold : FontWeight.Normal)
        .fontStyle(run.italic ? FontStyle.Italic : FontStyle.Normal)
        .fontFamily(run.code ? 'monospace' : '')
        .fontColor(Color.Transparent)
        .decoration({ type: this.richRunDecoration(run), color: Color.Transparent })
        .textBackgroundStyle({ color: '#708E8E93', radius: 3 })
        .animation({ duration: this.effectDuration(150), curve: Curve.EaseOut })
        .onClick((): void => {
          if (this.context.gestureClaimed) { return; }
          this.revealSpoiler(run); });
    } else if (run.customEmojiId !== '' && this.inlineCustomEmojiSource(run.customEmojiId) !== '') {
      ImageSpan(this.inlineCustomEmojiSource(run.customEmojiId))
        .colorFilter(this.inlineCustomEmojiFilter(run))
        .width(this.env.msgTextSize + 3)
        .height(this.env.msgTextSize + 3)
        .verticalAlign(ImageSpanAlignment.CENTER)
        .objectFit(ImageFit.Contain);
    } else if (run.url !== '' && this.env.linkNavBusy === run.url) {
      // 这一段被点中、正在向服务器问"这个链接该开哪一页"的时候，文字自己
      // 呼吸起来。链接是 Span，挂不了子组件也没有 opacity，能动的只有它自己
      // 的颜色和底色，所以加载态就画成一颗一明一暗的药丸。
      //
      // this.env.linkNavBusy 只在这条分支里读：不含链接的气泡从头到尾不碰
      // 这个变量，也就不会因为别人点了链接而重建。
      Span(run.text)
        .fontWeight(run.bold ? FontWeight.Bold : FontWeight.Normal)
        .fontStyle(run.italic ? FontStyle.Italic : FontStyle.Normal)
        .fontFamily(run.code ? 'monospace' : '')
        .fontColor(this.accent())
        .decoration({ type: this.richRunDecoration(run), color: this.accent() })
        .textBackgroundStyle({ color: this.linkRunBackground(run), radius: 3 })
        // iterations: -1 + Alternate —— 一次状态变化就能永远来回，不需要
        // 定时器逐帧改状态（那会把整个气泡按帧重建）。省电模式下
        // effectDuration 归零，退化成一个静止的暗色药丸，仍然看得出在忙。
        .animation({
          duration: this.persistentEffectDuration(620),
          curve: Curve.EaseInOut,
          iterations: -1,
          playMode: PlayMode.Alternate
        })
        .stateStyles({ normal: msgLinkRunNormalStyle, pressed: msgLinkRunPressedStyle })
        .animation({ duration: this.persistentEffectDuration(90), curve: Curve.EaseOut })
        .onClick(() => {
          if (this.context.gestureClaimed) { return; }
          this.context.gestureClaimed = true;
          this.actions.onLinkTap(run.url, linkTextHidesUrl(run.text, run.url)); });
    } else if (run.url !== '' && !run.bold && !run.italic && !run.code && !run.underline && !run.strike) {
      // This branch owns its Span; styled/busy/spoiler branches cannot donate
      // their node. Owning Text builders leave these font defaults unchanged.
      Span(run.text)
        .fontColor(this.accent())
        .stateStyles({ normal: msgLinkRunNormalStyle, pressed: msgLinkRunPressedStyle })
        .onClick(() => {
          if (this.context.gestureClaimed) { return; }
          this.context.gestureClaimed = true;
          this.actions.onLinkTap(run.url, linkTextHidesUrl(run.text, run.url)); });
    } else if (run.url !== '' && !run.code && !run.underline && !run.strike) {
      // Idle links without decoration/code use Span's None/transparent defaults.
      // Keep pressed styling and the exact link handler; the busy branch above
      // still owns loading feedback. A separate branch prevents stale styles.
      Span(run.text)
        .fontWeight(run.bold ? FontWeight.Bold : FontWeight.Normal)
        .fontStyle(run.italic ? FontStyle.Italic : FontStyle.Normal)
        .fontFamily('')
        .fontColor(this.accent())
        .stateStyles({ normal: msgLinkRunNormalStyle, pressed: msgLinkRunPressedStyle })
        .onClick(() => {
          if (this.context.gestureClaimed) { return; }
          this.context.gestureClaimed = true;
          this.actions.onLinkTap(run.url, linkTextHidesUrl(run.text, run.url)); });
    } else if (run.url !== '') {
      // **闲着的链接：一个 .animation() 都不写。**
      //
      // 上面那条呼吸药丸只在"正在问服务器"时才有意义，可它原来是和普通链接
      // 共用一支的——于是每条含链接的消息，每次 ExecuteRerender 都要建两个
      // JSAnimation 上下文，各自同步 flush 一轮 FlushLayoutTask。09-03 的
      // Frame 录制里 `duration:620` 出现 20 次、81.6ms、单次最大 25.32ms，
      // 全部落在滚动段——而那段时间用户一个链接都没点。
      //
      // 下面那条注释（普通 run 为什么不挂 .animation()）解释了为什么
      // duration:0 挡不住：唯一的办法就是不写修饰器。这一支就是照做。
      Span(run.text)
        .fontWeight(run.bold ? FontWeight.Bold : FontWeight.Normal)
        .fontStyle(run.italic ? FontStyle.Italic : FontStyle.Normal)
        .fontFamily(run.code ? 'monospace' : '')
        .fontColor(this.accent())
        .decoration({ type: this.richRunDecoration(run), color: this.accent() })
        .textBackgroundStyle({
          color: run.code ? $r('app.color.code_surface') : Color.Transparent,
          radius: run.code ? 3 : 0
        })
        .stateStyles({ normal: msgLinkRunNormalStyle, pressed: msgLinkRunPressedStyle })
        .onClick(() => {
          if (this.context.gestureClaimed) { return; }
          this.context.gestureClaimed = true;
          this.actions.onLinkTap(run.url, linkTextHidesUrl(run.text, run.url)); });
    } else if (!run.bold && !run.italic && !run.code && !run.underline && !run.strike) {
      // A separate branch owns an ordinary Span. None of its three owning Text
      // builders sets weight/style/family; native Normal/Normal/default applies.
      // Styled branches retain explicit resets and can never donate their node.
      Span(run.text)
        .fontColor(run.link ? this.accent() : bubbleTextFor(this.msg.isOutgoing));
    } else if (!run.code && !run.underline && !run.strike) {
      // Plain/bold/italic runs have no background or decoration. Span's native
      // defaults are transparent/0 and None; both owning Text builders leave
      // decoration unset. Keep explicit font/color resets, but skip two native
      // setters and their option objects even on the first construction.
      // This branch creates its own Span, so switching from code/decorated text
      // cannot retain that branch's background or decoration.
      Span(run.text)
        .fontWeight(run.bold ? FontWeight.Bold : FontWeight.Normal)
        .fontStyle(run.italic ? FontStyle.Italic : FontStyle.Normal)
        .fontFamily('')
        .fontColor(run.link ? this.accent() : bubbleTextFor(this.msg.isOutgoing));
    } else if (run.code) {
      Span(run.text)
        .fontWeight(run.bold ? FontWeight.Bold : FontWeight.Normal)
        .fontStyle(run.italic ? FontStyle.Italic : FontStyle.Normal)
        .fontFamily('monospace')
        .fontColor(run.link ? this.accent() : bubbleTextFor(this.msg.isOutgoing))
        .decoration({
          type: this.richRunDecoration(run),
          color: run.link ? this.accent() : bubbleTextFor(this.msg.isOutgoing)
        })
        .textBackgroundStyle({
          color: $r('app.color.code_surface'),
          radius: 3
        })
        .stateStyles({ normal: msgLinkRunNormalStyle, pressed: msgLinkRunPressedStyle })
        .onClick(() => {
          if (this.context.gestureClaimed) { return; }
          this.context.gestureClaimed = true;
          this.actions.onCopyCode(copyText !== '' ? copyText : run.text);
        });
    } else {
      // 这里刻意不挂 .animation()：普通 run 是气泡里数量最多的节点，一条常驻
      // 属性动画会按 run 数线性放大更新开销。2026-08-27 11:57 的真机 trace 里，
      // 34 个 >20ms 的 CustomNodeUpdate 全部落在 MessageBubble 上；每次
      // ExecuteRerender 内串着 12–52 个 JSAnimation，每个都会同步 flush 一遍
      // FlushLayoutTask → Measure[List]/[ListItem]，单个 0.65–1.0ms。也就是
      // 更新开销 ≈ 气泡上 .animation() 修饰器个数 × 约 0.8ms 的同步重排。
      //
      // 别指望用 effectDuration() 在滑动时返回 0 来挡：duration:0 只是让视觉
      // 过渡瞬间完成，ArkUI 照样建 JSAnimation 上下文，同刷新周期的脏布局照样
      // 被同步 flush 进去（同一份 trace 里 duration:0 有 3932 个）。要省掉这笔
      // 开销，只能不写这个修饰器本身。
      Span(run.text)
        .fontWeight(run.bold ? FontWeight.Bold : FontWeight.Normal)
        .fontStyle(run.italic ? FontStyle.Italic : FontStyle.Normal)
        .fontFamily(run.code ? 'monospace' : '')
        .fontColor(run.link ? this.accent() : bubbleTextFor(this.msg.isOutgoing))
        .decoration({
          type: this.richRunDecoration(run),
          color: run.link ? this.accent() : bubbleTextFor(this.msg.isOutgoing)
        })
        .textBackgroundStyle({
          color: run.code ? $r('app.color.code_surface') : Color.Transparent,
          radius: run.code ? 3 : 0
        });
    }
  }

  @Builder
  richRuns(params: RichRunsBuilderParams) {
    Text() {
      ForEach(params.runs, (r: RichRun, i: number) => {
        this.richInlineRun(r, r.code && r.url === '' ? this.contiguousCodeText(params.runs, i) : '');
      }, (r: RichRun, i: number) => `run_${i}_${r.offset}_${r.text}`);
      if (this.timeReserveInText() && params.isLastSegment) {
        // fontSize 14 (not 11): when this reserve wraps onto its own line, the
        // taller line leaves a visible gap between the text and the timestamp.
        Span(this.timeReserve()).fontSize(14).fontColor(Color.Transparent);
      }
    }
    .fontSize(this.env.msgTextSize)
    .lineHeight(this.env.msgTextSize * 1.34)
    .wordBreak(WordBreak.BREAK_WORD)
    .constraintSize({ maxWidth: params.maxWidth });
  }

  private replacementTranslationShown(): boolean {
    const msg: MessageEntry = this.msg;
    return translationReplacesOriginal(
      this.env.translateReplaceOriginal,
      msg.translatedText,
      msg.translationHidden
    );
  }

  private displayedMessageText(original: string): string {
    return this.replacementTranslationShown() ? this.msg.translatedText : original;
  }

  private displayedMessageEntities(original: TdObject[]): TdObject[] {
    // TDLib 的实体偏移属于原文，不能套到另一段译文上——译文用译文自己那份。
    // 这里曾经返回一个**恒为空**的数组，于是译文一上屏就丢掉全部格式：加粗、
    // 代码块，以及撑着"展开引用"的 textEntityTypeExpandableBlockQuote。
    // 用户 2026-09-10 报的「翻译后被强制展开、样式被破坏」就是它。
    // 服务端没给实体时这里仍是空数组，渲染层照旧自动识别链接（richText 的
    // AUTO_LINK_RE 只在 entities 为空时才上场），和从前一致。
    // 数组身份稳定（挂在 MessageEntry 上，每条消息一份），parseFormattedText
    // 的按身份缓存不会串槽。
    return this.replacementTranslationShown() ? this.msg.translatedEntities : original;
  }

  private inlineCaptionCache: InlineCaptionCache = new InlineCaptionCache();

  private inlineCaptionSegment(): RichSegment | null {
    const replace: boolean = this.replacementTranslationShown();
    const input: MessageTextInput = this.input;
    const msg: MessageEntry = this.msg;
    return this.inlineCaptionCache.prepare(replace ? msg.translatedText : input.text,
      replace ? msg.translatedEntities : input.entities);
  }

  private inlineCaptionItems(): InlineCaptionRun[] {
    // Read live inputs here so ArkUI keeps tracking edits/translation/reuse.
    // The key callback below only reads the prepared item, never this component.
    this.inlineCaptionSegment();
    return this.inlineCaptionCache.runs();
  }

  // Zero-argument builder reads the current message on every reuse. Keep the
  // same Column/Text geometry as richContent -> richRuns, without a block loop
  // and its pre/quote/text dispatch for the common single-inline caption.
  @Builder
  inlineCaptionContent() {
    Column() {
      Text() {
        ForEach(this.inlineCaptionItems(), (item: InlineCaptionRun, i: number) => {
          this.richInlineRun(item.run, item.run.code && item.run.url === '' ? this.contiguousCaptionCodeText(i) : '');
        }, (item: InlineCaptionRun) => item.key);
        if (this.timeReserveInText() && this.inlineCaptionSegment()?.isLast === true) {
          Span(this.timeReserve()).fontSize(14).fontColor(Color.Transparent);
        }
      }
      .fontSize(this.env.msgTextSize)
      .lineHeight(this.env.msgTextSize * 1.34)
      .wordBreak(WordBreak.BREAK_WORD)
      .constraintSize({ maxWidth: this.captionMaxW() });
    }
    .constraintSize({ minWidth: this.captionMinW(), maxWidth: this.captionMaxW() })
    .alignItems(HorizontalAlign.Start);
  }

  private plainCaptionShown(): boolean {
    const replace: boolean = this.replacementTranslationShown();
    const input: MessageTextInput = this.input;
    const msg: MessageEntry = this.msg;
    return isUnformattedPlainText(replace ? msg.translatedText : input.text,
      replace ? msg.translatedEntities : input.entities);
  }

  // 普通配文不需要分段/逐 run 的 ForEach。零参读取当前输入，复用、编辑和
  // 翻译替换后都能更新；时间占位仍由与 richRuns 相同的判据决定。
  @Builder
  plainCaption() {
    Text() {
      Span(this.displayedMessageText(this.text));
      if (this.timeReserveInText()) {
        Span(this.timeReserve()).fontSize(14).fontColor(Color.Transparent);
      }
    }
    .fontSize(this.env.msgTextSize)
    .fontWeight(FontWeight.Normal)
    .fontStyle(FontStyle.Normal)
    .fontFamily('')
    .fontColor(bubbleTextFor(this.msg.isOutgoing))
    .lineHeight(this.env.msgTextSize * 1.34)
    .wordBreak(WordBreak.BREAK_WORD)
    .constraintSize({ minWidth: this.captionMinW(), maxWidth: this.captionMaxW() });
  }

  @Builder
  richContent(params: RichContentBuilderParams) {
    Column() {
      ForEach(parseFormattedText(params.text, params.entities), (seg: RichSegment, segIdx: number) => {
        if (seg.kind === 'pre') {
          Column() {
            Row({ space: 8 }) {
              Text(seg.language !== '' ? seg.language : $r('app.string.mb_code'))
                .fontSize(11).fontColor(COLOR_TEXT_SECONDARY).fontWeight(FontWeight.Medium)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1);
              Row() {
                Text($r('app.string.copy'))
                  .fontSize(11).fontColor(this.accent()).fontWeight(FontWeight.Medium);
              }
                .height(26)
                .padding({ left: 8, right: 8 })
                .borderRadius(13)
                .backgroundColor('#10000000')
                .stateStyles({ normal: msgLinkRunNormalStyle, pressed: msgLinkRunPressedStyle })
                .animation({ duration: this.effectDuration(90), curve: Curve.EaseOut })
                .onClick((): void => {
                  if (this.context.gestureClaimed) { return; }
                  this.actions.onCopyCode(seg.text); });
            }
            .width(params.maxWidth - 18)
            .alignItems(VerticalAlign.Center)
            .margin({ bottom: 5 });
            Text() {
              Span(seg.text);
              if (this.timeReserveInText() && seg.isLast) {
                Span(this.timeReserve()).fontColor(Color.Transparent);
              }
            }
            .fontSize(this.codeTextSize())
            .lineHeight(this.codeTextSize() * 1.42)
            .fontColor(bubbleTextFor(this.msg.isOutgoing))
            .fontFamily('monospace')
            .constraintSize({ maxWidth: params.maxWidth - 20 })
            .wordBreak(WordBreak.BREAK_ALL);
          }
          .width(params.maxWidth)
          .backgroundColor($r('app.color.surface_alt')).borderRadius(7)
          .padding({ left: 9, right: 9, top: 7, bottom: 8 })
          .margin({ top: 4, bottom: 2 })
          .clip(true);
        } else if (seg.kind === 'quote') {
          Column() {
            // Span-based rendering keeps links inside the quote tappable.
            Text() {
              ForEach(seg.runs, (r: RichRun, i: number) => {
                this.richInlineRun(r, r.code && r.url === '' ? this.contiguousCodeText(seg.runs, i) : '');
              }, (r: RichRun, i: number) => `qrun_${i}_${r.offset}_${r.text}`);
              if (this.timeReserveInText() && seg.isLast) {
                Span(this.timeReserve()).fontSize(14).fontColor(Color.Transparent);
              }
            }
            .fontSize(this.env.msgTextSize)
            .lineHeight(this.env.msgTextSize * 1.34)
            .maxLines(seg.expandable && !this.quoteExpanded(seg) ? 4 : 10000)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: params.maxWidth - 20 }).wordBreak(WordBreak.BREAK_WORD);
            if (seg.expandable) {
              Text(this.quoteExpanded(seg) ? $r('app.string.mb_collapse_quote') : $r('app.string.mb_expand_quote'))
                .fontSize(11).fontColor(this.accent()).fontWeight(FontWeight.Medium)
                .margin({ top: 4 })
                .stateStyles({ normal: msgLinkRunNormalStyle, pressed: msgLinkRunPressedStyle })
                .animation({ duration: this.effectDuration(100), curve: Curve.EaseOut })
                .onClick((): void => {
                  if (this.context.gestureClaimed) { return; }
                  this.toggleQuote(seg); });
            }
          }
          .backgroundColor('#103391E8').borderRadius(7)
          .border({ width: { left: 3 }, color: this.accent() })
          .padding({ left: 9, right: 8, top: 7, bottom: 7 }).margin({ top: 4, bottom: 2 })
          .animation({ duration: this.effectDuration(180), curve: Curve.EaseOut });
        } else if (this.env.drawnEnabled !== false && this.env.drawnRich !== false && drawnRichSegmentSource(seg) !== null) {
          DrawnRichTextBlock({ segment: seg, msg: this.msg, maxWidthVp: params.maxWidth,
            outgoing: this.msg.isOutgoing,
            reserve: this.timeReserveInText() && seg.isLast ? this.timeReserve() : '',
            onLinkTap: (link: DrawnRichLink): void => { this.tapDrawnLink(link); },
            fallback: (): void => {
              this.richRuns({ runs: seg.runs, maxWidth: params.maxWidth, isLastSegment: seg.isLast });
            }
          });
        } else {
          this.richRuns({
            runs: seg.runs,
            maxWidth: params.maxWidth,
            isLastSegment: seg.isLast
          });
        }
      // 键必须带内容，取值与完整推导见 util/richText.richSegmentKey——只有序号和
      // kind 的话，「格式一致的频道」里每条消息都算出同一串键，正文会停在上一条上。
      }, (seg: RichSegment, i: number) => richSegmentKey(i, seg));
    }
    // minWidth 挂在这里（正文，content() 里最宽的孩子）而不是只挂外层 Column：
    // Column 给子节点做 Stretch 是按最宽的孩子量的，自己的 minWidth 钳位在那之后。
    // 只挂外层时引用块的 alignSelf(Stretch) 拉不到气泡边缘（真机确认）。
    .constraintSize({
      minWidth: params.maxWidth > 0 ? Math.min(this.measuredTimeLayerWidth(), params.maxWidth) : this.measuredTimeLayerWidth(),
      maxWidth: params.maxWidth
    })
    .alignItems(HorizontalAlign.Start);
  }

  @Builder
  translationSeparator() {
    // Divider 即便 alignSelf(Stretch)，在当前 ArkUI 上仍会先按父级 maxWidth
    // 参与固有尺寸测量，把短气泡撑满。空 Row 的固有宽度为 0，父列先由文字
    // 定宽，再在交叉轴上拉伸它，视觉相同但不会反向决定气泡宽度。
    Row()
      .height(0.6)
      .alignSelf(ItemAlign.Stretch)
      .backgroundColor(COLOR_TEXT_SECONDARY)
      .opacity(0.3)
      .margin({ top: 6, bottom: 5 })
      // 和译文同一条曲线一起淡入。分隔线不跟着淡的话会先硬出现、字再淡入，
      // 看着是两步。
      .transition(TransitionEffect.OPACITY.animation({
        duration: this.effectDuration(260), curve: Curve.FastOutSlowIn
      }));
  }

  @Builder
  translationBlock() {
    // 译文还没到：显示瞬时态。分隔线沿用译文那条，让三种状态占同一个位置。
    if (this.msg.translatedText === '' && this.context.translationStatus !== null) {
      this.translationSeparator();
      if (this.context.translationStatus?.phase === 'loading') {
        Row({ space: 5 }) {
          LoadingProgress().width(12).height(12).color(COLOR_ICON_SECONDARY);
          Text($r('app.string.mb_translating')).fontSize(11).fontColor(COLOR_TEXT_SECONDARY);
          if (this.timeReserveOnStatus()) {
            Text(this.timeReserve()).fontSize(11).fontColor(Color.Transparent);
          }
        }.constraintSize({ maxWidth: this.translationMaxW() });
      } else {
        // 原始报错原样展示（按要求）。失败行整体可点，点一下立刻重发，
        // 绕过 TranslationService 的 60 秒失败冷却。
        Row({ space: 4 }) {
          Text(str('mb_translate_failed', this.context.translationStatus?.error ?? ''))
            .fontSize(11).fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1);
          Text($r('app.string.settings_retry'))
            .fontSize(11).fontColor(this.accent()).fontWeight(FontWeight.Medium);
          if (this.timeReserveOnStatus()) {
            Text(this.timeReserve()).fontSize(11).fontColor(Color.Transparent);
          }
        }
        .constraintSize({ maxWidth: this.translationMaxW() })
        .onClick((): void => {
          if (this.context.gestureClaimed) { return; }
          this.actions.onRetryTranslation(this.msg.id); });
      }
    }
    if (this.msg.translatedText !== '') {
      this.translationSeparator();
      if (!this.msg.translationHidden && !this.replacementTranslationShown()) {
        Text(this.msg.translatedText)
          .fontSize(this.env.msgTextSize)
          .lineHeight(this.env.msgTextSize * 1.34)
          .fontStyle(FontStyle.Italic)
          .fontColor(bubbleTextFor(this.msg.isOutgoing))
          .wordBreak(WordBreak.BREAK_WORD)
          .constraintSize({ maxWidth: this.translationMaxW() })
          // 译文到货时淡入 + 轻微上移，不再是硬切（用户 2026-09-09：
          // 「现在是闪过去的」）。
          //
          // ⚠️ **必须是 transition，不能给气泡加 .animation()。** 常驻动画会让
          // ArkUI 在组件更新时建立动画上下文，把同一刷新周期里的列表脏节点一起
          // 拖进动画布局——2026-08-27 的真机 trace 量过，最重的一帧从 210ms
          // 涨到 463ms，而**翻译态**正是那条注释点名的、必须落在动画上下文之外的
          // 数据更新之一（见本文件气泡根节点上那段长注释）。
          // transition 只作用在这个节点的出现/消失上，不建立那种上下文。
          .transition(TransitionEffect.OPACITY
            .combine(TransitionEffect.translate({ y: -6 }))
            .animation({ duration: this.effectDuration(260), curve: Curve.FastOutSlowIn }));
      }
      Row({ space: 4 }) {
        Text(str('mb_translated_into', languageDisplayName(this.msg.translatedLang)))
          .fontSize(11).fontColor(COLOR_TEXT_SECONDARY);
        Text('·').fontSize(11).fontColor(COLOR_TEXT_SECONDARY); // i18n-exempt: 标点
        Text(this.msg.translationHidden
          ? $r('app.string.mb_show_translation') : $r('app.string.mb_hide_translation'))
          .fontSize(11).fontColor(COLOR_TEXT_SECONDARY).fontWeight(FontWeight.Medium);
        if (this.timeReserveOnFooter()) {
          Text(this.timeReserve()).fontSize(11).fontColor(Color.Transparent);
        }
      }
      .margin({ top: 4 })
      .onClick((): void => {
        if (this.context.gestureClaimed) { return; }
        this.actions.onToggleTranslation(this.msg.id, !this.msg.translationHidden);
      });
    }
  }

  private isBareEmoji(): boolean {
    return this.msg.contentType === 'emoji' || this.msg.contentType === 'sticker'
      || this.msg.contentType === 'customEmoji' || this.msg.contentType === 'videoNote'
      || this.msg.contentType === 'dice';
  }

  private hasTranslationStatusRow(): boolean {
    return this.msg.translatedText === '' && this.context.translationStatus !== null;
  }

  private timeReserveInText(): boolean {
    // 最后一行是翻译脚注或翻译状态行时，时间戳的占位改由那一行承担。
    return this.msg.reactions.length === 0 && this.msg.translatedText === '' &&
      !this.hasTranslationStatusRow();
  }

  private timeReserveOnFooter(): boolean {
    return this.msg.reactions.length === 0 && this.msg.translatedText !== '';
  }

  private timeReserveOnStatus(): boolean {
    return this.msg.reactions.length === 0 && this.hasTranslationStatusRow();
  }

  private measuredTimeLayerWidth(): number {
    if (this.isBareEmoji()) {
      return 0;
    }
    // 正文本来就在这个 Stack 里、天然参与它的固有宽度，不需要在这里照顾；
    // 需要照顾的只有排在 Stack 外面、可能比正文更宽的那几个标签。
    // 三个显示判据和 build 里的 if 是同一份（下面三个方法），量到的宽度只在
    // 标签真的显示时才算数。
    return timeLayerMinWidth(this.inlineMaxW(), {
      forwardShown: this.forwardLabelShown(), forwardW: this.context.forwardLabelW,
      senderShown: this.senderLabelShown(), senderW: this.context.senderLabelW,
      commentsShown: this.commentsRowShown(), commentsW: this.context.commentsRowW
    });
  }

  private forwardLabelShown(): boolean {
    return this.msg.forwardFrom !== '';
  }

  private senderLabelShown(): boolean {
    return this.data.isGroup && !this.msg.isOutgoing && this.msg.senderName !== '' && this.presentation.showSenderName;
  }

  private commentsRowShown(): boolean {
    return this.data.isChannel && this.msg.commentCount > 0;
  }

  build() {
    if (this.mode === 'translation') {
      this.translationBlock();
    } else if (this.mode === 'caption') {
      if (this.displayedMessageText(this.text) !== '') {
        Column() {
          if (this.drawnTextLayout !== null) {
            DrawnRichTextView({ plan: this.drawnTextLayout, msg: this.msg,
              onLinkTap: (link: DrawnRichLink): void => { this.tapDrawnLink(link); } });
          } else if (this.plainCaptionShown()) {
            this.plainCaption();
          } else if (this.inlineCaptionSegment() !== null) {
            this.inlineCaptionContent();
          } else {
            this.richContent({ text: this.displayedMessageText(this.text),
              entities: this.displayedMessageEntities(this.entities), maxWidth: this.captionMaxW() });
          }
          this.translationBlock();
        }
        // 单媒体 + 文字：图片贴气泡边，但**文字、昵称、时间要往里收**。
        // 气泡宽度现在由说明文字撑开（见 SingleMediaBubble.captionWidth），
        // 不给内边距文字就贴着气泡边缘了（用户 2026-11-05）。
        .alignItems(HorizontalAlign.Start)
        .padding({ left: CAPTION_SIDE_PADDING, right: CAPTION_SIDE_PADDING })
        .margin({ top: 6 });
      }
    } else if (this.drawnTextLayout !== null) {
      DrawnRichTextView({ plan: this.drawnTextLayout, msg: this.msg,
        onLinkTap: (link: DrawnRichLink): void => { this.tapDrawnLink(link); } });
    } else {
      this.richContent({ text: this.text, entities: this.entities, maxWidth: this.maxWidth });
    }
  }

  @Monitor('presentation')
  resetTextState(): void {
    // 展示快照合并了消息与文本输入；监听根对象，再按消息身份/正文判断。
    // 同一行的发送态/下载态更新不能收起用户已经展开的引用。
    if (this.textRowId !== this.msg.rowId || this.previousText !== this.text) {
      this.drawnExpandedBlocks = undefined; this.drawnSpoilersRevealed = false;
      if (this.revealedSpoilerKeys.length > 0) { this.revealedSpoilerKeys = EMPTY_TEXT_INTERACTION_KEYS; }
      if (this.expandedQuoteKeys.length > 0) { this.expandedQuoteKeys = EMPTY_TEXT_INTERACTION_KEYS; }
      this.rememberTextSource();
    }
  }
}
