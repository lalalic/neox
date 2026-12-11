# Neo Sprite advanced interaction — native capability contract

This hotfix follows [design-principles.md](design-principles.md), including the
Architecture Lens. It does not establish a new agent or mission runtime.

## Architectural decisions

- **Native necessity:** Window movement, SceneKit animation and microphone TCC
  belong to Neo.app. Local sprite controllers own only presentation and input.
- **Existing owner:** `VoiceSessionController` still owns Speech, TTS, command
  submission, correlation and audio cancellation. Agent/mission events remain
  owned by their producing services; the sprite only observes existing local
  MCP tool execution and capture-tour notifications.
- **Intent and surface:** A single protected `sprite` MCP facade is the native
  presentation/action interface (`act`, `status`, `stop`, `show`, `hide`). It
  reuses the existing microphone-free TTS synthesizer and local motion
  controller, not a new endpoint, credential, service, Orchestrator or job.
  Only whitelisted gestures and named screen regions are accepted, never
  arbitrary coordinates, typed UI actions, script execution or click targets.
  Remote exposure is independently owner-selected in Neo Setup.
- **Trust boundary:** Speech activation must originate from a user action and
  goes through existing microphone/Speech Recognition OS permission prompts.
  No passive listening at application launch. The user can stop listening.
- **Business vs platform:** Screen geometry, cursor avoidance, movement and
  voice animation are native UI mechanics, not persisted business/mission state.
- **Lifecycle semantics:** A successful tool call is an **operation**, not a
  completed Relay mission. Audio cancellation only cancels synthesized speech;
  accepted backend tasks keep running. Barge-in recognition should not create
  fabricated tool completion receipts.
- **Deployment:** Release via NeoY's native installer; no new PM2 dependency,
  launcher, agent job, or shared Harness code. macOS 14+ enables roaming and
  hands-free gesture entry; older macOS retains the basic sprite.

## Behavior / safety boundaries

- Idle motion travels through the entire current visible desktop in two
  dimensions: smooth diagonals, vertical travel and gentle elliptical orbit.
  Paths remain clipped to the screen, avoid the cursor, hold still if the
  pointer is over Neo, and reset after a manual drag; owner can disable roaming.
- Optional Jev 1.14 is an action selector, **not** an arbitrary remote motion
  executor: it chooses from 12 approved gesture names based on non-sensitive
  mood labels; no transcript, window coordinates or cursor data leaves the Mac.
  It is rate-limited and has deterministic offline/low-confidence fallback.
- With owner-enabled Screen-Aware Targets and existing OS AX permission,
  Neo reads a bounded, read-only Accessibility subtree of the foreground
  window. For the active Chrome Tab, it searches for the currently visible
  `AXWebArea`, then scans a bounded subset of its controls (no other tabs).
  Only generic control type, approximate nine-grid position, an ephemeral
  `e0`/`c0` ID, and an allowlisted **functional description** can be sent to
  Jev. Descriptions are fixed verbs such as `play video`, `search`, and
  `settings`, derived locally from the same AXTitle/AXHelp attributes used
  by Computer Use. Personal names, unknown strings, URLs, user input,
  passwords, screenshots, DOM contents and exact coordinates never leave Mac.
- When exactly one already CLI-owned WebHelm Session exists, the *frontmost*
  Chrome PID matches WebHelm's managed browser, and the active AXWebArea URL
  exactly matches the Session's page URL, Sprite can enrich **unique** controls
  from read-only WebHelm `page_info()`/`js()` semantics. The page must
  retain DOM focus and the identical URL **both before and after** reading;
  an AX control and DOM control must also match by role and absolute screen
  geometry, with no ambiguous overlapping target. It does not create or
  activate Tabs, read form values, take screenshots, invoke Actions, or call
  `snapshot()` (which would invalidate other WebHelm workers' element refs).
  Multiple Sessions, missing AXURL, mismatched pages, ambiguous targets,
  unavailable CLIs, failed commands and untrusted AX permissions fall back
  to the Computer Use AX role/description or nine-zone motion.
- Jev returns three independent choices: `gesture`, `destination`, and
  `arrival`. Arrival includes **sit beside object**, observe, peek, wave,
  hover or stand. Native motion moves to a nearby clear position and settles
  into that physical pose without clicking, typing or manipulating UI.
- The browser tab's local AXWebArea identity is periodically rechecked while
  approaching a web control. A changed tab, app, screen or expired target
  cancels the route; no stale targets are replayed. No background-tab crawl.
- If Accessibility permission or a renderer AXWebArea is unavailable, or Jev
  fails, Sprite still roams with local screen-region/navigation fallback.
- A right-click toggle disables foreground AX collection without disabling
  Sprite's ordinary non-interruptive movement or voice.
- Agent-directed speech, gesture and region movement can overlap for 1–20
  seconds. Sound is acknowledged only as queued; no pretend playback success.
  Mouth movement is independent of arms and legs, while user drag, hide,
  screen bounds and Reduced Motion still override agent direction.
- Real local MCP tool lifecycle and capture-tour events drive working,
  recovery, attention, celebration, and idle states. Voice capture and playback
  override locomotion so the companion stays still for conversation.
- Echo-cancelled microphone capture continues during speech output where
  supported by the audio device. Text echo filtering reduces, but cannot
  eliminate, self-interruption. Wired/Bluetooth headphones may help.
- Speech submission still requires a bound conversation and a verified backend
  submission receipt. A submitted action is never assumed completed.

## Acceptance

- Exercise 500 rapid pose/mood changes (including sit, peek, observe) without
  cumulative model position or scale drift.
- Verify that a generic control role in the active Chrome page maps to a
  temporary ID, that Jev can choose it and an arrival pose, and that the
  local planner never covers the element. Confirm invalid IDs, expired targets,
  application changes, and page identity changes invalidate the route.
- Simulate thousands of roaming steps: all desktop quadrants, vertical and
  diagonal displacement, smooth bounded orbits, cursor avoidance and holds,
  speed caps, and no motion during speaking/listening.
- Test fake-synthesizer audio echo rejection, live interruption and retained
  pending correlation after a new listening turn begins.
- Verify native build/signed install, visible moving sprite, and core MCP
  health on Neo Master. A real acoustic barge-in acceptance test also requires
  a user-permitted microphone and suitable local audio route; do not claim it
  passed based on synthetic voice tests alone.
