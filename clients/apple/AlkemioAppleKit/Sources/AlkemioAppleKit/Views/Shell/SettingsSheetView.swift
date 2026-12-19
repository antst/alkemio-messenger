import AlkemioFFI
import SwiftUI

/// Account, preferences, and clean sign-out settings modal aligned with `design/strings.json`.
public struct SettingsSheetView: View {
    @Bindable var store: MessengerStore
    @Environment(\.dismiss) private var dismiss
    @State private var showAdvanced: Bool = false
    @State private var showSignOutConfirmation: Bool = false

    public init(store: MessengerStore) {
        self.store = store
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Settings")
                    .font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Form {
                Section("General") {
                    #if os(macOS)
                    Picker(
                        "Send messages with",
                        selection: Binding(
                            get: { store.sendKeyBehavior },
                            set: { store.setSendKeyBehavior($0) }
                        )
                    ) {
                        ForEach(SendKeyBehavior.allCases) { behavior in
                            Text(behavior.title).tag(behavior)
                        }
                    }
                    Text(sendShortcutHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    #endif
                    Toggle(
                        "Show link previews",
                        isOn: Binding(
                            get: { store.linkPreviewsEnabled },
                            set: { store.setLinkPreviewsEnabled($0) }
                        )
                    )
                    Toggle(
                        "Show archived chats",
                        isOn: Binding(
                            get: { store.showArchivedRooms },
                            set: { store.setShowArchivedRooms($0) }
                        )
                    )
                }

                Section("Account") {
                    Button("Edit Profile…") {
                        dismiss()
                        Task { await store.openMyProfile() }
                    }
                    Button("Sign out", role: .destructive) {
                        showSignOutConfirmation = true
                    }
                }

                Section {
                    DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                        LabeledContent("Alkemio server", value: serverHostLabel)
                        LabeledContent("Status", value: connectionStatusLabel)
                    }
                }
            }
            .formStyle(.grouped)
        }
        .padding(20)
        .frame(minWidth: 460, minHeight: 420, idealHeight: 520)
        .confirmationDialog(
            "Sign out of Alkemio?",
            isPresented: $showSignOutConfirmation,
            titleVisibility: .visible
        ) {
            Button("Sign out", role: .destructive) {
                Task {
                    await store.signOut()
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You'll need to sign in again to see your chats on this device.")
        }
    }

    private var serverHostLabel: String {
        URL(string: store.connectionConfig.homeserverURL)?.host ?? store.connectionConfig.serverName
    }

    #if os(macOS)
    private var sendShortcutHint: String {
        switch store.sendKeyBehavior {
        case .enter:
            return "Press Enter to send. Shift+Enter always inserts a new line."
        case .commandOrControlEnter:
            return "Press ⌘+Enter to send. Enter and Shift+Enter insert a new line."
        }
    }
    #endif

    private var connectionStatusLabel: String {
        switch store.syncStatus {
        case .syncing: return "Connected"
        case .connecting, .idle: return "Connecting…"
        case .backoff: return "Reconnecting…"
        case .disconnected: return "Offline"
        }
    }
}
