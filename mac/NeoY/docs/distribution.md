# Neo macOS distribution (P0/P1)

Source owner: `lalalic/neox`, `mac/NeoY`. Product name is **Neo**. Preserve
bundle ID `com.neox.neoy`, the native launchd service, existing MCP names,
TCC grants, and on-disk user data during this release.

## Package ownership

| Artifact | Source owner | Public identity |
| --- | --- | --- |
| macOS GUI, gateway, native permissions | `lalalic/neox` | `Neo.app`, `com.neox.neoy` |
| Agent CLI, project/skill routes | `lalalic/neo` | `@lalalic/neo`, executable `neo` |
| Federated shell/fs/PTY provider | `lalalic/neox/mac/NeoY/CoreRust` | `neoy-core-rust` signed child |
| Browser automation | `lalalic/browser-workspace` | WebHelm, independently managed |
| Durable agent tasks | `lalalic/agents-relay` | Agents Relay, independently managed |

The historical unscoped global npm package `neo` is **not** the canonical
CLI distribution. On an existing machine, Neo.app must detect that package
and report `migration_required`; it must never silently overwrite a binary
it does not own. Moving an existing installation to `@lalalic/neo` requires
an explicitly accepted migration, backup of the previous executable/package
identity, and tested rollback. Do not remove the legacy package in setup.

## Local-first release workflow (preferred)

Build and **Developer ID sign** the universal native Neo.app, Rust helpers
and pinned Neo Harness on the owner's Mac; **do not build in GitHub Actions**.
The pinned Harness revision is enforced by
`mac/NeoY/scripts/stage-native-harness.sh`.

```sh
mac/NeoY/scripts/build-release-local.sh /absolute/path/to/pinned/neo/harness /absolute/output/new-dir
```

With the existing local Apple notary credentials configured, **notarize and
publish directly from the owner Mac** using the verified distribution script.
There is no need to wait for a GitHub macOS runner:

```sh
# Execute from a clean neox checkout at the intended release commit.
# The DMG filename and app Info.plist version must match.
python3 mac/NeoY/scripts/release-local.py notarize --dmg /path/to/Neo-X.Y.Z-macos.dmg
python3 mac/NeoY/scripts/release-local.py verify --dmg /path/to/Neo-X.Y.Z-macos.dmg
python3 mac/NeoY/scripts/release-local.py publish --dmg /path/to/Neo-X.Y.Z-macos.dmg --revision HEAD
# Confirm latest release, uploaded metadata, and website's /download/mac redirect.
gh release view neo-vX.Y.Z --json isDraft,assets,url
```

`notarize` submits to Apple, checks Accepted, staples the DMG and verifies
Gatekeeper. It records a hash-bound submission receipt so the request can be
resumed safely. `publish` checks source version/revision, the Developer ID
signer and universal macOS 11 compatibility, uploads the *stapled* DMG plus
`SHA256SUMS` and `release.json` to a GitHub draft, downloads and verifies the
exact uploaded bytes, then publishes. Never publish an unsigned or unstapled
DMG. If the checkout has unrelated uncommitted work, use a clean temporary
worktree at the release commit; preserve the unrelated changes.

### Fallback: remote notarization of a local build

When local Apple notary authentication is unavailable, use the separate
`neo-macos-notarize-local.yml` workflow. **Only notarize, staple and publish in
GitHub Actions; never compile or re-sign the app remotely.** The local `stage`
command checks signatures and uploads an *unnotarized* DMG only to a draft:

```sh
python3 mac/NeoY/scripts/release-local.py stage --dmg /path/to/Neo-X.Y.Z-macos.dmg --revision HEAD
gh workflow run neo-macos-notarize-local.yml -f tag=neo-vX.Y.Z
```

Do not trigger the fallback concurrently with a local notarization/publication
for the same tag. Keep credentials out of Git and keep drafts private until
Apple acceptance and staple/Gatekeeper verification succeed.

## Release gates

1. CLI source identity and macOS package-owner collision tests pass.
2. The signed application contains the signed native Rust Core executable without requiring
   the developer's Git checkout.
3. On a clean Mac, mounting DMG and launching Neo completes with Gatekeeper
   under default settings; notarization and staple validation pass.
4. Repeat setup does not create duplicate services; a legacy `neo` binary is
   left intact and reports its migration requirement.
5. Existing Neo installations upgrade without loss of TCC identity or data.

P0/P1 source and workflow work is not evidence of gates 3-5. Those require
signed distribution credentials, fresh-install E2E, and migration testing.
Sparkle/Homebrew/automatic service upgrades belong to subsequent phases.
