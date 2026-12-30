# Neo 小程序 home

Open the personal domain in a browser or use **Neo.app → Neo 小程序…**.
A top-level browser GET of the existing personal origin redirects to
`/apps/`. The existing machine-readable GET / discovery response and
all MCP/API paths remain unchanged. This launcher uses the standard
Neo Personal login and allows only top-level browser navigation.
No generation, job, or other app action starts from loading the launcher.

The fixed card registry in `NeoMiniAppsPage.swift` lists existing supported
personal app routes. Add an entry there only when a new app has a verified
gateway route and login return target. Do not invent an external link,
add another auth system or expose arbitrary files. The page is static,
responsive, and uses hashed inline CSS with no network or script permission.

Acceptance: the isolated Style Workshop fixture now opens the personal
domain, signs in, verifies the seven cards at 390px, checks the MCP discovery
response separately, and opens the real FrameAtlas card without another login.
