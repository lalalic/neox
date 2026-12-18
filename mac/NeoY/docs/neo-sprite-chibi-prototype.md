# Q-style desktop Sprite prototype

This is a fictional chibi character in the existing native SceneKit desktop
window, not an image, flat sticker, or generated animation video driving the app.
The ordinary Neo Sprite is still the default. There is no user-facing selector
or replacement in this prototype.

## Architecture lens

As required by [NeoY V2 design principles](design-principles.md):

- **Native necessity and existing owner:** the device-local transparent,
  non-activating desktop window, its SceneKit playback, and Sprite's existing
  screen-movement/pose lifecycle belong to the native app. No photo inference,
  image generator, third-party dependency, or general model runtime moves into
  NeoY. A native renderer already exists, so the chibi reuses it rather than
  starting another overlay, window, or animation service.
- **Intent, surface, and trust:** appearance is an internal injection for tests
  and private rendering, not a public option, MCP primitive, HTTP route, login
  bypass, or a new externally reachable boundary. The normal app call keeps the
  original appearance; process permissions and File Server policy do not
  change. No photos, account activity, browser identities, external calls, or
  user assets are used or persisted.
- **Lifecycle:** the existing controller still owns each pose and screen
  movement. No async generation is submitted, and no renderer or pose receipt
  is treated as a completed 3D likeness. Chibi accepts explicit mouth shapes;
  the preview schedules three synthetic vowels. The production voice's
  speaking/not-speaking event is not phoneme timing and does not drive them.

## Reproduce the review render

The following compiles the same native renderer on a Mac without starting the
app or gateway. Run from the NeoX checkout, with the output in a private folder
outside any File Server mount:

```sh
out="$(mktemp -d)"
src=mac/NeoY/Sources/NeoY
swiftc -parse-as-library -O "$src/NeoSpriteRenderer.swift" \
  "$src/NeoSpriteChibiRig.swift" "$src/NeoSpriteMotion.swift" \
  "$src/NeoSpriteActivity.swift" mac/NeoY/scripts/render-sprite-chibi.swift \
  -o "$out/render"
"$out/render" "$out/frames"
ffmpeg -framerate 24 -i "$out/frames/frame-%04d.png" \
  -c:v libx264 -pix_fmt yuv420p "$out/chibi-preview.mp4"
```

Frames 0–71 turn the character full circle. Frames 72–137 test blink and
explicit mouth shapes. The last segment uses the existing walk, run, jump and
sit pose actions. In isolation, the render shows the limbs animating in place;
movement of the desktop window itself remains the existing controller's job.

The next delivery milestone is a recognizably personalized visual model,
followed by owner review and explicit activation. For synchronized speech,
bind a timed phoneme cue stream and measure its alignment against actual
production audio rather than claiming a boolean speaking state is sufficient.
