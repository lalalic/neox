// Digital-human playground (数字人 Playground), a Neo 小程序 on the owner's
// Neo site. Neo.app does the native work (source files, starting and watching
// each method's command, run folders). This page is the workshop for the
// owner and for agents: every action here is also a WebMCP tool
// (digital_human_*), and window.neoDigitalHuman offers the same calls to
// browsers without native WebMCP (WebHelm JS).

import { parseGLB, viewer } from './model-viewer.mjs';

const API = '/digital-human/api/';
const HEADERS = { 'x-neo-digital-human': 'v1' };
const FAMILY = { lip_sync: '只改嘴型', regenerate: '重画画面', external: '外部服务', avatar_3d: '3D 重建与驱动' };
const STATUS = { running: ['进行中', ''], done: ['做好了', 'ok'], failed: ['失败', 'bad'], cancelled: ['已停止本机等待', ''], stopping: ['正在停止…', ''], interrupted: ['远端状态待核实', 'bad'] };
const DIMS = [['lip_sync', '口型'], ['realism', '自然度'], ['identity', '像不像你'], ['background', '背景'], ['overall', '总体']];
const DEFAULT_PROMPT = 'video1 里的人对着手机镜头自然地聊天，说话用 Audio 1 的声音，人物、穿着和背景都和 video1 一样，表情放松，头部有自然的小动作。';

let state = null;
let submitting = false;
let pendingStart = null;
const pendingStartKey = 'neo.digital-human.pending.v1';
try { pendingStart = JSON.parse(sessionStorage.getItem(pendingStartKey)); } catch {}
function retainStart(value) {
  pendingStart = value;
  try { value ? sessionStorage.setItem(pendingStartKey, JSON.stringify(value)) : sessionStorage.removeItem(pendingStartKey); } catch {}
}
const picked = new Set(); // runs ticked for the side-by-side view
const $ = id => document.getElementById(id);

function h(tag, attrs = {}, ...children) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (v === undefined || v === null || v === false) continue;
    if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else if (k === 'class') el.className = v;
    else if (k === 'text') el.textContent = v;
    else if (k === 'value') el.value = v;
    else el.setAttribute(k, v === true ? '' : String(v));
  }
  for (const c of children.flat(Infinity)) if (c !== null && c !== undefined && c !== false) el.append(c instanceof Node ? c : String(c));
  return el;
}
const usd = v => v === undefined || v === null ? '—' : v === 0 ? '免费' : `$${v < 0.1 ? v.toFixed(3) : v.toFixed(2)}`;
const mins = s => s === undefined || s === null ? '—' : s < 90 ? `${Math.round(s)} 秒` : `${(s / 60).toFixed(1)} 分钟`;
const secs = s => s === undefined || s === null ? '' : `${Number(s).toFixed(1)} 秒`;
function toast(text) { const t = $('toast'); t.textContent = text; t.hidden = false; clearTimeout(toast.t); toast.t = setTimeout(() => (t.hidden = true), 3200); }

async function getStatus() {
  const r = await fetch(API + 'status', { headers: HEADERS, credentials: 'same-origin', cache: 'no-store' });
  if (r.status === 401) { location.href = '/personal/login?return=%2Fdigital-human%2F'; throw Error('sign in required'); }
  if (!r.ok) throw Error(`status ${r.status}`);
  return r.json();
}
async function command(name, args = {}) {
  const r = await fetch(API + 'command', {
    method: 'POST', credentials: 'same-origin', cache: 'no-store',
    headers: { ...HEADERS, 'content-type': 'application/json' }, body: JSON.stringify({ command: name, args }),
  });
  const body = await r.json().catch(() => ({}));
  if (!r.ok) {
    const error = Error(body.error || `${name} failed (${r.status})`);
    error.httpStatus = r.status;
    throw error;
  }
  if (body.status) apply(body.status);
  return body;
}

const methodOf = id => state?.methods?.find(m => m.id === id) || null;
const sourceOf = id => state?.sources?.find(s => s.id === id) || null;
const runOf = id => state?.runs?.find(r => r.id === id) || null;

function estimate(method, videoID, voiceID) {
  if (!method) return null;
  const v = sourceOf(videoID), a = sourceOf(voiceID);
  const voice = a?.duration_s, video = v?.kind === 'image' ? 5 : v?.duration_s;
  if (!Number.isFinite(voice) || voice <= 0 || !Number.isFinite(video) || video <= 0) return null;
  let cost = method.free ? 0 : method.usd_per_output_second * (method.id === 'happywan-r2v' ? Math.max(2, Math.ceil(voice)) : voice);
  if (!method.free && method.usd_per_input_video_second) cost += method.usd_per_input_video_second * Math.min(video, method.input_video_billed_max_s ?? video);
  const wall = method.est_wall_fixed_s !== undefined || method.est_wall_s_per_output_s !== undefined
    ? (method.est_wall_fixed_s ?? 0) + (method.est_wall_s_per_output_s ?? 0) * voice : null;
  const costUSD = Math.round(cost * 1000) / 1000;
  // This is a suggested user-visible limit, not hidden authorization.
  const budgetUSD = method.provider === 'hf' ? Math.ceil(Math.max(.5, costUSD * 3) * 100) / 100 : costUSD;
  const sourceOver = method.provider.startsWith('worknode') && video > 60;
  const voiceOver = (method.max_voice_s && voice > method.max_voice_s) || voice > 120;
  return { cost_usd: costUSD, budget_usd: budgetUSD, wall_s: wall, voice_s: voice, over_limit: sourceOver || voiceOver, source_over_limit: sourceOver, voice_over_limit: voiceOver };
}

// MARK: rendering

function apply(next) {
  const first = !state;
  state = next;
  if (pendingStart && next.runs?.some(r => r.request_id === pendingStart.request_id)) retainStart(null);
  renderSummary();
  renderForm(first);
  renderMethods();
  renderSources();
  renderRuns();
}

function renderSummary() {
  const s = state.summary || {};
  const parts = [`${state.runs.length} 次运行，${s.done || 0} 次做好，${s.rated || 0} 次打了分`];
  const best = runOf(s.best_quality), value = runOf(s.best_value);
  if (best) parts.push(`效果最好：${best.method_name}（${best.score?.toFixed(1)} 分）`);
  if (value && value.id !== best?.id) parts.push(`最划算：${value.method_name}（每分钟 ${usd(value.usd_per_minute)}）`);
  if (state.storage_error) parts.push(state.storage_error);
  if (state.running) parts.push(`${state.running} 次在跑`);
  $('summary').textContent = parts.join(' · ');
}

function fill(select, items, label, keep) {
  const old = keep ?? select.value;
  select.replaceChildren(...items.map(i => h('option', { value: i.id, text: label(i) })));
  if (items.some(i => i.id === old)) select.value = old;
}

function renderForm(first) {
  const videos = state.sources.filter(s => s.kind === 'video' || s.kind === 'image');
  const voices = state.sources.filter(s => s.kind === 'voice');
  fill($('pick-video'), videos, s => `${s.label}${s.duration_s ? ` · ${secs(s.duration_s)}` : ''}`);
  fill($('pick-voice'), voices, s => `${s.label}${s.duration_s ? ` · ${secs(s.duration_s)}` : ''}`);
  fill($('pick-method'), state.methods.filter(m => m.runnable), m => m.name);
  for (const m of state.methods.filter(m => m.family === 'avatar_3d' && !m.runnable)) {
    $('pick-method').append(h('option', { value: m.id, text: m.name + '（仅导入）', disabled: true }));
  }
  const external = [...state.methods.filter(m => !m.runnable), ...state.methods.filter(m => m.runnable)];
  fill($('import-method'), external, m => m.name, first ? external[0]?.id : undefined);
  if (first && !$('prompt').value) $('prompt').value = DEFAULT_PROMPT;
  updateEstimate();
}

function updateEstimate() {
  const m = methodOf($('pick-method').value);
  $('prompt-box').hidden = !m?.needs?.includes('prompt');
  const e = estimate(m, $('pick-video').value, $('pick-voice').value);
  if (state.storage_error) {
    $('estimate').textContent=state.storage_error; $('start').disabled=true; return;
  }
  if (pendingStart) {
    $('estimate').textContent = '上次提交尚未确认，请重试同一份提交；不会再次生成已接收的任务。';
    $('start').textContent = '确认上次提交';
    $('start').disabled = submitting;
    return;
  }
  if (!m || !e || !m.runnable) { $('estimate').textContent = '请选有效视频和声音（已识别时长）。'; $('start').disabled = true; return; }
  const bits = [`估计花费 ${usd(e.cost_usd)}`];
  if (m.provider === 'hf') bits.push(`本次需确认最高预算 ${usd(e.budget_usd)}`);
  if (e.wall_s) bits.push(`约 ${mins(e.wall_s)}`);
  bits.push(m.runs_on);
  if (e.voice_over_limit) bits.push(`声音超过一次 ${Math.min(m.max_voice_s ?? 120,120)} 秒的上限`);
  if (e.source_over_limit) bits.push('Worknode 原参考视频须不超过 60 秒');
  if (m.note) bits.push(m.note);
  $('estimate').textContent = bits.join(' · ');
  $('start').disabled = submitting || e.over_limit || !$('pick-video').value || !$('pick-voice').value;
  $('start').textContent = e.cost_usd > 0 ? `开跑（约 ${usd(e.cost_usd)}）` : '开跑';
}

function renderMethods() {
  const videoID = $('pick-video').value, voiceID = $('pick-voice').value, current = $('pick-method').value;
  const head = h('tr', {}, ['方案', '做法', '在哪跑', '价格', '这次估算', '背景', '优点', '缺点', ''].map(t => h('th', { text: t })));
  const rows = state.methods.map(m => {
    const e = estimate(m, videoID, voiceID);
    const price = m.free ? '免费' : `每分钟约 $${(m.usd_per_output_second * 60).toFixed(2)}${m.runnable ? '' : '（参考价）'}`;
    const thisRun = m.runnable && e ? `${usd(e.cost_usd)}${e.wall_s ? ` · 约 ${mins(e.wall_s)}` : ''}${e.over_limit ? ' · 素材超出限制' : ''}` : '—';
    return h('tr', { class: m.id === current ? 'picked' : '' },
      h('td', { class: 'name', text: m.name }),
      h('td', {}, h('span', { class: `badge ${m.family}`, text: FAMILY[m.family] || m.family })),
      h('td', { text: m.runs_on }),
      h('td', { class: 'num', text: price }),
      h('td', { class: 'num', text: thisRun }),
      h('td', { class: 'num', text: m.keeps_background ? '保留原背景' : '会重画' }),
      h('td', {}, h('ul', { class: 'pros' }, m.pros.map(t => h('li', { text: t })))),
      h('td', {}, h('ul', { class: 'cons' }, m.cons.map(t => h('li', { text: t })))),
      h('td', {}, m.runnable
        ? h('button', { onclick: () => { $('pick-method').value = m.id; updateEstimate(); renderMethods(); toast(`顶部已选「${m.name}」`); }, text: '选这个' })
        : h('button', { onclick: () => { $('import-method').value = m.id; showTab('import'); }, text: '导入结果' })));
  });
  $('methods').replaceChildren(h('thead', {}, head), h('tbody', {}, rows));
}

const activeModelViewers = new Map();
function modelPreview(source) {
  const panel = h('div', { class: 'model-preview' });
  const canvas = h('canvas', { 'aria-label': '3D 模型', hidden: true });
  const yaw = h('input', {type:'range', min:-180, max:180, value:0, 'aria-label':'旋转模型', hidden:true});
  const detail = h('span',{class:'note', text:'GLB · 可旋转查看'});
  const button = h('button',{text:'查看 3D 模型', onclick: async () => {
    button.disabled = true;
    try {
      const response = await fetch(source.media_url, {credentials:'same-origin',cache:'no-store'});
      if (!response.ok || response.headers.get('content-type')?.split(';')[0] !== 'model/gltf-binary') throw Error('模型读取失败');
      const buffer = await response.arrayBuffer();
      if (buffer.byteLength > 24*1024*1024) throw Error('模型太大');
      const asset = parseGLB(buffer);
      if (!panel.isConnected) return;
      const render = await viewer(asset,{canvas,yaw,still:true});
      if (!panel.isConnected) {render.dispose();return;}
      activeModelViewers.set(source.id,render);
      canvas.hidden = yaw.hidden = false;
      detail.textContent = `${asset.vertices.toLocaleString()} 顶点 · ${asset.triangles.toLocaleString()} 三角面 · 拖动或滑动旋转`;
      button.hidden = true;
    } catch(e) {detail.textContent = String(e.message || e); button.disabled = false;}
  }});
  panel.append(button,canvas,yaw,detail); return panel;
}
function renderSources() {
  const key = JSON.stringify(state.sources);
  if ($('sources').dataset.key === key) return;
  $('sources').dataset.key = key;
  for (const render of activeModelViewers.values()) render.dispose();
  activeModelViewers.clear();
  $('sources').replaceChildren(...(state.sources.length ? state.sources.map(s => h('div', { class: 'source' },
    h('div', { class: 'head' }, h('b', { text: s.label }),
      h('span', { class: 'badge', text: `${s.kind === 'voice' ? '声音' : s.kind === 'image' ? '照片' : s.kind === 'model' ? '3D 模型' : '视频'}${s.duration_s ? ' ' + secs(s.duration_s) : ''}` })),
    s.kind === 'voice' ? h('audio', { controls: true, preload: 'none', src: s.media_url })
      : s.kind === 'image' ? h('img', { src: s.media_url, alt: s.label })
      : s.kind === 'model' ? modelPreview(s)
      : h('video', { controls: true, preload: 'metadata', playsinline: true, src: s.media_url }),
    s.note ? h('div', { class: 'note', text: s.note }) : null,
    h('div', { class: 'path', text: s.path }),
    h('div', { class: 'row' },
      h('button', { onclick: () => act(() => command('reveal', { source_id: s.id })), text: '在 Finder 显示' }),
      h('button', { class: 'danger', title: '从 Playground 拿掉（文件不动）', onclick: () => act(() => api.remove_source({ source_id: s.id })), text: '拿掉' })),
  )) : [h('p', { class: 'muted', text: '还没有素材。' })]));
}

function stars(run) {
  return h('div', { class: 'stars' }, DIMS.map(([key, label]) => [
    h('span', { class: 'muted', text: label }),
    h('span', { class: 'pick' }, [1, 2, 3, 4, 5].map(n => h('button', {
      class: run.ratings?.[key] === n ? 'on' : '', title: `${label} ${n} 分`,
      onclick: () => act(() => api.rate_run({ run_id: run.id, [key]: run.ratings?.[key] === n ? null : n })), text: n,
    }))),
  ]));
}

function runCard(run) {
  const [label, tone] = STATUS[run.status] || [run.status, ''];
  const best = state.summary?.best_quality === run.id, value = state.summary?.best_value === run.id;
  const norm = run.normalized_input;
  const bytes = n => n >= 1e6 ? `${(n/1e6).toFixed(2)} MB` : `${Math.round(n/1000)} KB`;
  const facts = [
    ['用时', ['running', 'stopping'].includes(run.status) ? `已跑 ${mins(run.elapsed_s)}` : mins(run.wall_s)],
    run.gpu_s ? ['GPU', mins(run.gpu_s)] : null,
    ['花费', `${usd(run.cost_usd)}${run.cost_note ? `（${run.cost_note}）` : ''}`],
    run.estimated_usd != null ? ['预计费用', usd(run.estimated_usd)] : null,
    run.budget_usd != null ? ['确认预算', usd(run.budget_usd)] : null,
    run.usd_per_minute !== undefined ? ['每分钟', usd(run.usd_per_minute)] : null,
    run.output_duration_s ? ['时长', secs(run.output_duration_s)] : null,
    norm ? ['标准化', `${norm.width}×${norm.height} · 25fps · H.264 ${bytes(norm.original_video_bytes)} → ${bytes(norm.video_bytes)} · MP3 ${bytes(norm.original_voice_bytes)} → ${bytes(norm.voice_bytes)}`] : null,
    ['素材', [sourceOf(run.video)?.label, sourceOf(run.voice)?.label].filter(Boolean).join(' + ') || '—'],
  ].filter(Boolean);
  const notes = h('input', { class: 'field', placeholder: '备注：哪里好、哪里假', value: run.notes || '' });
  notes.addEventListener('change', () => act(() => api.rate_run({ run_id: run.id, notes: notes.value })));
  return h('article', { class: `run${best ? ' best' : ''}`, 'data-run': run.id },
    h('div', { class: 'head' },
      h('label', { class: 'inline', title: '勾上几个一起并排播放' },
        h('input', { type: 'checkbox', checked: picked.has(run.id), disabled: run.status !== 'done', onchange: e => { e.target.checked ? picked.add(run.id) : picked.delete(run.id); $('compare').disabled = picked.size < 2; } })),
      h('span', { class: 'title', text: run.method_name }),
      h('span', { class: 'badges' },
        best ? h('span', { class: 'badge ok', text: '效果最好' }) : null,
        value ? h('span', { class: 'badge ok', text: '最划算' }) : null,
        h('span', { class: `badge ${tone}`, text: label }))),
    run.media_url ? h('video', { controls: true, preload: 'metadata', playsinline: true, src: run.media_url }) : null,
    run.error ? h('div', { class: 'error', text: run.error }) : null,
    h('dl', { class: 'facts' }, facts.map(([k, v]) => h('div', { class: ['素材','标准化'].includes(k) ? 'wide' : '' }, h('dt', { text: k }), h('dd', { text: v })))),
    run.status === 'done' ? stars(run) : null,
    run.status === 'done' ? notes : null,
    h('div', { class: 'actions' },
      run.status === 'running' ? h('button', { class: 'danger', onclick: () => {
        if (confirm('停止本机等待？已提交的远端任务可能继续执行或计费；停止后请核对提供方状态。')) act(() => api.cancel_run({ run_id: run.id }));
      }, text: run.method === 'videoretalk-bailian' ? '停止等待' : '停止' }) : null,
      run.can_resume ? h('button', { onclick: () => act(() => api.resume_run({ run_id: run.id })), text: '恢复取回（不重新生成）' }) : null,
      run.imported ? null : h('button', { onclick: () => showLog(run.id), text: '日志' }),
      h('button', { onclick: () => act(() => command('reveal', { run_id: run.id })), text: '在 Finder 显示' }),
      !['running', 'stopping'].includes(run.status) ? h('button', { class: 'danger', onclick: () => { if (confirm(`删掉「${run.method_name}」这次运行？它的运行文件夹会移到废纸篓，导入的文件不动；删除回执不代表远端停止或退款。`)) act(() => api.delete_run({ run_id: run.id })); }, text: '删除' }) : null));
}

function renderRuns(force) {
  for (const id of [...picked]) if (runOf(id)?.status !== 'done') picked.delete(id);
  $('compare').disabled = picked.size < 2;
  const list = comparing.length ? comparing.map(runOf).filter(Boolean) : state.runs.filter(r => !$('only-done').checked || r.status === 'done');
  // Keep players that are playing: replace only the cards that changed.
  const box = $('runs');
  const playing = new Set([...box.querySelectorAll('video')].filter(v => !v.paused).map(v => v.closest('[data-run]')?.dataset.run));
  const old = new Map([...box.children].map(el => [el.dataset.run, el]));
  const cards = list.map(run => {
    const key = JSON.stringify(run) + (state.summary?.best_quality === run.id) + (state.summary?.best_value === run.id);
    const el = old.get(run.id);
    if (el && ((!force && el.dataset.key === key) || (playing.has(run.id) && run.status === 'done') || (force && el.dataset.key === key))) return el;
    const card = runCard(run); card.dataset.key = key; return card;
  });
  box.replaceChildren(...(cards.length ? cards : [h('p', { class: 'muted', text: '还没有运行。选好视频、声音和方案，点开跑。' })]));
}

// Side by side reuses the result cards' own players (no extra streams): the
// board shows only the compared cards, and one bar plays them in sync.
let comparing = [];
const compareVideos = () => comparing.map(id => document.querySelector(`#runs [data-run="${id}"] video`)).filter(Boolean);
async function playCompare() {
  const vs = compareVideos(); if (vs.length < 2) throw Error('Nothing is being compared');
  vs.forEach((v, i) => { v.pause(); v.muted = i > 0; v.currentTime = 0; });
  vs.forEach(v => { const p = v.play(); if (p?.catch) p.catch(() => {}); });
  return { playing: vs.length };
}
function closeCompare() {
  comparing = []; $('compare-view').hidden = true; $('compare-view').replaceChildren();
  $('runs').classList.remove('comparing'); renderRuns(true);
}
function openCompare(ids) {
  const runs = ids.map(runOf).filter(r => r?.status === 'done');
  if (runs.length < 2) throw Error('要至少两个做好的结果');
  comparing = runs.map(r => r.id);
  $('runs').classList.add('comparing');
  renderRuns(true);
  $('compare-view').replaceChildren(h('div', { class: 'row cmp-bar' },
    h('button', { class: 'primary', onclick: () => act(playCompare), text: '从头一起播' }),
    h('button', { onclick: () => compareVideos().forEach(v => v.pause()), text: '暂停' }),
    h('span', { class: 'note grow', text: `正在并排看 ${runs.length} 个结果，只有第一个出声。` }),
    h('button', { onclick: closeCompare, text: '看全部结果' })));
  $('compare-view').hidden = false;
  return { comparing };
}

async function showLog(id) {
  const body = await command('read_log', { run_id: id }).catch(e => ({ log: String(e.message) }));
  $('log-text').textContent = body.log || '（没有日志）';
  $('log-dialog').showModal();
}

async function act(fn) { try { return await fn(); } catch (e) { toast(e.message); } }

// MARK: the same calls for the page and for agents

const need = (args, key) => { if (args?.[key] === undefined || args[key] === null || args[key] === '') throw Error(`${key} is required`); return args[key]; };
const brief = r => r && ({ id: r.id, method: r.method, method_name: r.method_name, status: r.status, video: r.video, voice: r.voice,
  wall_s: r.wall_s ?? null, gpu_s: r.gpu_s ?? null, estimated_usd: r.estimated_usd ?? null, budget_usd: r.budget_usd ?? null, cost_usd: r.cost_usd ?? null, cost_note: r.cost_note ?? null, usd_per_minute: r.usd_per_minute ?? null,
  output_duration_s: r.output_duration_s ?? null, output_path: r.output_path, ratings: r.ratings, score: r.score ?? null, notes: r.notes ?? null, error: r.error ?? null,
  elapsed_s: r.elapsed_s ?? null, imported: r.imported, normalized_input: r.normalized_input ?? null });

const api = Object.freeze({
  get_state: async () => ({
    folder: state.folder, summary: state.summary, running: state.running,
    sources: state.sources.map(s => ({ id: s.id, kind: s.kind, label: s.label, path: s.path, duration_s: s.duration_s ?? null })),
    runs: state.runs.map(brief),
    form: { video: $('pick-video').value, voice: $('pick-voice').value, method: $('pick-method').value },
    comparing: compareVideos().map((v, i) => ({ run_id: comparing[i], time_s: v.currentTime, playing: !v.paused, muted: v.muted })),
  }),
  list_methods: async args => state.methods.map(m => ({ ...m, estimate: estimate(m, args?.video ?? $('pick-video').value, args?.voice ?? $('pick-voice').value) })),
  add_source: async args => { const b = await command('add_source', { path: need(args, 'path'), kind: args.kind, label: args.label, note: args.note }); return sourceOf(b.source); },
  remove_source: async args => { await command('remove_source', { source_id: need(args, 'source_id') }); return { removed: args.source_id }; },
  start_run: async args => {
    const m = methodOf(need(args, 'method')); if (!m) throw Error('Unknown method');
    const e = estimate(m, need(args, 'video'), need(args, 'voice'));
    const b = await command('start_run', { method: m.id, video: args.video, voice: args.voice, prompt: args.prompt ?? (m.needs.includes('prompt') ? DEFAULT_PROMPT : ''), confirm_cost_usd: args.confirm_cost_usd ?? 0, request_id: args.request_id ?? crypto.randomUUID() });
    return { ...brief(b.status?.runs?.find(r => r.id === b.run)), id: b.run, estimate: e };
  },
  cancel_run: async args => { await command('cancel_run', { run_id: need(args, 'run_id') }); return brief(runOf(args.run_id)); },
  resume_run: async args => { await command('resume_run', { run_id: need(args, 'run_id') }); return brief(runOf(args.run_id)); },
  import_result: async args => {
    const b = await command('import_result', { path: need(args, 'path'), method: args.method, label: args.label, video: args.video, voice: args.voice, cost_usd: args.cost_usd, wall_s: args.wall_s, notes: args.notes });
    return brief(runOf(b.run));
  },
  rate_run: async args => {
    const id = need(args, 'run_id'); const fields = { run_id: id };
    for (const [k] of DIMS) if (k in args) fields[k] = args[k];
    if ('notes' in args) fields.notes = args.notes ?? '';
    await command('rate_run', fields); return brief(runOf(id));
  },
  delete_run: async args => { await command('delete_run', { run_id: need(args, 'run_id') }); return { deleted: args.run_id }; },
  read_log: async args => (await command('read_log', { run_id: need(args, 'run_id') })).log,
  show_tab: async args => showTab(need(args, 'tab')),
  compare: async args => { const ids = need(args, 'run_ids'); showTab('results'); picked.clear(); ids.forEach(i => picked.add(i)); renderRuns(); return openCompare(ids); },
  play_compare: async () => playCompare(),
});
window.neoDigitalHuman = api;

// MARK: tabs

const TABS = ['results', 'methods', 'sources', 'import'];
function showTab(name) {
  if (!TABS.includes(name)) throw Error(`tab is one of ${TABS.join(', ')}`);
  for (const t of TABS) $('tab-' + t).hidden = t !== name;
  for (const b of document.querySelectorAll('#tabs button')) b.classList.toggle('on', b.dataset.tab === name);
  return { tab: name };
}
for (const b of document.querySelectorAll('#tabs button')) b.addEventListener('click', () => showTab(b.dataset.tab));

// MARK: page events

for (const id of ['pick-video', 'pick-voice', 'pick-method']) $(id).addEventListener('change', () => { updateEstimate(); renderMethods(); });
$('only-done').addEventListener('change', renderRuns);
$('compare').addEventListener('click', () => act(() => openCompare([...picked])));
$('log-close').addEventListener('click', () => $('log-dialog').close());
$('add-source').addEventListener('click', () => act(async () => { await api.add_source({ path: $('source-path').value.trim() }); $('source-path').value = ''; toast('加好了'); }));
$('import').addEventListener('click', () => act(async () => {
  const cost = $('import-cost').value.trim(), wall = $('import-wall').value.trim();
  await api.import_result({ path: $('import-path').value.trim(), method: $('import-method').value, label: $('import-label').value.trim() || undefined, video: $('pick-video').value, voice: $('pick-voice').value,
    cost_usd: cost ? Number(cost) : undefined, wall_s: wall ? Number(wall) * 60 : undefined, notes: $('import-notes').value.trim() || undefined });
  for (const id of ['import-path', 'import-label', 'import-cost', 'import-wall', 'import-notes']) $(id).value = '';
  showTab('results');
  toast('导入好了，可以打分');
}));
$('start').addEventListener('click', () => act(async () => {
  if (submitting) return;
  const m = methodOf($('pick-method').value);
  let args = pendingStart;
  if (!args) {
    const e = estimate(m, $('pick-video').value, $('pick-voice').value);
    if (!e || e.over_limit) throw Error('素材时长无效或超出方案范围。');
    const spend = e.cost_usd > 0;
    const detail = spend ? `估计花 ${usd(e.cost_usd)}。${m.provider === 'hf' ? `最高预算 ${usd(e.budget_usd)}（含排队和清理余量）。` : '实际服务账单可能受价格及计量规则影响。'}` : '';
    if (!confirm(`用「${m.name}」跑一次？${detail} 素材会传至 ${m.runs_on}。`)) return;
    args = { request_id: crypto.randomUUID(), method: m.id, video: $('pick-video').value, voice: $('pick-voice').value, prompt: $('prompt').value, confirm_cost_usd: e.budget_usd };
    retainStart(args);
  }
  submitting = true; updateEstimate();
  try {
    await command('start_run', args);
    retainStart(null);
    showTab('results');
    toast('已接收，结果会出现在结果里');
  } catch (e) {
    // Definitive validation refusals do not admit a run. A lost HTTP
    // response is ambiguous, so keep the exact ID and original arguments.
    if (e.httpStatus >= 400 && e.httpStatus < 500 && e.httpStatus !== 408) retainStart(null);
    throw e;
  } finally { submitting = false; updateEstimate(); }
}));

// MARK: WebMCP

const obj = (properties = {}, required = []) => ({ type: 'object', properties, required, additionalProperties: false });
const str = d => ({ type: 'string', description: d });
const num = d => ({ type: 'number', description: d });
const score = d => ({ type: ['integer', 'null'], minimum: 1, maximum: 5, description: d });
const read = { readOnlyHint: true, untrustedContentHint: true };
const act_ = { readOnlyHint: false, consequentialHint: false };
const big = { readOnlyHint: false, consequentialHint: true };
const TOOLS = [
  ['get_state', 'Read the digital-human playground: sources (your footage and voices with local paths and durations), every run (method, status, wall time, GPU time, cost, USD per output minute, ratings 1-5 for lip sync, realism, identity, background and overall, notes, error), the best-quality and best-value picks, the run form and the side-by-side view.', obj(), read],
  ['list_methods', 'List the talking-head methods with family (lip_sync keeps the original frames, regenerate redraws the picture, external is imported), where they run, price, limits, pros and cons, and the estimate for a video and voice (defaults to the ones picked in the page).', obj({ video: str('Source id of the video'), voice: str('Source id of the voice') }), read],
  ['add_source', 'Add a video, voice, image or GLB model file on this Mac to the playground by its full path.', obj({ path: str('Full path on this Mac'), kind: { type: 'string', enum: ['video', 'voice', 'image', 'model'] }, label: str('Short name'), note: str('Note') }, ['path']), act_],
  ['remove_source', 'Take a source off the playground (the file stays).', obj({ source_id: str('Source id') }, ['source_id']), act_],
  ['start_run', 'Start a runnable method on a video and voice. It uploads the footage to that method\'s service; a paid method spends money: pass confirm_cost_usd at least the budget_usd from list_methods (especially HF), after the owner agreed to that exact ceiling. Use the same request_id UUID for retries after lost responses. Kaggle runs one at a time and puts the footage in a private Kaggle dataset.', obj({ method: str('Method id'), video: str('Source id of the video'), voice: str('Source id of the voice'), prompt: str('Scene description for regenerate methods (video1 is the video, Audio 1 the voice)'), confirm_cost_usd: num('USD budget the owner explicitly confirmed'), request_id: str('Stable UUID for this submission; reuse on retry') }, ['method', 'video', 'voice']), big],
  ['cancel_run', 'Request stop of local processing; provider cancellation and billing are not guaranteed.', obj({ run_id: str('Run id') }, ['run_id']), act_],
  ['resume_run', 'Query and download an exact resumable VideoRetalk or Worknode task; never submit or upload again.', obj({ run_id: str('Run id') }, ['run_id']), act_],
  ['import_result', 'Import a finished video made elsewhere (HeyGen, Kling, Seedance, Muse, …) by its full path on this Mac, so it can be rated beside the others.', obj({ path: str('Full path'), method: str('Method id it came from'), label: str('Name'), video: str('Source id of the video used'), voice: str('Source id of the voice used'), cost_usd: num('What it cost'), wall_s: num('How long it took in seconds'), notes: str('Notes') }, ['path']), act_],
  ['rate_run', 'Rate a finished run 1-5 (null clears) on lip_sync, realism, identity, background, overall, and set notes.', obj({ run_id: str('Run id'), lip_sync: score('口型'), realism: score('自然度'), identity: score('像不像本人'), background: score('背景'), overall: score('总体'), notes: str('Notes') }, ['run_id']), act_],
  ['delete_run', 'Delete a run from the playground; its run folder goes to the Trash (an imported file stays).', obj({ run_id: str('Run id') }, ['run_id']), big],
  ['read_log', 'Read the last part of a run\'s log.', obj({ run_id: str('Run id') }, ['run_id']), read],
  ['show_tab', 'Show a tab of the page: results, methods (comparison table), sources or import.', obj({ tab: { type: 'string', enum: ['results', 'methods', 'sources', 'import'] } }, ['tab']), act_],
  ['compare', 'Show two or more finished runs side by side in the page.', obj({ run_ids: { type: 'array', items: { type: 'string' }, minItems: 2 } }, ['run_ids']), act_],
  ['play_compare', 'Play the side-by-side view from the start, in sync.', obj(), act_],
];

function registerWebMCP() {
  const mc = document.modelContext || navigator.modelContext;
  if (!mc?.registerTool) return false;
  for (const [name, description, inputSchema, annotations] of TOOLS) {
    try {
      const done = mc.registerTool({
        name: 'digital_human_' + name, description, inputSchema, annotations,
        async execute(args) {
          try { return { content: [{ type: 'text', text: JSON.stringify(await api[name](args || {})) }] }; }
          catch (e) { return { isError: true, content: [{ type: 'text', text: String(e?.message || e) }] }; }
        },
      });
      if (done?.catch) done.catch(() => {});
    } catch { /* best effort; window.neoDigitalHuman stays available */ }
  }
  return true;
}
if (!registerWebMCP()) {
  let tries = 0;
  const timer = setInterval(() => { if (registerWebMCP() || ++tries >= 20) clearInterval(timer); }, 500);
}

// MARK: live state by polling: fast while something runs, slow when hidden

async function tick() {
  try { apply(await getStatus()); } catch (e) { if (!state) $('summary').textContent = `打不开：${e.message}`; }
  const delay = document.hidden ? 30000 : state?.running ? 4000 : 15000;
  setTimeout(tick, delay);
}
tick();
