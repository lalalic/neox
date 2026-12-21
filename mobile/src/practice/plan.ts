/** 口播 practice: topics, structure frameworks and the speaking plan.
 * Pure TypeScript so coaching content and thresholds ship by signed OTA. */

export type PracticeLanguage = 'zh' | 'en';
export type FrameworkKey = 'hook' | 'prep' | 'star';

export type PlanSection = {
  key: string;
  title: string;
  prompt: string;
  seconds: number;
  /** Rough spoken length target: Chinese characters (zh) or words (en). */
  units: number;
};

export type SpeakingPlan = {
  topic: string;
  language: PracticeLanguage;
  framework: FrameworkKey;
  seconds: number;
  sections: PlanSection[];
  targetUnits: number;
  /** Talking points from an AI coach script, when one was generated. */
  points: string[];
  tips: string[];
};

export const DURATIONS = [30, 60, 90] as const;
export const DEFAULT_SECONDS = 60;
export const DEFAULT_FRAMEWORK: FrameworkKey = 'hook';

/** Comfortable spoken pace. zh in 字/分钟, en in words per minute. 口播 for
 * short video sits a little faster than conversation but slower than news. */
export const PACE: Record<PracticeLanguage, {min: number; ideal: number; max: number; unit: string}> = {
  zh: {min: 190, ideal: 230, max: 280, unit: '字/分'},
  en: {min: 120, ideal: 145, max: 175, unit: 'wpm'},
};

export const TOPICS: Record<PracticeLanguage, string[]> = {
  zh: [
    '用一分钟介绍你自己',
    '推荐一部你最近看过的好片子',
    'AI 正在怎样改变我的工作',
    '一个让你改变想法的经历',
    '给刚工作的年轻人一条建议',
    '介绍你的家乡',
    '为什么要坚持运动',
    '一个好用的效率小技巧',
  ],
  en: [
    'Introduce yourself in one minute',
    'A tool that changed how I work',
    'One piece of advice for new engineers',
    'Why I am excited about AI agents',
    'The best book I read this year',
  ],
};

type FrameworkStep = {key: string; share: number; zh: [string, string]; en: [string, string]};

export const FRAMEWORKS: Record<FrameworkKey, {label: string; steps: FrameworkStep[]}> = {
  hook: {
    label: '钩子 · 观点 · 例子 · 收尾',
    steps: [
      {key: 'hook', share: 0.15, zh: ['开场钩子', '一句话抓住注意：提问、反常识的结论或一个画面。'], en: ['Hook', 'One line that grabs attention: a question, a surprise, or a picture.']},
      {key: 'point', share: 0.25, zh: ['核心观点', '直接说出你最想让人记住的一句话。'], en: ['Main point', 'Say the one sentence you want people to remember.']},
      {key: 'example', share: 0.4, zh: ['例子/故事', '讲一个具体的例子或亲身经历，有人物、有细节、有数字。'], en: ['Example', 'Tell one concrete example or story with a detail or number.']},
      {key: 'close', share: 0.2, zh: ['收尾', '回扣观点，再给一个行动建议或一句金句。'], en: ['Close', 'Restate the point and give one action or a memorable line.']},
    ],
  },
  prep: {
    label: 'PREP：观点 · 理由 · 例子 · 观点',
    steps: [
      {key: 'point', share: 0.2, zh: ['观点', '开门见山说结论。'], en: ['Point', 'Lead with your conclusion.']},
      {key: 'reason', share: 0.25, zh: ['理由', '为什么？给一到两个理由。'], en: ['Reason', 'Why? One or two reasons.']},
      {key: 'example', share: 0.35, zh: ['例子', '用一个具体例子证明。'], en: ['Example', 'Prove it with one concrete example.']},
      {key: 'point2', share: 0.2, zh: ['再次观点', '换个说法重申结论。'], en: ['Point again', 'Restate the conclusion in new words.']},
    ],
  },
  star: {
    label: 'STAR：情境 · 任务 · 行动 · 结果',
    steps: [
      {key: 'situation', share: 0.2, zh: ['情境', '当时是什么情况？'], en: ['Situation', 'What was going on?']},
      {key: 'task', share: 0.2, zh: ['任务', '你要解决什么问题？'], en: ['Task', 'What did you need to solve?']},
      {key: 'action', share: 0.35, zh: ['行动', '你具体做了什么？'], en: ['Action', 'What exactly did you do?']},
      {key: 'result', share: 0.25, zh: ['结果', '结果如何，学到什么？'], en: ['Result', 'What happened and what did you learn?']},
    ],
  },
};

export const DELIVERY_TIPS: Record<PracticeLanguage, string[]> = {
  zh: [
    '看镜头，不看屏幕上的自己：把镜头当成一个朋友的眼睛。',
    '想说“那个、就是、然后”的时候，改成停半秒。停顿比口头禅好听。',
    '每句话的重点词稍微加重、放慢，句尾别往下掉。',
    '比平时说话大一点声、笑一点，镜头会吃掉一半能量。',
  ],
  en: [
    'Look into the lens, not at yourself on screen.',
    'Replace “um” and “like” with a short silent pause.',
    'Stress the key word in each sentence; do not let sentence ends fade.',
    'Speak a little louder and warmer than in conversation.',
  ],
};

export function cleanTopic(value: unknown): string {
  if (typeof value !== 'string') return '';
  return Array.from(value.replace(/\s+/g, ' ').trim()).slice(0, 120).join('');
}

export function cleanPoints(value: unknown): string[] {
  if (!Array.isArray(value)) return [];
  return value.filter((p): p is string => typeof p === 'string')
    .map(p => Array.from(p.replace(/\s+/g, ' ').trim()).slice(0, 160).join(''))
    .filter(Boolean).slice(0, 8);
}

export function buildPlan(input: {
  topic: string; language?: PracticeLanguage; framework?: FrameworkKey; seconds?: number; points?: string[];
}): SpeakingPlan {
  const language: PracticeLanguage = input.language === 'en' ? 'en' : 'zh';
  const framework: FrameworkKey = input.framework && input.framework in FRAMEWORKS ? input.framework : DEFAULT_FRAMEWORK;
  const seconds = DURATIONS.includes(input.seconds as typeof DURATIONS[number]) ? input.seconds as number : DEFAULT_SECONDS;
  const pace = PACE[language].ideal;
  const sections = FRAMEWORKS[framework].steps.map(step => {
    const secs = Math.round(seconds * step.share);
    const [title, prompt] = step[language];
    return {key: step.key, title, prompt, seconds: secs, units: Math.round(pace * secs / 60)};
  });
  return {
    topic: cleanTopic(input.topic) || TOPICS[language][0],
    language, framework, seconds, sections,
    targetUnits: Math.round(pace * seconds / 60),
    points: cleanPoints(input.points ?? []),
    tips: DELIVERY_TIPS[language],
  };
}

/** Which plan section the speaker should be on at `elapsed` seconds. */
export function sectionAt(plan: SpeakingPlan, elapsed: number): number {
  let edge = 0;
  for (let i = 0; i < plan.sections.length; i++) {
    edge += plan.sections[i].seconds;
    if (elapsed < edge) return i;
  }
  return plan.sections.length - 1;
}
