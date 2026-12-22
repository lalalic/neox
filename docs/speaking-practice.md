# 口播 practice (Neo Mobile)

**Status:** implemented on `feat/speaking-practice`; needs native runtime `neo-mobile-native-12` and on-device acceptance before release.

## Goal

Practise on-camera talking (口播) on the phone: pick a topic, get coached on how to say it, record a take with the front camera, and get feedback on delivery within seconds. Everything is measured on the phone; video and audio never leave it.

## Entry

Connector → Actions → **口播练习** opens the practice screen full screen (关闭 returns to Connector). It is not a top-level tab.

## User loop

1. **Topic** – type one or pick an example; choose 30/60/90 s (default 60), a structure (default 钩子·观点·例子·收尾; also PREP and STAR) and 中文/English.
2. **Coach** – the plan splits the time across the structure with a spoken-length target per part (zh ≈ 230 字/分, en ≈ 145 wpm) and four delivery tips. Optional: the on-device Apple Intelligence model (iOS 26+) writes a sample script and 3–5 talking points; “听示范” reads it with system TTS.
3. **Record** – full-screen front camera, 3-2-1 count-in. Live overlay: the part to say now (or its talking point), timer against target, live caption, live pace, filler count and a mic level meter. Hard stop at 2× target (max 180 s).
4. **Feedback** – overall score and five dimensions, up to four ranked fixes each with a drill, strengths, transcript, replay, and an optional on-device AI critique. Scores are saved to a local history (scores only, last 30); the newest five takes are kept in Caches.

## Ownership (OTA-first)

| Concern | Owner | Why |
| --- | --- | --- |
| Connector action row, screens, topics, frameworks, plan, all scoring thresholds and advice | RN `mobile/src/practice/` | Tunable by signed OTA |
| Camera/mic capture, AVAssetWriter, live speech, TTS, Foundation Models, files | Swift `Neox/App/Practice/` | Device privileges; no existing bridge records video |
| Signal measurement (speech segments, dBFS/0.5 s, F0/0.1 s, Vision face box/yaw/roll every 0.5 s) | Swift `SpeakingPracticeAnalyzer`/`Signal` | Needs AVFoundation, Speech and Vision |

Native only measures and returns a plain snapshot; it never scores. The live overlay counts fillers and pace using the list and range JS passes in `startRecording`, so thresholds stay OTA-owned.

## Bridge contract (area `practice`)

JS → native: `generateScript{topic,language,seconds,framework}`, `speak{text,language}`, `stopSpeaking`, `startRecording{topic,language,seconds,cues,fillers,paceMin,paceMax,paceUnit}` (cues/fillers are JSON strings ≤ 8 KB), `openPlayback{attemptId}`, `aiFeedback{summary}`, `saveAttempt{entry}`, `clearHistory`. Native validates session, area, UUIDs and sizes; no path, URL or credential crosses the bridge.

Native → JS props (`NeoPractice`): `coach`, `speaking`, `recording{phase,error}`, `measurement{attemptId,language,durationSec,segments[t,d,text,conf],loudness[],pitch[],faces[t,present,cx,cy,h,yaw,roll],onDevice}`, `aiFeedback`, `history`.

## Scoring (v1 defaults)

Weights: 内容 20, 语速 15, 流畅 25, 声音 20, 镜头 20 (missing dimensions are re-weighted).

- 内容: talking-point coverage (char-bigram / word recall ≥ 0.35) and fit to target length.
- 语速: zh 190–280 字/分, en 120–175 wpm over the speaking span; uneven pace (10 s window CV > 0.35) penalised.
- 流畅: interjections (嗯 呃 额 哎 / um uh er) always count; habit words (就是 然后 那个 … / like, you know …) count when ≥ 2/min; pauses ≥ 1.5 s; start delay > 3 s.
- 声音: median speaking loudness (quiet below −32 dBFS), ending drop > 6 dB, pitch range p10–p90 in semitones (flat below 4.5).
- 镜头: face present, facing camera (|yaw| < 0.35 rad), centred, face height 15–55 % of frame, head tilt.

## Privacy

Takes stay in the app's Caches folder. Speech uses on-device recognition when the phone supports it for the language; otherwise audio goes to Apple's speech service (the report says so) and takes over 55 s are split into chunks. AI features use only the on-device model.

## Known limits

- Apple speech recognition often drops 嗯/呃, so interjection counts are a lower bound.
- Pitch range is a proxy for intonation; facing-camera uses head yaw, not true gaze.
- Foundation Models needs iOS 26 with Apple Intelligence enabled; otherwise coaching is the structure plan only.

## Acceptance

Done: RN typecheck + unit tests (`tests/practice.test.ts`), Swift 6 typecheck of `Neox/App/Practice/*`, signal checks on synthetic tones, Hermes export, and full signed device builds.

Physical iPhone 17 (2026-12-21, iPhoneHelm): PASS Connector → Actions → 口播练习 opens; topic, length and plan render; recording view shows cue, timer, live caption, pace, filler count and level; stop → on-device analysis → report with all five dimensions, ranked fixes, transcript and replay button. Found and fixed on device: a Swift 6 isolation trap in the speech-permission callback, a swallowed recognition error, and noisy rates on very short takes. Apple Intelligence was unavailable on the test phone, so the AI script and critique paths are NOT_RUN. Speech was played from the Mac speaker, so transcript accuracy with a real speaker in front of the camera is NOT_RUN.

Known pre-existing issue (not from this feature): React Native `RCTKeyWindow` crashes on some keyboard frame changes (device logs from 2026-12-20 onward); typing a custom topic can hit it.
