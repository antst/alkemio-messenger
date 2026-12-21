package io.alkem.messenger.core

import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.platform.OAuthError
import uniffi.alkemio_ffi.FfiException
import kotlin.math.max

/**
 * Exhaustive, jargon-free user-facing error mapper aligned with `design/strings.json`.
 *
 * Ensures raw `FfiException` class names, Matrix/OIDC/OAuth diagnostics, homeserver URLs,
 * and stack/transport strings never leak into user-visible UI copy.
 */
object UserFacingError {

    fun message(error: Throwable): String = when (error) {
        is FfiException -> messageForFfi(error)
        is OAuthError.Cancelled -> "Sign-in was canceled."
        is OAuthError.AccessDenied -> "Sign-in was denied. Please try again."
        is OAuthError.StateMismatch,
        is OAuthError.MalformedCallback,
        -> "Couldn't complete sign-in. Please try again."
        else -> ClarityStrings.errorUnknown
    }

    /**
     * Exhaustive mapping over every `FfiException` variant so adding a new Rust error forces
     * a deliberate user-facing copy decision at compile time.
     */
    fun messageForFfi(error: FfiException): String = when (error) {
        is FfiException.InvalidArgument -> ClarityStrings.errorInvalidInput
        is FfiException.Unauthenticated -> ClarityStrings.errorUnauthenticated
        is FfiException.SecondFactorRequired -> ClarityStrings.errorSecondFactorRequired
        is FfiException.Forbidden -> ClarityStrings.errorForbidden
        is FfiException.NotFound -> ClarityStrings.errorNotFound
        is FfiException.Network -> ClarityStrings.errorOffline
        is FfiException.Unavailable -> ClarityStrings.errorUnavailable
        is FfiException.Storage -> ClarityStrings.errorStorage
        is FfiException.RateLimited -> {
            val seconds = max(1L, (error.retryAfterMs / 1000UL).toLong())
            ClarityStrings.errorRateLimited.replace("{seconds}", seconds.toString())
        }
        is FfiException.Internal -> ClarityStrings.errorUnknown
    }

    /**
     * Defense-in-depth sanitizer for error banner strings emitted by `FfiCoreEvent.Error`.
     */
    fun sanitizeBannerMessage(raw: String): String {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return ClarityStrings.errorUnknown
        val lowered = trimmed.lowercase()
        val forbiddenMarkers = listOf(
            "://",
            "http ",
            "<!doctype",
            "<html",
            "reqwest",
            "sqlite",
            "ffierror",
            "ffiexception",
            "matrix",
            "homeserver",
            "oauth",
            "error sending request",
            "dns error",
            "connection refused",
        )
        if (forbiddenMarkers.any { lowered.contains(it) } || trimmed.contains("M_")) {
            return ClarityStrings.errorUnknown
        }
        return trimmed
    }

    fun participantInitials(name: String): String {
        val words = name.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }
        if (words.isEmpty()) return "?"
        val first = words.first().first()
        return if (words.size >= 2) {
            "$first${words.last().first()}".uppercase()
        } else {
            first.uppercase()
        }
    }
}
