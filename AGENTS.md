# AGENTS.md — machine-room notes for working on Neox

Instructions for coding agents (and humans) modifying this repo.

## What this is

`Neox` — a headless iPhone app that serves the phone's photo/video library to
desktop agents over MCP. The app consumes `AppCopilotKit` for reusable UI
automation and demo tools; domain MCP behavior remains in `Neox/Server/`.

## Neo Mobile RN-only build and UI contract

- React Native + Expo is the **only supported UI/build** for Neo Mobile. `project.yml` must generate the RN-enabled `NeoxApp` target with CocoaPods, Expo modules and bundled JavaScript; `scripts/testflight.py install --launch` must regenerate with XcodeGen, integrate CocoaPods, and install from `Neox.xcworkspace` (never the Swift-only project). Never regenerate, install, release or present an older Swift-only `NeoxApp` as current. `project.yml` is the sole XcodeGen source, including the dedicated RN UI test scheme.
- Chat, Jobs, Review Inbox and Connector are React Native screens. Do not silently replace any of them with legacy SwiftUI when RN is unavailable; show an explicit recoverable startup error and diagnose the RN runtime. Keep Swift only for necessary system-owned services and protected native workflows, such as Keychain/OAuth, device connectivity, voice/camera, files, Markcut protected preview and final approval.
- For `Get A Sign-In Code`, an existing Neo Mobile connection lacking code authority may request one explicit approval through the existing Mac confirmation sheet. Compare the phone’s confirmation number before allowing. Bind only the exact live OAuth grant family and device to browser-code issuance; do not replace credentials, require re-pairing, or grant Neo Mobile Dots or generic MCP permissions. Legacy OAuth enrollment by itself cannot mint a Personal sign-in code. Never transmit credentials to JavaScript.
- **Connector → Settings → Updates** is the sole version/update screen. Show the installed app version/build and running native runtime and UI release timestamp in the phone's local time when available; omit release IDs; distinguish a running JS bundle from an update pending download. Show a short current-version summary on the Updates menu row. Do not create a separate Version menu.
- Validate the effective generated Xcode settings and embedded RN bundle, run mobile typecheck/tests and relevant native checks, then verify real installed iPhone UI and version readback before claiming live. Preserve Keychain and app data; use in-place signed installation and never mistake an `xcrun devicectl` install acknowledgment for verified UI state.

## Neo Mobile Jobs and activity

The Jobs tab consumes the selected Master's authenticated Chat Gateway rather than Relay storage or untrusted event payloads. Keep active Jobs first, rotate the running job icon clockwise (no opacity pulse; respect Reduce Motion), and show a single-line truncated title in the job list and the compact chevron back button and full wrapping title together in one fixed job-detail header row that returns to the Jobs list when tapped anywhere, with each job’s repository/ID, status, and durable creation timestamp (not last update) on one metadata row, and read only the canonical, credential-redacted Dashboard event history from `/relay/api/events` scoped by repository and Job ID. Never fall back to legacy history or synthesize event IDs. For a task event whose message equals its type, display the first nonblank reason, evidence, phase, or original message. Abbreviate full commit SHAs in timeline text to their last six characters; retain full canonical identities and event details internally, but do not display the event details disclosure in the timeline. Event rows load silently and display task captions as `ID: title` using the authenticated, repository-scoped task-title view; omit task captions for job-only events and display ID alone when a title is unavailable. Tint event icons red for the Troubleshooter task and green for the Final Review task, based on the scoped task title; other icons remain secondary. Offer cancellation only when the gateway explicitly advertises it, confirm the owner's intent, scope the request by exact repository and Job ID, and require an authoritative cancelled readback. Preserve the last successful snapshot during transient gateway failures. Test older gateways with no cancellation capability and cross-repository Job ID collisions. See the Jobs section in README.md and Neo's chat-gateway Skill.

## Neo Mobile online status

Bonjour discovery only shows whether a Master is **nearby**. It is not evidence that an authenticated Neo HTTPS gateway is offline. Keep the user-selected Master visible while away from its LAN and probe its saved HTTPS MCP endpoint using the existing Keychain token. Only a successful authenticated response establishes Remote **Online**. A failed probe is a connection/credential issue, not proof the Mac is powered off. Never copy or redirect an existing token to a Bonjour-advertised URL without prior credential binding. Verify with iOS Simulator UI/state tests; claim the installed phone is fixed only after a real authenticated phone connection is verified.

For Cloudflare public hostname add/change/remove on Neo Master, follow the
[Neo.app shared-tunnel runbook](mac/NeoY/docs/shared-cloudflare-tunnel.md).
Neo.app owns the only connector; edit its live YAML rather than launching a
new tunnel or rebuilding the app. A new hostname also requires Cloudflare DNS.

## NeoY v2 architecture rules

For any work under `mac/NeoY`, the canonical architecture contract is
`mac/NeoY/docs/design-principles.md`. Read it before planning, implementation,
or review. Do not maintain another copy of the principles in this file.

Before implementation, the plan MUST answer the task-relevant Architecture Lens
questions from that document. At minimum, explicitly state:

- whether the capability truly requires NeoY's process, TCC/native privileges,
  or device-local lifecycle;
- whether an existing service/runtime already owns the capability;
- whether the proposed public contract exposes user intent or leaks an internal
  primitive;
- whether the change expands the external MCP surface, and why that expansion is
  necessary;
- whether browser/platform mechanics or UI identity are leaking into product or
  gateway state;
- whether submission acknowledgement is being confused with final completion.

During review, verify those answers against the actual diff. A review is not
complete if it only checks code correctness while ignoring a violated applicable
NeoY design principle.

### NeoY local deployment completion contract

UI review lesson: Remote MCP address selection is only a draft until explicit
Apply. Changing exposure permissions must never save a pending address or mode.
Keep optional toolkit installation separate from mandatory bootstrap skills.
Feature UI must preserve the published-package catalog; native MCP toggles use
the existing control-plane capability owner, not the remote exposure allowlist.

Native Accessibility presses that trigger SwiftUI button actions must execute on
the main actor; off-main AXPress can crash Neo.app.

PR merge is **not** completion for a NeoY change that must be applied locally.
Choose the deployment path by what changed; do not rebuild/reinstall the native app
for a Runtime-only change.

**Runtime-only path** — use this when the change is confined to
`mac/NeoY/Runtime/**` and does not change Swift, app resources, entitlements,
launchd/install configuration, signing, or the native app bundle:

1. Fast-forward the canonical local checkout to merged `origin/main`.
2. Do **not** run `mac/NeoY/install-local.sh`. Package the changed Core Runtime
   with a version newer than the active managed release, then use Neo setup's
   `core upgrade <absolute-tgz-path>` for probe, activation, and provider reconnect.
3. Verify the activated Core version, provider readiness, and MCP behavior.
   Do not restart the Neo app for a Runtime-only change.

**Native-app path** — use this when Swift, UI, app resources, entitlements,
permissions, launch behavior, installer/launchd configuration, signing, or the
application bundle changes:

1. Fast-forward the canonical local checkout to merged `origin/main`.
2. Run `mac/NeoY/install-local.sh` **directly, exactly once**, from that canonical
   checkout. The script already performs tests, build, signing, staging, backup,
   app replacement, launchd restart, health verification, and rollback protection.
3. Never wrap `install-local.sh` in `launchctl submit`, a KeepAlive job, PM2, cron,
   a retry loop, or any other supervisor/background job that may re-run it. A
   supervised installer repeatedly stops/replaces/restarts NeoY and causes a
   start/stop loop.
4. Do not bypass the installer with ad-hoc `killall`, direct app copying, Xcode Run,
   or a different signing identity. `upgrade-watchdog.sh` is an internal rollback
   helper used by `install-local.sh`; it is not a manual restart command.
5. Verify the installed NeoY is healthy after deployment, including MCP
   connectivity and any task-relevant UI/runtime behavior. Treat rollback or failed
   post-deploy health verification as deployment failure.

The orchestrator should perform the appropriate path itself; the user should not
need to separately ask to apply or restart NeoY after a Job finishes.
`/Applications/Neo.app` remains the single macOS permission identity (bundle ID
`com.neox.neoy`).

## Repo layout

```
project.yml                  XcodeGen manifest — project/target/scheme = NeoxApp
Neox/
  App/
    NeoxApp.swift            @main; owns ServerController and four tabs:
                             Chat, Jobs, Review Inbox, Connector
    RelayJobsView.swift      authenticated Relay Jobs and safe activity/cancel UI
    StatusScreen.swift       Connector: endpoint, Siri/Shortcuts handoff,
                             preview, tool list, request log, Photos/export actions
  Server/
    MCPServer.swift          hand-rolled HTTP server on NWListener:
                             JSON-RPC 2.0 at POST /mcp (initialize, tools/list,
                             tools/call, ping), Range-streamed GET /files/,
                             Bonjour advertise (_mcp._tcp), onToolCall hook
    Tool.swift               ToolDefinition / JSONValue (AppAgent-style types)
    ServerController.swift   lifecycle singleton; registers all tools; serves
                             exportsDir at /files/; request log publisher
    DebugTools.swift         agent.handoff — self-test of the phone→bridge
                             handoff path (not part of the media workflow)
    MediaTools.swift         media.search / media.export / media.clear;
                             search supports vision-index filters (has_label /
                             has_text / with_people) + per-row `vision` summary
    VisionTools.swift        media.meta / media.thumbnail / vision.* /
                             video.* (Vision, Speech, AVFoundation)
    VisionIndex.swift        persistent per-asset vision analysis store
                             (actor VisionIndexStore → vision-index.json) +
                             VisionIndexer batch engine + search/meta helpers
  Intents/
    RunAgentIntent.swift     "Run Agent Task": ensure server, compose handoff
                             message, Bonjour-discover the agent bridge and
                             POST to it (clipboard/output fallback);
                             openAppWhenRun (foregrounds for unattended runs);
                             Photos preflight
    AgentBridge.swift        phone-side half of the bridge contract:
                             NWBrowser(_neoy._tcp, TXT host=machine name) →
                             raw-HTTP POST over
                             NWConnection (Gate one-shot latch for races)
    AnalyzeMediaIntent.swift "Analyze Media": batch vision index (days/redo
                             parameters), dialog reports the summary
    AgentHandoff.swift       the ONLY place the agent handoff message is built
                             (instruction + MCP URL; no reasoning here)
    NeoxShortcuts.swift      Siri phrases ("create a vlog with Neox",
                             "analyze my media with Neox", …)
  (AppCopilotKit Swift Package) `agent.pilot`, `agent.demo`, UI scanner,
                             demo runtime/overlay; never vendor copies here.
  Info.plist                 display name, Bonjour service, permission strings
  Neox.entitlements          intentionally empty dict — real entitlements come
                             from the provisioning profile at signing
NeoxTests/                   XCTests hosted in the app; use the NeoxApp scheme
skills/
  neox-phone-mcp/             agent-facing skill: concise workflow in
                             SKILL.md, with protocol/troubleshooting
                             references, executable bridge script, and evals.
scripts/testflight.py        shared apple-delivery wrapper: direct install or authorized TestFlight release
```

Hard rules:

- **Use the public AppCopilotKit Swift Package** at
  `https://github.com/lalalic/app-copilot-kit` for UI testing and demo support.
  Import it through the XcodeGen `project.yml` SPM dependency; do not duplicate
  the `AgentKit` sources. Neox keeps its existing media MCP server (files/ranges)
  and registers `AppAgentToolProvider().tools` from the shared package.
  `RoyalVNCKit` is a separate existing dependency; avoid unnecessary packages.
- **Only expose UI control in trusted development/demo conditions.** Do not
  advertise an unauthenticated agent.pilot endpoint on untrusted networks.
- **No base64 media in tool results.** Write files into `exportsDir` and return
  `/files/<name>` URLs; the server range-streams them.
- **English + Swifty naming**, dot-namespaced tool names (`media.search`).
- Do not import or vendor obsolete `copilot-ios` sources; use `AppCopilotKit`.

## Self-testing on the device

The app embeds its own automation: after deploy, drive and verify the UI from
the Mac over MCP — `agent.pilot` with `snapshot`/`tap`/`type`/`screenshot` and
`agent.demo` for visual overlays. Use the discovered `iphone-helm` Skill for physical-device automation.

## Regenerating / building locally

```bash
xcodegen generate            # Neox.xcodeproj is NOT committed
xcodebuild -project Neox.xcodeproj -scheme NeoxApp -sdk iphonesimulator \
  -configuration Debug CODE_SIGNING_ALLOWED=NO -derivedDataPath build-sim build
```

(`Neox.xcodeproj`, `build/`, `build-sim/` are all gitignored.)

## Adding a tool

1. Add a `ToolDefinition` in `MediaTools.swift` or `VisionTools.swift`
   (schema via the `schema()` / `stringProp()` helpers).
2. Handler signature: `(JSONValue) async throws -> String` — return compact
   JSON (`MediaTools.jsonString([…])`) or an error string starting with
   `Error: `.
3. Reuse shared plumbing: `MediaTools.asset(id:)` (auth+fetch),
   `MediaTools.requestImage(_:maxSide:)` (upright CGImage),
   `MediaTools.writeOriginal(asset:to:)` (iCloud-aware original export).
4. The tool auto-appears in `tools/list` and on the status screen
   (`server.toolNames`). No other registration.

## Gotchas learned the hard way

- **PHAsset has no `.orientation`.** `PHImageManager.requestImage` returns
  upright CGImages, so Vision handlers use `.up`.
- **`PHImageRequestOptions` has no `targetSize`** — pass it to
  `requestImage(for:targetSize:…)`.
- **`SFSpeechRecognizer` never fires `isFinal` for speech-less clips** —
  `video.transcribe` guards with `OnceContinuation` + a 90 s watchdog. Keep
  that guard when touching transcribe.
- Never resume a continuation twice; use the existing `OnceContinuation`.
- Image "markers": a tool result string starting `b64:<mime>,` is delivered as
  an MCP image content block; everything else is text.
- **Swift 6 + continuations:** resuming with a non-Sendable value (e.g.
  `AVAsset`) across `withCheckedThrowingContinuation` is a data-race error —
  wrap in the local `SendableBox` (see `VisionIndex.swift`).
- **Swift 6 + locks:** `NSLock` lock/unlock are unavailable from async context
  (`ManagedAtomic` would break the no-deps rule) — guard cross-suspension
  state with a tiny actor gate instead (see `VisionIndexer.RunGate`).
- **App Intents:** `@Parameter` defaults must be compile-time literals
  (constant refs fail); string params can't be Siri phrase placeholders (only
  AppEntity/AppEnum); arg order is `title:` → `description:` → `default:`.
- **Vision index:** batch OCR uses `.accurate` on purpose (search recall beats
  speed; runs are once-per-asset). `total_indexed` must be read from
  `store.totalCount` *after* the run — incrementing per-asset double-counts
  on `redo`.

Completed Job rows have a JEL swipe action opening the exact Job’s canonical lifecycle chart in an in-app sheet, using the selected Master’s authenticated `/relay/api/mobile/job-jel` endpoint. Render in an isolated local WebView with bundled Mermaid, no browser login, external navigation, network access, native bridges or credentials in the renderer. Job list swipe actions include Cancel, Pause and Recover only when the authenticated gateway advertises the corresponding capability. Recover resumes a durably paused Job; use the scoped mobile pause/resume endpoints, reject mismatched receipts and never infer authorization from a display status.

## Neo Mobile: OTA-first architecture and delivery

Default to the signed React Native JS/TypeScript bundle and validated configuration for UI, navigation, business logic and service clients/endpoints; keep Swift a minimal stable host for native-only capabilities and security boundaries. Do not add a native dependency, hard-coded mutable service URL or new Swift workflow when the existing OTA-compatible interface suffices. Classify every mobile change as configuration/server-only, JS OTA, or native-required before implementation; justify any native requirement. Follow [Neo Mobile OTA principles](docs/neo-mobile-ota-principles.md) for design, Apple policy, security and release acceptance. Prefer updating the already installed compatible app without Xcode, version/build bumps or App Store submissions when permitted.

## Physical iPhone development and verification

**Native or review-required delivery policy (not for eligible OTA or documentation-only changes):** When an authorized physical iPhone is available, directly install the intended revision with `apple-delivery` and verify the requested behavior on the device. If no authorized physical iPhone is available, deliver the intended revision via `scripts/testflight.py release --bump` to the configured existing internal TestFlight group, following the Skill's release and compliance gates. This policy authorizes internal TestFlight distribution for requested iOS delivery when no device is available; never publish externally. Verify internal build availability, and mark physical-device acceptance `NOT_RUN` until the device can be tested. A failed local build, signing, install or automation check is not a reason to switch to TestFlight. For ordinary implementation/review, physical-device verification is optional under the shared apple-delivery Skill; after a genuine install attempt and bounded diagnosis, record NOT_RUN and the concrete blocker, and continue with applicable simulator/unit/integration evidence. Do not require a separate owner handoff solely for a skipped optional device check. Explicit physical-device acceptance or an actual iPhone delivery request still requires verified evidence.

When a native installation is required for development and QA on the physical iPhone, **use the shared `apple-delivery` Skill**. Discover it with `neo skill list --project "$PWD"` and read its current manual before installing. Run from this repository:

```bash
scripts/testflight.py install --dry-run
scripts/testflight.py install --launch
```

The direct-install command checks the paired device and development signing, builds for generic iOS, installs using CoreDevice, and verifies the installed bundle ID and version/build. It does not bump build numbers, upload to App Store Connect, or require TestFlight. Use `--device COREDEVICE_ID` if more than one eligible iPhone is connected. Use `--app /absolute/path/to/App.app` only for an already signed matching build. Follow the Skill for Keychain errors, bounded retry, and explicit provisioning updates; never hard-code passwords or bypass signing. TestFlight `release` remains a separate internal distribution operation under the delivery policy above, not a workaround for local installation.

If installation succeeds, use the `iphone-helm` Skill to verify the real iPhone UI and live backend when available. Install the matching NeoY gateway when the change affects it. A build, install, launch, or simulator pass does not satisfy physical-device acceptance; report any blocked real-device check separately.

## Project learnings

- 2026-10-29: Required Neo Global Skills are infrastructure, not selectable Features or a Features-page diagnostic panel. Reconcile their installation, declared service registrations and PM2 health in the Neo.app detached startup loop; let Skill-owned setup and serviceman define/restart services, and verify live PM2 state without touching unrelated services.

- 2026-10-29: Tool Feature rows must remain derived from live tools/list (2.3.11 contract), never from a static capability array; Skill requirements are separate trusted-source metadata with explicit install/readback/health verification. Project checkbox inclusion is separate from daemon status, and unowned Skill sources must not be overwritten during automatic updates.

- 2026-10-23: Installer output and XcodeGen settings are authoritative for the app bundle's display/install name; update onboarding docs from those sources instead of carrying forward the historical `/Applications/NeoY.app` path.
- 2026-10-10: NeoY deployment has two distinct paths: Runtime-only changes are applied by recycling the Core provider because Runtime is loaded directly from the canonical repo; native-app changes use `mac/NeoY/install-local.sh` exactly once. Never supervise or retry-loop the installer with launchd/PM2/cron.
- 2026-10-10: For high-frequency Core filesystem work, keep one `fs` facade and reuse bounded agent-proven edit/grep/find internals; pin and checksum native search binaries while NeoY retains path, audit, permission, and packaging ownership.
- 2026-09-27: For user-owned iCloud Drive workflows, prefer a native Files folder picker plus a persisted security-scoped bookmark over adding an app-owned iCloud container when the app only needs user-selected folder access. Write cross-device ready markers only after all referenced media bytes are complete.
- 2026-10-03: A trusted bundled stdio provider must receive its authorization only at NeoY's spawn boundary, and its supervisor must unpublish stale tools, reinitialize, probe `tools/list`, and republish after child replacement; process launch alone is not provider readiness.

## Health check after deploy

```bash
curl --max-time 5 http://<phone-ip>:9223/ | jq            # server banner
curl -s -X POST http://<phone-ip>:9223/mcp -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}' | jq '.result.tools[].name'
```

Phone IP is on the status screen; Bonjour `neox._mcp._tcp` also advertises it.

## NeoY MCP tool-call audit

The canonical MCP tool-call lifecycle log is `~/Library/Logs/NeoY/tool-calls.jsonl`. Use it to investigate calls, correlating `call_id`, `tool`, `time`, `phase` (`started`/`terminal`), `status`, `duration_ms`, and `error.code`. For handler failures, inspect `error.type`, `error.domain`, and `error.number` to identify the failing subsystem without logging raw exception messages or secrets. A `status=failed` terminal entry indicates an MCP-level failure; `status=succeeded` does **not** prove an executed shell command returned exit code zero. When necessary correlate with the shell job metadata and stdout/stderr files under `~/Library/Application Support/NeoY/core/jobs/` using the job ID. Never infer that a `running` shell response indicates failure or non-execution; its process continues after the synchronous wait; inspect the job before retrying mutations.

NeoY Core's separate `~/Library/Logs/NeoY/Core/audit.jsonl` audit writer is retired; do not consult or recreate it. Prefer reporting aggregate counts and redacted diagnostics rather than exposing prompts, credentials, or complete shell arguments. Historical entries may have been cleared.

NeoY `shell.exec` `timeout_ms` controls synchronous waiting only. If a command is still executing when that wait expires, the tool returns `status=running` with a durable `jobId`; **never rerun a side-effecting command** merely because its wait elapsed. Query `shell.job_status` (`shell_job_status`) for the same ID. Explicit `shell.job_kill` (`shell_job_kill`) is required to terminate it. `timeout_ms=0` returns immediately.

Raw MCP auditing: `tool-calls.jsonl` records the complete JSON input at start and returned JSON output at completion, plus error messages, duration and exit code when present. Core `content` is the exception: its audit keeps lifecycle metadata, not paths or media. Other entries can contain tokens, personal data and command output; restrict access (directory `0700`, file `0600`) and never paste raw contents into public reports.

Patch tool lesson (2026-10-26): Published JSON Schema `required` fields are not a substitute for checking arguments at the MCP ingress. For `apply_file_patch`, validate `patch` and `cwd` before dispatch and map nonzero `git apply` exits to MCP `isError:true`; audit status must reflect actual tool failure, not merely successful RPC transport.
