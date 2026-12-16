import AlkemioFFI
import SwiftUI

/// Account, connection, and clean sign-out settings modal.
public struct SettingsSheetView: View {
    @Bindable var store: MessengerStore
    @Environment(\.dismiss) private var dismiss

    public init(store: MessengerStore) {
        self.store = store
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Alkemio Settings")
                    .font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Form {
                Section("Connection") {
                    LabeledContent("Homeserver", value: store.connectionConfig.homeserverURL)
                    LabeledContent("Matrix Server", value: store.connectionConfig.serverName)
                    LabeledContent("OAuth Client", value: store.connectionConfig.oauthClientID)
                    LabeledContent("Sync State", value: syncStatusLabel)
                }

                Section("Conversations") {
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
                        "Show URL link previews",
                        isOn: Binding(
                            get: { store.linkPreviewsEnabled },
                            set: { store.setLinkPreviewsEnabled($0) }
                        )
                    )
                    Toggle("Show archived chats", isOn: $store.showArchivedRooms)
                        .onChange(of: store.showArchivedRooms) { _, _ in
                            store.refreshCachedRooms()
                        }
                }

                Section("Account") {
                    Button("View & Edit Profile…") {
                        dismiss()
                        Task { await store.openMyProfile() }
                    }
                    Button("Sign Out", role: .destructive) {
                        Task {
                            await store.signOut()
                            dismiss()
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
        .padding(20)
        .frame(width: 460, height: 460)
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

    private var syncStatusLabel: String {
        switch store.syncStatus {
        case .idle: return "Idle"
        case .connecting: return "Connecting"
        case .syncing: return "Connected (Sliding Sync)"
        case .backoff(let ms): return "Reconnecting (\(ms)ms)"
        case .disconnected: return "Disconnected"
        }
    }
}
