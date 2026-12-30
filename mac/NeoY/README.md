# NeoY macOS runtime

NeoY is NeoX's signed menu-bar/headless-first Mac runtime for native capture/demo, Accessibility/computer-use, phone media/handoff, trusted Mac setup, supervised local processes, and MCP federation.

Architecture work under `mac/NeoY` is governed by
[`docs/design-principles.md`](docs/design-principles.md). That document is the
canonical source for NeoY V2 principles, the Architecture Lens used in planning,
and principle-level review requirements.

Managed Harness installation and the single `NEO_ROOT` Project configuration are
specified in [Neo Harness Setup Contract](docs/neo-harness-setup-contract.md).
The staged Workspace and storage hotfix shares the native Harness config
manager and `NEO_HOME` layout. Other schemas are unchanged; live migration
requires coordinated offline verification. Use `neo config paths` to inspect
the resolved layout; the native installer owns the migration and requires
a compatible installed Harness.
Agents Relay is an external orchestration service; NeoY must not implement a
second Job/Task lifecycle or require a Neo source checkout for CLI installation.

## Neo Sprite desktop companion

Neo.app includes a lightweight, local 3D robot rendered with SceneKit in a transparent
non-activating macOS panel. It is enabled by default; toggle **Show Neo Sprite**
from the Neo menu-bar menu or hide it from the sprite's right-click menu.
Status is communicated exclusively through pose, gestures, and glow color;
no floating state labels or textual hover tooltips are used.
Drag the robot to move it, single-click to show its current status, double-click
to open Neo Setup, or right-click for controls. **Reset Sprite Position** recovers
it after a monitor arrangement change. Visibility and position are stored locally.
No model download, extra native permission, remote endpoint, or MCP tool is added.

The sprite follows **real local Neo MCP tool execution**, not guessed agent/mission
states: cyan for active operations, purple when a tool explicitly identifies
recovery/healing, green for a completed operation, orange for a failed or denied
operation, and teal for idle. Capture-tour events also affect activity. This
is not a claim that an entire Agents Relay job finished. UI notifications use
only tool ID/name/status, never input arguments, results, tokens, or credentials.
Reduced Motion is respected, and hiding the sprite pauses rendering.

### Sprite Studio on Neo Personal

The owner's browser can open `/apps/sprite-studio/` on the enrolled Neo Personal
HTTPS origin. A signed-out document navigation returns through the existing
Neo Personal browser sign-in; Dots and Dashboard keep their existing routes.
The gateway serves the bundled page, stylesheet and two scripts without a
public File Server mount. The page requests video (not audio), renders the
2D preview in the browser, and releases the camera after the shot or when the
page is left. By default no photo leaves the browser. If the owner explicitly
opts in, the next capture or import sends one resized PNG to a fixed
owner-only, same-origin cutout route. Apple Vision on the owner's Neo Master
handles one bounded request at a time in memory and returns a transparent PNG;
nothing goes to an external model or is saved by the gateway. PNG export is
not a 3D model. The desktop Sprite menu stays unchanged.

### Agent-controlled Sprite over MCP

The built-in **`sprite`** MCP tool allows an authorized agent to directly
narrate/dictate using the existing Neo Mac TTS voice, direct character gestures,
and move to named screen regions, **without** opening the microphone,
activating an app or creating a second Agent/Orchestrator.

`command=help` lists the subcommands; `command=help,args={"command":"act"}`
returns the exact `act` schema. Example:

```json
{"command":"act","args":{"say":"我带你看看右上角。","gesture":"wave","region":"upper-right","seconds":10}}
```

`act` allows 14 approved gestures (`rest`, `walk`, `run`, `glide`, `orbit`,
`hover`, `wave`, `twirl`, `jump`, `sit`, `observe`, `peek`, `focus`, `pace`),
9 screen regions, and a 1–20 second bounded command. It returns an
**accepted/queued** receipt, not a claim that audio has been heard or the
animation finished. The agent may call `status`, `stop`, `show`, and `hide`.
Speech and gesture animation can run simultaneously; the mouth is animated
independently from the limbs. The cursor, Reduce Motion, owner drag and
screen boundaries remain authoritative. No arbitrary target coordinate,
click, keyboard input, accessibility value or shell command is supported.

`voice.reply` was removed from the native MCP registration and remote tool
inventory. Agents must use `sprite act` with `say` for TTS; internal voice
session and reply correlation remain native. Previously allowed
`voice.reply` entries are dropped, never automatically granted as `sprite`.

`NeoSpriteTools.register` attaches to the **existing protected Neo MCP server**.
The `sprite` tool appears in Neo Setup's remote-tool inventory but is **not
remotely granted on new installations by default**; explicitly enable
`sprite` in the authorized Neo Remote Tools selection for remote agents.
The owner can stop or hide the Sprite immediately, and manual dragging cancels
an agent-controlled route. This does not cancel an accepted Neo/Relay task.

### Animated desktop behavior and duplex voice (macOS 14+)

Neo Sprite speaks to the **resident Codex Orchestrator** also used by Neo
Mobile. Sprite sends authorized `source=sprite` requests to Neo Models' existing
`/orchestrator-chat/messages` route; Neo Mobile's existing messages (with no
`source`) still work unchanged and use the same durable queue, conversation
thread and event stream. The resident agent contract is
`neo/agents/orchestrator.agent.md`: talk, understand and coordinate
missions, creating Relay Jobs directly rather than implementing them inside
the conversational thread. Orchestrator runs with medium reasoning effort.
Sprite listens to authenticated SSE status changes across both clients and
communicates them through **colors,
poses and movement, without floating text**. Optional OpenRouter Jev 1.14
chooses one of a small whitelist of gestures from sanitized local state;
missing/offline credentials fall back to deterministic local animations.

**Screen-aware destinations (macOS 14+):** Right-click the Sprite and toggle
**Screen-Aware Targets**. Neo reads only the geometry and generic AX roles of
visible controls in the **frontmost application**, including the **active
Chrome tab's AXWebArea accessibility subtree** when Chrome exposes it and Neo
has Accessibility permission. It does not scrape inactive tabs, screenshots, page copy, URLs, field
contents, passwords or text values. Neo locally maps simple AXTitle/AXHelp
controls into a tiny fixed vocabulary (`play video`, `search`, `settings`),
which Jev receives with an ephemeral ID and coarse category/region—not raw
titles, typed text, pixels or exact coordinates. When one already owned
WebHelm Chrome Session matches the foreground AXWebArea URL and browser PID,
read-only WebHelm labels can refine controls only when the document is
focused, its URL matches before and after the read, and AX/DOM geometries
match uniquely. No navigation, new Session, screenshot, typing, or invalidation
of another Action's snapshot element refs occurs.
It chooses a movement gesture, a nearby element or one of nine screen regions,
and an **arrival behavior** such as sit, observe, peek, wave or hover. Local
geometry safely places Neo *beside*, never on top of, a target UI control.
Target positions expire after 20 seconds, and a Chrome page target is also
invalidated when the foreground app or active Tab changes. Reading the tab AX
tree is optional and never enables Chrome accessibility or changes the user's
foreground focus. Turn the toggle off to retain region-only behavior. Some
Chrome installations/pages expose no WebArea until Chrome accessibility is
enabled; Neo falls back to native window controls and screen regions.

Native capability and behavior contract: [Neo Sprite behavior](docs/neo-sprite-behavior.md).

On modern Macs, Neo Sprite can roam freely in **two dimensions across the
visible desktop**, following smoothly interpolated, bounded waypoints; it is no
longer restricted to a horizontal strip along the bottom. It walks and runs
on diagonal routes, glides vertically, gently orbits, hovers, waves, twirls,
and jumps. Gesture selection is event-driven; while idle it can re-evaluate
roughly once a minute, not on every frame. The existing optional Jev Action
Decision Engine accepts a sanitized mood and chooses one of **12** allowlisted
gestures: `stroll`, `rest`, `glide`, `orbit`, `hover`, `focus`, `pace`, `jump`,
`celebrate`, `twirl`, `approach`, `signal`. It never receives conversation text,
credentials, cursor positions or desktop coordinates. The local engine plans
motion independently and falls back to deterministic walking if remote
decision-making is unavailable.

Neo runs when an operation needs attention, paces during recovery, and
celebrates on an observed **operation** completion. It stays put while
actively listening or speaking and pauses its route when the pointer is over
the Sprite so the owner can click it. It stays inside the current screen's
visible bounds, avoids nearby cursor positions, pauses after a manual drag,
and honors Reduce Motion. Disable **Autonomous Roaming** in the Neo menu or the
sprite's right-click menu; the setting is local and persistent. Older macOS
versions retain the basic stationary sprite.

Click the sprite to begin hands-free conversation through the shared local
Codex Orchestrator; double-click to open Setup. The microphone is **never
opened merely by showing the sprite**. Speech still uses the existing Neo
voice command/delivery contracts, not a new MCP tool or independent agent.
On a supported microphone/audio interface, the input engine enables Apple voice
processing for acoustic echo cancellation. During synthesis, input remains
live and may interrupt audio when a distinct user utterance is recognized;
likely TTS echoes are suppressed. Audio cancellation **does not** cancel an
accepted agent task. Because audio routing varies, use headphones if the UI
indicates echo cancellation is unavailable. There is no guarantee of perfect
echo suppression, and activation still requires macOS microphone and Speech
Recognition permissions. The owner can explicitly stop listening at any time.


## Agent-driven first-run setup

Compatible agents can install the public [Neo Setup Skill](../../skills/neo-setup/SKILL.md) and use it to check native readiness, diagnose permissions, and guide the official app installation. The Skill uses Neo.app's existing MCP `setup` tool; it does not invent a `neo setup` CLI or bypass macOS consent.

```sh
npx skills add lalalic/neox --skill neo-setup
```

Native app and managed Harness installation remain owned by Neo.app. For distribution requirements and current prerequisites, see [macOS distribution](docs/distribution.md).

## Runtime endpoints

- MCP: configurable local port (default `http://127.0.0.1:6767/mcp`), Bonjour `_mcp._tcp` / `NeoY`
- XChat Harness: `GET /xchat/bootstrap` returns Markdown dynamically composed by the existing `neo bootstrap` CLI from `~/.agents/AGENTS.md`, XChat rules, and `neo skill list`. No MCP Bootstrap Tool is added. On local loopback, use the endpoint directly; remote requests require an authorized `Authorization: Bearer` header (query tokens are not accepted). Responses set `Cache-Control: no-store`. Do not mount/share this private document publicly.
- Public MCP: optional Cloudflare Temporary tunnel or named-domain tunnel; the Setup window can start, stop, and test either mode
- Phone handoff: TCP `8686`, Bonjour `_neoy._tcp`, `POST /agent`
- Handoff queue: `GET /agent/peek`, `GET /agent/next?timeout=0..30`
- Handoff persistence after migration: `$NEO_HOME/state/app-handoff/inbox` (legacy `~/.neoy/inbox`)
- Local exports after migration: `$NEO_HOME/data/app/exports` (legacy Application Support/NeoY)

NeoY replaces the old Neox Tour Mac app and standalone Python `neoy-bridge.py`.

## Neo Mobile delivery

The existing gateway is the sole authorization boundary. Review acquisition
accepts the Master Access Code or a renewable, operator-approved Neo Mobile
bearer bound to the exact requested device UUID; ordinary MCP OAuth grants
cannot acquire another device's previews. Review acquisition remains app-only.

Escalation alerts submitted through the existing loopback-only `/mobile/notify`
route are persisted before APNs submission. The authenticated
`POST /mobile/escalations/acquire` route takes the enrolled device UUID and
acknowledged escalation UUIDs, and returns up to 100 pending summaries per
device. APNs submission is not proof of phone delivery. The phone persists each
summary as an Assistant chat message before acknowledging the UUID; repeated
notifications, lost acknowledgements, restarts and notification dismissal do
not duplicate or erase pending messages. Only the non-secret APNs summary is
stored, not the private escalation handoff. No new MCP tool is exposed.

## Configurable OAuth callbacks (remote MCP clients)

Neo's HTTPS MCP gateway uses OAuth 2.1 dynamic client registration and PKCE.
Dynamic registration and discovery support public clients (`token_endpoint_auth_method=none`);
client-secret authentication is not supported. Registration diagnostics record only status,
authentication method category, GET-navigation rule presence and protocol error category.
Rejected callbacks are summarized by URL structure without identifiers or credentials. To connect a new
third-party agent without modifying Swift or reinstalling Neo, register the agent's exact
HTTPS redirect URI through the authenticated `setup` tool:

```text
auth callback list
auth callback add https://agent.example/oauth/callback
auth callback remove https://agent.example/oauth/callback
# Remove a matching rule using its ID from the list:
auth callback remove chatgpt-connector
```

The native Harness ships built-in defaults in an embedded TOML catalog.
Only user differences persist in `$NEO_HOME/config.toml`:
`[[mcp.oauth.callback_overrides]]` adds or replaces a rule by ID, and
`[mcp.oauth]` `disabled_callbacks = ["rule-id"]` suppresses builtin rules.
The shared Rust config manager uses an inter-process lock and atomic CAS writes.
Existing v1/v2 JSON and full TOML callback lists migrate without changing their
effective rules, including disabled defaults and explicit empty policies.
Legacy JSON is archived as `oauth-redirects.json.migrated`.
The list response contains `callbacks`, `rules`, and a `sources` map by rule ID
(`builtin`, `custom`, or `override`).
To configure a pattern or setup-provider binding, use snake_case TOML fields
such as `path_pattern` and `get_navigation` with exact origin and full-path regex.
The generic `getNavigation` option selects a separate GET after local consent.
Invalid configuration denies new authorization rather than falling back.
Exact HTTPS DNS URLs are required for add; wildcard hosts, root-only paths,
query strings, fragments, credentials and custom ports are rejected.
Gemini custom connectors automatically support six documented Google relay
endpoints: HTTPS on `oauth-redirect.googleusercontent.com`,
`oauth-redirect-sandbox.googleusercontent.com`, and
`oauth-redirect-test.googleusercontent.com`, each with `/r/` or `/a/` followed
by `user_bound_custom-mcp-` and a 24-character lowercase hex ID or lowercase UUID.
No arbitrary Google paths or domains are accepted. Gemini consent completes the form POST locally before navigating to the validated Google relay with a GET, keeping consent credentials and the form-action policy confined to Neo.
Dynamic client registration still binds each client to its exact callback, and approval
requires the Neo token plus S256 PKCE at code exchange. No per-connector callback
configuration is required. Removing a manually configured callback blocks new OAuth grants
for that callback unless another configured rule matches it, but does **not**
revoke already-issued access/refresh tokens; revoke the client's credential separately if needed.

## One setup surface

Agent-facing runtime configuration is intentionally concentrated in one MCP tool:

```text
neoy.setup(command: String?)
```

Run `help` or `help <topic>` at runtime for the authoritative command grammar. Deployment values use the same model as the Setup window:

```text
deployment show
deployment set port <1...65535>
deployment set tunnel <off|quick|named>
deployment set tunnel-name <name>
deployment set hostname <host>
```

Changing deployment settings persists them, restarts the MCP listener after the current response completes, and reconciles the Cloudflare tunnel. The menu-bar **Setup…** window exposes the same port/tunnel values plus local/public test buttons and MCP app credentials.

Optional/product MCP providers appear as one CLI-style facade per provider
(`events` or `mcp.<server>`) and are configured in the control plane.
The single Core implementation lives in [`CoreRust`](CoreRust/README.md).
NeoY packages and separately signs `neoy-core-rust`, boots it via stdio,
validates real MCP `initialize` and `tools/list`, and versions it under
`$NEO_HOME/data/app/core/rust/versions/` after migration (legacy Application Support/NeoY/core), with atomic selection,
recovery from the signed app seed, and explicit version rollback. Node Core,
Node fallback and npm Core packages are no longer installed or loaded.
MacBridge is not a separate installed service. The gateway and native
permissions remain owned by the signed NeoY app.

NeoY explicitly authorizes only that trusted Core child at spawn time; unrelated stdio providers receive no such authorization. Federation initializes the child, requires a successful `tools/list` before publishing it as ready, routes concurrent JSON-RPC responses by request ID, removes stale registrations on an unexpected exit, and respawns with bounded backoff without restarting NeoY.

Core capabilities use compact CLI-style facades (`shell`, `terminal`, `fs`, `codex`) with exact subcommand schemas available through `command=help`; legacy MacBridge configuration is normalized out of `mcpServers`.

Swift is the signed host, public OAuth/MCP boundary, native capability owner, and MCP federation host. Cloudflare connects directly to NeoY's configured port; the legacy Node gateway/proxy scripts are not launched in the deployed topology.

Control state is schema-versioned and validated. v1 diagnostics-only state migrates explicitly to v2. Malformed state is preserved and surfaced as degraded health rather than silently discarded.

See `docs/neoy-v2-architecture.md` and `docs/neoy-v2-migration-matrix.md`.

## Existing native capabilities

Demo/capture keeps the shared primitive contract and ScreenCaptureKit recording. Accessibility/computer-use stays native because macOS TCC permissions belong to the signed app identity. NeoX phone media discovery/export and phone-to-Mac handoff remain compatible with the existing protocol.

## Ask questions MCP App

`ask_questions` accepts one required Markdown `prompt` string and returns a
private `text/html;profile=mcp-app` widget with safely escaped Markdown, a
multiline answer field, and submit/cancel controls. The app-only companion
tools `ask_questions.submit` and `ask_questions.cancel` use a random session
ID, enforce one submission, and expire unanswered sessions after ten minutes.

The initial tool call completes after registering the session so the MCP Apps
host can render its tool result. In the verified MCP Apps contract,
`ui/message` starts a new conversation turn; it does not resume a completed
tool call. Consequently, the structured answer is returned by
`ask_questions.submit` and sent through `ui/message` as a new turn. NeoY does
not claim same-turn suspension/resumption or hold the gateway request open.

## Tool-call audit

NeoY audits authenticated gateway `tools/call` requests, including native,
Core, and federated tools, in `$NEO_HOME/logs/tool-calls.jsonl` after migration
(legacy `~/Library/Logs/NeoY/tool-calls.jsonl`). A normal
call has a `started` record and a `succeeded` terminal record. Denied, invalid,
and unknown tool requests have a terminal-only record; forwarded `isError=true`
is recorded as `failed`. A Core `shell` or `terminal` result with a nonzero
`exit_code` is recorded as `warning` instead of success, without changing the
MCP response or treating it as a transport failure. Successful calls with no
command exit or exit code 0 remain `succeeded`.

Entries contain timestamps, call IDs, provenance, duration, error details,
**raw input arguments and response bodies**, and a captured exit code when
available. Treat these files as sensitive. Direct service calls that bypass
NeoY's gateway are not audited here. Directory and file permissions are `0700`
and `0600` respectively.

The writer automatically rotates `tool-calls.jsonl` before it exceeds **8 MiB**.
Machine-managed rotations use flat `tool-calls-<timestamp>-<uuid>.jsonl` filenames
next to the active file; it retains
at most **12** and deletes archives older than **7 days** on subsequent writes.
An oversized single record is replaced by an entry marked `truncated=true`,
retaining its call ID, outcome and exit code without the large raw payload.
The total size of the active log plus managed archives is bounded at about
**104 MiB**. Previously hand-archived files are migrated with distinct
archive filenames and remain outside this automatic deletion policy.

## Core background-job retention

Rust Core owns the private, automatic shell-job retention policy. Completed
jobs are retained for **72 hours or the most recent 2,000**, whichever removes
more; the hourly sweeper removes at most 1,000 verified records and never kills
an active job. Verified process creation times and groups protect live jobs;
legacy PTY records get seven days before cleanup. Relay Jobs and media are
not part of this cleanup. Core job data keeps its original internal hierarchy in the migrated app data root.

## Build and test

```bash
cd mac/NeoY
xcodegen generate
xcodebuild -project NeoY.xcodeproj -scheme NeoY -configuration Debug test CODE_SIGNING_ALLOWED=NO
```

NeoX compatibility build:

```bash
cd ../..
xcodegen generate
xcodebuild -project Neox.xcodeproj -scheme NeoxApp -configuration Debug -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO build
```

For a real Mac installed-app E2E:

```bash
cd mac/NeoY
./install-local.sh
```

The installer uses a valid Apple Development identity and installs `/Applications/Neo.app`. macOS launchd keeps NeoY alive, and NeoY directly owns the `cloudflared` child whenever remote access is enabled. PM2 is not part of the NeoY/tunnel path. Stable signing lets macOS associate one-time TCC grants with `com.neox.neoy` across local rebuilds.

For the supported clean-user source-build, first-run, and private ChatGPT MCP
connection flow, see [Clean Mac install and ChatGPT connection](docs/clean-user-install.md).

An MCP client can point its remote entry at the stable HTTPS endpoint. NeoY's MCP tools are discovered dynamically rather than duplicated in a client manifest.

NeoY can report/open permission settings, but Screen Recording, Accessibility, camera, microphone, notifications, and Local Network remain subject to macOS/user approval.


## NeoY 2.2 Core Agent Runtime

The production Core is the signed, independently supervised Rust child
[`CoreRust`](CoreRust/README.md). There is no Node Core backend.
Core status/upgrade/rollback are exposed via `neo setup core` without
changing the user-facing `shell`, `fs`, `terminal` or `codex` tool surfaces.

NeoY 2.2 keeps the privileged agent surface intentionally small:

```text
setup                  configuration/control
shell(command,args)     shell and background jobs (@lalalic/neo Core)
fs(command,args)        filesystem read/write/manage (@lalalic/neo Core)
terminal(command,args)  interactive PTY sessions (@lalalic/neo Core)
codex(command,args)     read-only Codex history (@lalalic/neo Core)
apply_file_patch         standard Git unified diff (required cwd) (@lalalic/neo Core)
cluster(command)        trusted neo-node invocation
computer(command,args)  native macOS Computer Use
demo(command,args)      demo recording/annotation
phone(command,args)     paired NeoX phone/media
tour(command,args)      Capture Tours
chatgpt(command,args)     Browser Workspace lifecycle transfer
```

The migrated Core handlers preserve their typed subcommand schemas behind the compact facades; NeoY does not
maintain a duplicate Swift shell/filesystem/PTY/Codex/patch stack. `cluster`
remains NeoY-owned. These Core surfaces are always available on
trusted/local connections. First-party
specialized capabilities remain enabled by default but can be hidden at runtime
with `neoy.setup("capability disable <name>")`.

Core tools are privileged. Direct loopback MCP calls are trusted. Requests
arriving through the public Cloudflare tunnel do not see or invoke Core tools
unless they carry the NeoY Core token. `neoy.setup("auth show")` returns the
trusted Core URL for an already-trusted local agent; treat that URL/token as a
secret.

Remote Macs are `neo-node`s and do not need NeoY or Node.js installed. A signed universal Rust Cluster runtime supports arm64 and x86_64 macOS. The normal bootstrap
contract is `cluster add <name> --ssh <user>@<host>[#port=<port>]`; port 22 is the
default. NeoY connects over that SSH endpoint, copies its bundled signed `neo-cluster-rust` runtime,
starts the node MCP runtime, establishes the node-to-NeoY MCP tunnel, verifies it, and
registers the node. For an outbound-only Mac, the user first creates an SSH reverse
tunnel that exposes the Mac's SSH port on the NeoY machine, then calls the same command
with that loopback endpoint, for example `cluster add work --ssh chengli@127.0.0.1#port=22022`.
Reverse-SSH bootstrap uses the session lifecycle, so it does not require LaunchAgent;
the mini runtime supervisor maintains its own reverse MCP tunnel after bootstrap.
`cluster pair` remains the low-level operation for an already-running MCP endpoint, and
`cluster invoke` exposes the canonical `exec` / `fs` contract while adapting to the node
transport. NeoY-to-NeoY peers are supported separately as `neoy-peer`.

### MCP setup

The Setup window has three tabs: **MCP**, **Remote**, and **Advanced**. MCP shows
the local endpoint, editable service port (default **6767**), and the client ID/token
needed to create an MCP app connection. The token can be revoked/rotated at any time;
rotation invalidates the previous token while preserving the client ID.

For Web ChatGPT, create the MCP App with the display name **`neo`** and point it at
the public **`https://<host>/mcp`** endpoint. The public endpoint publishes MCP
protected-resource and OAuth authorization-server metadata. Authorization uses the
configured Client ID with code + PKCE S256 and returns access/refresh tokens after
the local approval step. During migration NeoY adopts the previous gateway Client ID
and valid token state, so an existing configured `neo` connection continues to work
without rebuilding the connector.

Remote access can use a temporary Cloudflare address or a hostname managed by the
user's Cloudflare account. Own-domain addresses remain stable across restarts;
temporary addresses may change and can require the MCP app to be reconfigured.
Local access always receives every enabled NeoY feature. Remote access is authenticated
and `tools/list`/`tools/call` are filtered by the Features selected in the Remote tab.

## Optional feature contract

NeoY optional products are installed features rather than code compiled into NeoY. A feature is published as a versioned package with `neo-feature.json`, runtime lifecycle scripts, an MCP provider declaration, and setup bootstrap/manual assets. NeoY installs packages under `~/Library/Application Support/NeoY/products/<feature>/`, initializes an instance, and exposes the feature MCP locally. Features that require configuration enter `setup-required` and open a Browser Workspace-backed ChatGPT Temporary Chat using the packaged setup guide. The setup conversation uses the standard `setup feature ...` lifecycle commands instead of feature-specific NeoY code.

Local MCP exposes every enabled feature. Remote access is independent: built-in capabilities and installed MCP providers are explicitly selected on the Remote tab, and newly installed providers default to remote-disabled. `mcp-services` remains only a legacy compatibility identifier and is migrated away from broad remote exposure.

Family Tutor has moved to the Neo monorepo as a local Neo Project and is no longer in the Neo.app Feature catalog. The generic optional-Feature framework remains for other published packages. Retired installed records are not restarted or federated, while their private product files remain untouched.

## Required Skill maintenance

Neo.app owns required Global Skills. It installs and checks these Skills at
launch and every five minutes. It maintains Skill-owned persistent services
through the declaring Skill's setup entry point and the existing serviceman
lifecycle. It does not restart healthy services, manage unrelated PM2 processes,
or expose the required Skills as optional Features. Service failures are
recorded in the application logs. Old Events Bus installations are upgraded
only from approved sources, and legacy history services are migrated only
when their executable is recognized as owned by Events Bus. Missing locked Node runtime dependencies in approved
Events Bus installations are restored before service recovery. An optional Skill's services are maintained
only while that Skill is selected. Automatic package updates remain opt-in.

## MCP Tool Skill dependencies

The native Features screen preserves the 2.3.11 behavior: Tool Feature rows
come from the live local MCP tools/list response, with disabled tools included
so the user can re-enable them. It does not use a fixed Tool Feature list.
markcut is one of the five required Global Skills, not a selectable Feature row.
markcut.preview still requires the installed markcut Skill; the dependency
manager can restore it from the approved source if needed.

Neo.app treats declared Skill dependencies as required when a tool is discovered,
enabled, or invoked. Built-in requirements include chatgpt -> webhelm ->
daemon-service-manage and markcut.preview -> markcut. MCP providers can also
declare them in the tool's _meta.neo.requires.skills array. Neo installs
missing approved Skills through npx skills, verifies the global inventory,
and starts/health-checks WebHelm through the supported uvx webhelm entrypoint.
A temporary bootstrap browser session is closed after setup. Skills requiring
interactive account authorization still need the Setup with Agent action;
installation alone is not proof that authentication succeeded.

Automatic installation accepts only known, approved Skill sources. A user-installed
Skill with another source can satisfy a dependency, but an unknown missing source
is reported rather than fetched from an untrusted MCP declaration. Automatic
Skill updates are opt-in, run daily (checked periodically while the app runs),
and skip unowned/local developer Skills. Neo CLI and clean Git Project auto-updates
have independent opt-in controls. Unclean Projects are never reset or force-pulled.
Native Neo.app upgrades continue to require the signed installer and its rollback
checks.

Neo Project Toolkit shows each first-level Neo Project as an indented checkbox
row, without a collapsible folder. The checkbox persists inclusion in Neo's
project management and automatic updates; it is not a daemon running indicator.
Service lifecycle actions, where available, are in the row's Actions menu.

## Project file mounts

NeoY serves explicitly mounted, read-only project roots under the existing public HTTPS origin. Use the installed native Neo CLI to manage mounts:

```bash
neo files mount vlog /absolute/path/to/vlog
neo files list
neo files url /absolute/path/to/vlog/runs/2026-09-27/video.md
neo files unmount vlog
```

Mount definitions live in `$NEO_HOME/data/app/file-mounts.json` after migration and are picked up on each request without restarting NeoY. `GET` and `HEAD /files/<mount>/<relative-path>` support Range requests and cross-origin media loading. Hidden paths and symlinks escaping the mounted root are forbidden. Mounts are **public**, so register only directories that are safe to expose; avoid mounting your home directory, credential stores, or private projects. Local files are never writable over HTTP. Published Markcut assets use the ordinary `/files/markcut/` mount.

Open `/files/NAME/` to browse any mounted directory, or use `neo files url`
with a mounted directory to get its URL. Mount only folders whose visible
names and contents are intended for public access. See
[File Server](FileServer/README.md#browse-a-public-mount).

## Service identity

NeoY publishes the logical service ID `neoy/app` under the shared `<skillname>/<service-name>` convention. Its native launchd label remains `com.neox.neoy.keepalive` for existing installations, watchdog rollback, and macOS service continuity. Do not rename the signed bundle identifier or launchd label as part of logical service naming.

## Neo Mobile device registration and preview delivery

NeoY's signed native gateway has only two generic mobile endpoints:
`POST /mobile/device/register` (existing Master Access Code; optional APNs
token) and loopback-only `POST /mobile/notify` (pointer-only APNs wake-up).
Device registration occurs when an authenticated Neo Mobile connection is
established and refreshes its APNs token afterward. There is no Core Review
REST API, `review.mjs`, server-side Review Inbox history, or APNs MCP Tool.

Neo's wrapped `review.preview` creates and retains pending deliveries in
`$NEO_HOME/data/app/apns/preview-requests/` after migration (30-day
recoverability). Federated Markcut review tools publish the Neo-owned direct
names `review.preview` (agent-facing preview) and `review.preview.acquire`
(Neo Mobile app-only); `markcut.preview` and `markcut.preview.media` retain
Markcut's original names and responsibilities. The authenticated MCP `review.preview.acquire` supports
single-request acquisition, foreground list recovery, and post-import ACKs.
Neo Mobile owns the sole persistent user Review history; Relay owns only its
Task review state. A review ACK never approves or resumes a Relay Task.

## Rust file-serving sidecar

NeoY optionally runs a separate private Rust file server bundled and signed
with the app. See [`FileServer/README.md`](FileServer/README.md). NeoY stays the
sole external HTTP/MCP gateway; the Rust helper provides read-only original-media streaming,
range responses, conditional caching, exact unsampled manifest-selected normalized
media, and a private on-demand preview-transcode cache for full films or exact time slices
through the same public `/files/`, `/public/`, `/preview-files/` URLs.
Swift remains an automatic fallback if the helper cannot start or connect.
Markcut-generated previews also use the existing `/preview-files/` namespace
under `_neoy/markcut/generated/`, preserving `video.md` and the ordinary
`/files/` original-media behavior. No new MCP tools are needed. Existing mount/unmount settings,
public CORS behavior and Markcut `video.md` references are unchanged. Native
integration uses Actix Web, `actix-files::NamedFile::from_file` and `cap-std`
for race-safe capability-confined file opening. The installer signs the helper
under Neo.app; no independent supervisor or second exposed trust boundary.


## Connect your AI: private security input

Neo.app's Connect your AI coordinator creates a short-lived, one-time
Claude/Grok OAuth voucher via the loopback-only, operator-authenticated
/setup/security-input/v1/issue route. The 120-second voucher is tied to
the selected provider callback and cannot authorize ordinary MCP calls.
Neo's master credential stays in the trusted native host process.

The coordinator writes security_input_file under
~/.local/webhelm/security-inputs/ using 0700/0600 permissions.
The matching WebHelm Runtime securely fills only the issuer's authorized
token password field, consumes the file and returns a non-secret receipt.
The file and WebHelm Session must be on the same node; secure cross-node
provisioning is a separate requirement.

### Managed decision inference

Neo.app/Sprite and Neo-managed Relay use the same registered installation
key bytes, preferring `QILI_API_KEY`, with temporary read-only `NEO_API_KEY`
client fallback, or private `~/.neo/data/identity/api-key` (0600).
This cloud-service key is never treated as Neo Personal OAuth. The key is
sent directly over HTTPS to `POST /decision/v1/decisions`, with the scope
header `sprite` or `relay`; no separate session token or device invitation
flow exists. The Worker validates the existing key hash allowlist and quotas.
Neo.app writes only a credential path to
`~/.agents-relay/managed-decision.json`. Standalone Relay defaults to
deterministic Code Routing without credentials.
