import Foundation
#if canImport(AuthenticationServices)
import AuthenticationServices
#endif
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

public struct OAuthCallbackPayload: Equatable, Sendable {
    public let code: String
    public let state: String

    public init(code: String, state: String) {
        self.code = code
        self.state = state
    }
}

public enum OAuthAuthorizerError: LocalizedError, Equatable, Sendable {
    case cancelled
    case accessDenied(description: String)
    case malformedCallback(String)
    case stateMismatch
    case unsupportedPlatform

    public var errorDescription: String? {
        switch self {
        case .cancelled:
            return "Sign-in was cancelled."
        case .accessDenied(let description):
            return "Authorization denied: \(description)"
        case .malformedCallback(let detail):
            return "Invalid OAuth callback: \(detail)"
        case .stateMismatch:
            return "OAuth state mismatch. Please try signing in again."
        case .unsupportedPlatform:
            return "System browser authentication is unavailable on this platform."
        }
    }
}

/// Abstraction over platform system-browser OAuth sign-in so `MessengerStore` stays
/// fully unit-testable while production uses `ASWebAuthenticationSession` (never WebViews).
@MainActor
public protocol OAuthAuthorizer: AnyObject {
    func authorize(
        authorizeURL: URL,
        expectedRedirectURI: URL,
        expectedState: String
    ) async throws -> OAuthCallbackPayload

    /// Terminates any in-flight browser authentication session and resumes its caller
    /// with `OAuthAuthorizerError.cancelled`.
    func cancelActiveSession()
}

extension OAuthAuthorizer {
    public func cancelActiveSession() {}
}

/// Parses and validates an OAuth 2.0 callback URL (`io.alkem.messenger:/callback?code=...&state=...`
/// or `http://127.0.0.1:<port>/callback?code=...&state=...`).
///
/// Enforces:
/// 1. Exact redirect endpoint match (scheme, host, and path against `expectedRedirectURI`).
/// 2. Rejection of duplicate query parameter names (no `Dictionary(uniqueKeysWithValues:)` trap).
/// 3. State validation BEFORE accepting either `code` or `error=access_denied`.
public func parseOAuthCallbackURL(
    _ callbackURL: URL,
    expectedRedirectURI: URL,
    expectedState: String
) throws -> OAuthCallbackPayload {
    guard let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
          let expected = URLComponents(url: expectedRedirectURI, resolvingAgainstBaseURL: false)
    else {
        throw OAuthAuthorizerError.malformedCallback(callbackURL.absoluteString)
    }

    let schemeMatch = (components.scheme?.lowercased() ?? "") == (expected.scheme?.lowercased() ?? "")
    let hostMatch = (components.host?.lowercased() ?? "") == (expected.host?.lowercased() ?? "")
    let portMatch = components.port == expected.port
    let pathMatch = components.path == expected.path
    guard schemeMatch && hostMatch && portMatch && pathMatch else {
        throw OAuthAuthorizerError.malformedCallback("unexpected callback redirect endpoint")
    }

    var seenNames: Set<String> = []
    var params: [String: String] = [:]
    for item in components.queryItems ?? [] {
        if !seenNames.insert(item.name).inserted {
            throw OAuthAuthorizerError.malformedCallback("duplicate query parameter '\(item.name)'")
        }
        if let value = item.value {
            params[item.name] = value
        }
    }

    // Validate `state` FIRST for both success and error responses so a forged/stray
    // `?error=access_denied` callback without the matching state cannot abort sign-in.
    guard let state = params["state"], !state.isEmpty else {
        throw OAuthAuthorizerError.malformedCallback("missing OAuth state")
    }
    guard state == expectedState else {
        throw OAuthAuthorizerError.stateMismatch
    }

    if let error = params["error"] {
        let desc = params["error_description"] ?? error
        if error == "access_denied" {
            throw OAuthAuthorizerError.accessDenied(description: desc)
        }
        throw OAuthAuthorizerError.malformedCallback("\(error): \(desc)")
    }

    guard let code = params["code"], !code.isEmpty else {
        throw OAuthAuthorizerError.malformedCallback("missing authorization code")
    }
    return OAuthCallbackPayload(code: code, state: state)
}

/// System-browser OAuth coordinator backed by `ASWebAuthenticationSession` using the
/// `io.alkem.messenger` custom URL scheme (`io.alkem.messenger:/callback`).
///
/// Uses `prefersEphemeralWebBrowserSession = false` so system-browser sessions,
/// passkeys, and social IdP cookies remain available (per `alkem-io/server-go#263`).
@MainActor
public final class SystemBrowserOAuthAuthorizer: NSObject, OAuthAuthorizer {
    public let callbackScheme: String
    #if canImport(AuthenticationServices)
    private var activeSession: ASWebAuthenticationSession?
    private var activeContinuation: CheckedContinuation<OAuthCallbackPayload, Error>?
    private var activeAttemptID: UInt64 = 0
    #endif

    public init(callbackScheme: String = "io.alkem.messenger") {
        self.callbackScheme = callbackScheme
    }

    public func cancelActiveSession() {
        #if canImport(AuthenticationServices)
        activeAttemptID &+= 1
        let session = activeSession
        activeSession = nil
        let continuation = activeContinuation
        activeContinuation = nil
        session?.cancel()
        continuation?.resume(throwing: OAuthAuthorizerError.cancelled)
        #endif
    }

    public func authorize(
        authorizeURL: URL,
        expectedRedirectURI: URL,
        expectedState: String
    ) async throws -> OAuthCallbackPayload {
        #if canImport(AuthenticationServices)
        // Ensure any stale prior session is cleanly cancelled before starting a new one.
        cancelActiveSession()
        activeAttemptID &+= 1
        let attemptID = activeAttemptID
        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: authorizeURL,
                callbackURLScheme: callbackScheme
            ) { [weak self] callbackURL, error in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.activeAttemptID == attemptID,
                          let pending = self.activeContinuation
                    else { return }
                    self.activeContinuation = nil
                    self.activeSession = nil
                    if let error = error as? ASWebAuthenticationSessionError,
                       error.code == .canceledLogin
                    {
                        pending.resume(throwing: OAuthAuthorizerError.cancelled)
                        return
                    }
                    if let error {
                        pending.resume(
                            throwing: OAuthAuthorizerError.malformedCallback(error.localizedDescription)
                        )
                        return
                    }
                    guard let callbackURL else {
                        pending.resume(
                            throwing: OAuthAuthorizerError.malformedCallback("empty callback URL")
                        )
                        return
                    }
                    do {
                        let payload = try parseOAuthCallbackURL(
                            callbackURL,
                            expectedRedirectURI: expectedRedirectURI,
                            expectedState: expectedState
                        )
                        pending.resume(returning: payload)
                    } catch {
                        pending.resume(throwing: error)
                    }
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeSession = session
            self.activeContinuation = continuation

            if !session.start() {
                if self.activeAttemptID == attemptID {
                    self.activeSession = nil
                    if let pending = self.activeContinuation {
                        self.activeContinuation = nil
                        pending.resume(
                            throwing: OAuthAuthorizerError.malformedCallback(
                                "ASWebAuthenticationSession failed to start"
                            )
                        )
                    }
                }
            }
        }
        #else
        throw OAuthAuthorizerError.unsupportedPlatform
        #endif
    }
}

#if canImport(AuthenticationServices)
extension SystemBrowserOAuthAuthorizer: ASWebAuthenticationPresentationContextProviding {
    public func presentationAnchor(
        for session: ASWebAuthenticationSession
    ) -> ASPresentationAnchor {
        #if canImport(AppKit)
        return NSApplication.shared.keyWindow
            ?? NSApplication.shared.windows.first
            ?? ASPresentationAnchor()
        #elseif canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
        #else
        return ASPresentationAnchor()
        #endif
    }
}
#endif
