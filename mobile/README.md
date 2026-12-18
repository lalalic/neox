# Neo Mobile React Native migration

React Native + Expo SDK 58 renders the four top-level tabs in the opt-in project-react-native.yml build. The default project.yml build remains Swift-only. Original SwiftUI is the visual/functional reference; native protected workflows remain in Swift. This is not yet an unrestricted production cutover.

Development and release decisions follow [Neo Mobile OTA-first principles](../docs/neo-mobile-ota-principles.md). The OTA-owned public service catalog is `mobile/src/config/services.ts` and the read-only public OTA-health client is `mobile/src/services/updateService.ts`; `mobile/src/config/endpoints.ts` remains a compatibility export. The migration and acceptance records below describe historical implementation states; the latest Neo Personal OTA section supersedes earlier hosting proposals.

## Runtime boundaries

| Tab | React Native / OTA | Retained native Swift service |
| --- | --- | --- |
| Chat | Bubbles, Markdown, offline Mermaid, composer, voice controls, local validation | Keychain, durable outbox, SSE/ACK, file/photo pickers, audio engine, protected Markcut preview |
| Jobs | List, status, swipe, pagination interaction | Authorized REST/SSE, state persistence, pause/recover/cancel confirmation, detail/JEL |
| Review | Grouped inbox, metadata, version UI and validation | Idempotent review feedback queue, protected video playback, questionnaire and final approval |
| Connector | Master status, Settings, Actions and active Capture Tour | OAuth/Bonjour, local server, Camera Capture Tour, files, device permissions |

Connector offers an explicit **Pair with nearby Mac** action. Nearby discovery is not authentication: pairing starts only after the user taps Pair, uses the selected saved HTTPS OAuth origin, displays a short verification number for the Mac's approval prompt, and stores the origin-bound OAuth grant only after approval and PKCE exchange. The retired Master Access Code flow remains under Advanced as a recovery option. Selecting a nearby Mac alone never shares credentials or marks it Online.

The narrow native bridges validate per-tab session and exact action types. JavaScript does not receive OAuth/Keychain secrets, private media paths or unrestricted filesystem/model tools. Approval/changes events only open the authoritative native review workflow.

## Personal sign-in code

**Connector → Actions → Get A Sign-In Code** displays the six-digit code on the right of the same row. Use it on the Neo Personal login page. It expires after two minutes and is not stored or logged on the phone. If the row says **Pair again**, pair with Neo Master once to upgrade an older grant that does not record Mac approval. There is no password prompt when requesting a code from a paired phone.

This requires the Neo.app gateway update and a new Neo Mobile native build (`neo-mobile-native-8`); it cannot be enabled by an OTA on runtime 7. The same upstream issuer and browser cookie are reused. No OAuth token is passed to JavaScript, and the route is not available to ordinary MCP clients.

## Build

Requires Node 22 LTS, Xcode/XcodeGen and CocoaPods. From a clean checkout:

    cd mobile && npm ci && npm run typecheck && npm test && cd ..
    ln -s mobile/node_modules node_modules       # only if none exists
    (cd mobile && node write-expo-plist.cjs)
    xcodegen generate --spec project-react-native.yml
    pod install
    xcodebuild -workspace Neox.xcworkspace -scheme NeoxApp -configuration Debug -destination 'generic/platform=iOS' build

To restore Swift-only builds, regenerate from project.yml and exclude the locally generated Expo.plist. Do not delete iPhone stored data or Keychain.

## Cryptographically signed OTA

Set both NEO_MOBILE_UPDATE_URL (HTTPS) and NEO_MOBILE_UPDATE_CERTIFICATE (public PEM path) at native build time. Optional NEO_MOBILE_UPDATE_CHANNEL is production or staging. The app pins the signing certificate; the private signing key must never be committed or shipped. Change runtimeVersion when native modules, dependencies or permissions change. Updates compatible with that native runtime can replace JS without reinstalling the binary.

Local Wi-Fi QA only: NEO_MOBILE_LAN_QA=1 permits a .local HTTP origin, still with RSA-signed manifest and content-addressed assets. The limited mobile/ota/ local publisher and server are NOT for production. Internet hosting belongs in the independently scoped Qili Cloud services/mobile-ota Worker/R2 service once its route and credentials have been safely deployed and live verified. One initial native installation/review is still required; Apple policies also apply to JS functionality changes.

## Physical iPhone 17 acceptance (2026-12-12)

PASS: All four RN top-level screens render, navigate and preserve the original top tabs; original Swift fixture screenshots were compared against RN, with symbols, date formatting, grouped sections and Markdown spacing adjusted.
PASS: Bundled Mermaid SVG renders inline without third-party network calls. Original native Jobs detail opens and returns. React Review row enters protected Swift preview and returns. React Chat clear-history invokes native confirmation, not direct deletion.
PASS: Xcode device builds and signing, TypeScript typecheck and 20 unit tests. Normal launch has Chat composer, Review and Connector tabs, Jobs retry; debug controls hidden.
PASS: RSA-signed JS-only updates all-tabs-v1 -> v2 -> v3 downloaded on the same installed native runtime neo-mobile-native-4; a restart exposed downloaded revision markers without another iPhone app installation.
BLOCKED: Existing Master reauthorization prevents live Chat/Jobs REST/SSE, real review/video and authenticated job-operation E2E. No actual messages were sent, reviews decided or user data deleted.
NOT YET ACCEPTED: Public production OTA endpoint/certificate, native voice/camera/background flows, dark-mode on-device QA, accessibility/dynamic type and full removal of Swift protected review-detail UI.

Do not claim a complete production cutover while these acceptance gates remain open. The opt-in build is the migrated trial; default Swift remains the trusted fallback.

## Neo Master one-tap pairing (2026-12-13)

From Connector, select the nearby Master and use **获取** at the right of the Access code field (or Pair in the nearby Master row). The phone displays a six-digit visual verification number and requests consent over the selected HTTPS OAuth origin. Neo.app shows a matching number in a native Allow/Deny alert. The one-time, 120-second voucher is exchanged through the **existing** OAuth PKCE endpoint and stored only as a per-origin Keychain grant; no Master core token is shown or copied. Verify the iPhone's authenticated MCP and canonical Chat/Jobs readback before clearing retired-origin notices. A failed Review sync is not an authentication failure. The long token remains in Advanced for operator recovery. A newly installed native bundle requires runtime `neo-mobile-native-5`; older JS bundles may not use this action.

## Physical iPhoneHelm Mac-approved pairing E2E (2026-12-13)

The December 12 "BLOCKED: Master reauthorization" finding above is historical. It has now been resolved for the real read-only business paths on the same iPhone 17. Run on an opt-in React Native Debug installation with native runtime neo-mobile-native-5 and the locally installed Neo.app on Neo Master.

- **PASS, baseline:** iPhoneHelm accessibility snapshot and screenshot showed the selected Master chengli as "Pair needed"; Bonjour found nearby Macs but did not claim authentication.
- **PASS, new control:** In Connector / Neo Master / chengli, the rightmost **获取** button is accessible as connectorPairPreferredMaster; native remote-settings Access Code also has a rightmost **获取** button accessible as neoMasterGetAccessCode with neoMasterAccessCodeField.
- **PASS, real consent:** Tapping 获取 opened neoMobilePairWithMac. iPhoneHelm saw the pending six-digit check code via neoMobilePairPending. The actual Neo.app sheet showed the **same** code. Mac's native Allow control was activated only after matching the values. No long Master Access Code was copied or entered.
- **PASS, authorized result:** The pairing sheet closed, selected Master changed from "Pair needed" to **Online**, the retired-host reauthorization banner disappeared and the get-credential action disappeared while authenticated. An unchanged app cold restart restored the authorized state.
- **PASS, actual read-only backend:** Without any fixture launch arguments, Chat displayed four real message rows, Jobs displayed eleven real job rows and no retry error, and Review displayed seven live review groups. Real Job 782 native details opened and returned, and a specific real Review group opened the protected native review preview and returned without submitting feedback.
- **PASS, engineering gates:** macOS OAuth tests (18 passed in the final suite), iOS Xcode device build/code signing and RN TypeScript typecheck + 21 tests passed. The Mac approved the existing one-use OAuth voucher against the selected registered mobile client; no new permanent shared token was introduced.
- **No user-data mutations in smoke tests:** No chat sent, review approved/rejected, job modified, history cleared or private credential echoed. Voice/video playback, actual write paths, dark mode/Dynamic Type, production signed OTA and App Store/TestFlight rollout are still separate acceptance gates.

Local evidence (not committed, because raw screenshots/logs may contain transient device identifiers): ~/Workspace/.tmp/mobile-auto-pair/iphonehelm-pair-start.log, iphonehelm-pair-result.log, iphonehelm-pair-e2e.log, iphonehelm-pair-review-readonly.log, iphonehelm-pair-nested-get2.log and adjacent pair-*.png. No server-side signing key or one-time verification code is present in this README.

## RN Job Detail, Review Detail and Chat formatting simulator acceptance (2026-12-13)

The previous Swift-based Job and Review detail navigation was incomplete in the RN pilot. This update moves ordinary Job activity/detail UI and Review revision/history detail UI into React Native and improves Chat Markdown; native protected services remain deliberately owned by Swift. No changes were sent to the physical iPhone while it was away from Wi-Fi.

- **RN Job Detail**: Tapping a Job row opens the RN detail and returns without switching to the old SwiftUI detail. It has real Relay activity via the existing authenticated Swift store, task captions, metadata collapse, refresh/retry and correct loading/error/empty distinctions. Every action is bound to a session, repository and job ID. The original native detail remains available as a Swift-only/failure fallback.
- **RN Review Detail**: Tapping a group opens RN revision history, selected version, queue state and metadata. A separate explicit "Open video & review" opens the protected native video/approval experience, which is still the sole owner of submission, validations and idempotent feedback. Browser-preview HTML, access tokens and local media paths do not cross into JS. No JS action directly submits decisions.
- **RN Chat formatting**: Renders headings, lists, task checkboxes, paragraphs/blank lines, quotations, code fences with horizontal scroll, styled inline Markdown and safe visible (non-clicking) links. Restricted Mermaid WebView and native Markcut preview are retained. Historical-message reading is not forcibly scrolled to the bottom; the sending state can recover from a missing acknowledgment.
- **PASS, merged code:** TypeScript typecheck and 30/30 unit tests after all three feature branches were integrated.
- **PASS, Xcode simulator:** Full experimental RN iOS simulator build completed after fixing stale CocoaPods Hermes compiler paths. Opt-in scheme NeoMobileReactUITests isolates RN UI tests from the Swift-only unit target.
- **PASS, simulator UI 3/3 across targeted runs:** Job Detail → Activity → metadata → back; Review Detail → protected native preview → back; Chat heading + fenced code + Mermaid WebView + native Markcut preview → back. Fixture arguments were used, so these prove real native/JS bridge UI interaction but not live production backend operations on a user's phone.
- **Historical test limitation:** The older ChatMessageRichUITests test uses SwiftUI static-text selectors for Markcut and Mermaid and is incompatible with RN's semantic preview button. It failed on those old selectors; the new RN-specific rich Chat XCUITest passed. Do not use the obsolete Swift selector result as RN acceptance.
- **STILL NATIVE:** Remote desktop/VNC and Mac login, first-party Mac pairing approval sheet, Capture Tour/camera, Vlog submission, Chat protected media preview and Review protected video/decision submission. Some are deliberately privileged native entry points, not evidence that all UI has migrated.
- **STILL OPEN:** Real iPhone Wi-Fi/iPhoneHelm acceptance for this update, dynamic type and dark mode, voice and camera/background flows, actual write path E2E, production signed OTA and Apple release. Do not claim complete production cutover.

Local simulator evidence and build logs (not committed): ~/Workspace/.tmp/mobile-rn-parity/sim-build2.log, sim-ui-tests2.log, sim-chat-rn-ui.log, plus Xcode test result bundles. The accepted code is on main; this document is not a claim of real phone deployment.

## Physical iPhone 17 regression after RN details update (2026-12-13)

After earlier RN details simulator acceptance, a **physical iPhone 17** paired via Wi-Fi with Neo Master was updated in place to the new opt-in RN Debug app (no uninstall or user-data reset). The first real run exposed two failures that fixtures alone did not catch:

1. **Job Activity authorization (Mac):** The canonical, redacted history route /relay/api/events accepted the old Master privileged access token but returned 403 to the Mac-approved, registered Neo Mobile OAuth token. The Mobile Jobs listing still worked, obscuring the error until entering a real Job. The Mac-side gateway now additionally accepts only enrolled, active registered Neo Mobile OAuth grants, not generic OAuth or anonymous callers. It retains repository+job+fixed-limit checks, exact Job preflight and the existing allowlisted credential-redacted projection. Dedicated macOS tests passed 32/32; the Mac's signed, watchdog-protected install-local.sh deployed the update successfully.
2. **Review native preview dismiss (iPhone):** Closing the inner SwiftUI preview left a full-screen native Inbox over RN detail, so the apparent RN Back control existed but was not hittable. The RN-owned one-off preview now dismisses the native host after the inner sheet closes; the normal Swift-only review Inbox keeps its prior behavior. Added an XCUITest assertion that RN Back must be hittable, not just present.

The phone had previously selected a different nearby Mac (maggies-macbook-pro) in its persisted preferred-Master setting. A Connector selection restored chengli Online using the existing credential, without re-pairing or copying a long token. This selection issue was not established to be caused by the new installation.

**Final physical iPhoneHelm result: PASS, with a normal no-fixture cold launch.** Connector chengli Online, 11 real Jobs, Job #782 RN Detail with real canonical Activity events (no retry/unavailable state), Job metadata and Back, seven real Review groups, RN Review details to protected native preview to RN detail to inbox, four real Chat messages with composer, all passed in one complete session. A separate physical-device rich-chat fixture session verified heading, code fence, Mermaid WebView and Markcut action, then a fresh normal cold launch restored the real message feed. No chat was sent, no Job changed and no review decision submitted.

Local evidence only (may contain private titles and metadata; never commit screenshots or raw logs): ~/Workspace/.tmp/mobile-rn-parity-iphone/iphonehelm-cold-final.log, iphonehelm-rich-fixture.log, iphonehelm-review-return-chat2.log, mac-hotfix-tests.log, mac-live-install.log, and real-*.png, rich-chat.png. Production OTA/App Store, write-paths, voice, camera, accessibility/dark-mode and broader native-UI conversion remain separate gates.

## Direct Review and staged alternate Master (2026-12-13)

The primary Review list row now opens the selected newest revision's **real protected native preview** in one tap. There is no mandatory RN revision-detail screen; if a group has multiple versions, its separate **History** action still presents RN version details. Closing the native preview must return to the same inbox without leaving a full-screen native overlay or implicitly submitting an approval.

In Connector, tapping a different nearby Mac or its **Get** pairing action opens an **isolated candidate session**. The current Master selection, saved endpoint and active RemoteMCPClient (used by Chat, Jobs and Reviews) must remain unchanged throughout discovery, preview, failure and cancel. The candidate's independently verified/authenticated connection commits the newly connected Master to preferences. The Swift-only fallback shares the same staged UX. A preview cannot revoke the live Master's credential.

Acceptance: RN TypeScript typecheck and 30/30 unit tests pass. On the physical iPhone 17, iPhoneHelm opened the alternate discovered Mac (maggies-macbook-pro) and closed it without switching the currently Online chengli Master, retained 11 real Jobs and four real Chat messages, and verified direct Review row to native video/review, native close to inbox, with seven real review groups. No actual pairing request, review decision, task mutation or message was sent. Logs/screenshots, kept private: ~/Workspace/.tmp/mobile-direct-review-staged-master/iphonehelm-e2e.log and *.png.

## No-intermediate-list native Review destination (2026-12-13)

A follow-up physical iPhone report revealed that tapping an RN Review row still opened a separate native Inbox as a full-screen host, then layered the selected native review sheet over that Inbox. Even if the selected preview appeared eventually, the extra native list was not the requested interaction.

**Fix:** The RN-owned one-off request (requestedPreviewID plus dismissAfterRequestedPreview) now uses a dedicated root that displays only a loading placeholder until the exact requested revision resolves, then renders the protected review screen directly. It does not construct the native Inbox List or present a second sheet. The native review Close dismisses the full-screen destination directly back to the RN list. Standard Swift-only Inbox and standalone notification/deep-link flows retain their previous list/sheet routing. An explicit review ID takes priority over a pending unrelated push-notification ID.

**Physical-device acceptance:** New signed native iPhone Debug build installed in place. iPhoneHelm tapped an actual Review row, saw markcutReviewDirectPreview and markcutReviewPreviewClose, no native Inbox Close or intermediate RN detail, captured the video/review screen itself, closed it directly to seven RN review rows and confirmed 11 Jobs remained readable with chengli Online. No approval, feedback, message or job change was submitted. Evidence: ~/Workspace/.tmp/mobile-review-direct-root/final-iphonehelm-e2e.log, review-direct-view.png, review-return-inbox.png. The RN list can remain in the underlying accessibility hierarchy but does not appear as an extra native popup; this distinction is confirmed by screenshot.

## One-popup Connector acquisition (2026-12-13)

The RN Connector and native Swift fallback now display Master rows without inline "获取" actions. Tapping an unpaired Master opens one popup containing the single primary "获取" action. The existing Mac-approved, device-bound OAuth workflow continues in that same popup, shows the matching verification digits while awaiting Mac approval, and dismisses on authenticated success. It must not chain into a second Desktop/Mac account setup popup; Desktop login remains a separate action. Tapping a different nearby Master leaves the already connected Master untouched until the candidate actually authenticates. Background Master reconnect checks are suspended while a pairing popup is active.

Read-only physical iPhone 17 iPhoneHelm acceptance: list with no 获取 (no deprecated connectorPairPreferredMaster or connectorPairMaster controls), open nearby maggies-macbook-pro to one popup with a labeled 获取 button (neoMobilePairWithMac), close the popup, verify chengli remains Online and 11 real Job rows are readable. TypeScript checks and 31/31 tests PASS; full signed iPhone RN Debug app built and installed in place. No pairing approval was requested from the other Mac, so the new enrollment success path was not physically exercised in this run; existing verified Mac-approved OAuth and dismissal logic remain. Evidence: ~/Workspace/.tmp/mobile-connector-one-popup/iphonehelm-one-popup-e2e.log and *.png. Public OTA/TestFlight unchanged.

## Neo Personal shared OTA

OTA belongs to Neo Personal, not Qili Cloud. Shared personal endpoint: https://my.neo.qili2.com/ota/v1/apps/neo-mobile/manifest. Each application has an independent pinned X509 certificate, signing key/publisher token, runtime, channel and rollback history. Neo Master alone holds private credentials.

Neo Mobile needs a one-time native iOS build with Expo Updates public URL, staging channel, certificate and runtime neo-mobile-native-6. Future JS/RN layout/business-logic changes use cd mobile && npm run ota:publish:staging without Xcode. New Swift/Bridge/native module changes need a new signed native binary. See services/personal-ota/README.md.

## Neo Personal signed OTA: physical iPhone Release E2E PASS (2026-12-13)

Owner is Neo Personal on Neo Master, not Qili Cloud. Stable native bootstrap: https://my.neo.qili2.com/ota/v1/apps/neo-mobile/manifest.

The first signed Release build (neo-mobile-native-6) passed real RN Connector/Jobs checks but rejected OTA because a bare self-signed OpenSSL cert lacked the Digital Signature and Code Signing usages required by Expo iOS. The embedded fallback remained available. The Neo Personal multi-app registration now uses Expo's official signing certificate generator and checks both required extensions. Each app has its own owner-only signing identity and publisher token. The old staging key was backed up privately; native compatibility runtime intentionally bumped to neo-mobile-native-7.

A signed Release native7 binary was installed in place on iPhone 17, with pinned official Expo certificate, staging channel, matching personal manifest and native anti-bricking fallback enabled. The app launched as neo-personal-ota-v3-no-build / embedded / neo-mobile-native-7, with chengli Online, 11 real Jobs, and four RN Connector menus.

After installation, ONLY TypeScript was changed: the JS revision became neo-personal-ota-v4-certified and the RN Connector Updates subtitle became Signed UI updates — verified OTA. Running npm run ota:publish:staging from mobile/ exported the JS bundle, signed on Neo Master, uploaded and verified manifest/assets over personal HTTPS. No Xcode, device install or native rebuild occurred between v3 and v4.

The same installed iPhone Release app checked Connector > Updates > Check for UI Updates. It displayed Update downloaded. Restart to apply and exposed Restart to Apply. iPhoneHelm pressed Apply and verified UI neo-personal-ota-v4-certified / downloaded / neo-mobile-native-7 with 11 real Jobs. A separate cold startup retained the downloaded version, chengli Online, all four RN menu entries, the JS-owned Neo Personal URL shown under About, and the Privacy page. A screenshot visibly confirms the changed Updates subtitle. The title's accessibility selector currently omits the subtitle, hence an initial subtitle-only assertion was false although the displayed screen is correct.

TypeScript typecheck and 33/33 JS tests passed. The personal OTA server and official certificate registration tests passed 2/2. An independent ota-smoke app published two signed releases, read back assets and rolled back to the first version. No message was sent, review approved or Job changed.

Private evidence on Neo Master (do not commit screenshot/user metadata): ~/Workspace/.tmp/neo-personal-ota/runtime7-native/iphone-runtime7-baseline.log, iphone-v4-ota-fetch2.log, iphone-v4-apply.log, iphone-v4-cold-persist.log, v4-connector-menu-cold.png, v4-connector-about-cold.png, plus ~/Workspace/.tmp/neo-personal-ota/runtime7-v4-js-only-publish.log.

Release boundaries: STAGING ONLY on a developer-signed physical iPhone Release configuration, not an App Store/TestFlight public rollout. Changes to Swift, native dependencies, permissions or native bridge need a new binary. The native OTA bootstrap URL and pinned certificate remain a trust anchor; Expo URL override needs disabling anti-bricking and is deliberately not used. Keep the personal manifest URL stable while rerouting its Neo Master tunnel backend. JS-owned business/UI URLs in mobile/src/config/endpoints.ts may change via OTA; existing Swift OAuth/Keychain endpoints remain native-managed until a supported bridge is implemented.

### Reusable authenticated actions and Dots chat (native runtime 9)

Connector now describes server-backed rows in `src/connector/actions.ts`.
JavaScript uses `pairedREST` with a method and one relative action name
(e.g. `POST /get-code`). The existing React Native module delegates to
Swift, which binds the request to the active tab and selected paired
Master, keeps OAuth credentials in Keychain, and adds the fixed
`/mobile/actions/` prefix. No raw URL, arbitrary headers, redirects, or
credential access are exposed to JavaScript. Neo Master registers and
authorizes each action with its own input schema. UI and new server-backed
action calls can change with signed OTA once runtime 9 is installed. Native
Photos, local file actions, and device permissions remain native.

The Chat composer starts in **Neo Chat**. Its destination picker lists
the active **Dots** seats for an explicitly paired phone. A selected
seat has its own transcript and draft. A waiting question receives an
answer; otherwise the message becomes a direction for that exact seat
and generation. A changed seat is never silently substituted. The
mobile Dots composer is text-only; it does not clear, replace, or delete
agents or archives. The recent transcript is bounded for mobile.
