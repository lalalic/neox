# 录制计划 · Recording plans (Neo.app)

**Status:** Neo.app (Mac) first. Neo Mobile reuses `Packages/RecordingPlanKit` next.

## Goal

The owner records real demos shot by shot instead of auto-captured ones. A plan
lists the shots; each shot says what to say (script lines), what to do on
screen (actions) and how to prepare (setup). Neo.app shows the plan, prompts
while recording, judges every take on the spot (keep or retake, with reasons)
and files the takes in one fixed folder so an agent can pick the kept takes
and assemble the video (Markcut).

## Site page and native support

Neo.app gives native support; the page is the workshop. The plan workshop is
a site app on the owner's Neo site, next to Sprite Studio:
`https://my.neo.qili2.com/recording-plan/` (same personal sign-in, strict CSP,
same-origin API). It shows the plan, plays the existing automatic footage and
every owner take side by side, shows each take's verdict, score, issues and
transcript, and edits titles, script lines, on-screen steps, setup, kind and
target length. **录这一条** asks Neo.app to record: the native floating prompt
panel opens (left out of screen recordings) and the page follows progress.

- `GET /recording-plan/api/status` (header `x-neo-recording-plan: v1`) and
  `POST /recording-plan/api/command` `{command, args}` with `select`,
  `update_title`, `update_shot`, `add_shot`, `delete_shot`, `move_shot`,
  `use_existing`, `keep`, `skip`, `reopen`, `record`, `reevaluate`, `reveal`,
  `open_plan`.
- `GET /recording-plan/media/e/<shot>/<i>/preview|video` and
  `/media/t/<shot>/<take>/<file>` serve only files the open plan references,
  with Range support.

Every page app provides WebMCP so the owner and an agent use the same page.
The page registers `recording_plan_get_context`, `_list_shots`,
`_select_shot`, `_show_media`, `_seek`, `_play`, `_pause`, `_update_shot`,
`_use_existing`, `_keep_take`, `_skip_shot`, `_reopen_shot`, `_record_shot`
and `_reevaluate_take`; browsers without native WebMCP get the same calls on
`window.neoRecordingPlan` (WebHelm JS).

Design Mode is the recommended way to work: the menu item and `tour.start`
start (or reuse) a WebHelm Session on the page and enter Design Mode, so the
page sits beside the owner's focused Chrome tab, usually their agent. If
WebHelm is missing or Design Mode cannot start, the page opens in the default
browser. By hand:

```sh
webhelm session start --url https://my.neo.qili2.com/recording-plan/
webhelm session exec SESSION_ID <<'JS'
await helpers.design_mode.enter()
JS
```

## Starting a plan

- **Agent:** Neo.app MCP `tour` facade, `tour.start {plan_path | manifest | tour_id}`.
  `tour.status` returns every shot's status (`pending`, `review`, `retake`,
  `kept`, `skipped`, `existing`), its linked existing footage, take files, verdict, score, summary and feedback.
  `tour.update {manifest}` replaces the shots (add, edit, reorder, remove) and
  keeps recorded takes; `tour.plans` lists saved plans; `tour.cancel` closes.
- **Owner:** menu bar → **录制计划…** opens the site page in the browser.
  `tour.start` opens it too and returns `page_url`.

Starting a plan with the same `tour_id` again resumes it and keeps its takes.
A `plan_path` named `plan.json` keeps its folder: the plan, progress and takes
stay next to it (for WebHelm, `market/runs/webhelm/.market/recording/`, beside
the automatic captures in `.market/capture/`). Neo remembers the folder in
`~/.neo/data/app/recording-plans/links.json`, so later `tour.start
{tour_id}` and the panel's plan menu find it.

## Existing footage

A shot may list `existing` footage, for example an automatic capture of the
same Capture ID:

```json
"existing": [{"source": "auto_capture", "capture_id": "non-intrusive-capture-01",
  "status": "VERIFIED", "status_label": "已验证", "produced_on": "2026-12-21",
  "preview": "../../2026-12-28-non-intrusive-capture-01-d3fd3f4c/evidence/preview.mp4",
  "video": "../capture/nonintrusive-v2-picture.mp4",
  "markcut": "../capture/non-intrusive-capture-01.md", "duration_s": 30.6,
  "note": "limitations from the Capture MD"}]
```

Paths are relative to the plan folder (or absolute). The panel plays the
`preview` (edited cut with narration) or the raw `video`, shows the status and
note, and offers **用这个，不用我录** (decision `existing`; the shot needs no
take and 录下一条 moves past it) or **还是我来录**. The market generator
refreshes `existing` from the Capture MDs on every run.

## Plan format (version 2)

```json
{
  "version": 2, "tour_id": "webhelm-market", "title": "WebHelm 演示录制", "language": "zh",
  "source": {"kind": "market-capture-list", "path": ".../market.md", "sha256": "..."},
  "shots": [{
    "id": "non-intrusive-capture-01", "title": "你继续工作，WebHelm 在后台跑",
    "kind": "screen", "priority": "P0", "target_duration_s": 35,
    "script": ["我在 Google 继续做自己的事…", "想看进度，我自己打开标签组。"],
    "actions": ["前台是 Google，WebHelm 标签组折叠着", "点标签组展开…"],
    "setup": "用干净的演示 Chrome 配置打开 Google…"
  }]
}
```

`kind`: `screen` (main display + microphone, macOS 15+), `camera` (camera +
microphone), `screen_camera` (both, two files), `voice` (microphone only);
`talking_head` is the version 1 name for `camera`. `script` may be one string
with a line per sentence. Version 1 Capture Tour manifests still load.

The WebHelm plan is generated from the market Capture List by
`market/scripts/recording-plan.py build` (Chinese titles and scripts in
`templates/recording-plan/webhelm.zh.json`); rerunning it keeps edited shots.

## Where takes go

```
<plan folder>/          ~/.neo/data/app/recording-plans/<tour_id>/ or the folder of the opened plan.json
  plan.json            the plan, edited in place by the panel and tour.update
  progress.json        current shot, every take, kept/skipped/existing decisions
  takes/<shot_id>/take-<n>.mov          screen or camera recording with the microphone
  takes/<shot_id>/take-<n>-camera.mov   camera track of a screen_camera shot
  takes/<shot_id>/take-<n>.json         shot, measurement (transcript, segments,
                                        loudness) and evaluation of that take
```

## Recording loop

1. **Prepare:** the floating prompt panel shows setup, on-screen steps and the
   script; camera shots show a preview. Screen shots hide the plan window; the
   prompt panel is excluded from the screen recording.
2. **Record:** 3-2-1, then the timer against the target, the current script
   line in large type with the next one below, the steps, a live caption, pace
   (talking shots), 嗯/呃 count, a level meter and short hints (大声一点, 慢一点,
   口头禅有点多, 已经超时了). Space stops.
3. **Review:** verdict, score, summary, must-fix and nice-to-fix items with how
   to fix them, strengths. **保留，录下一条** / **重录** / **还是用这一遍**.

## Evaluation (RecordingPlanKit `TakeEvaluator`)

The live recogniser drives the prompts while recording. After a take is
saved, Neo.app transcribes the file again and judges that transcript:
whisper.cpp (`whisper-cli` + `ffmpeg` + a ggml model in `~/.cache/whisper-cpp`)
when installed, otherwise Apple speech on the file. **重新评价** on a take (or
`tour.reevaluate {shot_id, take}`) does the same for an older take.

Score 100 − 25 per must − 8 per should; keep when there is no must and the
score is at least 70.

- **must:** under 2 s; no speech heard; script coverage under 60 % (char
  bigram recall) or over half the lines missed; 嗯/呃 and habit words ≥ 5/min;
  median speaking loudness under −38 dBFS; silence.
- **should:** a missed line; under half or over 1.8× the target; pace outside
  zh 190–280 字/分 (en 120–175 wpm) by more than 12–15 % (camera and voice
  shots only); fillers ≥ 2/min; two or more pauses over 2.5 s (6 s on screen
  shots); first word after 3 s (6 s on screen); loudness under −32 dBFS;
  clipping; speech recognition unavailable.

Fillers written in the script do not count. Speech uses on-device recognition
when the Mac supports the language; otherwise Apple's service, renewed every
50 s.

## Ownership

| Concern | Owner |
| --- | --- |
| Plan model, metrics, evaluation | `Packages/RecordingPlanKit` (shared with Neo Mobile) |
| Store, MCP `tour` facade | `mac/NeoY/Sources/NeoY/CaptureTour.swift` |
| Screen/camera/mic capture, live speech | `RecordingPlanRecorder.swift` |
| Plan window and prompt panel | `RecordingPlanWindow.swift` |

The `tour` facade already existed (Capture Tour); this extends it instead of
adding a new public tool. Screen, camera, microphone and speech need Neo.app's
TCC identity, so the capability belongs in NeoY.
