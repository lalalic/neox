# Neo.app Harness and Neo Projects setup contract

This document describes Neo.app's integration with the installed Neo Harness
and the generic Agents Relay. The owning design principles remain in
[design-principles.md](design-principles.md); this page concerns installation
and configuration, not Relay's Job lifecycle.

## Responsibility

Neo.app owns the native app, MCP gateway, macOS privileges, user-facing
settings and managed Harness installation/update. It must not assume a Neo
source clone exists, store a second project repository, or implement the
Relay Task/Review state machine. Neo Harness supplies `neo` CLI, bootstrap,
shared Agents/Skills, project discovery and execution-context preparation.
Agents Relay is a standalone orchestrator invoked by the Harness.

## One setting in Neo.app: NEO_ROOT

The Projects root is presented as one user-visible directory field:
`NEO_ROOT`. The staged shared configuration is `$NEO_HOME/config.toml`
(default `~/.neo/config.toml`):

```toml
schemaVersion = 1

[workspace]
neoRoot = "/absolute/projects-parent"
```

Once present, the TOML is authoritative. Neo.app reads the saved workspace
receipt through `neo config workspace` and saves through
`neo config set workspace.neoRoot ABSOLUTE_PATH`. The Rust manager owns
validation and atomic writes; the app does not independently parse TOML.
`neo config --help` documents the CLI. Before explicit migration the legacy
`~/.config/neo/workspace.json` (or `NEO_WORKSPACE_CONFIG`) remains in use.
An invalid canonical file must not trigger legacy fallback.

Effective CLI precedence: `NEO_ROOT` environment override > canonical
saved root > pre-migration legacy root > default `~/Workspace`. The app
shows the saved root and explains the effective override. Upgrade-time
conversion of older legacy JSON fields preserves the selected directory.
No Project or Run is moved. Node-specific paths must be discovered rather
than hardcoded.

This hotfix covers the Workspace schema and unified Neo-owned storage paths.
Other Neo.app configuration schemas and Relay configuration remain separate.

## Unified storage and flat logs

`NEO_HOME` defaults to `~/.neo`. After explicit offline migration,
Neo.app data is at `$NEO_HOME/data/app`, handoff state at
`$NEO_HOME/state/app-handoff/inbox`, and app/service logs including audit
rotations at `$NEO_HOME/logs`, without subdirectories. Service config files
remain under `data/service-config` until their own schema migration.
Core job logs are job artifacts under `data/app/core/jobs`, not global
logs. The installed app and native installer resolve paths without relying
on a running Harness, and pass the same `NEO_HOME` to launchd.

Use the matching Harness's `neo config paths` for read-only diagnostics.
The native installer automatically handles the one-time storage migration
through its internal Harness hook. It requires the matching native Harness
to be installed first, with all affected writers and their supervisors
stopped for first cutover. The installer checks known launchd jobs, Core/App
processes and open storage files; it does not terminate arbitrary jobs.
The installer must run outside the App/Core process tree. It resumes an
interrupted migration, preserves old directory and selected service-log
aliases, and publishes the layout marker only after read-back. Native
consumers fail closed on pending migration. Existing absolute Job and
credential paths remain readable through aliases. The first-cutover watchdog
retains the pre-layout app backup and will not start an incompatible old app
after failure. Keep a verified backup; old binary rollback alone is not a
path/config rollback.

Do not activate either migration until the startup, rollback and production
E2E gates have passed. Project, Relay and platform-managed paths are outside
this migration.

## Managed installation

Neo.app should prepare the CLI and required shared Agents/Skills during
first-run setup and repair a missing managed CLI on startup. Harness assets
are resolved from the installed package path, not `NEO_ROOT`, the app repo or
a Neo source checkout. Source development symlinks must not be silently
replaced by a managed install. Independent projects live under their selected
root, each with its own `.git`; the app lists them via the Harness CLI rather
than a second hardcoded project enumeration.

**Current native deployment:** Neo.app ships a signed, pinned Rust Harness
built from the independent `lalalic/neo` source. Its owner controls the
CLI, Agents and Skills. On first launch the app copies it to
`~/.neo/versions/harness/versions/<revision>` and atomically activates the
managed `~/.local/bin/neo`. It migrates only the recognized old
`@lalalic/neo` npm command symlink, preserving unknown/user-owned launchers.
`neo bootstrap` reads versioned Harness assets and the user's existing
`~/.agents/AGENTS.md`, or a minimal starter created only when absent.
The app verifies and installs Node.js 22 user-locally if the required
WebHelm/Skills toolchain is missing; no Homebrew/root prerequisite.
Agents Relay independently provisions its Apple-notarized CLI, daemon and
matching prompt/workflow resource bundle via its own Skill. Neo.app never
owns its worker engine, service code or PM2 registrations.

## Generic Relay boundary

Neo.app may expose native, remote, browser and review providers to callers.
Relay owns durable Job/Task/Review identity, graph transitions and recovery;
no Neo.app process or `neo` executable should be mandatory for a non-Neo
Relay Job. A Relay provider may use the Neo MCP gateway, but that is an
optional integration, not a core dependency. Remaining hard-coded Neo
references are inventoried in the Relay source repository's
`docs/harness-independence.md`.

## Acceptance

- Fresh app setup prepares native Rust `neo bootstrap`, node22, and shared Skills;
  users do not need a Neo source checkout, preinstalled Node, Homebrew or Cargo.
- App and CLI share the canonical saved Workspace setting; the CLI honors the effective environment override. Test app-to-CLI readback, malformed canonical files, and explicit migration without changing the legacy file.
- Project discovery lists independent Git roots, not legacy `neo/<project>`
  aliases; a local-only repository works.
- Updating the app or Harness never moves or adds private `runs/` to Git.
- The installed package's Agent/Skill lookup works from outside the source
  checkout.
- Release requires verified read-back, tests and explicit owner approval;
  no CLI package publication, app install or migration is implied by docs.

On clean installation, Neo must use the installed **Node.js WebHelm Skill**
(`skills/webhelm/scripts/install-global-cli.sh` and `webhelm setup/ensure`),
not `npx webhelm@latest` (the npm Rust channel). The first-run initializer
installs and verifies the signed Official Action Pack, including `setup_neo`,
and accepts a brief catalog-indexing delay before final readback. `npx skills` may retain
tracked-but-missing records after cleanup; the actual SKILL.md on disk is the
installation proof. Node toolchain resolution prefers user-local Node 22+
so a legacy system Node 18 cannot break Skill setup, and CLI installs must
not require root access to `/usr/local/lib/node_modules`. After installing the
`daemon-service-manage` Skill, Neo.app replaces **only the known managed old
npm `serviceman` symlink** with the Skill-owned script. The old npm script
silently exits with status zero through its symlink; allowing it to run is a
false-positive service lifecycle result. Custom user-managed launchers are
preserved. Events Bus itself owns compatible, SHA256-pinned NATS provisioning
before registering PM2 services; Neo.app must not hardcode a Homebrew NATS
path or substitute a second service manager.

The historical `@lalalic/neo@1.0.2` npm CLI does not implement native
`neo bootstrap`; it must never be silently selected in place of the bundled
Rust distribution. All native distribution assets and the signed app bundle
must pass source revision, SHA256/notarization and live installed readbacks.
