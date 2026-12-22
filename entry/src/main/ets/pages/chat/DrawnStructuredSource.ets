import { RichMessageTaskIndex, richMessageTaskIndex } from '../../util/richMessageTaskEdit';
import { fullDate } from '../../util/intlFormat';
import { indexDocumentAnchors } from '../../util/drawnDocumentAnchors';
import { DrawnDocumentWidget, drawnDocumentWidget } from '../../util/drawnDocumentWidget';
import { DrawnDocumentMedia, drawnDocumentMedia } from '../../util/drawnDocumentMedia';
import { drawnPageButtonAction, drawnPageButtonStyle } from '../../util/drawnPageButton';
import { TdObject } from '../../tdkit/TdTypes';
import { str } from '../../util/strings';
import { RichRun } from '../../util/richText';
import { richSpansOf, RichSpan } from '../../util/richBlocks';
import { DrawnRichBlock, DrawnRichSource, DrawnRichLink, DrawnRichTableCell, DrawnRichButton, buildDrawnRichSource } from '../../util/drawnRichTextPolicy';

interface DrawnStructuredInline {
  node: TdObject | undefined;
  bold: boolean;
  prefix: string;
  codeBlock?: boolean;
  signature: string;
  source: DrawnRichSource;
  degradedReason?: string;
}

interface DrawnStructuredFrame {
  nodes: TdObject[];
  index: number;
  blocks: DrawnRichBlock[];
  owner?: TdObject;
  accept: (source: DrawnRichSource) => boolean;
}

// Android's RichMessageLayout keeps block boundaries; it does not feed the
// conversation-preview flattened text back into the message renderer.
// One source snapshot per physical owner. Geometry/theme/footer updates are O(1).
// Each sibling block/inline source is prepared once, O(nodes + UTF-16 text + runs).
// Paragraph flow and the existing linear gallery/button packers handle large
// documents without a document-wide block/text/count rejection. Explicit
// continuation frames keep nesting independent of the JavaScript call stack.
export class DrawnStructuredSource {
  private input: TdObject[] | undefined;
  private environment: string = '';
  private allowTaskActions: boolean = false;
  private taskIndex: RichMessageTaskIndex | null = null;
  private inlineIndex: number = 0;
  private inlineCache: DrawnStructuredInline[] = [];
  private cached: DrawnRichSource | null = null;
  private serial: number = 0;
  private links: DrawnRichLink[] = [];
  private targets: Set<string> = new Set<string>();
  reason: string = '';
  private degradedCount: number = 0;
  private degradedReason: string = '';
  private media: DrawnDocumentMedia[] = [];
  private audioItems: DrawnDocumentWidget[] = [];
  private footnotes: Map<string, DrawnRichSource> = new Map<string, DrawnRichSource>();

  private noteDegraded(reason: string): void {
    if (reason === '') { return; }
    this.degradedCount++;
    if (this.degradedReason === '') { this.degradedReason = reason; }
    if (this.reason === '') { this.reason = reason; }
  }

  private hasVisibleContent(root: DrawnRichSource): boolean {
    const queue: DrawnRichSource[] = [root];
    while (queue.length > 0) {
      const src = queue.pop()!;
      if (src.content !== '' || src.table !== undefined) { return true; }
      for (const block of src.blocks ?? []) {
        if (block.media !== undefined || (block.gallery !== undefined && block.gallery.length > 0) ||
          block.widget !== undefined || block.article !== undefined ||
          (block.buttons !== undefined && block.buttons.length > 0) || block.kind === 'divider' ||
          (block.title !== undefined && block.title.content !== '')) {
          return true;
        }
        queue.push(block.source);
      }
    }
    return false;
  }

  prepare(nodes: TdObject[] | undefined, environment: string = '', allowTaskActions: boolean = false): DrawnRichSource | null {
    if (nodes === this.input && environment === this.environment && this.allowTaskActions === allowTaskActions) { return this.cached; }
    this.allowTaskActions = allowTaskActions;
    this.taskIndex = allowTaskActions && nodes !== undefined ? richMessageTaskIndex(nodes) : null;
    this.environment = environment; this.input = nodes; this.cached = null; this.serial = 0;
    this.inlineIndex = 0;
    this.links = []; this.targets = new Set<string>(); this.reason = '';
    this.degradedCount = 0; this.degradedReason = '';
    this.media = []; this.audioItems = []; this.footnotes = new Map<string, DrawnRichSource>();
    if (nodes === undefined || nodes.length === 0) { this.reason = 'empty'; return null; }
    const result = this.document(nodes);
    this.inlineCache.length = this.inlineIndex;
    if (result !== null) {
      if (this.degradedCount > 0) {
        result.degradedCount = this.degradedCount;
        result.degradedReason = this.degradedReason;
        if (!this.hasVisibleContent(result)) {
          const placeholder: TdObject = { '@type': 'richTextPlain' };
          placeholder['text'] = str('mb_unsupported');
          const fallbackSource = this.inline(placeholder);
          if (fallbackSource !== null) {
            result.blocks = result.blocks ?? [];
            result.blocks.push({ source: fallbackSource, kind: 'text', fontSize: 13, offset: this.serial++, expandable: false, language: '' });
          }
        }
      }
      result.links = this.links; result.targets = this.targets; result.mediaItems = this.media; result.audioItems = this.audioItems; result.footnotes = this.footnotes; result.anchorPaths = indexDocumentAnchors(result);
    }
    this.cached = result;
    return result;
  }

  private document(nodes: TdObject[]): DrawnRichSource | null {
    let result: DrawnRichSource | null = null;
    const pending: DrawnStructuredFrame[] = [{ nodes, index: 0, blocks: [],
      accept: (source: DrawnRichSource): boolean => { result = source; return true; } }];
    const active = new Set<TdObject>();
    while (pending.length > 0) {
      const frame = pending[pending.length - 1];
      if (frame.index < frame.nodes.length) {
        if (!this.appendNode(frame.nodes[frame.index++], frame.blocks, pending, active)) { return null; }
        continue;
      }
      pending.pop();
      if (frame.owner !== undefined) { active.delete(frame.owner); }
      let nestingDepth: number = 1;
      for (const block of frame.blocks) { nestingDepth = Math.max(nestingDepth, 1 + (block.source.nestingDepth ?? 0)); }
      const source: DrawnRichSource = { content: '', runs: [], links: [], targets: new Set<string>(), blocks: frame.blocks, nestingDepth,
        hasEmbed: frame.blocks.some((item: DrawnRichBlock): boolean => item.widget?.kind === 'html-embed' || item.source.hasEmbed === true),
        hasMath: frame.blocks.some((item: DrawnRichBlock): boolean => item.source.hasMath === true || item.title?.hasMath === true || item.buttons?.some((button: DrawnRichButton): boolean => button.source.hasMath === true) === true) };
      if (!frame.accept(source)) { return null; }
    }
    return result;
  }

  private descend(nodes: TdObject[], owner: TdObject, pending: DrawnStructuredFrame[], active: Set<TdObject>,
    accept: (source: DrawnRichSource) => boolean): boolean {
    if (active.has(owner)) { this.reason = 'structured-cycle'; return false; }
    active.add(owner); pending.push({ nodes, index: 0, blocks: [], owner, accept }); return true;
  }

  private appendList(items: TdObject[], index: number, blocks: DrawnRichBlock[], pending: DrawnStructuredFrame[], active: Set<TdObject>): boolean {
    if (index === items.length) { return true; }
    // accept() runs from document() after popping one frame. Scheduling the
    // next item here does not recurse through the document or earlier items.
    const item = items[index];
    return this.descend((item['blocks'] ?? item['page_blocks'] ?? []) as TdObject[], item, pending, active,
      (child: DrawnRichSource): boolean => {
        const marker = item['has_checkbox'] === true ? (item['is_checked'] === true ? '☑' : '☐') : (item['label'] as string | undefined) || '•';
        const task = this.taskIndex !== null && this.taskIndex.inputBlocks !== null ? this.taskIndex.byItem.get(item) : undefined;
        blocks.push({ source: child, kind: 'list-item', marker, task, offset: this.serial++, expandable: false, language: '' });
        return this.appendList(items, index + 1, blocks, pending, active);
      });
  }

  private caption(node: TdObject, blocks: DrawnRichBlock[]): boolean {
    const caption = node['caption'] as TdObject | undefined;
    if (caption === undefined || caption === null) { return true; }
    const text = this.inline((caption['text'] ?? caption) as TdObject), credit = this.inline(caption['credit'] as TdObject | undefined);
    if (text === null || credit === null) { return false; }
    if (text.content !== '') { blocks.push({ source: text, kind: 'text', offset: this.serial++, expandable: false, language: '' }); }
    if (credit.content !== '') { blocks.push({ source: credit, kind: 'text', fontSize: 12, offset: this.serial++, expandable: false, language: '' }); }
    return true;
  }

  private pushGallery(blocks: DrawnRichBlock[], gallery: DrawnDocumentMedia[], kind: string, offset: number): void {
    blocks.push({ source: { content: '', runs: [], links: [], targets: new Set<string>() },
      gallery, kind, offset, expandable: false, language: '' });
  }

  private appendGalleryChildren(
    children: TdObject[], index: number, galleryKind: string,
    gallery: DrawnDocumentMedia[], firstBlock: boolean, baseOffset: number,
    owner: TdObject, blocks: DrawnRichBlock[],
    pending: DrawnStructuredFrame[], active: Set<TdObject>
  ): boolean {
    let i: number = index;
    let currentGallery: DrawnDocumentMedia[] = gallery;
    let isFirst: boolean = firstBlock;
    while (i < children.length) {
      const child = children[i];
      const childIdx = i++;
      if (child === undefined || child === null) {
        this.noteDegraded('structured-gallery-member');
        continue;
      }
      const childType = (child['@type'] as string | undefined) ?? '';
      if (childType === 'pageBlockPhoto' || childType === 'pageBlockVideo' || childType === 'pageBlockAnimation') {
        const media = drawnDocumentMedia(child, `media:${this.serial++}`, this.media.length);
        if (media !== null) {
          currentGallery.push(media);
          this.media.push(media);
        } else {
          this.noteDegraded('structured-gallery-member');
          if (!this.caption(child, blocks)) { return false; }
        }
      } else if (childType === 'pageBlockDocument' || childType === 'pageBlockAudio' || childType === 'pageBlockVoiceNote') {
        if (currentGallery.length > 0) {
          this.pushGallery(blocks, currentGallery, galleryKind, isFirst ? baseOffset : this.serial++);
          isFirst = false;
          currentGallery = [];
        }
        const widget = drawnDocumentWidget(child, `widget:${this.serial++}`);
        if (widget !== null) {
          if (widget.kind === 'audio') { this.audioItems.push(widget); }
          blocks.push({ source: { content: '', runs: [], links: [], targets: new Set<string>() },
            widget, kind: 'widget', offset: isFirst ? baseOffset : this.serial++, expandable: false, language: '' });
          isFirst = false;
        } else {
          this.noteDegraded('structured-gallery-member');
        }
        if (!this.caption(child, blocks)) { return false; }
      } else {
        if (currentGallery.length > 0) {
          this.pushGallery(blocks, currentGallery, galleryKind, isFirst ? baseOffset : this.serial++);
          isFirst = false;
          currentGallery = [];
        }
        const nextIndex = childIdx + 1;
        return this.descend([child], child, pending, active, (sub: DrawnRichSource): boolean => {
          for (const subBlock of sub.blocks ?? []) { blocks.push(subBlock); }
          return this.appendGalleryChildren(children, nextIndex, galleryKind, [], false, baseOffset, owner, blocks, pending, active);
        });
      }
    }
    if (currentGallery.length > 0) {
      this.pushGallery(blocks, currentGallery, galleryKind, isFirst ? baseOffset : this.serial++);
    }
    return this.caption(owner, blocks);
  }

  private appendNode(node: TdObject, blocks: DrawnRichBlock[], pending: DrawnStructuredFrame[], active: Set<TdObject>): boolean {
    const type = (node['@type'] as string | undefined) ?? '';
    const offset = this.serial++;
    if (type === 'pageBlockAnchor') {
      blocks.push({ source: { content: '', runs: [], links: [], targets: new Set<string>() },
        kind: 'anchor', anchorName: ((node['name'] as string | undefined) ?? '').toLowerCase(), offset, expandable: false, language: '' });
      return true;
    }
    if (type === 'pageBlockRelatedArticles') {
      const header = this.inline(node['header'] as TdObject | undefined, true);
      if (header === null) { return false; }
      blocks.push({ source: header, kind: 'text', fontSize: 18, offset, expandable: false, language: '' });
      const articles = (node['articles'] as TdObject[] | undefined) ?? [];
      for (let index: number = 0; index < articles.length; index++) {
        const article = articles[index];
        const imageNode: TdObject = { '@type': 'pageBlockEmbeddedPost' };
        imageNode['author'] = article['title'] ?? ''; imageNode['url'] = article['url'] ?? '';
        imageNode['author_photo'] = article['photo'];
        const image = drawnDocumentWidget(imageNode, `article:${this.serial}`);
        if (image === null || image.url === '') { this.noteDegraded('structured-article-invalid'); continue; }
        image.kind = 'article-image';
        const titleNode: TdObject = { '@type': 'richTextPlain' }; titleNode['text'] = image.name;
        const title = this.inline(titleNode, true);
        const author = (article['author'] as string | undefined) ?? '';
        const date = (article['publish_date'] as number | undefined) ?? 0;
        const dateText = Number.isFinite(date) && date > 0 && date <= 8640000000000 ? fullDate(new Date(date * 1000)) : '';
        // Android prioritizes author/date, then description, then URL.
        const description = author !== '' ? (dateText !== '' ? `${dateText} · ${author}` : author)
          : dateText || (article['description'] as string | undefined) || image.url || '';
        const descriptionNode: TdObject = { '@type': 'richTextPlain' }; descriptionNode['text'] = description;
        const source = this.inline(descriptionNode);
        if (title === null || source === null) { return false; }
        blocks.push({ source, title, article: image, divider: index < articles.length - 1,
          kind: 'article', offset: this.serial++, expandable: false, language: '' });
      }
      return true;
    }
    if (type === 'pageBlockAuthorDate') {
      const author = node['author'] as TdObject | undefined;
      const date = (node['publish_date'] as number | undefined) ?? 0;
      const prefix = Number.isFinite(date) && date > 0 && date <= 8640000000000
        ? fullDate(new Date(date * 1000)) : '';
      // Prefix the existing rich runs once; links retain their shifted offsets.
      const source = this.inline(author, false, prefix);
      if (source === null) { return false; }
      blocks.push({ source, kind: 'text', fontSize: 12, offset, expandable: false, language: '' });
      return true;
    }
    if (type === 'pageBlockEmbeddedPost') {
      const widget = drawnDocumentWidget(node, `post:${offset}`);
      const postChildren = (node['blocks'] ?? node['page_blocks'] ?? []) as TdObject[];
      if (widget === null) {
        this.noteDegraded('structured-post-invalid');
        if (postChildren.length === 0) { return this.caption(node, blocks); }
        return this.descend(postChildren, node, pending, active, (child: DrawnRichSource): boolean => {
          if ((child.blocks?.length ?? 0) > 0) {
            blocks.push({ source: child, kind: 'quote', offset: this.serial++, expandable: false, language: '' });
          }
          return this.caption(node, blocks);
        });
      }
      return this.descend(postChildren, node, pending, active,
        (child: DrawnRichSource): boolean => {
          const body: DrawnRichBlock[] = [{ source: { content: '', runs: [], links: [], targets: new Set<string>() },
            widget, kind: 'widget', offset, expandable: false, language: '' }];
          for (const item of child.blocks ?? []) { body.push(item); }
          child.blocks = body;
          blocks.push({ source: child, kind: 'quote', offset: this.serial++, expandable: false, language: '' });
          return this.caption(node, blocks);
        });
    }
    if (type === 'pageBlockCover') {
      const cover = node['cover'] as TdObject | undefined;
      if (cover === undefined || cover === null) { this.noteDegraded('structured-cover-invalid'); return true; }
      return this.descend([cover], node, pending, active, (child: DrawnRichSource): boolean => {
        blocks.push({ source: child, kind: 'text', offset, expandable: false, language: '' }); return true;
      });
    }
    if (type === 'pageBlockEmbedded' || type === 'pageBlockChatLink' || type === 'pageBlockMap' || type === 'pageBlockDocument' || type === 'pageBlockVoiceNote' || type === 'pageBlockAudio') {
      const widget = drawnDocumentWidget(node, `widget:${offset}`);
      if (widget === null) { this.noteDegraded('structured-widget-invalid'); return this.caption(node, blocks); }
      if (widget.kind === 'audio') { this.audioItems.push(widget); }
      blocks.push({ source: { content: '', runs: [], links: [], targets: new Set<string>() },
        widget, kind: 'widget', offset, expandable: false, language: '' });
      return this.caption(node, blocks);
    }
    if (type === 'pageBlockCollage' || type === 'pageBlockSlideshow') {
      const children = (node['blocks'] ?? node['page_blocks'] ?? node['items'] ?? []) as TdObject[];
      if (children.length === 0) { this.noteDegraded('structured-gallery-limit'); return this.caption(node, blocks); }
      const galleryKind = type === 'pageBlockSlideshow' ? 'slideshow' : 'collage';
      return this.appendGalleryChildren(children, 0, galleryKind, [], true, offset, node, blocks, pending, active);
    }
    if (type === 'pageBlockPhoto' || type === 'pageBlockVideo' || type === 'pageBlockAnimation') {
      const media = drawnDocumentMedia(node, `media:${offset}`, this.media.length);
      if (media === null) { this.noteDegraded('structured-media-missing-file'); return this.caption(node, blocks); }
      this.media.push(media);
      blocks.push({ source: { content: '', runs: [], links: [], targets: new Set<string>() },
        media, kind: 'media', offset, expandable: false, language: '' });
      return this.caption(node, blocks);
    }
    if (type === 'pageBlockList' || type === 'pageBlockOrderedList') {
      return this.appendList((node['items'] as TdObject[] | undefined) ?? [], 0, blocks, pending, active);
    }
    if (type === 'pageBlockDetails') {
      const title = this.inline((node['title'] ?? node['header'] ?? node['text']) as TdObject | undefined);
      if (title === null) { return false; }
      return this.descend((node['blocks'] ?? node['page_blocks'] ?? []) as TdObject[], node, pending, active,
        (child: DrawnRichSource): boolean => {
          blocks.push({ source: child, title, initiallyOpen: node['is_open'] === true, kind: 'details', offset, expandable: false, language: '' }); return true;
        });
    }
    if (type === 'pageBlockBlockQuote' || type === 'pageBlockExpandableBlockQuote' || type === 'pageBlockPullQuote') {
      const expandable = type === 'pageBlockExpandableBlockQuote';
      const accept = (child: DrawnRichSource): boolean => {
        blocks.push({ source: child, kind: 'quote', offset, expandable, language: '' });
        const credit = this.inline((node['credit'] ?? node['caption']) as TdObject | undefined);
        if (credit === null) { return false; }
        if (credit.content !== '') { blocks.push({ source: credit, kind: 'text', fontSize: 12, offset: this.serial++, expandable: false, language: '' }); }
        return true;
      };
      const children = (node['blocks'] ?? node['page_blocks']) as TdObject[] | undefined;
      if (children !== undefined) { return this.descend(children, node, pending, active, accept); }
      const child = this.inline(node['text'] as TdObject | undefined);
      return child !== null && accept(child);
    }
    if (type === 'pageBlockTable') {
      const rawRows = (node['cells'] as TdObject[][] | undefined) ?? [];
      const rows: DrawnRichTableCell[][] = [];
      const tableLinks: DrawnRichLink[] = [];
      const tableTargets: Set<string> = new Set<string>();
      for (const rawRow of rawRows) {
        const row: DrawnRichTableCell[] = [];
        for (const cell of rawRow) {
          const header = cell['is_header'] === true;
          const source = this.inline(cell['text'] as TdObject | undefined, header);
          if (source === null) { return false; }
          for (const link of source.links) { tableLinks.push(link); }
          for (const target of source.targets) { tableTargets.add(target); }
          const alignment = cell['align'] as TdObject | undefined;
          const vertical = cell['valign'] as TdObject | undefined;
          const valign = vertical?.['@type'] === 'pageBlockVerticalAlignmentMiddle' ? 'middle'
            : vertical?.['@type'] === 'pageBlockVerticalAlignmentBottom' ? 'bottom' : 'top';
          const align = alignment?.['@type'] === 'pageBlockHorizontalAlignmentRight' ? 'right'
            : alignment?.['@type'] === 'pageBlockHorizontalAlignmentCenter' ? 'center' : 'left';
          row.push({ source, header, align, valign, colspan: (cell['colspan'] as number | undefined) ?? 1,
            rowspan: (cell['rowspan'] as number | undefined) ?? 1 });
        }
        rows.push(row);
      }
      const caption = this.inline(node['caption'] as TdObject | undefined);
      if (caption === null) { return false; }
      blocks.push({ source: { content: '', runs: [], links: tableLinks, targets: tableTargets,
        hasMath: rows.some((row: DrawnRichTableCell[]): boolean => row.some((cell: DrawnRichTableCell): boolean => cell.source.hasMath === true)),
        table: {
          rows,
          bordered: node['is_bordered'] === true,
          striped: node['is_striped'] === true,
          compact: node['is_compact'] === true
        } },
        title: caption, kind: 'table', offset, expandable: false, language: '' });
      return true;
    }
    if (type === 'pageBlockButtonRow') {
      const rawButtons = (node['buttons'] as TdObject[] | undefined) ?? [];
      const buttons: DrawnRichButton[] = [];
      for (const button of rawButtons) {
        let label = button['text'] as TdObject | undefined;
        if (typeof button['text'] === 'string') {
          label = { '@type': 'richTextPlain' }; label['text'] = button['text'];
        }
        const source = this.inline(label, true);
        if (source === null) { return false; }
        buttons.push({ source, action: drawnPageButtonAction(button['type'] as TdObject | undefined),
          style: drawnPageButtonStyle(button['style'] as TdObject | undefined) });
      }
      const align = node['align_left'] === true ? 'left' : node['align_right'] === true ? 'right'
        : node['align_center'] === true ? 'center' : 'fill';
      blocks.push({ source: { content: '', runs: [], links: [], targets: new Set<string>() },
        kind: 'buttons', buttons, buttonAlign: align, offset, expandable: false, language: '' });
      return true;
    }
    if (type === 'pageBlockUnsupported') {
      this.noteDegraded('structured-kind:pageBlockUnsupported');
      const placeholder: TdObject = { '@type': 'richTextPlain' };
      placeholder['text'] = str('mb_unsupported');
      const source = this.inline(placeholder);
      if (source !== null) {
        blocks.push({ source, kind: 'text', fontSize: 13, offset, expandable: false, language: '' });
      }
      return true;
    }
    if (type === 'pageBlockMathematicalExpression' || type === 'pageBlockMath') {
      const expression = (node['expression'] ?? node['source'] ?? '') as string;
      const formula: TdObject = { '@type': 'richTextMathematicalExpression' }; formula['expression'] = expression;
      const source = this.inline(formula);
      if (source === null) { return false; }
      blocks.push({ source, kind: 'math', offset, expandable: false, language: '' });
      return true;
    }
    const sectionSize = type === 'pageBlockSectionHeading' ? ((node['size'] as number | undefined) ?? 2) : 0;
    const heading = type === 'pageBlockTitle' || type === 'pageBlockHeader' || type === 'pageBlockHeading1' || sectionSize === 1 ? 20
      : type === 'pageBlockSubtitle' || type === 'pageBlockSubheader' || type === 'pageBlockHeading2' || sectionSize === 2 ? 18
      : type === 'pageBlockHeading3' || sectionSize === 3 ? 17
      : type === 'pageBlockKicker' || type === 'pageBlockHeading4' || type === 'pageBlockHeading5' || type === 'pageBlockHeading6' || sectionSize >= 4 ? 16 : 0;
    const accepted = heading > 0 || type === 'pageBlockParagraph' || type === 'pageBlockFooter' ||
      type === 'pageBlockThinking' || type === 'pageBlockPreformatted' || type === 'pageBlockDivider';
    if (!accepted) {
      this.noteDegraded(`structured-kind:${type || 'unknown'}`);
      const fallbackBlocks = (node['blocks'] ?? node['page_blocks']) as TdObject[] | undefined;
      if (Array.isArray(fallbackBlocks) && fallbackBlocks.length > 0) {
        return this.descend(fallbackBlocks, node, pending, active, (child: DrawnRichSource): boolean => {
          for (const childBlock of child.blocks ?? []) { blocks.push(childBlock); }
          return this.caption(node, blocks);
        });
      }
      const rawText = node['text'];
      if (rawText !== undefined && rawText !== null && typeof rawText === 'object') {
        const recovered = this.inline(rawText as TdObject);
        if (recovered !== null && recovered.content !== '') {
          blocks.push({ source: recovered, kind: 'text', offset, expandable: false, language: '' });
        }
      }
      return this.caption(node, blocks);
    }
    const codeBlock: boolean = type === 'pageBlockPreformatted';
    const source = this.inline((node['text'] ?? node['heading'] ?? node[type.substring(9).toLowerCase()]) as TdObject | undefined, heading > 0, '', codeBlock);
    if (source === null) { return false; }
    blocks.push({ source, kind: codeBlock ? 'pre' : type === 'pageBlockDivider' ? 'divider' : 'text',
      fontSize: heading || undefined, offset, expandable: false, language: (node['language'] as string | undefined) ?? '' });
    return true;
  }

  private registerInline(source: DrawnRichSource): DrawnRichSource {
    for (const name of source.anchorNames ?? []) { if (name !== '' && source.content !== '') { this.footnotes.set(name, source); } }
    for (const link of source.links) { this.links.push(link); }
    for (const target of source.targets) { this.targets.add(target); }
    return source;
  }

  private inline(node: TdObject | undefined, bold: boolean = false, prefix: string = '', codeBlock: boolean = false): DrawnRichSource | null {
    const index = this.inlineIndex++, previous = this.inlineCache[index];
    if (previous !== undefined && previous.node === node && previous.bold === bold && previous.prefix === prefix &&
      (previous.codeBlock === true) === codeBlock) {
      if (previous.degradedReason !== undefined && previous.degradedReason !== '') {
        this.noteDegraded(previous.degradedReason);
      }
      return this.registerInline(previous.source);
    }
    const spans = richSpansOf(node, '', true);
    const anchors: string[] = [];
    const parts: string[] = [], runs: RichRun[] = [];
    const leading = prefix === '' ? '' : prefix + (spans.some((span: RichSpan): boolean => span.text !== '' && span.anchor === undefined) ? ' · ' : '');
    let offset: number = leading.length;
    if (leading !== '') {
      parts.push(leading);
      runs.push({ offset: 0, text: leading, bold: false, italic: false, underline: false,
        strike: false, code: false, spoiler: false, customEmojiId: '', link: false, url: '' });
    }
    let inlineDegraded: string = '';
    for (const span of spans) {
      if (span.anchor !== undefined) { anchors.push(span.anchor); continue; }
      if (span.unsupported !== undefined) {
        const tag = `structured-inline:${span.unsupported || 'unknown'}`;
        if (inlineDegraded === '') { inlineDegraded = tag; }
        this.noteDegraded(tag);
        if (span.text === '' || span.text === '\uFFFC') { continue; }
        parts.push(span.text);
        runs.push({ offset, icon: undefined, text: span.text, marked: span.marked, script: span.script, math: undefined, bold: bold || span.bold, italic: span.italic,
          underline: span.underline, strike: span.strike, code: span.code, spoiler: span.spoiler === true,
          customEmojiId: '', link: span.url !== '', url: span.url });
        offset += span.text.length;
        continue;
      }
      parts.push(span.text);
      runs.push({ offset, icon: span.icon, text: span.text, marked: span.marked, script: span.script, math: span.math ? span.text : undefined, bold: bold || span.bold, italic: span.italic,
        underline: span.underline, strike: span.strike, code: span.code, spoiler: span.spoiler === true,
        customEmojiId: span.customEmojiId ?? '', link: span.url !== '', url: span.url });
      offset += span.text.length;
    }
    const content = parts.join('');
    // The signature contains flattened leaf runs, never the nested block tree.
    // Server checkbox edits can replace equivalent richText objects; unchanged
    // paragraphs keep their source and native layouts even across those copies.
    const signature = JSON.stringify([content, runs, anchors, inlineDegraded, codeBlock]);
    if (previous !== undefined && previous.signature === signature) {
      previous.node = node; previous.bold = bold; previous.prefix = prefix; previous.codeBlock = codeBlock;
      if (previous.degradedReason !== undefined && previous.degradedReason !== '') {
        this.noteDegraded(previous.degradedReason);
      }
      return this.registerInline(previous.source);
    }
    const source = buildDrawnRichSource(content, runs, undefined, !codeBlock);
    if (source !== null) {
      source.anchorNames = anchors;
      source.hasMath = runs.some((run: RichRun): boolean => run.math !== undefined);
      if (codeBlock) { source.codeBlock = true; }
      this.inlineCache[index] = { node, bold, prefix, codeBlock, signature, source, degradedReason: inlineDegraded };
      return this.registerInline(source);
    }
    return source;
  }
}
