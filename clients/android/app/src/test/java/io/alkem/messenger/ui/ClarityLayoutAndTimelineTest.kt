package io.alkem.messenger.ui

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import io.alkem.messenger.core.AppConnectionConfig
import io.alkem.messenger.core.DemoFixtureFactory
import io.alkem.messenger.core.InspectorMode
import io.alkem.messenger.core.MobileRootTab
import io.alkem.messenger.core.reorderFolderIds
import io.alkem.messenger.design.ClarityPalette
import io.alkem.messenger.ui.timeline.groupTimelineIntoTurns
import io.alkem.messenger.ui.timeline.isMessageReadByPeer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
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

        // demo-m1 (Marcus), demo-m2 (Sofia), [demo-m3 + demo-m4] (Elena own burst), demo-m5 (Priya)
        assertEquals(4, turns.size)
        assertFalse(turns[0].isOwn)
        assertTrue(turns[0].startsNewDay)
        assertFalse(turns[1].isOwn)
        assertTrue(turns[2].isOwn)
        assertEquals(2, turns[2].items.size)
        assertEquals(listOf("demo-m3", "demo-m4"), turns[2].items.map { it.id })
        assertFalse(turns[3].isOwn)
    }

    @Test
    fun peerReadReceiptCheckmarkStrictlyUsesLocalPeerReadTimestamp() {
        val room = DemoFixtureFactory.rooms().first { it.id == "room-design" }
        val items = DemoFixtureFactory.timeline("room-design")
        val ownBurstEnd = items.first { it.id == "demo-m4" }

        assertTrue(isMessageReadByPeer(room, ownBurstEnd))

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
    fun unreadDividerSplitsTurnsAndMentionQueryParsesCleanly() {
        val items = DemoFixtureFactory.timeline("room-design")
        val turns = groupTimelineIntoTurns(
            items = items,
            myActorId = DemoFixtureFactory.MY_ACTOR_ID,
            fullyReadEventId = "demo-m4",
            fullyReadUpToTsMs = null,
        )
        assertTrue("Expected unread divider on first peer turn after demo-m4", turns.last().startsUnreadDivider)
        assertFalse(turns.first().startsUnreadDivider)

        assertEquals(4 to "sof", io.alkem.messenger.core.extractTrailingMentionQuery("Hey @sof"))
        assertNull(io.alkem.messenger.core.extractTrailingMentionQuery("user@alkem.io"))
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
    }
}
