# Experimental Neo.app macOS 11 compatibility (home98)

**Branch:** `hotfix/macos11-home98-compat` (do not merge or deploy to Neo Master without review).  The main build's minimum remains macOS 14. This branch lowers XcodeGen's minimum to 11.0 solely to measure the compatibility effort and perform an isolated Intel Big Sur test.

## Architecture lens

Read with `docs/design-principles.md`. Compatibility of the signed native host, its AppKit menu, SwiftUI views, Apple API availability and owned subprocess lifecycle genuinely belongs in NeoY. Rust Core continues to own shell/filesystem/PTYS; NeoY remains the *only* authenticated external MCP gateway and Cloudflare Tunnel process owner. No MCP tool, OAuth protocol, browser platform identity, or secondary trust boundary was introduced. Optional native UIs/backends return unavailable rather than copying provider logic. A successful tunnel registration does **not** count as a successful OAuth approval or completed remote tool call; those remain separate test gates. Deployment and version-pinned helper binaries remain packaging concerns, not Core contracts.

## Implemented scope

- Builds a universal native Neo.app with `MACOSX_DEPLOYMENT_TARGET=11.0`; Intel Rust Core, FileServer and ClusterRust compile for `x86_64-apple-darwin` with `MACOSX_DEPLOYMENT_TARGET=11.0` (no Rust source fork).
- Uses a minimal AppKit status-bar menu for the experiment because `MenuBarExtra` requires macOS 13. The macOS 11 Setup is a small SwiftUI panel using the existing deployment/authorization model; macOS 14+ keeps its full Setup panel. **The experimental branch currently uses the AppKit menu on all macOS versions, so preserve the modern icon/menu behavior before merging.**
- `NeoYSleep` replaces macOS 13 `Duration` and `Task.sleep(for:)` with the back-deployed nanosecond API; `URLSession` file downloads use the completion handler supported by macOS 11.
- On macOS 11, disables ScreenCaptureKit demo recording (requires 12.3), native window screenshots (14+), rich Voice UI (14+), while retaining Unified Gateway streaming and non-streaming routes through `URLSessionDataDelegate` on macOS 11. macOS 12+ continues to use the unmodified `URLSession.AsyncBytes` streaming path. It does not disable Core MCP, OAuth or Cloudflare Tunnel.
- Retains the SHA-256 pinned Cloudflare connector selection: 2025.11.1 on macOS <15, 2026.12.0 on newer supported systems. The older binary really executes on Big Sur; 2026.12.0 fails there with the missing `_SecTrustCopyCertificateChain` symbol.
- Fixes Connect AI's public MCP probe to send an *unauthenticated POST* `tools/list`, expecting HTTP 401. The actual Neo MCP handler returns HTTP 405 for GET `/mcp`, so a GET-based 401 check was incorrect.

## Verification evidence (December 7, 2026)

- `xcodebuild ... -sdk macosx -destination generic/platform=macOS CODE_SIGNING_ALLOWED=NO build`: **PASS** at deployment target 11.0, both arm64 and x86_64 slices.
- `cargo build --release --locked --target x86_64-apple-darwin` for CoreRust, FileServer, ClusterRust, all with `MACOSX_DEPLOYMENT_TARGET=11.0`: **PASS**. `vtool` verified all three Mach-O minimums are 11.0.
- Xcode `NeoYTests/DeploymentSettingsTests`: **PASS** after updating test-only Swift clock and sleep usages to compile at target 11.0. The tests execute on the modern build host, not home98.
- On isolated **home98, macOS 11.7.9 Intel**, staged an ad-hoc-signed test bundle under `/tmp/neo-macos11-hotfix-probe/Neo.app` (never `/Applications`). The process started successfully, the bundled Intel Rust Core `0.2.9` registered its stdio provider as ready, and native TCP port 6767 listened.
- Authenticated local `POST /mcp` `tools/list`: HTTP 200 and **17 tools**, including `status` and `shell`. Unauthenticated `POST /mcp` from another machine: HTTP 401.
- **SSE regression verified on the real home98 Neo.app**, with an isolated Python Relay fixture bound to home98 loopback `127.0.0.1:8787`. From another machine, authenticated GET `/relay/api/mobile/events?cursor=1` passed through the Neo gateway and delivered `reply.text` seq 1 at 0.03s, seq 2 at 0.84s, and seq 3 at 1.64s (upstream spacing 0.8s): headers were `HTTP 200`, `Content-Type: text/event-stream; charset=utf-8`, `Transfer-Encoding: chunked`. All three arrived incrementally; no buffer-until-complete. Unauthenticated mobile events request returned HTTP 401, and a separate authenticated GET `/relay/api/mobile/jobs` returned HTTP 200 with expected JSON. Test-only processes/files and isolated token were removed afterward. The adapter uses a private serial URLSessionDataDelegate queue, acknowledges each NWConnection write before consuming the next network chunk, and sends the terminal HTTP chunk only after the final SSE data callback; cancellation closes the upstream task. macOS 12+ retains the existing `AsyncBytes` implementation.
- The same Neo.app (with its own temporary `NEO_HOME`) automatically downloaded and verified `cloudflared-2025.11.1` and established an account-free Quick Tunnel. After Cloudflare routing became available, an external machine retrieved OAuth protected-resource metadata (HTTP 200, matching dynamic public resource) and OAuth authorization-server metadata (matching dynamic issuer). Unauthenticated public `POST /mcp`: HTTP 401. Tunnel creation, DNS and successful external routing were distinct readiness events.

## Remaining gates and constraints

- **Not a public installer.** `install-local.sh` still requires current Xcode, toolchains and signing credentials. The tested executable was built and staged remotely, not compiled with Xcode on macOS 11. A separately signed distributable app/installer is required for real users.
- **Not full AI-platform OAuth E2E.** A real ChatGPT/Claude/Gemini MCP OAuth approval, remote authenticated tool invocation, reconnection and restart persistence were not demonstrated in this home98 experiment.
- **Automated Connect AI is not yet supported on the home98 Node setup.** At startup, the optional Skills inventory failed because its installed Node runtime lacks `node:util.styleText`; the Core MCP and tunnel remained healthy. Installing/updating the relevant Node/WebHelm prerequisites or offering manual OAuth configuration remains a separate requirement.
- **Own Domain** was not exercised on home98; this test used only the no-account Quick Tunnel. Quick Tunnel addresses may change and Cloudflare does not guarantee availability.
- Apple no longer maintains macOS 11. Avoid treating an experimental compatibility build as supported production security software without a separate risk decision.
- Before merge, audit modern app menu appearance, UI functionality on macOS 14+, and feature-specific `@available` guards. Also package the appropriate Intel Rust helpers and production signing identity without affecting Neo Master.

This branch establishes that **limited macOS 11 support is technically feasible without rewriting Core or OAuth**, but does not claim full installation and third-party AI-platform readiness.
