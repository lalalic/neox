# Sprite Studio: from capture to an animated personal Sprite

The 3D preview uses the existing owner-signed-in Sprite Studio. The desktop
Sprite is still unchanged. See [the native chibi prototype](neo-sprite-chibi-prototype.md)
for the shared SceneKit rig and the authenticated synthetic camera test.

## Studio preview

1. Start the camera intentionally or choose an image. The camera is video only
   and stops after capture, cancellation, or hiding the page.
2. Choose **生成 3D** to send one browser-normalized 480×480 PNG to the existing
   Neo Master owner gateway. Capturing or previewing an example by itself does
   not make a media request.
3. Apple Vision fits one sufficiently large frontal face. Its landmarks are
   converted to bounded visual proportions which adjust the shared native rig.
   The returned JSON is 3D part geometry, not a photo or an identity comparison.
   It can be inspected from the front, side, and back and can play preview
   actions. Hair and clothes still use the template.
4. Clear replaces the fitted preview with the example and discards the local
   capture. Failed fits leave the selected still available for a retake or
   retry, not a fake success.

The earlier cutout endpoint remains protected for compatibility but is no
longer needed for the main 3D flow. Nothing in the 3D preview changes public
File Server access, needs a paid model, or requests microphone access.

## Desktop replacement is a separate step

Evaluate likeness with an explicitly volunteered capture and let the owner
review the asset before replacing the installed Sprite. Keep the current
Sprite and offer an immediate revert if the replacement fails. Treat genuine
dialogue lip synchronization as a separate test against timed audio cues, not a
speaking-state effect. The text-only Neo/Dots Responses API is not a media
upload or image-generation path, and the browser never needs a Neo MCP bearer.
