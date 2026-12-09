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

Build and Developer ID sign the universal macOS DMG locally using the existing
native and Harness build requirements. Use the local release command from the
repository root (the DMG name must match the app version):

```sh
python3 mac/NeoY/scripts/release-local.py notarize --dmg /path/to/Neo-X.Y.Z-macos.dmg
python3 mac/NeoY/scripts/release-local.py verify --dmg /path/to/Neo-X.Y.Z-macos.dmg
# Install the verified DMG on the authorized test Mac and verify live behavior.
python3 mac/NeoY/scripts/release-local.py publish --dmg /path/to/Neo-X.Y.Z-macos.dmg --revision HEAD
```

The notarization command uses the existing private local Apple delivery
configuration, saves the submission ID bound to the unstapled artifact hash,
and can resume a pending submission without resubmitting. The publish command
requires a valid staple, Gatekeeper acceptance, correct signer, universal
binaries and a clean checkout at the intended release revision. It verifies
uploaded bytes in a draft before publishing. Never put credentials in Git.
GitHub distributes the finished artifact; the GitHub macOS build workflow
is manual validation only. The older manual notarization workflow remains a
fallback and must not run concurrently for the same draft.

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
