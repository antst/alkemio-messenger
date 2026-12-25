package io.alkem.messenger.ui.timeline

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import io.alkem.messenger.design.ClarityPalette
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClarityTheme
import uniffi.alkemio_ffi.FfiInlineSpan
import uniffi.alkemio_ffi.FfiRichBlock

private val AUTOLINK_REGEX = Regex("""https?://[^\s<>]+""", RegexOption.IGNORE_CASE)

/**
 * Cleans trailing sentence punctuation from a matched URL while preserving balanced
 * parentheses inside URLs like `https://alkem.io/docs_(v2)`.
 */
internal fun cleanAutolinkUrl(raw: String): String {
    var end = raw.length
    while (end > 0) {
        val ch = raw[end - 1]
        val shouldTrim = when (ch) {
            '.', ',', ';', ':', '!', '?', ']', '"', '\'' -> true
            ')' -> {
                val slice = raw.substring(0, end)
                val opens = slice.count { it == '(' }
                val closes = slice.count { it == ')' }
                closes > opens
            }
            else -> false
        }
        if (!shouldTrim) break
        end -= 1
    }
    return raw.substring(0, end)
}

/**
 * Extracts clickable HTTP(S) URLs from plain text (preserving balanced parentheses).
 */
fun extractAutolinkUrls(text: String): List<String> =
    AUTOLINK_REGEX.findAll(text).mapNotNull { match ->
        cleanAutolinkUrl(match.value).takeIf { it.length > 8 }
    }.toList()

/**
 * Builds an [AnnotatedString] with clickable `LinkAnnotation.Clickable` spans for every
 * HTTP(S) autolink in [text], routing clicks to [onOpenLink].
 */
fun buildAutolinkAnnotatedString(
    text: String,
    linkColor: Color,
    onOpenLink: (String) -> Unit,
): AnnotatedString = buildAnnotatedString {
    var cursor = 0
    for (match in AUTOLINK_REGEX.findAll(text)) {
        val raw = match.value
        val cleaned = cleanAutolinkUrl(raw)
        val start = match.range.first
        val end = start + cleaned.length
        if (start > cursor) {
            append(text.substring(cursor, start))
        }
        if (cleaned.length > 8) {
            pushLink(
                LinkAnnotation.Clickable(
                    tag = "url",
                    styles = TextLinkStyles(
                        style = SpanStyle(
                            color = linkColor,
                            textDecoration = TextDecoration.Underline,
                        ),
                    ),
                    linkInteractionListener = { onOpenLink(cleaned) },
                ),
            )
            append(cleaned)
            pop()
            cursor = end
        } else {
            append(raw)
            cursor = match.range.last + 1
        }
    }
    if (cursor < text.length) {
        append(text.substring(cursor))
    }
}

@Composable
fun LinkifiedText(
    text: String,
    style: TextStyle,
    color: Color,
    onOpenLink: (String) -> Unit,
    linkColor: Color? = null,
    maxLines: Int = Int.MAX_VALUE,
    overflow: TextOverflow = TextOverflow.Clip,
    modifier: Modifier = Modifier,
) {
    val resolvedLinkColor = linkColor ?: ClarityTheme.colors.accentText
    val annotated = remember(text, resolvedLinkColor, onOpenLink) {
        buildAutolinkAnnotatedString(text, resolvedLinkColor, onOpenLink)
    }
    Text(
        text = annotated,
        style = style,
        color = color,
        maxLines = maxLines,
        overflow = overflow,
        modifier = modifier,
    )
}

/**
 * Shared Clarity rich-block renderer for Chats, Threads, Post Comments, and Space Updates.
 * Routes every inline Markdown link and autolink through [onOpenLink] (`AlkemioStore.openLink`).
 */
@Composable
fun ClarityRichBlockView(
    block: FfiRichBlock,
    isInsideOwnPanel: Boolean,
    textStyle: TextStyle? = null,
    linkColor: Color? = null,
    onOpenLink: (String) -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val effectiveStyle = textStyle ?: type.body
    val effectiveLinkColor = linkColor ?: colors.accentText

    when (block) {
        is FfiRichBlock.Paragraph -> {
            Text(
                text = buildSharedInlineAnnotatedString(
                    spans = block.spans,
                    colors = colors,
                    isInsideOwnPanel = isInsideOwnPanel,
                    linkColor = effectiveLinkColor,
                    onOpenLink = onOpenLink,
                ),
                style = effectiveStyle,
                color = colors.textPrimary,
            )
        }
        is FfiRichBlock.Quote -> {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(IntrinsicSize.Min)
                    .padding(vertical = 2.dp),
            ) {
                Box(
                    modifier = Modifier
                        .width(3.dp)
                        .fillMaxHeight()
                        .clip(CircleShape)
                        .background(colors.textTertiary),
                )
                Spacer(Modifier.width(10.dp))
                Text(
                    text = buildSharedInlineAnnotatedString(
                        spans = block.spans,
                        colors = colors,
                        isInsideOwnPanel = isInsideOwnPanel,
                        linkColor = effectiveLinkColor,
                        onOpenLink = onOpenLink,
                    ),
                    style = effectiveStyle,
                    color = colors.textSecondary,
                )
            }
        }
        is FfiRichBlock.CodeBlock -> {
            val codeBg = if (isInsideOwnPanel) colors.surfaceCanvas else colors.surfaceRaised
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                    .background(codeBg)
                    .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r6.dp))
                    .padding(10.dp),
            ) {
                Text(
                    text = block.code,
                    style = type.mono,
                    color = colors.textPrimary,
                )
            }
        }
        is FfiRichBlock.BulletList -> {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                block.items.forEach { spans ->
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(text = "•", style = effectiveStyle, color = colors.textSecondary)
                        Text(
                            text = buildSharedInlineAnnotatedString(
                                spans = spans,
                                colors = colors,
                                isInsideOwnPanel = isInsideOwnPanel,
                                linkColor = effectiveLinkColor,
                                onOpenLink = onOpenLink,
                            ),
                            style = effectiveStyle,
                            color = colors.textPrimary,
                        )
                    }
                }
            }
        }
        is FfiRichBlock.OrderedList -> {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                block.items.forEachIndexed { idx, spans ->
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(
                            text = "${block.start.toInt() + idx}.",
                            style = effectiveStyle,
                            color = colors.textSecondary,
                        )
                        Text(
                            text = buildSharedInlineAnnotatedString(
                                spans = spans,
                                colors = colors,
                                isInsideOwnPanel = isInsideOwnPanel,
                                linkColor = effectiveLinkColor,
                                onOpenLink = onOpenLink,
                            ),
                            style = effectiveStyle,
                            color = colors.textPrimary,
                        )
                    }
                }
            }
        }
    }
}

fun buildSharedInlineAnnotatedString(
    spans: List<FfiInlineSpan>,
    colors: ClarityPalette,
    isInsideOwnPanel: Boolean,
    linkColor: Color = colors.accentText,
    onOpenLink: (String) -> Unit,
): AnnotatedString = buildAnnotatedString {
    val inlineCodeBg = if (isInsideOwnPanel) colors.surfaceCanvas else colors.surfaceRaised
    for (span in spans) {
        when (span) {
            is FfiInlineSpan.Text -> append(
                buildAutolinkAnnotatedString(span.text, linkColor, onOpenLink),
            )
            is FfiInlineSpan.Bold -> withStyle(SpanStyle(fontWeight = FontWeight.SemiBold)) { append(span.text) }
            is FfiInlineSpan.Italic -> withStyle(SpanStyle(fontStyle = FontStyle.Italic)) { append(span.text) }
            is FfiInlineSpan.Strikethrough -> withStyle(
                SpanStyle(textDecoration = TextDecoration.LineThrough),
            ) { append(span.text) }
            is FfiInlineSpan.Underline -> withStyle(
                SpanStyle(textDecoration = TextDecoration.Underline),
            ) { append(span.text) }
            is FfiInlineSpan.Code -> withStyle(
                SpanStyle(fontFamily = FontFamily.Monospace, background = inlineCodeBg),
            ) { append(span.code) }
            is FfiInlineSpan.Link -> {
                pushLink(
                    LinkAnnotation.Clickable(
                        tag = "url",
                        styles = TextLinkStyles(
                            style = SpanStyle(
                                color = linkColor,
                                textDecoration = TextDecoration.Underline,
                            ),
                        ),
                        linkInteractionListener = { onOpenLink(span.url) },
                    ),
                )
                append(span.label)
                pop()
            }
            is FfiInlineSpan.StyledLink -> {
                pushLink(
                    LinkAnnotation.Clickable(
                        tag = "url",
                        styles = TextLinkStyles(
                            style = SpanStyle(
                                color = linkColor,
                                fontWeight = if (span.bold) FontWeight.SemiBold else FontWeight.Normal,
                                fontStyle = if (span.italic) FontStyle.Italic else FontStyle.Normal,
                                textDecoration = if (span.strikethrough) TextDecoration.LineThrough else TextDecoration.Underline,
                            ),
                        ),
                        linkInteractionListener = { onOpenLink(span.url) },
                    ),
                )
                append(span.label)
                pop()
            }
            is FfiInlineSpan.Spoiler -> withStyle(
                SpanStyle(color = colors.textSecondary, background = inlineCodeBg),
            ) { append(span.text) }
        }
    }
}
