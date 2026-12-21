# Sprite Studio: local GNM preview and desktop hot-load boundary

Studio's Step 3 fits an actual Google GNM v4 head using the **selected Step 2
PNG**. It does not read the original photo or change desktop Sprite. The first
version previews head geometry without hair, outfit, texture, or full-body
reconstruction. A stylized 2D concept may need to change before it fits; this
is not a ready-to-apply Sprite appearance or an automatic voice rig.

## Runtime and trust boundaries

- Studio remains independently published with `scripts/publish-studio-web.py`.
  The one-time signed gateway change allows exactly four GNM POST operations and
  one new script, behind the existing Neo Personal session and exact same-origin
  request intent. It adds no MCP tool, public file mount, token, or route for
  desktop Apply.
- The native gateway looks up the existing Neos concept status. Only the same
  completed, approved `responseId`, `artifactId` and content SHA-256 may start a
  fit; it rechecks the PNG bytes. The only local worker input is that verified
  PNG. The browser cannot supply an original photo path, alternate input file,
  worker endpoint, or geometry source. Owner cookies and Neo/Neos keys stay in
  their existing services.
- Run the Studio GNM loopback worker independently of Neo.app and Neos. Its
  short private connection descriptor is readable only by the owning local
  account; it is not an additional owner sign-in. Each fit runs in one bounded
  subprocess, rechecking committed checkpoint digests and releasing model RAM
  on exit. Only opaque job IDs and short-lived meshes are retained in memory.
  Clear releases the job; starting a replacement cannot bind a stale revision.
  Every status/output accepts the exact job ID and selected digest.
- Browser validates bounds, topology and output SHA, then renders actual
  neutral and fitted-expression vertices at the selected angle. A 202 only
  reports admission, not success. No staged worker package contains a photo.

## Operator setup and rollout

Run Photo Studio for arm64 macOS with Python 3.12 and approximately 4 GiB of
runtime storage, plus temporary working space. The repository includes pinned
upstream source, requirement versions and checkpoint hashes through metadata,
not bundled model weights. See [Google GNM's official head prediction guide](https://google.github.io/GNM/prediction/).
A fresh machine prepares the runtime once with:

```sh
python3.12 mac/NeoY/StudioGNM/prepare-runtime.py --destination /absolute/path/to/owner-private/runtime
python3.12 -B mac/NeoY/StudioGNM/worker.py --root /absolute/Neo-support/sprite-studio-gnm --runtime /absolute/path/to/owner-private/runtime
```

The runtime directory need not be under the Git checkout or the application.
Keep the model, installed deps and immutable worker release owner-only, outside
the Files mounts. A user launch agent labeled `com.neo.sprite-studio.gnm` can
keep the light broker online: arguments are the Python executable and the
standalone `worker.py --root ... --runtime ...`, no credentials in the plist.
The broker uses a random loopback port and changes its private descriptor at
startup. Run one instance per root. Health is the broker's authorized local
`POST /health`, not a public route.

1. Verify isolated real browser sign-in → 2D approval → actual local mesh and
   rotation/expression, including anonymous/unapproved/digest rejection.
2. Stage the independent loopback worker and check authorized private health.
   Verify the old Studio still works. With operator approval, use the normal
   signed native installer exactly once for protected route availability.
3. Atomically publish versioned private Studio assets. Use a new owned WebHelm
   session to test the signed live Studio from a fictional fixture. Do not
   replace the current Sprite. A later Studio assets or worker-only rollout
   does not need a native restart.
4. Roll back frontend to the last verified private release and stop only the
   newly provisioned worker if the Studio release fails. Leave shared Neos
   and existing owner sessions/legacy Studio routes unchanged. Native installer
   maintains its previous app and health rollback.

## Desktop loader and owner Apply/Revert

The isolated native loader milestone prepares these controls; it does not
itself authorize installing a signed app or applying an owner artifact.

- **Apply to Neo Sprite** is enabled only after verified GNM Step 3 output. It
  binds the exact selected Step 2 concept, private GNM job and mesh digest,
  visible expression amount and current desktop revision. The owner clicks it
  explicitly. The location/angle used to inspect the browser model is not an
  instruction to reposition or pose the desktop Sprite. Revert requires no
  current concept, camera or browser-side model.
- SceneKit checks the finite versioned GNM1 shape and bounded triangle indices
  and prebuilds the new node. Private state is then atomically committed.
  Only presentation under the current head attachment changes on the main
  actor; body, arms, legs, scene, window, movement, mic and menus do not
  restart. Desktop custom mesh is untextured; this is not speech lip-sync.
  New revision readback is a result, not a queue receipt.
- Only active and immediately prior mesh are persisted, with the prior
  built-in head represented without a file. Revert consumes that undo entry.
  A failed validation or save never changes the current node. Reopening the
  app restores the stored appearance; if a recorded mesh cannot be loaded
  it shows a valid prior or the built-in, retaining the original record.
  Duplicate mutations do not add undo history, and stale revisions cannot
  replace newer state. Clearing the browser preview never resets the desktop.
- A first live rollout needs separate operator approval, the normal signed
  native installer, and the compatible independent worker release that returns
  the approved concept IDs with ready mesh metadata. Keep the prior native
  binary, Studio web revision and worker executable for rollback. Check
  pending API and GNM work, isolate owned browser QA, and publish the matching
  frontend last. Never Apply against the owner's live Sprite for QA; the owner
  uses their own selected GNM candidate. Later appearance swaps are data-only.
