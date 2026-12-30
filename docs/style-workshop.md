# 画风工坊 · Style Workshop
Open **Neo.app → 画风图片生成器…**, or open `/style-workshop/` on the signed-in Neo Personal site on iPhone or desktop. Choose among 32 original style recipes; the small canvas paintings are illustrations of palette/technique, **not model-generated examples or transcriptions of the shared note**.

1. Pick a look, type a subject or select a photo, and optionally edit the final visual description. Changing looks resets the edited prompt; tapping Generate is always required.
2. JPEG/PNG/WebP photos are resized and re-encoded in the browser before submission. Choosing a file, changing a card, and typing never upload anything. Generate sends the chosen picture and prompt to OpenAI imagegen through the owner's existing `neo/dots` API pool. No paid alternate renderer or public gallery.
3. Progress and a downloadable PNG appear on the same page. A reload resumes the last submission in that tab. A lost response retries the same request, not another drawing. Unacknowledged submissions older than 23 hours are never replayed. A terminal failure requires an explicit new Generate action.

## Boundaries
- Only the signed gateway owns sign-in, exact asset paths, cookie checking, per-action intent/origin checks, and the menu item. No new MCP tool, DNS name, port, generic CLI, direct browser model API, public mount or credentials in JavaScript.
- The product's Rust module in Neo's Neos service owns request keys, file grants, private images, result validation, capacity and expiry. Browser inputs never select a model, file path, network endpoint or tool. The backend supplies the image-only task and selects the standard model. A model completion without a valid actual PNG is a failed drawing.
- A plain owner page, not an iframe. Neither Electron/WebHelm session IDs nor frontend tab identities become model state. The regular public File Server and old Sprite Studio routes are unchanged.
- Art source/result retention is 24h (cleanup while service is running). Standard Dots request/history retention is separate. Local 1MiB reference cap; 5MiB result cap; one unanimated PNG up to 2048 pixels on a side. Requires an eligible API seat with the host's OpenAI imagegen tool. Availability/billing is not inferred by the page.

## Verification and rollout
`NEO_REPO=/absolute/neo NEO_PLAYWRIGHT=/path/to/installed/playwright bash mac/NeoY/Tests/Fixtures/run-style-workshop.sh` builds a **separate loopback-only** native gateway + Rust store, temporary login and seats, headless Chromium (390×844), and disposable synthetic PNGs. The real Neo.app delegate, real credentials and providers are not invoked. Optionally set `NEO_STYLE_DERIVED` to reuse an existing build directory. Run `cargo test --locked -p neo-neos-store --lib` in Neo for storage/dispatch checks.

Deploy the matching Rust backend ahead of the matching NeoX gateway; an old backend has no private art route. Use the existing Neos release and signed Neo.app installer, with the normal coordination for busy API seats and one native restart. Verify actual HTTPS browser entry and an explicitly approved real image from an image-capable seat after deployment. A fixture pass is not a live rendering or an iPhone Safari test.
