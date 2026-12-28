// Recording plan (录制计划) workshop page on the owner's Neo site.
// Neo.app does the native work (screen, camera, microphone, speech, files,
// the floating prompt panel during a take). This page is the workshop for the
// owner and for agents: every action here is also a WebMCP tool
// (recording_plan_*), and window.neoRecordingPlan offers the same calls to
// browsers without native WebMCP (WebHelm JS).

const API = '/recording-plan/api/';
const HEADERS = { 'x-neo-recording-plan': 'v1' };
const KIND = { screen: '录屏', camera: '镜头', screen_camera: '录屏+镜头', voice: '旁白', talking_head: '镜头' };
const STATUS = {
  pending: ['待录', '○', ''], review: ['待确认', '◎', 'ok'], retake: ['要重录', '↺', 'warn'],
  kept: ['已过', '✔', 'ok'], skipped: ['跳过', '→', ''], existing: ['用已有', '▶', 'footage'],
};
const PHASE = { preparing: '正在准备', ready: '准备好了，在提词窗里点开始', countdown: '倒数', recording: '正在录', finishing: '正在保存和评价', review: '录完了，看评价', failed: '录制出错' };

let state = null;
let selected = null;
let source = null; // { kind: 'preview'|'video'|'take', take, url }
let renderedShot = null;
const $ = id => document.getElementById(id);

function h(tag, attrs = {}, ...children) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (v === undefined || v === null || v === false) continue;
    if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else if (k === 'class') el.className = v;
    else if (k === 'text') el.textContent = v;
    else el.setAttribute(k, v === true ? '' : String(v));
  }
  for (const c of children.flat()) if (c !== null && c !== undefined && c !== false) el.append(c instanceof Node ? c : String(c));
  return el;
}
const clock = s => { s = Math.max(0, Math.floor(s || 0)); return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`; };
function toast(text) { const t = $('toast'); t.textContent = text; t.hidden = false; clearTimeout(toast.t); toast.t = setTimeout(() => (t.hidden = true), 2600); }

async function getStatus() {
  const r = await fetch(API + 'status', { headers: HEADERS, credentials: 'same-origin', cache: 'no-store' });
  if (r.status === 401) { location.href = '/personal/login?return=%2Frecording-plan%2F'; throw Error('sign in required'); }
  if (!r.ok) throw Error(`status ${r.status}`);
  return r.json();
}
async function command(name, args = {}) {
  const r = await fetch(API + 'command', {
    method: 'POST', credentials: 'same-origin', cache: 'no-store',
    headers: { ...HEADERS, 'content-type': 'application/json' }, body: JSON.stringify({ command: name, args }),
  });
  const body = await r.json().catch(() => ({}));
  if (!r.ok) throw Error(body.error || `command ${name} failed (${r.status})`);
  if (body.status) apply(body.status);
  return body;
}

const shotOf = id => state?.shots?.find(s => s.id === id) || null;
const currentShot = () => shotOf(selected) || state?.shots?.[0] || null;
const footageOf = shot => (shot?.existing || []).find(e => e.preview_url || e.video_url) || null;

function apply(next) {
  const first = !state;
  state = next;
  if (!selected || !shotOf(selected)) selected = next.current_shot || next.shots?.[0]?.id || null;
  renderTop();
  renderList();
  const shot = currentShot();
  const editing = document.activeElement && $('detail').contains(document.activeElement) &&
    ['TEXTAREA', 'INPUT', 'SELECT'].includes(document.activeElement.tagName);
  if (first || renderedShot !== shot?.id) renderDetail(true);
  else if (!editing) renderDetail(false);
}

function renderTop() {
  if (!state || state.state === 'idle') {
    $('title').value = '录制计划'; $('summary').textContent = '还没有打开的计划。从右上角选一份。';
  } else {
    if (document.activeElement !== $('title')) $('title').value = state.title;
    const total = state.shots.length, done = state.kept + state.skipped + state.using_existing;
    const footage = state.shots.filter(s => footageOf(s)).length;
    $('bar').style.width = `${Math.round(100 * done / Math.max(1, total))}%`;
    $('summary').textContent = state.state === 'completed'
      ? `全部定了：我录的 ${state.kept} 条，用已有的 ${state.using_existing} 条，跳过 ${state.skipped} 条。`
      : `已过 ${state.kept}，用已有 ${state.using_existing}，跳过 ${state.skipped}，共 ${total} 条（${footage} 条有自动录好的视频）。下一条：${shotOf(state.current_shot)?.title || ''}`;
  }
  const plans = $('plans');
  plans.replaceChildren(...(state?.plans || []).map(p => h('option', { value: p.tour_id, selected: p.tour_id === state?.tour_id, text: `${p.title}（${p.kept}/${p.shots}）` })));
  const rec = state?.recording;
  const busy = rec && rec.phase !== 'idle';
  $('live').hidden = !busy;
  if (busy) {
    const shot = shotOf(rec.shot_id);
    $('live').textContent = `${PHASE[rec.phase] || rec.phase}：${shot ? shot.index + '. ' + shot.title : ''}` +
      (rec.phase === 'recording' ? ` · ${clock(rec.elapsed_s)}${rec.hint ? ' · ' + rec.hint : ''}` : '');
  }
  $('next').disabled = !state?.current_shot || state.state === 'completed' || busy;
}

function renderList() {
  const list = $('shots');
  list.replaceChildren(...(state?.shots || []).map(shot => {
    const [label, dot, tone] = STATUS[shot.status] || STATUS.pending;
    const f = footageOf(shot);
    const latest = shot.takes?.[0];
    return h('div', {
      class: `shot${shot.id === selected ? ' selected' : ''}${shot.id === state.current_shot ? ' current' : ''}`,
      role: 'button', tabindex: 0, onclick: () => choose(shot.id), onkeydown: e => e.key === 'Enter' && choose(shot.id),
    },
    h('span', { class: `dot badge ${tone}`, text: dot }),
    h('span', { class: 'name', text: `${shot.index}. ${shot.title}` }),
    h('span', { class: 'meta' },
      h('span', { text: KIND[shot.kind] || shot.kind }), shot.priority && h('span', { text: shot.priority }),
      h('span', { class: `badge ${tone}`, text: label }),
      f && h('span', { class: 'badge footage', text: `已有·${f.status_label || ''}` }),
      latest && h('span', { text: `${shot.takes.length} 遍${latest.score !== undefined ? ' · ' + latest.score + ' 分' : ''}` })));
  }));
}

function choose(id) {
  if (id === selected) return;
  selected = id; source = null;
  renderList(); renderDetail(true);
  command('select', { shot_id: id }).catch(e => toast(e.message));
}

function defaultSource(shot) {
  const f = footageOf(shot);
  if (f?.preview_url) return { kind: 'preview', url: f.preview_url };
  if (f?.video_url) return { kind: 'video', url: f.video_url };
  const t = shot.takes?.[0];
  return t ? { kind: 'take', take: t.take, url: t.media[0] } : null;
}

let layout = null; // { shot, media, top, box, bottom, editor, takes } kept while one shot is shown

function renderDetail(reset) {
  const shot = currentShot();
  const detail = $('detail');
  if (!shot) { detail.replaceChildren(h('p', { class: 'muted', text: '在左边选一条' })); renderedShot = null; layout = null; return; }
  const fresh = reset || !layout || layout.shot !== shot.id;
  if (fresh || !source) source = defaultSource(shot);
  renderedShot = shot.id;
  if (fresh) {
    // The player keeps its own box: re-renders never detach it, so a
    // loading or playing video is not interrupted by the status poll.
    layout = { shot: shot.id, top: h('div'), box: h('div'), bottom: h('div') };
    layout.media = h('div', { class: 'card' }, layout.top, layout.box, layout.bottom);
    layout.editor = editorCard(shot);
    layout.takes = takesCard(shot);
    detail.replaceChildren(layout.media, layout.editor, layout.takes);
  } else {
    const editor = editorCard(shot), takes = takesCard(shot);
    layout.editor.replaceWith(editor); layout.editor = editor;
    layout.takes.replaceWith(takes); layout.takes = takes;
  }
  const f = footageOf(shot);
  const decision = shot.decision;
  const busy = state.recording && state.recording.phase !== 'idle';

  const tabs = h('div', { class: 'row tabs' });
  const addTab = (label, s) => tabs.append(h('button', { class: source?.url === s.url ? 'on' : '', text: label, onclick: () => show(s) }));
  if (f?.preview_url) addTab('成片预览（带旁白）', { kind: 'preview', url: f.preview_url });
  if (f?.video_url) addTab('自动录的原始画面', { kind: 'video', url: f.video_url });
  for (const t of shot.takes || []) addTab(`我录的第 ${t.take} 遍`, { kind: 'take', take: t.take, url: t.media[0] });
  layout.top.replaceChildren(h('h3', { text: '看一下' }), source ? tabs : h('p', { class: 'muted', text: '这条还没有任何视频，照台词录一遍吧。' }));
  if (source && !$('player')) {
    layout.box.replaceChildren(h('video', { id: 'player', controls: true, preload: 'metadata', playsinline: true, src: source.url }));
  }

  const bottom = [];
  if (f) {
    bottom.push(h('p', { class: 'note' },
      `自动录制 · ${f.status_label || f.status || ''}${f.produced_on ? ' · ' + f.produced_on : ''}${f.duration_s ? ' · ' + clock(f.duration_s) : ''}`,
      f.note ? h('br') : null, f.note || null));
  }
  const actions = h('div', { class: 'row' });
  if (f && (f.preview_url || f.video_url) && decision?.status !== 'existing') {
    actions.append(h('button', { class: 'use', text: '就用自动录的', onclick: () => run('use_existing', { shot_id: shot.id }, '这条用自动录的') }));
  }
  if (decision?.status === 'existing') actions.append(h('span', { class: 'badge footage', text: '已选用自动录的，不用录' }));
  actions.append(h('button', { class: 'record', disabled: busy, text: shot.takes?.length || f ? '我来录一遍' : '录这一条', onclick: () => run('record', { shot_id: shot.id }, '在提词窗里开始') }));
  if (!decision) actions.append(h('button', { text: '跳过这一条', onclick: () => run('skip', { shot_id: shot.id }) }));
  else actions.append(h('button', { text: '重新打开', onclick: () => run('reopen', { shot_id: shot.id }) }));
  actions.append(h('button', { class: 'link', text: '在 Finder 显示', onclick: () => run('reveal', { shot_id: shot.id }) }));
  bottom.push(actions);
  layout.bottom.replaceChildren(...bottom);
}

function editorCard(shot) {
  return h('div', { class: 'card' },
    h('input', { id: 'shot-title', class: 'field', value: shot.title, onchange: e => save(shot, { title: e.target.value }) }),
    h('div', { class: 'row' },
      h('select', { class: 'field', style: 'width:auto', onchange: e => save(shot, { kind: e.target.value }) },
        ...['screen', 'screen_camera', 'camera', 'voice'].map(k => h('option', { value: k, selected: shot.kind === k, text: KIND[k] }))),
      h('span', { class: 'note', text: '目标时长（秒）' }),
      h('input', { class: 'field', type: 'number', min: 0, max: 1800, step: 5, style: 'width:90px', value: shot.target_duration_s ?? '',
        onchange: e => save(shot, { target_duration_s: Number(e.target.value) || 0 }) })),
    shot.instruction ? h('p', { class: 'note', text: shot.instruction }) : null,
    h('label', { text: '台词（一行一句）' }),
    h('textarea', { onchange: e => save(shot, { script: e.target.value }) }, shot.script || ''),
    h('label', { text: '画面操作（一行一步）' }),
    h('textarea', { onchange: e => save(shot, { actions: e.target.value }) }, (shot.actions || []).join('\n')),
    h('label', { text: '开录前的准备' }),
    h('textarea', { style: 'min-height:44px', onchange: e => save(shot, { setup: e.target.value }) }, shot.setup || ''));
}

function takesCard(shot) {
  const takes = h('div', { class: 'card' }, h('h3', { text: shot.takes?.length ? `我录了 ${shot.takes.length} 遍` : '还没有录' }));
  for (const t of shot.takes || []) {
    takes.append(h('div', { class: 'card' },
      h('div', { class: 'row' },
        h('strong', { text: `第 ${t.take} 遍` }),
        h('span', { class: 'note', text: `${clock(t.duration_s)} · ${new Date(t.created_at).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}` }),
        t.verdict && h('span', { class: `badge ${t.verdict === 'keep' ? 'ok' : 'warn'}`, text: t.verdict === 'keep' ? '过' : '重来' }),
        t.score !== undefined && h('span', { class: 'note', text: `${t.score} 分` }),
        t.kept && h('span', { class: 'badge ok', text: '已选用' }),
        h('button', { class: 'link', text: '播放', onclick: () => show({ kind: 'take', take: t.take, url: t.media[0] }) }),
        !t.kept && h('button', { class: 'link', text: '用这一遍', onclick: () => run('keep', { shot_id: shot.id, take: t.take }, '已选用这一遍') }),
        h('button', { class: 'link', text: '重新评价', onclick: () => run('reevaluate', { shot_id: shot.id, take: t.take }, '重新评价好了') })),
      t.summary && h('p', { text: t.summary }),
      ...(t.issues || []).map(i => h('div', { class: 'issue' },
        h('span', { text: i.severity === 'must' ? '❗' : '💡' }), h('span', { text: i.text }), h('span', { class: 'fix', text: i.fix }))),
      t.strengths?.length ? h('p', { class: 'note', text: '做得好的：' + t.strengths.join(' ') }) : null,
      t.transcript ? h('details', {}, h('summary', { class: 'note', text: '识别出的文字' }), h('p', { class: 'note', text: t.transcript })) : null));
  }
  return takes;
}

function show(next) {
  source = next;
  const player = $('player');
  if (player) {
    if (player.getAttribute('src') !== next.url) { player.src = next.url; player.load(); }
    player.play().catch(() => {});
  }
  renderDetail(false);
}

async function save(shot, fields) {
  try { await command('update_shot', { shot_id: shot.id, ...fields }); toast('已保存'); }
  catch (e) { toast(e.message); }
}
async function run(name, args, done) {
  try { const r = await command(name, args); if (done) toast(done); return r; }
  catch (e) { toast(e.message); throw e; }
}

$('title').addEventListener('change', e => run('update_title', { title: e.target.value }, '已保存').catch(() => {}));
$('plans').addEventListener('change', e => { selected = null; run('open_plan', { tour_id: e.target.value }).catch(() => {}); });
$('next').addEventListener('click', () => state?.current_shot && run('record', { shot_id: state.current_shot }, '在提词窗里开始').catch(() => {}));

async function poll() {
  try { apply(await getStatus()); } catch (e) { if (!state) $('detail').replaceChildren(h('p', { class: 'muted', text: '打不开录制计划：' + e.message })); }
  const busy = state?.recording && state.recording.phase !== 'idle';
  setTimeout(poll, document.hidden ? 6000 : busy ? 700 : 2000);
}
poll();

// ---------- agent tools (WebMCP + window.neoRecordingPlan) ----------

function brief(s) {
  const f = footageOf(s);
  return { index: s.index, id: s.id, title: s.title, kind: s.kind, priority: s.priority ?? null, status: s.status,
    has_existing_footage: Boolean(f), existing_status: f?.status ?? null, take_count: s.takes?.length || 0,
    latest_score: s.takes?.[0]?.score ?? null, latest_verdict: s.takes?.[0]?.verdict ?? null };
}
function context() {
  if (!state || state.state === 'idle') return { open: false, plans: state?.plans || [] };
  const shot = currentShot();
  const player = $('player');
  return {
    open: true, tour_id: state.tour_id, title: state.title, state: state.state, language: state.language,
    folder: state.folder, plan_path: state.plan_path,
    progress: { shots: state.shots.length, kept: state.kept, using_existing: state.using_existing, skipped: state.skipped, next_shot: state.current_shot },
    recording: state.recording,
    selected_shot: shot && {
      ...brief(shot), instruction: shot.instruction ?? null, script: shot.script, actions: shot.actions, setup: shot.setup ?? null,
      target_duration_s: shot.target_duration_s ?? null, decision: shot.decision ?? null,
      existing: (shot.existing || []).map(e => ({ capture_id: e.capture_id, status: e.status, produced_on: e.produced_on, duration_s: e.duration_s,
        note: e.note, markcut_path: e.markcut_path, preview_path: e.preview_path, video_path: e.video_path })),
      takes: (shot.takes || []).map(t => ({ take: t.take, duration_s: t.duration_s, verdict: t.verdict, score: t.score, summary: t.summary,
        issues: t.issues, strengths: t.strengths, kept: t.kept, transcript: t.transcript, files: t.files })),
    },
    player: player && source ? { source: source.kind, take: source.take ?? null, time_s: player.currentTime,
      duration_s: Number.isFinite(player.duration) ? player.duration : null, playing: !player.paused } : null,
  };
}
const need = (args, key) => { if (args?.[key] === undefined || args[key] === null || args[key] === '') throw Error(`${key} is required`); return args[key]; };
const shotArg = args => { const id = need(args, 'shot_id'); if (!shotOf(id)) throw Error('Unknown shot_id'); return id; };
async function playerReady() { const p = $('player'); if (!p) throw Error('Nothing to play for this shot'); return p; }

const api = Object.freeze({
  get_context: async () => context(),
  list_shots: async () => ({ tour_id: state?.tour_id ?? null, shots: (state?.shots || []).map(brief) }),
  select_shot: async args => { const id = shotArg(args); choose(id); return context(); },
  show_media: async args => {
    const shot = currentShot(); const kind = need(args, 'source'); const f = footageOf(shot);
    let next = null;
    if (kind === 'preview' && f?.preview_url) next = { kind, url: f.preview_url };
    if (kind === 'video' && f?.video_url) next = { kind, url: f.video_url };
    if (kind === 'take') { const t = (shot?.takes || []).find(x => x.take === Number(args.take)) || shot?.takes?.[0]; if (t) next = { kind, take: t.take, url: t.media[0] }; }
    if (!next) throw Error('That media is not available for the selected shot');
    show(next); return context().player;
  },
  seek: async args => { const p = await playerReady(); const s = Number(need(args, 'seconds')); if (!(s >= 0)) throw Error('seconds must be >= 0'); p.currentTime = s; return { time_s: p.currentTime }; },
  play: async () => { const p = await playerReady(); await p.play(); return { playing: true, time_s: p.currentTime }; },
  pause: async () => { const p = await playerReady(); p.pause(); return { playing: false, time_s: p.currentTime }; },
  update_shot: async args => {
    const id = shotArg(args); const fields = {};
    for (const k of ['title', 'kind', 'script', 'actions', 'setup', 'target_duration_s']) if (k in args) fields[k] = args[k];
    await command('update_shot', { shot_id: id, ...fields }); renderDetail(true); return brief(shotOf(id));
  },
  use_existing: async args => { const id = shotArg(args); await command('use_existing', { shot_id: id }); return brief(shotOf(id)); },
  keep_take: async args => { const id = shotArg(args); await command('keep', { shot_id: id, take: Number(need(args, 'take')) }); return brief(shotOf(id)); },
  skip_shot: async args => { const id = shotArg(args); await command('skip', { shot_id: id }); return brief(shotOf(id)); },
  reopen_shot: async args => { const id = shotArg(args); await command('reopen', { shot_id: id }); return brief(shotOf(id)); },
  record_shot: async args => { const id = shotArg(args); await command('record', { shot_id: id }); return { started: true, shot_id: id, note: 'Neo.app shows the prompt panel; the owner presses start there.' }; },
  reevaluate_take: async args => { const id = shotArg(args); await command('reevaluate', { shot_id: id, take: Number(need(args, 'take')) }); return context().selected_shot?.takes?.find(t => t.take === Number(args.take)) ?? null; },
});
window.neoRecordingPlan = api;

const obj = (properties = {}, required = []) => ({ type: 'object', properties, required, additionalProperties: false });
const str = d => ({ type: 'string', description: d });
const num = d => ({ type: 'number', description: d });
const read = { readOnlyHint: true, untrustedContentHint: true };
const act = { readOnlyHint: false, consequentialHint: false };
const TOOLS = [
  ['get_context', 'Read the open recording plan: progress, the selected shot (script, on-screen steps, existing automatic footage with local file paths, every take with verdict, score, issues and transcript), the player playhead and the live recording state.', obj(), read],
  ['list_shots', 'List every shot of the open recording plan with status, existing footage and latest score.', obj(), read],
  ['select_shot', 'Select a shot in the recording plan page.', obj({ shot_id: str('Shot ID') }, ['shot_id']), act],
  ['show_media', 'Show footage of the selected shot in the page player: preview (automatic edit with narration), video (automatic raw picture) or take (an owner take).', obj({ source: { type: 'string', enum: ['preview', 'video', 'take'] }, take: num('Take number for source take') }, ['source']), act],
  ['seek', 'Seek the page player to a time in seconds.', obj({ seconds: { type: 'number', minimum: 0 } }, ['seconds']), act],
  ['play', 'Play the page player.', obj(), act],
  ['pause', 'Pause the page player.', obj(), act],
  ['update_shot', 'Edit a shot: title, kind (screen, screen_camera, camera, voice), script (lines), actions (on-screen steps), setup, target_duration_s. Saved to plan.json.', obj({ shot_id: str('Shot ID'), title: str('Title'), kind: str('screen|screen_camera|camera|voice'), script: { type: ['string', 'array'], items: { type: 'string' } }, actions: { type: ['string', 'array'], items: { type: 'string' } }, setup: str('Preparation'), target_duration_s: num('Target seconds, 0 for none') }, ['shot_id']), act],
  ['use_existing', 'Mark that the existing automatic footage covers this shot, so no owner take is needed.', obj({ shot_id: str('Shot ID') }, ['shot_id']), act],
  ['keep_take', 'Choose one owner take as the take used for the shot.', obj({ shot_id: str('Shot ID'), take: num('Take number') }, ['shot_id', 'take']), act],
  ['skip_shot', 'Skip a shot.', obj({ shot_id: str('Shot ID') }, ['shot_id']), act],
  ['reopen_shot', 'Undo the decision on a shot (kept, skipped or existing).', obj({ shot_id: str('Shot ID') }, ['shot_id']), act],
  ['record_shot', 'Ask Neo.app to prepare a new owner take of a shot: it opens the native prompt panel, and the owner starts and stops the take there. Screen shots record the whole display and the microphone.', obj({ shot_id: str('Shot ID') }, ['shot_id']), { readOnlyHint: false, consequentialHint: true }],
  ['reevaluate_take', 'Transcribe an owner take again from its file and re-judge it.', obj({ shot_id: str('Shot ID'), take: num('Take number') }, ['shot_id', 'take']), act],
];

function registerWebMCP() {
  const mc = document.modelContext || navigator.modelContext;
  if (!mc?.registerTool) return false;
  for (const [name, description, inputSchema, annotations] of TOOLS) {
    try {
      const done = mc.registerTool({
        name: 'recording_plan_' + name, description, inputSchema, annotations,
        async execute(args) {
          try { return { content: [{ type: 'text', text: JSON.stringify(await api[name](args || {})) }] }; }
          catch (e) { return { isError: true, content: [{ type: 'text', text: String(e?.message || e) }] }; }
        },
      });
      if (done?.catch) done.catch(() => {});
    } catch { /* registration is best effort; window.neoRecordingPlan stays available */ }
  }
  return true;
}
if (!registerWebMCP()) {
  let tries = 0;
  const timer = setInterval(() => { if (registerWebMCP() || ++tries >= 20) clearInterval(timer); }, 500);
}
