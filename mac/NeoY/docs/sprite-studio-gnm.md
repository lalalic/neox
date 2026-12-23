# Sprite Studio Step 3: textured 3D sprite from the approved Q-style concept

Step 3 turns the **selected Step 2 PNG** (the owner-approved Q版设定图) into a
real, textured, full-body 3D model with Hyper3D Rodin, previews it in the
browser, and can apply it to the desktop Neo Sprite. It replaces the earlier
Google GNM head fit, which produced an untextured generic adult head.

Route and file names keep their original `gnm` identifiers (`/sprite-studio/api/gnm/*`,
`SpriteStudioGNM.mjs`, `StudioGNM/worker.py`, `NeoSpriteStudioGNM.swift`) so the
signed gateway, CSP and release tooling stay unchanged.

## Pipeline

1. Browser `POST api/gnm/start {responseId, artifactId, sha256}`. The native
   gateway re-reads the Neos concept status and forwards only the exact
   completed, owner-approved PNG whose bytes match `sha256`.
2. The loopback worker (`StudioGNM/worker.py`) submits that PNG to
   `api.hyper3d.com/api/v2/rodin` (Gen-2.5-Low — the tier the Creator API key
   allows — GLB, PBR, Raw mesh, `quality_override=40000`). About 30–60 s and
   0.5 credit per generation.
3. On `Done` it downloads the GLB from `*.hyper3d.com` only and **repacks** it:
   indexed triangles + normals + UVs, and only the base-colour texture,
   re-encoded as a ≤1024 px JPEG with `sips`. Normal/metal-roughness maps,
   extensions, skins and node transforms are dropped/refused. Typical result:
   40k triangles, ~1.5 MB (vs ~8 MB from the provider).
4. Status reports `{status, stage}` while running and
   `{model: "Hyper3D Rodin Gen-2.5", format: "glb", meshSHA256, vertices, triangles}`
   when ready. `api/gnm/mesh` returns `model/gltf-binary` bytes (≤24 MiB,
   `glTF` magic checked by the gateway).
   With `--live3d`, stage `animating` then runs the shared local
   [`neo-live3d`](https://github.com/lalalic/neo/tree/main/skills/neo-live3d)
   engine: skeleton, cut mouth, eyelids, ARKit-named morphs and thirteen clips,
   delivered as the same `api/gnm/mesh` GLB with `living: true` in the status.
   It takes under a minute, has a 240 s limit, stops with the job, and on any
   failure delivers the static mesh with a note instead of losing a paid result.
5. The browser verifies SHA-256 and topology, then renders the GLB with plain
   WebGL2 (`parseGLB` + `viewer` in `SpriteStudioGNM.mjs`): textured, drag or
   slider to rotate.
6. **应用到桌面** (`api/appearance/apply`) re-verifies the approved concept,
   the ready job and the exact GLB digest, parses it natively
   (`NeoSpriteModelAsset`), stores it as `sprite-appearance/models/<sha>.glb`
   (active + one undo) and replaces the visible Sprite body in place
   (`NeoSpriteRenderer.replaceBodyAppearance`). The character node keeps its
   motion; built-in parts are hidden; the model is fitted to the built-in
   Sprite's height. **撤回上一版** restores the prior model or the built-in.
   A v1 appearance record (retired GNM head) migrates to the built-in Sprite
   with its revision preserved.

## Living characters (`NeoSpriteLivingModel`, `NeoSpriteLivingBody`)

A `neo-live3d/1` GLB brings its own bones, face and clips. The browser preview
plays the clips; the desktop plays them through the existing Sprite states and
drives lips with the existing viseme cues. **用到实时镜头** hands the verified
bytes to Studio Live through same-origin IndexedDB, never through a server.
Older static models keep the rig below.

## Animating a static applied model (`NeoSpriteModelRig`)

Rodin returns a static mesh, so the native side rigs it on load instead of
moving it as one rigid picture:

- **Anatomy** from a 48×64 front silhouette of the fitted mesh: neck (narrowest
  row in the upper band), crotch (gap between the legs), torso half-width
  (capped near the feet width so arms pressed to the body still separate),
  shoulder and hip pivots.
- **Skinning**: every vertex gets smooth weights over six bones — torso, head,
  left/right arm, left/right leg — which are the *same* joint nodes the
  built-in Sprite animates (`SCNSkinner`, bind pose = fitted rest pose). Walk,
  wave, sit, flight, head tilt and idle bob therefore drive the model exactly
  like the original robot. The armpit seam is softened and a shoulder cap
  follows the arm, so the sleeve moves with a lifted arm.
- **Face**: the painted eyes and mouth are located in the base-colour texture
  (dark, front-facing samples on the head). Skin-tinted eyelids close every
  ~3.8 s (blink); a dark mouth overlay is scaled by the existing talking /
  viseme cues (`setTalkingOverlay`, `setChibiMouthShape`). If the face cannot
  be found the model still animates its body, just without blink/lip overlays.
- Wave lifts the +x arm outward (positive z), shared with the built-in robot.

## Prompts

- Concept (`Resources/SpriteStudioPrompts.json`): the Q版 sheet asks for a
  straight-on, relaxed neutral standing pose, arms slightly away from the body,
  open empty hands, legs slightly apart with both feet visible, eyes open,
  small closed-mouth smile, plain light background, no props, floor or cast
  shadow and soft even lighting — the shape that image-to-3D and the rig both
  segment best.
- Rodin (`StudioGNM/worker.py`): one chibi character, full body, exactly as in
  the image, upright and front-facing with arms and legs slightly apart, same
  face/colours/outfit/hair, clean surfaces, no base or props.

## Trust boundaries

- The browser never supplies a path, URL, worker endpoint or model bytes.
  Owner cookies and Neo/Neos keys stay in their existing services.
- The Rodin key lives only in `<root>/rodin.key` (owner-only 0600), read per
  job; it is never sent to the browser or the gateway.
- Only opaque job IDs and the repacked GLB are kept in worker memory (30 min).
- The concept PNG leaves the Mac only to Hyper3D Rodin, and only after the
  owner clicks 生成 3D 形象 (the UI says so).

## Operator setup

```sh
# key (once): owner-only file next to endpoint.json
(umask 077; printf '%s' "$RODIN_API_KEY" > ~/.neo/data/app/sprite-studio-gnm/rodin.key)
# worker release: copy StudioGNM/worker.py to releases/<commit>/ and point the
# com.neo.sprite-studio.gnm LaunchAgent at it:
#   /opt/homebrew/bin/python3.12 -B <release>/worker.py --root ~/.neo/data/app/sprite-studio-gnm
# add --live3d <neo checkout>/skills/neo-live3d/live3d.py for living characters
# (run `live3d.py setup` once; without the option the worker stays static).
# offline check of the repacker on any provider GLB:
python3.12 -B StudioGNM/worker.py --root /tmp --repack provider.glb sprite.glb
```

The worker itself needs only the standard library and macOS `sips`; the engine
keeps Blender helpers and its landmark model in its own private folder. The old GNM runtime directory (`runtime-gnm-v4`, ~4 GiB) is no longer
used by the worker and can be removed by the owner.

Web assets publish independently with `scripts/publish-studio-web.py`; the
native gateway/appearance changes ship with `install-local.sh`.
