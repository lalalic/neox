/** Turns the phone's raw, on-device measurements of one 口播 take into a
 * scored delivery report. Native code only measures (speech segments,
 * loudness, pitch, face samples); every judgement and threshold lives here so
 * it can be tuned by signed OTA without a new app build. */
import {PACE, type PracticeLanguage, type SpeakingPlan} from './plan.ts';

export type SpeechSegment = {t: number; d: number; text: string; conf: number};
export type FaceSample = {t: number; present: boolean; cx: number; cy: number; h: number; yaw: number | null; roll: number | null};
export type Measurement = {
  attemptId: string;
  language: PracticeLanguage;
  durationSec: number;
  segments: SpeechSegment[];
  /** dBFS per 0.5 s window. */
  loudness: number[];
  /** Fundamental frequency in Hz per 0.1 s frame; 0 when unvoiced. */
  pitch: number[];
  /** One sample per 0.5 s; empty when the camera was not used. */
  faces: FaceSample[];
  onDevice: boolean;
  /** Why speech recognition produced nothing, when the phone knows. */
  speechError?: string;
};

export type DimensionKey = 'content' | 'pace' | 'fluency' | 'voice' | 'camera';
export type Dimension = {key: DimensionKey; label: string; score: number | null; detail: string};
export type Issue = {dimension: DimensionKey; severity: number; text: string; drill: string};

export type PracticeReport = {
  attemptId: string;
  transcript: string;
  overall: number;
  dimensions: Dimension[];
  strengths: string[];
  issues: Issue[];
  metrics: {
    speakingSec: number; durationSec: number; units: number; pace: number; paceUnit: string;
    paceSpread: number | null; startDelay: number; longPauses: number;
    fillers: {word: string; count: number}[]; fillersPerMin: number;
    loudnessDb: number | null; endingDropDb: number | null; pitchRangeSemitones: number | null;
    facePresent: number | null; facingCamera: number | null; centered: number | null;
    coverage: {point: string; covered: boolean}[];
  };
};

/** Pure interjections are always fillers. Habit words are real words that only
 * become a problem when they recur (counted when above HABIT_PER_MIN). */
export const FILLERS: Record<PracticeLanguage, {interjections: string[]; habits: string[]}> = {
  zh: {interjections: ['嗯', '呃', '额', '哎'], habits: ['就是说', '那个', '就是', '然后', '这个', '对吧', '其实', '反正', '基本上']},
  en: {interjections: ['um', 'uh', 'er', 'erm', 'ah'], habits: ['you know', 'i mean', 'kind of', 'sort of', 'basically', 'actually', 'literally', 'like']},
};
export const HABIT_PER_MIN = 2;
const LONG_PAUSE_SEC = 1.5;

const clamp = (v: number, lo = 0, hi = 100) => Math.max(lo, Math.min(hi, v));
const round = (v: number, digits = 0) => {const f = 10 ** digits; return Math.round(v * f) / f;};
function quantile(values: number[], q: number): number {
  const s = [...values].sort((a, b) => a - b);
  if (!s.length) return NaN;
  const pos = (s.length - 1) * q, lo = Math.floor(pos), hi = Math.ceil(pos);
  return s[lo] + (s[hi] - s[lo]) * (pos - lo);
}

export function transcriptOf(segments: SpeechSegment[], language: PracticeLanguage): string {
  const parts = segments.map(s => s.text.trim()).filter(Boolean);
  return language === 'zh' ? parts.join('').replace(/\s+(?=[\u3400-\u9fff])|(?<=[\u3400-\u9fff])\s+/g, '') : parts.join(' ');
}

/** Spoken length: CJK characters plus Latin words (zh), or words (en). */
export function countUnits(text: string, language: PracticeLanguage): number {
  const latin = (text.match(/[A-Za-z0-9']+/g) ?? []).length;
  if (language === 'en') return latin;
  return (text.match(/[\u3400-\u9fff]/g) ?? []).length + latin;
}

export function countFillers(text: string, language: PracticeLanguage): {word: string; count: number; habit: boolean}[] {
  const {interjections, habits} = FILLERS[language];
  let rest = language === 'en' ? ` ${text.toLowerCase().replace(/[^a-z' ]+/g, ' ')} ` : text;
  const out: {word: string; count: number; habit: boolean}[] = [];
  // Longest first so “就是说” is not also counted as “就是”.
  const words = [...interjections.map(w => ({w, habit: false})), ...habits.map(w => ({w, habit: true}))]
    .sort((a, b) => b.w.length - a.w.length);
  for (const {w, habit} of words) {
    const needle = language === 'en' ? ` ${w} ` : w;
    let count = 0, at = rest.indexOf(needle);
    while (at >= 0) {
      count++;
      rest = rest.slice(0, at) + (language === 'en' ? ' § ' : '§') + rest.slice(at + needle.length);
      at = rest.indexOf(needle);
    }
    if (count) out.push({word: w, count, habit});
  }
  return out.sort((a, b) => b.count - a.count);
}

/** Live counters for the native recording overlay: data, not code. */
export function liveConfig(language: PracticeLanguage) {
  const p = PACE[language];
  return {fillers: [...FILLERS[language].interjections, ...FILLERS[language].habits], paceMin: p.min, paceMax: p.max, paceUnit: p.unit};
}

function overlap(point: string, transcript: string, language: PracticeLanguage): number {
  if (language === 'en') {
    const stop = new Set(['the', 'a', 'an', 'and', 'or', 'to', 'of', 'in', 'on', 'for', 'is', 'it', 'that', 'this', 'with', 'my', 'i', 'you', 'we']);
    const said = new Set(transcript.toLowerCase().match(/[a-z']+/g) ?? []);
    const want = (point.toLowerCase().match(/[a-z']+/g) ?? []).filter(w => !stop.has(w));
    return want.length ? want.filter(w => said.has(w)).length / want.length : 0;
  }
  const chars = (s: string) => Array.from(s.replace(/[^\u3400-\u9fffA-Za-z0-9]/g, ''));
  const p = chars(point), said = new Set<string>();
  const t = chars(transcript);
  for (let i = 0; i < t.length - 1; i++) said.add(t[i] + t[i + 1]);
  const grams: string[] = [];
  for (let i = 0; i < p.length - 1; i++) grams.push(p[i] + p[i + 1]);
  return grams.length ? grams.filter(g => said.has(g)).length / grams.length : 0;
}

function semitoneRange(pitch: number[]): number | null {
  const voiced = pitch.filter(hz => hz >= 60 && hz <= 500);
  if (voiced.length < 30) return null;
  const lo = quantile(voiced, 0.1), hi = quantile(voiced, 0.9);
  return round(12 * Math.log2(hi / lo), 1);
}

export function analyzeTake(m: Measurement, plan: SpeakingPlan): PracticeReport {
  const language = m.language === 'en' ? 'en' : 'zh';
  const pace = PACE[language];
  const segments = m.segments.filter(s => Number.isFinite(s.t) && Number.isFinite(s.d) && s.text.trim())
    .sort((a, b) => a.t - b.t);
  const transcript = transcriptOf(segments, language);
  const units = countUnits(transcript, language);
  const first = segments[0]?.t ?? 0;
  const last = segments.length ? segments[segments.length - 1].t + segments[segments.length - 1].d : 0;
  const speakingSec = Math.max(0, last - first);
  const minutes = Math.max(speakingSec, 1) / 60;
  const wpm = segments.length ? units / minutes : 0;

  // Pace spread: units per 10 s window, as coefficient of variation.
  const windows: number[] = [];
  for (const s of segments) {
    const i = Math.floor((s.t - first) / 10);
    windows[i] = (windows[i] ?? 0) + countUnits(s.text, language);
  }
  const full = windows.slice(0, Math.floor(speakingSec / 10)).map(v => v ?? 0);
  const mean = full.reduce((a, b) => a + b, 0) / (full.length || 1);
  const spread = full.length >= 3 && mean > 0
    ? round(Math.sqrt(full.reduce((a, b) => a + (b - mean) ** 2, 0) / full.length) / mean, 2) : null;

  let longPauses = 0;
  for (let i = 1; i < segments.length; i++) {
    if (segments[i].t - (segments[i - 1].t + segments[i - 1].d) >= LONG_PAUSE_SEC) longPauses++;
  }

  const fillersAll = countFillers(transcript, language);
  const counted = fillersAll.filter(f => !f.habit || f.count / minutes >= HABIT_PER_MIN);
  const fillerTotal = counted.reduce((a, f) => a + f.count, 0);
  const fillersPerMin = segments.length ? round(fillerTotal / minutes, 1) : 0;

  // Loudness while speaking: 0.5 s windows within the speaking span above -55 dBFS.
  const speech = m.loudness.map((db, i) => ({db, t: i * 0.5}))
    .filter(w => w.t >= first - 0.25 && w.t <= last + 0.25 && Number.isFinite(w.db) && w.db > -55);
  const loudnessDb = speech.length >= 4 ? round(quantile(speech.map(w => w.db), 0.5), 1) : null;
  let endingDropDb: number | null = null;
  if (speech.length >= 10) {
    const tail = speech.slice(Math.floor(speech.length * 0.8)).map(w => w.db);
    endingDropDb = round((loudnessDb ?? 0) - quantile(tail, 0.5), 1);
  }
  const pitchRange = semitoneRange(m.pitch);

  const faces = m.faces;
  const present = faces.filter(f => f.present);
  const facePresent = faces.length ? round(present.length / faces.length, 2) : null;
  const facing = present.filter(f => f.yaw === null || Math.abs(f.yaw) < 0.35);
  const facingCamera = present.length ? round(facing.length / present.length, 2) : null;
  const centeredN = present.filter(f => f.cx > 0.3 && f.cx < 0.7 && f.cy > 0.2 && f.cy < 0.65).length;
  const centered = present.length ? round(centeredN / present.length, 2) : null;
  const faceSize = present.length ? quantile(present.map(f => f.h), 0.5) : null;
  const tilted = present.length ? present.filter(f => f.roll !== null && Math.abs(f.roll) > 0.26).length / present.length : 0;

  const coverage = plan.points.map(point => ({point, covered: overlap(point, transcript, language) >= 0.35}));
  const target = plan.seconds;
  const durationFit = speakingSec > 0 ? clamp(100 - Math.abs(speakingSec - target) / target * 200) : 0;

  const issues: Issue[] = [];
  const zh = language === 'zh';
  const add = (dimension: DimensionKey, severity: number, text: string, drill: string) => issues.push({dimension, severity, text, drill});

  // Content
  const contentScore = !segments.length ? 0 : coverage.length
    ? round(coverage.filter(c => c.covered).length / coverage.length * 60 + durationFit * 0.4)
    : round(durationFit);
  const missed = coverage.filter(c => !c.covered).map(c => c.point);
  if (missed.length) add('content', 50 + missed.length * 5, `漏掉了要点：${missed.slice(0, 2).join('；')}`, '开拍前把每个要点压成一个关键词，按顺序在心里过一遍。');
  if (segments.length && speakingSec < target * 0.7) add('content', 55, `只说了 ${Math.round(speakingSec)} 秒，目标 ${target} 秒，内容偏单薄。`, '例子部分多给一个细节：时间、地点、一个数字。');
  if (speakingSec > target * 1.3) add('content', 45, `说了 ${Math.round(speakingSec)} 秒，超出目标 ${target} 秒。`, '删掉一个次要例子，只保留最有力的那个。');

  // Pace and per-minute rates are meaningless on a few seconds of speech.
  const enough = speakingSec >= 10;
  // Pace
  let paceScore: number | null = null;
  if (segments.length && enough) {
    const dev = wpm < pace.min ? (pace.min - wpm) / pace.min : wpm > pace.max ? (wpm - pace.max) / pace.max : 0;
    paceScore = round(clamp(100 - dev * 250 - (spread !== null && spread > 0.35 ? 10 : 0)));
    if (wpm > pace.max) add('pace', 40 + dev * 200, `语速偏快：${Math.round(wpm)} ${pace.unit}（建议 ${pace.min}–${pace.max}）。`, '每说完一句停半拍；重点词放慢念。');
    if (wpm < pace.min) add('pace', 40 + dev * 200, `语速偏慢：${Math.round(wpm)} ${pace.unit}（建议 ${pace.min}–${pace.max}）。`, '先把内容练熟，再用比聊天稍快一点的节奏说。');
    if (spread !== null && spread > 0.35) add('pace', 35, '节奏忽快忽慢，有的地方卡住、有的地方抢话。', '对着节拍器或心里数拍子先练一遍。');
  }

  // Fluency
  let fluencyScore: number | null = null;
  if (segments.length && enough) {
    const pausesPerMin = longPauses / minutes;
    fluencyScore = round(clamp(100 - fillersPerMin * 8 - pausesPerMin * 6 - (first > 3 ? 5 : 0)));
    if (fillersPerMin >= 2) {
      const top = counted.slice(0, 3).map(f => `“${f.word}”×${f.count}`).join('、');
      add('fluency', 40 + fillersPerMin * 6, `口头禅偏多（每分钟 ${fillersPerMin} 次）：${top}。`, '把口头禅换成闭嘴停半秒。先用同一个主题重拍一次，只盯这一项。');
    }
    if (pausesPerMin >= 3) add('fluency', 30 + pausesPerMin * 5, `长停顿 ${longPauses} 次（超过 ${LONG_PAUSE_SEC} 秒），听起来像在想词。`, '不要背稿，只记每段的一个关键词，用自己的话说。');
    if (first > 3) add('fluency', 25, `开拍后 ${round(first, 1)} 秒才开口。`, '倒数结束就直接说开场钩子，第一句要背熟。');
  }

  // Voice
  let voiceScore: number | null = null;
  if (loudnessDb !== null || pitchRange !== null) {
    let vol = 50, inton = 50;
    if (loudnessDb !== null) {
      vol = loudnessDb < -38 ? 15 : loudnessDb < -32 ? 35 : 50;
      if (loudnessDb < -32) add('voice', 45, '声音偏小，镜头前会显得没精神。', '比平时说话大一档，想象在对房间另一头的人说。');
      if (endingDropDb !== null && endingDropDb > 6) {vol -= 10; add('voice', 35, `结尾音量掉了 ${endingDropDb} dB，收尾没力气。`, '最后一句用最饱满的声音说完再停。');}
    }
    if (pitchRange !== null) {
      inton = pitchRange >= 6 ? 50 : round(pitchRange / 6 * 50);
      if (pitchRange < 4.5) add('voice', 45, `语调偏平（音高跨度约 ${pitchRange} 个半音），容易像在念稿。`, '每句挑一个重点词抬高音调，疑问句句尾上扬。');
    } else if (loudnessDb !== null) inton = vol;
    voiceScore = round(clamp(vol + inton));
  }

  // Camera
  let cameraScore: number | null = null;
  if (facePresent !== null) {
    const sizeOk = faceSize !== null && faceSize >= 0.15 && faceSize <= 0.55 ? 1 : 0;
    cameraScore = round(clamp(facePresent * 30 + (facingCamera ?? 0) * 40 + (centered ?? 0) * 20 + sizeOk * 10 - (tilted > 0.3 ? 5 : 0)));
    if (facePresent < 0.85) add('camera', 50, `有 ${Math.round((1 - facePresent) * 100)}% 的时间脸不在画面里。`, '开拍前固定手机，脸放在画面上三分之一。');
    if (facingCamera !== null && facingCamera < 0.75) add('camera', 45, `只有 ${Math.round(facingCamera * 100)}% 的时间正对镜头，经常转头或看旁边。`, '把要点贴在镜头旁边，眼睛始终回到镜头。');
    if (faceSize !== null && faceSize < 0.15) add('camera', 30, '离镜头太远，表情看不清。', '靠近一点，让脸大约占画面高度的四分之一到三分之一。');
    if (faceSize !== null && faceSize > 0.55) add('camera', 25, '离镜头太近，画面有压迫感。', '手机放远一点，露出肩膀。');
    if (centered !== null && centered < 0.6) add('camera', 25, '人在画面里偏在一边。', '调整手机位置，让脸居中。');
    if (tilted > 0.3) add('camera', 20, '头经常偏向一侧。', '拍之前放松肩膀，头摆正。');
  }

  const label: Record<DimensionKey, string> = {content: '内容', pace: '语速', fluency: '流畅', voice: '声音', camera: '镜头'};
  const weight: Record<DimensionKey, number> = {content: 0.2, pace: 0.15, fluency: 0.25, voice: 0.2, camera: 0.2};
  const dimensions: Dimension[] = [
    {key: 'content', label: label.content, score: contentScore,
      detail: coverage.length ? `要点 ${coverage.filter(c => c.covered).length}/${coverage.length} · ${Math.round(speakingSec)}/${target} 秒` : `${Math.round(speakingSec)}/${target} 秒`},
    {key: 'pace', label: label.pace, score: paceScore, detail: !segments.length ? '没有听到说话' : enough ? `${Math.round(wpm)} ${pace.unit}` : '说得太短，暂不评'},
    {key: 'fluency', label: label.fluency, score: fluencyScore, detail: `口头禅 ${fillerTotal} · 长停顿 ${longPauses}`},
    {key: 'voice', label: label.voice, score: voiceScore,
      detail: [loudnessDb !== null ? `${loudnessDb} dB` : '', pitchRange !== null ? `语调 ${pitchRange} 半音` : ''].filter(Boolean).join(' · ') || '数据不足'},
    {key: 'camera', label: label.camera, score: cameraScore,
      detail: facePresent === null ? '未录画面' : `在画面 ${Math.round(facePresent * 100)}% · 看镜头 ${Math.round((facingCamera ?? 0) * 100)}%`},
  ];
  const scored = dimensions.filter(d => d.score !== null);
  const totalWeight = scored.reduce((a, d) => a + weight[d.key], 0);
  const overall = totalWeight ? round(scored.reduce((a, d) => a + (d.score as number) * weight[d.key], 0) / totalWeight) : 0;
  if (!segments.length) issues.push(m.speechError
    ? {dimension: 'content', severity: 100, text: `没有转出文字：${m.speechError}。`, drill: '检查网络和“设置 › 隐私与安全 › 语音识别”，再拍一次。'}
    : {dimension: 'content', severity: 100, text: '没有识别到说话。', drill: '检查麦克风权限，靠近手机再拍一次。'});

  const strengths = scored.filter(d => (d.score as number) >= 85).map(d => `${d.label}不错（${d.detail}）`);
  return {
    attemptId: m.attemptId, transcript, overall, dimensions, strengths,
    issues: issues.sort((a, b) => b.severity - a.severity).slice(0, 4),
    metrics: {
      speakingSec: round(speakingSec, 1), durationSec: round(m.durationSec, 1), units, pace: Math.round(wpm), paceUnit: pace.unit,
      paceSpread: spread, startDelay: round(first, 1), longPauses,
      fillers: counted.map(({word, count}) => ({word, count})), fillersPerMin,
      loudnessDb, endingDropDb, pitchRangeSemitones: pitchRange, facePresent, facingCamera, centered, coverage,
    },
  };
}

/** Compact, private-data-light summary for the optional on-device AI coach
 * and for history. Bounded to the native bridge's 8 KB string limit. */
export function reportSummary(report: PracticeReport, plan: SpeakingPlan): string {
  const body = {
    topic: plan.topic, language: plan.language, targetSeconds: plan.seconds, overall: report.overall,
    dimensions: report.dimensions.map(d => ({k: d.key, s: d.score, d: d.detail})),
    issues: report.issues.map(i => i.text),
    transcript: Array.from(report.transcript).slice(0, 1500).join(''),
  };
  let json = JSON.stringify(body);
  while (json.length > 8000 && body.transcript.length > 0) {
    body.transcript = Array.from(body.transcript).slice(0, Math.floor(Array.from(body.transcript).length * 0.7)).join('');
    json = JSON.stringify(body);
  }
  return json;
}

export type HistoryEntry = {id: string; at: string; topic: string; overall: number; pace: number; fillersPerMin: number; seconds: number};

export function historyEntry(report: PracticeReport, plan: SpeakingPlan, at: Date): HistoryEntry {
  return {id: report.attemptId, at: at.toISOString(), topic: plan.topic, overall: report.overall,
    pace: report.metrics.pace, fillersPerMin: report.metrics.fillersPerMin, seconds: Math.round(report.metrics.speakingSec)};
}

export function parseHistory(value: unknown): HistoryEntry[] {
  if (!Array.isArray(value)) return [];
  return value.flatMap(raw => {
    if (!raw || typeof raw !== 'object') return [];
    const r = raw as Record<string, unknown>;
    if (typeof r.id !== 'string' || typeof r.at !== 'string' || typeof r.topic !== 'string' || typeof r.overall !== 'number') return [];
    return [{id: r.id, at: r.at, topic: r.topic, overall: r.overall,
      pace: typeof r.pace === 'number' ? r.pace : 0, fillersPerMin: typeof r.fillersPerMin === 'number' ? r.fillersPerMin : 0,
      seconds: typeof r.seconds === 'number' ? r.seconds : 0}];
  }).slice(0, 30);
}

/** Validates the measurement snapshot the native host passes as props. */
export function parseMeasurement(value: unknown): Measurement | null {
  if (!value || typeof value !== 'object') return null;
  const r = value as Record<string, unknown>;
  if (typeof r.attemptId !== 'string' || !/^[0-9A-Fa-f-]{36}$/.test(r.attemptId)) return null;
  const num = (v: unknown, d = 0) => typeof v === 'number' && Number.isFinite(v) ? v : d;
  const arr = (v: unknown) => Array.isArray(v) ? v : [];
  return {
    attemptId: r.attemptId, language: r.language === 'en' ? 'en' : 'zh', durationSec: num(r.durationSec),
    segments: arr(r.segments).filter(s => s && typeof s === 'object').map(s => {
      const x = s as Record<string, unknown>;
      return {t: num(x.t), d: num(x.d), text: typeof x.text === 'string' ? x.text.slice(0, 200) : '', conf: num(x.conf)};
    }).slice(0, 3000),
    loudness: arr(r.loudness).map(v => num(v, -100)).slice(0, 2000),
    pitch: arr(r.pitch).map(v => num(v)).slice(0, 10000),
    faces: arr(r.faces).filter(s => s && typeof s === 'object').map(s => {
      const x = s as Record<string, unknown>;
      return {t: num(x.t), present: x.present === true, cx: num(x.cx), cy: num(x.cy), h: num(x.h),
        yaw: typeof x.yaw === 'number' ? x.yaw : null, roll: typeof x.roll === 'number' ? x.roll : null};
    }).slice(0, 2000),
    onDevice: r.onDevice === true,
    ...(typeof r.speechError === 'string' && r.speechError ? {speechError: r.speechError.slice(0, 200)} : {}),
  };
}
