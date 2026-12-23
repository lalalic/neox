# Sprite Studio / Live camera head

`/sprite-studio/live/` is a separate, signed-in camera effect; it is not the
Rodin Studio, Neos Responses API, screen recorder, or desktop Sprite loader.
Only the browser tracks video. There is no audio capture, upload, crop storage,
identity matching, payment, or recording. A large opaque 3D cartoon head
covers the selected face when tracked. On lost tracking, the preview goes
blank. It is not an anonymization product and does not mask bystanders.

## Replaceable head

Choose **栗子少年** or **薄荷旅人**, or import a local **GLB 2.0**. The
thumbnail previews the current shape without requesting camera access. A
successful switch replaces only the geometry and materials; the camera track,
MediaPipe instance and pose smoothing are unchanged. The page keeps a single
optional imported model for this open page only. Import, decode and preview
are entirely local; refresh defaults to the first built-in.

A whole `neo-live3d` character works too: its head, eyelids, lips and mouth are
taken from the model with their real proportions, and the body is left out.
It is sized from its own chin and crown, so hair and ears stay covered.
Sprite Studio's **用到实时镜头** stores that character in same-origin IndexedDB, so
it is offered here as **我的角色** after a refresh until **移除我的角色**.
Ordinary imports still last for this open page only.

For other models, prepare a **head-only** neutral pose facing **+Z**, **Y up**; in Blender export
the object with Shape Keys enabled in binary GLTF (GLB). Use real POSITION
morph targets whose names are supplied in `mesh.extras.targetNames`, such as
`eyeBlinkLeft`, `eyeBlinkRight`, `jawOpen`, `mouthSmileLeft` and
`mouthSmileRight`. Combined `blink` and `smile` are supported, as are common
case/underscore variations, `blink_l/r`, `aa` and `happy`. Provide a real
nonzero displacement for each expression. The card stops at an explicit
error and leaves the previous model intact if the necessary rig is absent.

The loader only accepts self-contained, uncompressed triangle geometry
(12 MiB / 120k vertices maximum), opaque base-colour materials, optional
embedded PNG/JPEG base-colour textures and UV0. It does not load URLs, external
buffer or image files, sparse data or compression extensions, and it ignores
armatures and animation tracks except for `neo-live3d` characters. It does not reconstruct morphology in arbitrary
unrigged GLBs. Resize texture images to no more than 2048 px per side. A mesh
with gaps or transparency is not a privacy mask.

The live avatar WebHelm fixture `qa-studio-live-avatars.mjs` exercises the two
built-ins and a genuine generated GLB on one synthetic video track, and
checks that invalid, external-data and unrigged imports cannot replace it.
`make-studio-live-avatars.py OUTPUT/fixture-glbs` produces the local fixtures.
Use the existing authenticated fixture as below, with the avatar test script
and `.webm` camera clip. For a production smoke use the script argument
`live` in place of the local port; that path uses an existing owner-signed-in
leased WebHelm tab, not a generated sign-in code. The actual browser camera
is replaced with the synthetic stream before clicking Start.

## Design and deployment

Under [NeoY's architecture contract](../docs/design-principles.md), webcam
permission belongs to the browser. NeoY only reuses its existing owner-session
boundary: exact static resources, verified owner-private releases, GET/HEAD
only and a page-specific CSP/Permissions-Policy. The existing Studio routes
remain untouched. No new MCP tool, state machine, provider, user login or
native camera permission is required. Loading the page is not camera consent;
the browser is asked only after the owner's Start click. Stop and page
visibility transitions release video tracks. The pipeline keeps only the
current frame, pose and expressions in memory.

The existing Google GNM v4 still-image fitter was measured offline on Neo
Master using a fictional PNG: setup **3.27 s**; warm fits **3.24–3.96 s/frame**
(three, median **3.82 s**, **0.26 fps**). This is not a benchmark of other GNM
architecture variants. The prototype instead uses Google MediaPipe Face
Landmarker to derive a 3D model matrix and facial blendshapes, and renders a
procedurally modeled Three.js head with pose, eyelids, open mouth and smile.
The Live Lab 02 built-ins are original 3D characters. A continuous sculpted
head, articulated eyelids, rounded hair silhouettes, and curved lips replace
the old stacked primitives. The rig follows independent lid, eye direction,
brow and cheek signals plus left/right smile, jaw, pucker and funnel. Imported
GLBs can provide optional brow, cheek, pucker or funnel shapes; the original
required blink/smile/jaw contract is unchanged.
[Memoji](https://support.apple.com/en-us/111115) is an expressiveness reference,
not an implemented Apple feature or asset source. These are two generic
characters, not custom likenesses, and they use an ordinary browser camera
and MediaPipe rather than Apple's native pipeline. No GNM or Rodin weights are
loaded by this page.

The MediaPipe JavaScript and both SIMD variants of the accompanying WebAssembly
are pinned to [@mediapipe/tasks-vision 0.10.14](https://www.npmjs.com/package/@mediapipe/tasks-vision/v/0.10.14)
(Apache 2.0; source: [MediaPipe](https://github.com/google-ai-edge/mediapipe)).
The versioned [float16 v1 model](https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task)
is Google's developer-supplied Face Landmarker bundle. Three.js
[0.160.1](https://github.com/mrdoob/three.js/tree/r160) is MIT licensed. Assets
are staged and SHA-256 checked in a private immutable release. Production
browsers fetch only same-origin model/runtime bytes, never a CDN. The
publisher keeps source credits with the installed asset release; they are
not browser-accessible resources.

Install the signed gateway route using the normal NeoX native deployment
workflow only when authorized. Afterwards, publish the static assets with
`../scripts/publish-studio-live.py --root ~/.neo/data/app/sprite-studio-live-web`.
Updating an already-installed static release does not restart Neo.app.
The separate root and pointer allow rolling back this prototype without
changing the primary Studio. Keep the prior pointer for a tested rollback.

## Verification

In the separate NeoX fixture, run the `NeoPersonalBrowserTests` cases
`testStudioLiveRouteIsSeparateAndReadOnly` and
`testStudioLiveWithAuthenticatedCamera`. The latter takes
`NEO_SPRITE_LIVE_QA` (absolute path to `Tests/Fixtures/qa-studio-live-camera.mjs`),
`NEO_SPRITE_LIVE_ASSETS` (this publisher's disposable release),
`NEO_SPRITE_LIVE_CAMERA` (synthetic Y4M) and `NEO_SPRITE_LIVE_QA_OUTPUT`
(existing disposable directory). Pass as `TEST_RUNNER_` environment variables
when using Xcode, and point the runner's `NEO_HOME` and `NEO_ROOT` at an
isolated instance rather than the live Neo Master folders.

Use `Tests/Fixtures/make-studio-live-camera.py` to derive moving test frames
from Google's official [MediaPipe testing portrait](https://storage.googleapis.com/mediapipe-assets/portrait.jpg).
Convert the frames using `ffmpeg -framerate 30 -i frames/%04d.jpg -pix_fmt yuv420p moving.y4m`.
For a WebHelm leased-tab check use `qa-studio-live-webhelm.mjs` and a small
`.webm` of that synthetic fixture instead; place the test runner shim
`webhelm-local-runner` (which invokes the authorised local WebHelm CLI)
in the disposable output directory. The WebHelm script substitutes a canvas/video
fixture **before** clicking Start; it never asks for a physical camera.

Neo Master's isolated, HTTPS Chrome run measured about **29–30 tracked frames/s**,
**11 ms median**, **16.5 ms p95** to process and render-submit a frame from the
synthetic 30 fps source. These are in-tab measurements on Apple M3, not
camera-to-screen latency, mobile performance or natural-expression accuracy.
The fixture's rendered head moved and changed orientation; the real model
returned changing mouth, smile and eyelid signals, and the extreme closed/open
rig states were checked separately. Stop ended every video track, lost
tracking hid the raw preview, and no media or third-party requests occurred.
The narrow layout was exercised at 390 px; no physical phone, portrait or
owner webcam was used.

For paired expression and timing captures, use
`qa-studio-live-character.mjs native-port|live clip.webm OUTPUT [before|candidate|after]`.
It checks opaque head coverage, asymmetric changes in the rendered mesh, the
lost-tracking shutter and actual track release with the same public fixture.
The paired figures measure the same browser test, not camera-to-screen
latency or Apple hardware. The script creates redacted three-pose evidence
boards without a camera image, and it never uses the physical camera.
