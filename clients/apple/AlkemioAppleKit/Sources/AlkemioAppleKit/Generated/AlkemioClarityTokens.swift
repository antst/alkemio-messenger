// GENERATED FILE — DO NOT EDIT BY HAND.
// Source: design/tokens.json, design/strings.json, design/commands.json, design/icons.json
// Regenerate with: python3 scripts/gen-design-assets.py --write

import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Platform-agnostic Alkemio Clarity design tokens generated from `design/tokens.json`.
public enum ClarityTokens {
    private typealias RGBA = (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)

    private static func adaptiveColor(
        light: RGBA,
        dark: RGBA,
        highContrastLight: RGBA,
        highContrastDark: RGBA
    ) -> Color {
        #if os(macOS)
        let nsColor = NSColor(name: nil) { appearance in
            let best = appearance.bestMatch(from: [
                .aqua,
                .darkAqua,
                .accessibilityHighContrastAqua,
                .accessibilityHighContrastDarkAqua,
            ])
            let c: RGBA
            switch best {
            case .accessibilityHighContrastDarkAqua:
                c = highContrastDark
            case .accessibilityHighContrastAqua:
                c = highContrastLight
            case .darkAqua:
                c = dark
            default:
                c = light
            }
            return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
        }
        return Color(nsColor: nsColor)
        #else
        let uiColor = UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let isHighContrast = traits.accessibilityContrast == .high
            let c: RGBA
            if isDark {
                c = isHighContrast ? highContrastDark : dark
            } else {
                c = isHighContrast ? highContrastLight : light
            }
            return UIColor(red: c.r, green: c.g, blue: c.b, alpha: c.a)
        }
        return Color(uiColor: uiColor)
        #endif
    }

    public enum Colors {
        public static let surfaceCanvas: Color = ClarityTokens.adaptiveColor(
            light: (1.0000, 1.0000, 1.0000, 1.0000),
            dark: (0.1098, 0.1176, 0.1333, 1.0000),
            highContrastLight: (1.0000, 1.0000, 1.0000, 1.0000),
            highContrastDark: (0.0784, 0.0863, 0.0980, 1.0000)
        )
        public static let surfaceSidebar: Color = ClarityTokens.adaptiveColor(
            light: (0.9529, 0.9608, 0.9686, 1.0000),
            dark: (0.0902, 0.0980, 0.1098, 1.0000),
            highContrastLight: (0.9529, 0.9608, 0.9686, 1.0000),
            highContrastDark: (0.0667, 0.0745, 0.0863, 1.0000)
        )
        public static let surfaceRail: Color = ClarityTokens.adaptiveColor(
            light: (0.9255, 0.9373, 0.9490, 1.0000),
            dark: (0.0745, 0.0824, 0.0902, 1.0000),
            highContrastLight: (0.9255, 0.9373, 0.9490, 1.0000),
            highContrastDark: (0.0510, 0.0588, 0.0706, 1.0000)
        )
        public static let surfaceRaised: Color = ClarityTokens.adaptiveColor(
            light: (0.9451, 0.9529, 0.9647, 1.0000),
            dark: (0.1451, 0.1569, 0.1765, 1.0000),
            highContrastLight: (0.9255, 0.9373, 0.9490, 1.0000),
            highContrastDark: (0.1333, 0.1451, 0.1647, 1.0000)
        )
        public static let surfaceOverlay: Color = ClarityTokens.adaptiveColor(
            light: (1.0000, 1.0000, 1.0000, 1.0000),
            dark: (0.1647, 0.1765, 0.2000, 1.0000),
            highContrastLight: (1.0000, 1.0000, 1.0000, 1.0000),
            highContrastDark: (0.1529, 0.1647, 0.1882, 1.0000)
        )
        public static let surfaceHover: Color = ClarityTokens.adaptiveColor(
            light: (0.0000, 0.0000, 0.0000, 0.0400),
            dark: (1.0000, 1.0000, 1.0000, 0.0600),
            highContrastLight: (0.0000, 0.0000, 0.0000, 0.0800),
            highContrastDark: (1.0000, 1.0000, 1.0000, 0.1000)
        )
        public static let surfacePressed: Color = ClarityTokens.adaptiveColor(
            light: (0.0000, 0.0000, 0.0000, 0.0800),
            dark: (1.0000, 1.0000, 1.0000, 0.1000),
            highContrastLight: (0.0000, 0.0000, 0.0000, 0.1400),
            highContrastDark: (1.0000, 1.0000, 1.0000, 0.1600)
        )
        public static let surfaceSelected: Color = ClarityTokens.adaptiveColor(
            light: (0.0431, 0.4471, 0.5216, 0.1400),
            dark: (0.1804, 0.7686, 0.8549, 0.2400),
            highContrastLight: (0.0431, 0.4471, 0.5216, 0.2200),
            highContrastDark: (0.1804, 0.7686, 0.8549, 0.3200)
        )
        public static let surfaceOwn: Color = ClarityTokens.adaptiveColor(
            light: (0.9647, 0.9765, 0.9804, 1.0000),
            dark: (0.1216, 0.1373, 0.1529, 1.0000),
            highContrastLight: (0.9451, 0.9647, 0.9686, 1.0000),
            highContrastDark: (0.0980, 0.1137, 0.1294, 1.0000)
        )
        public static let surfaceStage: Color = ClarityTokens.adaptiveColor(
            light: (0.0549, 0.0588, 0.0667, 1.0000),
            dark: (0.0549, 0.0588, 0.0667, 1.0000),
            highContrastLight: (0.0549, 0.0588, 0.0667, 1.0000),
            highContrastDark: (0.0549, 0.0588, 0.0667, 1.0000)
        )
        public static let surfaceHud: Color = ClarityTokens.adaptiveColor(
            light: (0.0784, 0.0863, 0.0980, 0.7800),
            dark: (0.0784, 0.0863, 0.0980, 0.7800),
            highContrastLight: (0.0784, 0.0863, 0.0980, 0.9000),
            highContrastDark: (0.0784, 0.0863, 0.0980, 0.9000)
        )
        public static let separator: Color = ClarityTokens.adaptiveColor(
            light: (0.0000, 0.0000, 0.0000, 0.0900),
            dark: (1.0000, 1.0000, 1.0000, 0.0900),
            highContrastLight: (0.0000, 0.0000, 0.0000, 0.3000),
            highContrastDark: (1.0000, 1.0000, 1.0000, 0.3000)
        )
        public static let textPrimary: Color = ClarityTokens.adaptiveColor(
            light: (0.1020, 0.1137, 0.1294, 1.0000),
            dark: (0.9490, 0.9569, 0.9647, 1.0000),
            highContrastLight: (0.1020, 0.1137, 0.1294, 1.0000),
            highContrastDark: (1.0000, 1.0000, 1.0000, 1.0000)
        )
        public static let textSecondary: Color = ClarityTokens.adaptiveColor(
            light: (0.3608, 0.4000, 0.4392, 1.0000),
            dark: (0.6392, 0.6745, 0.7098, 1.0000),
            highContrastLight: (0.1020, 0.1137, 0.1294, 1.0000),
            highContrastDark: (0.9490, 0.9569, 0.9647, 1.0000)
        )
        public static let textTertiary: Color = ClarityTokens.adaptiveColor(
            light: (0.5412, 0.5765, 0.6118, 1.0000),
            dark: (0.4353, 0.4706, 0.5098, 1.0000),
            highContrastLight: (0.3608, 0.4000, 0.4392, 1.0000),
            highContrastDark: (0.6392, 0.6745, 0.7098, 1.0000)
        )
        public static let accent: Color = ClarityTokens.adaptiveColor(
            light: (0.0431, 0.4471, 0.5216, 1.0000),
            dark: (0.1804, 0.7686, 0.8549, 1.0000),
            highContrastLight: (0.0314, 0.3490, 0.4078, 1.0000),
            highContrastDark: (0.3608, 0.8824, 0.9608, 1.0000)
        )
        public static let accentText: Color = ClarityTokens.adaptiveColor(
            light: (0.0314, 0.3490, 0.4078, 1.0000),
            dark: (0.3608, 0.8824, 0.9608, 1.0000),
            highContrastLight: (0.0314, 0.3490, 0.4078, 1.0000),
            highContrastDark: (0.3608, 0.8824, 0.9608, 1.0000)
        )
        public static let textOnAccent: Color = ClarityTokens.adaptiveColor(
            light: (1.0000, 1.0000, 1.0000, 1.0000),
            dark: (0.0235, 0.1647, 0.1922, 1.0000),
            highContrastLight: (1.0000, 1.0000, 1.0000, 1.0000),
            highContrastDark: (0.0157, 0.1176, 0.1412, 1.0000)
        )
        public static let brandCyan: Color = ClarityTokens.adaptiveColor(
            light: (0.0353, 0.7373, 0.8314, 1.0000),
            dark: (0.0353, 0.7373, 0.8314, 1.0000),
            highContrastLight: (0.0353, 0.7373, 0.8314, 1.0000),
            highContrastDark: (0.0353, 0.7373, 0.8314, 1.0000)
        )
        public static let success: Color = ClarityTokens.adaptiveColor(
            light: (0.1216, 0.6157, 0.3333, 1.0000),
            dark: (0.2392, 0.8392, 0.5490, 1.0000),
            highContrastLight: (0.0863, 0.4784, 0.2510, 1.0000),
            highContrastDark: (0.3608, 0.9098, 0.6471, 1.0000)
        )
        public static let danger: Color = ClarityTokens.adaptiveColor(
            light: (0.8510, 0.1765, 0.1255, 1.0000),
            dark: (1.0000, 0.4196, 0.3765, 1.0000),
            highContrastLight: (0.7059, 0.1373, 0.0941, 1.0000),
            highContrastDark: (1.0000, 0.5412, 0.5020, 1.0000)
        )
        public static let warning: Color = ClarityTokens.adaptiveColor(
            light: (0.7804, 0.4667, 0.0000, 1.0000),
            dark: (1.0000, 0.6902, 0.1255, 1.0000),
            highContrastLight: (0.6196, 0.3686, 0.0000, 1.0000),
            highContrastDark: (1.0000, 0.7686, 0.3020, 1.0000)
        )
        public static let ai: Color = ClarityTokens.adaptiveColor(
            light: (0.4784, 0.3020, 0.8471, 1.0000),
            dark: (0.6941, 0.5922, 0.9882, 1.0000),
            highContrastLight: (0.3725, 0.2392, 0.7686, 1.0000),
            highContrastDark: (0.7804, 0.6980, 1.0000, 1.0000)
        )
    }

    public static let avatarPalette: [Color] = [
        Color(.sRGB, red: 0.0431, green: 0.4471, blue: 0.5216, opacity: 1.0000),
        Color(.sRGB, red: 0.1686, green: 0.4235, blue: 0.6902, opacity: 1.0000),
        Color(.sRGB, red: 0.1843, green: 0.5216, blue: 0.3529, opacity: 1.0000),
        Color(.sRGB, red: 0.7176, green: 0.4745, blue: 0.1216, opacity: 1.0000),
        Color(.sRGB, red: 0.7529, green: 0.3373, blue: 0.1294, opacity: 1.0000),
        Color(.sRGB, red: 0.7725, green: 0.1882, blue: 0.1882, opacity: 1.0000),
        Color(.sRGB, red: 0.4196, green: 0.2745, blue: 0.7569, opacity: 1.0000),
        Color(.sRGB, red: 0.7216, green: 0.1961, blue: 0.5020, opacity: 1.0000),
    ]

    public struct TypeToken: Sendable {
        public let size: CGFloat
        public let lineHeight: CGFloat
        public let weight: Font.Weight
        public let monospaced: Bool
        public let monospacedDigits: Bool

        public var font: Font {
            let base: Font = monospaced
                ? .system(size: size, weight: weight, design: .monospaced)
                : .system(size: size, weight: weight)
            return monospacedDigits ? base.monospacedDigit() : base
        }
    }

    public enum Typography {
        #if os(macOS)
        public static let display = TypeToken(size: 22, lineHeight: 28, weight: .semibold, monospaced: false, monospacedDigits: false)
        #else
        public static let display = TypeToken(size: 28, lineHeight: 34, weight: .bold, monospaced: false, monospacedDigits: false)
        #endif
        #if os(macOS)
        public static let title = TypeToken(size: 15, lineHeight: 20, weight: .semibold, monospaced: false, monospacedDigits: false)
        #else
        public static let title = TypeToken(size: 17, lineHeight: 22, weight: .semibold, monospaced: false, monospacedDigits: false)
        #endif
        #if os(macOS)
        public static let rowTitle = TypeToken(size: 13, lineHeight: 18, weight: .semibold, monospaced: false, monospacedDigits: false)
        #else
        public static let rowTitle = TypeToken(size: 16, lineHeight: 21, weight: .semibold, monospaced: false, monospacedDigits: false)
        #endif
        #if os(macOS)
        public static let body = TypeToken(size: 14, lineHeight: 20, weight: .regular, monospaced: false, monospacedDigits: false)
        #else
        public static let body = TypeToken(size: 16, lineHeight: 22, weight: .regular, monospaced: false, monospacedDigits: false)
        #endif
        #if os(macOS)
        public static let bodySmall = TypeToken(size: 13, lineHeight: 18, weight: .regular, monospaced: false, monospacedDigits: false)
        #else
        public static let bodySmall = TypeToken(size: 15, lineHeight: 20, weight: .regular, monospaced: false, monospacedDigits: false)
        #endif
        #if os(macOS)
        public static let secondary = TypeToken(size: 12, lineHeight: 16, weight: .regular, monospaced: false, monospacedDigits: false)
        #else
        public static let secondary = TypeToken(size: 14, lineHeight: 19, weight: .regular, monospaced: false, monospacedDigits: false)
        #endif
        #if os(macOS)
        public static let caption = TypeToken(size: 11, lineHeight: 14, weight: .medium, monospaced: false, monospacedDigits: true)
        #else
        public static let caption = TypeToken(size: 12, lineHeight: 16, weight: .medium, monospaced: false, monospacedDigits: true)
        #endif
        #if os(macOS)
        public static let badge = TypeToken(size: 10.5, lineHeight: 14, weight: .semibold, monospaced: false, monospacedDigits: true)
        #else
        public static let badge = TypeToken(size: 12, lineHeight: 15, weight: .semibold, monospaced: false, monospacedDigits: true)
        #endif
        #if os(macOS)
        public static let mono = TypeToken(size: 12.5, lineHeight: 18, weight: .regular, monospaced: true, monospacedDigits: true)
        #else
        public static let mono = TypeToken(size: 13.5, lineHeight: 19, weight: .regular, monospaced: true, monospacedDigits: true)
        #endif
        #if os(macOS)
        public static let docBody = TypeToken(size: 15, lineHeight: 24, weight: .regular, monospaced: false, monospacedDigits: false)
        #else
        public static let docBody = TypeToken(size: 17, lineHeight: 26, weight: .regular, monospaced: false, monospacedDigits: false)
        #endif
        #if os(macOS)
        public static let docH1 = TypeToken(size: 24, lineHeight: 32, weight: .semibold, monospaced: false, monospacedDigits: false)
        #else
        public static let docH1 = TypeToken(size: 28, lineHeight: 34, weight: .bold, monospaced: false, monospacedDigits: false)
        #endif
        #if os(macOS)
        public static let docH2 = TypeToken(size: 19, lineHeight: 26, weight: .semibold, monospaced: false, monospacedDigits: false)
        #else
        public static let docH2 = TypeToken(size: 22, lineHeight: 28, weight: .semibold, monospaced: false, monospacedDigits: false)
        #endif
        #if os(macOS)
        public static let docH3 = TypeToken(size: 16, lineHeight: 24, weight: .semibold, monospaced: false, monospacedDigits: false)
        #else
        public static let docH3 = TypeToken(size: 19, lineHeight: 26, weight: .semibold, monospaced: false, monospacedDigits: false)
        #endif
        #if os(macOS)
        public static let docH4 = TypeToken(size: 15, lineHeight: 24, weight: .semibold, monospaced: false, monospacedDigits: false)
        #else
        public static let docH4 = TypeToken(size: 17, lineHeight: 26, weight: .semibold, monospaced: false, monospacedDigits: false)
        #endif
        #if os(macOS)
        public static let docCode = TypeToken(size: 13, lineHeight: 20, weight: .regular, monospaced: true, monospacedDigits: true)
        #else
        public static let docCode = TypeToken(size: 14.5, lineHeight: 22, weight: .regular, monospaced: true, monospacedDigits: true)
        #endif
    }

    public enum Space {
        public static let s2: CGFloat = 2
        public static let s4: CGFloat = 4
        public static let s8: CGFloat = 8
        public static let s12: CGFloat = 12
        public static let s16: CGFloat = 16
        public static let s20: CGFloat = 20
        public static let s24: CGFloat = 24
        public static let s32: CGFloat = 32
    }

    public enum Radius {
        public static let r4: CGFloat = 4
        public static let r6: CGFloat = 6
        public static let r10: CGFloat = 10
        public static let r14: CGFloat = 14
        public static let r20: CGFloat = 20
        public static let capsule: CGFloat = 9999
    }

    public enum Avatar {
        public static let inline: CGFloat = 20
        public static let compact: CGFloat = 28
        public static let message: CGFloat = 36
        public static let list: CGFloat = 44
        public static let info: CGFloat = 72
        public static let hero: CGFloat = 96
    }

    public enum Layout {
        public static let railWidth: CGFloat = 64
        public static let sidebarMinWidth: CGFloat = 280
        public static let sidebarDefaultWidth: CGFloat = 300
        public static let sidebarMaxWidth: CGFloat = 360
        public static let inspectorMinWidth: CGFloat = 300
        public static let inspectorDefaultWidth: CGFloat = 340
        public static let inspectorMaxWidth: CGFloat = 420
        public static let headerHeight: CGFloat = 52
        public static let timelineHorizontalPadding: CGFloat = 20
        public static let timelineParagraphGap: CGFloat = 4
        public static let timelineBurstGapDesktop: CGFloat = 8
        public static let timelineBurstGapMobile: CGFloat = 10
        public static let timelineTurnGapDesktop: CGFloat = 16
        public static let timelineTurnGapMobile: CGFloat = 20
        public static let timelineOwnPanelPaddingDesktop: CGFloat = 8
        public static let timelineOwnPanelPaddingMobile: CGFloat = 10
        public static let timelineOwnPanelBleed: CGFloat = 8
        public static let textMeasure: CGFloat = 680
        public static let mediaMaxWidth: CGFloat = 420
        public static let mediaMaxHeight: CGFloat = 320
        public static let rowGutter: CGFloat = 16
        public static let reactionPillHeight: CGFloat = 26
        public static let reactionPopoverWidth: CGFloat = 300
        public static let reactionPopoverTabHeight: CGFloat = 44
        public static let reactionPopoverRowHeight: CGFloat = 40
        public static let reactionPopoverMinRows: CGFloat = 3
        public static let reactionPopoverMaxRows: CGFloat = 8
        public static let hoverToolbarWidth: CGFloat = 200
        public static let hoverToolbarHeight: CGFloat = 32
        public static let docBannerHeight: CGFloat = 36
        public static let boardPaletteButton: CGFloat = 36
        public static let boardInspectorWidth: CGFloat = 232
        public static let boardMinimapWidth: CGFloat = 176
        public static let boardMinimapHeight: CGFloat = 110
        public static let boardHandleSize: CGFloat = 8
    }

    public struct ShadowToken: Sendable {
        public let color: Color
        public let radius: CGFloat
        public let x: CGFloat
        public let y: CGFloat
    }

    public enum Elevation {
        public static let e1 = ShadowToken(color: Color(.sRGB, red: 0.0000, green: 0.0000, blue: 0.0000, opacity: 0.1000), radius: 6, x: 0, y: 2)
        public static let e2 = ShadowToken(color: Color(.sRGB, red: 0.0000, green: 0.0000, blue: 0.0000, opacity: 0.1800), radius: 24, x: 0, y: 10)
        public static let e3 = ShadowToken(color: Color(.sRGB, red: 0.0000, green: 0.0000, blue: 0.0000, opacity: 0.3500), radius: 30, x: 0, y: 12)
    }

    public enum Motion {
        public static let fastSeconds: Double = 0.120
        public static let standardSeconds: Double = 0.200
        public static let springResponse: Double = 0.3
        public static let springDamping: Double = 0.8
        public static let hoverToolbarShowMs: Int = 80
        public static let hoverToolbarExitGraceMs: Int = 120
        public static let reactionTooltipDelayMs: Int = 400
        public static let lightboxHudAutoHideMs: Int = 2500
        public static let cursorLerpMs: Int = 80
        public static let cameraFlyMs: Int = 320
        public static let reactionLifetimeMs: Int = 1800
        public static let caretLabelHoldMs: Int = 2000
        public static let fast: Animation = .easeOut(duration: fastSeconds)
        public static let standard: Animation = .easeInOut(duration: standardSeconds)
        public static let spring: Animation = .spring(response: springResponse, dampingFraction: springDamping)
    }
}
