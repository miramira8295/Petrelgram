import { MarkdownRichDraft, parseMarkdownRichDraft } from './markdownRichInput';
import { markdownPostPreview } from './markdownPostPreview';
import { RichBlock } from './richBlocks';

// Concurrent entry points may capture imports and arguments only. Keep the
// iterative parser helpers in their imported module, never this worker scope.
@Concurrent
export function parseMarkdownRichWorker(raw: string): MarkdownRichDraft {
  return parseMarkdownRichDraft(raw);
}

@Concurrent
export function previewMarkdownPostWorker(source: string): RichBlock[] {
  return markdownPostPreview(source);
}
