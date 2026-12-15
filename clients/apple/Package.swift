// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "AlkemioMessengerApple",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(
            name: "AmsgAppleKit",
            targets: ["AmsgAppleKit"]
        ),
        .executable(
            name: "AmsgMac",
            targets: ["AmsgMac"]
        ),
    ],
    targets: [
        // Binary XCFramework produced by `scripts/build-apple-xcframework.sh`
        .binaryTarget(
            name: "AmsgFfiFFI",
            path: "Frameworks/AmsgFfiFFI.xcframework"
        ),
        // UniFFI-generated Swift bindings wrapping the Rust `amsg-ffi` core
        .target(
            name: "AmsgFFI",
            dependencies: ["AmsgFfiFFI"],
            path: "AmsgAppleKit/Sources/AmsgFFI"
        ),
        // Shared cross-Apple SwiftUI + state + OS shims (macOS, iOS, iPadOS)
        .target(
            name: "AmsgAppleKit",
            dependencies: ["AmsgFFI"],
            path: "AmsgAppleKit/Sources/AmsgAppleKit"
        ),
        // Native macOS Desktop application shell
        .executableTarget(
            name: "AmsgMac",
            dependencies: ["AmsgAppleKit", "AmsgFFI"],
            path: "AmsgMac/Sources",
            exclude: ["Info.plist"]
        ),
        // Unit tests for MessengerStore, navigation state, and Keychain/mock adapters
        .testTarget(
            name: "AmsgAppleKitTests",
            dependencies: ["AmsgAppleKit", "AmsgFFI"],
            path: "AmsgAppleKit/Tests/AmsgAppleKitTests"
        ),
    ]
)
