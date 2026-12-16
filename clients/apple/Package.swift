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
        // Binary XCFramework produced by `scripts/build-apple-xcframework.sh`.
        // Target name MUST match the C module name declared in `amsg_ffiFFI.modulemap`
        // (`module amsg_ffiFFI`) and imported by `amsg_ffi.swift`.
        .binaryTarget(
            name: "amsg_ffiFFI",
            path: "Frameworks/amsg_ffiFFI.xcframework"
        ),
        // UniFFI-generated Swift bindings wrapping the Rust `amsg-ffi` core
        .target(
            name: "AmsgFFI",
            dependencies: ["amsg_ffiFFI"],
            path: "AmsgAppleKit/Sources/AmsgFFI"
        ),
        // Shared cross-Apple SwiftUI + state + OS shims (macOS, iOS, iPadOS)
        .target(
            name: "AmsgAppleKit",
            dependencies: ["AmsgFFI"],
            path: "AmsgAppleKit/Sources/AmsgAppleKit"
        ),
        // Native macOS Desktop application binary (packaged into `Alkemio Messenger.app`
        // with `Info.plist` and entitlements via `scripts/build-macos-app.sh`)
        .executableTarget(
            name: "AmsgMac",
            dependencies: ["AmsgAppleKit", "AmsgFFI"],
            path: "AmsgMac/Sources",
            exclude: ["Info.plist", "AmsgMac.entitlements"]
        ),
        // Unit tests for MessengerStore, navigation state, and Keychain/mock adapters
        .testTarget(
            name: "AmsgAppleKitTests",
            dependencies: ["AmsgAppleKit", "AmsgFFI"],
            path: "AmsgAppleKit/Tests/AmsgAppleKitTests"
        ),
    ]
)
