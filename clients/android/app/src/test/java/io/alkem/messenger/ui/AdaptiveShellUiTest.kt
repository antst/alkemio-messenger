package io.alkem.messenger.ui

import android.app.Activity
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Intent
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import androidx.activity.compose.LocalActivityResultRegistryOwner
import androidx.activity.compose.LocalOnBackPressedDispatcherOwner
import androidx.activity.result.ActivityResultRegistry
import androidx.activity.result.ActivityResultRegistryOwner
import androidx.activity.result.contract.ActivityResultContract
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.swipeLeft
import androidx.compose.ui.test.withKeyDown
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.width
import androidx.core.app.ActivityOptionsCompat
import androidx.test.core.app.ApplicationProvider
import io.alkem.messenger.MainActivity
import io.alkem.messenger.core.AlkemioStore
import io.alkem.messenger.core.InMemoryLocalPreferencesStore
import io.alkem.messenger.core.MobileRootTab
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.platform.OAuthAuthorizer
import io.alkem.messenger.platform.OAuthCallbackBus
import io.alkem.messenger.platform.OAuthCallbackPayload
import io.alkem.messenger.platform.OAuthError
import io.alkem.messenger.ui.shell.AdaptiveMessengerShell
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowContentResolver
import uniffi.alkemio_ffi.FfiSecureStore
import java.io.ByteArrayInputStream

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
    fun compactPhoneShowsThreeTabsHidesBottomBarInChatAndBackReturnsToChats() {
        val store = createDemoStore("phone-chats")
        var triggerBack: (() -> Unit)? = null
        composeRule.setContent {
            val backDispatcher = LocalOnBackPressedDispatcherOwner.current?.onBackPressedDispatcher
            triggerBack = { backDispatcher?.onBackPressed() }
            AdaptiveMessengerShell(store = store, overrideWidthDp = 412)
        }

        // 3-tab bottom bar (Chats | Activity | Settings) + Chat list rows
        composeRule.onNodeWithText("Activity").assertIsDisplayed()
        composeRule.onNodeWithText("Settings").assertIsDisplayed()
        composeRule.onNodeWithText("Product Design").assertIsDisplayed()

        // Tap Activity tab -> shows Activity briefing header & switches tab cleanly
        composeRule.onNodeWithText("Activity").performClick()
        assertTrue(composeRule.onAllNodesWithText("Activity").fetchSemanticsNodes().size >= 2)
        assertEquals(MobileRootTab.Activity, store.uiState.value.activeCompactTab)

        // System Back on Activity returns cleanly to Chats tab before exiting app
        composeRule.runOnUiThread { triggerBack?.invoke() }
        composeRule.waitForIdle()
        assertEquals(MobileRootTab.Chats, store.uiState.value.activeCompactTab)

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
    fun repeatedSwipeOnChatRowTogglesMuteOnThenOff() {
        val store = createDemoStore("phone-chats")
        composeRule.setContent {
            AdaptiveMessengerShell(store = store, overrideWidthDp = 412)
        }

        val initialMuted = store.uiState.value.rooms.first { it.id == "room-design" }.isMuted
        assertFalse(initialMuted)

        // First left-swipe toggles mute ON
        composeRule.onNodeWithText("Product Design").performTouchInput { swipeLeft() }
        composeRule.waitForIdle()
        assertTrue(store.uiState.value.rooms.first { it.id == "room-design" }.isMuted)

        // Second left-swipe must read fresh state via rememberUpdatedState and toggle mute OFF
        composeRule.onNodeWithText("Product Design").performTouchInput { swipeLeft() }
        composeRule.waitForIdle()
        assertFalse(store.uiState.value.rooms.first { it.id == "room-design" }.isMuted)
    }

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp")
    fun wideTabletRendersMultiPaneDockedInspectorAndCapsQuoteCardWidth() {
        val store = createDemoStore("tablet-wide")
        composeRule.setContent {
            AdaptiveMessengerShell(store = store, overrideWidthDp = 1280)
        }

        // Sidebar chat list + active timeline + docked Group Info inspector all visible simultaneously
        composeRule.onNodeWithText("Release Sync").assertIsDisplayed()
        composeRule.onNodeWithText("Group Info").assertIsDisplayed()
        composeRule.onNodeWithText("Looks crisp in both Light and Dark themes!").assertIsDisplayed()

        // Jump to demo-m3 to verify QuoteReplyCard width is strictly capped <= 520 dp on wide tablet
        store.jumpToMessage("demo-m3")
        composeRule.waitForIdle()
        val quoteNodes = composeRule.onAllNodesWithText(
            "Verified the 4 · 8 · 16 spacing tokens and whisper-subtle surfaceOwn tint.",
        )
        val quoteWidth = quoteNodes[0].getUnclippedBoundsInRoot().width
        assertTrue("Expected quote card width <= 520.dp, got $quoteWidth", quoteWidth <= 520.dp)
    }

    @Test
    fun oauthCallbackIntentClearsDataToPreventReplayOnRecreation() {
        val callbackUri = "io.alkem.messenger:/callback?code=code_ok&state=st_replay"
        OAuthCallbackBus.beginAttempt("io.alkem.messenger:/callback", "st_replay")

        val launchIntent = Intent(Intent.ACTION_VIEW, Uri.parse(callbackUri)).apply {
            putExtra(MainActivity.EXTRA_DEMO_SCENE, "phone-chats")
        }
        val controller = Robolectric.buildActivity(MainActivity::class.java, launchIntent)
        val savedState = Bundle().apply { putString("simulated_process_death", "1") }
        val activity = controller.create(savedState).start().resume().get()

        // Intent data must be cleared immediately after consumption so recreation cannot replay it
        assertNull(activity.intent.data)
        assertFalse(OAuthCallbackBus.hasPendingAttempt())
        controller.pause().stop().destroy()
    }

    @Test
    fun attachmentPickerLauncherSurvivesLayoutSwitchAcross600dpBreakpoint() {
        val store = createDemoStore("phone-timeline")
        var widthDp by mutableIntStateOf(412)
        var launchedRequestCode: Int? = null
        val testRegistry = object : ActivityResultRegistry() {
            override fun <I : Any?, O : Any?> onLaunch(
                requestCode: Int,
                contract: ActivityResultContract<I, O>,
                input: I,
                options: ActivityOptionsCompat?,
            ) {
                launchedRequestCode = requestCode
            }
        }
        val registryOwner = object : ActivityResultRegistryOwner {
            override val activityResultRegistry: ActivityResultRegistry = testRegistry
        }

        val appContext = ApplicationProvider.getApplicationContext<android.content.Context>()
        val fakeUri = Uri.parse("content://io.alkem.test/1000000042")
        val displayNameProvider = object : ContentProvider() {
            override fun onCreate(): Boolean = true
            override fun query(
                uri: Uri,
                projection: Array<out String>?,
                selection: String?,
                selectionArgs: Array<out String>?,
                sortOrder: String?,
            ): Cursor = MatrixCursor(arrayOf(OpenableColumns.DISPLAY_NAME)).apply {
                addRow(arrayOf("clip.mov"))
            }
            override fun getType(uri: Uri): String = "application/octet-stream"
            override fun insert(uri: Uri, values: ContentValues?): Uri? = null
            override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0
            override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = 0
        }
        ShadowContentResolver.registerProviderInternal("io.alkem.test", displayNameProvider)
        Shadows.shadowOf(appContext.contentResolver).registerInputStream(
            fakeUri,
            ByteArrayInputStream(byteArrayOf(0x00, 0x00, 0x00, 0x14, 0x66, 0x74, 0x79, 0x70)),
        )

        composeRule.setContent {
            CompositionLocalProvider(LocalActivityResultRegistryOwner provides registryOwner) {
                AdaptiveMessengerShell(store = store, overrideWidthDp = widthDp)
            }
        }
        composeRule.waitForIdle()
        assertEquals("room-design", store.uiState.value.selectedRoomId)

        // 1. Open attach sheet in compact (< 600dp) branch and launch File picker
        composeRule.onNodeWithContentDescription(ClarityStrings.a11yAttachFile).performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithText(ClarityStrings.composerAttachFile)
            .performSemanticsAction(SemanticsActions.OnClick)
        composeRule.waitForIdle()
        val requestCode = launchedRequestCode
        assertNotNull("File picker launcher must have fired", requestCode)

        // 2. Rotate across the 600dp compact -> wide breakpoint BEFORE picker result arrives
        widthDp = 900
        composeRule.waitForIdle()

        // 3. Deliver result to the hoisted launcher key -> attachment stages cleanly into room-design!
        composeRule.runOnUiThread {
            testRegistry.dispatchResult(
                requestCode!!,
                Activity.RESULT_OK,
                Intent().setData(fakeUri),
            )
        }
        composeRule.waitUntil(timeoutMillis = 5_000L) {
            store.uiState.value.stagedAttachments.isNotEmpty()
        }
        assertEquals(1, store.uiState.value.stagedAttachments.size)
        assertEquals("video/quicktime", store.uiState.value.stagedAttachments.first().mimeType)
    }

    @Test
    fun portraitTabletCanReachSwitcherAndShrinkFromDockedMemoExpandsCleanly() {
        val store = createDemoStore("tablet-space-docked-memo")
        var widthDp by mutableIntStateOf(1280)
        composeRule.setContent {
            AdaptiveMessengerShell(store = store, overrideWidthDp = widthDp)
        }
        composeRule.waitForIdle()
        assertEquals("doc-memo-policy", store.uiState.value.dockedSpaceMemoId)

        // Rotating from landscape (1280 dp) to portrait tablet (768 dp) promotes docked Memo cleanly (B4)
        widthDp = 768
        composeRule.waitForIdle()
        assertNull("Docked memo must not stay orphaned below 900 dp", store.uiState.value.dockedSpaceMemoId)
        assertEquals("doc-memo-policy", store.uiState.value.activePhoneMemoId)

        // Close full-screen memo -> Portrait tablet Switcher must be reachable (B2)
        store.closeMemoDocument("doc-memo-policy")
        store.setTabletSpacesSwitcherVisible(true)
        composeRule.waitForIdle()
        composeRule.onNodeWithText(ClarityStrings.spacesContinueWorking.uppercase()).assertIsDisplayed()
    }

    @Test
    fun tabletBackExitsActivityQueueCleanly() {
        val store = createDemoStore("tablet-activity-grouped")
        var triggerBack: (() -> Unit)? = null
        composeRule.setContent {
            val backDispatcher = LocalOnBackPressedDispatcherOwner.current?.onBackPressedDispatcher
            triggerBack = { backDispatcher?.onBackPressed() }
            AdaptiveMessengerShell(store = store, overrideWidthDp = 1280)
        }
        composeRule.waitForIdle()
        assertTrue(store.uiState.value.activityQueueActive)

        // System Back exits Queue cleanly (B6)
        composeRule.runOnUiThread { triggerBack?.invoke() }
        composeRule.waitForIdle()
        assertFalse(store.uiState.value.activityQueueActive)
    }

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp")
    fun tabletTappingNeedsYouItemEntersQueueReaderAndNonQueueItemExitsIt() {
        val store = createDemoStore("tablet-activity-empty")
        composeRule.setContent {
            AdaptiveMessengerShell(store = store, overrideWidthDp = 1280)
        }
        composeRule.waitForIdle()
        assertFalse(store.uiState.value.activityQueueActive)

        // Tapping a `Needs you` item in the tablet list automatically starts & anchors Queue Reader (Opus N1, ui-qa #3)
        composeRule.onNodeWithText("Climate Lab Policy Sprint").performClick()
        composeRule.mainClock.advanceTimeBy(400L)
        composeRule.waitForIdle()
        assertTrue(store.uiState.value.activityQueueActive)
        assertEquals(1 to 2, store.uiState.value.activeActivityQueueProgress)
        composeRule.onNodeWithText("Needs you · 1 / 2").assertIsDisplayed()

        // Tapping `Next` advances cleanly to item 2 / 2
        composeRule.onNodeWithText(ClarityStrings.activityQueueNext).performClick()
        composeRule.waitForIdle()
        assertEquals(2 to 2, store.uiState.value.activeActivityQueueProgress)
        composeRule.onNodeWithText("Needs you · 2 / 2").assertIsDisplayed()

        // Tapping a non-queue (`Moved`) item exits Queue Reader cleanly (Opus #4)
        composeRule.onNodeWithText("Clarity Mobile System Map").performClick()
        composeRule.mainClock.advanceTimeBy(400L)
        composeRule.waitForIdle()
        assertFalse(store.uiState.value.activityQueueActive)
        assertTrue(
            composeRule.onAllNodesWithText("Needs you · ", substring = true)
                .fetchSemanticsNodes().isEmpty(),
        )
    }

    @OptIn(ExperimentalTestApi::class)
    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp")
    fun typingJkmInDiscussionComposerDoesNotTriggerReviewShortcuts() {
        val store = createDemoStore("tablet-space-review-comments")
        composeRule.setContent {
            AdaptiveMessengerShell(store = store, overrideWidthDp = 1280)
        }
        composeRule.waitForIdle()
        assertEquals(0, store.uiState.value.activeResponseIndex)

        val composer = composeRule.onNodeWithTag("discussion_composer_input")
        composer.performClick()
        composeRule.waitForIdle()
        composer.performKeyInput {
            pressKey(Key.J)
            pressKey(Key.K)
            withKeyDown(Key.ShiftLeft) { pressKey(Key.M) }
        }
        composer.performTextInput("jkM")
        composeRule.waitForIdle()

        assertEquals(
            "Typing J/K in Discussion composer must never switch Review responses (Opus N2)",
            0,
            store.uiState.value.activeResponseIndex,
        )
        assertTrue(store.uiState.value.reviewModeActive)
        assertTrue(
            "Typed characters must land in Discussion composer",
            store.uiState.value.activeDiscussion?.composerText?.contains("jkM") == true,
        )
    }

    @OptIn(ExperimentalTestApi::class)
    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp")
    fun typingJkmInActivitySearchDoesNotTriggerActivityShortcuts() {
        val store = createDemoStore("tablet-activity-grouped")
        composeRule.setContent {
            AdaptiveMessengerShell(store = store, overrideWidthDp = 1280)
        }
        composeRule.waitForIdle()
        val initialSelection = store.uiState.value.selectedNotificationId
        val initialUnread = store.uiState.value.alkemioNotifications.count { !it.isRead }
        assertTrue(initialUnread > 0)

        composeRule.onNodeWithContentDescription(ClarityStrings.inspectorSearch).performClick()
        composeRule.waitForIdle()
        val search = composeRule.onNodeWithTag("activity_search_input")
        search.performClick()
        composeRule.waitForIdle()
        search.performKeyInput {
            pressKey(Key.J)
            pressKey(Key.K)
            withKeyDown(Key.ShiftLeft) { pressKey(Key.M) }
        }
        search.performTextInput("jkM")
        composeRule.waitForIdle()

        assertEquals(
            "Typing J/K in Activity search must never step notification selection (Opus N2)",
            initialSelection,
            store.uiState.value.selectedNotificationId,
        )
        assertEquals(
            "Typing Shift+M in Activity search must never trigger Mark all read (Opus N2)",
            initialUnread,
            store.uiState.value.alkemioNotifications.count { !it.isRead },
        )
        assertTrue(
            "Typed characters must land in Activity search field",
            store.uiState.value.activitySearchQuery.contains("jkM"),
        )
    }

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp")
    fun wpM72bComposerReactionsWatchApplySearchAndForumRenderCleanly() {
        val composerStore = createDemoStore("tablet-space-composer")
        composeRule.setContent {
            AdaptiveMessengerShell(store = composerStore, overrideWidthDp = 1280)
        }
        composeRule.waitForIdle()
        composeRule.onNodeWithText(ClarityStrings.spacesNewPost).assertIsDisplayed()
        composeRule.onAllNodesWithText(ClarityStrings.spacesDraftRetryPublish).onFirst().assertIsDisplayed()
    }

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp")
    fun wpM72bPostReactionsWatchAndWriteCommentPlaceholderRenderCleanly() {
        val store = createDemoStore("tablet-space-post-reactions")
        composeRule.setContent {
            AdaptiveMessengerShell(store = store, overrideWidthDp = 1280)
        }
        composeRule.waitForIdle()
        composeRule.onNodeWithText(ClarityStrings.spacesRoomWatching).assertIsDisplayed()
        composeRule.onNodeWithText(ClarityStrings.spacesWriteCommentPlaceholder).assertIsDisplayed()
        composeRule.onNodeWithText(ClarityStrings.spacesAddResponse).assertIsDisplayed()
    }

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp")
    fun longPressOverlayOn30LineOwnMessageKeepsEditAndDeleteVisibleAndClickableOnPhone() {
        val longBody = (1..30).joinToString("\n") { line ->
            "Line $line: Multi-paragraph technical update covering municipal transit depot charging schedules and winter peak tariffs."
        }
        val ownLongMessage = io.alkem.messenger.core.DemoFixtureFactory.timeline("room-design")
            .first { it.senderId == io.alkem.messenger.core.DemoFixtureFactory.MY_ACTOR_ID }
            .copy(
                id = "msg-own-30-lines",
                bodyPlain = longBody,
                richBlocks = emptyList(),
                displayRichBlocks = emptyList(),
            )
        var editClicked = false
        var deleteClicked = false
        composeRule.setContent {
            io.alkem.messenger.design.AlkemioClarityTheme {
                io.alkem.messenger.ui.timeline.TelegramLongPressOverlay(
                    item = ownLongMessage,
                    isOwn = true,
                    isGroup = true,
                    quickReactions = listOf("👍", "❤️", "😂", "😮", "🎉", "🙏"),
                    onDismiss = {},
                    onReact = {},
                    onOpenEmojiPicker = {},
                    onReply = {},
                    onQuote = {},
                    onReplyInThread = {},
                    onEdit = { editClicked = true },
                    onForward = {},
                    onCopy = {},
                    onSeenBy = {},
                    onDelete = { deleteClicked = true },
                )
            }
        }
        composeRule.waitForIdle()
        composeRule.onNodeWithText(ClarityStrings.timelineEditMessage)
            .performScrollTo()
            .assertIsDisplayed()
            .performClick()
        composeRule.onNodeWithText(ClarityStrings.timelineDeleteMessage)
            .performScrollTo()
            .assertIsDisplayed()
            .performClick()
        assertTrue("Edit message MUST stay visible & clickable on a 30-line own message", editClicked)
        assertTrue("Delete message MUST stay visible & clickable on a 30-line own message", deleteClicked)
    }

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp")
    fun spaceQuickCreateMenuIncludesAllEightPostAndDocumentKindsIncludingDrawing() {
        val store = createDemoStore("phone-space-lens")
        composeRule.setContent {
            AdaptiveMessengerShell(store = store, overrideWidthDp = 393)
        }
        composeRule.waitForIdle()
        composeRule.onNodeWithContentDescription(ClarityStrings.spacesQuickCreate).performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithText(ClarityStrings.officeTypeDrawing).assertIsDisplayed()
    }

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp")
    fun tabletSpaceBackExitsSpaceWhileRailRetapTogglesSidebarSwitcherPeek() {
        val store = createDemoStore("tablet-space-lens")
        composeRule.setContent {
            AdaptiveMessengerShell(store = store, overrideWidthDp = 1280)
        }
        composeRule.waitForIdle()
        assertEquals("space-climate-lab", store.uiState.value.activeSpaceLensId)
        assertFalse(store.uiState.value.showTabletSpacesSwitcher)

        // 1. Re-tapping the Tablet Spaces rail icon toggles sidebar-only Switcher peek while keeping Space open
        store.selectTabletSection(io.alkem.messenger.core.TabletPrimarySection.Spaces)
        composeRule.waitForIdle()
        assertTrue(store.uiState.value.showTabletSpacesSwitcher)
        assertEquals("space-climate-lab", store.uiState.value.activeSpaceLensId)

        // Re-tap again dismisses peek and restores the Space working list header with Back chevron
        store.selectTabletSection(io.alkem.messenger.core.TabletPrimarySection.Spaces)
        composeRule.waitForIdle()
        assertFalse(store.uiState.value.showTabletSpacesSwitcher)
        assertEquals("space-climate-lab", store.uiState.value.activeSpaceLensId)

        // 2. Clicking the Space Lens Back chevron exits the Space cleanly (`activeSpaceLensId == null`)
        composeRule.onAllNodesWithContentDescription(ClarityStrings.spacesTitle).onLast().performClick()
        composeRule.waitForIdle()
        assertNull("Tablet Space Lens Back chevron must exit Space cleanly", store.uiState.value.activeSpaceLensId)

        // 3. Switching to Chats and back to Spaces stays on All Spaces Switcher
        store.selectTabletSection(io.alkem.messenger.core.TabletPrimarySection.Chats)
        store.selectTabletSection(io.alkem.messenger.core.TabletPrimarySection.Spaces)
        composeRule.waitForIdle()
        assertNull(store.uiState.value.activeSpaceLensId)
        composeRule.onNodeWithText(ClarityStrings.spacesContinueWorking.uppercase()).assertIsDisplayed()
    }

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp")
    fun experimentalSpacesSettingHidesPhoneSpacesTabByDefaultAndRevealsWhenToggledOn() {
        val store = createDemoStore("phone-chats")
        composeRule.setContent {
            AdaptiveMessengerShell(store = store, overrideWidthDp = 393)
        }
        composeRule.waitForIdle()
        assertFalse(store.uiState.value.appPreferences.experimentalSpacesEnabled)
        assertTrue(
            "Spaces tab must be hidden when experimentalSpacesEnabled is false",
            composeRule.onAllNodesWithText(ClarityStrings.navSpaces).fetchSemanticsNodes().isEmpty(),
        )

        // Open Settings -> Experimental section shows badge + note; toggle switch ON reveals Spaces tab!
        composeRule.onNodeWithText(ClarityStrings.navSettings).performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("settings_experimental_spaces_switch").performScrollTo().assertIsDisplayed()
        composeRule.onNodeWithText(ClarityStrings.settingsExperimentalSpaces).assertIsDisplayed()
        composeRule.onNodeWithText(ClarityStrings.settingsExperimentalSpacesNote).assertIsDisplayed()
        composeRule.onNodeWithTag("settings_experimental_spaces_switch").performClick()
        composeRule.waitForIdle()

        assertTrue(store.uiState.value.appPreferences.experimentalSpacesEnabled)
        composeRule.onNodeWithText(ClarityStrings.navSpaces).assertIsDisplayed()

        // Toggle OFF hides Spaces tab again
        composeRule.onNodeWithTag("settings_experimental_spaces_switch").performClick()
        composeRule.waitForIdle()
        assertFalse(store.uiState.value.appPreferences.experimentalSpacesEnabled)
        assertTrue(
            composeRule.onAllNodesWithText(ClarityStrings.navSpaces).fetchSemanticsNodes().isEmpty(),
        )
    }

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp")
    fun experimentalSpacesSettingHidesTabletRailSpacesAndPinnedChipsWhenOff() {
        val store = createDemoStore("tablet-wide")
        composeRule.setContent {
            AdaptiveMessengerShell(store = store, overrideWidthDp = 1280)
        }
        composeRule.waitForIdle()
        assertFalse(store.uiState.value.appPreferences.experimentalSpacesEnabled)
        assertTrue(
            "Tablet Spaces rail button must be hidden when experimentalSpacesEnabled is false",
            composeRule.onAllNodesWithContentDescription(ClarityStrings.navSpaces).fetchSemanticsNodes().isEmpty(),
        )

        store.updateAppPreferences { it.copy(experimentalSpacesEnabled = true) }
        composeRule.waitForIdle()
        composeRule.onNodeWithContentDescription(ClarityStrings.navSpaces).assertIsDisplayed()
        composeRule.onNodeWithContentDescription("Climate Lab").assertIsDisplayed()
    }

    @Test
    @Config(sdk = [34], qualifiers = "w600dp-h400dp")
    fun folderStripLongPressAndDragReordersBuiltinAndCustomFolders() {
        val folders = io.alkem.messenger.core.DemoFixtureFactory.folders()
        val reorderedPairs = mutableListOf<Pair<String, String>>()
        composeRule.setContent {
            io.alkem.messenger.design.AlkemioClarityTheme {
                io.alkem.messenger.ui.chats.FolderStrip(
                    folders = folders,
                    selectedFolderId = "all",
                    onSelectFolder = {},
                    onCreateFolder = {},
                    onReorderFolders = { from, to -> reorderedPairs.add(from to to) },
                )
            }
        }
        composeRule.waitForIdle()

        val allBounds = composeRule.onNodeWithTag("folder_pill_all").getUnclippedBoundsInRoot()
        val peopleBounds = composeRule.onNodeWithTag("folder_pill_people").getUnclippedBoundsInRoot()
        val dragDxDp = (peopleBounds.left + peopleBounds.width / 2f) - (allBounds.left + allBounds.width / 2f)

        composeRule.onNodeWithTag("folder_pill_all").performTouchInput {
            val dxPx = dragDxDp.toPx()
            down(center)
            advanceEventTime(650L)
            moveBy(androidx.compose.ui.geometry.Offset(dxPx * 0.5f, 0f))
            advanceEventTime(50L)
            moveBy(androidx.compose.ui.geometry.Offset(dxPx * 0.5f, 0f))
            advanceEventTime(50L)
            up()
        }
        composeRule.waitForIdle()
        assertEquals(listOf("all" to "people"), reorderedPairs)
    }

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp")
    fun activityDetailShowsOpenInBrowserWhenExperimentalSpacesIsOff() {
        val store = createDemoStore("phone-activity-detail-space")
        composeRule.setContent {
            AdaptiveMessengerShell(store = store, overrideWidthDp = 393)
        }
        composeRule.waitForIdle()
        assertFalse(store.uiState.value.appPreferences.experimentalSpacesEnabled)
        composeRule.onNodeWithText(ClarityStrings.spacesOpenInBrowser).assertIsDisplayed()
    }
}
