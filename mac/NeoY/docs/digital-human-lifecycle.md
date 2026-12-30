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
