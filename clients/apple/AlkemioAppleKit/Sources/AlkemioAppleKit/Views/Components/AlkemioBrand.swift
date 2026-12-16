import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Official Alkemio visual identity sourced from `alkem-io/client-web`.
public enum AlkemioBrand {
    /// Primary Alkemio cyan accent (`#09BCD4`).
    public static let cyan = Color(red: 9.0 / 255.0, green: 188.0 / 255.0, blue: 212.0 / 255.0)
    /// Alkemio deep slate (`#2D546A`).
    public static let slate = Color(red: 45.0 / 255.0, green: 84.0 / 255.0, blue: 106.0 / 255.0)

    public static let appIconResourceName = "alkemio-icon-512"
    public static let lightWordmarkResourceName = "alkemio-logo"
    public static let darkWordmarkResourceName = "alkemio-logo-white"

    private static let swiftPMBundleName = "AlkemioApple_AlkemioAppleKit"

    /// Resolves the `AlkemioAppleKit` resource bundle safely across both packaged macOS `.app`
    /// bundles (`Contents/Resources/<bundle>.bundle`) and SwiftPM (`swift test` / `swift run`).
    public static var resourceBundle: Bundle {
        if let resURL = Bundle.main.resourceURL?
            .appendingPathComponent("\(swiftPMBundleName).bundle"),
           let bundle = Bundle(url: resURL)
        {
            return bundle
        }
        let rootURL = Bundle.main.bundleURL
            .appendingPathComponent("\(swiftPMBundleName).bundle")
        if let bundle = Bundle(url: rootURL) {
            return bundle
        }
        return Bundle.module
    }

    public static func pngResourceURL(named name: String) -> URL? {
        resourceBundle.url(forResource: name, withExtension: "png")
    }

    public static func loadImage(named name: String) -> Image? {
        guard let url = pngResourceURL(named: name) else { return nil }
        #if os(macOS)
        guard let nsImage = NSImage(contentsOf: url) else { return nil }
        return Image(nsImage: nsImage)
        #elseif canImport(UIKit)
        guard let uiImage = UIImage(contentsOfFile: url.path) else { return nil }
        return Image(uiImage: uiImage)
        #else
        return nil
        #endif
    }
}

/// Official square Alkemio app mark (sourced from `client-web/public/icons/icon-512.png`).
public struct AlkemioAppMarkView: View {
    let size: CGFloat
    let cornerRadius: CGFloat

    public init(size: CGFloat = 72, cornerRadius: CGFloat? = nil) {
        self.size = size
        self.cornerRadius = cornerRadius ?? (size * 0.24)
    }

    public var body: some View {
        if let image = AlkemioBrand.loadImage(named: AlkemioBrand.appIconResourceName) {
            image
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [AlkemioBrand.cyan, AlkemioBrand.slate],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: size, height: size)
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: size * 0.44, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
    }
}

/// Official adaptive Alkemio wordmark (`logo.png` in Light mode, `logo-white.png` in Dark mode).
public struct AlkemioWordmarkView: View {
    @Environment(\.colorScheme) private var colorScheme
    let height: CGFloat

    public init(height: CGFloat = 24) {
        self.height = height
    }

    public var body: some View {
        let resourceName =
            colorScheme == .dark
            ? AlkemioBrand.darkWordmarkResourceName
            : AlkemioBrand.lightWordmarkResourceName
        if let image = AlkemioBrand.loadImage(named: resourceName) {
            image
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(height: height)
                .accessibilityLabel("Alkemio")
        } else {
            Text("Alkemio")
                .font(.title.weight(.semibold))
        }
    }
}
