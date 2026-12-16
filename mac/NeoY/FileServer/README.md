# NeoY Rust File Server (private sidecar)

This is an **unprivileged-in-purpose, loopback-only** HTTP file-serving sidecar.
The NeoY Swift gateway still owns public URLs, tunnel/credentials, mount and
unmount commands, and the native application lifecycle. No MCP tools are added.
Unlike unrestricted Rust Core, this helper exposes no shell or filesystem write API.
It never writes media files: no FFmpeg, trimming, transcoding, or cache generation.
Only the Markcut Vision/Editor pipeline creates normalized media.
The existing private transport is scoped by NeoY gateway authentication and file mounts.
Markcut owns normalization; Vlog owns editing; no new public MCP tool,
external trust boundary, or background business state is introduced.
Architecture: `mac/NeoY/docs/design-principles.md`.

The sidecar uses **Actix Web + `actix-files::NamedFile`** for streaming, ranges,
conditional caching and MIME handling. `cap-std` opens a capability-confined
file descriptor first; `NamedFile::from_file` serves that already opened handle,
preventing pathname replacement races and symlink escape. The helper listens
only on a randomly chosen localhost port and requires a per-launch token sent
solely by NeoY's reverse proxy. It exits when its parent disappears.

Mounted files retain `/files/<mount>/<relative>`; the old `/files/...` and
`/public/...` static-root routes remain supported. Markcut publishes through an ordinary `markcut` mount at `/files/markcut/`. The file server has no new product-specific URL namespace. Once Markcut
publishes a compiled scene pointer, a browser navigation accepting text/html to
the existing /files/<mount>/video.md URL renders the single shared Player
(also used by Neo Mobile/MCP); requests accepting text/markdown and ordinary
programmatic fetches still return original Markdown. Unpublished Markdown is
always served as raw text. A Swift fallback implements the same selection. The retired _neoy namespace and obsolete /preview-files/ endpoint return
404. Markcut Vision supplies an explicit normalized field on media Streams when
a proxy is present in its metadata.json. All Players choose normalized during
preview and use src for full-quality rendering or export. File Server does not
select, replace, or transcode media.

The Markcut publisher exports only selected preview assets under the existing
`/files/markcut/generated/` mount. The ordinary static handler serves those files
without interpreting Vision metadata. Hidden cache paths stay forbidden.
HTTP Range, ETag, and conditional requests use the normal Actix static handler.

Source Markdown stays unchanged. Browser navigation with Accept: text/html to
a published video.md returns the single shared Player; tool and data readers
receive the original text/markdown at the same URL. No per-video HTML exists.
Swift fallback uses the same hidden-path policy and document content negotiation.

On sidecar connection failure **before any response bytes**, the gateway uses
the original Swift file handler. Responses that have started streaming are
never restarted or duplicated. The Swift listener maintains 64 KiB bounded
backpressure, and no downloaded media is buffered in memory.

## Browse an explicitly public folder

File mounts remain unlistable by default. To opt a mounted directory into
read-only browsing, run `neo files browse enable NAME --public` and open
`/files/NAME/` (including the trailing slash). Only enable this for a mount
whose visible filenames and subfolders are meant to be public. Disable with
`neo files browse disable NAME`; known direct file URLs still work.

The native CLI stores the opt-in by mount name and exact mount root in a
separate `file-browse.json` next to `file-mounts.json`. The sidecar reads it
per request. It never lists the legacy static root, hidden entries or symlink
targets. There are no write operations, scripts, or recursive crawls. Listings
are bounded and uncached, and unavailable if the Rust sidecar is down;
the Swift fallback still handles direct file downloads.

## Build and verify

```bash
cargo test --locked --manifest-path mac/NeoY/FileServer/Cargo.toml
cargo clippy --locked --manifest-path mac/NeoY/FileServer/Cargo.toml --all-targets -- -D warnings
cargo build --locked --release --manifest-path mac/NeoY/FileServer/Cargo.toml
```

The **canonical** `mac/NeoY/install-local.sh` builds, signs, and packages the
Rust binary as `Contents/Resources/neoy-file-server` inside Neo.app; do not
replace the installed bundle manually. The runtime is started and stopped by
NeoY's `MCPServer`. No PM2 or extra external port is required.

Security tests cover traversal, encoded hidden segments, outside-root symlinks,
unauthorized loopback access, Range/416, HEAD, ETag/304, ordinary published preview assets, and rejection of the retired preview route. Validate real HTTP/seek playback against the Swift gateway before
retiring the fallback.

For immediate local rollback, launch NeoY with `NEOY_FILE_SERVER_BACKEND=swift`;
this disables the helper while retaining the original Swift file-serving route.
The switch is evaluated at server startup. A crashed/unreachable helper falls
back automatically without changing public URLs.
