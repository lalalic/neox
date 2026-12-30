# Neo 小程序 home

Open the personal domain in a browser or use **Neo.app → Neo 小程序…**.
A top-level browser GET of the existing personal origin redirects to
`/apps/`. The existing machine-readable GET / discovery response and
all MCP/API paths remain unchanged. This launcher uses the standard
Neo Personal login and allows only top-level browser navigation.
No generation, job, or other app action starts from loading the launcher.

The cards are collected on each request from the apps' own `mini-app.json`:
apps installed with `neo app install`, and folders in the active Harness whose
manifest points to an existing page (`opens`). Neo.app lists no app itself, so
adding, renaming or reordering one needs no Neo.app change or restart.
`NeoMiniApp.swift` reads the manifests and `NeoMiniAppHost.swift` serves the
installed apps under `/apps/<id>/`: sign-in, guest links, request checks, pages
and forwarding to the app's loopback service. The app folder and service
contract is owned by the Harness Skill reference
`neo-project/references/neo-mini-app.md`; do not restate it here. Do not invent an external link,
add another auth system or expose arbitrary files. The page is static,
responsive, and uses hashed inline CSS with no network or script permission.

Acceptance: the isolated Style Workshop fixture now opens the personal
domain, signs in, verifies the cards at 390px, checks the MCP discovery
response separately, and opens the real FrameAtlas card without another login.
