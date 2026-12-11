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
- **Intent and surface:** No new MCP tools, external endpoint, credentials,
  remote permissions, or agent-facing window-position controls. Desktop events
  translate to bounded local behaviors rather than arbitrary coordinates.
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
- Real local MCP tool lifecycle and capture-tour events drive working,
  recovery, attention, celebration, and idle states. Voice capture and playback
  override locomotion so the companion stays still for conversation.
- Echo-cancelled microphone capture continues during speech output where
  supported by the audio device. Text echo filtering reduces, but cannot
  eliminate, self-interruption. Wired/Bluetooth headphones may help.
- Speech submission still requires a bound conversation and a verified backend
  submission receipt. A submitted action is never assumed completed.

## Acceptance

- Exercise 500 rapid pose/mood changes without cumulative model drift.
- Simulate thousands of roaming steps: all desktop quadrants, vertical and
  diagonal displacement, smooth bounded orbits, cursor avoidance and holds,
  speed caps, and no motion during speaking/listening.
- Test fake-synthesizer audio echo rejection, live interruption and retained
  pending correlation after a new listening turn begins.
- Verify native build/signed install, visible moving sprite, and core MCP
  health on Neo Master. A real acoustic barge-in acceptance test also requires
  a user-permitted microphone and suitable local audio route; do not claim it
  passed based on synthetic voice tests alone.
