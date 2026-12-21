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

## One-time desktop loader: separate milestone, not shipped

A future Neo.app release imports a validated, versioned mesh into a candidate
head node. The rendering layer pins the exact approved mesh, bounds indices,
geometry and expressions, and stages a new head on the main actor without
loading code or external material URIs. Only after the owner explicitly Applies
at the expected active revision does the app atomically persist current/previous
selection and replace the head attachment. Body, window, movement and voice
remain unchanged. A failed import keeps the old head; Revert restores exactly
the previous asset. No photos become renderer state. Each future appearance
change is a data update, not a native rebuild or process restart.

Acceptance for that separate release: two visibly different signed synthetic
meshes, same app PID/window and movement before and after Apply, latest revision
fences stale replies, invalid geometry fails closed, Revert restores the exact
prior content, and loader is not enabled during this Studio rollout.
