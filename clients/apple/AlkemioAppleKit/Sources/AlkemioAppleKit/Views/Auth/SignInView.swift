import SwiftUI

/// Calm, zero-config Alkemio sign-in screen aligned with `design/strings.json`.
public struct SignInView: View {
    private static let defaultServerURL = "https://alkem.io"

    @Bindable var store: MessengerStore
    @State private var activeServerURL: String
    @State private var showServerPopover: Bool = false
    @State private var useCustomServer: Bool = false
    @State private var customServerInput: String = ""
    @State private var customServerError: String?
    @State private var signInTask: Task<Void, Never>?

    public init(store: MessengerStore) {
        self.store = store
        let initial = store.connectionConfig.homeserverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = initial.isEmpty ? Self.defaultServerURL : initial
        self._activeServerURL = State(initialValue: resolved)
        let isCustom = Self.normalizedHost(for: resolved) != "alkem.io"
        self._useCustomServer = State(initialValue: isCustom)
        self._customServerInput = State(initialValue: isCustom ? resolved : "")
    }

    public var body: some View {
        VStack(spacing: 24) {
            Spacer()

            VStack(spacing: 14) {
                AlkemioAppMarkView(size: 72, cornerRadius: 18)
                    .shadow(color: AlkemioBrand.slate.opacity(0.18), radius: 10, y: 4)

                Text("Welcome to Alkemio")
                    .font(.title2.weight(.semibold))

                Text("Sign in to chat with the people and communities you work with.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
            }

            VStack(spacing: 14) {
                if let customHost = nonDefaultServerHost {
                    HStack(spacing: 6) {
                        Image(systemName: "server.rack")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("Server: \(customHost)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Button {
                            activeServerURL = Self.defaultServerURL
                            useCustomServer = false
                            customServerInput = ""
                            customServerError = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Use default Alkemio server")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                }

                if let error = store.errorBanner {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.primary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }

                if store.sessionState == .signingIn {
                    VStack(spacing: 12) {
                        HStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Finish signing in in your browser…")
                                .font(.subheadline.weight(.medium))
                        }
                        .padding(.vertical, 6)

                        Button("Cancel") {
                            signInTask?.cancel()
                            signInTask = nil
                            store.cancelSignIn()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                    }
                } else {
                    Button {
                        let config = Self.resolveConnectionConfig(
                            selectedServerURL: activeServerURL,
                            existingConfig: store.connectionConfig
                        )
                        signInTask = Task {
                            await store.signIn(with: config)
                        }
                    } label: {
                        Text("Sign in to Alkemio")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(store.sessionState == .restoring)

                    Text("We'll open your browser to sign in securely.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 340)
            .padding(22)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Button("Change server…") {
                customServerError = nil
                showServerPopover = true
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)
            .disabled(store.sessionState == .signingIn)
            .popover(isPresented: $showServerPopover, arrowEdge: .bottom) {
                serverPickerPopover
            }

            Spacer()
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var serverPickerPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Alkemio server")
                .font(.subheadline.weight(.semibold))

            Button {
                activeServerURL = Self.defaultServerURL
                useCustomServer = false
                customServerError = nil
                showServerPopover = false
            } label: {
                HStack {
                    Image(systemName: !useCustomServer ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(!useCustomServer ? Color.accentColor : Color.secondary)
                    Text("Alkemio (default)")
                        .font(.subheadline)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Button {
                    useCustomServer = true
                } label: {
                    HStack {
                        Image(systemName: useCustomServer ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(useCustomServer ? Color.accentColor : Color.secondary)
                        Text("Custom…")
                            .font(.subheadline)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if useCustomServer {
                    TextField("https://alkem.io", text: $customServerInput)
                        .textFieldStyle(.roundedBorder)
                        .disableAutocorrection(true)

                    if let customServerError {
                        Text(customServerError)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }

                    HStack {
                        Spacer()
                        Button("Use Server") {
                            applyCustomServer()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 280)
    }

    private func applyCustomServer() {
        let trimmed = customServerInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty
        else {
            customServerError = "Enter a valid https:// server address."
            return
        }
        activeServerURL = trimmed
        customServerError = nil
        showServerPopover = false
    }

    private var nonDefaultServerHost: String? {
        let host = Self.normalizedHost(for: activeServerURL)
        return host.isEmpty || host == "alkem.io" ? nil : host
    }

    /// Returns `existingConfig` unchanged (preserving custom `serverName` and `graphqlURL`)
    /// when `selectedServerURL` normalizes to the same server; derives a fresh config only
    /// when the user explicitly switched to a different server.
    public static func resolveConnectionConfig(
        selectedServerURL: String,
        existingConfig: AppConnectionConfig
    ) -> AppConnectionConfig {
        let normalizedSelected = normalizeServerURL(selectedServerURL)
        let normalizedExisting = normalizeServerURL(existingConfig.homeserverURL)
        if normalizedSelected == normalizedExisting {
            return existingConfig
        }
        return AppConnectionConfig(
            homeserverURL: normalizedSelected,
            graphqlURL: nil,
            serverName: nil,
            oauthClientID: existingConfig.oauthClientID,
            oauthRedirectURI: existingConfig.oauthRedirectURI
        )
    }

    private static func normalizeServerURL(_ rawURL: String) -> String {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
    }

    private static func normalizedHost(for rawURL: String) -> String {
        URL(string: rawURL)?.host?.lowercased() ?? ""
    }
}
