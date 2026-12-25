import AlkemioFFI
import SwiftUI
#if os(macOS)
import ServiceManagement
#endif

/// Clarity Settings sidebar sections (`WP-UI4` Slice 4).
public enum ClaritySettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general
    case notifications
    case folders
    case privacy
    case advanced

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return ClarityStrings.settingsTabGeneral
        case .notifications: return ClarityStrings.settingsTabNotifications
        case .folders: return ClarityStrings.settingsTabFolders
        case .privacy: return ClarityStrings.settingsTabPrivacy
        case .advanced: return ClarityStrings.settingsTabAdvanced
        }
    }

    public var icon: ClarityIcon {
        switch self {
        case .general: return .navSettings
        case .notifications: return .navActivity
        case .folders: return .actionFolder
        case .privacy: return .statusLock
        case .advanced: return .actionFilter
        }
    }
}

/// Dedicated 2-column Alkemio Clarity Settings window (`⌘,`) and modal sheet (`WP-UI4`).
///
/// Uses generated `ClarityStrings` and `ClarityTokens`, persists app-local preferences via
/// `store.updateAppPreferences(_:)` (distinct from Alkemio web-client notification settings),
/// and tucks developer/server diagnostics cleanly inside the `Advanced` tab.
public struct SettingsSheetView: View {
    @Bindable var store: MessengerStore
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var selectedTab: ClaritySettingsTab
    @State private var showSignOutConfirmation: Bool = false
    @State private var osNotificationsDisabled: Bool = false
    private let isEmbeddedWindow: Bool

    private var isCompactLayout: Bool {
        #if os(iOS)
        return horizontalSizeClass == .compact
        #else
        return false
        #endif
    }

    public init(
        store: MessengerStore,
        initialTab: ClaritySettingsTab = .general,
        isEmbeddedWindow: Bool = false,
        initialOsNotificationsDisabled: Bool = false
    ) {
        self.store = store
        self._selectedTab = State(initialValue: initialTab)
        self.isEmbeddedWindow = isEmbeddedWindow
        self._osNotificationsDisabled = State(initialValue: initialOsNotificationsDisabled)
    }

    public var body: some View {
        Group {
            if isCompactLayout {
                compactSettingsBody
            } else {
                HStack(spacing: 0) {
                    settingsSidebar
                    Rectangle()
                        .fill(ClarityTokens.Colors.separator)
                        .frame(width: 1)
                    settingsContent
                }
                .frame(minWidth: 680, idealWidth: 780, minHeight: 540, idealHeight: 640)
            }
        }
        .background(ClarityTokens.Colors.surfaceCanvas)
        .task {
            store.refreshAppPreferences()
            if selectedTab == .privacy && store.accountPrivacySettings == nil {
                await store.loadAccountPrivacySettings()
            }
            #if os(macOS)
            if !osNotificationsDisabled {
                let authorized = await MacNotificationCoordinator.shared.isSystemNotificationAuthorized()
                osNotificationsDisabled = !authorized
            }
            #endif
        }
        .onChange(of: selectedTab) { _, nextTab in
            if nextTab == .privacy && store.accountPrivacySettings == nil && !store.isLoadingAccountPrivacySettings {
                Task { await store.loadAccountPrivacySettings() }
            }
        }
        .confirmationDialog(
            ClarityStrings.settingsSignOutTitle,
            isPresented: $showSignOutConfirmation,
            titleVisibility: .visible
        ) {
            Button(ClarityStrings.signinSignOut, role: .destructive) {
                Task {
                    await store.signOut()
                    if !isEmbeddedWindow { dismiss() }
                }
            }
            Button(ClarityStrings.signinCancel, role: .cancel) {}
        } message: {
            Text(ClarityStrings.settingsSignOutMessage)
        }
    }

    // MARK: - Left Sidebar

    private var settingsSidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(ClarityStrings.settingsTitle)
                .font(ClarityTokens.Typography.title.font)
                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                .padding(.horizontal, 12)
                .padding(.top, 16)
                .padding(.bottom, 10)

            ForEach(ClaritySettingsTab.allCases) { tab in
                let isSelected = (selectedTab == tab)
                Button {
                    selectedTab = tab
                } label: {
                    HStack(spacing: 10) {
                        ClarityIconView(tab.icon, size: 15, lineWidth: isSelected ? 2.0 : 1.75)
                            .foregroundStyle(
                                isSelected ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary
                            )
                            .frame(width: 18)
                        Text(tab.title)
                            .font(ClarityTokens.Typography.bodySmall.font.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        isSelected ? ClarityTokens.Colors.surfaceSelected : Color.clear,
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Spacer()

            if !isEmbeddedWindow {
                Button {
                    dismiss()
                } label: {
                    Text("Done")
                        .font(ClarityTokens.Typography.bodySmall.font.weight(.medium))
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            ClarityTokens.Colors.surfaceRaised,
                            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
        }
        .padding(.horizontal, 8)
        .frame(width: 236)
        .frame(maxHeight: .infinity)
        .background(ClarityTokens.Colors.surfaceSidebar)
    }

    // MARK: - Compact iOS NavigationStack Layout

    private var compactSettingsBody: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: ClarityTokens.Space.s16) {
                    if let actorId = store.myActorId {
                        let myName = store.myProfile?.displayName ?? store.displayName(for: actorId)
                        let myMonogram = store.myProfile?.avatarMonogram ?? UserFacingError.participantInitials(for: myName)
                        let myColorIndex = store.myProfile?.avatarColorIndex ?? computeAvatarColorIndex(seed: actorId)
                        HStack(spacing: ClarityTokens.Space.s12) {
                            AvatarView(
                                monogram: myMonogram,
                                colorIndex: myColorIndex,
                                avatarMxc: store.myProfile?.avatarMxcUri,
                                size: 48,
                                store: store
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(myName)
                                    .font(ClarityTokens.Typography.rowTitle.font)
                                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                    .lineLimit(1)
                                Text(store.connectionConfig.homeserverURL)
                                    .font(ClarityTokens.Typography.caption.font)
                                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(ClarityTokens.Space.s16)
                        .background(
                            ClarityTokens.Colors.surfaceRaised,
                            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous)
                                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                        )
                    }

                    settingsCard {
                        ForEach(Array(ClaritySettingsTab.allCases.enumerated()), id: \.element.id) { index, tab in
                            if index > 0 {
                                cardDivider
                            }
                            NavigationLink {
                                compactTabDetailView(for: tab)
                            } label: {
                                HStack(spacing: ClarityTokens.Space.s12) {
                                    ClarityIconView(tab.icon, size: 17, lineWidth: 1.85)
                                        .foregroundStyle(ClarityTokens.Colors.accent)
                                        .frame(width: 24)
                                    Text(tab.title)
                                        .font(ClarityTokens.Typography.body.font)
                                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                    ClarityIconView(.actionChevronRight, size: 13, lineWidth: 1.85)
                                        .foregroundStyle(ClarityTokens.Colors.textTertiary)
                                }
                                .padding(.horizontal, ClarityTokens.Space.s16)
                                .padding(.vertical, 13)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, ClarityTokens.Space.s16)
                .padding(.vertical, ClarityTokens.Space.s12)
            }
            .background(ClarityTokens.Colors.surfaceCanvas)
            .navigationTitle(ClarityStrings.settingsTitle)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func compactTabDetailView(for tab: ClaritySettingsTab) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ClarityTokens.Space.s16) {
                tabBody(for: tab)
            }
            .padding(ClarityTokens.Space.s16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(ClarityTokens.Colors.surfaceCanvas)
        .navigationTitle(tab.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            if tab == .privacy && store.accountPrivacySettings == nil && !store.isLoadingAccountPrivacySettings {
                await store.loadAccountPrivacySettings()
            }
        }
    }

    @ViewBuilder
    private func tabBody(for tab: ClaritySettingsTab) -> some View {
        switch tab {
        case .general:
            generalTab
        case .notifications:
            notificationsTab
        case .folders:
            foldersTab
        case .privacy:
            privacyTab
        case .advanced:
            advancedTab
        }
    }

    // MARK: - Right Content Pane

    private var settingsContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ClarityTokens.Space.s16) {
                Text(selectedTab.title)
                    .font(ClarityTokens.Typography.display.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)

                tabBody(for: selectedTab)
            }
            .padding(ClarityTokens.Space.s24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - General Tab

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: ClarityTokens.Space.s16) {
            settingsCard {
                settingsPickerRow(title: ClarityStrings.settingsAppearance) {
                    Picker(
                        "",
                        selection: prefBinding(\.appearance)
                    ) {
                        Text(ClarityStrings.settingsAppearanceSystem).tag(FfiAppearancePreference.system)
                        Text(ClarityStrings.settingsAppearanceLight).tag(FfiAppearancePreference.light)
                        Text(ClarityStrings.settingsAppearanceDark).tag(FfiAppearancePreference.dark)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: isCompactLayout ? 190 : 210)
                }

                #if os(macOS)
                cardDivider
                settingsPickerRow(title: ClarityStrings.settingsSendKey) {
                    Picker(
                        "",
                        selection: prefBinding(\.sendKey)
                    ) {
                        Text(ClarityStrings.settingsSendKeyEnter).tag(FfiSendKeyBehavior.enter)
                        Text(ClarityStrings.settingsSendKeyModifier).tag(FfiSendKeyBehavior.modifierEnter)
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }
                #endif
            }

            settingsCard {
                settingsToggleRow(
                    title: ClarityStrings.settingsShowLinkPreviews,
                    isOn: prefBinding(\.showLinkPreviews)
                )
                cardDivider
                settingsToggleRow(
                    title: ClarityStrings.settingsShowArchivedChats,
                    isOn: prefBinding(\.showArchivedChats)
                )
                #if os(macOS)
                cardDivider
                settingsToggleRow(
                    title: "Keep running in menu bar",
                    isOn: prefBinding(\.closeToTray)
                )
                cardDivider
                settingsToggleRow(
                    title: ClarityStrings.settingsLaunchAtLogin,
                    isOn: Binding(
                        get: { store.appPreferences.launchAtLogin },
                        set: { enabled in
                            updatePref { $0.launchAtLogin = enabled }
                            syncLaunchAtLogin(enabled: enabled)
                        }
                    )
                )
                #endif
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(ClarityStrings.settingsExperimentalHeader.uppercased())
                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    .padding(.horizontal, 4)

                settingsCard {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(ClarityStrings.settingsExperimentalSpaces)
                                .font(ClarityTokens.Typography.bodySmall.font.weight(.medium))
                                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                            Text(ClarityStrings.settingsExperimentalBadge)
                                .font(ClarityTokens.Typography.badge.font.weight(.semibold))
                                .foregroundStyle(ClarityTokens.Colors.accentText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    ClarityTokens.Colors.accent.opacity(0.14),
                                    in: Capsule(style: .circular)
                                )
                            Spacer(minLength: 8)
                            Toggle(ClarityStrings.settingsExperimentalSpaces, isOn: prefBinding(\.experimentalSpacesEnabled))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .accessibilityLabel(ClarityStrings.settingsExperimentalSpaces)
                        }
                        Text(ClarityStrings.settingsExperimentalSpacesNote)
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    // MARK: - Notifications & Sounds Tab

    private var notificationsTab: some View {
        VStack(alignment: .leading, spacing: ClarityTokens.Space.s16) {
            // App-local scope notice (distinct from Alkemio web settings)
            HStack(alignment: .top, spacing: 10) {
                ClarityIconView(.messageInfo, size: 15, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.accent)
                    .padding(.top, 1)
                Text(ClarityStrings.settingsNotificationsLocalNote)
                    .font(ClarityTokens.Typography.secondary.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(ClarityTokens.Space.s12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ClarityTokens.Colors.surfaceSelected,
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
            )

            if osNotificationsDisabled {
                HStack(spacing: 10) {
                    ClarityIconView(.statusAlert, size: 16, lineWidth: 1.75)
                        .foregroundStyle(ClarityTokens.Colors.warning)
                    Text(ClarityStrings.settingsNotificationsOsDisabled)
                        .font(ClarityTokens.Typography.secondary.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    Spacer()
                    #if os(macOS)
                    Button(ClarityStrings.settingsNotificationsOpenSystemSettings) {
                        MacNotificationCoordinator.shared.openSystemNotificationSettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    #endif
                }
                .padding(ClarityTokens.Space.s12)
                .background(
                    ClarityTokens.Colors.warning.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                        .strokeBorder(ClarityTokens.Colors.warning.opacity(0.35), lineWidth: 1)
                )
            }

            settingsCard {
                settingsToggleRow(
                    title: {
                        #if os(iOS)
                        return "Enable notifications"
                        #else
                        return ClarityStrings.settingsNotificationsEnabled
                        #endif
                    }(),
                    isOn: prefBinding(\.notificationsEnabled)
                )
                cardDivider
                settingsPickerRow(title: ClarityStrings.settingsNotificationsScope) {
                    Picker("", selection: prefBinding(\.notificationScope)) {
                        Text(ClarityStrings.settingsNotificationsScopeAll).tag(FfiNotificationScope.allMessages)
                        Text(ClarityStrings.settingsNotificationsScopeMentions).tag(FfiNotificationScope.mentionsAndPeople)
                        Text(ClarityStrings.settingsNotificationsScopeOff).tag(FfiNotificationScope.nothing)
                    }
                    .labelsHidden()
                    .frame(width: isCompactLayout ? nil : 175)
                    .fixedSize(horizontal: isCompactLayout, vertical: false)
                    .disabled(!store.appPreferences.notificationsEnabled)
                }
                cardDivider
                settingsToggleRow(
                    title: ClarityStrings.settingsNotificationsShowPreview,
                    isOn: prefBinding(\.showMessagePreview)
                )
                .disabled(!store.appPreferences.notificationsEnabled)
                cardDivider
                settingsPickerRow(title: ClarityStrings.settingsBadgeMode) {
                    Picker("", selection: prefBinding(\.badgeMode)) {
                        Text(ClarityStrings.settingsBadgeModeMessages).tag(FfiAppBadgeMode.unreadMessages)
                        Text(ClarityStrings.settingsBadgeModeChats).tag(FfiAppBadgeMode.unreadChats)
                        Text(ClarityStrings.settingsBadgeModeOff).tag(FfiAppBadgeMode.off)
                    }
                    .labelsHidden()
                    .frame(width: isCompactLayout ? nil : 175)
                    .fixedSize(horizontal: isCompactLayout, vertical: false)
                }
            }

            settingsCard {
                settingsToggleRow(
                    title: ClarityStrings.settingsNotificationsPlaySound,
                    isOn: prefBinding(\.playSound)
                )
                cardDivider
                settingsPickerRow(title: ClarityStrings.settingsNotificationsSound) {
                    HStack(spacing: ClarityTokens.Space.s8) {
                        Picker("", selection: prefBinding(\.sound)) {
                            Text(ClarityStrings.settingsNotificationsSoundDefault).tag(FfiNotificationSound.default)
                            Text(ClarityStrings.settingsNotificationsSoundPop).tag(FfiNotificationSound.pop)
                            Text(ClarityStrings.settingsNotificationsSoundBell).tag(FfiNotificationSound.bell)
                            Text(ClarityStrings.settingsNotificationsSoundSoft).tag(FfiNotificationSound.soft)
                            Text(ClarityStrings.settingsNotificationsSoundNone).tag(FfiNotificationSound.none)
                        }
                        .labelsHidden()
                        .frame(width: isCompactLayout ? nil : 155)
                        .fixedSize(horizontal: isCompactLayout, vertical: false)
                        .disabled(!store.appPreferences.playSound)

                        #if os(macOS)
                        Button(ClarityStrings.settingsNotificationsPreviewSound) {
                            MacNotificationCoordinator.shared.playNotificationSound(store.appPreferences.sound)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(!store.appPreferences.playSound || store.appPreferences.sound == .none)
                        #endif
                    }
                }
                cardDivider
                settingsToggleRow(
                    title: ClarityStrings.settingsNotificationsSoundOpenChat,
                    isOn: prefBinding(\.playSoundInOpenChat)
                )
                .disabled(!store.appPreferences.playSound)
                cardDivider
                settingsToggleRow(
                    title: ClarityStrings.settingsNotificationsMuteInCall,
                    isOn: prefBinding(\.muteSoundsInCall)
                )
                .disabled(!store.appPreferences.playSound)
            }
        }
    }

    // MARK: - Folders Tab

    private var foldersTab: some View {
        let allFolders = store.chatFolders
        return VStack(alignment: .leading, spacing: ClarityTokens.Space.s16) {
            settingsCard {
                if allFolders.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(ClarityStrings.foldersEmptyTitle)
                            .font(ClarityTokens.Typography.rowTitle.font)
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        Text(ClarityStrings.foldersEmptyBody)
                            .font(ClarityTokens.Typography.secondary.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    Text("Drag or use arrows to reorder any folder tab — including All, Unread, People, and Groups.")
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .padding(.bottom, 4)

                    ForEach(Array(allFolders.enumerated()), id: \.element.folder.id) { index, summary in
                        if index > 0 { cardDivider }
                        HStack(spacing: 10) {
                            Image(systemName: "line.3.horizontal")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(ClarityTokens.Colors.textTertiary)
                                .frame(width: 18)

                            if let emoji = summary.folder.iconEmoji, !emoji.isEmpty {
                                Text(emoji).font(.system(size: 16))
                            } else {
                                ClarityIconView(.actionFolder, size: 15, lineWidth: 1.75)
                                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(FolderStripView.displayTitle(for: summary.folder))
                                    .font(ClarityTokens.Typography.rowTitle.font)
                                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                Text(
                                    summary.folder.kind == .custom
                                        ? "\(summary.chatCount) chats"
                                        : "Built-in · \(summary.chatCount) chats"
                                )
                                    .font(ClarityTokens.Typography.caption.font)
                                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            }
                            Spacer()

                            HStack(spacing: 4) {
                                Button {
                                    guard index > 0 else { return }
                                    let ids = allFolders.map(\.folder.id)
                                    if let reordered = FolderStripView.reorderedFolderIds(
                                        allFolderIds: ids,
                                        movingId: summary.folder.id,
                                        targetId: ids[index - 1]
                                    ) {
                                        Task { await store.reorderChatFolders(orderedFolderIds: reordered) }
                                    }
                                } label: {
                                    Image(systemName: "chevron.up")
                                        .font(.system(size: 11, weight: .semibold))
                                        .frame(width: 24, height: 24)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(index == 0)
                                .accessibilityLabel("Move \(FolderStripView.displayTitle(for: summary.folder)) up")

                                Button {
                                    guard index + 1 < allFolders.count else { return }
                                    let ids = allFolders.map(\.folder.id)
                                    if let reordered = FolderStripView.reorderedFolderIds(
                                        allFolderIds: ids,
                                        movingId: summary.folder.id,
                                        targetId: ids[index + 1]
                                    ) {
                                        Task { await store.reorderChatFolders(orderedFolderIds: reordered) }
                                    }
                                } label: {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 11, weight: .semibold))
                                        .frame(width: 24, height: 24)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(index + 1 >= allFolders.count)
                                .accessibilityLabel("Move \(FolderStripView.displayTitle(for: summary.folder)) down")

                                if summary.folder.kind == .custom {
                                    Button(ClarityStrings.foldersEditFolder) {
                                        store.folderEditorTarget = .edit(summary)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                        .draggable(FolderStripView.folderDragPrefix + summary.folder.id)
                        .dropDestination(for: String.self) { payloads, _ in
                            guard let first = payloads.first,
                                  first.hasPrefix(FolderStripView.folderDragPrefix)
                            else { return false }
                            let sourceId = String(first.dropFirst(FolderStripView.folderDragPrefix.count))
                            guard let reordered = FolderStripView.reorderedFolderIds(
                                allFolderIds: allFolders.map(\.folder.id),
                                movingId: sourceId,
                                targetId: summary.folder.id
                            ) else { return false }
                            Task { await store.reorderChatFolders(orderedFolderIds: reordered) }
                            return true
                        }
                    }
                }
            }

            Button {
                store.folderEditorTarget = .create
            } label: {
                HStack(spacing: 6) {
                    ClarityIconView(.actionFolderPlus, size: 14, lineWidth: 1.8)
                    Text(ClarityStrings.foldersNewFolder)
                        .font(ClarityTokens.Typography.bodySmall.font.weight(.medium))
                }
                .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    ClarityTokens.Colors.accent,
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                )
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Privacy & Account Tab

    private var privacyTab: some View {
        VStack(alignment: .leading, spacing: ClarityTokens.Space.s16) {
            settingsCard {
                HStack(spacing: ClarityTokens.Space.s12) {
                    AvatarView(
                        monogram: store.myProfile?.avatarMonogram ?? "ME",
                        colorIndex: store.myProfile?.avatarColorIndex ?? 0,
                        avatarMxc: store.myProfile?.avatarMxcUri,
                        size: 48,
                        store: store
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.myProfile?.displayName ?? ClarityStrings.appName)
                            .font(ClarityTokens.Typography.rowTitle.font)
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        let subtitleParts: [String] = [
                            store.myProfile?.handle.flatMap { h in
                                h.isEmpty ? nil : (h.hasPrefix("@") ? h : "@\(h)")
                            },
                            store.myProfile?.tagline.flatMap { $0.isEmpty ? nil : $0 },
                        ].compactMap { $0 }
                        if !subtitleParts.isEmpty {
                            Text(subtitleParts.joined(separator: " · "))
                                .font(ClarityTokens.Typography.caption.font)
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    Button(ClarityStrings.profileEdit) {
                        if !isEmbeddedWindow { dismiss() }
                        Task { await store.openMyProfile() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }
            }

            settingsCard {
                Text("This App")
                    .font(ClarityTokens.Typography.rowTitle.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                cardDivider
                settingsToggleRow(
                    title: ClarityStrings.settingsPrivacyReadReceipts,
                    isOn: prefBinding(\.sendReadReceipts)
                )
                cardDivider
                settingsToggleRow(
                    title: ClarityStrings.settingsPrivacyTypingIndicators,
                    isOn: prefBinding(\.sendTypingIndicators)
                )
            }

            settingsCard {
                HStack(spacing: ClarityTokens.Space.s8) {
                    Text(ClarityStrings.settingsAccountContactabilityHeader)
                        .font(ClarityTokens.Typography.rowTitle.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    Spacer()
                    if store.isSavingAccountPrivacySettings {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                Text(ClarityStrings.settingsAccountContactabilityNote)
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let error = store.accountPrivacyError {
                    HStack(spacing: ClarityTokens.Space.s8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(ClarityTokens.Colors.warning)
                        Text(error)
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                            .lineLimit(3)
                        Spacer()
                        Button(ClarityStrings.actionRetry) {
                            Task { await store.loadAccountPrivacySettings() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .padding(ClarityTokens.Space.s8)
                    .background(
                        ClarityTokens.Colors.warning.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                    )
                }

                cardDivider

                if store.accountPrivacySettings != nil {
                    settingsPickerRow(title: ClarityStrings.settingsAccountWhoCanMessage) {
                        Picker("", selection: accountPrivacyBinding(\.chatContact)) {
                            Text(ClarityStrings.settingsAccountContactAnyone)
                                .tag(FfiUserContactPolicy.anyRegistered)
                            Text(ClarityStrings.settingsAccountContactNobody)
                                .tag(FfiUserContactPolicy.nobody)
                        }
                        .labelsHidden()
                        .frame(width: 190)
                    }
                    cardDivider
                    settingsToggleRow(
                        title: ClarityStrings.settingsAccountAllowEmailContact,
                        isOn: accountPrivacyBinding(\.allowEmailContact)
                    )
                    cardDivider
                    settingsPickerRow(title: ClarityStrings.settingsAccountProfileVisibility) {
                        Picker("", selection: accountPrivacyBinding(\.profileVisibility)) {
                            Text(ClarityStrings.settingsAccountVisibilityPublic)
                                .tag(FfiProfileVisibility.public)
                            Text(ClarityStrings.settingsAccountVisibilityRegistered)
                                .tag(FfiProfileVisibility.registered)
                            Text(ClarityStrings.settingsAccountVisibilityMembers)
                                .tag(FfiProfileVisibility.members)
                        }
                        .labelsHidden()
                        .frame(width: 190)
                    }
                    cardDivider
                    settingsToggleRow(
                        title: ClarityStrings.settingsAccountShowRoles,
                        isOn: accountPrivacyBinding(\.showContributionRolesPublicly)
                    )
                } else if store.isLoadingAccountPrivacySettings {
                    HStack(spacing: ClarityTokens.Space.s8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(ClarityStrings.settingsAccountPrivacyLoading)
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    HStack {
                        Text(ClarityStrings.settingsAccountPrivacyUnavailable)
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        Spacer()
                        Button(ClarityStrings.actionTryAgain) {
                            Task { await store.loadAccountPrivacySettings() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }

            settingsCard {
                Button(role: .destructive) {
                    showSignOutConfirmation = true
                } label: {
                    HStack(spacing: 8) {
                        ClarityIconView(.statusLogOut, size: 15, lineWidth: 1.75)
                        Text(ClarityStrings.signinSignOut)
                            .font(ClarityTokens.Typography.bodySmall.font.weight(.medium))
                    }
                    .foregroundStyle(ClarityTokens.Colors.danger)
                    .padding(.vertical, 2)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func accountPrivacyBinding<Value>(
        _ keyPath: WritableKeyPath<FfiAccountPrivacySettings, Value>
    ) -> Binding<Value> {
        Binding(
            get: { (store.accountPrivacySettings ?? .defaultSettings)[keyPath: keyPath] },
            set: { newValue in
                var next = store.accountPrivacySettings ?? .defaultSettings
                next[keyPath: keyPath] = newValue
                Task { await store.updateAccountPrivacySettings(next) }
            }
        )
    }

    // MARK: - Advanced Tab

    private var advancedTab: some View {
        VStack(alignment: .leading, spacing: ClarityTokens.Space.s16) {
            settingsCard {
                HStack {
                    Text(ClarityStrings.settingsAlkemioServer)
                        .font(ClarityTokens.Typography.bodySmall.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    Spacer()
                    Text(serverHostLabel)
                        .font(ClarityTokens.Typography.mono.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                }
                cardDivider
                HStack {
                    Text("Status")
                        .font(ClarityTokens.Typography.bodySmall.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    Spacer()
                    Text(connectionStatusLabel)
                        .font(ClarityTokens.Typography.secondary.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                }
            }
        }
    }

    // MARK: - Helpers

    private func settingsCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(ClarityTokens.Space.s16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ClarityTokens.Colors.surfaceRaised,
            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
        )
    }

    private var cardDivider: some View {
        Rectangle()
            .fill(ClarityTokens.Colors.separator)
            .frame(height: 1)
    }

    private func settingsToggleRow(title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: ClarityTokens.Space.s12) {
            Text(title)
                .font(ClarityTokens.Typography.bodySmall.font)
                .foregroundStyle(ClarityTokens.Colors.textPrimary)
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }

    private func settingsPickerRow<Control: View>(
        title: String,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(spacing: ClarityTokens.Space.s12) {
            Text(title)
                .font(ClarityTokens.Typography.bodySmall.font)
                .foregroundStyle(ClarityTokens.Colors.textPrimary)
            Spacer()
            control()
        }
    }

    private func prefBinding<Value>(_ keyPath: WritableKeyPath<FfiAppPreferences, Value>) -> Binding<Value> {
        Binding(
            get: { store.appPreferences[keyPath: keyPath] },
            set: { newValue in
                updatePref { $0[keyPath: keyPath] = newValue }
            }
        )
    }

    private func updatePref(_ mutate: (inout FfiAppPreferences) -> Void) {
        var next = store.appPreferences
        mutate(&next)
        Task { await store.updateAppPreferences(next) }
    }

    #if os(macOS)
    private func syncLaunchAtLogin(enabled: Bool) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            updatePref { $0.launchAtLogin = !enabled }
            store.errorBanner = "Couldn't update Launch at Login: \(error.localizedDescription)"
        }
    }
    #endif

    private var serverHostLabel: String {
        URL(string: store.connectionConfig.homeserverURL)?.host ?? store.connectionConfig.serverName
    }

    private var connectionStatusLabel: String {
        switch store.syncStatus {
        case .syncing: return ClarityStrings.settingsConnectionConnected
        case .connecting, .idle: return ClarityStrings.settingsConnectionConnecting
        case .backoff: return ClarityStrings.settingsConnectionReconnecting
        case .disconnected: return ClarityStrings.settingsConnectionOffline
        }
    }
}
