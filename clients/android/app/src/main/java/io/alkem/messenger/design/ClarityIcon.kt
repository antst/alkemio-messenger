package io.alkem.messenger.design

import androidx.annotation.DrawableRes
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.alkem.messenger.R

/**
 * Semantic Clarity icons backed by the 71 bundled Lucide Vector Drawables synced from
 * `design/icons.json` and `design/icons/lucide`.
 */
enum class ClarityIcon(@DrawableRes val drawableRes: Int) {
    NavChats(R.drawable.ic_clarity_message_circle),
    NavSpaces(R.drawable.ic_clarity_compass),
    NavActivity(R.drawable.ic_clarity_bell),
    NavCalendar(R.drawable.ic_clarity_calendar),
    NavSettings(R.drawable.ic_clarity_settings),

    ActionNewChat(R.drawable.ic_clarity_square_pen),
    ActionSearch(R.drawable.ic_clarity_search),
    ActionFilter(R.drawable.ic_clarity_sliders_horizontal),
    ActionPin(R.drawable.ic_clarity_pin),
    ActionUnpin(R.drawable.ic_clarity_pin_off),
    ActionMute(R.drawable.ic_clarity_bell_off),
    ActionUnmute(R.drawable.ic_clarity_bell),
    ActionArchive(R.drawable.ic_clarity_archive),
    ActionUnarchive(R.drawable.ic_clarity_archive_restore),
    ActionFolder(R.drawable.ic_clarity_folder),
    ActionFolderPlus(R.drawable.ic_clarity_folder_plus),
    ActionMore(R.drawable.ic_clarity_ellipsis),
    ActionClose(R.drawable.ic_clarity_x),
    ActionCheck(R.drawable.ic_clarity_check),
    ActionCheckDouble(R.drawable.ic_clarity_check_check),
    ActionChevronRight(R.drawable.ic_clarity_chevron_right),
    ActionChevronLeft(R.drawable.ic_clarity_chevron_left),
    ActionChevronDown(R.drawable.ic_clarity_chevron_down),
    ActionChevronUp(R.drawable.ic_clarity_chevron_up),
    ActionPlus(R.drawable.ic_clarity_plus),
    ActionMinus(R.drawable.ic_clarity_minus),

    MessageReply(R.drawable.ic_clarity_reply),
    MessageQuote(R.drawable.ic_action_quote),
    MessageThread(R.drawable.ic_clarity_message_square_text),
    MessageReact(R.drawable.ic_clarity_smile_plus),
    MessageEdit(R.drawable.ic_clarity_pencil),
    MessageCopy(R.drawable.ic_clarity_copy),
    MessageForward(R.drawable.ic_clarity_forward),
    MessageDelete(R.drawable.ic_clarity_trash_2),
    MessageLink(R.drawable.ic_clarity_link),
    MessageExternalLink(R.drawable.ic_clarity_external_link),
    MessageJumpBottom(R.drawable.ic_clarity_arrow_down),
    MessageInfo(R.drawable.ic_clarity_info),

    ComposerAttach(R.drawable.ic_clarity_paperclip),
    ComposerSend(R.drawable.ic_clarity_arrow_up),
    ComposerEmoji(R.drawable.ic_clarity_smile),
    ComposerImage(R.drawable.ic_clarity_image),
    ComposerVideo(R.drawable.ic_clarity_film),
    ComposerFile(R.drawable.ic_clarity_file_text),
    ComposerAudio(R.drawable.ic_clarity_volume_2),
    ComposerMic(R.drawable.ic_clarity_mic),
    ComposerMicOff(R.drawable.ic_clarity_mic_off),

    MediaPlay(R.drawable.ic_clarity_play),
    MediaPause(R.drawable.ic_clarity_pause),
    MediaDownload(R.drawable.ic_clarity_download),
    MediaShare(R.drawable.ic_clarity_share),
    MediaZoomIn(R.drawable.ic_clarity_zoom_in),
    MediaZoomOut(R.drawable.ic_clarity_zoom_out),
    MediaMaximize(R.drawable.ic_clarity_maximize_2),
    MediaFolderOpen(R.drawable.ic_clarity_folder_open),

    PeopleUser(R.drawable.ic_clarity_user),
    PeopleUsers(R.drawable.ic_clarity_users),
    PeopleUserPlus(R.drawable.ic_clarity_user_plus),
    PeopleCamera(R.drawable.ic_clarity_camera),

    CallPhone(R.drawable.ic_clarity_phone),
    CallPhoneOff(R.drawable.ic_clarity_phone_off),
    CallVideo(R.drawable.ic_clarity_video),
    CallVideoOff(R.drawable.ic_clarity_video_off),
    CallScreenShare(R.drawable.ic_clarity_monitor_up),
    CallScreenShareOff(R.drawable.ic_clarity_monitor_off),
    CallSpeaker(R.drawable.ic_clarity_volume_2),

    StatusAlert(R.drawable.ic_clarity_circle_alert),
    StatusWifiOff(R.drawable.ic_clarity_wifi_off),
    StatusSparkles(R.drawable.ic_clarity_sparkles),
    StatusLock(R.drawable.ic_clarity_lock),
    StatusLogOut(R.drawable.ic_clarity_log_out),
    StatusRefresh(R.drawable.ic_clarity_refresh_cw),
}

@Composable
fun ClarityIconView(
    icon: ClarityIcon,
    modifier: Modifier = Modifier,
    size: Dp = 20.dp,
    tint: Color = ClarityTheme.colors.textPrimary,
    contentDescription: String? = null,
) {
    Icon(
        painter = painterResource(id = icon.drawableRes),
        contentDescription = contentDescription,
        tint = tint,
        modifier = modifier.size(size),
    )
}
