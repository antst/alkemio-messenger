import AlkemioFFI
import Foundation

/// Exhaustive, jargon-free user-facing error mapper aligned with `design/strings.json`.
///
/// Guarantees that raw `FfiError` enum names, Matrix/OIDC/OAuth protocol details, homeserver
/// URLs, and raw `NSError.localizedDescription` strings never leak into user-visible UI copy.
public enum UserFacingError {
    /// Maps any error to a calm, human-readable sentence matching `design/strings.json`.
    public static func message(for error: Error) -> String {
        if let ffiErr = error as? FfiError {
            return message(forFfiError: ffiErr)
        }
        if let oauthErr = error as? OAuthAuthorizerError {
            switch oauthErr {
            case .cancelled:
                return "Sign-in was canceled."
            case .accessDenied:
                return "Sign-in was denied. Please try again."
            case .stateMismatch, .malformedCallback, .unsupportedPlatform:
                return "Couldn't complete sign-in. Please try again."
            }
        }
        if let posixErr = error as? POSIXError {
            switch posixErr.code {
            case .EEXIST:
                return "A file with that name already exists."
            case .ENOSPC:
                return "Alkemio couldn't save locally. Check your free disk space."
            case .EACCES, .EPERM:
                return "You don't have permission to do that."
            default:
                return "Something went wrong. Try again."
            }
        }
        return "Something went wrong. Try again."
    }

    /// Exhaustive mapping over every `FfiError` case (no `default:` fallback so adding a new
    /// Rust error variant forces an explicit user-facing copy decision at compile time).
    public static func message(forFfiError error: FfiError) -> String {
        switch error {
        case .InvalidArgument:
            return "That didn't work. Check what you entered and try again."
        case .Unauthenticated:
            return "You've been signed out. Sign in again to continue."
        case .SecondFactorRequired:
            return "Two-factor verification is required. Please verify your Alkemio account."
        case .Forbidden:
            return "You don't have permission to do that."
        case .NotFound:
            return "That chat or message is no longer available."
        case .Network:
            return "You're offline. We'll keep trying."
        case .Unavailable:
            return "Alkemio is temporarily unavailable. Try again in a moment."
        case .Storage:
            return "Alkemio couldn't save locally. Check your free disk space."
        case .RateLimited(let retryAfterMs):
            let seconds = max(1, retryAfterMs / 1000)
            return "Slow down a little. Try again in \(seconds) seconds."
        case .Internal:
            return "Something went wrong. Try again."
        }
    }

    /// Converts a raw MIME type (e.g. `audio/ogg`, `application/pdf`, `application/vnd.openxmlformats-...`)
    /// into a friendly human label that never contains a `/` MIME subtype separator.
    public static func friendlyMimeLabel(
        mimeType: String?,
        isVoiceNote: Bool = false
    ) -> String {
        if isVoiceNote {
            return "Voice message"
        }
        let raw = (mimeType ?? "")
            .lowercased()
            .split(separator: ";")
            .first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        switch raw {
        case "":
            return "File"
        case "application/pdf":
            return "PDF"
        case "application/zip", "application/x-zip-compressed", "application/gzip", "application/x-tar", "application/x-7z-compressed":
            return "Archive"
        case "application/msword",
             "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
             "application/vnd.oasis.opendocument.text",
             "application/rtf":
            return "Document"
        case "application/vnd.ms-excel",
             "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
             "application/vnd.oasis.opendocument.spreadsheet",
             "text/csv":
            return "Spreadsheet"
        case "application/vnd.ms-powerpoint",
             "application/vnd.openxmlformats-officedocument.presentationml.presentation",
             "application/vnd.oasis.opendocument.presentation":
            return "Presentation"
        case "text/plain", "text/markdown":
            return "Text file"
        case let m where m.hasPrefix("image/"):
            return "Image"
        case let m where m.hasPrefix("video/"):
            return "Video"
        case let m where m.hasPrefix("audio/"):
            return "Audio"
        default:
            return "File"
        }
    }

    /// Formats a call participant's display label: local participant is always `"You"`, and any
    /// defensive trailing `"(You)"` suffix is stripped cleanly from remote/display names.
    public static func callParticipantLabel(name: String, isLocal: Bool) -> String {
        if isLocal {
            return "You"
        }
        let cleaned = stripTrailingYouSuffix(from: name)
        return cleaned.isEmpty ? "Unknown person" : cleaned
    }

    /// Computes two-letter monogram initials from the first letter of the first and last words
    /// (e.g. `"Alex Mercer"` -> `"AM"`, `"Maya"` -> `"M"`), falling back to `"?"` when empty.
    public static func participantInitials(for name: String) -> String {
        let cleaned = stripTrailingYouSuffix(from: name)
        let words = cleaned.split(whereSeparator: { $0.isWhitespace })
        guard let firstWord = words.first, let firstChar = firstWord.first else {
            return "?"
        }
        if words.count >= 2, let lastChar = words.last?.first {
            return "\(firstChar)\(lastChar)".uppercased()
        }
        return String(firstChar).uppercased()
    }

    /// Defense-in-depth sanitizer for error banner strings emitted by `CoreEvent.error`:
    /// preserves plain human copy while replacing raw protocol/transport diagnostics
    /// (`HTTP 5xx`, `M_...`, `<!doctype`, `reqwest`, `sqlite`, `FfiError`, etc.) with safe copy.
    public static func sanitizeBannerMessage(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "Something went wrong. Try again."
        }
        let lowered = trimmed.lowercased()
        let rawDiagnosticMarkers = [
            "http ",
            "<!doctype",
            "<html",
            "reqwest",
            "sqlite",
            "ffierror",
            "matrix",
            "homeserver",
            "oauth",
            "error sending request",
            "dns error",
            "connection refused",
        ]
        if rawDiagnosticMarkers.contains(where: { lowered.contains($0) }) || trimmed.contains("M_") {
            return "Something went wrong. Try again."
        }
        return trimmed
    }

    private static func stripTrailingYouSuffix(from name: String) -> String {
        var result = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while result.lowercased().hasSuffix("(you)") {
            result = String(result.dropLast(5)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }
}
