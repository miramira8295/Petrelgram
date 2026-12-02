import { LengthMetrics } from '@kit.ArkUI';
import { taskpool } from '@kit.ArkTS';
import { TdObject } from '../../tdkit/TdTypes';
import { composeFormattedText, hasComposeMarkdown, remapComposeEntities } from '../../util/composeMarkdown';
import {
  ComposerUndoStack, MD_DIVIDER, MD_HEADING, MD_LIST, MD_ORDERED_LIST, MD_TABLE, MD_TASK,
  activeMarkdownFormatMask, activeRichFormatMask, applyMarkdownLink, autoContinueMarkdownList,
  clearMarkdownSelectionFormat, findMarkdownLinkAt, formatBitOf, insertMarkdownDivider, insertMarkdownTable,
  isValidComposerLink, normalizeComposerLink, remapComposerEdit, toggleComposerFormat,
  toggleMarkdownCodeBlock, toggleMarkdownInlineWrap, toggleMarkdownLinePrefix, toggleMarkdownOrderedList
} from '../../util/composerFormatting';
import { previewMarkdownPostWorker } from '../../util/markdownRichWorker';
import { RichBlock } from '../../util/richBlocks';
import { RichRun, RichSegment, isLinkEntityType, parseFormattedText, richSegmentKey } from '../../util/richText';
import { str } from '../../util/strings';
import {
  COLOR_BUBBLE_OUT, COLOR_BUBBLE_TEXT, COLOR_DIVIDER, COLOR_SURFACE, COLOR_TAB_PILL_BG,
  COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, onPrimaryOf
} from '../../util/theme';
import { containerBlur, overlayGlassFill, overlayMaterial } from '../../util/overlayMaterial';
import { systemMaterialState } from '../../util/systemMaterialSetting';
import { composerStyledText } from './ComposerStyledText';
import { RichMessageView } from './RichMessageView';

@ComponentV2
export struct ComposerRichEditorSheet {
  @Param recipient: string = '';
  @Param editing: boolean = false;
  @Event onClose: () => void = (): void => {};
  @Param initialText: string = '';
  @Param initialEntities: TdObject[] = [];
  @Param initialSource: boolean = false;
  @Param initialPost: boolean = false;
  @Param initialPostDraft: string = '';
  @Param selectionStart: number = -1;
  @Param selectionEnd: number = -1;
  @Param allowPost: boolean = true;
  @Param allowEmpty: boolean = false;
  @Param messageLimit: number = 4096;
  @Param bottomInset: number = 0;
  @Param accentColor: ResourceColor = Color.Blue;
  @Param bubbleColor: string = '';
  @Event onDraft: (text: string, entities: TdObject[], source: boolean, post: boolean) => void =
    (): void => {};
  @Event onModeChange: (source: boolean, post: boolean) => void = (): void => {};
  @Event onParseSource: (text: string, entities: TdObject[]) => Promise<TdObject> =
    (): Promise<TdObject> => Promise.reject(new Error('Missing Markdown parser'));
  @Event onMakeSource: (text: string, entities: TdObject[]) => Promise<TdObject> =
    (): Promise<TdObject> => Promise.reject(new Error('Missing Markdown serializer'));
  @Event onSend: (text: string, entities: TdObject[], post: boolean, parseMarkdown: boolean) => Promise<boolean> =
    (): Promise<boolean> => Promise.resolve(false);

  @Local private text: string = '';
  // Two-way bound local mirror for plainEditor so keystrokes never bounce back into TextArea and jump the caret.
  @Local private plainText: string = '';
  @Local private source: boolean = false;
  @Local private post: boolean = false;
  @Local private preview: boolean = false;
  @Local private busy: boolean = false;
  @Local private composing: boolean = false;
  @Local private linkOpen: boolean = false;
  @Local private linkExisting: boolean = false;
  @Local private linkUrl: string = '';
  @Local private error: string = '';
  @Local private notice: string = '';
  @Local private activeFormats: number = 0;
  @Local private hiddenEntityCount: number = 0;
  @Local private canUndo: boolean = false;
  @Local private canRedo: boolean = false;
  @Local private blocks: RichBlock[] = [];
  @Local private previewSegments: RichSegment[] = [];
  @Local private previewHasSpoilers: boolean = false;
  @Local private revealSpoilers: boolean = false;
  @Local private previewWidth: number = 260;

  private rich: RichEditorStyledStringController = new RichEditorStyledStringController();
  private plain: TextAreaController = new TextAreaController();
  private history: ComposerUndoStack = new ComposerUndoStack();
  private alive: boolean = false;
  private repainting: boolean = false;
  private nativeStylesChanged: boolean = false;
  private styleTimer: number = -1;
  private linkFocusTimer: number = -1;
  private entities: TdObject[] = [];
  private draftIsSource: boolean = false;
  private visual?: TdObject;
  private markdown?: TdObject;
  private postDraft?: string;
  private start: number = 0;
  private end: number = 0;
  private linkStart: number = 0;
  private linkEnd: number = 0;
  private sourceEdit?: TextChangeOptions;
  private mountedEditor: number = 0;
  private screenRevision: number = 0;
  private selectionPending: boolean = true;

  aboutToAppear(): void {
    this.alive = true;
    this.source = this.initialSource;
    this.entities = this.initialEntities;
    this.hiddenEntityCount = this.entities.length;
    this.text = this.initialText;
    this.plainText = this.initialText;
    this.rememberNormal();
    this.postDraft = this.initialPostDraft || undefined;
    const start = this.selectionStart < 0 ? this.text.length : this.selectionStart;
    this.start = Math.min(this.text.length, Math.max(0, start));
    this.end = Math.max(this.start, Math.min(this.text.length, this.selectionEnd));
    this.refreshActiveFormats();
    if (this.initialPost && this.allowPost) {
      this.switchPost(true, false);
    }
  }

  aboutToDisappear(): void {
    this.alive = false;
    if (this.styleTimer >= 0) { clearTimeout(this.styleTimer); this.styleTimer = -1; }
    if (this.linkFocusTimer >= 0) { clearTimeout(this.linkFocusTimer); this.linkFocusTimer = -1; }
    this.mountedEditor++;
  }

  private syncPlainText(value: string): void {
    if (this.plainText !== value) { this.plainText = value; }
  }

  private syncHistoryFlags(): void {
    this.canUndo = this.history.canUndo();
    this.canRedo = this.history.canRedo();
  }

  private recordUndo(coalesceKey: string): void {
    this.history.record({ text: this.text, entities: this.entities, start: this.start, end: this.end },
      coalesceKey, Date.now());
    this.syncHistoryFlags();
  }

  private clearHistory(): void {
    this.history.clear();
    this.syncHistoryFlags();
  }

  private dismissKeyboard(): void {
    if (!this.post && !this.source) {
      try { this.rich.stopEditing(); } catch (_) {}
    } else {
      try { this.plain.stopEditing(); } catch (_) {}
    }
    try { this.getUIContext().getFocusController().clearFocus(); } catch (_) {}
  }

  private undo(): void {
    this.reconcileComposing();
    if (this.busy || this.composing || this.preview) { return; }
    const snapshot = this.history.undo({ text: this.text, entities: this.entities, start: this.start, end: this.end });
    if (snapshot === null) { return; }
    this.syncHistoryFlags();
    this.linkOpen = false;
    this.linkExisting = false;
    this.start = snapshot.start;
    this.end = snapshot.end;
    this.didEdit(snapshot.text, snapshot.entities);
    if (this.post || this.source) {
      this.syncPlainText(snapshot.text);
      this.restoreSelection(false);
    } else {
      this.repaintRich(snapshot.start, snapshot.end);
    }
  }

  private redo(): void {
    this.reconcileComposing();
    if (this.busy || this.composing || this.preview) { return; }
    const snapshot = this.history.redo({ text: this.text, entities: this.entities, start: this.start, end: this.end });
    if (snapshot === null) { return; }
    this.syncHistoryFlags();
    this.linkOpen = false;
    this.linkExisting = false;
    this.start = snapshot.start;
    this.end = snapshot.end;
    this.didEdit(snapshot.text, snapshot.entities);
    if (this.post || this.source) {
      this.syncPlainText(snapshot.text);
      this.restoreSelection(false);
    } else {
      this.repaintRich(snapshot.start, snapshot.end);
    }
  }

  private refreshActiveFormats(): void {
    const a = this.linkOpen ? this.linkStart : this.start;
    const b = this.linkOpen ? this.linkEnd : this.end;
    this.activeFormats = this.post || this.source
      ? activeMarkdownFormatMask(this.text, a, b, this.post)
      : activeRichFormatMask(this.entities, a, b);
  }

  private reconcileComposing(): void {
    if (!this.composing) { return; }
    if (!this.post && !this.source && !this.preview) {
      try {
        const preview = this.rich.getPreviewText();
        if (preview === undefined || preview.value === '') { this.composing = false; }
      } catch (_) { this.composing = false; }
    }
  }

  private endComposingForNavigation(): void {
    this.reconcileComposing();
    if (!this.composing) { return; }
    if (!this.post && !this.source && !this.preview) {
      try { this.rich.stopEditing(); } catch (_) {}
      this.composing = false;
      try {
        const preview = this.rich.getPreviewText();
        const styled = this.rich.getStyledString();
        if ((preview === undefined || preview.value === '') && styled !== undefined) {
          this.acceptText(styled.getString());
        }
      } catch (_) {}
    } else if (!this.preview) {
      try { this.plain.stopEditing(); } catch (_) {}
      this.composing = false;
    } else {
      this.composing = false;
    }
  }

  // Cache both representations until an actual edit. Viewing Markdown and
  // returning must preserve literal delimiters and entities without syntax.
  private rememberNormal(): void {
    this.draftIsSource = this.source;
    const doc = composeFormattedText(this.text, this.entities);
    this.visual = this.source ? undefined : doc;
    this.markdown = this.source ? doc : undefined;
  }

  private async representation(source: boolean): Promise<TdObject> {
    const known = source ? this.markdown : this.visual;
    if (known !== undefined) { return known; }
    const from = (source ? this.visual : this.markdown)!;
    const text = from['text'] as string, entities = from['entities'] as TdObject[];
    const converted = source ? await this.onMakeSource(text, entities) : await this.onParseSource(text, entities);
    if (source) { this.markdown = converted; } else { this.visual = converted; }
    return converted;
  }

  private blocksHaveSpoiler(blocks: RichBlock[]): boolean {
    const stack: RichBlock[] = blocks.slice();
    while (stack.length > 0) {
      const current = stack.pop()!;
      for (const s of current.spans) {
        if (s.spoiler === true) { return true; }
      }
      for (const row of current.rows) {
        for (const cell of row) {
          for (const s of cell.spans) {
            if (s.spoiler === true) { return true; }
          }
        }
      }
      for (const child of current.children) { stack.push(child); }
    }
    return false;
  }

  private segmentsHaveSpoiler(segments: RichSegment[]): boolean {
    for (const seg of segments) {
      for (const run of seg.runs) {
        if (run.spoiler) { return true; }
      }
    }
    return false;
  }

  private async changeMode(source: boolean, preview: boolean): Promise<void> {
    if (this.busy || (this.preview === preview && (preview || this.post || this.source === source))) { return; }
    this.endComposingForNavigation();
    if (preview) { this.dismissKeyboard(); }
    this.busy = true;
    this.error = '';
    this.notice = '';
    try {
      let switchedRepresentation = false;
      if (this.post && preview) {
        this.blocks = await taskpool.execute(previewMarkdownPostWorker, this.text) as RichBlock[];
        this.previewHasSpoilers = this.blocksHaveSpoiler(this.blocks);
      } else if (!this.post) {
        const data = await this.representation(preview ? false : source);
        if (!this.alive) { return; }
        if (preview) {
          this.previewSegments = parseFormattedText(data['text'] as string, data['entities'] as TdObject[]);
          this.previewHasSpoilers = this.segmentsHaveSpoiler(this.previewSegments);
        } else if (this.source !== source) {
          const previous = this.text;
          this.source = source;
          this.entities = data['entities'] as TdObject[];
          this.hiddenEntityCount = this.entities.length;
          this.text = data['text'] as string;
          this.moveSelection(previous);
          switchedRepresentation = true;
        }
      }
      if (!this.alive) { return; }
      if (switchedRepresentation) { this.clearHistory(); }
      this.syncPlainText(this.text);
      this.screenRevision++;
      this.mountedEditor++;
      this.selectionPending = true;
      this.composing = false;
      this.linkOpen = false;
      this.linkExisting = false;
      this.revealSpoilers = false;
      this.preview = preview;
      this.refreshActiveFormats();
      if (!preview) { this.onModeChange(this.source, this.post); }
    } catch (_) {
      if (this.alive) { this.error = str('md_editor_convert_failed'); }
    } finally { if (this.alive) { this.busy = false; } }
  }

  private async switchPost(post: boolean, userTriggered: boolean = true): Promise<void> {
    if (this.busy || post === this.post || (post && !this.allowPost)) { return; }
    this.endComposingForNavigation();
    this.busy = true;
    this.error = '';
    this.notice = '';
    try {
      const previousNormalText = !this.post ? this.text : '';
      const previousPostText = this.post ? this.text : '';
      const data = post ? undefined : await this.representation(this.source);
      // getMarkdownText uses Telegram syntax (for example __italic__).
      // Long posts use CommonMark. Directly authored entity-free source, or
      // entity-free plain text without Telegram Markdown delimiters, can seed
      // a blank post cleanly without dialect mismatch.
      const visualText = this.visual !== undefined && (this.visual['entities'] as TdObject[]).length === 0
        ? this.visual['text'] as string : '';
      const seed = this.draftIsSource && this.markdown !== undefined &&
        (this.markdown['entities'] as TdObject[]).length === 0
        ? this.markdown['text'] as string
        : (!this.draftIsSource && visualText !== '' && !hasComposeMarkdown(visualText) ? visualText : '');
      const text = post ? (this.postDraft ?? seed) : data!['text'] as string;
      if (!this.alive) { return; }
      if (this.post) { this.postDraft = this.text; }
      this.clearHistory();
      this.screenRevision++;
      this.mountedEditor++;
      this.selectionPending = true;
      this.composing = false;
      this.post = post;
      this.preview = false;
      this.linkOpen = false;
      this.linkExisting = false;
      this.text = text;
      this.syncPlainText(text);
      this.entities = post ? [] : data!['entities'] as TdObject[];
      this.hiddenEntityCount = this.entities.length;
      this.start = this.end = text.length;
      if (userTriggered) {
        if (post && text === '' && previousNormalText.trim() !== '') {
          this.notice = str('md_editor_post_draft_separate');
        } else if (!post && previousPostText.trim() !== '') {
          this.notice = str('md_editor_post_draft_saved');
        }
      }
      this.refreshActiveFormats();
      this.onModeChange(this.source, this.post);
    } catch (_) {
      if (this.alive) { this.error = str('md_editor_convert_failed'); }
    } finally { if (this.alive) { this.busy = false; } }
  }

  private didEdit(text: string, entities: TdObject[]): void {
    this.error = '';
    this.notice = '';
    this.text = text;
    this.entities = entities;
    this.hiddenEntityCount = entities.length;
    if (this.post) { this.postDraft = text; } else { this.rememberNormal(); }
    this.refreshActiveFormats();
    this.onDraft(text, entities, this.post || this.source, this.post);
  }

  private acceptText(text: string, before?: TextRange, after?: TextRange): void {
    if (this.text === text) { return; }
    this.recordUndo('typing');
    if (this.post || this.entities.length === 0) { this.didEdit(text, []); return; }
    const a = before?.start ?? -1, b = before?.end ?? -1;
    const c = after?.start ?? -1, d = after?.end ?? -1;
    // Repeated characters make prefix/suffix diff ambiguous. Prefer the
    // actual native transaction range; verify it before trusting an IME range.
    if (a >= 0 && a === c && b >= a && b <= this.text.length && d >= c && d <= text.length &&
      this.text.substring(0, a) === text.substring(0, c) && this.text.substring(b) === text.substring(d)) {
      this.didEdit(text, remapComposerEdit(this.text, this.entities, a, b, text.substring(c, d)));
    } else {
      this.didEdit(text, remapComposeEntities(this.text, text, this.entities));
    }
  }

  private handlePlainChange(value: string, preview?: PreviewText): void {
    this.plainText = value;
    this.composing = (preview?.value.length ?? 0) > 0;
    const edit = this.sourceEdit;
    this.sourceEdit = undefined;
    if (!this.composing && this.post) {
      const insertPos = edit?.rangeBefore !== undefined && edit.rangeBefore.start === edit.rangeBefore.end
        ? edit.rangeBefore.start : -1;
      const continued = autoContinueMarkdownList(this.text, value, this.entities, insertPos);
      if (continued !== null) {
        this.recordUndo('format');
        this.start = continued.start;
        this.end = continued.end;
        this.didEdit(continued.text, continued.entities);
        this.syncPlainText(continued.text);
        this.restoreSelection(false);
        return;
      }
    }
    this.acceptText(value, edit?.rangeBefore, edit?.rangeAfter);
  }

  private moveSelection(previous: string): void {
    if (previous === this.text) { return; }
    // An offset in Markdown includes syntax. Carry over a uniquely located
    // selected label; otherwise collapse the selection instead of formatting
    // unrelated characters when switching representations.
    const selected = previous.substring(this.start, this.end);
    const match = selected ? this.text.indexOf(selected) : -1;
    if (match >= 0 && this.text.indexOf(selected, match + 1) < 0) {
      this.start = match;
      this.end = match + selected.length;
    } else {
      this.start = this.end = Math.min(this.start, this.text.length);
    }
  }

  private restoreSelection(isRich: boolean): void {
    this.selectionPending = true;
    const mount = ++this.mountedEditor;
    const a = this.start, b = this.end;
    setTimeout((): void => {
      if (!this.alive || mount !== this.mountedEditor || this.preview || isRich !== (!this.post && !this.source)) { return; }
      this.selectionPending = false;
      this.getUIContext().getFocusController().requestFocus(isRich ? 'md_editor_rich' : 'md_editor_source');
      if (isRich) {
        if (a === b) { this.rich.setCaretOffset(a); }
        else { this.rich.setSelection(a, b, { menuPolicy: MenuPolicy.HIDE }); }
      } else if (a === b) { this.plain.caretPosition(a); }
      else { this.plain.setTextSelection(a, b, { menuPolicy: MenuPolicy.HIDE }); }
      this.refreshActiveFormats();
    }, 0);
  }

  private focusLinkInput(): void {
    if (this.linkFocusTimer >= 0) { clearTimeout(this.linkFocusTimer); }
    this.linkFocusTimer = setTimeout((): void => {
      this.linkFocusTimer = -1;
      if (!this.alive || !this.linkOpen) { return; }
      try { this.getUIContext().getFocusController().requestFocus('md_editor_link_input'); } catch (_) {}
    }, 0);
  }

  private ownsEditor(revision: number, source: boolean, post: boolean): boolean {
    return this.alive && revision === this.screenRevision && !this.preview && post === this.post &&
      (post || this.source === source);
  }

  private readyRich(revision: number): void {
    if (!this.ownsEditor(revision, false, false)) { return; }
    const a = this.start, b = this.end;
    this.repaintRich(a, b);
    this.rich.onContentChanged({
      onWillChange: (change: StyledStringChangeValue): boolean => {
        if (this.busy || !this.ownsEditor(revision, false, false)) { return false; }
        this.composing = (change.previewText?.length ?? 0) > 0;
        if (!this.composing) {
          const a = change.range.start ?? -1, b = change.range.end ?? a;
          // Native typing may inherit the adjacent font at an entity boundary,
          // or keep link styling after the label has lost its mention ID.
          this.nativeStylesChanged = this.nativeStylesChanged || this.entities.some((e: TdObject): boolean => {
            const start = e['offset'] as number, end = start + (e['length'] as number);
            if ((a <= start && start <= b) || (a <= end && end <= b)) { return true; }
            const kind = (e['type'] as TdObject)['@type'] as string;
            return start < a && end > b && (isLinkEntityType(kind) || kind === 'textEntityTypeCustomEmoji');
          });
          const inserted = change.replacementString;
          if (inserted.length > 1 && inserted.getStyles(0, inserted.length).length > 0) {
            this.nativeStylesChanged = true;
          }
        }
        return true;
      },
      onDidChange: (before: TextRange, after: TextRange): void => {
        if (this.repainting || this.composing || !this.ownsEditor(revision, false, false)) { return; }
        // Do not setStyledString here: native typing, selection and the
        // IME composition session retain their original native spans.
        this.acceptText(this.rich.getStyledString().getString(), before, after);
        this.checkNativeStyles();
      }
    });
  }

  private checkNativeStyles(): void {
    if (!this.nativeStylesChanged || this.styleTimer >= 0) { return; }
    this.styleTimer = setTimeout((): void => {
      this.styleTimer = -1;
      if (!this.alive || !this.nativeStylesChanged || this.busy || this.composing || this.preview || this.post ||
        this.source || this.linkOpen || this.rich.getPreviewText()?.value) { return; }
      this.nativeStylesChanged = false;
      const actual = this.rich.getStyledString();
      // Composition/selection belongs to the native controller. Reapply only
      // if a committed transaction really left a different styled document.
      if (!actual || actual.getString() !== this.text) { return; }
      const expected = composerStyledText(this.text, this.entities, this.accentColor);
      if (actual.equals(expected)) { return; }
      const range = this.rich.getSelection();
      const caret = Math.max(0, this.rich.getCaretOffset());
      const a = range?.start !== undefined && range.start >= 0 ? range.start : caret;
      const b = range?.end !== undefined && range.end >= a ? range.end : a;
      this.repainting = true;
      try {
        this.rich.setStyledString(expected);
        if (a === b) { this.rich.setCaretOffset(a); }
        else { this.rich.setSelection(a, b, { menuPolicy: MenuPolicy.HIDE }); }
      } finally { this.repainting = false; }
    }, 0);
  }

  private repaintRich(a: number, b: number): void {
    this.nativeStylesChanged = false;
    this.repainting = true;
    try {
      this.rich.setStyledString(composerStyledText(this.text, this.entities, this.accentColor));
    } finally { this.repainting = false; }
    this.start = a;
    this.end = b;
    this.refreshActiveFormats();
    this.restoreSelection(true);
  }

  private sourceMarker(kind: string): string {
    switch (kind) {
      case 'textEntityTypeBold': return '**';
      case 'textEntityTypeItalic': return this.post ? '*' : '__';
      case 'textEntityTypeStrikethrough': return '~~';
      case 'textEntityTypeSpoiler': return '||';
      case 'textEntityTypeCode': return '`';
      default: return '';
    }
  }

  private submitLink(): void {
    this.applyFormat('textEntityTypeTextUrl', normalizeComposerLink(this.linkUrl));
  }

  private applyFormat(kind: string, url?: string): void {
    this.reconcileComposing();
    if (this.busy || this.composing) { return; }
    const a = this.linkOpen ? this.linkStart : this.start;
    const b = this.linkOpen ? this.linkEnd : this.end;
    if (a >= b && !(this.post || this.source)) { this.error = str('md_editor_select_text'); return; }
    if (kind === 'textEntityTypeTextUrl' && url === undefined) {
      this.linkStart = a;
      this.linkEnd = b;
      this.linkUrl = '';
      this.linkExisting = false;
      if (this.post || this.source) {
        const found = findMarkdownLinkAt(this.text, a, b);
        if (found !== null) {
          this.linkUrl = found.url;
          this.linkExisting = true;
        }
      } else {
        for (const entity of this.entities) {
          const offset = entity['offset'] as number;
          const type = entity['type'] as TdObject;
          if (type['@type'] === kind && offset <= a && offset + (entity['length'] as number) >= b) {
            this.linkUrl = type['url'] as string;
            this.linkExisting = true;
            break;
          }
        }
      }
      this.error = '';
      this.linkOpen = true;
      this.refreshActiveFormats();
      this.focusLinkInput();
      return;
    }
    if (this.post || this.source) {
      try {
        if (kind === '') {
          const cleared = clearMarkdownSelectionFormat(this.text, this.entities, a, b, this.post);
          if (cleared.text === this.text && cleared.entities === this.entities) {
            if (a >= b) { this.error = str('md_editor_select_text'); }
            return;
          }
          this.recordUndo('format');
          this.start = cleared.start;
          this.end = cleared.end;
          this.didEdit(cleared.text, cleared.entities);
          this.syncPlainText(cleared.text);
          this.linkOpen = false;
          this.linkExisting = false;
          this.restoreSelection(false);
          return;
        }
        if (kind === 'textEntityTypePre') {
          const fenced = toggleMarkdownCodeBlock(this.text, this.entities, a, b);
          this.recordUndo('format');
          this.start = fenced.start;
          this.end = fenced.end;
          this.didEdit(fenced.text, fenced.entities);
          this.syncPlainText(fenced.text);
          this.linkOpen = false;
          this.linkExisting = false;
          this.restoreSelection(false);
          return;
        }
        if (kind === MD_ORDERED_LIST) {
          const ordered = toggleMarkdownOrderedList(this.text, this.entities, a, b);
          this.recordUndo('format');
          this.start = ordered.start;
          this.end = ordered.end;
          this.didEdit(ordered.text, ordered.entities);
          this.syncPlainText(ordered.text);
          this.linkOpen = false;
          this.linkExisting = false;
          this.restoreSelection(false);
          return;
        }
        if (kind === MD_DIVIDER) {
          const divided = insertMarkdownDivider(this.text, this.entities, a, b);
          this.recordUndo('format');
          this.start = divided.start;
          this.end = divided.end;
          this.didEdit(divided.text, divided.entities);
          this.syncPlainText(divided.text);
          this.linkOpen = false;
          this.linkExisting = false;
          this.restoreSelection(false);
          return;
        }
        if (kind === MD_TABLE) {
          const tabled = insertMarkdownTable(this.text, this.entities, a, b, str('md_table_col'));
          this.recordUndo('format');
          this.start = tabled.start;
          this.end = tabled.end;
          this.didEdit(tabled.text, tabled.entities);
          this.syncPlainText(tabled.text);
          this.linkOpen = false;
          this.linkExisting = false;
          this.restoreSelection(false);
          return;
        }
        if (kind === MD_HEADING || kind === MD_LIST || kind === MD_TASK || kind === 'textEntityTypeBlockQuote') {
          const linePrefix = kind === MD_HEADING ? '## ' :
            (kind === MD_LIST ? '- ' : (kind === MD_TASK ? '- [ ] ' : '> '));
          const updated = toggleMarkdownLinePrefix(this.text, this.entities, a, b, linePrefix);
          this.recordUndo('format');
          this.start = updated.start;
          this.end = updated.end;
          this.didEdit(updated.text, updated.entities);
          this.syncPlainText(updated.text);
          this.linkOpen = false;
          this.linkExisting = false;
          this.restoreSelection(false);
          return;
        }
        if (kind === 'textEntityTypeTextUrl') {
          const rawUrl = url ?? '';
          const normalized = rawUrl === '' ? '' : normalizeComposerLink(rawUrl);
          if (normalized !== '' && !isValidComposerLink(normalized)) {
            this.error = str('md_editor_invalid_link');
            return;
          }
          if (normalized === '' && !this.linkExisting) {
            this.error = str('md_editor_invalid_link');
            return;
          }
          const linked = applyMarkdownLink(this.text, this.entities, a, b, normalized);
          this.recordUndo('format');
          this.start = linked.start;
          this.end = linked.end;
          this.didEdit(linked.text, linked.entities);
          this.syncPlainText(linked.text);
          this.linkOpen = false;
          this.linkExisting = false;
          this.restoreSelection(false);
          return;
        }
        const marker = this.sourceMarker(kind);
        if (!marker) { return; }
        const wrapped = toggleMarkdownInlineWrap(this.text, this.entities, a, b, marker);
        if (wrapped.text === this.text && wrapped.entities === this.entities) {
          this.start = wrapped.start;
          this.end = wrapped.end;
          this.linkOpen = false;
          this.linkExisting = false;
          this.refreshActiveFormats();
          this.restoreSelection(false);
          return;
        }
        this.recordUndo('format');
        this.start = wrapped.start;
        this.end = wrapped.end;
        this.didEdit(wrapped.text, wrapped.entities);
        this.syncPlainText(wrapped.text);
        this.linkOpen = false;
        this.linkExisting = false;
        this.restoreSelection(false);
      } catch (_) { this.error = str('md_editor_format_failed'); }
      return;
    }
    try {
      const normalized = kind === 'textEntityTypeTextUrl' ? normalizeComposerLink(url ?? '') : url;
      if (kind === 'textEntityTypeTextUrl' && normalized !== undefined && normalized !== '' && !isValidComposerLink(normalized)) {
        this.error = str('md_editor_invalid_link');
        return;
      }
      const entities = toggleComposerFormat(this.text, this.entities, a, b, kind, normalized);
      this.recordUndo('format');
      this.linkOpen = false;
      this.linkExisting = false;
      this.didEdit(this.text, entities);
      this.repaintRich(a, b);
    } catch (_) { this.error = str('md_editor_format_failed'); }
  }

  private async send(): Promise<void> {
    this.reconcileComposing();
    if (!this.canSend) { return; }
    this.busy = true;
    this.error = '';
    try {
      const parse = !this.post && this.draftIsSource;
      const data = this.post ? composeFormattedText(this.text) : (parse ? this.markdown! : this.visual!);
      if (!await this.onSend(data['text'] as string, data['entities'] as TdObject[], this.post, parse) && this.alive) {
        this.error = str('send_failed_retry_short');
      }
    } catch (_) {
      if (this.alive) { this.error = str('send_failed_retry_short'); }
    } finally { if (this.alive) { this.busy = false; } }
  }

  private previewBubbleFill(): ResourceColor {
    return this.bubbleColor !== '' ? this.bubbleColor : COLOR_BUBBLE_OUT;
  }

  private previewCodeHeader(seg: RichSegment): string {
    const lang = seg.language.trim();
    return lang === '' ? 'code' : `code: ${lang}`;
  }

  private togglePreviewSpoilers(): void {
    this.revealSpoilers = !this.revealSpoilers;
  }

  private statusHintText(): ResourceStr {
    if (this.editing) { return this.titleText(); }
    if (this.preview) { return this.post ? $r('app.string.md_editor_post') : $r('app.string.md_editor_preview'); }
    if (this.post) { return $r('app.string.md_editor_hint_post'); }
    if (this.source) {
      return this.hiddenEntityCount > 0
        ? str('md_editor_hint_telegram_entities', this.hiddenEntityCount)
        : $r('app.string.md_editor_hint_telegram');
    }
    return $r('app.string.md_editor_draft');
  }

  private lengthLabel(): string {
    if (this.post) { return str('md_editor_source_length', this.lengthShown); }
    if (this.source && !this.preview) { return str('md_editor_source_limit', this.lengthShown, this.messageLimit); }
    return `${this.lengthShown} / ${this.messageLimit}`;
  }

  private isLengthOverLimit(): boolean {
    return !this.post && this.lengthShown > this.messageLimit;
  }

  // Telegram limits the number of Unicode code points in the visible text.
  // Offsets passed to TDLib and the native editors still use UTF-16 units.
  @Computed
  get lengthShown(): number {
    const body = this.preview && !this.post && this.visual !== undefined ? this.visual['text'] as string : this.text;
    let count = 0;
    for (const _ of body) { count++; }
    return count;
  }

  @Computed
  get canSend(): boolean {
    const visible = this.preview && !this.post && this.visual !== undefined ? this.visual['text'] as string : this.text;
    return !this.busy && !this.composing && !this.linkOpen &&
      (visible.trim() !== '' || (!this.post && this.allowEmpty)) &&
      (this.post || (this.source && !this.preview) || this.lengthShown <= this.messageLimit);
  }

  private isTabSelected(mode: string): boolean {
    if (mode === 'preview') { return this.preview; }
    if (mode === 'markdown') { return !this.preview && (this.source || this.post); }
    return !this.preview && !this.source && !this.post;
  }

  private onTabClick(mode: string): void {
    if (mode === 'preview') { this.changeMode(this.source, true); return; }
    this.changeMode(mode === 'markdown', false);
  }

  private isFormatActive(kind: string): boolean {
    if (kind === 'textEntityTypeTextUrl' && this.linkOpen) { return true; }
    const bit = formatBitOf(kind);
    return bit !== 0 && (this.activeFormats & bit) !== 0;
  }

  private hasPreviewBody(): boolean {
    if (this.post) { return this.blocks.length > 0; }
    if (this.previewSegments.length > 0) { return true; }
    const body = (this.visual?.['text'] as string | undefined) ?? this.text;
    return body !== '';
  }

  private footerBottomPadding(): number {
    return Math.max(10, this.bottomInset);
  }

  private titleText(): Resource {
    if (this.editing) { return this.allowEmpty ? $r('app.string.mb_edit_caption') : $r('app.string.cp_edit_message'); }
    return this.post ? $r('app.string.md_editor_write_post') : $r('app.string.md_editor_write_message');
  }

  private toolsFill(): ResourceColor {
    return systemMaterialState.isOff ? $r('app.color.surface_alt') : $r('app.color.tab_pill_glass');
  }

  @Builder
  private titleLabel() {
    Row({ space: 5 }) {
      Text(this.titleText()).fontSize(this.allowPost ? 17 : 20).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1);
      if (this.allowPost) {
        SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(12).fontColor([this.accentColor]);
      }
    }
    .constraintSize({ maxWidth: '100%' }).height(32)
    .padding(this.allowPost ? { left: 10, right: 8 } : 0)
    .borderRadius(this.allowPost ? 10 : 0)
    .backgroundColor(this.allowPost ? this.toolsFill() : Color.Transparent)
    .borderWidth(this.allowPost ? 0.5 : 0)
    .borderColor(this.allowPost ? COLOR_DIVIDER : Color.Transparent);
  }

  @Builder
  private headerBar() {
    Row({ space: 10 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(17).fontColor([COLOR_TEXT_PRIMARY]);
      }.width(40).height(40).backgroundColor(this.toolsFill()).focusOnTouch(false)
      .accessibilityText($r('app.string.collapse')).onClick((): void => this.onClose());
      Column() {
        if (this.allowPost) {
          Row() { this.titleLabel(); }
            .enabled(!this.busy)
            .bindMenu([
              { value: str('md_editor_message'), action: (): void => { this.switchPost(false); } },
              { value: str('md_editor_post'), action: (): void => { this.switchPost(true); } }
            ], { placement: Placement.BottomLeft, backgroundBlurStyle: containerBlur('menu'),
              backgroundColor: overlayGlassFill('menu', COLOR_SURFACE), systemMaterial: overlayMaterial('menu') });
        } else { this.titleLabel(); }
        if (this.recipient !== '') {
          Text(str('md_editor_recipient', this.recipient)).fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1);
      Button({ type: ButtonType.Capsule }) {
        Row({ space: 5 }) {
          SymbolGlyph(this.editing ? $r('sys.symbol.checkmark') : $r('sys.symbol.paperplane'))
            .fontSize(16).fontColor([onPrimaryOf(this.accentColor)]);
          Text(this.editing ? $r('app.string.save') : $r('app.string.send'))
            .fontSize(14).fontWeight(FontWeight.Medium).fontColor(onPrimaryOf(this.accentColor));
        }
      }.height(40).padding({ left: 14, right: 14 }).backgroundColor(this.accentColor)
      .focusOnTouch(false).enabled(this.canSend)
      .accessibilityText(this.editing ? $r('app.string.save') : $r('app.string.send'))
      .onClick((): void => { this.send(); });
    }.width('100%').padding({ left: 18, right: 18, top: 4, bottom: 8 });
  }

  @Builder
  private tab(mode: string, label: ResourceStr, icon: Resource) {
    Row({ space: 5 }) {
      SymbolGlyph(icon).fontSize(14)
        .fontColor([this.isTabSelected(mode) ? this.accentColor : COLOR_TEXT_SECONDARY]);
      Text(label).fontSize(14)
        .fontWeight(this.isTabSelected(mode) ? FontWeight.Bold : FontWeight.Medium)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
        .fontColor(this.isTabSelected(mode) ? this.accentColor : COLOR_TEXT_SECONDARY);
    }.height(43).padding({ left: 4, right: 4 }).flexShrink(1)
    .borderWidth({ bottom: 2 }).borderColor(this.isTabSelected(mode) ? this.accentColor : Color.Transparent)
    .accessibilityGroup(true).accessibilitySelected(this.isTabSelected(mode)).enabled(!this.busy)
    .focusOnTouch(false).onClick((): void => { this.onTabClick(mode); });
  }

  @Builder
  private modeTabs() {
    Row({ space: 14 }) {
      if (!this.post) {
        this.tab('visual', $r('app.string.md_editor_visual'), $r('sys.symbol.pencil_line'));
      }
      this.tab('markdown', 'Markdown', $r('sys.symbol.doc_text'));
      Blank();
      this.tab('preview', $r('app.string.md_editor_preview'), $r('sys.symbol.eye'));
    }.width('100%').padding({ left: 16, right: 16 }).borderWidth({ bottom: 0.5 }).borderColor(COLOR_DIVIDER);
  }

  @Builder
  private format(label: Resource, kind: string, glyph: string, icon?: Resource) {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      if (icon !== undefined) {
        SymbolGlyph(icon).fontSize(17)
          .fontColor([this.isFormatActive(kind) ? this.accentColor : COLOR_TEXT_PRIMARY]);
      } else {
        Text(glyph)
          .fontSize(kind === 'textEntityTypeCode' || kind === 'textEntityTypePre' ? 13 :
            (kind === '' ? 15 : (kind === 'textEntityTypeBlockQuote' ? 16 : 17)))
          .fontColor(this.isFormatActive(kind) ? this.accentColor : COLOR_TEXT_PRIMARY)
          .fontFamily(kind === 'textEntityTypeCode' || kind === 'textEntityTypePre' ? 'monospace' :
            (kind === '' ? 'HarmonyOS Sans' : 'serif'))
          .fontWeight(kind === 'textEntityTypeBold' || kind === MD_HEADING ? FontWeight.Bold :
            (kind === 'textEntityTypeCode' || kind === 'textEntityTypePre' || kind === '' || this.isFormatActive(kind)
              ? FontWeight.Medium : FontWeight.Normal))
          .fontStyle(kind === 'textEntityTypeItalic' ? FontStyle.Italic : FontStyle.Normal)
          .decoration({ type: kind === 'textEntityTypeUnderline' ? TextDecorationType.Underline :
            (kind === 'textEntityTypeStrikethrough' ? TextDecorationType.LineThrough : TextDecorationType.None) });
      }
    }.constraintSize({ minWidth: 38 }).layoutWeight(1).height(36).borderRadius(10)
    .backgroundColor(this.isFormatActive(kind) ? COLOR_TAB_PILL_BG : Color.Transparent)
    .focusOnTouch(false).accessibilityText(label)
    .onClick((): void => this.applyFormat(kind));
  }

  @Builder
  private formattingBar() {
    Row({ space: 0 }) {
      Scroll() {
        Row({ space: 2 }) {
          if (this.post) {
            this.format($r('app.string.md_format_heading'), MD_HEADING, 'H');
          }
          this.format($r('app.string.md_format_bold'), 'textEntityTypeBold', 'B');
          this.format($r('app.string.md_format_italic'), 'textEntityTypeItalic', 'I');
          if (!this.source && !this.post) {
            this.format($r('app.string.md_format_underline'), 'textEntityTypeUnderline', 'U');
          }
          this.format($r('app.string.md_format_strike'), 'textEntityTypeStrikethrough', 'S');
          this.format($r('app.string.md_format_spoiler'), 'textEntityTypeSpoiler', '', $r('sys.symbol.eye_slash'));
          this.format($r('app.string.md_format_code'), 'textEntityTypeCode', '</>');
          this.format($r('app.string.md_format_code_block'), 'textEntityTypePre', '{}');
          if (this.post || !this.source) {
            this.format($r('app.string.md_format_quote'), 'textEntityTypeBlockQuote', '“”');
          }
          if (this.post) {
            this.format($r('app.string.md_format_list'), MD_LIST, '', $r('sys.symbol.list_bullet'));
            this.format($r('app.string.md_format_ordered_list'), MD_ORDERED_LIST, '', $r('sys.symbol.list_number'));
            this.format($r('app.string.md_format_task'), MD_TASK, '', $r('sys.symbol.checkmark_circle'));
            this.format($r('app.string.md_format_divider'), MD_DIVIDER, '', $r('sys.symbol.minus'));
            this.format($r('app.string.md_format_table'), MD_TABLE, '', $r('sys.symbol.square_grid_2x2'));
          }
          this.format($r('app.string.md_format_link'), 'textEntityTypeTextUrl', '', $r('sys.symbol.link'));
          this.format($r('app.string.md_format_clear'), '', 'T×');
        }.padding({ left: 3, right: 6, top: 2, bottom: 2 })
        .constraintSize({ minWidth: this.post ? 608 : (this.source ? 328 : 408) });
      }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
      .fadingEdge(true, { fadingEdgeLength: LengthMetrics.vp(20) })
      .layoutWeight(1)
      .enabled(!this.busy);
      Row().width(0.5).height(20).backgroundColor(COLOR_DIVIDER).margin({ left: 2, right: 2 });
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        SymbolGlyph($r('sys.symbol.undo')).fontSize(16).fontColor([COLOR_TEXT_PRIMARY]);
      }.width(34).height(36).borderRadius(10).backgroundColor(Color.Transparent)
      .opacity(this.canUndo ? 1 : 0.32).enabled(this.canUndo && !this.busy)
      .focusOnTouch(false).accessibilityText($r('app.string.undo'))
      .onClick((): void => { this.undo(); });
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        SymbolGlyph($r('sys.symbol.redo')).fontSize(16).fontColor([COLOR_TEXT_PRIMARY]);
      }.width(34).height(36).borderRadius(10).backgroundColor(Color.Transparent)
      .opacity(this.canRedo ? 1 : 0.32).enabled(this.canRedo && !this.busy)
      .focusOnTouch(false).accessibilityText($r('app.string.md_format_redo'))
      .margin({ right: 2 })
      .onClick((): void => { this.redo(); });
    }.width('100%')
    .borderRadius(13).backgroundColor(this.toolsFill()).borderWidth(0.5).borderColor(COLOR_DIVIDER);
  }

  @Builder
  private urlField() {
    Row({ space: 6 }) {
      TextInput({ text: this.linkUrl, placeholder: $r('app.string.md_editor_link_url') })
        .id('md_editor_link_input')
        .type(InputType.URL).enterKeyType(EnterKeyType.Done).layoutWeight(1).height(38)
        .onChange((url: string): void => { this.linkUrl = url; })
        .onSubmit((): void => { this.submitLink(); });
      Button($r('app.string.md_editor_apply')).height(34).backgroundColor(this.accentColor).fontColor(onPrimaryOf(this.accentColor))
        .onClick((): void => { this.submitLink(); });
      if (this.linkExisting) {
        Button($r('app.string.gs_action_remove')).height(34).fontColor($r('app.color.editor_error'))
          .backgroundColor(COLOR_TAB_PILL_BG)
          .onClick((): void => { this.applyFormat('textEntityTypeTextUrl', ''); });
      }
      Button($r('app.string.cancel')).height(34).fontColor(COLOR_TEXT_PRIMARY)
        .backgroundColor(COLOR_TAB_PILL_BG)
        .onClick((): void => {
          this.linkOpen = false;
          this.linkExisting = false;
          this.start = this.linkStart;
          this.end = this.linkEnd;
          this.refreshActiveFormats();
          this.restoreSelection(!this.post && !this.source);
        });
    }.width('100%');
  }

  @Builder
  private plainEditor(post: boolean, revision: number) {
    TextArea({ text: this.plainText!!, controller: this.plain, placeholder: $r('app.string.cp_message_placeholder') })
      .width('100%').layoutWeight(1).fontSize(16).fontColor(COLOR_TEXT_PRIMARY)
      .lineSpacing(LengthMetrics.vp(5))
      .placeholderColor(COLOR_TEXT_SECONDARY)
      .caretColor(this.accentColor).backgroundColor(Color.Transparent).borderRadius(0)
      .padding({ top: 14, left: 20, right: 20, bottom: 12 }).barState(BarState.Auto)
      .enablePreviewText(true).id('md_editor_source')
      .onAppear((): void => {
        if (this.ownsEditor(revision, true, post)) { this.restoreSelection(false); }
      })
      .onTextSelectionChange((start: number, end: number): void => {
        if (!this.selectionPending && this.ownsEditor(revision, true, post)) {
          this.start = start;
          this.end = end;
          if (this.start < this.end && this.error === str('md_editor_select_text')) { this.error = ''; }
          this.refreshActiveFormats();
        }
      })
      .onWillChange((change: EditableTextChangeValue): boolean => {
        if (this.busy || !this.ownsEditor(revision, true, post)) { return false; }
        this.sourceEdit = change.options;
        this.composing = (change.previewText?.value.length ?? 0) > 0;
        return true;
      })
      .onChange((value: string, preview?: PreviewText): void => {
        if (!this.ownsEditor(revision, true, post)) { return; }
        this.handlePlainChange(value, preview);
      })
      .onBlur((): void => { this.composing = false; });
  }

  @Builder
  private visualEditor(revision: number) {
    RichEditor({ controller: this.rich })
      .width('100%').layoutWeight(1).padding({ top: 14, left: 20, right: 20, bottom: 12 })
      .backgroundColor(Color.Transparent).caretColor(this.accentColor).id('md_editor_rich')
      .enablePreviewText(true)
      .placeholder($r('app.string.cp_message_placeholder'), { fontColor: COLOR_TEXT_SECONDARY, font: { size: 16 } })
      .onReady((): void => this.readyRich(revision))
      .onSelectionChange((range: RichEditorRange): void => {
        if (this.selectionPending || this.repainting || this.linkOpen || !this.ownsEditor(revision, false, false)) { return; }
        this.reconcileComposing();
        this.start = range.start ?? 0;
        this.end = range.end ?? this.start;
        if (this.start < this.end && this.error === str('md_editor_select_text')) { this.error = ''; }
        this.refreshActiveFormats();
      })
      .onBlur((): void => { this.composing = false; });
  }

  @Builder
  private previewRuns(runs: RichRun[], size: number) {
    Text() {
      ForEach(runs, (r: RichRun) => {
        Span(r.spoiler && !this.revealSpoilers ? str('mb_spoiler') : r.text)
          .fontSize(r.code ? size - 1 : size)
          .fontWeight(r.bold ? FontWeight.Bold : FontWeight.Normal)
          .fontStyle(r.italic ? FontStyle.Italic : FontStyle.Normal)
          .fontColor(r.spoiler && !this.revealSpoilers ? COLOR_TEXT_SECONDARY
            : (r.link ? this.accentColor : COLOR_BUBBLE_TEXT))
          .fontFamily(r.code ? 'monospace' : undefined)
          .decoration({
            type: r.strike ? TextDecorationType.LineThrough
              : (r.underline || r.link ? TextDecorationType.Underline : TextDecorationType.None),
            color: r.spoiler && !this.revealSpoilers ? COLOR_TEXT_SECONDARY
              : (r.link ? this.accentColor : COLOR_BUBBLE_TEXT)
          })
          .textBackgroundStyle({
            color: r.spoiler && !this.revealSpoilers ? COLOR_TAB_PILL_BG
              : (r.code ? $r('app.color.code_surface') : Color.Transparent),
            radius: 4
          })
          .onClick(r.spoiler ? (): void => { this.togglePreviewSpoilers(); } : undefined);
      }, (r: RichRun, i: number) => `pr_${i}_${r.offset}_${r.text.length}_${r.spoiler ? (this.revealSpoilers ? 2 : 1) : 0}`);
    }
    .width('100%')
    .lineHeight(size * 1.36);
  }

  @Builder
  private previewSegmentView(seg: RichSegment) {
    if (seg.kind === 'quote') {
      Column() {
        this.previewRuns(seg.runs, 14);
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 10, right: 8, top: 6, bottom: 6 })
      .borderRadius(6)
      .backgroundColor('#142478D0')
      .border({ width: { left: 3 }, color: this.accentColor });
    } else if (seg.kind === 'pre') {
      Column({ space: 4 }) {
        Text(this.previewCodeHeader(seg))
          .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        Text(seg.text)
          .fontSize(14).fontFamily('monospace').fontColor(COLOR_BUBBLE_TEXT)
          .lineHeight(20).width('100%');
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 10, right: 10, top: 6, bottom: 8 })
      .borderRadius(8)
      .backgroundColor($r('app.color.code_surface'));
    } else {
      this.previewRuns(seg.runs, 15);
    }
  }

  @Builder
  private messagePreview() {
    Scroll() {
      Column({ space: 10 }) {
        Column({ space: 6 }) {
          if (this.post) {
            if (this.blocks.length > 0) {
              RichMessageView({
                previewBlocks: this.blocks,
                forceRevealSpoilers: this.revealSpoilers,
                maxWidth: this.previewWidth
              });
            } else {
              Text($r('app.string.cp_message_placeholder')).fontSize(15).fontColor(COLOR_TEXT_SECONDARY);
            }
          } else if (this.hasPreviewBody()) {
            ForEach(this.previewSegments, (seg: RichSegment) => {
              this.previewSegmentView(seg);
            }, (seg: RichSegment, i: number) => richSegmentKey(i, seg));
          } else {
            Text($r('app.string.cp_message_placeholder')).fontSize(15).fontColor(COLOR_TEXT_SECONDARY);
          }
        }.width('94%').padding(14).alignItems(HorizontalAlign.Start)
        .borderRadius({ topLeft: 18, topRight: 18, bottomLeft: 18, bottomRight: 4 })
        .backgroundColor(this.previewBubbleFill())
        .onAreaChange((_old: Area, area: Area): void => { this.previewWidth = Math.max(1, Number(area.width) - 28); });
        if (this.previewHasSpoilers) {
          Row({ space: 6 }) {
            SymbolGlyph(this.revealSpoilers ? $r('sys.symbol.eye_slash') : $r('sys.symbol.eye'))
              .fontSize(13).fontColor([COLOR_TEXT_SECONDARY]);
            Text(this.revealSpoilers ? $r('app.string.md_editor_preview_spoiler_hide')
              : $r('app.string.md_editor_preview_spoiler_show'))
              .fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
          }
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .borderRadius(14)
          .backgroundColor(this.toolsFill())
          .borderWidth(0.5).borderColor(COLOR_DIVIDER)
          .onClick((): void => { this.togglePreviewSpoilers(); });
        }
      }.width('100%').alignItems(HorizontalAlign.End);
    }.width('100%').layoutWeight(1).align(Alignment.TopStart)
    .padding({ top: 16, bottom: 14, left: 16, right: 16 }).backgroundColor($r('app.color.chat_bg'));
  }

  build() {
    Column() {
      this.headerBar();
      this.modeTabs();
      if (!this.preview) {
        Column({ space: 6 }) {
          if (this.linkOpen) { this.urlField(); }
          else { this.formattingBar(); }
          if (this.error !== '') {
            Text(this.error).fontColor($r('app.color.editor_error')).fontSize(13).width('100%');
          } else if (this.notice !== '') {
            Row({ space: 8 }) {
              Text(this.notice).fontColor(COLOR_TEXT_SECONDARY).fontSize(12)
                .layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis });
              SymbolGlyph($r('sys.symbol.xmark')).fontSize(12).fontColor([COLOR_TEXT_SECONDARY])
                .onClick((): void => { this.notice = ''; });
            }
            .width('100%').padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .borderRadius(9).backgroundColor(COLOR_TAB_PILL_BG)
            .alignItems(VerticalAlign.Center);
          }
        }.width('100%').padding({ left: 14, right: 14, top: 8, bottom: 8 })
        .borderWidth({ bottom: 0.5 }).borderColor(COLOR_DIVIDER);
      } else if (this.error !== '') {
        Row() {
          Text(this.error).fontColor($r('app.color.editor_error')).fontSize(13).width('100%');
        }.width('100%').padding({ left: 16, right: 16, top: 6, bottom: 6 });
      }
      if (this.preview) {
        this.messagePreview();
      } else if (this.post) {
        this.plainEditor(true, this.screenRevision);
      } else if (this.source) {
        this.plainEditor(false, this.screenRevision);
      } else {
        this.visualEditor(this.screenRevision);
      }
      Row({ space: 5 }) {
        SymbolGlyph(this.editing ? $r('sys.symbol.pencil_line') : $r('sys.symbol.doc_text'))
          .fontSize(13).fontColor([COLOR_TEXT_SECONDARY]);
        Text(this.statusHintText())
          .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1);
        Text(this.lengthLabel()).fontSize(12)
          .fontColor(this.isLengthOverLimit() ? $r('app.color.editor_error') : COLOR_TEXT_SECONDARY);
      }.width('100%').padding({ left: 16, right: 16, top: 7, bottom: this.footerBottomPadding() })
      .borderWidth({ top: 0.5 }).borderColor(COLOR_DIVIDER);
    }.width('100%').height('100%');
  }
}
