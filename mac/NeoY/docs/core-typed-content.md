# Core typed content

Architecture lens: [NeoY design principles](design-principles.md).

- This is an ordinary read by the existing Rust Core filesystem owner, not a native/TCC or Dots/Studio responsibility. Its file path rules match Core fs; it does not fetch URLs or stage files.
- A direct Core MCP tool preserves standard typed content where the current fs JSON/base64 result cannot. It returns the complete bounded content synchronously; no receipt is mistaken for delivery. The existing remote tool selector can offer the new opt-in; no product UI, network endpoint, job, storage, provider, or deployment dependency is added.
- Remote calls use the same authenticated gateway. This new action requires its own explicit tool enablement AND the existing fs enablement; provider-only selection and legacy/default settings cannot grant it. The text-only cluster wrapper does not proxy it. No change to public file serving.
- The audit retains call identity, outcome and duration but not paths, text, encoded media, or full upstream errors for this tool. Callers are still responsible for authorized disclosure to their MCP client; this is not a way to bypass another tool's denial or a Studio integration.

## MCP call

Use `content` with `{"path":"~/path/to/reference.png","mimeType":"image/png"}`.
For images such as PNG, JPEG, GIF and WebP, the reply is an MCP image block.
RIFF/WAVE and MP3 (audio/mpeg) are MCP audio blocks; UTF-8 plain text is an MCP text block. Media
bytes are encoded only as an MCP protocol field, never inserted in prompt
text. Choose the MIME type explicitly; the tool checks file data/signature,
not the filename, and rejects directories, special files, unsupported types,
mismatches and files greater than its 5 MiB ceiling. The deployment may set a
smaller existing Core output bound. Bytes are not transcoded or persisted.
