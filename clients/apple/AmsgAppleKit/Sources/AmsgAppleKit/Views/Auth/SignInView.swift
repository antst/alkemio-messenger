import SwiftUI

/// Calm Alkemio Messenger OAuth 2.0 PKCE sign-in screen.
public struct SignInView: View {
    @Bindable var store: MessengerStore
    @State private var homeserverInput: String
    @State private var showAdvanced: Bool = false
    @State private var serverNameOverride: String = ""

    public init(store: MessengerStore) {
        self.store = store
        self._homeserverInput = State(initialValue: store.connectionConfig.homeserverURL)
    }

    public var body: some View {
        VStack(spacing: 24) {
            Spacer()

            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.18, green: 0.52, blue: 0.96),
                                    Color(red: 0.11, green: 0.35, blue: 0.82),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 72, height: 72)
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .font(.system(size: 32, weight: .semibold))
                        .foregroundStyle(.white)
                }

                Text("Alkemio Messenger")
                    .font(.title.weight(.semibold))

                Text("Fast, calm messaging for your Alkemio conversations and spaces.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
            }

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Alkemio Server")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    TextField("https://alkem.io", text: $homeserverInput)
                        .textFieldStyle(.roundedBorder)
                        .disableAutocorrection(true)
                }

                DisclosureGroup("Advanced OAuth Settings", isExpanded: $showAdvanced) {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField(
                            "Matrix Server Name (auto-derived if empty)",
                            text: $serverNameOverride
                        )
                        .textFieldStyle(.roundedBorder)
                        .disableAutocorrection(true)
                        Text("Client ID: \(store.connectionConfig.oauthClientID)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("Redirect URI: \(store.connectionConfig.oauthRedirectURI)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 6)
                }
                .font(.caption)
                .foregroundStyle(.secondary)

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

                Button {
                    let trimmedServer = serverNameOverride.trimmingCharacters(in: .whitespacesAndNewlines)
                    let config = AppConnectionConfig(
                        homeserverURL: homeserverInput,
                        serverName: trimmedServer.isEmpty ? nil : trimmedServer,
                        oauthClientID: store.connectionConfig.oauthClientID,
                        oauthRedirectURI: store.connectionConfig.oauthRedirectURI
                    )
                    Task {
                        await store.signIn(with: config)
                    }
                } label: {
                    HStack(spacing: 8) {
                        if store.sessionState == .signingIn || store.sessionState == .restoring {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(store.sessionState == .signingIn ? "Opening Browser…" : "Sign in with Alkemio")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(
                    homeserverInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || store.sessionState == .signingIn
                        || store.sessionState == .restoring
                )
            }
            .frame(maxWidth: 360)
            .padding(20)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Spacer()
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
