---
name: neo-setup
description: Install, configure, diagnose or repair Neo.app and its native Neo MCP/Harness on macOS. Use for first-run setup, macOS permissions, MCP readiness, project root, optional features, and safe upgrades; avoid replacing the owner's existing installation.
---

# Neo Setup — native macOS agent onboarding

Use this Skill when the user asks to **install Neo, set up Neo, verify Neo readiness, configure features/permissions, or repair a broken Neo installation**. Neo.app is the native owner of app installation, macOS permissions, the authenticated MCP gateway and managed Harness. Never implement those responsibilities via a second unmanaged daemon.

## 1. Inspect before changing anything

1. Confirm the target is a supported **macOS** host. Distinguish a fresh host from one with Neo.app already installed; never assume this machine is the user's intended target.
2. When Neo MCP is available, call its existing **`setup` tool** with `command: "status"`, then `command: "help"` and only relevant subcommands such as `permissions status`, `core status`, `feature list` and `mcp list`. The runtime's returned help is authoritative. This is an MCP tool, **not** a `neo setup` CLI subcommand.
3. For an existing CLI installation, inspect `command -v neo`, `neo status`, and, when appropriate, `neo bootstrap`. The CLI is a separately managed Neo Harness; CLI presence alone does not prove the Neo.app gateway or macOS permissions are ready.
4. Report app version, native gateway state, Harness status, missing permissions and selected workspace. Never print bearer tokens, OAuth secrets, profile files or unrelated project data.

## 2. Fresh installation

1. Check the official [Neo macOS releases](https://github.com/lalalic/neox/releases) for an actual downloadable **signed and notarized** Neo.app DMG and its accompanying checksum. Compare the chosen release with any installed app; never downgrade or replace an existing installation simply because a release is tagged latest.
2. On a fresh host with the user's permission, download the release, verify its SHA-256 against the published checksum, inspect the app signature/notarization, then present the native install/launch step. Do not use a repository checkout or `mac/NeoY/install-local.sh` as a consumer installer. Never bypass Gatekeeper or macOS TCC prompts.
3. Open Neo.app and complete its **native** first-run Setup. Neo.app installs or repairs its managed Harness and shared Skills, and configures the MCP provider. Some releases may still require existing Node/npm or developer tooling; report such prerequisites rather than promising zero-dependency installation.
4. Neo.app's **NEO_ROOT** is the user-selected parent folder for independent project Git repositories. Read the current setting before proposing a change; do not migrate or move existing projects or private Runs automatically.

## 3. Guided configuration (only requested changes)

Use the existing Neo MCP `setup` control surface for the *specific* requested operation: obtain exact grammar with `help <topic>`; inspect current state; execute the smallest change; read back the result. Permissions are granted by the user via macOS System Settings, not silently by an agent. Optional features and remote/public MCP access are **opt-in**, never a first-run default. Do not create new OAuth callbacks, public tunnels, cloud resources, or cross-device pairing without the user's explicit authorization.

For persistent problems, use the native Setup tool's diagnostics. Never restart Neo.app or its MCP gateway just to test a feature. Upgrades must follow the installed app's approved update path, preserving its bundle identity, data and permissions; do not replace the app's managed CLI with an unscoped npm package named `neo`.

## 4. Verify and report

- Neo MCP `setup status` reports native state `ready` and an authenticated local MCP endpoint; read back the selected permissions and requested feature status.
- Neo Harness `neo status` succeeds, the CLI/Skills can be discovered with `neo bootstrap`, and `neo config workspace` (when available) agrees with the intended project root. Do not assume a successful package download proves an app is running.
- Report: target Mac, installed app version, Harness readiness, MCP reachability, permission blockers and each requested feature's confirmed state. If the user must approve a native permission dialog, state the exact outstanding action without pretending it succeeded.

## Safety and ownership

Authoritative source: [Neo.app Setup contract](https://github.com/lalalic/neox/blob/main/mac/NeoY/docs/neo-harness-setup-contract.md) and [Neo macOS distribution](https://github.com/lalalic/neox/blob/main/mac/NeoY/docs/distribution.md). Neo.app owns native lifecycle; the [Neo Harness repository](https://github.com/lalalic/neo) owns CLI and Agent/Skill discovery; Agents Relay is independent. Use native tools only when available and authorized. This Skill is a setup procedure, not an installer binary, not a claim of macOS/Windows parity, and not a replacement for Neo.app.
