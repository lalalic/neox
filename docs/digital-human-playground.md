# Digital-human playground (数字人 Playground)

A Neo 小程序 for choosing a talking-head (数字人) method on evidence: the
same few-second selfie and the same voice go through several methods, and the
results sit side by side with wall time, GPU time, cost, cost per output
minute and the owner's ratings.

- Page: `https://my.neo.qili2.com/digital-human/` (Neo.app menu
  **数字人 Playground…** opens it in WebHelm Design Mode beside the focused tab).
- Native support: `mac/NeoY/Sources/NeoY/DigitalHumanLab.swift` (sources,
  runs, child processes, run folders, ratings, best pick).
- Site: `DigitalHumanSite.swift` (routes, checks, status, commands, media),
  same locks as the recording plan: personal-site cookie, strict CSP,
  `x-neo-digital-human: v1` on the JSON API, `Origin` check on writes, media
  only for files the lab references.
- Page: `Resources/DigitalHuman*.{html,css,mjs}` with WebMCP tools
  `digital_human_*` and `window.neoDigitalHuman` for WebHelm `js(...)`.
- Methods: `Resources/DigitalHumanMethods.json`; runners:
  `Resources/Scripts/neo-dh-run.sh` and
  `Resources/Scripts/neo-dh-infinitetalk-kernel.py` (Kaggle kernel).
- Data: `$NEO_HOME/data/app/digital-human/lab.json` (0600) and
  `runs/<id>/` (prepared inputs, `run.log`, `result.mp4`, `gpu_seconds.txt`).

## Methods

| id | family | where | price (USD) |
| --- | --- | --- | --- |
| `musetalk-hf` | lip_sync | HF Jobs A10G via `neo compute run lip-sync-video` | ~$0.0034/s output (measured $0.11 for 33 s) |
| `infinitetalk-kaggle` | regenerate | Kaggle T4 (free quota, 30 GPU h/week) | free |
| `videoretalk-bailian` | lip_sync | `bl video retalk` (loops a short video) | 0.08 CNY/s |
| `happywan-r2v` | regenerate | `bl video ref --model happywan` 720P | 0.6 CNY/s, reference video counted up to 5 s |
| `gnm-v4-worknode` | avatar_3d | Worknode CPU; manually imported experimental 3D head | local, no cloud charge |
| `heygen-avatar`, `kling-lipsync`, `seedance`, `meta-muse` | external | import the finished mp4 | reference price only |

`lip_sync` keeps the original frames and redraws the mouth; `regenerate`
redraws the picture from the reference. No method runs a model on the Mac:
Neo Master only schedules (see the local-model rule in the owner's notes).

The runner prepares inputs with ffmpeg (16 kHz mono WAV; short side 720,
25 fps H.264 video) and then calls the remote service. The Kaggle method keeps
one private dataset `<user>/neo-dh-input` (a new version per run) and one
private kernel `<user>/neo-dh-infinitetalk`, runs one at a time (lock file),
waits for the GPU queue and pulls the result back. It needs a phone-verified
Kaggle account (without it Kaggle gives neither GPU nor internet).

## Spending and approvals

`start_run` of a paid method needs `confirm_cost_usd` at least the estimate;
the page asks the owner with the estimate before it sends that, and the WebMCP
tool is marked `consequentialHint` so an agent asks the owner first. Uploading
the selfie to a service is part of starting a run on it. `delete_run` moves
the run folder to the Trash and never deletes an imported file.

## Commands (`POST /digital-human/api/command`)

`add_source {path, kind?, label?, note?}`, `remove_source {source_id}`,
`start_run {method, video, voice, prompt?, confirm_cost_usd?}`,
`cancel_run {run_id}`, `import_result {path, method?, label?, video?, voice?,
cost_usd?, wall_s?, notes?}`, `rate_run {run_id, lip_sync?, realism?,
identity?, background?, overall?, notes?}`, `delete_run {run_id}`,
`read_log {run_id}`, `reveal {run_id | source_id}`.

Best quality is the highest rating (overall, else the mean of the four
dimensions); best value is the lowest cost per output minute among runs rated
at least 3.5.

GNM is listed as an experimental manual-import method. It preserves the input identity coefficients, not the original video pixels: the current proof-of-concept has no texture, body or source background. One-click running remains disabled until original-video compositing and language-appropriate lip motion have real acceptance evidence. This is a catalog change through the existing authenticated Digital Human gateway; the existing Compute workload owns inference and no new native inference, route, MCP tool, or provider authentication surface is introduced.
