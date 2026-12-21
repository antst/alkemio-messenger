package io.alkem.messenger.platform

import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class OAuthCallbackParserTest {

    private val expectedRedirect = "io.alkem.messenger:/callback"

    @Test
    fun parsesValidCustomSchemeCallback() {
        val payload = OAuthCallbackParser.parse(
            callbackUri = "io.alkem.messenger:/callback?code=auth_code_42&state=state_xyz",
            expectedRedirectUri = expectedRedirect,
            expectedState = "state_xyz",
        )
        assertEquals("auth_code_42", payload.code)
        assertEquals("state_xyz", payload.state)
    }

    @Test
    fun rejectsWrongSchemeOrPath() {
        val badUris = listOf(
            "https://evil.example/callback?code=1&state=s",
            "io.alkem.messenger:/wrong?code=1&state=s",
            "io.alkem.messenger://evil.host/callback?code=1&state=s",
        )
        for (uri in badUris) {
            try {
                OAuthCallbackParser.parse(uri, expectedRedirect, "s")
                fail("Expected MalformedCallback for $uri")
            } catch (_: OAuthError.MalformedCallback) {
                // Expected
            }
        }
    }

    @Test
    fun rejectsDuplicateQueryParameters() {
        try {
            OAuthCallbackParser.parse(
                callbackUri = "io.alkem.messenger:/callback?code=first&code=second&state=s",
                expectedRedirectUri = expectedRedirect,
                expectedState = "s",
            )
            fail("Expected MalformedCallback for duplicate code parameter")
        } catch (_: OAuthError.MalformedCallback) {
            // Expected
        }
    }

    @Test
    fun validatesStateBeforeAccessDenied() {
        // Forged error=access_denied with wrong state must throw StateMismatch, NOT AccessDenied
        try {
            OAuthCallbackParser.parse(
                callbackUri = "io.alkem.messenger:/callback?error=access_denied&state=wrong_state",
                expectedRedirectUri = expectedRedirect,
                expectedState = "real_state",
            )
            fail("Expected StateMismatch")
        } catch (_: OAuthError.StateMismatch) {
            // Expected
        }

        // Matching state with error=access_denied throws AccessDenied
        try {
            OAuthCallbackParser.parse(
                callbackUri = "io.alkem.messenger:/callback?error=access_denied&error_description=User+denied&state=real_state",
                expectedRedirectUri = expectedRedirect,
                expectedState = "real_state",
            )
            fail("Expected AccessDenied")
        } catch (e: OAuthError.AccessDenied) {
            assertEquals("User denied", e.description)
        }
    }

    @Test
    fun callbackBusIgnoresForgedStateAndDeliversLegitimateCallback() = runTest {
        val (_, deferred) = OAuthCallbackBus.beginAttempt(
            expectedRedirectUri = expectedRedirect,
            expectedState = "real_state_123",
        )
        assertTrue(OAuthCallbackBus.hasPendingAttempt())

        // Forged callback from another app with mismatched state must be ignored (no DoS!)
        assertFalse(
            OAuthCallbackBus.deliverCallbackUri(
                "io.alkem.messenger:/callback?error=access_denied&state=forged_state",
            ),
        )
        assertFalse(
            OAuthCallbackBus.deliverCallbackUri(
                "io.alkem.messenger:/wrong?code=evil&state=real_state_123",
            ),
        )
        assertTrue("Pending attempt must remain alive after forged callback", OAuthCallbackBus.hasPendingAttempt())

        // Real callback with exact matching state completes cleanly
        assertTrue(
            OAuthCallbackBus.deliverCallbackUri(
                "io.alkem.messenger:/callback?code=ok&state=real_state_123",
            ),
        )
        assertFalse(OAuthCallbackBus.hasPendingAttempt())
        assertEquals("io.alkem.messenger:/callback?code=ok&state=real_state_123", deferred.await())

        val (attempt2, deferred2) = OAuthCallbackBus.beginAttempt(expectedRedirect, "st2")
        OAuthCallbackBus.cancelAttempt(attempt2)
        assertTrue(deferred2.isCancelled || deferred2.isCompleted)
        try {
            deferred2.await()
            fail("Expected OAuthError.Cancelled")
        } catch (_: OAuthError.Cancelled) {
            // Expected
        }
    }
}
