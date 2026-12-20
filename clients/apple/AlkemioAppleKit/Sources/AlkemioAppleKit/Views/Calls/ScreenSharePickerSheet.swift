import AlkemioFFI
import LiveKit
import SwiftUI
#if os(macOS)
import AppKit
import CoreGraphics
import ScreenCaptureKit
#endif

/// Clarity 2-Step Screen Share source picker (Screens & App Windows with live `16:10`
/// thumbnails refreshed every 2s, double-click instant share, `FfiScreenShareCapabilities`,
/// and Screen Recording permission guidance).
public struct ScreenSharePickerSheet: View {
    public let isSwitching: Bool
    public let initialOptions: ScreenShareOptions
    public let onSelect: (ScreenShareSourceDescriptor?, ScreenShareOptions) -> Void
    public let onCancel: () -> Void

    /// Platform screen-share capabilities contract (`WP-UI6`).
    public static var platformCapabilities: FfiScreenShareCapabilities {
        #if os(macOS)
        return FfiScreenShareCapabilities(
            canEnumerateDisplays: true,
            canEnumerateWindows: true,
            canCaptureSystemAudio: true,
            canToggleCursor: true,
            usesSystemPickerPortal: false
        )
        #else
        return FfiScreenShareCapabilities(
            canEnumerateDisplays: false,
            canEnumerateWindows: false,
            canCaptureSystemAudio: false,
            canToggleCursor: false,
            usesSystemPickerPortal: true
        )
        #endif
    }

    private enum SourceTab: String, CaseIterable, Identifiable {
        case displays
        case windows
        var id: String { rawValue }
        var label: String {
            switch self {
            case .displays: return ClarityStrings.callsScreenTabsScreens
            case .windows: return ClarityStrings.callsScreenTabsWindows
            }
        }
    }

    @State private var selectedTab: SourceTab = .displays
    @State private var displays: [ScreenShareSourceDescriptor] = []
    @State private var windows: [ScreenShareSourceDescriptor] = []
    @State private var selectedSourceId: String?
    @State private var options: ScreenShareOptions
    @State private var isLoading: Bool = true
    @State private var hasScreenPermission: Bool = true
    @State private var loadError: String?

    public init(
        isSwitching: Bool = false,
        initialOptions: ScreenShareOptions = ScreenShareOptions(),
        onSelect: @escaping (ScreenShareSourceDescriptor?, ScreenShareOptions) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.isSwitching = isSwitching
        self.initialOptions = initialOptions
        self._options = State(initialValue: initialOptions)
        self.onSelect = onSelect
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            #if os(macOS)
            if !hasScreenPermission {
                permissionBanner
                Divider()
            }

            contentArea
            Divider()
            optionsBar
            #else
            VStack(spacing: 16) {
                Spacer()
                Image(systemName: "rectangle.inset.filled.and.person.filled")
                    .font(.system(size: 42))
                    .foregroundStyle(Color.accentColor)
                Text("Share Your Screen")
                    .font(.headline)
                Text("iOS will prompt you to start sharing your screen with participants in this call.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Button("Cancel") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(isSwitching ? "Switch Share" : "Start Sharing") {
                    onSelect(nil, options)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(14)
            #endif
        }
        #if os(macOS)
        .frame(width: 680, height: 540)
        .background(ClarityTokens.Colors.surfaceCanvas)
        .task {
            await refreshSources(silent: false)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { break }
                await refreshSources(silent: true)
            }
        }
        #endif
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isSwitching ? "Switch Shared Content" : "Share Content")
                    .font(.headline)
                Text("Choose an entire screen or an individual application window")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            #if os(macOS)
            Picker("", selection: $selectedTab) {
                ForEach(SourceTab.allCases) { tab in
                    Text(tab.label).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 190)

            Button {
                Task { await refreshSources(silent: false) }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("Refresh screens and windows")
            .accessibilityLabel("Refresh screens and windows")
            #endif
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    #if os(macOS)
    private var permissionBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield.fill")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(ClarityStrings.callsScreenPermission)
                    .font(ClarityTokens.Typography.rowTitle.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Text("Grant macOS Screen Recording access to preview and share your screens or app windows.")
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
            }
            Spacer()
            Button(ClarityStrings.actionTryAgain) {
                _ = CGRequestScreenCaptureAccess()
                Task { await refreshSources(silent: false) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button(ClarityStrings.settingsNotificationsOpenSystemSettings) {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.12))
    }

    /// Resolves `selectedSourceId` strictly within the currently visible tab's sources so
    /// switching to an empty tab or a tab with no selection never shares a hidden-tab item.
    public static func resolveSelectedSource(
        id: String?,
        in visibleSources: [ScreenShareSourceDescriptor]
    ) -> ScreenShareSourceDescriptor? {
        guard let id else { return nil }
        return visibleSources.first(where: { $0.id == id })
    }

    private var activeSources: [ScreenShareSourceDescriptor] {
        selectedTab == .displays ? displays : windows
    }

    private var selectedSource: ScreenShareSourceDescriptor? {
        Self.resolveSelectedSource(id: selectedSourceId, in: activeSources)
    }

    private var contentArea: some View {
        Group {
            if isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Loading available screens and windows…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loadError {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title2)
                        .foregroundStyle(.orange)
                    Text(loadError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Button("Retry") {
                        Task { await refreshSources() }
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if activeSources.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: selectedTab == .displays ? "display" : "macwindow")
                        .font(.title)
                        .foregroundStyle(.tertiary)
                    Text(selectedTab == .displays ? "No displays detected" : "No shareable app windows found")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 185, maximum: 220), spacing: 14)],
                        spacing: 14
                    ) {
                        ForEach(activeSources) { source in
                            sourceCard(source)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sourceCard(_ source: ScreenShareSourceDescriptor) -> some View {
        let isSelected = selectedSourceId == source.id
        return VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                    .fill(ClarityTokens.Colors.surfaceRaised)
                if let thumb = source.thumbnail {
                    Image(nsImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .clipShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous))
                        .padding(3)
                } else {
                    Image(systemName: source.kind == .display ? "display" : "macwindow")
                        .font(.system(size: 30))
                        .foregroundStyle(ClarityTokens.Colors.textTertiary)
                }
            }
            .aspectRatio(16.0 / 10.0, contentMode: .fit)
            .clipped()
            .overlay(
                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                    .strokeBorder(
                        isSelected ? ClarityTokens.Colors.accent : ClarityTokens.Colors.separator,
                        lineWidth: isSelected ? 2.5 : 1
                    )
            )

            HStack(spacing: 6) {
                if let icon = source.appIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 16, height: 16)
                } else {
                    Image(systemName: source.kind == .display ? "display" : "macwindow")
                        .font(.caption)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(source.title)
                        .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)
                    if let subtitle = source.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(ClarityTokens.Typography.badge.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(8)
        .background(
            isSelected ? ClarityTokens.Colors.surfaceSelected : Color.clear,
            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
        .onTapGesture(count: 2) {
            selectedSourceId = source.id
            if hasScreenPermission {
                onSelect(source, options)
            }
        }
        .onTapGesture {
            selectedSourceId = source.id
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(source.title)
    }

    private var optionsBar: some View {
        let caps = Self.platformCapabilities
        return VStack(spacing: 10) {
            HStack(spacing: 18) {
                if caps.canCaptureSystemAudio {
                    Toggle(ClarityStrings.callsScreenShareSound, isOn: $options.includeSystemAudio)
                        .toggleStyle(.checkbox)
                        .font(ClarityTokens.Typography.caption.font)
                }

                if caps.canToggleCursor {
                    Toggle(ClarityStrings.callsScreenShowPointer, isOn: $options.showCursor)
                        .toggleStyle(.checkbox)
                        .font(ClarityTokens.Typography.caption.font)
                }

                Spacer()

                HStack(spacing: 6) {
                    Text("\(ClarityStrings.callsScreenOptimizeFor):")
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    Picker("", selection: $options.optimization) {
                        Text(ClarityStrings.callsScreenOptimizeText).tag(ScreenShareOptimization.sharpText)
                        Text(ClarityStrings.callsScreenOptimizeMotion).tag(ScreenShareOptimization.smoothVideo)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 150)
                }
            }

            HStack {
                if let chosen = selectedSource {
                    Text(
                        ClarityStrings.callsSharingStatus.replacingOccurrences(
                            of: "{title}",
                            with: chosen.title
                        )
                    )
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .lineLimit(1)
                }

                Spacer()

                Button(ClarityStrings.signinCancel) {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                Button(isSwitching ? "Switch Share" : ClarityStrings.callsShareScreen) {
                    guard let chosen = selectedSource else { return }
                    onSelect(chosen, options)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(selectedSource == nil || !hasScreenPermission)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(ClarityTokens.Colors.surfaceSidebar)
    }

    @MainActor
    private func refreshSources(silent: Bool = false) async {
        if !silent {
            isLoading = true
        }
        loadError = nil
        hasScreenPermission = CGPreflightScreenCaptureAccess()
        guard hasScreenPermission else {
            displays = []
            windows = []
            isLoading = false
            return
        }

        do {
            let rawDisplays = try await MacOSScreenCapturer.displaySources()
            let rawWindows = try await MacOSScreenCapturer.windowSources()

            var builtDisplays: [ScreenShareSourceDescriptor] = []
            for (idx, disp) in rawDisplays.enumerated() {
                let isMain = disp.displayID == CGMainDisplayID()
                let title = isMain ? "Primary Display" : "External Display \(idx + 1)"
                let subtitle = "\(disp.width) × \(disp.height)"
                let thumb = await captureDisplayThumbnail(disp)
                builtDisplays.append(
                    ScreenShareSourceDescriptor(
                        id: "display-\(disp.displayID)",
                        kind: .display,
                        title: title,
                        subtitle: subtitle,
                        width: disp.width,
                        height: disp.height,
                        captureSource: disp,
                        thumbnail: thumb
                    )
                )
            }

            var builtWindows: [ScreenShareSourceDescriptor] = []
            for win in rawWindows {
                let appName = win.owningApplication?.applicationName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let winTitle = win.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let displayTitle = winTitle.isEmpty ? (appName.isEmpty ? "Window" : appName) : winTitle
                let subtitle = appName.isEmpty ? "\(Int(win.frame.width)) × \(Int(win.frame.height))" : appName
                let appIcon: NSImage? = win.owningApplication.flatMap {
                    NSRunningApplication(processIdentifier: $0.processID)?.icon
                }
                let thumb = await captureWindowThumbnail(win)
                builtWindows.append(
                    ScreenShareSourceDescriptor(
                        id: "window-\(win.windowID)",
                        kind: .window,
                        title: displayTitle,
                        subtitle: subtitle,
                        appName: appName,
                        width: Int(win.frame.width),
                        height: Int(win.frame.height),
                        captureSource: win,
                        thumbnail: thumb,
                        appIcon: appIcon
                    )
                )
            }

            displays = builtDisplays
            windows = builtWindows
            if selectedSourceId == nil || !(displays + windows).contains(where: { $0.id == selectedSourceId }) {
                selectedSourceId = displays.first?.id ?? windows.first?.id
            }
            isLoading = false
        } catch {
            loadError = "Couldn't load your screens or windows. \(UserFacingError.message(for: error))"
            isLoading = false
        }
    }

    private func captureDisplayThumbnail(_ display: MacOSDisplay) async -> NSImage? {
        guard let scDisplay = display.nativeType as? SCDisplay else { return nil }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.width = 360
        config.height = 220
        config.showsCursor = false
        guard let cgImage = try? await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: config
        ) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    private func captureWindowThumbnail(_ window: MacOSWindow) async -> NSImage? {
        guard let scWindow = window.nativeType as? SCWindow else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let config = SCStreamConfiguration()
        config.width = 360
        config.height = 220
        config.showsCursor = false
        guard let cgImage = try? await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: config
        ) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
    #endif
}
