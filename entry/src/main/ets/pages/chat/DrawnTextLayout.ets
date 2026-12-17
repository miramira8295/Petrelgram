import { DrawnMusicMessageSource } from './DrawnMusicMessageSource';
import { fileCardTileSize } from './DrawnFileCardLayout';
import { DrawnChecklistMessageSource } from './DrawnChecklistMessageSource';
import { systemFontWeightScale } from '../../util/systemFontWeight';
import { DrawnStickerSource } from './DrawnStickerSource';
import { DrawnGiveawaySource } from './DrawnGiveawaySource';
import { DrawnGiftSource } from './DrawnGiftSource';
import { DrawnPaidMediaSource } from './DrawnPaidMediaSource';
import { DrawnGameSource } from './DrawnGameSource';
import { DrawnDiceSource } from './DrawnDiceSource';
import { DrawnVideoNoteSource } from './DrawnVideoNoteSource';
import { DrawnPollMessageSource } from './DrawnPollMessageSource';
import { DrawnLocationMessageSource } from './DrawnLocationMessageSource';
import { DrawnContactMessageSource } from './DrawnContactMessageSource';
import { DrawnVoiceMessageSource } from './DrawnVoiceMessageSource';
import { DrawnFileMessageSource } from './DrawnFileMessageSource';
import { DrawnRichSource } from '../../util/drawnRichTextPolicy';
import { DrawnStructuredSource } from './DrawnStructuredSource';
import { DrawnWebPreviewSource } from './DrawnWebPreviewSource';
import { DrawnTranslatedSource } from './DrawnTranslatedSource';
import { DrawnRouteReason, drawnRouteMetrics, drawnSourceRouteReason } from '../../util/drawnRouteMetrics';
import { TranslationStatus } from '../../util/translationChannel';
import { DrawnRowLayoutEngine } from './DrawnLayoutWarmCache';
import { DrawnBubbleOutlineCache, DrawnRoundRectCache } from './DrawnBubbleGeometry';
import { DrawnTextUnits } from '../../util/drawnTextUnits';
import { UIContext } from '@kit.ArkUI';
import { AlbumGroup } from '../../util/collapseAlbums';
import { MessageBubbleRenderData } from './ReusableMessageBubble';
import { DrawnBubblePlan, DrawnBubbleStyle } from './DrawnBubblePlan';
import { DrawnRichTextLayout, DrawnRichTextLayouts } from './DrawnRichTextLayout';
import { DrawnSenderHeaderCache } from './DrawnSenderHeader';
import { DrawnReplyQuoteCache } from './DrawnReplyQuote';
import { DrawnTextLineCache, drawnColor } from './DrawnTextLine';
import { DrawnTextFooterCache, sameDrawnFooterGeometry } from './DrawnTextFooter';
import { DrawnBubbleChrome, DrawnChromeLayouts, placeChromeComments, placeChromeReactions } from './DrawnBubbleChrome';
import { BubbleCornerCache } from '../../util/messageBubblePresentation';
import { cornerPx } from '../../util/bubbleCornerInset';
import { BUBBLE_AVATAR_GUTTER_VP, messageBubbleMaxWidth } from '../../util/mediaBox';
import { drawnTailGutter } from '../../util/drawnPlainTextPolicy';
import { placeDrawnFooter } from '../../util/drawnFooterPlacement';
import { formatClockTime } from '../../util/formatTime';
import { str } from '../../util/strings';
import { getAccentColorStore, getUserStore } from '../../tdkit/Globals';
import { AVATAR_PALETTE, COLOR_BUBBLE_IN, COLOR_BUBBLE_OUT, COLOR_PRIMARY,
  COLOR_TEXT_SECONDARY, accentSoft, bubbleTextFor } from '../../util/theme';

interface DrawnBodyLastLine { right: number; top: number; }

// One bounded source/paragraph cache per row; the footer and chrome have their
// own caches. No text serialization, entity scans or shaping on status updates.
export class DrawnTextLayouts implements DrawnRowLayoutEngine {
  failureReason: DrawnRouteReason = DrawnRouteReason.Drawn;
  structuredFailureReason: string = '';
  private units: DrawnTextUnits = new DrawnTextUnits();
  private outlines: DrawnBubbleOutlineCache = new DrawnBubbleOutlineCache();
  private quoteShapes: DrawnRoundRectCache = new DrawnRoundRectCache();
  private footerShapes: DrawnRoundRectCache = new DrawnRoundRectCache();
  private previews: DrawnWebPreviewSource = new DrawnWebPreviewSource();
  private stickerSource: DrawnStickerSource | null = null;
  private giveawaySource: DrawnGiveawaySource | null = null;
  private giftSource: DrawnGiftSource | null = null;
  private paidMediaSource: DrawnPaidMediaSource | null = null;
  private gameSource: DrawnGameSource | null = null;
  private diceSource: DrawnDiceSource | null = null;
  private videoNoteSource: DrawnVideoNoteSource | null = null;
  private checklistSource: DrawnChecklistMessageSource | null = null;
  private pollSource: DrawnPollMessageSource | null = null;
  private locationSource: DrawnLocationMessageSource | null = null;
  private contactSource: DrawnContactMessageSource | null = null;
  private voiceSource: DrawnVoiceMessageSource | null = null;
  private audioSource: DrawnMusicMessageSource | null = null;
  private fileSource: DrawnFileMessageSource | null = null;
  private structured: DrawnStructuredSource | null = null;
  private sources: DrawnTranslatedSource = new DrawnTranslatedSource();
  private bodies: DrawnRichTextLayouts = new DrawnRichTextLayouts();
  private headers: DrawnSenderHeaderCache = new DrawnSenderHeaderCache();
  private quotes: DrawnReplyQuoteCache = new DrawnReplyQuoteCache();
  private footers: DrawnTextFooterCache = new DrawnTextFooterCache();
  private chrome: DrawnChromeLayouts = new DrawnChromeLayouts();
  private initials: DrawnTextLineCache = new DrawnTextLineCache();
  private corners: BubbleCornerCache = new BubbleCornerCache();
  private lastLines: WeakMap<DrawnRichTextLayout, DrawnBodyLastLine> = new WeakMap<DrawnRichTextLayout, DrawnBodyLastLine>();
  private current: DrawnBubblePlan | null = null;
  private tagText: Resource = $r('app.color.tag_text');
  private tagFill: Resource = $r('app.color.selected_pill');
  private quoteText: Resource = $r('app.color.quote_text');
  private quoteFill: ResourceColor = '';
  private paletteEnvironment: string = '';
  private key: string = '';
  // Memo of the last finished plan. Re-entering the viewport with the same
  // immutable message snapshot / geometry / environment must not re-lay out.
  private cachedUi: UIContext | null = null;
  private cachedGroup: AlbumGroup | null = null;
  private cachedSelection: number[] | null = null;
  private cachedViews: string = '';
  private cachedMathRevision: number | undefined = undefined;
  private cachedTranslation: TranslationStatus | null = null;
  private cachedReplace: boolean = false;
  private cachedSpoilers: boolean | undefined = undefined;
  private cachedExpanded: ReadonlyArray<number> | undefined = undefined;
  private cachedPollExpired: boolean | undefined = undefined;
  private cachedGeometry: string = '';

  prepare(ui: UIContext, group: AlbumGroup, data: MessageBubbleRenderData, style: DrawnBubbleStyle): DrawnBubblePlan | null {
    this.failureReason = DrawnRouteReason.Drawn;
    this.structuredFailureReason = '';
    this.units.prepare(ui, style.textEnvironment);
    const m = group.head, d = this.units.density;
    const geometry = `${d}:${data.contentWidth}:${data.splitLayout === true}:${data.isGroup}:${data.isChannel}:${data.themeBubbleOut}:${data.chatId}:${data.liveSharingId}:` +
      `${style.radius}:${style.fontSize}:${style.environment}:${style.textEnvironment}:${style.role}:${style.senderBadge ?? ''}:` +
      `${systemFontWeightScale()}`;
    if (this.current !== null && this.cachedUi === ui && this.cachedGroup === group &&
      this.cachedSelection === data.selectedMemberIds && this.cachedTranslation === (style.translationStatus ?? null) &&
      this.cachedReplace === (style.replaceTranslation === true) && this.cachedGeometry === geometry &&
      this.cachedViews === style.views && this.cachedMathRevision === style.mathRevision &&
      this.cachedExpanded === style.expandedBlocks && this.cachedPollExpired === style.pollExpired &&
      (this.cachedSpoilers === true) === (style.spoilersRevealed === true)) {
      return this.current;
    }
    const avatarSpace = data.isGroup && !m.isOutgoing ? BUBBLE_AVATAR_GUTTER_VP : 0;
    const maxPx = Math.floor((messageBubbleMaxWidth(data.contentWidth, avatarSpace, m, data.splitLayout === true) - 16) * d);
    if (!(d > 0) || !(maxPx > 0)) { this.failureReason = DrawnRouteReason.InvalidGeometry; return null; }
    let structuredSource: DrawnRichSource | undefined = undefined;
    if (m.contentType === 'richMessage') {
      if (this.structured === null) { this.structured = new DrawnStructuredSource(); }
      const document = this.structured.prepare(m.richBlocks, style.textEnvironment, m.isOutgoing && m.richIsFull !== false && m.sendState !== 'sending' && style.replaceTranslation !== true);
      if (document === null) {
        this.structuredFailureReason = this.structured.reason;
        drawnRouteMetrics.recordStructuredReason(this.structured.reason);
        this.failureReason = DrawnRouteReason.Policy;
        return null;
      }
      if ((document.degradedCount ?? 0) > 0) {
        this.structuredFailureReason = document.degradedReason ?? '';
        drawnRouteMetrics.recordStructuredReason(this.structuredFailureReason);
      }
      structuredSource = document;
    }
    const translatedSource = m.contentType === 'checklist' ? null : this.sources.prepare(m.text, m.textEntities, m, style.translationStatus ?? null, style.replaceTranslation === true, structuredSource);
    if (m.contentType !== 'checklist' && m.text !== '' && translatedSource === null) { this.failureReason = drawnSourceRouteReason(this.sources.reason); return null; }
    let source = this.previews.prepare(translatedSource, m, style.environment);
    if (m.contentType === 'sticker' || m.contentType === 'emoji' || m.contentType === 'customEmoji') {
      if (this.stickerSource === null) { this.stickerSource = new DrawnStickerSource(); }
      source = this.stickerSource.prepare(null, m.photoWidth, m.photoHeight,
        m.contentType !== 'sticker' ? 'emoji' : m.isEmojiSticker ? 'animated-emoji' : 'sticker');
    }
    if (m.contentType === 'giveaway') {
      if (this.giveawaySource === null) { this.giveawaySource = new DrawnGiveawaySource(); }
      source = this.giveawaySource.prepare(ui, source, m, maxPx / d, style.environment, data.chatId);
    }
    if (m.contentType === 'gift') {
      if (this.giftSource === null) { this.giftSource = new DrawnGiftSource(); }
      source = this.giftSource.prepare(ui, source, m, maxPx / d, style.environment, data.chatId);
    }
    if (m.contentType === 'paidMedia') {
      if (this.paidMediaSource === null) { this.paidMediaSource = new DrawnPaidMediaSource(); }
      source = this.paidMediaSource.prepare(ui, source, m, maxPx / d, style.environment, data.chatId);
    }
    if (m.contentType === 'game') {
      if (this.gameSource === null) { this.gameSource = new DrawnGameSource(); }
      source = this.gameSource.prepare(ui, source, m, maxPx / d, style.environment, data.chatId);
    }
    if (m.contentType === 'dice') {
      if (this.diceSource === null) { this.diceSource = new DrawnDiceSource(); }
      source = this.diceSource.prepare(source);
    }
    if (m.contentType === 'videoNote') {
      if (this.videoNoteSource === null) { this.videoNoteSource = new DrawnVideoNoteSource(); }
      source = this.videoNoteSource.prepare(source);
    }
    if (m.contentType === 'checklist') {
      if (this.checklistSource === null) { this.checklistSource = new DrawnChecklistMessageSource(); }
      source = this.checklistSource.prepare(ui, null, m, maxPx / d, style.environment, data.chatId);
    }
    if (m.contentType === 'poll') {
      if (this.pollSource === null) { this.pollSource = new DrawnPollMessageSource(); }
      source = this.pollSource.prepare(ui, source, m, maxPx / d, style.environment,
        style.pollExpired ?? (m.pollCloseDate > 0 && Math.floor(Date.now() / 1000) >= m.pollCloseDate), data.chatId);
    }
    if (m.contentType === 'location' || m.contentType === 'venue') {
      if (this.locationSource === null) { this.locationSource = new DrawnLocationMessageSource(); }
      source = this.locationSource.prepare(ui, source, m, maxPx / d, style.environment, data.liveSharingId !== 0 && data.liveSharingId === m.id);
    }
    if (m.contentType === 'contact') {
      if (this.contactSource === null) { this.contactSource = new DrawnContactMessageSource(); }
      source = this.contactSource.prepare(ui, source, m, maxPx / d, style.environment, data.chatId);
    }
    if (m.contentType === 'voice') {
      if (this.voiceSource === null) { this.voiceSource = new DrawnVoiceMessageSource(); }
      source = this.voiceSource.prepare(source, m.speechState, m.speechText, style.textEnvironment);
    }
    if (m.contentType === 'audio') {
      if (this.audioSource === null) { this.audioSource = new DrawnMusicMessageSource(); }
      source = this.audioSource.prepare(ui, source, m, maxPx / d, style.environment);
    }
    if (m.contentType === 'file') {
      if (this.fileSource === null) { this.fileSource = new DrawnFileMessageSource(); }
      source = this.fileSource.prepareFile(ui, source, m.videoFileName, maxPx / d, style.environment,
        fileCardTileSize(m.videoFileName, m.videoMimeType, m.photoFileId, m.photoMini));
    }
    if (source === null) { this.failureReason = drawnSourceRouteReason(this.sources.reason); return null; }
    const body = this.bodies.prepare(ui, { source, mathRevision: style.mathRevision, maxWidthVp: maxPx / d, minWidthVp: 0,
      spoilersRevealed: style.spoilersRevealed, expandedBlocks: style.expandedBlocks, fontSize: style.fontSize, reserve: '', foreground: bubbleTextFor(m.isOutgoing),
      accent: COLOR_PRIMARY, environment: style.environment });
    let last = this.lastLines.get(body);
    if (last === undefined) {
      const line = body.paragraph.getLineMetrics(body.paragraph.getLineCount() - 1);
      last = { right: line !== undefined ? line.left + line.width : Number.NaN,
        top: line !== undefined ? Math.max(0, line.baseline - line.ascent) : Number.NaN };
      this.lastLines.set(body, last);
    }
    if (this.paletteEnvironment !== style.environment) {
      this.quoteFill = accentSoft(); this.paletteEnvironment = style.environment;
    }
    const shownName = data.isGroup && !m.isOutgoing && group.showSenderName && m.senderName !== '';
    const accentId = m.senderId > 0 ? getUserStore().accentColorId(m.senderId) : -1;
    const senderColor: ResourceColor = (accentId >= 0 ? getAccentColorStore().nameColorHex(accentId, false) : '') ||
      AVATAR_PALETTE[Math.abs(m.senderId) % AVATAR_PALETTE.length];
    const header = shownName ? this.headers.prepare(ui, m.senderName, style.role, maxPx, senderColor,
      this.tagText, this.tagFill, style.textEnvironment, style.environment, style.senderBadge ?? '') : null;
    const quote = m.replyToMessageId !== 0 ? this.quotes.prepare(ui, m.replySenderName, m.replyText, maxPx,
      COLOR_PRIMARY, this.quoteText, this.quoteFill, style.textEnvironment, style.environment, m.replyThumbPath !== '' || m.replyDiceLayers.length > 0) : null;
    // A sticker has one immutable native widget. Anchor its time to that widget,
    // not the wider sender/reply/reaction area; no scan or second measurement.
    const sticker = m.contentType === 'sticker' ? body.widgets[0] : undefined;
    const degradedCount = structuredSource?.degradedCount ?? 0;
    const degradedReason = structuredSource?.degradedReason ?? '';
    const secondary = drawnColor(sticker !== undefined ? Color.White : COLOR_TEXT_SECONDARY);
    const footer = this.footers.prepare(ui, formatClockTime(m.date), m.editDate > 0 ? str('mb_edited') : '',
      style.views, m.isOutgoing, maxPx, secondary, style.environment, degradedCount > 0);
    const chrome = this.chrome.prepare(ui, m, data.isChannel, maxPx / d, style.environment, !data.isGroup && !data.isChannel);
    const key = `${avatarSpace}:${group.showAvatar}:${group.showSenderName}:${m.isOutgoing}:${m.senderId}:` +
      `${m.senderInitials}:${style.radius}:${style.environment}:${data.themeBubbleOut}`;
    const old = this.current;
    if (old !== null && key === this.key && old.caption === body && old.header === header &&
      old.quote === quote && old.degradedCount === degradedCount && old.degradedReason === degradedReason &&
      sameDrawnFooterGeometry(old.footerSlot, footer) && old.chrome?.content === chrome) {
      if (old.footerSlot !== null) { old.footerSlot.line = footer.line; }
      return old;
    }
    const placed = placeDrawnFooter({ maxWidthPx: maxPx, bodyWidthPx: body.widthVp * d,
      bodyHeightPx: body.heightVp * d, lastLineRightPx: chrome.hasReactions ? Number.NaN : last.right, lastLineTopPx: last.top,
      chromeWidthPx: Math.max(header?.widthPx ?? 0, quote?.widthPx ?? 0, chrome.width * d,
        chrome.hasReactions && sticker === undefined ? Math.min(maxPx, chrome.reactionWidth * d + footer.widthPx + 6 * d) : 0), footerWidthPx: footer.widthPx,
      footerHeightPx: footer.heightPx, gapPx: 4 * d, bottomGapPx: 2 * d });
    const p = new DrawnBubblePlan();
    p.chrome = new DrawnBubbleChrome(chrome);
    p.density = d; p.outgoing = m.isOutgoing; p.bubbleX = avatarSpace;
    p.fill = drawnColor(m.isOutgoing ? (data.themeBubbleOut || COLOR_BUBBLE_OUT) : COLOR_BUBBLE_IN);
    p.secondary = secondary; p.accent = drawnColor(COLOR_PRIMARY);
    p.avatarColor = drawnColor(AVATAR_PALETTE[Math.abs(m.senderId) % AVATAR_PALETTE.length]);
    const gutter = drawnTailGutter(group.showAvatar), left = avatarSpace + 8 + (m.isOutgoing ? 0 : gutter);
    const contentWidth = placed.widthPx / d, shellWidth = contentWidth + 16 + gutter;
    p.width = avatarSpace + shellWidth;
    let y = 8;
    if (chrome.forward !== null) {
      p.chrome.forwardRect = { x: left, y, width: contentWidth, height: chrome.forward.heightPx / d };
      y += chrome.forward.heightPx / d + 2;
    }
    p.header = header; p.headerX = left; p.headerY = y;
    y += header !== null ? header.heightPx / d + 2 : 0;
    p.quote = quote;
    if (quote !== null) {
      p.quoteRect = { x: left, y, width: contentWidth, height: quote.heightPx / d };
      p.quoteBackground = this.quoteShapes.prepare(0, 0, placed.widthPx, quote.heightPx, 4 * d);
      p.quoteStripe = { left: 0, top: 0, right: 4 * d, bottom: quote.heightPx };
      p.quoteClip = { left: 10 * d, top: 3 * d, right: placed.widthPx - 6 * d, bottom: 35 * d };
      y += quote.heightPx / d + 4;
    }
    p.caption = body; p.captionX = left; p.captionY = y;
    p.footerSlot = footer; p.views = style.views !== '';
    p.footerWidth = footer.widthPx / d; p.footerTextOffset = footer.textOffsetPx / d;
    p.footerX = left + contentWidth - p.footerWidth;
    p.footerY = y + placed.footerYPx / d;
    let bottom = y + placed.heightPx / d;
    if (sticker !== undefined) {
      p.onMedia = true;
      const stickerRight = left + sticker.x + sticker.width;
      const stickerBottom = y + sticker.y + sticker.height;
      const fits = sticker.width >= p.footerWidth + 12 && sticker.height >= footer.heightPx / d + 8;
      p.footerX = Math.max(left + sticker.x + 4, stickerRight - 8 - p.footerWidth);
      p.footerY = fits ? stickerBottom - 4 - footer.heightPx / d : stickerBottom + 4;
      // Extremely narrow/short stickers retain a readable footer below instead
      // of clipping text or distorting the sticker's aspect ratio.
      bottom = fits ? stickerBottom : p.footerY + footer.heightPx / d + 2;
      p.footerBackdrop = this.footerShapes.prepare((p.footerX - 4) * d, (p.footerY - 2) * d,
        (p.footerX + p.footerWidth + 4) * d, (p.footerY + footer.heightPx / d + 2) * d, 12 * d);
    }
    if (chrome.hasReactions && sticker !== undefined) {
      placeChromeReactions(p.chrome, this.chrome.reactionFlow(contentWidth), left, bottom, contentWidth, 0, 0);
      bottom = p.chrome.reactionsY + (p.chrome.reactions?.height ?? 0);
    } else if (chrome.hasReactions) {
      const reactionFooter = placeChromeReactions(p.chrome, this.chrome.reactionFlow(contentWidth),
        left, y + body.heightVp, contentWidth, p.footerWidth, footer.heightPx / d);
      p.footerY = reactionFooter.footerY; bottom = reactionFooter.bottom;
    }
    p.degradedCount = degradedCount;
    p.degradedReason = degradedReason;
    const warningShift = degradedCount > 0 ? 14 : 0;
    if (degradedCount > 0) {
      p.footerWarningRect = {
        x: p.footerX,
        y: p.footerY + Math.max(0, (footer.heightPx / d - 12) / 2),
        width: 12,
        height: 12
      };
    }
    p.statusSize = footer.iconPx / d;
    p.statusX = p.footerX + p.footerWidth - p.statusSize * 4 / 3;
    p.statusY = p.footerY + (footer.heightPx - footer.iconPx) / (2 * d);
    if (p.views) {
      p.footerEye = { left: (p.footerX + warningShift) * d, top: (p.footerY + 3) * d,
        right: (p.footerX + warningShift + 10) * d, bottom: (p.footerY + 9) * d };
    }
    p.height = placeChromeComments(p.chrome, left, bottom, contentWidth, d) + 8;
    const bubbleHeight = p.height;
    if (avatarSpace > 0 && group.showAvatar && p.height < 38) { this.alignShortRow(p, 38 - p.height); }
    const c = this.corners.prepare(style.radius, m.isOutgoing, group.showSenderName, group.showAvatar);
    p.outline = this.outlines.prepare(shellWidth, bubbleHeight, m.isOutgoing, group.showAvatar,
      cornerPx(c.topLeft), cornerPx(c.topRight), cornerPx(c.bottomRight), cornerPx(c.bottomLeft), d, gutter);
    p.shellWidth = shellWidth; p.shellHeight = bubbleHeight; p.shellCommands = this.outlines.commands; p.shellRadii = c;
    if (avatarSpace > 0 && group.showAvatar) {
      p.avatar = { x: 0, y: p.height - 38, width: 38, height: 38 };
      p.initials = this.initials.prepare(m.senderInitials, 38 * d, this.units.fp2px(38 * .4), drawnColor(Color.White), style.textEnvironment, true);
    }
    this.current = p; this.key = key;
    this.cachedUi = ui; this.cachedGroup = group; this.cachedSelection = data.selectedMemberIds;
    this.cachedViews = style.views; this.cachedMathRevision = style.mathRevision;
    this.cachedTranslation = style.translationStatus ?? null; this.cachedReplace = style.replaceTranslation === true;
    this.cachedSpoilers = style.spoilersRevealed; this.cachedExpanded = style.expandedBlocks;
    this.cachedGeometry = geometry; this.cachedPollExpired = style.pollExpired;
    return p;
  }
  // Keep the native 38vp row and original short bubble height. Shift the fixed
  // row coordinates once; do not widen/reflow text or pad the bubble itself.
  private alignShortRow(p: DrawnBubblePlan, dy: number): void {
    p.height += dy; p.bubbleY = dy;
    p.headerY += dy; p.quoteRect.y += dy; p.captionY += dy;
    p.footerY += dy; p.statusY += dy;
    if (p.footerWarningRect.height > 0) { p.footerWarningRect.y += dy; }
    p.footerEye.top += dy * p.density; p.footerEye.bottom += dy * p.density;
    if (p.chrome !== null) {
      p.chrome.forwardRect.y += dy; p.chrome.commentsRect.y += dy; p.chrome.reactionsY += dy;
    }
  }

}
