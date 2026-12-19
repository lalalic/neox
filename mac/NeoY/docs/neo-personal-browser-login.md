# Neo Personal browser boundary (staged, opt-in)

Architecture lens: the signed NeoY gateway already owns public authentication,
route authorization and the normal Cloudflare ingress. NeoY alone issues and
validates owner-browser sessions. It delegates Dots chat to the existing
loopback adapter; it does not own product chat or create another MCP tool.
No tool, API bearer, OAuth grant, CLI credential or machine ingress is
changed. Dashboard keeps its existing trusted routes and CSRF model, now
with a dedicated dashboard proof derived from the same central session.
Device ticket issuance/redeem validation is unchanged, but on an enabled
personal host the redirect uses central owner proof rather than promoting
a device/MCP credential to a personal owner session. The previous device
path keeps its validated Dashboard/JEL destination through central sign-in.

Deploy only with operator-reviewed policy and tests. Absence of the
personal-browser directory keeps legacy file behavior. An existing but
invalid configuration fails closed on the personal host. Stage a private
0700 directory `$NEO_HOME/data/app/personal-browser` containing 0600
`policy.json` and `dots-upstream.key` (random 32 bytes, hex, no newline, owner
only). Example policy structure, not a live allowlist:

    {"enabled":true,"publicFiles":["neo-mcp.py","capture-pages/signup.html"],"privateMounts":["reviewed-private-mount"]}

Public shares are exact `/files/` paths only; no unclassified mount or alias
becomes public. Owner visits a private mount directly to browse or download.
Private files require browser top-level navigation with a central session;
no same-origin sibling fetch, iframe, worker or subresource can retrieve them.
Raw HTML and SVG are isolated; private active documents download instead of
running in the signed-in origin. Private Markcut interactive playback is NOT
implemented by this boundary. It needs scoped access to generated player,
revision JSON and media including Range requests. For explicitly public
Markcut previews, the existing publication lookup is preserved for top-level
navigation, isolated under a file CSP; every actual public asset dependency
must be independently allowlisted and playback verified. Do not cut over if
approved public launchers/media or private interactive workflows would break.

The owner mints a six-digit code on Neo Master with the existing local Dots
OTP command. Both legacy and staged services use the same authenticated
ticket format; remove the legacy edge rule during rollout, not before.
Cookie scope is Secure, HttpOnly and host-only. The server enforces 30 days
of inactivity; real browser navigation and successful authorization of
owner write intents extend it (persistence throttled to hourly). Passive
message polling does not extend it. A longer cookie envelope lets the same
cookie survive rolling writes inside the opaque page without exposing it
to JavaScript. Sign-out revokes the common server-side session immediately,
across both browser views; an old Dots capability is not accepted as a
Neo OAuth/MCP bearer. No raw grant goes in a URL, logs, File Server or script
assets. The opaque Dots document can navigate back to the central sign-in
after central cookie/capability expiry; no app-owned sign-in remains.

Rollout gate: independently audit intended shares, actual Markcut paths and
Range playback, existing service-worker scopes (no origin-wide worker),
Dashboard read/write, old /mcp, /mcp/rest, OAuth and /ota behavior, plus
trusted-browser persistent login after both app and gateway restart.
Install the compatible Dots adapter with the shared private key as the
optional fifth argument. Only then route exact Dots web paths through the
existing native ingress; preserve all machine routes. Do not create any
new tunnel, hostname or listener exposed to the Internet. For rollback,
restore the prior route/config and adapter after protecting all state;
only remove the entire opt-in directory deliberately to return to old
File Server exposure. Check protected routes and existing shares after rollback.

### Remaining compatibility work: private Markcut

The current publisher (neo/skills/mcp-wrapper/markcut-host/remote-assets.mjs)
creates a fixed player shell and fills a source-key template for
/files/markcut/revisions/<sourceHash>.browser.json. Its JSON has revisionId,
contentHash, compiled, optional variants and documents, plus compiledUrl.
Assets are embedded as URLs rather than a separate authorization manifest;
dependencies can include generated media, cache files and another mount's
/.normalized/ files. Native fallback and Rust sidecar serve static files
differently. An owner download does not authorize this subresource graph.

Next: have the existing publisher emit an integrity-checked private revision
manifest with typed exact player bundle, revision data and media dependencies;
verify the tree against canonical mounted roots and revision before activation.
Route one authorized generated preview plus manifest-indexed GET/HEAD/Range
reads; no general private HTML/JS/SVG or worker execution, wildcard CORS, or
mount-wide subresource access. Streaming media must retain real Range
behavior, not read full files into memory or attach owner credentials to
arbitrary URLs. Verify direct Markdown navigation, native fallback, cross-mount
normalized-media playback, seeking, stale or unlisted paths, old shares,
and hostile raw sibling from the intended browser before cutover. This
hotfix does not implement authorization for the private dependency graph.

### Isolated evidence

Native app build and 16 focused XCTest checks passed, including native HTTP
routing through a fixture-only loopback MCPServer, OAuth discovery/rejection,
Dashboard CSRF with central owner login, Dots-capability rejection at MCP,
shared and unlisted file behavior, persisted activity, and shared revocation.
The optional cross-repository test connected that actual native server to the
real Node Dots adapter and a disposable TLS Chrome profile. It exercised the
real OTP form, opaque Dots with no app form, hostile fetch rejection, refresh,
graceful browser close/reopen with the same persisted cookie, and sign-out.
No real owner chat, key, or public production route was used by these fixtures.
Authenticated private Markcut playback and the real owner's full public-share
inventory have not been verified and remain explicit deployment gates.

### Selected rollout: keep existing anonymous File Server

Use the explicit policy value:

    {"enabled":true,"fileExposure":"existing-public","publicFiles":[],"privateMounts":[]}

This keeps existing File Server authorization, mount/listing decisions, accepted
URLs, Rust-vs-Swift selection, published Markcut Markdown representation, CORS,
cache/conditional logic, streaming bodies and Range handling. It does not enable
a private Markcut manifest, require a file inventory, or copy the owner's files.
NeoY adds browser isolation to every response under /files/ and /public/ (including
errors, preflight and listings). The Rust reverse proxy rewrites only the bounded
response header, not transfer framing or media bytes. It strips upstream
Set-Cookie and Service-Worker-Allowed, appends sandbox without allow-same-origin,
denies file worker-script requests and suppresses referrers. Existing preview
embedding remains allowed; an arbitrary file cannot rely on same-origin DOM,
cookies, storage or service workers after this intentional boundary change.

Before issuing a central session to an existing browser, verify that no worker
covers the origin or protected routes, and reload/close any old unsandboxed File
Server documents. Use a clean browser profile for first acceptance rather than
changing browser data without permission. The existing Dashboard worker is
restricted to /dashboard/; never authorize a root-scope worker. Browser QA
exercises both native Swift fallback and Rust-sidecar response routing without
a production listener or Cloudflare connection.

Deployment order (operator only):
1. Stage the central-mode Dots adapter on loopback 8990 with the protected shared
   bridge key. Leave 8989 and its existing tunnel override untouched; keep both
   services off any other listener. They use the same existing private app
   backend, not a copied transcript or roster.
2. Install NeoY with no personal-browser policy directory, preserving prior
   native behavior. Independently compare live public routes, the existing Dots
   route and machine/OAuth contracts.
3. Stage the protected policy directory and enable selected public-preserving
   mode. Audit a clean browser and verify isolated File Server responses, real
   Markcut preview/Range and private Dashboard. The old Dots override is still
   the public Dots entry at this point.
4. Remove only the old exact Dots ingress override, letting the existing
   canonical NeoY host rule own /dots and its existing exact web API. Validate the
   revised ingress before atomic replacement. Verify actual TLS and workers,
   cookie/login, negative access, exact old public content and Markcut playback.
5. Roll back in reverse if any checks fail. Keep 8989 available for immediate
   rollback; retire only after the new route runs correctly and the operator
   approves ending the old path. Do not modify unrelated routes or credentials.

Isolated verified evidence for the selected public mode: both the real Rust
File Server and Swift fallback delivered the existing public URLs, anonymous
generated Markcut playback and seek, preview iframe, HEAD and byte Range.
The Rust positive case also verified anonymous directory listing. A real
signed-in Chromium session could read its Dashboard CSRF from a trusted
first-party page, but a public HTML sibling ran opaque and could not retrieve
Dashboard CSRF, issue an authorized Dashboard write, read Dots HTML/state
or cookies, or register a worker. The native referrer/cookie stripping
boundary was covered by exact transport header tests. Central Dots actual
Chrome OTP, reload, graceful reopen and sign-out passed in the same suite.
This evidence is from isolated synthetic fixtures, not the production edge.
Check cached pre-cutover active content and service workers before enabling
a central browser session on the real host.

### Sign-in presentation

The existing gateway owns the page because it already owns its authentication
response and security headers. This presentation-only change does not require
new native privilege, add a public route or MCP tool, persist UI state, or
change login completion, session lifetime, cookie, or file authorization. The
single first-party stylesheet is allowed by its exact content hash; the page
has no scripts, external assets, or additional trust boundary.

### Mac menu code

On a configured Neo Master use **Get A Sign-In Code** in the unlocked Neo.app desktop menu. Neo.app generates a fresh code and copies it immediately, without opening a window or prompting for a password. Paste the six-digit code at the existing Neo Personal sign-in. The menu uses the existing two-minute, one-use ticket format shared with the local Terminal fallback. A newly generated code replaces the previous code. The code is never sent to another process by a new API, printed, or added to a remote tool. The clipboard entry is cleared at expiry only if it is still the most recent clipboard write.

The local UI uses the already signed-in macOS desktop as its trust boundary; the existing gateway remains the only issuer/validator. The local action returns a code, not a completed browser sign-in. It adds no tool, HTTP route, new trust boundary, device permissions, deployment dependency, or browser session state. Neo Mobile, public files and machine authentication are unchanged.

### Paired Neo Mobile

The existing NeoY gateway verifies the selected personal HTTPS host and the currently valid, revocable device grant. Only OAuth grants originating from explicit Neo Mobile pairing approval carry the device marker; ordinary and external connector approvals do not confer browser sign-in. The existing issuer provides the same one-use ticket. No MCP tool, alternate tunnel, browser trust boundary, or new persistent client storage is added. The route returns a temporary code, not a completed sign-in, and never accepts browser cookies or a Master token. Unmarked older mobile grants may still use their existing features and can pair again for this new action.
