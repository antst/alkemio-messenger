package io.alkem.messenger.ui.spaces

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import io.alkem.messenger.core.AlkemioSearchScope
import io.alkem.messenger.core.AlkemioSearchState
import io.alkem.messenger.core.PostComposerMode
import io.alkem.messenger.core.PostComposerState
import io.alkem.messenger.core.SpaceApplicationDialogState
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityProseKeyboardOptions
import io.alkem.messenger.design.ClaritySearchKeyboardOptions
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.design.ClarityUrlKeyboardOptions
import io.alkem.messenger.ui.trackTextInputFocus
import uniffi.alkemio_ffi.DocumentKind
import uniffi.alkemio_ffi.FfiAlkemioSearchHit
import uniffi.alkemio_ffi.FfiPostDraftKind
import uniffi.alkemio_ffi.FfiPostDraftPublishState
import uniffi.alkemio_ffi.FfiPostItem

/**
 * Native Post / Response / Forum Discussion / Standalone Document / Edit Post Composer (`WP-M7-2b`).
 * - Autosaves drafts locally (`savePostDraft`) — NEVER auto-publishes.
 * - Locks all edits while `publishState == PUBLISHING`.
 * - Surfaces `lastError` with explicit `Retry publish` when `publishState == FAILED`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PostComposerSheet(
    composer: PostComposerState,
    isCompact: Boolean,
    onUpdate: ((PostComposerState) -> PostComposerState) -> Unit,
    onSaveDraft: () -> Unit,
    onDiscardDraft: () -> Unit,
    onSubmit: () -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = ClarityTheme.colors
    if (isCompact) {
        ModalBottomSheet(
            onDismissRequest = { if (!composer.isPublishing) onDismiss() },
            sheetState = rememberModalBottomSheetState(
                skipPartiallyExpanded = true,
                confirmValueChange = { target -> target != SheetValue.Hidden || !composer.isPublishing },
            ),
            containerColor = colors.surfaceOverlay,
        ) {
            PostComposerBody(
                composer = composer,
                showCloseButton = false,
                onUpdate = onUpdate,
                onSaveDraft = onSaveDraft,
                onDiscardDraft = onDiscardDraft,
                onSubmit = onSubmit,
                onDismiss = onDismiss,
                modifier = Modifier
                    .fillMaxWidth()
                    .navigationBarsPadding()
                    .imePadding(),
            )
        }
    } else {
        Dialog(
            onDismissRequest = { if (!composer.isPublishing) onDismiss() },
            properties = DialogProperties(usePlatformDefaultWidth = false),
        ) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .fillMaxSize()
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                        onClick = { if (!composer.isPublishing) onDismiss() },
                    )
                    .padding(24.dp),
            ) {
                Box(
                    modifier = Modifier
                        .widthIn(min = 520.dp, max = 640.dp)
                        .heightIn(max = 680.dp)
                        .clip(RoundedCornerShape(ClarityRadius.r14.dp))
                        .background(colors.surfaceOverlay)
                        .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r14.dp))
                        .clickable(
                            interactionSource = remember { MutableInteractionSource() },
                            indication = null,
                            onClick = {},
                        ),
                ) {
                    PostComposerBody(
                        composer = composer,
                        showCloseButton = true,
                        onUpdate = onUpdate,
                        onSaveDraft = onSaveDraft,
                        onDiscardDraft = onDiscardDraft,
                        onSubmit = onSubmit,
                        onDismiss = onDismiss,
                    )
                }
            }
        }
    }
}

@Composable
private fun PostComposerBody(
    composer: PostComposerState,
    showCloseButton: Boolean,
    onUpdate: ((PostComposerState) -> PostComposerState) -> Unit,
    onSaveDraft: () -> Unit,
    onDiscardDraft: () -> Unit,
    onSubmit: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val locked = composer.isPublishing

    val headerTitle = when (composer.mode) {
        PostComposerMode.CREATE_POST -> ClarityStrings.spacesNewPost
        PostComposerMode.ADD_RESPONSE -> ClarityStrings.spacesAddResponse
        PostComposerMode.CREATE_FORUM_DISCUSSION -> ClarityStrings.spacesForumNewDiscussion
        PostComposerMode.CREATE_STANDALONE_DOC -> ClarityStrings.spacesQuickCreate
        PostComposerMode.EDIT_POST -> ClarityStrings.spacesPostEdit
    }
    val primaryLabel = when {
        locked -> ClarityStrings.spacesDraftPublishing
        composer.mode == PostComposerMode.EDIT_POST -> ClarityStrings.mediaSave
        composer.mode == PostComposerMode.CREATE_STANDALONE_DOC -> ClarityStrings.spacesQuickCreate
        composer.publishState == FfiPostDraftPublishState.FAILED -> ClarityStrings.spacesDraftRetryPublish
        else -> ClarityStrings.spacesDraftPublish
    }

    val kindChoices = when (composer.mode) {
        PostComposerMode.CREATE_POST,
        PostComposerMode.ADD_RESPONSE,
        -> listOf(
            FfiPostDraftKind.TEXT to ClarityStrings.spacesCreateTextPost,
            FfiPostDraftKind.LINK to ClarityStrings.spacesCreateLinkPost,
            FfiPostDraftKind.MEMO to ClarityStrings.spacesCreateMemo,
            FfiPostDraftKind.WHITEBOARD to ClarityStrings.spacesCreateWhiteboard,
            FfiPostDraftKind.OFFICE_TEXT to ClarityStrings.spacesCreateOfficeDoc,
            FfiPostDraftKind.OFFICE_SHEET to ClarityStrings.spacesCreateOfficeSheet,
            FfiPostDraftKind.OFFICE_SLIDES to ClarityStrings.spacesCreateOfficeSlides,
            FfiPostDraftKind.OFFICE_DRAWING to ClarityStrings.officeTypeDrawing,
        )
        PostComposerMode.CREATE_STANDALONE_DOC -> listOf(
            FfiPostDraftKind.MEMO to ClarityStrings.spacesCreateMemo,
            FfiPostDraftKind.WHITEBOARD to ClarityStrings.spacesCreateWhiteboard,
            FfiPostDraftKind.OFFICE_TEXT to ClarityStrings.spacesCreateOfficeDoc,
            FfiPostDraftKind.OFFICE_SHEET to ClarityStrings.spacesCreateOfficeSheet,
            FfiPostDraftKind.OFFICE_SLIDES to ClarityStrings.spacesCreateOfficeSlides,
            FfiPostDraftKind.OFFICE_DRAWING to ClarityStrings.officeTypeDrawing,
        )
        PostComposerMode.CREATE_FORUM_DISCUSSION,
        PostComposerMode.EDIT_POST,
        -> emptyList()
    }

    Column(
        modifier = modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = ClaritySpace.s20.dp, vertical = ClaritySpace.s16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        // Header
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = headerTitle,
                    style = type.title,
                    color = colors.textPrimary,
                )
                composer.parentTitle?.takeIf { it.isNotBlank() }?.let { parent ->
                    Text(
                        text = parent,
                        style = type.caption,
                        color = colors.textSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            val showSavedBadge = composer.supportsDraftAutosave &&
                composer.draftSavedNotice &&
                composer.publishState != FfiPostDraftPublishState.FAILED
            if (showSavedBadge) {
                Text(
                    text = ClarityStrings.spacesDraftSaved,
                    style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.accentText,
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(colors.surfaceSelected)
                        .padding(horizontal = 10.dp, vertical = 4.dp),
                )
            }
            if (showCloseButton) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .clickable(enabled = !locked, onClick = onDismiss)
                        .semantics { contentDescription = ClarityStrings.inspectorClose },
                ) {
                    ClarityIconView(icon = ClarityIcon.ActionClose, size = 16.dp, tint = colors.textSecondary)
                }
            }
        }

        // Failure banner (when `publishState == FAILED` or validation error)
        val errorBanner = composer.lastError?.takeIf { it.isNotBlank() }
        if (errorBanner != null || composer.publishState == FfiPostDraftPublishState.FAILED) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                    .background(colors.danger.copy(alpha = 0.12f))
                    .border(1.dp, colors.danger.copy(alpha = 0.45f), RoundedCornerShape(ClarityRadius.r6.dp))
                    .padding(horizontal = 12.dp, vertical = 10.dp),
            ) {
                ClarityIconView(icon = ClarityIcon.StatusAlert, size = 16.dp, tint = colors.danger)
                Text(
                    text = errorBanner ?: ClarityStrings.spacesDraftPublishFailed,
                    style = type.caption,
                    color = colors.danger,
                    modifier = Modifier.weight(1f),
                )
            }
        }

        // Kind chips with trailing fade + scroll chevron affordance when more items extend horizontally
        if (kindChoices.isNotEmpty()) {
            HorizontalScrollChipsWithFade(fadeColor = colors.surfaceOverlay) {
                kindChoices.forEach { (kind, label) ->
                    val selected = composer.kind == kind
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                            .clickable(enabled = !locked) {
                                onUpdate { it.copy(kind = kind, lastError = null) }
                            },
                    ) {
                        Text(
                            text = label,
                            style = type.caption.copy(
                                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                            ),
                            color = if (selected) colors.textOnAccent else colors.textPrimary,
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(if (selected) colors.accent else colors.surfaceRaised)
                                .border(
                                    1.dp,
                                    if (selected) colors.accent else colors.separator,
                                    CircleShape,
                                )
                                .padding(horizontal = 12.dp, vertical = 7.dp),
                        )
                    }
                }
            }
        }

        val fieldColors = OutlinedTextFieldDefaults.colors(
            focusedBorderColor = colors.accent,
            unfocusedBorderColor = colors.separator,
            focusedContainerColor = colors.surfaceCanvas,
            unfocusedContainerColor = colors.surfaceCanvas,
            cursorColor = colors.accent,
        )

        OutlinedTextField(
            value = composer.title,
            onValueChange = { v -> onUpdate { it.copy(title = v, lastError = null) } },
            enabled = !locked,
            singleLine = true,
            keyboardOptions = ClarityProseKeyboardOptions,
            placeholder = {
                Text(ClarityStrings.spacesDraftTitlePlaceholder, style = type.bodySmall, color = colors.textSecondary)
            },
            textStyle = type.body.copy(color = colors.textPrimary, fontWeight = FontWeight.SemiBold),
            colors = fieldColors,
            shape = RoundedCornerShape(ClarityRadius.r6.dp),
            modifier = Modifier
                .fillMaxWidth()
                .trackTextInputFocus()
                .testTag("post_composer_title"),
        )

        if (composer.mode != PostComposerMode.CREATE_STANDALONE_DOC) {
            OutlinedTextField(
                value = composer.tagline,
                onValueChange = { v -> onUpdate { it.copy(tagline = v) } },
                enabled = !locked,
                singleLine = true,
                keyboardOptions = ClarityProseKeyboardOptions,
                placeholder = {
                    Text(ClarityStrings.spacesDraftTaglinePlaceholder, style = type.bodySmall, color = colors.textSecondary)
                },
                textStyle = type.bodySmall.copy(color = colors.textPrimary),
                colors = fieldColors,
                shape = RoundedCornerShape(ClarityRadius.r6.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .trackTextInputFocus(),
            )
        }

        if (composer.kind == FfiPostDraftKind.LINK && composer.mode != PostComposerMode.EDIT_POST) {
            OutlinedTextField(
                value = composer.linkUrl,
                onValueChange = { v -> onUpdate { it.copy(linkUrl = v, lastError = null) } },
                enabled = !locked,
                singleLine = true,
                keyboardOptions = ClarityUrlKeyboardOptions,
                placeholder = {
                    Text(ClarityStrings.spacesDraftLinkPlaceholder, style = type.bodySmall, color = colors.textSecondary)
                },
                textStyle = type.bodySmall.copy(color = colors.textPrimary),
                colors = fieldColors,
                shape = RoundedCornerShape(ClarityRadius.r6.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .trackTextInputFocus(),
            )
        }

        val bodyValue = if (composer.kind == FfiPostDraftKind.MEMO && composer.mode != PostComposerMode.EDIT_POST) {
            composer.initialMarkdown
        } else {
            composer.description
        }
        OutlinedTextField(
            value = bodyValue,
            onValueChange = { v ->
                if (composer.kind == FfiPostDraftKind.MEMO && composer.mode != PostComposerMode.EDIT_POST) {
                    onUpdate { it.copy(initialMarkdown = v) }
                } else {
                    onUpdate { it.copy(description = v) }
                }
            },
            enabled = !locked,
            keyboardOptions = ClarityProseKeyboardOptions,
            minLines = 3,
            maxLines = 7,
            placeholder = {
                Text(ClarityStrings.spacesDraftBodyPlaceholder, style = type.bodySmall, color = colors.textSecondary)
            },
            textStyle = type.bodySmall.copy(color = colors.textPrimary),
            colors = fieldColors,
            shape = RoundedCornerShape(ClarityRadius.r6.dp),
            modifier = Modifier
                .fillMaxWidth()
                .trackTextInputFocus()
                .testTag("post_composer_body"),
        )

        if (composer.supportsDraftAutosave) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 48.dp),
            ) {
                Text(
                    text = ClarityStrings.spacesDraftNotifyMembers,
                    style = type.bodySmall,
                    color = colors.textPrimary,
                )
                Switch(
                    checked = composer.notifyMembers,
                    enabled = !locked,
                    onCheckedChange = { checked -> onUpdate { it.copy(notifyMembers = checked) } },
                )
            }
        }

        HorizontalDivider(color = colors.separator)

        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            if (composer.supportsDraftAutosave && composer.draftId.isNotBlank()) {
                TextButton(
                    onClick = onDiscardDraft,
                    enabled = !locked,
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Text(
                        text = ClarityStrings.spacesDraftDiscard,
                        style = type.caption.copy(fontWeight = FontWeight.Medium),
                        color = colors.danger,
                    )
                }
            }
            if (composer.supportsDraftAutosave) {
                OutlinedButton(
                    onClick = onSaveDraft,
                    enabled = !locked && composer.title.isNotBlank(),
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Text(
                        text = ClarityStrings.spacesDraftSave,
                        style = type.caption.copy(fontWeight = FontWeight.Medium),
                        color = colors.textPrimary,
                    )
                }
            }
            Spacer(Modifier.weight(1f))
            Button(
                onClick = onSubmit,
                enabled = !locked && composer.title.isNotBlank(),
                colors = ButtonDefaults.buttonColors(
                    containerColor = colors.accent,
                    contentColor = colors.textOnAccent,
                ),
                shape = RoundedCornerShape(ClarityRadius.r10.dp),
                modifier = Modifier.heightIn(min = 48.dp),
            ) {
                if (locked) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(15.dp),
                        strokeWidth = 2.dp,
                        color = colors.textOnAccent,
                    )
                    Spacer(Modifier.width(8.dp))
                }
                Text(
                    text = primaryLabel,
                    style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold),
                )
            }
        }
    }
}

/**
 * Confirmation dialog before permanently deleting a Post (`can.delete`).
 */
@Composable
fun PostDeleteConfirmDialog(
    post: FfiPostItem,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = colors.surfaceOverlay,
        title = {
            Text(
                text = ClarityStrings.spacesPostDelete,
                style = type.title,
                color = colors.textPrimary,
            )
        },
        text = {
            Text(
                text = "${ClarityStrings.spacesPostDeleteConfirm}\n\n${post.title}",
                style = type.bodySmall,
                color = colors.textSecondary,
            )
        },
        confirmButton = {
            Button(
                onClick = onConfirm,
                colors = ButtonDefaults.buttonColors(
                    containerColor = colors.danger,
                    contentColor = colors.textOnAccent,
                ),
                modifier = Modifier.heightIn(min = 48.dp),
            ) {
                Text(ClarityStrings.spacesPostDelete)
            }
        },
        dismissButton = {
            TextButton(
                onClick = onDismiss,
                modifier = Modifier.heightIn(min = 48.dp),
            ) {
                Text(ClarityStrings.signinCancel, color = colors.textPrimary)
            }
        },
    )
}

/**
 * Native Space Membership Application form (`SpaceDetail.applicationForm` + `applyToSpace`, `WP-M7-2b`).
 * Renders `applicationForm.description`, every question with `explanation`, required marker,
 * and live `maxLength` counter. Keys answers by the VERBATIM `q.question` string!
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SpaceApplicationSheet(
    state: SpaceApplicationDialogState,
    isCompact: Boolean,
    onAnswerChanged: (verbatimQuestion: String, value: String) -> Unit,
    onSubmit: () -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = ClarityTheme.colors
    if (isCompact) {
        ModalBottomSheet(
            onDismissRequest = { if (!state.isSubmitting) onDismiss() },
            sheetState = rememberModalBottomSheetState(
                skipPartiallyExpanded = true,
                confirmValueChange = { target -> target != SheetValue.Hidden || !state.isSubmitting },
            ),
            containerColor = colors.surfaceOverlay,
        ) {
            SpaceApplicationBody(
                state = state,
                showCloseButton = false,
                onAnswerChanged = onAnswerChanged,
                onSubmit = onSubmit,
                onDismiss = onDismiss,
                modifier = Modifier
                    .fillMaxWidth()
                    .navigationBarsPadding()
                    .imePadding(),
            )
        }
    } else {
        Dialog(
            onDismissRequest = { if (!state.isSubmitting) onDismiss() },
            properties = DialogProperties(usePlatformDefaultWidth = false),
        ) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .fillMaxSize()
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                        onClick = { if (!state.isSubmitting) onDismiss() },
                    )
                    .padding(24.dp),
            ) {
                Box(
                    modifier = Modifier
                        .widthIn(min = 500.dp, max = 620.dp)
                        .heightIn(max = 660.dp)
                        .clip(RoundedCornerShape(ClarityRadius.r14.dp))
                        .background(colors.surfaceOverlay)
                        .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r14.dp))
                        .clickable(
                            interactionSource = remember { MutableInteractionSource() },
                            indication = null,
                            onClick = {},
                        ),
                ) {
                    SpaceApplicationBody(
                        state = state,
                        showCloseButton = true,
                        onAnswerChanged = onAnswerChanged,
                        onSubmit = onSubmit,
                        onDismiss = onDismiss,
                    )
                }
            }
        }
    }
}

@Composable
private fun SpaceApplicationBody(
    state: SpaceApplicationDialogState,
    showCloseButton: Boolean,
    onAnswerChanged: (verbatimQuestion: String, value: String) -> Unit,
    onSubmit: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val orderedQuestions = state.form.questions.sortedBy { it.sortOrder }
    val allRequiredAnswered = orderedQuestions.all { q ->
        !q.required || state.answersByQuestion[q.question].orEmpty().trim().isNotEmpty()
    }
    val allWithinLimit = if (orderedQuestions.isEmpty()) {
        val msgMax = state.form.messageMaxLength.toInt()
        val msg = state.answersByQuestion[""].orEmpty()
        msgMax <= 0 || msg.codePointCount(0, msg.length) <= msgMax
    } else {
        orderedQuestions.all { q ->
            val maxLen = q.maxLength.toInt()
            val ans = state.answersByQuestion[q.question].orEmpty()
            maxLen <= 0 || ans.codePointCount(0, ans.length) <= maxLen
        }
    }
    val fieldColors = OutlinedTextFieldDefaults.colors(
        focusedBorderColor = colors.accent,
        unfocusedBorderColor = colors.separator,
        focusedContainerColor = colors.surfaceCanvas,
        unfocusedContainerColor = colors.surfaceCanvas,
        cursorColor = colors.accent,
    )

    Column(
        verticalArrangement = Arrangement.spacedBy(12.dp),
        modifier = modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = ClaritySpace.s20.dp, vertical = ClaritySpace.s16.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = ClarityStrings.spacesApplyToJoin,
                    style = type.title,
                    color = colors.textPrimary,
                )
                Text(
                    text = state.spaceTitle,
                    style = type.caption,
                    color = colors.textSecondary,
                )
            }
            if (showCloseButton) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .clickable(enabled = !state.isSubmitting, onClick = onDismiss)
                        .semantics { contentDescription = ClarityStrings.inspectorClose },
                ) {
                    ClarityIconView(icon = ClarityIcon.ActionClose, size = 16.dp, tint = colors.textSecondary)
                }
            }
        }

        state.form.description?.takeIf { it.isNotBlank() }?.let { desc ->
            Text(text = desc, style = type.bodySmall, color = colors.textSecondary)
        }

        state.errorMessage?.takeIf { it.isNotBlank() }?.let { err ->
            Text(
                text = err,
                style = type.caption,
                color = colors.danger,
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                    .background(colors.danger.copy(alpha = 0.12f))
                    .padding(horizontal = 12.dp, vertical = 8.dp),
            )
        }

        if (orderedQuestions.isEmpty()) {
            val msg = state.answersByQuestion[""].orEmpty()
            val maxLen = state.form.messageMaxLength.toInt()
            OutlinedTextField(
                value = msg,
                onValueChange = { onAnswerChanged("", it) },
                enabled = !state.isSubmitting,
                keyboardOptions = ClarityProseKeyboardOptions,
                minLines = 3,
                maxLines = 6,
                placeholder = {
                    Text(ClarityStrings.spacesApplyMessagePlaceholder, style = type.bodySmall, color = colors.textSecondary)
                },
                textStyle = type.bodySmall.copy(color = colors.textPrimary),
                colors = fieldColors,
                shape = RoundedCornerShape(ClarityRadius.r6.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .trackTextInputFocus(),
            )
            if (maxLen > 0) {
                val cpCount = msg.codePointCount(0, msg.length)
                Text(
                    text = "$cpCount / $maxLen",
                    style = type.badge,
                    color = if (cpCount > maxLen) colors.danger else colors.textSecondary,
                )
            }
        } else {
            orderedQuestions.forEachIndexed { idx, q ->
                val answer = state.answersByQuestion[q.question].orEmpty()
                val maxLen = q.maxLength.toInt()
                val cpCount = answer.codePointCount(0, answer.length)
                val over = maxLen > 0 && cpCount > maxLen
                Column(verticalArrangement = Arrangement.spacedBy(4.dp), modifier = Modifier.fillMaxWidth()) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Text(
                            text = q.question.trim() + if (q.required) " *" else "",
                            style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.textPrimary,
                            modifier = Modifier.weight(1f),
                        )
                        if (maxLen > 0) {
                            Text(
                                text = "$cpCount / $maxLen",
                                style = type.badge,
                                color = if (over) colors.danger else colors.textSecondary,
                            )
                        }
                    }
                    q.explanation?.takeIf { it.isNotBlank() }?.let { expl ->
                        Text(text = expl, style = type.caption, color = colors.textSecondary)
                    }
                    OutlinedTextField(
                        value = answer,
                        onValueChange = { onAnswerChanged(q.question, it) },
                        enabled = !state.isSubmitting,
                        keyboardOptions = ClarityProseKeyboardOptions,
                        minLines = 2,
                        maxLines = 5,
                        textStyle = type.bodySmall.copy(color = colors.textPrimary),
                        isError = over,
                        colors = fieldColors,
                        shape = RoundedCornerShape(ClarityRadius.r6.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .trackTextInputFocus()
                            .testTag("space_apply_question_$idx"),
                    )
                }
            }
        }

        HorizontalDivider(color = colors.separator)

        Row(
            horizontalArrangement = Arrangement.End,
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth(),
        ) {
            TextButton(
                onClick = onDismiss,
                enabled = !state.isSubmitting,
                modifier = Modifier.heightIn(min = 48.dp),
            ) {
                Text(ClarityStrings.signinCancel, color = colors.textPrimary)
            }
            Spacer(Modifier.width(8.dp))
            Button(
                onClick = onSubmit,
                enabled = !state.isSubmitting && allRequiredAnswered && allWithinLimit,
                colors = ButtonDefaults.buttonColors(
                    containerColor = colors.accent,
                    contentColor = colors.textOnAccent,
                ),
                shape = RoundedCornerShape(ClarityRadius.r10.dp),
                modifier = Modifier.heightIn(min = 48.dp),
            ) {
                if (state.isSubmitting) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(15.dp),
                        strokeWidth = 2.dp,
                        color = colors.textOnAccent,
                    )
                    Spacer(Modifier.width(8.dp))
                }
                Text(
                    text = ClarityStrings.spacesApplySubmit,
                    style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold),
                )
            }
        }
    }
}

/**
 * Native Server-Backed Scoped Search overlay (`searchAlkemio`, `WP-M7-2b`).
 * Supports Space / Stage / All Alkemio scope chips, optional category filter chips,
 * grouped result buckets, and cursor-based pagination.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AlkemioSearchOverlay(
    search: AlkemioSearchState,
    activeSpaceName: String?,
    activeStageName: String?,
    isCompact: Boolean,
    onQueryChanged: (String) -> Unit,
    onSelectScope: (AlkemioSearchScope) -> Unit,
    onSelectCategory: (String?) -> Unit,
    onLoadMore: () -> Unit,
    onOpenHit: (FfiAlkemioSearchHit) -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = ClarityTheme.colors
    if (isCompact) {
        ModalBottomSheet(
            onDismissRequest = onDismiss,
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = colors.surfaceOverlay,
        ) {
            AlkemioSearchContent(
                search = search,
                activeSpaceName = activeSpaceName,
                activeStageName = activeStageName,
                showCloseButton = false,
                onQueryChanged = onQueryChanged,
                onSelectScope = onSelectScope,
                onSelectCategory = onSelectCategory,
                onLoadMore = onLoadMore,
                onOpenHit = onOpenHit,
                onDismiss = onDismiss,
                modifier = Modifier
                    .fillMaxWidth()
                    .fillMaxHeight(0.88f)
                    .navigationBarsPadding()
                    .imePadding(),
            )
        }
    } else {
        Dialog(
            onDismissRequest = onDismiss,
            properties = DialogProperties(usePlatformDefaultWidth = false),
        ) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .fillMaxSize()
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                        onClick = onDismiss,
                    )
                    .padding(24.dp),
            ) {
                Box(
                    modifier = Modifier
                        .width(680.dp)
                        .height(640.dp)
                        .clip(RoundedCornerShape(ClarityRadius.r14.dp))
                        .background(colors.surfaceOverlay)
                        .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r14.dp))
                        .clickable(
                            interactionSource = remember { MutableInteractionSource() },
                            indication = null,
                            onClick = {},
                        ),
                ) {
                    AlkemioSearchContent(
                        search = search,
                        activeSpaceName = activeSpaceName,
                        activeStageName = activeStageName,
                        showCloseButton = true,
                        onQueryChanged = onQueryChanged,
                        onSelectScope = onSelectScope,
                        onSelectCategory = onSelectCategory,
                        onLoadMore = onLoadMore,
                        onOpenHit = onOpenHit,
                        onDismiss = onDismiss,
                        modifier = Modifier.fillMaxSize(),
                    )
                }
            }
        }
    }
}

@Composable
private fun AlkemioSearchContent(
    search: AlkemioSearchState,
    activeSpaceName: String?,
    activeStageName: String?,
    showCloseButton: Boolean,
    onQueryChanged: (String) -> Unit,
    onSelectScope: (AlkemioSearchScope) -> Unit,
    onSelectCategory: (String?) -> Unit,
    onLoadMore: () -> Unit,
    onOpenHit: (FfiAlkemioSearchHit) -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val placeholder = if (search.scope != AlkemioSearchScope.ALL && !activeSpaceName.isNullOrBlank()) {
        ClarityStrings.spacesSearchPlaceholder.replace("{space}", activeSpaceName)
    } else {
        ClarityStrings.spacesSearchAllPlaceholder
    }
    val categoryChips = listOf(
        null to ClarityStrings.spacesScopeAll,
        "SPACES" to ClarityStrings.spacesTitle,
        "COLLABORATION_TOOLS" to ClarityStrings.spacesScopeDocs,
        "FRAMINGS" to ClarityStrings.spacesScopePosts,
        "CONTRIBUTIONS" to ClarityStrings.spacesResponses,
        "CONTRIBUTORS" to ClarityStrings.spacesMembers,
    )

    Column(modifier = modifier.background(colors.surfaceOverlay)) {
        // Search Input Header
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = ClaritySpace.s16.dp, vertical = 10.dp),
        ) {
            OutlinedTextField(
                value = search.queryText,
                onValueChange = onQueryChanged,
                singleLine = true,
                keyboardOptions = ClaritySearchKeyboardOptions,
                leadingIcon = {
                    ClarityIconView(icon = ClarityIcon.ActionSearch, size = 16.dp, tint = colors.textSecondary)
                },
                trailingIcon = if (search.queryText.isNotEmpty()) {
                    {
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .size(48.dp)
                                .clickable { onQueryChanged("") }
                                .semantics { contentDescription = ClarityStrings.inspectorClose },
                        ) {
                            ClarityIconView(icon = ClarityIcon.ActionClose, size = 14.dp, tint = colors.textSecondary)
                        }
                    }
                } else {
                    null
                },
                placeholder = {
                    Text(placeholder, style = type.bodySmall, color = colors.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                },
                textStyle = type.bodySmall.copy(color = colors.textPrimary),
                shape = RoundedCornerShape(ClarityRadius.r10.dp),
                colors = OutlinedTextFieldDefaults.colors(
                    focusedBorderColor = colors.accent,
                    unfocusedBorderColor = colors.separator,
                    focusedContainerColor = colors.surfaceCanvas,
                    unfocusedContainerColor = colors.surfaceCanvas,
                    cursorColor = colors.accent,
                ),
                modifier = Modifier
                    .weight(1f)
                    .trackTextInputFocus()
                    .testTag("alkemio_scoped_search_input"),
            )
            if (showCloseButton) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .clickable(onClick = onDismiss)
                        .semantics { contentDescription = ClarityStrings.inspectorClose },
                ) {
                    ClarityIconView(icon = ClarityIcon.ActionClose, size = 16.dp, tint = colors.textSecondary)
                }
            }
        }

        // Scope Chips (Space / Stage / All Alkemio) with trailing fade cue when overflowing
        if (!activeSpaceName.isNullOrBlank()) {
            HorizontalScrollChipsWithFade(
                fadeColor = colors.surfaceOverlay,
                contentPadding = PaddingValues(horizontal = ClaritySpace.s16.dp),
            ) {
                val scopes = buildList {
                    add(AlkemioSearchScope.SPACE to activeSpaceName)
                    if (!activeStageName.isNullOrBlank()) {
                        add(AlkemioSearchScope.STAGE to activeStageName)
                    }
                    add(AlkemioSearchScope.ALL to ClarityStrings.spacesScopeAll)
                }
                scopes.forEach { (scope, label) ->
                    val selected = search.scope == scope
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                            .clickable { onSelectScope(scope) },
                    ) {
                        Text(
                            text = label,
                            style = type.caption.copy(fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium),
                            color = if (selected) colors.textOnAccent else colors.textPrimary,
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(if (selected) colors.accent else colors.surfaceRaised)
                                .border(1.dp, if (selected) colors.accent else colors.separator, CircleShape)
                                .padding(horizontal = 12.dp, vertical = 6.dp),
                        )
                    }
                }
            }
        }

        // Category Filter Chips with trailing fade + scroll chevron affordance
        HorizontalScrollChipsWithFade(
            fadeColor = colors.surfaceOverlay,
            contentPadding = PaddingValues(horizontal = ClaritySpace.s16.dp),
        ) {
            categoryChips.forEach { (cat, label) ->
                val selected = search.selectedCategory == cat
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                        .clickable { onSelectCategory(cat) },
                ) {
                    Text(
                        text = label,
                        style = type.badge.copy(fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium),
                        color = if (selected) colors.accentText else colors.textSecondary,
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(if (selected) colors.surfaceSelected else colors.surfaceCanvas)
                            .border(1.dp, if (selected) colors.accent else colors.separator, CircleShape)
                            .padding(horizontal = 10.dp, vertical = 5.dp),
                    )
                }
            }
        }

        HorizontalDivider(color = colors.separator)

        // Results
        Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
            val allHitsEmpty = search.buckets.all { it.hits.isEmpty() }
            when {
                search.isLoading -> {
                    CircularProgressIndicator(
                        modifier = Modifier.align(Alignment.Center).size(24.dp),
                        strokeWidth = 2.dp,
                        color = colors.accent,
                    )
                }
                !search.errorMessage.isNullOrBlank() && allHitsEmpty -> {
                    Text(
                        text = search.errorMessage,
                        style = type.secondary,
                        color = colors.danger,
                        modifier = Modifier.align(Alignment.Center).padding(ClaritySpace.s24.dp),
                    )
                }
                search.hasSearched && allHitsEmpty -> {
                    Text(
                        text = ClarityStrings.spacesSearchNoResults,
                        style = type.secondary,
                        color = colors.textSecondary,
                        modifier = Modifier.align(Alignment.Center).padding(ClaritySpace.s24.dp),
                    )
                }
                else -> {
                    LazyColumn(
                        contentPadding = PaddingValues(ClaritySpace.s16.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier.fillMaxSize(),
                    ) {
                        if (!search.errorMessage.isNullOrBlank()) {
                            item(key = "search-inline-error") {
                                Text(
                                    text = search.errorMessage,
                                    style = type.caption,
                                    color = colors.danger,
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                                        .background(colors.danger.copy(alpha = 0.12f))
                                        .padding(horizontal = 12.dp, vertical = 8.dp),
                                )
                            }
                        }
                        search.buckets.filter { it.hits.isNotEmpty() }.forEach { bucket ->
                            item(key = "cat-${bucket.category}") {
                                val label = formatSearchCategoryLabel(bucket.category)
                                val countSuffix = bucket.total?.let { " ($it)" } ?: ""
                                Text(
                                    text = "$label$countSuffix".uppercase(),
                                    style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                                    color = colors.textSecondary,
                                    modifier = Modifier.padding(top = 4.dp, bottom = 2.dp),
                                )
                            }
                            items(items = bucket.hits, key = { "hit-${bucket.category}-${it.id}" }) { hit ->
                                AlkemioSearchHitRow(hit = hit, onClick = { onOpenHit(hit) })
                            }
                        }
                        if (search.hasNextPage) {
                            item(key = "search-load-more") {
                                Box(contentAlignment = Alignment.Center, modifier = Modifier.fillMaxWidth()) {
                                    TextButton(
                                        onClick = onLoadMore,
                                        enabled = !search.isLoadingMore,
                                        modifier = Modifier.heightIn(min = 48.dp),
                                    ) {
                                        Text(
                                            text = ClarityStrings.feedLoadMore,
                                            style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                                            color = colors.accentText,
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun HorizontalScrollChipsWithFade(
    fadeColor: Color,
    modifier: Modifier = Modifier,
    contentPadding: PaddingValues = PaddingValues(0.dp),
    content: @Composable RowScope.() -> Unit,
) {
    val colors = ClarityTheme.colors
    val scrollState = rememberScrollState()
    Box(modifier = modifier.fillMaxWidth()) {
        Row(
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(scrollState)
                .padding(contentPadding)
                .padding(end = if (scrollState.canScrollForward) 28.dp else 0.dp),
            content = content,
        )
        if (scrollState.canScrollForward) {
            Box(
                contentAlignment = Alignment.CenterEnd,
                modifier = Modifier
                    .align(Alignment.CenterEnd)
                    .width(42.dp)
                    .height(48.dp)
                    .background(
                        Brush.horizontalGradient(
                            colors = listOf(Color.Transparent, fadeColor.copy(alpha = 0.92f), fadeColor),
                        ),
                    )
                    .padding(end = 4.dp),
            ) {
                ClarityIconView(
                    icon = ClarityIcon.ActionChevronRight,
                    size = 14.dp,
                    tint = colors.textSecondary,
                )
            }
        }
    }
}

@Composable
private fun AlkemioSearchHitRow(
    hit: FfiAlkemioSearchHit,
    onClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val shape = RoundedCornerShape(ClarityRadius.r10.dp)
    val icon = when (hit.documentKind) {
        DocumentKind.MEMO -> ClarityIcon.DocMemo
        DocumentKind.WHITEBOARD -> ClarityIcon.DocWhiteboard
        DocumentKind.OFFICE_SHEET -> ClarityIcon.DocOfficeSheet
        DocumentKind.OFFICE_SLIDES -> ClarityIcon.DocOfficeSlides
        DocumentKind.OFFICE_DRAWING -> ClarityIcon.DocOfficeDrawing
        DocumentKind.OFFICE_TEXT -> ClarityIcon.DocOfficeText
        DocumentKind.PDF -> ClarityIcon.ComposerFile
        else -> when (hit.entityType.uppercase()) {
            "SPACE", "SUBSPACE" -> ClarityIcon.NavSpaces
            "CALLOUT", "FRAMING" -> ClarityIcon.SpacesOutline
            else -> ClarityIcon.SpacesDiscussion
        }
    }

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 56.dp)
            .clip(shape)
            .background(colors.surfaceRaised)
            .border(1.dp, colors.separator, shape)
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 10.dp),
    ) {
        ClarityIconView(icon = icon, size = 18.dp, tint = colors.accentText)
        Column(verticalArrangement = Arrangement.spacedBy(2.dp), modifier = Modifier.weight(1f)) {
            Text(
                text = hit.title,
                style = type.rowTitle,
                color = colors.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            val meta = buildList {
                hit.spaceTitle?.takeIf { it.isNotBlank() }?.let { add(it) }
                hit.snippet?.takeIf { it.isNotBlank() }?.let { add(it) }
            }.joinToString(" · ")
            if (meta.isNotEmpty()) {
                Text(
                    text = meta,
                    style = type.secondary,
                    color = colors.textSecondary,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        ClarityIconView(icon = ClarityIcon.ActionChevronRight, size = 15.dp, tint = colors.textTertiary)
    }
}

private fun formatSearchCategoryLabel(category: String): String = when (category.uppercase()) {
    "SPACES" -> ClarityStrings.spacesTitle
    "COLLABORATION_TOOLS" -> ClarityStrings.spacesScopeDocs
    "FRAMINGS" -> ClarityStrings.spacesScopePosts
    "CONTRIBUTIONS" -> ClarityStrings.spacesResponses
    "CONTRIBUTORS" -> ClarityStrings.spacesMembers
    else -> category.replace('_', ' ').lowercase().replaceFirstChar { it.uppercase() }
}
