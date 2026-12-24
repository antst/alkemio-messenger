package io.alkem.messenger.ui.collab

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class WopiNavigationPolicyTest {

    private val sessionEditorUrl =
        "https://office.example.org/browser/dist/cool.html?WOPISrc=https%3A%2F%2Fexample.org%2Fwopi%2Ffiles%2Fdoc-1"

    @Test
    fun allowsExactSameOriginWithImplicitOrExplicitPort() {
        assertEquals(
            WopiNavDecision.AllowInWebView,
            WopiNavigationPolicy.evaluate(
                sessionEditorUrl,
                "https://office.example.org/browser/dist/cool.html?WOPISrc=other",
            ),
        )
        assertEquals(
            WopiNavDecision.AllowInWebView,
            WopiNavigationPolicy.evaluate(
                sessionEditorUrl,
                "https://OFFICE.EXAMPLE.ORG:443/loleaflet/frame",
            ),
        )
    }

    @Test
    fun routesExternalHttpsLinksToOsBrowser() {
        val external = "https://docs.alkem.io/guides/collaboration"
        assertEquals(
            WopiNavDecision.OpenInExternalBrowser(external),
            WopiNavigationPolicy.evaluate(sessionEditorUrl, external),
        )
        // Subdomain or port mismatch must NOT load inside WebView
        val portMismatch = "https://office.example.org:8443/browser/dist/cool.html"
        assertEquals(
            WopiNavDecision.OpenInExternalBrowser(portMismatch),
            WopiNavigationPolicy.evaluate(sessionEditorUrl, portMismatch),
        )
        val subdomainMismatch = "https://sub.office.example.org/browser/dist/cool.html"
        assertEquals(
            WopiNavDecision.OpenInExternalBrowser(subdomainMismatch),
            WopiNavigationPolicy.evaluate(sessionEditorUrl, subdomainMismatch),
        )
    }

    @Test
    fun blocksNonGestureRedirectsAndCrossOriginSubframes() {
        val external = "https://docs.alkem.io/guides/collaboration"
        // Non-gesture main-frame redirect must be blocked
        assertTrue(
            WopiNavigationPolicy.evaluate(
                sessionEditorUrl,
                external,
                isMainFrame = true,
                isUserInitiated = false,
            ) is WopiNavDecision.Block,
        )
        // Cross-origin subframe navigation must be blocked even with gesture
        assertTrue(
            WopiNavigationPolicy.evaluate(
                sessionEditorUrl,
                external,
                isMainFrame = false,
                isUserInitiated = true,
            ) is WopiNavDecision.Block,
        )
        // Same-origin subframe navigation remains allowed inside WebView
        assertEquals(
            WopiNavDecision.AllowInWebView,
            WopiNavigationPolicy.evaluate(
                sessionEditorUrl,
                "https://office.example.org/loleaflet/subframe",
                isMainFrame = false,
                isUserInitiated = false,
            ),
        )
    }

    @Test
    fun allowsAboutBlankSameOriginBlobAndLoopbackHttpParity() {
        assertEquals(
            WopiNavDecision.AllowInWebView,
            WopiNavigationPolicy.evaluate(sessionEditorUrl, "about:blank"),
        )
        assertEquals(
            WopiNavDecision.AllowInWebView,
            WopiNavigationPolicy.evaluate(
                sessionEditorUrl,
                "blob:https://office.example.org/550e8400-e29b-41d4-a716-446655440000",
            ),
        )
        assertTrue(
            WopiNavigationPolicy.evaluate(
                sessionEditorUrl,
                "blob:https://evil.example.net/550e8400-e29b-41d4-a716-446655440000",
            ) is WopiNavDecision.Block,
        )
        val loopbackEditor = "http://127.0.0.1:9980/browser/dist/cool.html"
        assertEquals(
            WopiNavDecision.OpenInExternalBrowser("http://localhost:3000/spaces/test"),
            WopiNavigationPolicy.evaluate(loopbackEditor, "http://localhost:3000/spaces/test"),
        )
        assertTrue(
            WopiNavigationPolicy.evaluate(loopbackEditor, "http://example.org/plain-http") is WopiNavDecision.Block,
        )
    }

    @Test
    fun blocksDangerousSchemesAndUserinfoSpoofing() {
        val blockedUrls = listOf(
            "",
            "   ",
            "file:///etc/passwd",
            "javascript:alert(1)",
            "content://com.android.providers.downloads.documents/document/1",
            "data:text/html,<script>alert(1)</script>",
            "intent://scan/#Intent;scheme=zxing;end",
            "http://office.example.org/browser/dist/cool.html",
            "https://office.example.org@evil.example.net/cool.html",
        )
        for (url in blockedUrls) {
            val decision = WopiNavigationPolicy.evaluate(sessionEditorUrl, url)
            assertTrue("Expected Block for $url but got $decision", decision is WopiNavDecision.Block)
        }
    }
}
