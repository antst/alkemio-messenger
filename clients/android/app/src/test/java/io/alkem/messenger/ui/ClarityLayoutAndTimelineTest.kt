package io.alkem.messenger.ui

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.unit.dp
import io.alkem.messenger.core.AppConnectionConfig
import io.alkem.messenger.core.DemoFixtureFactory
import io.alkem.messenger.core.InspectorMode
import io.alkem.messenger.core.MobileRootTab
import io.alkem.messenger.core.containsMentionToken
import io.alkem.messenger.core.displayBodyPlain
import io.alkem.messenger.core.reorderFolderIds
import io.alkem.messenger.design.ClarityPalette
import io.alkem.messenger.design.ClarityTypeScale
import io.alkem.messenger.ui.timeline.groupTimelineIntoTurns
import io.alkem.messenger.ui.timeline.isMessageReadByPeer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.alkemio_ffi.FfiInlineSpan
import uniffi.alkemio_ffi.FfiRichBlock
import uniffi.alkemio_ffi.FfiSendState

class ClarityLayoutAndTimelineTest {

    @Test
    fun adaptiveBreakpointsAndClarity4816TokensMatchLockedSpec() {
        val compact = ClarityBreakpoint.fromWidthDp(412)
        assertEquals(ClarityBreakpoint.Compact, compact)
        assertTrue(compact.isCompact)
        assertEquals(0.dp, compact.railWidth)
        assertEquals(72.dp, compact.chatRowHeight)
        assertEquals(52.dp, compact.chatRowAvatarSize)
        assertEquals(10.dp, compact.timelineBurstGap)
        assertEquals(20.dp, compact.timelineTurnGap)
        assertEquals(10.dp, compact.timelineOwnPanelPadding)

        val medium = ClarityBreakpoint.fromWidthDp(840)
        assertEquals(ClarityBreakpoint.Medium, medium)
        assertEquals(64.dp, medium.railWidth)
        assertTrue(medium.usesSlideOverInspector)
        assertFalse(medium.usesDockedInspector)
        assertEquals(8.dp, medium.timelineBurstGap)
        assertEquals(16.dp, medium.timelineTurnGap)

        val wide = ClarityBreakpoint.fromWidthDp(1280)
        assertEquals(ClarityBreakpoint.Wide, wide)
        assertEquals(64.dp, wide.railWidth)
        assertFalse(wide.usesSlideOverInspector)
        assertTrue(wide.usesDockedInspector)

        // ADR-0016 master-detail Activity threshold (>= 840 dp)
        assertFalse(compact.usesMasterDetailActivity(412.dp))
        assertFalse(medium.usesMasterDetailActivity(720.dp))
        assertTrue(medium.usesMasterDetailActivity(840.dp))
        assertTrue(wide.usesMasterDetailActivity(1280.dp))
    }

    @Test
    fun surfaceOwnColorsMatchFinalWhisperSubtleTokens() {
        assertEquals(Color(0xFFF6F9FA), ClarityPalette.Light.surfaceOwn)
        assertEquals(Color(0xFF1F2327), ClarityPalette.Dark.surfaceOwn)
        assertEquals(Color(0xFFF1F6F7), ClarityPalette.HighContrastLight.surfaceOwn)
        assertEquals(Color(0xFF191D21), ClarityPalette.HighContrastDark.surfaceOwn)
    }

    @Test
    fun timelineGroupsConsecutiveOwnBurstIntoSingleSeamlessTurn() {
        val items = DemoFixtureFactory.timeline("room-design")
        val turns = groupTimelineIntoTurns(items, DemoFixtureFactory.MY_ACTOR_ID)

        // demo-m1 (Marcus), demo-m2 (Sofia), [demo-m3 + demo-m4] (Elena own burst), demo-m5 (Priya), demo-m6 (Elena unread own)
        assertEquals(5, turns.size)
        assertFalse(turns[0].isOwn)
        assertTrue(turns[0].startsNewDay)
        assertFalse(turns[1].isOwn)
        assertTrue(turns[2].isOwn)
        assertEquals(2, turns[2].items.size)
        assertEquals(listOf("demo-m3", "demo-m4"), turns[2].items.map { it.id })
        assertFalse(turns[3].isOwn)
        assertTrue(turns[4].isOwn)
        assertEquals(listOf("demo-m6"), turns[4].items.map { it.id })
    }

    @Test
    fun peerReadReceiptCheckmarkStrictlyUsesLocalPeerReadTimestamp() {
        val room = DemoFixtureFactory.rooms().first { it.id == "room-design" }
        val items = DemoFixtureFactory.timeline("room-design")
        val ownBurstEnd = items.first { it.id == "demo-m4" }
        val ownUnreadSent = items.first { it.id == "demo-m6" }

        assertTrue(isMessageReadByPeer(room, ownBurstEnd))
        assertFalse(isMessageReadByPeer(room, ownUnreadSent))

        val unreadFutureMsg = ownBurstEnd.copy(
            id = "demo-future",
            matrixEventId = "\$demo-future",
            timestampMs = (room.peerReadUpToTsMs ?: 0L) + 10_000L,
        )
        assertFalse(isMessageReadByPeer(room, unreadFutureMsg))

        val localEcho = ownBurstEnd.copy(sendState = FfiSendState.LOCAL_ECHO)
        assertFalse(isMessageReadByPeer(room, localEcho))

        // peerReadEventId match triggers teal checkmark even without peerReadUpToTsMs
        val idOnlyRoom = room.copy(peerReadUpToTsMs = null, peerReadEventId = ownBurstEnd.matrixEventId)
        assertTrue(isMessageReadByPeer(idOnlyRoom, ownBurstEnd))
    }

    @Test
    fun unreadDividerSplitsTurnsAndMentionBoundariesAreExact() {
        val items = DemoFixtureFactory.timeline("room-design")
        val turns = groupTimelineIntoTurns(
            items = items,
            myActorId = DemoFixtureFactory.MY_ACTOR_ID,
            fullyReadEventId = "demo-m4",
            fullyReadUpToTsMs = null,
        )
        assertTrue("Expected unread divider on first peer turn (demo-m5) after demo-m4", turns[3].startsUnreadDivider)
        assertFalse(turns.first().startsUnreadDivider)
        assertFalse(turns.last().startsUnreadDivider)

        assertEquals(4 to "sof", io.alkem.messenger.core.extractTrailingMentionQuery("Hey @sof"))
        assertNull(io.alkem.messenger.core.extractTrailingMentionQuery("user@example.org"))

        // Exact token boundary checks: @Ann must NOT match @Anna or mail@ann.example.org
        assertTrue(containsMentionToken("Hey @Ann, welcome!", "@Ann"))
        assertFalse(containsMentionToken("Hey @Anna, welcome!", "@Ann"))
        assertFalse(containsMentionToken("Email mail@ann.example.org today", "@Ann"))
        assertTrue(containsMentionToken("Ping @everyone now", "@everyone"))
        assertFalse(containsMentionToken("Not @everyoneelse", "@everyone"))
    }

    @Test
    fun displayBodyPlainStripsLeadingQuoteAndTypographyPreservesFullLineHeight() {
        val sample = DemoFixtureFactory.timeline("room-design").first().copy(
            bodyPlain = "> Quoted snippet\n\nActual reply text",
            displayRichBlocks = listOf(
                FfiRichBlock.Paragraph(listOf(FfiInlineSpan.Text("Actual reply text"))),
            ),
        )
        assertEquals("Actual reply text", sample.displayBodyPlain())

        // Typography LineHeightStyle must never trim line boxes
        val mobileBodyStyle = ClarityTypeScale.Mobile.body.lineHeightStyle
        assertEquals(LineHeightStyle.Alignment.Center, mobileBodyStyle?.alignment)
        assertEquals(LineHeightStyle.Trim.None, mobileBodyStyle?.trim)

        // Demo fixtures use example.org rather than alkem.io
        assertTrue(DemoFixtureFactory.rooms().all { it.matrixRoomId.endsWith(":example.org") })
        assertTrue(DemoFixtureFactory.roomMembers().all { it.matrixUserId.endsWith(":example.org") })
        assertTrue(DemoFixtureFactory.notifications().all { it.browserUrl?.contains("example.org") == true })
    }

    @Test
    fun connectionConfigValidationAndResolution() {
        assertTrue(AppConnectionConfig.isValidHttpsServerUrl("https://alkem.io"))
        assertTrue(AppConnectionConfig.isValidHttpsServerUrl("https://dev.alkem.io"))
        assertFalse(AppConnectionConfig.isValidHttpsServerUrl("http://alkem.io"))
        assertFalse(AppConnectionConfig.isValidHttpsServerUrl("not a url"))

        val existing = AppConnectionConfig(
            homeserverUrl = "https://alkem.io",
            graphqlUrl = "https://custom-gql.alkem.io/graphql",
            serverName = "custom.alkem.io",
        )
        // Same server preserves custom graphqlUrl & serverName
        assertEquals(existing, AppConnectionConfig.resolve("https://alkem.io/", existing))

        // Different server derives clean new endpoints
        val switched = AppConnectionConfig.resolve("https://staging.alkem.io/", existing)
        assertEquals("https://staging.alkem.io", switched.homeserverUrl)
        assertEquals("https://staging.alkem.io/graphql", switched.graphqlUrl)
        assertEquals("staging.alkem.io", switched.serverName)
    }

    @Test
    fun folderReorderHelperAndDemoScenesWorkCleanly() {
        val initial = listOf("all", "unread", "people", "groups", "folder-work")
        assertNull(reorderFolderIds(initial, "all", "all"))
        assertEquals(
            listOf("unread", "all", "people", "groups", "folder-work"),
            reorderFolderIds(initial, "unread", "all"),
        )

        val phoneActivity = DemoFixtureFactory.buildDemoState("phone-activity")
        assertEquals(MobileRootTab.Activity, phoneActivity.activeCompactTab)
        assertTrue(phoneActivity.alkemioNotifications.isNotEmpty())

        val tabletWide = DemoFixtureFactory.buildDemoState("tablet-wide")
        assertEquals(InspectorMode.RoomInfo, tabletWide.inspectorMode)
        assertNotNull(tabletWide.selectedRoom)
        assertTrue(tabletWide.timeline.isNotEmpty())

        val tabletActivityEmpty = DemoFixtureFactory.buildDemoState("tablet-activity-empty")
        assertTrue(tabletActivityEmpty.showTabletActivityFeed)
        assertNull(tabletActivityEmpty.selectedNotificationId)
        assertEquals("room-design", tabletActivityEmpty.selectedRoomId)

        val tabletActivityDetail = DemoFixtureFactory.buildDemoState("tablet-activity-detail-memo")
        assertTrue(tabletActivityDetail.showTabletActivityFeed)
        assertEquals(DemoFixtureFactory.DEMO_NOTIF_1_ID, tabletActivityDetail.selectedNotificationId)
        assertNotNull(tabletActivityDetail.selectedNotification)

        val phoneActivityDetail = DemoFixtureFactory.buildDemoState("phone-activity-detail-space")
        assertEquals(MobileRootTab.Activity, phoneActivityDetail.activeCompactTab)
        assertEquals(DemoFixtureFactory.DEMO_NOTIF_3_ID, phoneActivityDetail.selectedNotificationId)
        assertNotNull(phoneActivityDetail.selectedNotification)

        // Safe http/https URL scheme validation for Copy Link / Browser open
        assertTrue(io.alkem.messenger.ui.activity.isSafeHttpUrl("https://alkem.io/spaces/climate-lab"))
        assertTrue(io.alkem.messenger.ui.activity.isSafeHttpUrl("http://example.org/doc/1"))
        assertFalse(io.alkem.messenger.ui.activity.isSafeHttpUrl("javascript:alert(1)"))
        assertFalse(io.alkem.messenger.ui.activity.isSafeHttpUrl("file:///etc/passwd"))
        assertFalse(io.alkem.messenger.ui.activity.isSafeHttpUrl("intent://open"))
        assertFalse(io.alkem.messenger.ui.activity.isSafeHttpUrl(""))
        assertFalse(io.alkem.messenger.ui.activity.isSafeHttpUrl(null))
    }
}
