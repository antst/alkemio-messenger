package io.alkem.messenger.design

import android.view.inputmethod.EditorInfo
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.AsyncImage
import io.alkem.messenger.R
import uniffi.alkemio_ffi.FfiPresenceState
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter

/**
 * Shared KeyboardOptions for prose writing inputs (Chat, Threads, Space Discussions,
 * Post/Response composer, Application answers, Memo editor, Profile bio):
 * explicitly enables Android OS spellcheck, grammar suggestions, autocorrect,
 * and sentence capitalization across OEM IMEs.
 */
val ClarityProseKeyboardOptions: KeyboardOptions = KeyboardOptions(
    capitalization = KeyboardCapitalization.Sentences,
    autoCorrectEnabled = true,
    keyboardType = KeyboardType.Text,
)

/**
 * Shared KeyboardOptions for search and filter inputs: keeps OS autocorrect disabled.
 */
val ClaritySearchKeyboardOptions: KeyboardOptions = KeyboardOptions(
    capitalization = KeyboardCapitalization.None,
    autoCorrectEnabled = false,
    keyboardType = KeyboardType.Text,
    imeAction = ImeAction.Search,
)

/**
 * Shared KeyboardOptions for URL / homeserver / OIDC inputs: URI keyboard with autocorrect off.
 */
val ClarityUrlKeyboardOptions: KeyboardOptions = KeyboardOptions(
    capitalization = KeyboardCapitalization.None,
    autoCorrectEnabled = false,
    keyboardType = KeyboardType.Uri,
)

/**
 * Shared KeyboardOptions for display names / handles / identifiers where autocorrect stays off.
 */
val ClarityPlainIdentifierKeyboardOptions: KeyboardOptions = KeyboardOptions(
    capitalization = KeyboardCapitalization.Words,
    autoCorrectEnabled = false,
    keyboardType = KeyboardType.Text,
)

/**
 * Native Android `EditText.inputType` flags for the Memo Flow Mirror editor:
 * multi-line prose with sentence capitalization AND OS spellcheck/autocorrect enabled.
 */
const val CLARITY_MEMO_FLOW_INPUT_TYPE: Int =
    EditorInfo.TYPE_CLASS_TEXT or
        EditorInfo.TYPE_TEXT_FLAG_MULTI_LINE or
        EditorInfo.TYPE_TEXT_FLAG_CAP_SENTENCES or
        EditorInfo.TYPE_TEXT_FLAG_AUTO_CORRECT

@Composable
fun AlkemioAppMark(
    size: Dp = 72.dp,
    cornerRadius: Dp = size * 0.24f,
    modifier: Modifier = Modifier,
) {
    Image(
        painter = painterResource(id = R.drawable.ic_alkemio_mark),
        contentDescription = "Alkemio Messenger",
        contentScale = ContentScale.Crop,
        modifier = modifier
            .size(size)
            .clip(RoundedCornerShape(cornerRadius)),
    )
}

@Composable
fun ClarityAvatar(
    monogram: String,
    colorIndex: UByte,
    size: Dp,
    localImagePath: String? = null,
    presence: FfiPresenceState? = null,
    presenceBorderColor: Color = ClarityTheme.colors.surfaceCanvas,
    modifier: Modifier = Modifier,
) {
    val bgColor = avatarPaletteColor(colorIndex)
    val fontSize = (size.value * 0.37f).coerceIn(10f, 34f).sp

    Box(modifier = modifier.size(size)) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(size)
                .clip(CircleShape)
                .background(bgColor),
        ) {
            Text(
                text = monogram.ifBlank { "?" },
                color = Color.White,
                fontSize = fontSize,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                softWrap = false,
                overflow = TextOverflow.Clip,
            )

            if (!localImagePath.isNullOrBlank()) {
                AsyncImage(
                    model = File(localImagePath),
                    contentDescription = null,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier
                        .size(size)
                        .clip(CircleShape),
                )
            }
        }

        if (presence != null) {
            val colors = ClarityTheme.colors
            val dotColor = when (presence) {
                FfiPresenceState.ONLINE -> colors.success
                FfiPresenceState.UNAVAILABLE -> colors.warning
                FfiPresenceState.OFFLINE -> colors.textTertiary.copy(alpha = 0.55f)
            }
            val presenceLabel = when (presence) {
                FfiPresenceState.ONLINE -> ClarityStrings.headerOnline
                FfiPresenceState.UNAVAILABLE -> ClarityStrings.headerAway
                FfiPresenceState.OFFLINE -> ClarityStrings.headerOffline
            }
            val dotSize = when {
                size >= 48.dp -> 13.dp
                size >= 34.dp -> 11.dp
                else -> 9.dp
            }
            val borderWidth = if (size >= 34.dp) 2.dp else 1.5.dp
            Box(
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .offset(x = 1.dp, y = 1.dp)
                    .size(dotSize)
                    .clip(CircleShape)
                    .background(dotColor)
                    .border(borderWidth, presenceBorderColor, CircleShape)
                    .semantics { contentDescription = presenceLabel },
            )
        }
    }
}

@Composable
fun ClarityCountBadge(
    count: Int,
    isMuted: Boolean = false,
    modifier: Modifier = Modifier,
) {
    if (count <= 0) return
    val colors = ClarityTheme.colors
    val label = if (count > 99) "99+" else count.toString()
    val bgColor = if (isMuted) colors.separator else colors.accent
    val textColor = if (isMuted) colors.textSecondary else colors.textOnAccent

    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .defaultMinSize(minWidth = 20.dp, minHeight = 20.dp)
            .clip(CircleShape)
            .background(bgColor)
            .padding(horizontal = 6.dp, vertical = 1.dp),
    ) {
        Text(
            text = label,
            style = ClarityTheme.typography.badge,
            color = textColor,
            maxLines = 1,
        )
    }
}

private val TIME_FMT: DateTimeFormatter = DateTimeFormatter.ofPattern("HH:mm")
private val WEEKDAY_FMT: DateTimeFormatter = DateTimeFormatter.ofPattern("EEE")
private val MONTH_DAY_FMT: DateTimeFormatter = DateTimeFormatter.ofPattern("MMM d")
private val FULL_DATE_PILL_FMT: DateTimeFormatter = DateTimeFormatter.ofPattern("EEE, MMM d")

fun formatCompactTimestamp(
    timestampMs: Long,
    zoneId: ZoneId = ZoneId.systemDefault(),
    today: LocalDate = LocalDate.now(zoneId),
): String {
    val zoned = Instant.ofEpochMilli(timestampMs).atZone(zoneId)
    val date = zoned.toLocalDate()
    return when {
        date == today -> TIME_FMT.format(zoned)
        date == today.minusDays(1) -> "Yesterday"
        date.isAfter(today.minusDays(7)) -> WEEKDAY_FMT.format(zoned)
        else -> MONTH_DAY_FMT.format(zoned)
    }
}

fun formatMessageTime(
    timestampMs: Long,
    zoneId: ZoneId = ZoneId.systemDefault(),
): String {
    val zoned = Instant.ofEpochMilli(timestampMs).atZone(zoneId)
    return TIME_FMT.format(zoned)
}

fun formatDatePill(
    timestampMs: Long,
    zoneId: ZoneId = ZoneId.systemDefault(),
    today: LocalDate = LocalDate.now(zoneId),
): String {
    val zoned = Instant.ofEpochMilli(timestampMs).atZone(zoneId)
    val date = zoned.toLocalDate()
    return when {
        date == today -> "Today"
        date == today.minusDays(1) -> "Yesterday"
        else -> FULL_DATE_PILL_FMT.format(zoned)
    }
}
