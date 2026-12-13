# Neo Mobile React Native migration

React Native + Expo SDK 58 renders the four top-level tabs in the opt-in project-react-native.yml build. The default project.yml build remains Swift-only. Original SwiftUI is the visual/functional reference; native protected workflows remain in Swift. This is not yet an unrestricted production cutover.

## Runtime boundaries

| Tab | React Native / OTA | Retained native Swift service |
| --- | --- | --- |
| Chat | Bubbles, Markdown, offline Mermaid, composer, voice controls, local validation | Keychain, durable outbox, SSE/ACK, file/photo pickers, audio engine, protected Markcut preview |
| Jobs | List, status, swipe, pagination interaction | Authorized REST/SSE, state persistence, pause/recover/cancel confirmation, detail/JEL |
| Review | Grouped inbox, metadata, version UI and validation | Idempotent review feedback queue, protected video playback, questionnaire and final approval |
| Connector | Master status, Requests, Actions, Tools and Siri sections | OAuth/Bonjour, local server, Camera Capture Tour, files, device permissions |

Connector offers an explicit **Pair with nearby Mac** action. Nearby discovery is not authentication: pairing starts only after the user taps Pair, uses the selected saved HTTPS OAuth origin, displays a short verification number for the Mac's approval prompt, and stores the origin-bound OAuth grant only after approval and PKCE exchange. The retired Master Access Code flow remains under Advanced as a recovery option. Selecting a nearby Mac alone never shares credentials or marks it Online.

The narrow native bridges validate per-tab session and exact action types. JavaScript does not receive OAuth/Keychain secrets, private media paths or unrestricted filesystem/model tools. Approval/changes events only open the authoritative native review workflow.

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
