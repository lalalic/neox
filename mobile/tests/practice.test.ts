import {test} from 'node:test';
import assert from 'node:assert/strict';
import {buildPlan, sectionAt, cleanPoints} from '../src/practice/plan.ts';
import {analyzeTake, countFillers, countUnits, liveConfig, parseMeasurement, reportSummary, historyEntry, parseHistory, type Measurement} from '../src/practice/analysis.ts';
import {practiceIntent} from '../src/services/nativeIntents.ts';

const ID = '7f0c6a52-1f0e-4a4c-9a55-2b8a6f8c9d01';

/** A take of `seconds` with one segment every `step` seconds. */
function take(words: string[], step: number, extra: Partial<Measurement> = {}): Measurement {
  const segments = words.map((text, i) => ({t: 1 + i * step, d: step * 0.9, text, conf: 0.9}));
  const end = 1 + words.length * step;
  return {
    attemptId: ID, language: 'zh', durationSec: end + 1, segments,
    loudness: Array.from({length: Math.ceil((end + 1) * 2)}, () => -22),
    pitch: Array.from({length: Math.ceil(end * 10)}, (_, i) => 140 + 60 * Math.sin(i / 7)),
    faces: Array.from({length: Math.ceil(end * 2)}, (_, i) => ({t: i / 2, present: true, cx: 0.5, cy: 0.4, h: 0.3, yaw: 0.05, roll: 0})),
    onDevice: true, ...extra,
  };
}

test('plan splits the target time across the framework and keeps a valid default', () => {
  const plan = buildPlan({topic: '  介绍   家乡 ', seconds: 60});
  assert.equal(plan.topic, '介绍 家乡');
  assert.equal(plan.framework, 'hook');
  assert.equal(plan.sections.length, 4);
  assert.equal(plan.sections.reduce((a, s) => a + s.seconds, 0), 60);
  assert.equal(plan.targetUnits, 230);
  assert.equal(buildPlan({topic: 'x', seconds: 999}).seconds, 60);
  assert.equal(sectionAt(plan, 0), 0);
  assert.equal(sectionAt(plan, 59), 3);
  assert.equal(sectionAt(plan, 200), 3);
  assert.equal(buildPlan({topic: 'Hi', language: 'en', framework: 'star'}).sections[0].title, 'Situation');
  assert.deepEqual(cleanPoints(['a', 3, ' ', 'b'.repeat(200)]).map(p => p.length), [1, 160]);
});

test('units count Chinese characters and Latin words', () => {
  assert.equal(countUnits('我用 AI 写代码', 'zh'), 6);
  assert.equal(countUnits("I don't know AI", 'en'), 4);
});

test('fillers: longest match first, no double counting, English on word boundaries', () => {
  const zh = countFillers('嗯就是说我觉得就是这个呃那个', 'zh');
  const get = (w: string) => zh.find(f => f.word === w)?.count ?? 0;
  assert.equal(get('就是说'), 1);
  assert.equal(get('就是'), 1);
  assert.equal(get('嗯'), 1);
  assert.equal(get('呃'), 1);
  const en = countFillers('Um, I like it, you know, likely unlike um', 'en');
  assert.equal(en.find(f => f.word === 'um')?.count, 2);
  assert.equal(en.find(f => f.word === 'like')?.count, 1);
  assert.equal(en.find(f => f.word === 'you know')?.count, 1);
  assert.ok(liveConfig('zh').fillers.includes('嗯'));
});

test('a clean, well paced take scores high and names strengths', () => {
  // 4 chars per 1 s => 240 字/分 over ~60 s.
  const words = Array.from({length: 60}, () => '我们开始');
  const plan = buildPlan({topic: 't', seconds: 60});
  const report = analyzeTake(take(words, 1), plan);
  assert.equal(report.metrics.pace, 240);
  assert.equal(report.metrics.fillersPerMin, 0);
  assert.ok(report.overall >= 85, `overall ${report.overall}`);
  assert.ok(report.strengths.length >= 3);
  assert.equal(report.metrics.facingCamera, 1);
  assert.ok(report.metrics.pitchRangeSemitones! > 6);
});

test('fast, filler-heavy, monotone, quiet take with the face away is flagged', () => {
  const words = Array.from({length: 40}, (_, i) => i % 3 === 0 ? '嗯那个我们就是说开始' : '我们开始做事吧');
  const m = take(words, 1, {
    loudness: Array.from({length: 90}, () => -40),
    pitch: Array.from({length: 420}, () => 150),
    faces: Array.from({length: 84}, (_, i) => ({t: i / 2, present: i % 3 !== 0, cx: 0.5, cy: 0.4, h: 0.1, yaw: 0.6, roll: 0})),
  });
  const report = analyzeTake(m, buildPlan({topic: 't', seconds: 60}));
  const dims = new Set(report.issues.map(i => i.dimension));
  assert.ok(report.metrics.pace > 280);
  assert.ok(report.metrics.fillersPerMin >= 2);
  assert.ok(dims.has('fluency'));
  assert.ok(dims.has('camera') || dims.has('voice'));
  assert.ok(report.overall < 70, `overall ${report.overall}`);
  assert.equal(report.issues.length, 4);
  assert.ok(report.issues.every(i => i.drill.length > 0));
});

test('long pauses, a slow start and missed talking points are reported', () => {
  const segments = [
    {t: 4, d: 2, text: '大家好我是老李', conf: 1},
    {t: 9, d: 2, text: '今天聊聊家乡的山水', conf: 1},
    {t: 14, d: 2, text: '那里有很多好吃的', conf: 1},
  ];
  const m = take([], 1, {segments, durationSec: 17, faces: []});
  const plan = buildPlan({topic: '家乡', seconds: 30, points: ['家乡的山水很美', '父母还住在老家']});
  const report = analyzeTake(m, plan);
  assert.equal(report.metrics.longPauses, 2);
  assert.equal(report.metrics.startDelay, 4);
  assert.deepEqual(report.metrics.coverage.map(c => c.covered), [true, false]);
  assert.ok(report.issues.some(i => i.text.includes('父母还住在老家')));
  assert.equal(report.dimensions.find(d => d.key === 'camera')?.score, null);
});

test('a few seconds of speech is not judged on pace or filler rate', () => {
  const m = take(['就是你好'], 3, {faces: []});
  const report = analyzeTake(m, buildPlan({topic: 't', seconds: 30}));
  assert.equal(report.dimensions.find(d => d.key === 'pace')?.score, null);
  assert.equal(report.dimensions.find(d => d.key === 'fluency')?.score, null);
  assert.ok(report.issues.every(i => i.dimension !== 'pace' && i.dimension !== 'fluency'));
  assert.ok(report.issues.some(i => i.dimension === 'content'));
});

test('no speech gives a clear first issue instead of a fake score', () => {
  const report = analyzeTake(take([], 1, {durationSec: 10, faces: []}), buildPlan({topic: 't'}));
  assert.equal(report.issues[0].text, '没有识别到说话。');
  assert.equal(report.overall, 0);
  const failed = analyzeTake(take([], 1, {durationSec: 10, faces: [], speechError: '语音识别失败（kAFAssistantErrorDomain 1101）'}), buildPlan({topic: 't'}));
  assert.match(failed.issues[0].text, /没有转出文字：语音识别失败/);
  assert.equal(parseMeasurement({attemptId: ID, speechError: 'x'})?.speechError, 'x');
});

test('native measurement snapshots are validated and bounded', () => {
  assert.equal(parseMeasurement({attemptId: 'not-a-uuid'}), null);
  const parsed = parseMeasurement({attemptId: ID, language: 'fr', segments: [{t: 1, d: 'x', text: 5}], loudness: [NaN, -20], faces: [{present: true, yaw: 'a'}]});
  assert.ok(parsed);
  assert.equal(parsed!.language, 'zh');
  assert.deepEqual(parsed!.segments[0], {t: 1, d: 0, text: '', conf: 0});
  assert.deepEqual(parsed!.loudness, [-100, -20]);
  assert.equal(parsed!.faces[0].yaw, null);
});

test('summary stays under the 8 KB bridge limit and history round-trips', () => {
  const words = Array.from({length: 600}, () => '很长的一段话内容');
  const plan = buildPlan({topic: 't', seconds: 90});
  const report = analyzeTake(take(words, 0.2), plan);
  assert.ok(reportSummary(report, plan).length <= 8000);
  const entry = historyEntry(report, plan, new Date('2026-12-21T12:00:00Z'));
  assert.deepEqual(parseHistory([entry, {id: 1}]), [entry]);
});

test('practice intents only pass bounded, known actions to native', () => {
  assert.equal(practiceIntent('rm -rf', {}), null);
  assert.deepEqual(practiceIntent('speak', {text: '你好', language: 'zh'}), {action: 'speak', payload: {text: '你好', language: 'zh'}});
  assert.equal(practiceIntent('speak', {text: 'x'.repeat(9000), language: 'zh'}), null);
  assert.equal(practiceIntent('playback', {attemptId: 'bad'}), null);
  assert.deepEqual(practiceIntent('playback', {attemptId: ID}), {action: 'openPlayback', payload: {attemptId: ID}});
  const start = practiceIntent('record.start', {plan: buildPlan({topic: '家乡'})});
  assert.equal(start?.action, 'startRecording');
  const cues = JSON.parse(String(start?.payload.cues));
  assert.equal(cues.sections.length, 4);
  assert.ok(JSON.parse(String(start?.payload.fillers)).includes('嗯'));
  assert.equal(practiceIntent('coach.script', {topic: '', language: 'zh'}), null);
});
