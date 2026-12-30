# Neo 小程序 home

Open the personal domain in a browser or use **Neo.app → Neo 小程序…**.
A top-level browser GET of the existing personal origin redirects to
`/apps/`. The existing machine-readable GET / discovery response and
all MCP/API paths remain unchanged. This launcher uses the standard
Neo Personal login and allows only top-level browser navigation.
No generation, job, or other app action starts from loading the launcher.

Apps installed with `neo app install` appear first and need no Neo.app change or
restart. `NeoMiniApp.swift` reads what the Harness installed and
`NeoMiniAppHost.swift` serves every one of them under `/apps/<id>/`: sign-in,
guest links, request checks, pages and forwarding to the app's loopback service.
The app folder and service contract is owned by the Harness Skill reference
`neo-project/references/neo-mini-app.md`; do not restate it here.

The fixed card registry in `NeoMiniAppsPage.swift` lists the older personal app
routes that are still compiled into Neo.app. Do not add new apps to it. Do not invent an external link,
add another auth system or expose arbitrary files. The page is static,
responsive, and uses hashed inline CSS with no network or script permission.

Acceptance: the isolated Style Workshop fixture now opens the personal
domain, signs in, verifies the seven cards at 390px, checks the MCP discovery
response separately, and opens the real FrameAtlas card without another login.
