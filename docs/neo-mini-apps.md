# Neo 小程序 home

Open the personal domain in a browser or use **Neo.app → Neo 小程序…**.
A top-level browser GET of the existing personal origin redirects to
`/apps/`. The existing machine-readable GET / discovery response and
all MCP/API paths remain unchanged. This launcher uses the standard
Neo Personal login and allows only top-level browser navigation.
No generation, job, or other app action starts from loading the launcher.

The cards are collected on each request from the apps' own `mini-app.json`:
apps installed with `neo app install`, and folders in the active Harness whose
manifest points to another service's page (`opens`: Neos and the dashboard).
Neo.app holds no app: no page, rule or list. Its part is

- `NeoMiniApp.swift`: reads the manifests, guest links;
- `NeoMiniAppHost.swift`: `/apps/<id>/`: sign-in, request checks, pages, files and
  forwarding to the app's loopback service; permissions come from `allows`;
- `NeoMiniAppNative.swift`: what only this Mac app can do (`recording-plan`,
  `desktop-sprite`, `paired-node`), for an app that lists it in `native`.

A page request to an address in an app's `was` is redirected to the app. The app
folder and service contract is owned by the Harness Skill reference
`neo-project/references/neo-mini-app.md`; do not restate it here. Do not add an
auth system or put app code into Neo.app. The home page is static, responsive,
and uses hashed inline CSS with no network or script permission.
