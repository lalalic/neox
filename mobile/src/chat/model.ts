export const CHAT_MAX_LENGTH = 2000;
export const CHAT_MAX_ATTACHMENTS = 4;

export type ChatItem = {
  id: string;
  kind: 'owner' | 'report' | 'job';
  text: string;
  at: string;
  dateLabel?: string;
  status?: string | null;
  level?: string | null;
  jobId?: string | null;
  repository?: string | null;
  source?: string | null;
};

/** Display metadata only. Local paths, hashes, and credentials never belong here. */
export type ChatAttachment = {
  id: string;
  name: string;
  size?: number;
  mediaType?: string;
};

export type ChatVoiceState = {
  phase: 'idle' | 'starting' | 'listening' | 'thinking' | 'speaking' | 'stopped' | 'error';
  transcript?: string;
  error?: string | null;
};

export type ChatDictationState = {
  phase: 'idle' | 'starting' | 'recording' | 'error';
  error?: string | null;
};

export type ChatContentPart =
  | { kind: 'markdown'; text: string }
  | { kind: 'mermaid'; source: string }
  | { kind: 'markcut'; hash: string };

const MARKCUT_HASH = /^[a-f0-9]{64}$/i;
const MARKCUT_LINK = /\[[^\]\n]+\]\(markcut:\/\/preview\/([a-f0-9]{64})\)|markcut:\/\/preview\/([a-f0-9]{64})/gi;
const MARKCUT_HASH_FIELD = /\b(?:contentHash|mediaHash)\s*:\s*([a-f0-9]{64})\b/i;

/**
 * Split known native preview constructs from ordinary Markdown. Unknown or
 * oversized fences remain plain text; this parser never evaluates HTML.
 */
export function parseChatContent(source: string): ChatContentPart[] {
  const parts: ChatContentPart[] = [];
  const fences = /```(mermaid|markcut)[ \t]*\r?\n([\s\S]*?)^```[ \t]*(?:\r?\n|$)/gim;
  let cursor = 0;
  for (const match of source.matchAll(fences)) {
    const index = match.index ?? 0;
    if (index > cursor) parts.push(...parseMarkcutLinks(source.slice(cursor, index)));
    const language = match[1].toLowerCase();
    const body = match[2].trim();
    if (language === 'mermaid' && body.length > 0 && body.length <= 16_000) {
      parts.push({ kind: 'mermaid', source: body });
    } else if (language === 'markcut') {
      const hash = body.match(MARKCUT_HASH_FIELD)?.[1];
      parts.push(hash && MARKCUT_HASH.test(hash)
        ? { kind: 'markcut', hash: hash.toLowerCase() }
        : { kind: 'markdown', text: match[0] });
    } else {
      parts.push({ kind: 'markdown', text: match[0] });
    }
    cursor = index + match[0].length;
  }
  if (cursor < source.length) parts.push(...parseMarkcutLinks(source.slice(cursor)));
  return parts.length ? parts : [{ kind: 'markdown', text: source }];
}

function parseMarkcutLinks(source: string): ChatContentPart[] {
  const parts: ChatContentPart[] = [];
  let cursor = 0;
  for (const match of source.matchAll(MARKCUT_LINK)) {
    const index = match.index ?? 0;
    if (index > cursor) parts.push({ kind: 'markdown', text: source.slice(cursor, index) });
    const hash = match[1] ?? match[2];
    parts.push({ kind: 'markcut', hash: hash.toLowerCase() });
    cursor = index + match[0].length;
  }
  if (cursor < source.length) parts.push({ kind: 'markdown', text: source.slice(cursor) });
  return parts;
}

export type InlineToken = { text: string; style: 'plain' | 'bold' | 'italic' | 'strike' | 'code' | 'link' };

export type MarkdownListItem = {
  depth: number;
  marker: string;
  ordered: boolean;
  checked?: boolean;
  text: string;
};

export type MarkdownBlock =
  | { kind: 'heading'; level: number; text: string }
  | { kind: 'paragraph'; text: string }
  | { kind: 'code'; language: string; text: string }
  | { kind: 'list'; items: MarkdownListItem[] }
  | { kind: 'quote'; text: string }
  | { kind: 'space' };

/** Parse a deliberately small, non-HTML Markdown block subset for native Text views. */
export function parseMarkdownBlocks(source: string): MarkdownBlock[] {
  const lines = source.replace(/\r\n?/g, '\n').split('\n');
  const blocks: MarkdownBlock[] = [];
  let index = 0;
  while (index < lines.length) {
    const line = lines[index];
    if (!line.trim()) {
      blocks.push({ kind: 'space' });
      index++;
      continue;
    }
    const fence = line.match(/^\s*```([^`]*)$/);
    if (fence) {
      const body: string[] = [];
      index++;
      while (index < lines.length && !/^\s*```\s*$/.test(lines[index])) body.push(lines[index++]);
      if (index < lines.length) index++;
      blocks.push({ kind: 'code', language: fence[1].trim(), text: body.join('\n') });
      continue;
    }
    const heading = line.match(/^\s*(#{1,6})\s+(.*?)(?:\s+#+\s*)?$/);
    if (heading) {
      blocks.push({ kind: 'heading', level: heading[1].length, text: heading[2] });
      index++;
      continue;
    }
    if (/^\s*>/.test(line)) {
      const quote: string[] = [];
      while (index < lines.length && /^\s*>/.test(lines[index])) {
        quote.push(lines[index++].replace(/^\s*> ?/, ''));
      }
      blocks.push({ kind: 'quote', text: quote.join('\n') });
      continue;
    }
    const listMatch = line.match(/^(\s*)([-+*]|\d+[.)])\s+(.*)$/);
    if (listMatch) {
      const items: MarkdownListItem[] = [];
      while (index < lines.length) {
        const current = lines[index].match(/^(\s*)([-+*]|\d+[.)])\s+(.*)$/);
        if (!current) break;
        const marker = current[2];
        const text = current[3];
        const task = text.match(/^\[([ xX])\]\s+(.*)$/);
        items.push({
          depth: Math.floor(current[1].replace(/\t/g, '    ').length / 2),
          marker,
          ordered: /^\d/.test(marker),
          ...(task ? { checked: task[1].toLowerCase() === 'x', text: task[2] } : { text }),
        });
        index++;
      }
      blocks.push({ kind: 'list', items });
      continue;
    }
    const paragraph: string[] = [];
    while (index < lines.length && lines[index].trim() &&
      !/^\s*```/.test(lines[index]) && !/^\s*>/.test(lines[index]) &&
      !/^\s*#{1,6}\s+/.test(lines[index]) && !/^(\s*)([-+*]|\d+[.)])\s+/.test(lines[index])) {
      paragraph.push(lines[index++]);
    }
    blocks.push({ kind: 'paragraph', text: paragraph.join('\n') });
  }
  return blocks;
}

/** Small, non-HTML Markdown inline formatter used by React Native Text. */
export function parseInlineMarkdown(source: string): InlineToken[] {
  const tokens: InlineToken[] = [];
  const syntax = /\\([\\`*_{}\[\]()#+.!|>~-])|\[([^\]\n]+)\]\(([^)\s]+)(?:\s+"[^"]*")?\)|(\*\*|__)(.+?)\4|~~(.+?)~~|(?<!\*)\*([^*\n]+)\*(?!\*)|(?<!_)_([^_\n]+)_(?!_)|`([^`\n]+)`/g;
  let cursor = 0;
  for (const match of source.matchAll(syntax)) {
    const index = match.index ?? 0;
    if (index > cursor) tokens.push({ text: source.slice(cursor, index), style: 'plain' });
    if (match[1] !== undefined) {
      tokens.push({ text: match[1], style: 'plain' });
    } else if (match[2] !== undefined) {
      // Keep the destination visible because this screen has no authorized URL-opening action.
      tokens.push({ text: `${match[2]} (${match[3]})`, style: 'link' });
    } else {
      const style: InlineToken['style'] = match[6] !== undefined ? 'strike'
        : match[7] !== undefined || match[8] !== undefined ? 'italic'
          : match[9] !== undefined ? 'code' : 'bold';
      const text = match[5] ?? match[6] ?? match[7] ?? match[8] ?? match[9] ?? '';
      tokens.push({ text, style });
    }
    cursor = index + match[0].length;
  }
  if (cursor < source.length) tokens.push({ text: source.slice(cursor), style: 'plain' });
  const merged: InlineToken[] = [];
  for (const token of tokens) {
    const previous = merged[merged.length - 1];
    if (previous?.style === token.style) previous.text += token.text;
    else merged.push({ ...token });
  }
  return merged.length ? merged : [{ text: source, style: 'plain' }];
}

export function composerCanSend(draft: string, attachmentCount: number): boolean {
  return draft.trim().length > 0 || attachmentCount > 0;
}

export function clampDraft(draft: string): string {
  return Array.from(draft).slice(0, CHAT_MAX_LENGTH).join('');
}

export function chatDateLabel(value: string, now = new Date()): string {
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return value;
  const time = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' }).format(date);
  const sameDay = (left: Date, right: Date) => left.toDateString() === right.toDateString();
  if (sameDay(date, now)) return time;
  const yesterday = new Date(now);
  yesterday.setDate(yesterday.getDate() - 1);
  if (sameDay(date, yesterday)) return `Yesterday · ${time}`;
  const days = Math.floor((new Date(now.toDateString()).getTime() - new Date(date.toDateString()).getTime()) / 86_400_000);
  if (days >= 2 && days <= 6) return `${new Intl.DateTimeFormat(undefined, { weekday: 'long' }).format(date)} · ${time}`;
  const options: Intl.DateTimeFormatOptions = { month: 'short', day: 'numeric' };
  if (date.getFullYear() !== now.getFullYear()) options.year = 'numeric';
  return `${new Intl.DateTimeFormat(undefined, options).format(date)} · ${time}`;
}

export function messageTitle(item: ChatItem): string {
  if (item.kind === 'owner') return 'You';
  if (item.kind === 'job') return `Job ${item.jobId ?? ''} ${item.status ?? ''}`.trim();
  return item.level === 'attention' ? 'Orchestrator · Attention' : 'Orchestrator';
}

export function displayMessageText(item: ChatItem): string {
  return item.kind === 'report' && (item.id.startsWith('escalation:') || item.source === 'apns')
    ? `🔔 ${item.text}` : item.text;
}
