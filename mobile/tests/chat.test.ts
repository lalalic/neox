import assert from 'node:assert/strict';
import test from 'node:test';
import {
  CHAT_MAX_ATTACHMENTS,
  CHAT_MAX_LENGTH,
  chatDateLabel,
  clampDraft,
  composerCanSend,
  displayMessageText,
  messageTitle,
  parseChatContent,
  parseInlineMarkdown,
  parseMarkdownBlocks,
} from '../src/chat/model.ts';
import type { ChatItem } from '../src/chat/model.ts';

test('rich content recognizes bounded Mermaid and valid Markcut links', () => {
  const hash = 'A'.repeat(64);
  assert.deepEqual(parseChatContent('Before\n\n```mermaid\nflowchart LR\nA-->B\n```\n[Preview](markcut://preview/' + hash + ')').map(part => part.kind), [
    'markdown', 'mermaid', 'markcut',
  ]);
  assert.deepEqual(parseChatContent('```markcut\ncontentHash: ' + hash + '\n```'), [
    { kind: 'markcut', hash: hash.toLowerCase() },
  ]);
  const tooLarge = '```mermaid\n' + 'x'.repeat(16_001) + '\n```';
  assert.equal(parseChatContent(tooLarge)[0].kind, 'markdown');
});

test('invalid preview references stay inert Markdown', () => {
  const text = '[bad](markcut://preview/not-a-hash) and markcut://preview/also-bad';
  assert.deepEqual(parseChatContent(text), [{ kind: 'markdown', text }]);
  assert.deepEqual(parseChatContent('```markcut\ncontentHash: abc\n```')[0], {
    kind: 'markdown', text: '```markcut\ncontentHash: abc\n```',
  });
});

test('inline Markdown emits style tokens without interpreting HTML', () => {
  assert.deepEqual(parseInlineMarkdown('**bold** _soft_ ~~gone~~ `code` <script>'), [
    { text: 'bold', style: 'bold' },
    { text: ' ', style: 'plain' },
    { text: 'soft', style: 'italic' },
    { text: ' ', style: 'plain' },
    { text: 'gone', style: 'strike' },
    { text: ' ', style: 'plain' },
    { text: 'code', style: 'code' },
    { text: ' <script>', style: 'plain' },
  ]);
});

test('block Markdown preserves headings, paragraphs, nested lists, tasks and quotes', () => {
  const blocks = parseMarkdownBlocks('# 标题\n\n第一段\n第二行\n\n1. 顺序\n  - [x] 已完成\n  - [ ] 未完成\n\n> 引用\n> 第二行');
  assert.deepEqual(blocks.map(block => block.kind), ['heading', 'space', 'paragraph', 'space', 'list', 'space', 'quote']);
  assert.deepEqual(blocks[0], { kind: 'heading', level: 1, text: '标题' });
  assert.deepEqual(blocks[2], { kind: 'paragraph', text: '第一段\n第二行' });
  assert.deepEqual(blocks[4], { kind: 'list', items: [
    { depth: 0, marker: '1.', ordered: true, text: '顺序' },
    { depth: 1, marker: '-', ordered: false, checked: true, text: '已完成' },
    { depth: 1, marker: '-', ordered: false, checked: false, text: '未完成' },
  ] });
  assert.deepEqual(blocks[6], { kind: 'quote', text: '引用\n第二行' });
});

test('fenced code keeps language and multiline body, including unknown languages', () => {
  assert.deepEqual(parseMarkdownBlocks('```typescript\nconst hi = "你好";\nsecond line\n```'), [
    { kind: 'code', language: 'typescript', text: 'const hi = "你好";\nsecond line' },
  ]);
  assert.deepEqual(parseChatContent('before\n\n```python\nprint("安全")\n```\n\nafter').map(part => part.kind), ['markdown']);
});

test('inline parser leaves escaped syntax literal and shows inert explicit link destinations', () => {
  assert.deepEqual(parseInlineMarkdown('\\*literal\\* [站点](https://example.test/a) <img src=x onerror=alert(1)>'), [
    { text: '*literal* ', style: 'plain' },
    { text: '站点 (https://example.test/a)', style: 'link' },
    { text: ' <img src=x onerror=alert(1)>', style: 'plain' },
  ]);
  assert.deepEqual(parseInlineMarkdown('[run](javascript:alert(1))'), [
    { text: 'run (javascript:alert(1)', style: 'link' },
    { text: ')', style: 'plain' },
  ]);
});

test('long multiline content is not truncated by the pure Markdown model', () => {
  const longText = `${'很长的内容。\n'.repeat(12_000)}tail`;
  const blocks = parseMarkdownBlocks(longText);
  assert.equal(blocks[0].kind, 'paragraph');
  assert.equal(blocks[0].kind === 'paragraph' ? blocks[0].text.endsWith('tail') : false, true);
});

test('composer validation mirrors native length and attachment rules', () => {
  assert.equal(CHAT_MAX_ATTACHMENTS, 4);
  assert.equal(CHAT_MAX_LENGTH, 2000);
  assert.equal(composerCanSend('  hello  ', 0), true);
  assert.equal(composerCanSend('  \n ', 0), false);
  assert.equal(composerCanSend('', 1), true);
  assert.equal(clampDraft('x'.repeat(2001)).length, 2000);
  assert.equal(clampDraft('😀'.repeat(2001)), '😀'.repeat(2000));
});

test('date and message presentation retain the native chat semantics', () => {
  const now = new Date('2026-12-12T12:00:00.000Z');
  assert.match(chatDateLabel('not-a-date', now), /not-a-date/);
  assert.match(chatDateLabel('2026-12-12T12:00:00.000Z', now), /\d/);
  const owner: ChatItem = { id: 'owner:1', kind: 'owner', text: 'Hi', at: now.toISOString(), status: 'pending' };
  const report: ChatItem = { id: 'escalation:1', kind: 'report', text: 'Notice', at: now.toISOString(), level: 'attention' };
  assert.equal(messageTitle(owner), 'You');
  assert.equal(messageTitle(report), 'Orchestrator · Attention');
  assert.equal(displayMessageText(report), '🔔 Notice');
});

test('four-character fences never stall parsing or activate examples as native previews',()=>{
  const hash='b'.repeat(64);
  const example='````md\n```mermaid\nA-->B\n```\nmarkcut://preview/'+hash+'\n````';
  assert.deepEqual(parseChatContent(example),[{kind:'markdown',text:example}]);
  assert.deepEqual(parseMarkdownBlocks(example),[{kind:'code',language:'md',text:'```mermaid\nA-->B\n```\nmarkcut://preview/'+hash}]);
  const malformed='```ts`more\nexample\n```\nDone.';
  assert.deepEqual(parseMarkdownBlocks(malformed).map(block=>block.kind),['code','paragraph']);
  for(const text of ['`markcut://preview/'+hash+'`','markcut://preview/'+hash+'0','```markcut\nmediaHash: '+hash,'~~~js\nmarkcut://preview/'+hash+'\n~~~']){
    assert.deepEqual(parseChatContent(text),[{kind:'markdown',text}]);
  }
  assert.deepEqual(parseChatContent(example+'\n[Preview](markcut://preview/'+hash+')').map(part=>part.kind),['markdown','markcut']);
});

test('CRLF diagrams and qualified Markcut blocks remain real previews',()=>{
  const hash='A'.repeat(64);
  assert.deepEqual(parseChatContent('```mermaid\r\nX-->Y\r\n```\r\n```markcut\r\nmediaHash: '+hash+'\r\n```'),
    [{kind:'mermaid',source:'X-->Y'},{kind:'markcut',hash:hash.toLowerCase()}]);
});
