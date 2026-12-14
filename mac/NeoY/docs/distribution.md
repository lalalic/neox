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

## Local-first release workflow

The native app and universal Rust/Harness helpers must be **built locally**,
then signed by the owner's Developer ID certificate. Use the pinned Neo
Harness revision required by `mac/NeoY/scripts/stage-native-harness.sh`:

```sh
mac/NeoY/scripts/build-release-local.sh /absolute/path/to/pinned/neo/harness /absolute/output/new-dir
```
 GitHub Actions must not
compile or re-sign Neo.app. Upload a locally built signed DMG to a **draft**
GitHub Release; the `neo-macos-notarize-local.yml` action verifies the signed
bytes, submits them to Apple, staples the DMG, regenerates SHA256SUMS, and
publishes only after Gatekeeper acceptance.

```sh
# Run from the clean neox checkout at the versioned release commit.
# The DMG name and app Info.plist version must agree.
python3 mac/NeoY/scripts/release-local.py stage --dmg /path/to/Neo-X.Y.Z-macos.dmg --revision HEAD
gh workflow run neo-macos-notarize-local.yml -f tag=neo-vX.Y.Z
# Verify the workflow and public release are successful before announcing it.
gh release view neo-vX.Y.Z --json isDraft,assets,url
```

The local `stage` command checks the Developer ID signature, Team ID, bundle
version, universal macOS 11 binaries, published source commit, and clean
checkout. It creates or reuses only a matching draft and downloads the uploaded
bytes to verify SHA256 and metadata. It **never** publishes the draft. GitHub
is a notarization/distribution pipeline, not a source build environment.

The existing `release-local.py notarize`, `verify`, and `publish` commands are
still available for a fully local notarization fallback **when private local Apple notary credentials are configured**, but must not run in
parallel with the draft notarization workflow for the same DMG. Never put
release credentials in Git or publish an unsigned/unstapled artifact.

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
