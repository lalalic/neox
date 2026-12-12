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

export type InlineToken = { text: string; style: 'plain' | 'bold' | 'italic' | 'strike' | 'code' };

/** Small, non-HTML Markdown inline formatter used by React Native Text. */
export function parseInlineMarkdown(source: string): InlineToken[] {
  const tokens: InlineToken[] = [];
  const syntax = /(\*\*|__)(.+?)\1|~~(.+?)~~|(?<!\*)\*([^*\n]+)\*(?!\*)|(?<!_)_([^_\n]+)_(?!_)|`([^`\n]+)`/g;
  let cursor = 0;
  for (const match of source.matchAll(syntax)) {
    const index = match.index ?? 0;
    if (index > cursor) tokens.push({ text: source.slice(cursor, index), style: 'plain' });
    const style: InlineToken['style'] = match[3] !== undefined ? 'strike'
      : match[4] !== undefined || match[5] !== undefined ? 'italic'
        : match[6] !== undefined ? 'code' : 'bold';
    const text = match[2] ?? match[3] ?? match[4] ?? match[5] ?? match[6] ?? '';
    tokens.push({ text, style });
    cursor = index + match[0].length;
  }
  if (cursor < source.length) tokens.push({ text: source.slice(cursor), style: 'plain' });
  return tokens.length ? tokens : [{ text: source, style: 'plain' }];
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
