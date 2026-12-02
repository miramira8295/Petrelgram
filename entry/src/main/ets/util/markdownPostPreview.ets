import { TdObject } from '../tdkit/TdTypes';
import { parseMarkdownRichDraft } from './markdownRichInput';
import { RichBlock, parseBlocks, richSpansOf } from './richBlocks';

interface PreviewWork {
  node: TdObject;
  target: TdObject[];
  depth: number;
}

function queueBlocks(work: PreviewWork[], nodes: TdObject[], target: TdObject[], depth: number): void {
  for (let i = nodes.length - 1; i >= 0; i--) {
    work.push({ node: nodes[i], target, depth });
  }
}

function previewPlain(value: string): TdObject {
  return { '@type': 'richTextPlain', 'text': value };
}

// Map the actual send parser's *input* blocks to the existing received-post
// renderer. Media is represented by its label and credit. The preview never
// opens a URL or acquires a file, including for an image inside a table.
export function markdownPostPreview(source: string): RichBlock[] {
  const draft = parseMarkdownRichDraft(source);
  const message = draft.content['message'] as TdObject;
  const blocks = (message['source'] as TdObject)['blocks'] as TdObject[];
  const urls = new Map<TdObject, string>();
  for (const item of draft.media) { urls.set(item.block, item.url); }
  const root: TdObject[] = [], work: PreviewWork[] = [];
  queueBlocks(work, blocks, root, 0);
  while (work.length > 0) {
    const next = work.pop()!;
    const node = next.node;
    const kind = node['@type'] as string;
    // Limit visual indentation and renderer recursion. Keep every descendant
    // in document order even when the author pastes thousands of nested quotes.
    const nest = next.depth < 12;
    node['@type'] = 'pageBlock' + kind.substring('inputPageBlock'.length);
    if (kind === 'inputPageBlockBlockQuote') {
      const children = node['blocks'] as TdObject[];
      const target: TdObject[] = nest ? [] : next.target;
      if (nest) { node['blocks'] = target; next.target.push(node); }
      queueBlocks(work, children, target, next.depth + 1);
    } else if (kind === 'inputPageBlockList') {
      const items = node['items'] as TdObject[];
      if (nest) { next.target.push(node); }
      for (let i = items.length - 1; i >= 0; i--) {
        const item = items[i];
        const children = item['blocks'] as TdObject[];
        const target: TdObject[] = nest ? [] : next.target;
        if (nest) {
          item['@type'] = 'pageBlockListItem';
          item['blocks'] = target;
          item['label'] = item['type'] === '1' ? `${item['value']}.` : '';
        }
        queueBlocks(work, children, target, next.depth + 1);
      }
    } else {
      if (kind === 'inputPageBlockPhoto') {
        const caption = node['caption'] as TdObject;
        const label = caption['text'] as TdObject;
        const credit = (caption['credit'] as TdObject)['text'] as string;
        const spans: TdObject[] = [previewPlain('🖼 '), richSpansOf(label).length === 0 ? previewPlain(urls.get(node) ?? '') : label];
        if (credit !== '') { spans.push(previewPlain(` (${credit})`)); }
        node['@type'] = 'pageBlockParagraph';
        node['text'] = { '@type': 'richTexts', 'texts': spans } as TdObject;
      }
      next.target.push(node);
    }
  }
  return parseBlocks(root);
}
