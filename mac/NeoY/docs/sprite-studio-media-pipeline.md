# Sprite Studio: from capture to an animated personal Sprite

This candidate uses the existing owner-signed-in Sprite Studio for an actual
2D concept first. It does not replace the desktop Sprite or start 3D generation.

The standard one-prompt integration is described in
[Sprite Studio through the standard Neo/Dots Responses API](sprite-studio-responses-design.md).

## Studio workflow

1. Open the camera or choose a photo. Capture stops the video-only camera and
   does not submit it.
2. **生成 Q 版** explicitly sends that one 480×480 PNG to the approved OpenAI
   image generation workflow. Neo.app verifies the existing owner session,
   same-origin request, exact operation and size bound. It forwards only
   that operation over the existing private Neos loopback adapter. The selected
   file is prepared before an ordinary `neo/dots` model request with one absolute-path
   prompt is submitted through the shared Responses handler. The server attaches
   a scoped owner-approved reference to the exact worker job, not to its prompt.
   Retrying the same browser action reuses the standard response ID.
3. The page polls the real request. The trusted response is a private
   2D concept, not an arbitrary file link or a model text promise. The browser
   checks the actual PNG against its SHA-256 before showing it.
4. **用这版** approves that exact preview. Other concepts or different bytes
   are not approved. This slice stops after recording the 2D choice.

The owner gateway is the only public auth boundary; normal cookies and machine
credentials are never sent into the browser model workflow. Dots sees the
path only for the lease, and no generic model API accepts attachments.
Neither the source nor the generated concept enters public File Server
storage. The earlier protected local foreground and 3D fitting endpoints are
left compatible, but neither is used for this 2D flow.

## Validation boundary

The Studio integration test uses a real HTTPS NeoY and isolated Rust Neos,
a fake camera and optional synthetic file selection, with the real synthetic
OpenAI result staged by an isolated fixture worker's ordinary completion.
A live API worker's native hosted-tool access is a separate pre-release check;
tests must not steer an existing seat unasked. No real portrait is needed for
these checks. Use the exact companion Neo source (section
`docs/dots-sprite-concepts.md`) before a coordinated live Neo.app activation.

For the independent real-geometry preview and separate planned desktop loader,
see [Sprite Studio GNM](sprite-studio-gnm.md).
