# Verified Neo.app first-install contract (macOS 11+)

Release must be a publicly downloadable, Developer ID signed and Apple notarized universal DMG. From a Mac without Neo.app, Neo CLI, WebHelm or Event Bus installations:

1. Follow `https://neo.qili2.com/` Download Neo for Mac → current published DMG, `release.json`, and `SHA256SUMS`; require SHA256 match and Gatekeeper acceptance.
2. First launch creates Core MCP listener. Neo.app installs the exact immutable signed `NeoHarness` package into the user's versioned `~/.neo/versions/harness/versions/<revision>`, activates `~/.local/bin/neo` without replacing custom launchers; `neo --help`, `neo skill list` and `neo bootstrap --json` must read real package resources. A fresh user gets starter `~/.agents/AGENTS.md` only when absent.
3. It selects existing compatible Node22 or downloads Node.js 22.23.3 from the official site with pinned SHA256 into a user-local prefix. No required Homebrew or sudo.
4. It installs and reads back all five mandatory Skills, Node WebHelm 3.x and its Official Action catalog (ChatGPT/Claude/Gemini/Grok `setup_neo`), without reusing old WebHelm state.
5. Events Bus Skill owns verified NATS binary and registers NATS + History PM2 services; Agents Relay Skill downloads the pinned, notarized independent Relay CLI/daemon and matching Agents, Workflow and Contracts, then registers its own daemon. Neo.app only reconciles PM2 registrations through the installed Skill service manager, and must prevent concurrent PM2 first-start duplicate Gods. Prime the
user-owned PM2 daemon with one serialized `pm2 ping` before reading `jlist`: the
first daemon startup emits status lines on stdout and cannot be parsed as JSON.
6. Verify all three PM2 names are online, Event Bus health reports `ok`, Relay Skill `services.mjs doctor` matches its managed argv, authenticated local MCP lists tools, unauthenticated cross-host MCP POST returns 401, and a WebHelm Session opens `https://example.com`, receives `Example Domain`, and leaves zero active Sessions.
7. User-required OAuth consent for third-party AI providers is independent; a signed download, tunnel registration or approved install is not equivalent to successful provider OAuth approval. Quick Tunnels remain ephemeral and Cloudflare's documented limitations still apply.

All cleans are bounded to explicitly known product-owned state on home98, preserving unrelated personal Chrome profiles and the independent `neo-node` management channel. Never claim full E2E without the actual public DMG readback.

## Final connector step and persisted verification status

The Neo.app menu **Connect Neo to** enumerates the installed WebHelm
`platform list` and `platform profile` Action contracts, displaying only those
with an exact `setup-neo` name and `Official` source. The list refreshes from
WebHelm whenever the submenu opens; adding or removing an Official Action
requires no compiled Neo.app platform allowlist.

Clicking an item first waits for required local Skills, Neo Rust CLI, WebHelm
and all three PM2 daemons to be healthy. The user approves Remote MCP
permissions and provider OAuth; no final connector state is inferred from
install completion, HTTP 401, provider settings pages, `probe_required`, or
`waiting_user`. A random-marker remote shell tool call with a successful
audit terminal receipt is the **only** successful verification. The menu has
**exactly two connection labels**: `已验证连通` and `未连接`. Verified evidence is
persisted user-locally (endpoint SHA-256 fingerprint and connector name, no
OAuth secrets or other intermediate states), survives app restarts, and is
not shown as current connectivity after the remote endpoint/name changes or
Remote MCP is disabled. Unverified providers remain `未连接`.

URL rotation: The per-platform saved proof is bound to the SHA-256 of the
exact active public `https://…/mcp` URL **and** connector name. When the
owner edits the endpoint or a Quick Tunnel acquires a different hostname,
Neo automatically rewrites previously known provider bindings to the new
URL with `verified=false`. The menu continues to show only `未连接` until a
new authenticated remote tool call succeeds for each provider. Upgrades
accept the previous v1 proof file without fabricating new verification. A
long-running OAuth flow that finishes after an endpoint change cannot
revalidate or rebind the stale address. The provider's existing connector
is automatically offered to its Official setup-neo Action only if previously
MCP-verified for the unchanged connector name. One attempt per new URL runs
without foreground activation; if OAuth/permissions/consent are needed,
Neo.app leaves it unverified for user review. A never-verified provider
requires manual setup and explicit consent.
