package io.alkem.messenger.ui

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import io.alkem.messenger.core.AlkemioStore
import io.alkem.messenger.core.InMemoryLocalPreferencesStore
import io.alkem.messenger.platform.OAuthAuthorizer
import io.alkem.messenger.platform.OAuthCallbackPayload
import io.alkem.messenger.platform.OAuthError
import io.alkem.messenger.ui.shell.AdaptiveMessengerShell
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import uniffi.alkemio_ffi.FfiSecureStore

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class AdaptiveShellUiTest {

    @get:Rule
    val composeRule = createComposeRule()

    private fun createDemoStore(scene: String): AlkemioStore {
        val fakeSecure = object : FfiSecureStore {
            override fun get(key: String): String? = null
            override fun set(key: String, value: String) {}
            override fun delete(key: String) {}
            override fun writerScopeId(): String = "ui-test"
        }
        val fakeOAuth = object : OAuthAuthorizer {
            override suspend fun authorize(
                authorizeUrl: String,
                expectedRedirectUri: String,
                expectedState: String,
            ): OAuthCallbackPayload = throw OAuthError.Cancelled()

            override fun cancelActiveSession() {}
        }
        return AlkemioStore(
            dataDir = "/tmp/alkemio-ui-test",
            secureStore = fakeSecure,
            oauthAuthorizer = fakeOAuth,
            localPrefs = InMemoryLocalPreferencesStore(),
            demoScene = scene,
        )
    }

    @Test
    fun compactPhoneShowsThreeTabsHidesBottomBarInChatAndUsesMobileSettingsCopy() {
        val store = createDemoStore("phone-chats")
        composeRule.setContent {
            AdaptiveMessengerShell(store = store, overrideWidthDp = 412)
        }

        // 3-tab bottom bar (Chats | Activity | Settings) + Chat list rows
        composeRule.onNodeWithText("Activity").assertIsDisplayed()
        composeRule.onNodeWithText("Settings").assertIsDisplayed()
        composeRule.onNodeWithText("Product Design").assertIsDisplayed()

        // Tap Activity tab -> shows "Alkemio Activity" header
        composeRule.onNodeWithText("Activity").performClick()
        composeRule.onNodeWithText("Alkemio Activity").assertIsDisplayed()

        // Tap Settings tab -> shows mobile copy "Enable notifications" (NEVER "desktop")
        composeRule.onNodeWithText("Settings").performClick()
        composeRule.onNodeWithText("Enable notifications").performScrollTo().assertIsDisplayed()
        assertTrue(
            composeRule.onAllNodesWithText("Enable desktop notifications", substring = true)
                .fetchSemanticsNodes().isEmpty(),
        )

        // Return to Chats tab, push into chat -> bottom bar hidden inside pushed chat
        composeRule.onNodeWithText("Chats").performClick()
        composeRule.onNodeWithText("Product Design").performClick()
        assertTrue(
            composeRule.onAllNodesWithText("Activity")
                .fetchSemanticsNodes().isEmpty(),
        )
    }

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp")
    fun wideTabletRendersMultiPaneAndDockedInspector() {
        val store = createDemoStore("tablet-wide")
        composeRule.setContent {
            AdaptiveMessengerShell(store = store, overrideWidthDp = 1280)
        }

        // Sidebar chat list + active timeline + docked Group Info inspector all visible simultaneously
        composeRule.onNodeWithText("Release Sync").assertIsDisplayed()
        composeRule.onNodeWithText("Group Info").assertIsDisplayed()
        composeRule.onNodeWithText(
            "Awesome! Our outgoing turn stays in one continuous surfaceOwn panel with zero interior seams.",
        ).assertIsDisplayed()
    }
}
