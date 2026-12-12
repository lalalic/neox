# Neo Mobile React Native migration — Jobs slice

The Swift app is the visual and behavior reference. The opt-in React Native build keeps the existing top-level tabs, native login, secure storage, network calls, push, voice, VNC and existing Chat/Review/Connector. Jobs uses a React Native list in the original navigation stack, not a separate demo screen. It consumes display-only job snapshots and a scoped action bridge; Swift retains the existing store, gateway authorization, cancellation confirmation, details and JEL. Native Jobs is the fallback. This is not a complete migration.

## Build and test

Use Node 22 LTS, Xcode and CocoaPods. From repository root:

```sh
cd mobile && npm ci && npm run typecheck && npm test && cd ..
ln -s mobile/node_modules node_modules # only if no existing root node_modules
(cd mobile && node write-expo-plist.cjs)
xcodegen generate --spec project-react-native.yml
pod install
xcodebuild -workspace Neox.xcworkspace -scheme NeoxApp -configuration Debug -destination 'generic/platform=iOS' build
```

Install the signed build through the established Apple delivery process. Open Jobs directly. Use the Swift-only project.yml to build the original implementation. Remove the generated Expo.plist first when returning to the Swift-only build. Do not commit generated local Xcode settings, build artifacts or private signing keys.

OTA defaults to disabled. Set NEO_MOBILE_UPDATE_URL and NEO_MOBILE_UPDATE_CERTIFICATE (PEM public signing certificate path) before generating the native plist and building. Production requires HTTPS, a reviewed signed update service, runtime-version compatibility, rollback and release approval. Local QA may explicitly set NEO_MOBILE_LAN_QA=1 for a .local HTTP origin. Never use the local QA publisher/server for production: only asset-free iOS exports are supported. Native dependencies or capabilities require a new native build and applicable review; Apple rules also apply to JS-only updates.

## Device acceptance, 2026-12-12

- Physical iPhone 17, same fixture dataset and Swift reference screenshot: Jobs list, state symbols, labels, dates and separators compared visually.
- Signed native runtime-2 built and installed; embedded jobs-v1 rendered.
- Signed JS-only jobs-v2 fixed spinner, separators, chevrons and running symbol animation. Download and relaunch showed jobs-v2/downloaded with no second installation.
- Fixture job row -> original native detail -> back passed before and after OTA.
- Normal launch: Chat composer, Jobs retry, Review tab navigation, Connector controls present; QA UI absent.
- TypeScript typecheck and five logic tests passed.
- Blockers: existing Master reauthorization banner and Jobs retry prevent live-data E2E. No real task mutation was executed. Swipe, pagination, live data, dynamic type, dark-mode parity, recovery/rollback and full Chat/Review/Connector migration remain unaccepted. Production OTA service not configured. Do not mark release-ready or merge as a complete migration.
