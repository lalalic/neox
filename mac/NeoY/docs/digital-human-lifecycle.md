# Digital Human Playground - lifecycle hardening

## Why
A paid submission, a local watcher, a provider job, and a playable video are
different things. The old Playground could mark any nonempty file as complete,
start before saving the run record, clear a running job on a browser-process
restart, and send a larger HF budget than the dialog displayed.

## Architecture
Keep the existing private Neo Personal HTTP surface and the Playground's run
identity. The signed gateway still owns authentication and access to local
media. Dedicated local scripts and the Worknode supervisor own provider
submission/query and process-group cleanup, not the browser. No additional
public MCP tool, provider, authentication boundary, or generic remote execution
surface is introduced. Provider receipt and user-intent ID are independent of
browser identity. "Accepted" never means "finished". Only checked result
delivery can set completed.

## Contract
- Inspect real local stream type/duration before dispatch. Reject missing,
  malformed, out-of-limit or unknown-duration sources. Check both output
  streams and expected speech span; local supervisor must decode the complete
  film before terminal success. Partial or corrupted results are not shown as
  done. Existing historical results are not rewritten.
- Persist a stable optional caller request UUID before launching. Browser starts
  always have one. Exact replay returns the same run; changed arguments or a
  removed request cannot generate again. The page retains an ambiguous
  submission and allows retry of the same ID, not an automatic fresh generation.
- Display estimated cost separately from the explicitly confirmed HF ceiling.
  The provider's reserve/minimum can be higher than a likely short-run bill;
  only the actual approved whole-cent limit reaches the HF CLI. Fixed-rate API
  methods keep an explicit estimate not a claim of an enforced provider cap.
  Unknown actual provider cost and GPU usage are not zero or inferred wall time.
- A local attempt ID is saved before starting the bundled supervisor. It owns a
  process group, private atomic running/heartbeat/terminal receipts, a bounded
  lifetime and stop marker. On app restart read the same receipt; do not repeat
  the original command. Send SIGINT first and allow provider cleanup before
  escalating. Stopping local waiting is not proof of provider cancellation.
  The user cannot delete a locally active attempt.
- VideoRetalk, HappyWan and Kaggle resume from exact provider receipts; a
  receipt-free/uncertain submission cannot automatically start another job.
  HappyWan preserves the provider-selected workspace/config without accepting
  arbitrary endpoints or exposing raw responses. Kaggle uses unique private
  input dataset and notebook IDs and pinned version 1, and only retrieves one
  declared, bounded result. The owner retains their private notebook/dataset;
  no automatic remote delete or claims of quota release.
- Worknode GNM, GNM-Maya and owner engines save the exact private run ID before
  launch; a lost launch acknowledgement triggers only readback. Transient
  status/download failures preserve the receipt and allow resume, rather than
  cancelling a job the owner did not ask to stop. SHA-256 and size validate
  remote result transfer. Only user-requested cancellation signals a marker.

## Tests and boundaries
Run the actual isolated gateway, browser, local supervisor and simulated paired
node in `Tests/Fixtures/run-dh-lifecycle.sh`, using installed Playwright and
FFmpeg. Temporary fabricated native fixture methods are never bundled in the
actual app. Provider receipt and cancellation tests run with
`python3 -m unittest discover -s mac/NeoY/Tests/Scripts -p 'test_dh_providers.py'`.
No real provider or owner media is used by these tests. Real inference quality,
provider authentication, consumption/billing, cancellation acknowledgement,
device capacity, model weights/third-party dependency availability and protocol
changes remain external readiness gates. The general HF Compute CLI is still
responsible for its own provider lease/cancel; an uncertain interrupted HF
record must be reconciled from its Compute receipt, not guessed from an empty
Playground result. Provider specific real E2E needs an approved, bounded test.
Native app deployment must wait for real ongoing jobs to finish; use the single
canonical installer path after review.

## Shared private input normalization
The actual Playground routes all runnable methods through one local
`neo_dh_media.py` preparation contract, before any remote source upload.
It writes `normalized/video.mp4`, `normalized/voice.mp3` and a private atomic
`normalized/receipt.json` beneath this exact run. Originals are unchanged;
their hashes are checked before and after processing. The receipt records
source and output geometry, frame count, duration, bytes, and SHA-256. The
UI shows the actual original → normalized media sizes.

- H.264, yuv420p, faststart, CRF28, 25 fps. Fit within 1280×720 landscape or
  720×1280 portrait, never enlarge a smaller display image, preserve display
  aspect including SAR and iPhone display-matrix rotation. Resample non-25fps
  timelines uniformly, without cutting their duration. A 25fps CFR source
  must retain its exact frame count. A still image has an explicit 5-second
  display loop. Where an already canonical source remuxes smaller than an
  encode, select the validated lossless video-only remux. Do not shorten a
  reference merely to reduce upload bytes. Existing provider-specific bounds
  (such as Worknode's 60s reference / 128MiB transfer boundary) remain separate.
- Narration's first audio stream becomes 16kHz mono, nominal 48kbps MP3.
  Compare actual media stream durations, verify full local decoding and reject
  changes beyond the bounded frame/encoder rounding tolerance. Metadata and
  unrelated audio streams are stripped. Do not upload the original WAV.
- VideoRetalk and HappyWan use the shared exact validated pair, with no second
  lossy encoding. Kaggle transfers the compressed MP3 and decodes PCM inside
  the notebook; Worknode transfers only canonical H.264+MP3, then decodes speech
  locally (GNM, GNM-Maya cues, and PCM-compatible optional owner engines).
  Bundled GNM composite skips the redundant remote input video encode when
  given verified canonical input. Independently installed owner engines retain
  their actual filename contract and control their own rendering.
- MuseTalk/Neo Compute receives the same canonical H.264+MP3. Compute then
  performs its required 24kHz PCM conversion, model-specific reference
  selection/forward-reverse reuse and currently a CRF18 transcode of the
  model input; this can increase video bytes relative to the Playground pair.
  That separate Compute transport optimization is not implied by the shared
  preparation change. The original long reference is preserved by Playground.
- Retalk's temporary asset upload timeout is based on bytes:
  `max(90, min(600, ceil(bytes / 10000) + 30))` seconds, with 20s extra
  subprocess allowance and a bounded free-stage retry. Logs show each
  actual transfer's elapsed seconds and bandwidth; no paid generation
  is submitted before both uploads are acknowledged. Measured by the
  coordinating hotfix on the real official temporary OSS endpoint:
  synthetic 2,481,279-byte MP4 uploaded with the 279s budget in 145s
  (~17 KB/s), a valid model-bound receipt, no paid generation.
- Local actual synthetic FFmpeg tests include 720×1280 25fps 80-frame video
  (4,668,214 → 595,258 bytes) and 3.16s stereo PCM (557,502 → 19,700 bytes),
  same original frame span and narration duration within codec padding.
  Additional tests verify 30→25fps conversion, smaller non-upscaled inputs,
  rotated/anamorphic geometry, stills, digest tampering and invalid-input
  rejection. These measurements are synthetic, not claims about all footage.
