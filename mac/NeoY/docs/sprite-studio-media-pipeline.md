# Sprite Studio: from capture to an animated personal Sprite

This is a design, not a current 3D capability. The shipped page keeps photos in
the browser and renders 2D effects. The illustrative style cards compare the
same existing Neo silhouette at the same angle; they are not output examples of
a personalized model.

## User flow

Choose a visual preset, make an intentional capture, then process automatically:
quality check, foreground mask, styled portrait, rigged head, desktop-size
preview. Enable the camera only in the browser after the owner chooses it;
never ask for audio. Stop the camera upon capture. Retake a bad shot without
re-uploading the whole camera stream. Keep existing desktop Sprite behavior
until the owner explicitly applies a verified asset. Offer revert to the prior
Sprite.

A mode that sends a face photo off the current device must say which data goes
where before capture-processing begins. The existing browser-only mode is a
reversible fallback. Do not infer permission to send photos to external models
from ordinary camera permission.

## Responsibilities

- A browser may provide local masking if a versioned local model or device
  facility meets compatibility, quality and latency gates. Otherwise select a
  specifically approved private provider. Foreground removal has its own alpha
  check and editable/retake fallback.
- The existing `neo/dots` Responses model accepts only text and produces
  `output_text`, even for a signed-in Neo browser. Treat it as optional planning
  or review, not an image input, model renderer, artifact store or privileged
  browser API. Never put the Master bearer in frontend JavaScript.
- Use a dedicated media provider for photo-to-cartoon conversion. Do not send
  unapproved photos with a text URL trick. The provider workflow need not depend
  on a model-based orchestrator if deterministic transitions are sufficient.
- Prefer one art-directed, versioned rig per style and parameterize the
  recognizable head/texture, retaining eyes and mouth controls. Raw generated
  mesh without rig metadata is an intermediate. Fit to the existing Neo pose
  system and do not advertise speech sync or walk/sit/jump until verified.
- If a server job becomes necessary, keep it on the owner-authenticated Neo
  gateway: one explicit submit, scoped status/cancel and a private artifact
  manifest, without public URLs, arbitrary shell/model calls or reusable keys.
  Use bounded expiry and state expiry for captures, intermediate outputs and job
  receipts. Check CSRF/origin on mutations. Keep the currently installed Sprite
  if any stage fails.

## Acceptance before shipping a 3D pipeline

Prove the full path on a synthetic portrait, without charges or a real user
image: capture, automatic transform, transparent cutout, portable rigged asset,
and live native animation at desktop size. Check camera/mic isolation,
background edges, face recognizability, no fake output on error, and the
display's rollback. Then review an explicitly volunteered portrait with an
approved processing mode. Passing a 2D image test is not passing this gate.
