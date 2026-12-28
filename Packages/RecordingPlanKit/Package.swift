// swift-tools-version: 5.9
import PackageDescription

// Shared recording-plan (录制计划) model and take feedback for Neo.app and
// Neo Mobile. Pure Foundation: capture, speech and UI stay in each app.
let package = Package(
    name: "RecordingPlanKit",
    platforms: [.iOS(.v17), .macOS(.v11)],
    products: [
        .library(name: "RecordingPlanKit", targets: ["RecordingPlanKit"]),
    ],
    targets: [
        .target(name: "RecordingPlanKit"),
        .testTarget(name: "RecordingPlanKitTests", dependencies: ["RecordingPlanKit"]),
    ]
)
