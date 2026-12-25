package io.alkem.messenger.ui.call

import android.content.Context
import android.view.accessibility.AccessibilityManager
import androidx.activity.compose.BackHandler
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import io.alkem.messenger.core.ActiveCallState
import io.alkem.messenger.core.IncomingCallRing
import io.alkem.messenger.core.UserFacingError
import io.alkem.messenger.core.displayBodyPlain
import io.alkem.messenger.design.ClarityAvatar
import io.alkem.messenger.design.ClarityColors
import io.alkem.messenger.design.ClarityCountBadge
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityProseKeyboardOptions
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.design.formatMessageTime
import io.alkem.messenger.platform.CallAudioRoute
import io.alkem.messenger.platform.CallContractHelpers
import io.alkem.messenger.platform.CallParticipantSnapshot
import io.livekit.android.renderer.SurfaceViewRenderer
import kotlinx.coroutines.delay
import uniffi.alkemio_ffi.FfiCallConnectionState
import uniffi.alkemio_ffi.FfiCallLayoutMode
import uniffi.alkemio_ffi.FfiTimelineItem

/**
 * Floating Incoming Call ring card (Accept / Video / Decline).
 */
@Composable
fun IncomingCallBanner(
    ring: IncomingCallRing,
    onAcceptAudio: () -> Unit,
    onAcceptVideo: () -> Unit,
    onDecline: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val shape = RoundedCornerShape(ClarityRadius.r14.dp)

    Column(
        verticalArrangement = Arrangement.spacedBy(12.dp),
        modifier = modifier
            .statusBarsPadding()
            .padding(horizontal = ClaritySpace.s16.dp, vertical = ClaritySpace.s12.dp)
            .widthIn(max = 460.dp)
            .fillMaxWidth()
            .clip(shape)
            .background(colors.surfaceOverlay)
            .border(1.dp, colors.accent.copy(alpha = 0.45f), shape)
            .padding(ClaritySpace.s16.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            ClarityAvatar(
                monogram = UserFacingError.participantInitials(ring.callerName),
                colorIndex = ring.callerAvatarColorIndex,
                size = 44.dp,
                presenceBorderColor = colors.surfaceOverlay,
            )
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = ring.roomTitle,
                    style = type.rowTitle,
                    color = colors.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                val subtitle = if (ring.roomTitle.equals(ring.callerName, ignoreCase = true)) {
                    if (ring.isVideo) "Incoming video call" else "Incoming voice call"
                } else {
                    val kind = if (ring.isVideo) "video call" else "voice call"
                    "${ring.callerName} · Incoming $kind"
                }
                Text(
                    text = subtitle,
                    style = type.secondary,
                    color = colors.textSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }

        Row(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            val declineBg = Color(ClarityColors.Light.danger)
            val acceptBg = if (colors.isDark) colors.success else Color(ClarityColors.HighContrastLight.success)

            // Decline button (WCAG-AA >= 4.9:1 with white ink in both Light & Dark)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.Center,
                modifier = Modifier
                    .weight(1f)
                    .height(44.dp)
                    .clip(CircleShape)
                    .background(declineBg)
                    .clickable(onClick = onDecline),
            ) {
                ClarityIconView(icon = ClarityIcon.CallPhoneOff, size = 16.dp, tint = Color.White)
                Spacer(Modifier.width(6.dp))
                Text(
                    text = ClarityStrings.callsDecline,
                    style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold),
                    color = Color.White,
                )
            }

            // Accept (audio) button (WCAG-AA >= 5.3:1 Light / 8.0:1 Dark)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.Center,
                modifier = Modifier
                    .weight(1f)
                    .height(44.dp)
                    .clip(CircleShape)
                    .background(acceptBg)
                    .clickable(onClick = onAcceptAudio),
            ) {
                ClarityIconView(icon = ClarityIcon.CallPhone, size = 16.dp, tint = colors.textOnAccent)
                Spacer(Modifier.width(6.dp))
                Text(
                    text = ClarityStrings.callsAccept,
                    style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.textOnAccent,
                )
            }

            if (ring.isVideo) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.Center,
                    modifier = Modifier
                        .weight(1f)
                        .height(44.dp)
                        .clip(CircleShape)
                        .background(colors.accent)
                        .clickable(onClick = onAcceptVideo),
                ) {
                    ClarityIconView(icon = ClarityIcon.CallVideo, size = 16.dp, tint = colors.textOnAccent)
                    Spacer(Modifier.width(6.dp))
                    Text(
                        text = ClarityStrings.callsAcceptVideo,
                        style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.textOnAccent,
                    )
                }
            }
        }
    }
}

/**
 * Docked active-call banner placed inside the workspace layout column so it cleanly pushes the
 * chat header and timeline down with zero overlap (`FfiCallSurfaceMode.MINIMIZED_CARD`).
 */
@Composable
fun MinimizedCallBubble(
    call: ActiveCallState,
    onExpand: () -> Unit,
    onToggleMic: () -> Unit,
    onLeave: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val elapsedSecs = rememberElapsedCallSeconds(call)
    val leaveDangerBg = Color(ClarityColors.Light.danger)

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        modifier = modifier
            .fillMaxWidth()
            .background(colors.surfaceStage)
            .clickable(onClick = onExpand)
            .padding(horizontal = ClaritySpace.s16.dp, vertical = 8.dp),
    ) {
        Box(
            modifier = Modifier
                .size(9.dp)
                .clip(CircleShape)
                .background(colors.success),
        )
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = call.roomTitle,
                style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                color = Color.White,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = when (call.connectionState) {
                    FfiCallConnectionState.CONNECTING -> "Connecting…"
                    FfiCallConnectionState.RECONNECTING -> "Reconnecting…"
                    else -> "${CallContractHelpers.formatCallElapsedDuration(elapsedSecs)} · ${ClarityStrings.callsExpandStage}"
                },
                style = type.badge,
                color = Color.White.copy(alpha = 0.82f),
                maxLines = 1,
            )
        }

        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(38.dp)
                .clip(CircleShape)
                .background(if (call.isMicEnabled) Color.White.copy(alpha = 0.14f) else leaveDangerBg)
                .clickable(onClick = onToggleMic)
                .semantics {
                    contentDescription = if (call.isMicEnabled) ClarityStrings.callsMuteMic else ClarityStrings.callsUnmuteMic
                },
        ) {
            ClarityIconView(
                icon = if (call.isMicEnabled) ClarityIcon.ComposerMic else ClarityIcon.ComposerMicOff,
                size = 16.dp,
                tint = Color.White,
            )
        }

        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(38.dp)
                .clip(CircleShape)
                .background(leaveDangerBg)
                .clickable(onClick = onLeave)
                .semantics { contentDescription = ClarityStrings.callsLeave },
        ) {
            ClarityIconView(
                icon = ClarityIcon.CallPhoneOff,
                size = 16.dp,
                tint = Color.White,
            )
        }
    }
}

/**
 * Full-screen Clarity Call Stage (`FfiCallSurfaceMode.STAGE`) supporting:
 * - Equal-tile participant grid AND Share Focus (screen-share stage + horizontal filmstrip)
 * - Auto-hiding HUD (auto-hide disabled whenever TalkBack / TouchExploration or route sheet is active)
 * - Camera video tiles via LiveKit `SurfaceViewRenderer`, local camera flip, mic, audio route picker,
 *   `MediaProjection` screen share, minimize to chat, and Leave.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CallStageScreen(
    call: ActiveCallState,
    isDemoMode: Boolean,
    mediaPathCache: Map<String, String>,
    isWideTablet: Boolean = false,
    isCallChatVisible: Boolean = false,
    callRoomTimeline: List<FfiTimelineItem> = emptyList(),
    callRoomUnreadCount: Int = 0,
    callChatComposerText: String = "",
    isSendingCallChatMessage: Boolean = false,
    myActorId: String? = null,
    onToggleCallChat: () -> Unit = {},
    onCallChatComposerTextChanged: (String) -> Unit = {},
    onSendCallChatMessage: () -> Unit = {},
    onMinimize: () -> Unit,
    onToggleMic: () -> Unit,
    onToggleCamera: () -> Unit,
    onFlipCamera: () -> Unit,
    onSelectAudioRoute: (CallAudioRoute) -> Unit,
    onToggleScreenShare: () -> Unit,
    onSetLayoutMode: (FfiCallLayoutMode) -> Unit,
    onLeave: () -> Unit,
    onAttachVideoRenderer: (participantId: String, isScreenShare: Boolean, renderer: Any) -> Unit,
    onDetachVideoRenderer: (participantId: String, isScreenShare: Boolean, renderer: Any) -> Unit,
    onDetachAndReleaseVideoRenderer: (participantId: String, isScreenShare: Boolean, renderer: Any) -> Unit,
    modifier: Modifier = Modifier,
) {
    BackHandler(onBack = {
        if (isCallChatVisible) {
            onToggleCallChat()
        } else {
            onMinimize()
        }
    })

    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val context = LocalContext.current
    val elapsedSecs = rememberElapsedCallSeconds(call)

    val touchExplorationActive = remember(context) {
        val am = context.getSystemService(Context.ACCESSIBILITY_SERVICE) as? AccessibilityManager
        am?.isTouchExplorationEnabled == true
    }

    var hudVisible by remember { mutableStateOf(true) }
    var hudInteractionNonce by remember { mutableLongStateOf(0L) }
    var showAudioRouteSheet by remember { mutableStateOf(false) }

    val keepHudPinned = touchExplorationActive ||
        showAudioRouteSheet ||
        isCallChatVisible ||
        isDemoMode ||
        call.connectionState != FfiCallConnectionState.CONNECTED

    LaunchedEffect(hudVisible, hudInteractionNonce, keepHudPinned) {
        if (hudVisible && !keepHudPinned) {
            delay(4000L)
            hudVisible = false
        }
    }

    val activeSharer = call.participants.firstOrNull { it.hasScreenShare }
    val activeShareTitle = call.sharingSourceTitle
        ?: activeSharer?.let { sharer ->
            if (sharer.isLocal) {
                "Your screen"
            } else {
                ClarityStrings.callsScreenShareTile.replace("{name}", sharer.displayName)
            }
        }
    val effectiveLayout = if (activeSharer != null && call.layoutMode == FfiCallLayoutMode.SHARE_FOCUS) {
        FfiCallLayoutMode.SHARE_FOCUS
    } else {
        call.layoutMode
    }

    Row(
        modifier = modifier
            .fillMaxSize()
            .background(colors.surfaceStage),
    ) {
        Box(
            modifier = Modifier
                .weight(1f)
                .fillMaxHeight()
                .pointerInput(Unit) {
                    detectTapGestures(
                        onTap = {
                            hudVisible = !hudVisible
                            hudInteractionNonce += 1L
                        },
                    )
                },
        ) {
            // Primary Call Stage Canvas (Grid or Share Focus)
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .statusBarsPadding()
                    .navigationBarsPadding()
                    .padding(
                        top = 72.dp,
                        bottom = 104.dp,
                        start = ClaritySpace.s12.dp,
                        end = ClaritySpace.s12.dp,
                    ),
            ) {
                if (effectiveLayout == FfiCallLayoutMode.SHARE_FOCUS && activeSharer != null) {
                    ScreenShareHeroCanvas(
                        sharer = activeSharer,
                        shareTitle = activeShareTitle ?: "${activeSharer.displayName}'s screen",
                        isDemoMode = isDemoMode,
                        onAttachVideoRenderer = onAttachVideoRenderer,
                        onDetachVideoRenderer = onDetachVideoRenderer,
                        onDetachAndReleaseVideoRenderer = onDetachAndReleaseVideoRenderer,
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxWidth(),
                    )
                    Spacer(Modifier.height(10.dp))
                    LazyRow(
                        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(108.dp),
                    ) {
                        items(call.participants, key = { it.id }) { participant ->
                            ParticipantStageTile(
                                participant = participant,
                                avatarPath = participant.avatarMxc?.let { mediaPathCache[it] },
                                isDemoMode = isDemoMode,
                                compact = true,
                                onAttachVideoRenderer = onAttachVideoRenderer,
                                onDetachVideoRenderer = onDetachVideoRenderer,
                                onDetachAndReleaseVideoRenderer = onDetachAndReleaseVideoRenderer,
                                modifier = Modifier
                                    .width(136.dp)
                                    .height(108.dp),
                            )
                        }
                    }
                } else {
                    val columns = CallContractHelpers.computeCallGridColumns(
                        participantCount = call.participants.size.coerceAtLeast(1),
                        layoutMode = effectiveLayout,
                    )
                    LazyVerticalGrid(
                        columns = GridCells.Fixed(columns),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterVertically),
                        contentPadding = PaddingValues(vertical = 4.dp),
                        modifier = Modifier.fillMaxSize(),
                    ) {
                        // Never hide an active remote or local screen share when user manually selects Grid mode
                        if (activeSharer != null) {
                            item(
                                key = "screen-share-tile-${activeSharer.id}",
                                span = { GridItemSpan(maxLineSpan) },
                            ) {
                                ScreenShareHeroCanvas(
                                    sharer = activeSharer,
                                    shareTitle = activeShareTitle ?: "${activeSharer.displayName}'s screen",
                                    isDemoMode = isDemoMode,
                                    onAttachVideoRenderer = onAttachVideoRenderer,
                                    onDetachVideoRenderer = onDetachVideoRenderer,
                                    onDetachAndReleaseVideoRenderer = onDetachAndReleaseVideoRenderer,
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .aspectRatio(16f / 9f)
                                        .clickable {
                                            hudInteractionNonce += 1L
                                            onSetLayoutMode(FfiCallLayoutMode.SHARE_FOCUS)
                                        },
                                )
                            }
                        }
                        items(call.participants, key = { it.id }) { participant ->
                            ParticipantStageTile(
                                participant = participant,
                                avatarPath = participant.avatarMxc?.let { mediaPathCache[it] },
                                isDemoMode = isDemoMode,
                                compact = false,
                                onAttachVideoRenderer = onAttachVideoRenderer,
                                onDetachVideoRenderer = onDetachVideoRenderer,
                                onDetachAndReleaseVideoRenderer = onDetachAndReleaseVideoRenderer,
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .aspectRatio(if (columns == 1) 0.85f else 0.92f),
                            )
                        }
                    }
                }
            }

        // Top Translucent HUD Bar
        androidx.compose.animation.AnimatedVisibility(
            visible = hudVisible || keepHudPinned,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier.align(Alignment.TopCenter),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .background(colors.surfaceHud)
                    .statusBarsPadding()
                    .padding(horizontal = ClaritySpace.s12.dp, vertical = 10.dp),
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(Color.White.copy(alpha = 0.12f))
                        .clickable(onClick = onMinimize)
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ActionChevronLeft,
                        size = 16.dp,
                        tint = Color.White,
                    )
                    Text(
                        text = ClarityStrings.callsBackToChat,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = Color.White,
                    )
                }

                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = call.roomTitle,
                        style = type.rowTitle,
                        color = Color.White,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    val subtitle = when (call.connectionState) {
                        FfiCallConnectionState.CONNECTING -> "Connecting…"
                        FfiCallConnectionState.RECONNECTING -> ClarityStrings.callsInterrupted
                        FfiCallConnectionState.FAILED -> call.errorMessage ?: ClarityStrings.callsJoinFailed
                        else -> "${CallContractHelpers.formatCallElapsedDuration(elapsedSecs)} · ${call.participants.size} ${ClarityStrings.callsParticipants.lowercase()}"
                    }
                    Text(
                        text = subtitle,
                        style = type.caption,
                        color = Color.White.copy(alpha = 0.8f),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }

                if (activeSharer != null) {
                    val isShareFocus = effectiveLayout == FfiCallLayoutMode.SHARE_FOCUS
                    Text(
                        text = if (isShareFocus) ClarityStrings.callsLayoutGrid else ClarityStrings.callsLayoutShareFocus,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = Color.White,
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(Color.White.copy(alpha = 0.14f))
                            .clickable {
                                hudInteractionNonce += 1L
                                onSetLayoutMode(
                                    if (isShareFocus) FfiCallLayoutMode.GRID else FfiCallLayoutMode.SHARE_FOCUS,
                                )
                            }
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                    )
                }

                // In-call Chat toggle button (opens right column on tablets, modal sheet on phones)
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(if (isCallChatVisible) colors.accent else Color.White.copy(alpha = 0.14f))
                        .clickable {
                            hudInteractionNonce += 1L
                            onToggleCallChat()
                        }
                        .semantics {
                            contentDescription = if (isCallChatVisible) {
                                ClarityStrings.callsHideChat
                            } else {
                                ClarityStrings.callsShowChat
                            }
                            selected = isCallChatVisible
                        }
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.CallChat,
                        size = 15.dp,
                        tint = if (isCallChatVisible) colors.textOnAccent else Color.White,
                    )
                    Text(
                        text = ClarityStrings.callsChat,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = if (isCallChatVisible) colors.textOnAccent else Color.White,
                    )
                    if (!isCallChatVisible && callRoomUnreadCount > 0) {
                        ClarityCountBadge(count = callRoomUnreadCount)
                    }
                }
            }
        }

        // Bottom Translucent Control Dock
        androidx.compose.animation.AnimatedVisibility(
            visible = hudVisible || keepHudPinned,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier.align(Alignment.BottomCenter),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier
                    .navigationBarsPadding()
                    .padding(horizontal = ClaritySpace.s16.dp, vertical = ClaritySpace.s16.dp)
                    .clip(RoundedCornerShape(28.dp))
                    .background(colors.surfaceHud)
                    .border(1.dp, Color.White.copy(alpha = 0.14f), RoundedCornerShape(28.dp))
                    .padding(horizontal = 14.dp, vertical = 10.dp),
            ) {
                CallDockButton(
                    icon = if (call.isMicEnabled) ClarityIcon.ComposerMic else ClarityIcon.ComposerMicOff,
                    contentDescription = if (call.isMicEnabled) ClarityStrings.callsMuteMic else ClarityStrings.callsUnmuteMic,
                    backgroundColor = if (call.isMicEnabled) Color.White.copy(alpha = 0.16f) else Color.White,
                    iconTint = if (call.isMicEnabled) Color.White else colors.surfaceStage,
                    onClick = {
                        hudInteractionNonce += 1L
                        onToggleMic()
                    },
                )

                CallDockButton(
                    icon = if (call.isCameraEnabled) ClarityIcon.CallVideo else ClarityIcon.CallVideoOff,
                    contentDescription = if (call.isCameraEnabled) ClarityStrings.callsCameraOff else ClarityStrings.callsCameraOn,
                    backgroundColor = if (call.isCameraEnabled) colors.accent else Color.White.copy(alpha = 0.16f),
                    iconTint = if (call.isCameraEnabled) colors.textOnAccent else Color.White,
                    onClick = {
                        hudInteractionNonce += 1L
                        onToggleCamera()
                    },
                )

                if (call.isCameraEnabled) {
                    CallDockButton(
                        icon = ClarityIcon.StatusRefresh,
                        contentDescription = "Flip camera",
                        backgroundColor = Color.White.copy(alpha = 0.16f),
                        iconTint = Color.White,
                        onClick = {
                            hudInteractionNonce += 1L
                            onFlipCamera()
                        },
                    )
                }

                CallDockButton(
                    icon = ClarityIcon.CallSpeaker,
                    contentDescription = ClarityStrings.callsAudioDevices,
                    backgroundColor = if (call.activeAudioRoute == CallAudioRoute.Speaker) {
                        Color.White.copy(alpha = 0.24f)
                    } else {
                        Color.White.copy(alpha = 0.14f)
                    },
                    iconTint = Color.White,
                    onClick = {
                        hudInteractionNonce += 1L
                        showAudioRouteSheet = true
                    },
                )

                CallDockButton(
                    icon = if (call.isScreenSharing) ClarityIcon.CallScreenShareOff else ClarityIcon.CallScreenShare,
                    contentDescription = if (call.isScreenSharing) ClarityStrings.callsStopSharing else ClarityStrings.callsShareScreen,
                    backgroundColor = if (call.isScreenSharing) colors.accent else Color.White.copy(alpha = 0.16f),
                    iconTint = if (call.isScreenSharing) colors.textOnAccent else Color.White,
                    onClick = {
                        hudInteractionNonce += 1L
                        onToggleScreenShare()
                    },
                )

                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .height(48.dp)
                        .clip(CircleShape)
                        .background(Color(ClarityColors.Light.danger))
                        .clickable(onClick = onLeave)
                        .padding(horizontal = 16.dp)
                        .semantics { contentDescription = ClarityStrings.callsLeave },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.CallPhoneOff,
                        size = 20.dp,
                        tint = Color.White,
                    )
                }
            }
        }
        }

        // Tablet (>= 600dp): docked live in-call chat column alongside Call Stage (zero reconnect)
        if (isWideTablet && isCallChatVisible) {
            VerticalDivider(color = colors.separator)
            CallInCallChatPane(
                roomTitle = call.roomTitle,
                messages = callRoomTimeline,
                composerText = callChatComposerText,
                isSending = isSendingCallChatMessage,
                myActorId = myActorId,
                mediaPathCache = mediaPathCache,
                onClose = onToggleCallChat,
                onComposerTextChanged = onCallChatComposerTextChanged,
                onSendMessage = onSendCallChatMessage,
                modifier = Modifier
                    .width(340.dp)
                    .fillMaxHeight()
                    .background(colors.surfaceSidebar)
                    .statusBarsPadding()
                    .navigationBarsPadding(),
            )
        }
    }

    // Phone (< 600dp): modal sheet over Call Stage with live timeline + IME-aware composer
    if (!isWideTablet && isCallChatVisible) {
        ModalBottomSheet(
            onDismissRequest = onToggleCallChat,
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = colors.surfaceOverlay,
        ) {
            CallInCallChatPane(
                roomTitle = call.roomTitle,
                messages = callRoomTimeline,
                composerText = callChatComposerText,
                isSending = isSendingCallChatMessage,
                myActorId = myActorId,
                mediaPathCache = mediaPathCache,
                onClose = onToggleCallChat,
                onComposerTextChanged = onCallChatComposerTextChanged,
                onSendMessage = onSendCallChatMessage,
                modifier = Modifier
                    .fillMaxWidth()
                    .height(520.dp),
            )
        }
    }

    if (showAudioRouteSheet) {
        ModalBottomSheet(
            onDismissRequest = { showAudioRouteSheet = false },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = colors.surfaceOverlay,
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = ClaritySpace.s20.dp)
                    .padding(bottom = ClaritySpace.s24.dp),
            ) {
                Text(
                    text = ClarityStrings.callsAudioDevices,
                    style = type.title,
                    color = colors.textPrimary,
                )
                Spacer(Modifier.height(12.dp))
                call.availableAudioRoutes.forEachIndexed { idx, route ->
                    val isRouteSelected = route == call.activeAudioRoute
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                            .background(if (isRouteSelected) colors.surfaceSelected else Color.Transparent)
                            .semantics { selected = isRouteSelected }
                            .clickable {
                                showAudioRouteSheet = false
                                onSelectAudioRoute(route)
                            }
                            .padding(horizontal = 12.dp, vertical = 14.dp),
                    ) {
                        ClarityIconView(
                            icon = ClarityIcon.CallSpeaker,
                            size = 18.dp,
                            tint = if (isRouteSelected) colors.accent else colors.textSecondary,
                        )
                        Text(
                            text = route.label,
                            style = type.body.copy(
                                fontWeight = if (isRouteSelected) FontWeight.SemiBold else FontWeight.Normal,
                            ),
                            color = if (isRouteSelected) colors.accent else colors.textPrimary,
                            modifier = Modifier.weight(1f),
                        )
                        if (isRouteSelected) {
                            ClarityIconView(
                                icon = ClarityIcon.ActionCheck,
                                size = 18.dp,
                                tint = colors.accent,
                            )
                        }
                    }
                    if (idx < call.availableAudioRoutes.lastIndex) {
                        HorizontalDivider(color = colors.separator)
                    }
                }
            }
        }
    }
}

@Composable
private fun CallInCallChatPane(
    roomTitle: String,
    messages: List<FfiTimelineItem>,
    composerText: String,
    isSending: Boolean,
    myActorId: String?,
    mediaPathCache: Map<String, String>,
    onClose: () -> Unit,
    onComposerTextChanged: (String) -> Unit,
    onSendMessage: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val listState = rememberLazyListState()

    LaunchedEffect(messages.size) {
        if (messages.isNotEmpty()) {
            listState.scrollToItem(messages.lastIndex)
        }
    }

    Column(modifier = modifier) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = ClaritySpace.s16.dp, vertical = 12.dp),
        ) {
            ClarityIconView(
                icon = ClarityIcon.CallChat,
                size = 18.dp,
                tint = colors.accent,
            )
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = ClarityStrings.callsChat,
                    style = type.rowTitle,
                    color = colors.textPrimary,
                    maxLines = 1,
                )
                Text(
                    text = roomTitle,
                    style = type.caption,
                    color = colors.textSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(34.dp)
                    .clip(CircleShape)
                    .background(colors.surfaceRaised)
                    .clickable(onClick = onClose)
                    .semantics { contentDescription = ClarityStrings.callsHideChat },
            ) {
                ClarityIconView(
                    icon = ClarityIcon.ActionClose,
                    size = 16.dp,
                    tint = colors.textSecondary,
                )
            }
        }

        HorizontalDivider(color = colors.separator)

        if (messages.isEmpty()) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .padding(ClaritySpace.s20.dp),
            ) {
                Text(
                    text = ClarityStrings.timelineSayHello,
                    style = type.secondary,
                    color = colors.textSecondary,
                )
            }
        } else {
            LazyColumn(
                state = listState,
                contentPadding = PaddingValues(ClaritySpace.s12.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth(),
            ) {
                items(messages, key = { it.id }) { msg ->
                    val isOwn = myActorId != null && msg.senderId == myActorId
                    val rowBg = if (isOwn) colors.surfaceOwn else Color.Transparent
                    Row(
                        verticalAlignment = Alignment.Top,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                            .background(rowBg)
                            .padding(horizontal = 8.dp, vertical = 6.dp),
                    ) {
                        ClarityAvatar(
                            monogram = msg.senderAvatarMonogram,
                            colorIndex = msg.senderAvatarColorIndex,
                            size = 28.dp,
                            localImagePath = msg.senderAvatarMxc?.let { mediaPathCache[it] },
                            presenceBorderColor = if (isOwn) colors.surfaceOwn else colors.surfaceSidebar,
                        )
                        Column(
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                            modifier = Modifier.weight(1f),
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Text(
                                    text = msg.senderName?.takeIf { it.isNotBlank() } ?: ClarityStrings.headerUnknownPerson,
                                    style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                                    color = if (isOwn) colors.accent else colors.textPrimary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f, fill = false),
                                )
                                Text(
                                    text = formatMessageTime(msg.timestampMs),
                                    style = type.badge,
                                    color = colors.textSecondary,
                                )
                            }
                            Text(
                                text = msg.displayBodyPlain(),
                                style = type.bodySmall,
                                color = colors.textPrimary,
                            )
                        }
                    }
                }
            }
        }

        HorizontalDivider(color = colors.separator)

        Row(
            verticalAlignment = Alignment.Bottom,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .fillMaxWidth()
                .imePadding()
                .padding(12.dp),
        ) {
            Box(
                modifier = Modifier
                    .weight(1f)
                    .clip(RoundedCornerShape(ClarityRadius.r20.dp))
                    .background(colors.surfaceRaised)
                    .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r20.dp))
                    .padding(horizontal = 12.dp, vertical = 9.dp),
            ) {
                if (composerText.isEmpty()) {
                    Text(
                        text = ClarityStrings.composerPlaceholderChat.replace("{name}", roomTitle),
                        style = type.bodySmall,
                        color = colors.textSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                BasicTextField(
                    value = composerText,
                    onValueChange = onComposerTextChanged,
                    maxLines = 4,
                    textStyle = type.bodySmall.copy(color = colors.textPrimary),
                    cursorBrush = SolidColor(colors.accent),
                    keyboardOptions = ClarityProseKeyboardOptions,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            val canSend = composerText.isNotBlank() && !isSending
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(40.dp)
                    .clip(CircleShape)
                    .background(if (canSend) colors.accent else colors.surfaceRaised)
                    .clickable(enabled = canSend, onClick = onSendMessage),
            ) {
                ClarityIconView(
                    icon = ClarityIcon.ComposerSend,
                    size = 16.dp,
                    tint = if (canSend) colors.textOnAccent else colors.textTertiary,
                    contentDescription = ClarityStrings.a11ySendMessage,
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ScreenShareHeroCanvas(
    sharer: CallParticipantSnapshot,
    shareTitle: String,
    isDemoMode: Boolean,
    onAttachVideoRenderer: (participantId: String, isScreenShare: Boolean, renderer: Any) -> Unit,
    onDetachVideoRenderer: (participantId: String, isScreenShare: Boolean, renderer: Any) -> Unit,
    onDetachAndReleaseVideoRenderer: (participantId: String, isScreenShare: Boolean, renderer: Any) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val shape = RoundedCornerShape(ClarityRadius.r14.dp)

    Box(
        modifier = modifier
            .clip(shape)
            .background(Color(0xFF1A1F26))
            .border(1.dp, colors.accent.copy(alpha = 0.55f), shape),
    ) {
        if (!isDemoMode) {
            LiveKitVideoSurface(
                participantId = sharer.id,
                isScreenShare = true,
                onAttach = onAttachVideoRenderer,
                onDetach = onDetachVideoRenderer,
                onDetachAndRelease = onDetachAndReleaseVideoRenderer,
                modifier = Modifier.fillMaxSize(),
            )
        } else {
            // Crisp Clarity screen-share preview stage for headless Demo / Visual QA
            Column(
                verticalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier
                    .align(Alignment.Center)
                    .padding(ClaritySpace.s24.dp)
                    .widthIn(max = 520.dp)
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                    .background(Color(0xFF232A34))
                    .border(1.dp, Color.White.copy(alpha = 0.12f), RoundedCornerShape(ClarityRadius.r10.dp))
                    .padding(ClaritySpace.s20.dp),
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.CallScreenShare,
                        size = 18.dp,
                        tint = colors.brandCyan,
                    )
                    Text(
                        text = shareTitle,
                        style = type.rowTitle,
                        color = Color.White,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                Text(
                    text = "Alkemio Clarity v0.0.1 · Cross-platform release checklist",
                    style = type.bodySmall,
                    color = Color.White.copy(alpha = 0.85f),
                )
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    listOf("Android", "iOS", "macOS", "Linux").forEach { platform ->
                        Text(
                            text = "✓ $platform",
                            style = type.badge,
                            color = colors.brandCyan,
                            maxLines = 1,
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(colors.brandCyan.copy(alpha = 0.16f))
                                .padding(horizontal = 8.dp, vertical = 4.dp),
                        )
                    }
                }
            }
        }

        // Top-left live sharing pill
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier
                .align(Alignment.TopStart)
                .padding(12.dp)
                .clip(CircleShape)
                .background(colors.surfaceHud)
                .padding(horizontal = 10.dp, vertical = 5.dp),
        ) {
            ClarityIconView(icon = ClarityIcon.CallScreenShare, size = 13.dp, tint = colors.brandCyan)
            Text(
                text = ClarityStrings.callsSharingStatus.replace("{title}", shareTitle),
                style = type.badge,
                color = Color.White,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun ParticipantStageTile(
    participant: CallParticipantSnapshot,
    avatarPath: String?,
    isDemoMode: Boolean,
    compact: Boolean,
    onAttachVideoRenderer: (participantId: String, isScreenShare: Boolean, renderer: Any) -> Unit,
    onDetachVideoRenderer: (participantId: String, isScreenShare: Boolean, renderer: Any) -> Unit,
    onDetachAndReleaseVideoRenderer: (participantId: String, isScreenShare: Boolean, renderer: Any) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val shape = RoundedCornerShape(ClarityRadius.r14.dp)
    val borderColor = if (participant.isSpeaking) colors.accent else Color.White.copy(alpha = 0.10f)
    val borderWidth = if (participant.isSpeaking) 2.dp else 1.dp

    Box(
        modifier = modifier
            .clip(shape)
            .background(Color(0xFF1E2228))
            .border(borderWidth, borderColor, shape),
    ) {
        if (participant.hasCamera && !isDemoMode) {
            LiveKitVideoSurface(
                participantId = participant.id,
                isScreenShare = false,
                onAttach = onAttachVideoRenderer,
                onDetach = onDetachVideoRenderer,
                onDetachAndRelease = onDetachAndReleaseVideoRenderer,
                modifier = Modifier.fillMaxSize(),
            )
        } else {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier.fillMaxSize(),
            ) {
                ClarityAvatar(
                    monogram = participant.avatarMonogram,
                    colorIndex = participant.avatarColorIndex,
                    size = if (compact) 42.dp else 68.dp,
                    localImagePath = avatarPath,
                    presenceBorderColor = Color(0xFF1E2228),
                )
            }
        }

        // Bottom-left participant label + mute indicator
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
            modifier = Modifier
                .align(Alignment.BottomStart)
                .padding(8.dp)
                .clip(CircleShape)
                .background(colors.surfaceHud)
                .padding(horizontal = 9.dp, vertical = 4.dp),
        ) {
            if (participant.isMuted) {
                ClarityIconView(
                    icon = ClarityIcon.ComposerMicOff,
                    size = 12.dp,
                    tint = colors.danger,
                )
            }
            Text(
                text = if (participant.isLocal) ClarityStrings.callsLocalYou else participant.displayName,
                style = type.badge,
                color = Color.White,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun LiveKitVideoSurface(
    participantId: String,
    isScreenShare: Boolean,
    onAttach: (participantId: String, isScreenShare: Boolean, renderer: Any) -> Unit,
    onDetach: (participantId: String, isScreenShare: Boolean, renderer: Any) -> Unit,
    onDetachAndRelease: (participantId: String, isScreenShare: Boolean, renderer: Any) -> Unit,
    modifier: Modifier = Modifier,
) {
    var rendererRef by remember { mutableStateOf<SurfaceViewRenderer?>(null) }

    DisposableEffect(participantId, isScreenShare, rendererRef) {
        val r = rendererRef
        if (r != null) {
            onAttach(participantId, isScreenShare, r)
        }
        onDispose {
            if (r != null) {
                onDetach(participantId, isScreenShare, r)
            }
        }
    }

    AndroidView(
        factory = { ctx ->
            SurfaceViewRenderer(ctx).also { rendererRef = it }
        },
        onRelease = { renderer ->
            onDetachAndRelease(participantId, isScreenShare, renderer)
            if (rendererRef === renderer) {
                rendererRef = null
            }
        },
        modifier = modifier,
    )
}

@Composable
private fun CallDockButton(
    icon: ClarityIcon,
    contentDescription: String,
    backgroundColor: Color,
    iconTint: Color,
    onClick: () -> Unit,
) {
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(48.dp)
            .clip(CircleShape)
            .background(backgroundColor)
            .clickable(onClick = onClick)
            .semantics { this.contentDescription = contentDescription },
    ) {
        ClarityIconView(
            icon = icon,
            size = 20.dp,
            tint = iconTint,
        )
    }
}

@Composable
private fun rememberElapsedCallSeconds(call: ActiveCallState): Long {
    var elapsed by remember(call.callId, call.startedAtMs, call.demoElapsedSecsOverride) {
        mutableLongStateOf(
            call.demoElapsedSecsOverride
                ?: ((System.currentTimeMillis() - call.startedAtMs) / 1000L).coerceAtLeast(0L),
        )
    }
    LaunchedEffect(call.callId, call.startedAtMs, call.demoElapsedSecsOverride) {
        if (call.demoElapsedSecsOverride != null) {
            elapsed = call.demoElapsedSecsOverride
            return@LaunchedEffect
        }
        while (true) {
            elapsed = ((System.currentTimeMillis() - call.startedAtMs) / 1000L).coerceAtLeast(0L)
            delay(1000L)
        }
    }
    return elapsed
}
