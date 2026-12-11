# Connect your AI

Neo.app owns local installation and Remote MCP authorization. The Connect Neo to… menu entry ensures the Neo CLI and WebHelm skill, checks the public HTTPS MCP endpoint, and launches the local setup coordinator.

## Neo.app-owned dynamic setup catalog

Neo.app has one Connect Neo to… menu entry, which does not open the native Setup window. Setup uses the same configuration view on macOS 11 and newer, with availability guards for visual controls. While a connection is in progress, the menu can cancel it; the browser shows the platform catalog and progress. Native dialogs are reserved for required consent and unresolved connection results. It opens a managed /setup preview before local readiness and remote consent/endpoint checks. The preview is leased and kept alive during preflight; it contains no provider choices or credentials. After a single readiness check and one bulk `webhelm platform profile --all` call, native code hands the same Session to the coordinator. Older Runtime versions fall back to individual profiles; missing WebHelm falls back to opening the selector after installation. It discovers installed Official setup-neo and
status-neo Actions with the full Pilot contract, and loads per-platform
verification flags bound to the exact current MCP URL and connector name.
Only platform ID, display label and verified boolean pass through a temporary
0600 local file to the local WebHelm coordinator. No MCP keys, operator
credentials, setup session IDs or local file paths are sent to the public
website. The public /setup UI has no hardcoded provider choices; only a
locally managed Neo.app Session can inject and display its catalog.

The page distinguishes Connected, Authorize, Review permissions,
Verify connection, and Not verified. The native v2 proof store persists a
strictly allowlisted display hint, scoped to the exact MCP endpoint and
connector name, without credentials or browser account content. If a later
readback proves authorization or permissions were revoked, it invalidates
the previous verified flag. A new Tunnel invalidates old evidence. Missing local evidence
does not mean a connector is absent, including when setup-neo was run directly
outside Neo.app. Selecting a platform already connected is a safe recheck:
the provider Action owns reuse and actual verification. The page shows
connecting and final status while the provider consent flow remains
user-controlled. On success the native Neo.app receiver writes its own
verified-ai-connections record after validating the Action response against
the unchanged endpoint and connector. The site never writes verification
state itself. At the end WebHelm returns the tab to /setup and releases its
temporary Session.

The coordinator owns a temporary WebHelm session at https://neo.qili2.com/setup. The unlinked, noindex selector communicates an explicit platform selection; it does not collect credentials. It is publicly reachable, not an authentication boundary. WebHelm navigates the same session to the selected platform and invokes its `setup-neo` Action. Login, permission and OAuth consent are user handoffs. Existing connectors are not replaced automatically.

On a recoverable Action error, only this invocation uses the bundled Pi healer. It exposes Pi native `read({path,offset?,limit?})` and `webhelm_exec({code})`. Native read is restricted to canonical WebHelm Skill Markdown paths and the adapter-generated setup context; the Worker injects its setup-only system prompt and supplies logical Skill filenames instead of embedding the full document. The JS tool which passes JavaScript through stdin to the supplied WebHelm CLI using the runtime-bound Session. It loads only the WebHelm Skill, has no shell or filesystem tool, and instructs the model to avoid credentials, unrelated page data, and tab/session lifecycle operations. The dedicated model API at https://api.qili2.com/neo-setup/v1 issues a setup-only lease automatically, without a fixed expiry. The worker uses the owner OpenRouter secret and DeepSeek V4 Flash; the desktop client does not need a user API key or shared owner token. The client sends only the selected platform, HTTPS MCP endpoint, fixed neo_setup_v1 marker, and tool transcript. The Worker owns the mission prompt and validates the continuation against previously issued tool calls. The new protocol requires the corresponding Worker deployment. The general model API retains its existing API-key authentication. Enrollment remains anonymous. The Worker and local Pi adapter have no hard-coded usage quotas or overall model-call deadline. Terminal results, failures, and explicit client closure revoke the lease. Transport/schema guards and existing WebHelm runtime operation deadlines still apply. OpenRouter spending controls and Cloudflare service limits are independent. Model failure without verified browser evidence falls back to manual setup. A recovery receipt requires successful Session JS execution and a settled final JSON handoff; the original Action verifier remains independently authoritative.

The coordinator checks the installed Official setup-neo and connector-only
status-neo profiles before opening the provider. It passes endpoint, connector
name and a one-use security input path when declared by the Action. WebHelm
owns connector settings and functional MCP verification, but does not change persistent bootstrap instructions.
The Official setup-neo Action returns only `{success:true}` after its
own real nonce-bound MCP tool-call proof. Failure returns
`{success:false,message:"..."}` with optional `needs_user_action:true`
only when OAuth or permissions approval genuinely needs the owner.
The local WebHelm coordinator adds the selected platform and connector
identity to its *private* durable handoff (not the public Action output).
Neo.app validates that identity against the unchanged public MCP URL
before recording `verified=true`. It does not start a second setup or
a second verification conversation. Failed Actions retain their reasons
in Setup; only explicit `needs_user_action:true` produces an alert. Bootstrap readiness
is reported separately; unsupported persistent instructions do not invalidate
a working MCP connection. Incompatible packs fail closed before provider setup.
The temporary WebHelm Session is released at completion.

Development checks: `node --test mac/NeoY/Tests/Scripts/connect-ai.test.mjs` from the repository root, and a native Debug build with the four coordinator/healer resources present in the app bundle. The deterministic `node --test mac/NeoY/Tests/Scripts/pi-js-loop.test.mjs` test runs actual Pi with a local mock model and CLI fixture, proving multi-turn dispatch and exactly two advertised tools and the read boundary. Set `NEO_SETUP_WORKER_MODULE` to the setup-model/worker.mjs file to also test real Worker prompt injection and transcript validation against the same actual Pi process. An opt-in live Pi / Cloudflare test is available at mac/NeoY/Tests/Scripts/live-setup-heal.mjs; it uses an isolated browser CLI fixture. Fresh-install OAuth and full platform E2E verification remain release gates.

The AI connector display name is configured through `$NEO_HOME/data/app/deployment.json` as `aiConnectorName` (default `neo`). It is not the network endpoint. For a temporary parallel ChatGPT rollout, set this to `neo-new` until a real remote Neo MCP tool call has verified the replacement. Do not remove the existing active connector before that verification.

Public Neo MCP endpoint: `https://my.neo.qili2.com/mcp`. The public `https://neo.qili2.com/setup/` selector is served separately by the Neo homepage Worker; only `my.neo.qili2.com` routes MCP/OAuth to the authenticated Neo tunnel origin.

The public Neo homepage hostname is fronted by the Cloudflare Worker and must not
be claimed by the tunnel DNS manager. Neo Master deployment.json sets
publicHostname=my.neo.qili2.com with tunnelDNSHostname omitted (direct Tunnel CNAME);
Neo.app uses the former for public HTTPS and OAuth issuer metadata, but routes
the named Cloudflare tunnel only to the latter. For non-Worker deployments,
tunnelDNSHostname may be omitted and defaults to publicHostname.

For fresh Remote MCP installations, Neo.app supports two address modes:
**Temporary** creates an unauthenticated-to-Cloudflare (not unauthenticated-to-Neo)
Quick Tunnel without an account or a hostname; **Own Domain** requires a user
Cloudflare account and user-managed hostname. When `cloudflared` is missing Neo
automatically downloads a pinned, SHA-256-verified release for the host
architecture. Both routes terminate at the user's own Neo.app, never the
owner's `my.neo.qili2.com/mcp`. Before setup, the coordinator verifies that the
public OAuth resource metadata matches that endpoint and its issuer. Quick
Tunnels are temporary and lack Cloudflare SSE/uptime guarantees.

The setup Heal Agent uses the WebHelm runtime-owned system prompt and a single extra instructions field. The scoped adapter reads only relevant Skill documentation and runs WebHelm code on the borrowed Session. Raw logs and source remain local.

## Interactive login and independent coordinator

The signed-in gate stays inside the same Official setup-neo Action and Session.
The generic WebHelm progress overlay is refreshed on navigation and can cancel
login. A ten-minute login budget sits within a fifteen-minute Action deadline;
other Actions retain their existing defaults. Login does not invoke ask-user
or HealAgent. Explicit OAuth/consent is handled inside Actions. A legacy waiting_user receipt is returned as probe_required; the coordinator never calls a session handoff or retries an ambiguous write.
The coordinator defers Claude/Grok voucher issuance until the exact authorized
OAuth origin and callback have been inspected; the existing expiry and
secure_fill validation remain unchanged.

Neo.app launches the coordinator as an asynchronous child with file-backed
output. A private, exclusive run record and terminal receipt are bound to the
endpoint and connector identity. Reopening Connect Neo after a native restart
reattaches to the original coordinator, or replays its unacknowledged receipt;
only native readback/persistence acknowledges the result. No new Relay Job
or permanent daemon is introduced. If the coordinator itself died without a
receipt, report interruption and require a fresh readback, not a blind retry.

For accounts shared by multiple Neo installations, configure a distinct connector name per device. Preserve any existing different endpoint and account-wide default. A preserved default is a successful setup only after independent functional MCP verification of the explicitly selected connector.

Temporary tunnels use an endpoint-derived suffix on the configured connector name. Reuse the same name while the endpoint remains unchanged; a rotated address gets a distinct identity, and old connectors are not deleted automatically. A named tunnel is preferable for a durable connection.


## Automatic connector repair when a Quick Tunnel URL rotates (2.3.46)

The native Tunnel owner detects an actual new Quick Tunnel URL, persists it,
and invalidates old MCP proofs. If a provider had previously passed the real
remote tool verification for the same connector name, Neo.app stores that
provider in an endpoint-bound recovery queue. Only these providers are eligible.
It never creates a new connector or treats an unverified state as proof.

After local Skills, NATS/History/Relay and Official WebHelm setup contracts
are healthy, Neo.app retries the exact new HTTPS OAuth metadata and protected
MCP probe up to 40 times with eight-second gaps, cancellable whenever the
Tunnel rotates or stops, while macOS clears its negative DNS cache.
Only once those checks succeed, Neo.app
starts exactly one automatic setup-neo run per provider and URL. It uses a
new WebHelm-owned Session without foreground activation; no public
setup preview and no navigation to setup status page. It does not
modify remote MCP permissions or skip user consent. The existing coordinator
still owns the idempotent run receipt and remote MCP evidence.
Swift persists verified=true only after its authoritative receipt and after
checking endpoint and connector name have not changed again.

If the provider needs OAuth/account login, user permission review or a manual
confirmation, setup stops with typed, unverified state and the owner must
use Connect Neo to... Automatic runs are limited to one claim per
provider per distinct URL, including app restarts. A subsequent URL
rotation may try again, but unchanged failing URLs do not spin or steal focus.
Changing connector name suppresses automatic repair. No new MCP tools or
credentials are passed to public services.

## Official connector contract after bootstrap responsibility split (2.3.46)

The signed Official setup-neo output schema requires only boolean `success`.
A failure must have a nonempty message and may add `needs_user_action:true`.
The independent status-neo Action retains its detailed read-only status
contract. No bootstrap or account-wide custom instruction is part of setup.
Neo.app accepts `success:true` only from the trusted Official Action
coordinator and only for the exact unchanged platform, connector and
endpoint. A failed result never creates a verified Neo state. The
Action verifier still requires trusted nonce-challenge Helper receipts
and a current connector readback; user-facing success is not a substitute
for actual MCP proof.
