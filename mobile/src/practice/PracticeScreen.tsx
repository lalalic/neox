import React, {useEffect, useMemo, useRef, useState} from 'react';
import {ActivityIndicator, PlatformColor, Pressable, ScrollView, StyleSheet, Text, TextInput, View} from 'react-native';
import {buildPlan, DURATIONS, FRAMEWORKS, TOPICS, type FrameworkKey, type PracticeLanguage, type SpeakingPlan} from './plan.ts';
import {analyzeTake, historyEntry, reportSummary, type HistoryEntry, type Measurement, type PracticeReport} from './analysis.ts';

export type CoachState = {available: boolean; generating: boolean; topic: string; script: string; points: string[]; error: string};
export type RecordingPhase = 'idle' | 'recording' | 'analyzing' | 'done' | 'error';
export type PracticeScreenProps = {
  coach: CoachState;
  speaking: boolean;
  recording: {phase: RecordingPhase; error: string};
  measurement: Measurement | null;
  aiFeedback: {available: boolean; generating: boolean; attemptId: string; text: string};
  history: HistoryEntry[];
  onAction: (action: string, payload?: Record<string, unknown>) => void;
};

const c = {
  bg: PlatformColor('systemGroupedBackground'), group: PlatformColor('secondarySystemGroupedBackground'),
  label: PlatformColor('label'), secondary: PlatformColor('secondaryLabel'), blue: PlatformColor('systemBlue'),
  green: PlatformColor('systemGreen'), orange: PlatformColor('systemOrange'), red: PlatformColor('systemRed'),
  fill: PlatformColor('tertiarySystemFill'),
};
const scoreColor = (s: number | null) => s === null ? c.secondary : s >= 85 ? c.green : s >= 65 ? c.orange : c.red;

function Button({title, onPress, kind = 'primary', disabled, testID}: {title: string; onPress: () => void; kind?: 'primary' | 'plain'; disabled?: boolean; testID: string}) {
  return <Pressable testID={testID} accessibilityRole="button" disabled={disabled} onPress={onPress}
    style={[kind === 'primary' ? s.primary : s.plain, disabled && {opacity: 0.4}]}>
    <Text style={kind === 'primary' ? s.primaryText : s.plainText}>{title}</Text>
  </Pressable>;
}
function Chip({title, on, onPress, testID}: {title: string; on: boolean; onPress: () => void; testID: string}) {
  return <Pressable testID={testID} accessibilityRole="button" accessibilityState={{selected: on}} onPress={onPress}
    style={[s.chip, on && s.chipOn]}><Text style={[s.chipText, on && {color: 'white'}]}>{title}</Text></Pressable>;
}
function Card({title, children, testID}: {title?: string; children: React.ReactNode; testID: string}) {
  return <View testID={testID} style={s.card}>{title ? <Text accessibilityRole="header" style={s.cardTitle}>{title}</Text> : null}{children}</View>;
}

export function PracticeScreen(props: PracticeScreenProps) {
  const [step, setStep] = useState<'setup' | 'coach' | 'report'>('setup');
  const [topic, setTopic] = useState('');
  const [language, setLanguage] = useState<PracticeLanguage>('zh');
  const [seconds, setSeconds] = useState(60);
  const [framework, setFramework] = useState<FrameworkKey>('hook');
  const [showTranscript, setShowTranscript] = useState(false);
  const savedFor = useRef('');
  const {coach, measurement, onAction} = props;

  const points = coach.topic === topic.trim() ? coach.points : [];
  const plan: SpeakingPlan = useMemo(() => buildPlan({topic, language, seconds, framework, points}),
    [topic, language, seconds, framework, points.join('\n')]);
  const report: PracticeReport | null = useMemo(() => measurement ? analyzeTake(measurement, plan) : null, [measurement?.attemptId]);

  useEffect(() => {
    if (!report || savedFor.current === report.attemptId) return;
    savedFor.current = report.attemptId;
    setStep('report');
    setShowTranscript(false);
    if (report.transcript) onAction('history.save', {entry: historyEntry(report, plan, new Date())});
  }, [report?.attemptId]);

  const busy = props.recording.phase === 'recording' || props.recording.phase === 'analyzing';
  const record = () => onAction('record.start', {plan});

  if (busy) {
    return <View style={[s.screen, s.center]} testID="practiceBusy">
      <ActivityIndicator />
      <Text style={s.secondary}>{props.recording.phase === 'recording' ? '正在录制…' : '正在分析你的口播…视频只保存在这台手机上。'}</Text>
    </View>;
  }

  return <ScrollView style={s.screen} contentContainerStyle={s.content} keyboardShouldPersistTaps="handled" testID="practiceScreen">
    {props.recording.phase === 'error' && props.recording.error
      ? <Text style={[s.error]} testID="practiceRecordingError">{props.recording.error}</Text> : null}

    {step === 'setup' ? <>
      <Text style={s.h1}>口播练习</Text>
      <Text style={s.secondary}>选一个主题，先备稿，再对着前置镜头说一遍。说完马上看反馈。</Text>
      <Card title="主题" testID="practiceTopicCard">
        <TextInput testID="practiceTopicInput" value={topic} onChangeText={setTopic} placeholder="输入主题，或点下面的例子"
          placeholderTextColor={c.secondary as unknown as string} style={s.input} maxLength={120} />
        <View style={s.wrap}>{TOPICS[language].map((t, i) =>
          <Chip key={t} testID={`practiceTopic${i}`} title={t} on={topic === t} onPress={() => setTopic(t)} />)}</View>
      </Card>
      <Card title="时长" testID="practiceDurationCard">
        <View style={s.row}>{DURATIONS.map(d => <Chip key={d} testID={`practiceSeconds${d}`} title={`${d} 秒`} on={seconds === d} onPress={() => setSeconds(d)} />)}</View>
      </Card>
      <Card title="结构" testID="practiceFrameworkCard">
        <View style={s.wrap}>{(Object.keys(FRAMEWORKS) as FrameworkKey[]).map(k =>
          <Chip key={k} testID={`practiceFramework-${k}`} title={FRAMEWORKS[k].label} on={framework === k} onPress={() => setFramework(k)} />)}</View>
      </Card>
      <Card title="语言" testID="practiceLanguageCard">
        <View style={s.row}>
          <Chip testID="practiceLangZh" title="中文" on={language === 'zh'} onPress={() => setLanguage('zh')} />
          <Chip testID="practiceLangEn" title="English" on={language === 'en'} onPress={() => setLanguage('en')} />
        </View>
      </Card>
      <Button testID="practicePrepare" title="开始备稿" disabled={!topic.trim()} onPress={() => setStep('coach')} />
      {props.history.length ? <Card title="最近练习" testID="practiceHistory">
        {props.history.slice(0, 8).map(h => <View key={h.id} style={s.histRow}>
          <Text style={[s.score, {color: scoreColor(h.overall)}]}>{h.overall}</Text>
          <View style={{flex: 1}}>
            <Text style={s.label} numberOfLines={1}>{h.topic}</Text>
            <Text style={s.small}>{new Date(h.at).toLocaleDateString()} · {h.seconds} 秒 · 语速 {h.pace} · 口头禅 {h.fillersPerMin}/分</Text>
          </View>
        </View>)}
        <Button testID="practiceClearHistory" kind="plain" title="清空记录" onPress={() => onAction('history.clear')} />
      </Card> : null}
    </> : null}

    {step === 'coach' ? <>
      <Text style={s.h1} numberOfLines={2}>{plan.topic}</Text>
      <Text style={s.secondary}>{plan.seconds} 秒 · 约 {plan.targetUnits} {language === 'zh' ? '字' : 'words'} · {FRAMEWORKS[plan.framework].label}</Text>
      <Card title="怎么说" testID="practicePlan">
        {plan.sections.map((sec, i) => <View key={sec.key} style={s.section}>
          <Text style={s.label}>{i + 1}. {sec.title} <Text style={s.small}>· {sec.seconds} 秒 · 约 {sec.units} {language === 'zh' ? '字' : 'words'}</Text></Text>
          <Text style={s.secondary}>{sec.prompt}</Text>
        </View>)}
      </Card>
      <Card title="示范稿" testID="practiceScriptCard">
        {coach.generating ? <View style={s.row}><ActivityIndicator /><Text style={s.secondary}>正在写示范稿…</Text></View> : null}
        {coach.topic === topic.trim() && coach.script ? <>
          <Text style={s.body} testID="practiceScript" selectable>{coach.script}</Text>
          {points.length ? <Text style={s.small}>要点：{points.join(' / ')}</Text> : null}
          <Button testID="practiceListen" kind="plain" title={props.speaking ? '停止播放' : '听示范'}
            onPress={() => onAction(props.speaking ? 'speak.stop' : 'speak', {text: coach.script, language})} />
        </> : null}
        {coach.error && coach.topic === topic.trim() ? <Text style={s.error}>{coach.error}</Text> : null}
        {coach.available
          ? <Button testID="practiceGenerateScript" kind="plain" disabled={coach.generating}
              title={coach.script && coach.topic === topic.trim() ? '换一版' : '帮我写一版示范稿（手机本地 AI）'}
              onPress={() => onAction('coach.script', {topic, language, seconds, framework})} />
          : <Text style={s.small}>这台手机没有可用的 Apple 智能，按上面的结构自己组织语言就好。</Text>}
      </Card>
      <Card title="开拍前记住" testID="practiceTips">
        {plan.tips.map(t => <Text key={t} style={s.body}>• {t}</Text>)}
      </Card>
      <Button testID="practiceRecord" title="开始录制" onPress={record} />
      <Button testID="practiceBack" kind="plain" title="换个主题" onPress={() => setStep('setup')} />
    </> : null}

    {step === 'report' && report ? <>
      <View style={s.overall} testID="practiceReport">
        <Text style={[s.big, {color: scoreColor(report.overall)}]} testID="practiceOverall">{report.overall}</Text>
        <Text style={s.secondary} numberOfLines={2}>{plan.topic}</Text>
      </View>
      <Card title="各项得分" testID="practiceDimensions">
        {report.dimensions.map(d => <View key={d.key} style={s.dimRow}>
          <Text style={[s.label, {width: 44}]}>{d.label}</Text>
          <View style={s.bar}><View style={[s.barFill, {width: `${d.score ?? 0}%`, backgroundColor: scoreColor(d.score)}]} /></View>
          <Text style={[s.label, {width: 34, textAlign: 'right'}]}>{d.score ?? '–'}</Text>
          <Text style={[s.small, {width: '100%'}]}>{d.detail}</Text>
        </View>)}
      </Card>
      {report.issues.length ? <Card title="下一遍重点改" testID="practiceIssues">
        {report.issues.map((i, n) => <View key={i.text} style={s.section}>
          <Text style={s.label}>{n + 1}. {i.text}</Text>
          <Text style={s.secondary}>练法：{i.drill}</Text>
        </View>)}
      </Card> : null}
      {report.strengths.length ? <Card title="做得好的" testID="practiceStrengths">
        {report.strengths.map(t => <Text key={t} style={s.body}>• {t}</Text>)}
      </Card> : null}
      {props.aiFeedback.available ? <Card title="AI 教练点评" testID="practiceAIFeedback">
        {props.aiFeedback.generating ? <ActivityIndicator /> : null}
        {props.aiFeedback.attemptId === report.attemptId && props.aiFeedback.text
          ? <Text style={s.body} selectable>{props.aiFeedback.text}</Text>
          : <Button testID="practiceAskCoach" kind="plain" disabled={props.aiFeedback.generating} title="让手机本地 AI 点评这一遍"
              onPress={() => onAction('coach.feedback', {summary: reportSummary(report, plan)})} />}
      </Card> : null}
      <Card title="你说了什么" testID="practiceTranscript">
        <Pressable accessibilityRole="button" onPress={() => setShowTranscript(v => !v)}>
          <Text style={s.body} numberOfLines={showTranscript ? undefined : 3} selectable>{report.transcript || '（没有识别到文字）'}</Text>
        </Pressable>
        {measurement && !measurement.onDevice ? <Text style={s.small}>这台手机不支持该语言的离线识别，语音由 Apple 语音识别服务转文字；视频本身不上传。</Text> : null}
      </Card>
      <Button testID="practicePlayback" kind="plain" title="回看这一遍" onPress={() => onAction('playback', {attemptId: report.attemptId})} />
      <Button testID="practiceRetry" title="同一个主题再来一遍" onPress={record} />
      <Button testID="practiceToCoach" kind="plain" title="回到备稿" onPress={() => setStep('coach')} />
      <Button testID="practiceNewTopic" kind="plain" title="换个主题" onPress={() => setStep('setup')} />
    </> : null}
  </ScrollView>;
}

const s = StyleSheet.create({
  screen: {flex: 1, backgroundColor: c.bg},
  center: {alignItems: 'center', justifyContent: 'center', gap: 12, padding: 24},
  content: {padding: 16, gap: 12, paddingBottom: 48},
  h1: {fontSize: 24, fontWeight: '700', color: c.label},
  card: {backgroundColor: c.group, borderRadius: 12, padding: 14, gap: 8},
  cardTitle: {fontSize: 13, fontWeight: '600', color: c.secondary, textTransform: 'uppercase'},
  label: {fontSize: 16, fontWeight: '600', color: c.label},
  body: {fontSize: 16, lineHeight: 23, color: c.label},
  secondary: {fontSize: 15, lineHeight: 21, color: c.secondary},
  small: {fontSize: 13, color: c.secondary},
  error: {fontSize: 15, color: c.red},
  input: {fontSize: 17, color: c.label, paddingVertical: 8, borderBottomWidth: StyleSheet.hairlineWidth, borderColor: c.secondary},
  row: {flexDirection: 'row', gap: 8, alignItems: 'center'},
  wrap: {flexDirection: 'row', flexWrap: 'wrap', gap: 8},
  chip: {paddingHorizontal: 12, paddingVertical: 7, borderRadius: 16, backgroundColor: c.fill},
  chipOn: {backgroundColor: c.blue},
  chipText: {fontSize: 14, color: c.label},
  primary: {backgroundColor: c.blue, borderRadius: 12, paddingVertical: 14, alignItems: 'center'},
  primaryText: {color: 'white', fontSize: 17, fontWeight: '600'},
  plain: {paddingVertical: 10, alignItems: 'center'},
  plainText: {color: c.blue, fontSize: 16},
  section: {gap: 2, paddingVertical: 4},
  overall: {alignItems: 'center', paddingVertical: 8},
  big: {fontSize: 64, fontWeight: '800'},
  score: {fontSize: 22, fontWeight: '700', width: 44},
  histRow: {flexDirection: 'row', alignItems: 'center', gap: 8, paddingVertical: 4},
  dimRow: {flexDirection: 'row', flexWrap: 'wrap', alignItems: 'center', gap: 8, paddingVertical: 3},
  bar: {flex: 1, height: 8, borderRadius: 4, backgroundColor: c.fill, overflow: 'hidden'},
  barFill: {height: 8, borderRadius: 4},
});
