// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "AlkemioApple",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(
            name: "AlkemioAppleKit",
            targets: ["AlkemioAppleKit"]
        ),
        .executable(
            name: "AlkemioMac",
            targets: ["AlkemioMac"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/livekit/client-sdk-swift.git", from: "2.21.0"),
    ],
    targets: [
        // Binary XCFramework produced by `scripts/build-apple-xcframework.sh`.
        // Target name MUST match the C module name declared in `alkemio_ffiFFI.modulemap`
        // (`module alkemio_ffiFFI`) and imported by `alkemio_ffi.swift`.
        .binaryTarget(
            name: "alkemio_ffiFFI",
            path: "Frameworks/alkemio_ffiFFI.xcframework"
        ),
        // UniFFI-generated Swift bindings wrapping the Rust `alkemio-ffi` core
        .target(
            name: "AlkemioFFI",
            dependencies: ["alkemio_ffiFFI"],
            path: "AlkemioAppleKit/Sources/AlkemioFFI"
        ),
        // Shared cross-Apple SwiftUI + state + OS shims (macOS, iOS, iPadOS)
        .target(
            name: "AlkemioAppleKit",
            dependencies: [
                "AlkemioFFI",
                .product(name: "LiveKit", package: "client-sdk-swift"),
            ],
            path: "AlkemioAppleKit/Sources/AlkemioAppleKit",
            resources: [
                .process("Resources"),
            ]
        ),
        // Native macOS Desktop application binary (packaged into `Alkemio.app`
        // with `Info.plist` and entitlements via `scripts/build-macos-app.sh`)
        .executableTarget(
            name: "AlkemioMac",
            dependencies: ["AlkemioAppleKit", "AlkemioFFI"],
            path: "AlkemioMac/Sources",
            exclude: [
                "Info.plist",
                "Info-AppStore.plist",
                "AlkemioMac.entitlements",
                "AlkemioMac-AppStore.entitlements",
                "Assets.xcassets",
            ]
        ),
        // Unit tests for MessengerStore, navigation state, and Keychain/mock adapters
        .testTarget(
            name: "AlkemioAppleKitTests",
            dependencies: ["AlkemioAppleKit", "AlkemioFFI"],
            path: "AlkemioAppleKit/Tests/AlkemioAppleKitTests"
        ),
    ]
)
