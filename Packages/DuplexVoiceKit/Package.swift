// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DuplexVoiceKit",
    // macOS 11 matches Neo.app (mac/NeoY) deployment target.
    platforms: [.iOS(.v17), .macOS(.v11)],
    products: [
        .library(name: "DuplexVoiceKit", targets: ["DuplexVoiceKit"]),
        .library(name: "DuplexVoiceApple", targets: ["DuplexVoiceApple"]),
        .library(name: "DuplexVoiceLiveKit", targets: ["DuplexVoiceLiveKit"]),
        .library(name: "DuplexVoiceAVFoundation", targets: ["DuplexVoiceAVFoundation"]),
    ],
    dependencies: [
        .package(url: "https://github.com/livekit/client-sdk-swift.git", from: "2.19.0"),
    ],
    targets: [
        .target(name: "DuplexVoiceKit"),
        .target(name: "DuplexVoiceApple", dependencies: ["DuplexVoiceKit"]),
        .target(name: "DuplexVoiceLiveKit", dependencies: [
            "DuplexVoiceKit", .product(name: "LiveKit", package: "client-sdk-swift")
        ]),
        .target(name: "DuplexVoiceAVFoundation", dependencies: ["DuplexVoiceKit"]),
        .testTarget(name: "DuplexVoiceKitTests", dependencies: ["DuplexVoiceKit"]),
        .testTarget(name: "DuplexVoiceAVFoundationTests",
                    dependencies: ["DuplexVoiceKit", "DuplexVoiceApple", "DuplexVoiceAVFoundation"]),
    ]
)
