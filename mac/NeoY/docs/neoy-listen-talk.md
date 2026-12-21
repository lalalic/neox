# Neo Listen & Talk — Native Codex and Sprite control

Neo.app runs voice on device through the shared `Packages/DuplexVoiceKit`
(the same package Neo Mobile's Chat voice uses): Apple speech recognition and
synthesis providers, the package's sentence-merging FIFO `SpeechQueue`, and
one `AVAudioEngineVoiceIO` (`DuplexVoiceAVFoundation`) that owns both the
microphone and Sprite speech playback. Because speech plays through the same
voice-processing engine that captures the microphone, platform echo
cancellation hears exactly what the Sprite says. Speaking never opens the
microphone; hands-free keeps it open across turns until Listen & Talk stops.
No LiveKit library or server is used on the Mac.
The native microphone is enabled only by the user, through Listen & Talk or
clicking the Sprite. A recognized user utterance is submitted through the
**local resident Codex Orchestrator** shared with Neo Mobile; Neo.app receives
and speaks only the correlated final reply. Submitted is not the same as
completed or spoken. User barge-in cancels TTS without cancelling the submitted
task. The orchestrator owns its native turn lifecycle, not WebHelm Events Bus.

## Agent-facing MCP contract

The **only agent-facing Sprite speech and animation tool is `sprite`**.
`voice.reply` is retired and is not registered, advertised or remotely exposed.
Use the existing protected Neo MCP server with:

```json
{"command":"act","args":{"say":"我来解释这个功能。","gesture":"wave","region":"middle-center","seconds":8}}
```

`act` returns a queued TTS/accepted gesture receipt, not acoustic proof.
Commands are `help`, `act`, `status`, `stop`, `show`, `hide`. Speech can run
alongside any of the allowlisted Sprite gestures, and the mouth animates
independently. Screen positions are predefined regions, not arbitrary model
coordinates. Agent actions do not click, type, run shell commands, start the
microphone, or create any other job.

Remote agent use requires the owner to explicitly enable `sprite` in Neo's
Remote Tools. A previously allowed `voice.reply` is dropped during migration;
no old voice permission is silently translated into a Sprite remote grant.
The local Listen & Talk switch `voice.session` remains a native UI preference,
not a remotely callable MCP tool. Legacy disabled `voice.reply` flags retain
the disabled-voice setting until the owner re-enables Listen & Talk.

## Internal delivery and safety

The in-process VoiceSessionController retains session and correlation guards,
sequenced reply delivery, echo filtering, interruption, and native TTS.
There is no public `voice.start`, `voice.stop`, `voice.inject`, `voice.speak`,
`voice.complete` or `voice.reply` registration. These names are historical
internal test/compatibility concepts; no agent can turn on the microphone
using `sprite`.

The macOS owner can hide Sprite, stop its current move, or interrupt audio.
The Sprite obeys cursor avoidance, manual drag, screen bounds, and Reduced
Motion. An accepted existing Neo or Relay task never ends merely because the
Sprite stopped speaking or moving.

The archived October 2026 WebHelm/Project/LiveKit research and unverified
acceptance claims are preserved in `neo-voice-project-setup-evidence.md` and
are **not** the current resident Codex implementation.
