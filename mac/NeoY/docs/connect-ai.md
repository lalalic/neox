# Connect your AI

Neo.app owns local installation and Remote MCP authorization. The Connect your AI entry in Setup ensures the Neo CLI and WebHelm skill, checks the public HTTPS MCP endpoint, and launches the local setup coordinator.

The coordinator owns a temporary WebHelm session at https://neo.qili2.com/setup. The unlinked, noindex selector communicates an explicit platform selection; it does not collect credentials. It is publicly reachable, not an authentication boundary. WebHelm navigates the same session to the selected platform and invokes its `setup_neo` Action. Login, permission and OAuth consent are user handoffs. Existing connectors are not replaced automatically.

On a recoverable Action error, only this invocation uses the bundled Pi healer. It exposes a bounded setup-browser tool, uses the WebHelm skill, and does not expose arbitrary shell, credentials or other skills. The model endpoint is https://api.qili2.com/v1. An independently authorized setup-model token is required (`NEO_SETUP_MODEL_TOKEN` or owner-only `~/.config/neo/setup-model-token`); do not bundle an owner token or use a WebChat-backed model. Without a suitable token the flow falls back to manual setup. The default model is `openrouter/free`; `NEO_SETUP_MODEL_ID` can select another independently available model. A dedicated fresh-install authorization flow is not yet implemented.

Verification requires a unique bootstrap command actually executed by the remote Neo shell, with matching successful terminal audit evidence. The user selects the connector and sends the provided verification message. A connector listing or assistant reply alone is not success. The temporary WebHelm session is released at completion. Z.ai currently reports unsupported until its private connector path is verified; other platforms may require account-specific capabilities.

Development checks: `node --test mac/NeoY/Tests/Scripts/connect-ai.test.mjs` from the repository root, and a native Debug build with the three coordinator/healer scripts present in the app bundle. Fresh-install OAuth, live model recovery, and full end-to-end platform verification remain release gates.
