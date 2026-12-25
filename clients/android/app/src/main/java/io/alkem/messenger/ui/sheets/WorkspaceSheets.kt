package io.alkem.messenger.ui.sheets

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import io.alkem.messenger.core.AlkemioUiState
import io.alkem.messenger.core.FolderEditorTarget
import io.alkem.messenger.design.ClarityAvatar
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityPlainIdentifierKeyboardOptions
import io.alkem.messenger.design.ClarityProseKeyboardOptions
import io.alkem.messenger.design.ClaritySearchKeyboardOptions
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.platform.AvatarReadResult
import io.alkem.messenger.platform.MediaFileHelper
import kotlinx.coroutines.launch
import uniffi.alkemio_ffi.FfiChatFolderKind
import uniffi.alkemio_ffi.FfiQuickSwitcherKind

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NewChatBottomSheet(
    uiState: AlkemioUiState,
    onSearchUsers: (String) -> Unit,
    onStartDirect: (String) -> Unit,
    onCreateGroup: (name: String, topic: String?, inviteeActorIds: List<String>) -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    var isGroupMode by remember { mutableStateOf(false) }
    var searchQuery by remember { mutableStateOf("") }
    var groupName by remember { mutableStateOf("") }
    var groupTopic by remember { mutableStateOf("") }
    var selectedMemberIds by remember { mutableStateOf(setOf<String>()) }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = colors.surfaceOverlay,
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = ClaritySpace.s20.dp)
                .padding(bottom = ClaritySpace.s24.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(
                    text = if (isGroupMode) ClarityStrings.newChatNewGroup else ClarityStrings.newChatTitle,
                    style = type.title,
                    color = colors.textPrimary,
                    modifier = Modifier.weight(1f),
                )
                TextButton(onClick = { isGroupMode = !isGroupMode }) {
                    Text(
                        text = if (isGroupMode) "Direct Chat" else ClarityStrings.newChatNewGroup,
                        color = colors.accent,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }

            if (isGroupMode) {
                OutlinedTextField(
                    value = groupName,
                    onValueChange = { groupName = it },
                    placeholder = { Text(ClarityStrings.newChatGroupNamePlaceholder) },
                    singleLine = true,
                    keyboardOptions = ClarityProseKeyboardOptions,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = groupTopic,
                    onValueChange = { groupTopic = it },
                    placeholder = { Text(ClarityStrings.newChatGroupTopicPlaceholder) },
                    singleLine = true,
                    keyboardOptions = ClarityProseKeyboardOptions,
                    modifier = Modifier.fillMaxWidth(),
                )
            }

            OutlinedTextField(
                value = searchQuery,
                onValueChange = {
                    searchQuery = it
                    onSearchUsers(it)
                },
                placeholder = { Text(ClarityStrings.newChatSearchPlaceholder) },
                singleLine = true,
                keyboardOptions = ClaritySearchKeyboardOptions,
                modifier = Modifier.fillMaxWidth(),
            )

            if (uiState.isSearchingDirectory) {
                Box(contentAlignment = Alignment.Center, modifier = Modifier.fillMaxWidth().padding(12.dp)) {
                    CircularProgressIndicator(color = colors.accent, strokeWidth = 2.dp, modifier = Modifier.size(20.dp))
                }
            } else if (uiState.directorySearchResults.isEmpty() && searchQuery.isNotBlank()) {
                Text(
                    text = ClarityStrings.newChatNoResults.replace("{query}", searchQuery),
                    style = type.secondary,
                    color = colors.textSecondary,
                )
            } else {
                LazyColumn(
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                    modifier = Modifier.heightIn(max = 260.dp),
                ) {
                    items(uiState.directorySearchResults, key = { it.actorId }) { user ->
                        val isSelected = selectedMemberIds.contains(user.actorId)
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                                .clickable {
                                    if (isGroupMode) {
                                        selectedMemberIds = if (isSelected) {
                                            selectedMemberIds - user.actorId
                                        } else {
                                            selectedMemberIds + user.actorId
                                        }
                                    } else {
                                        onStartDirect(user.actorId)
                                    }
                                }
                                .padding(horizontal = 8.dp, vertical = 8.dp),
                        ) {
                            ClarityAvatar(
                                monogram = user.avatarMonogram,
                                colorIndex = user.avatarColorIndex,
                                size = 38.dp,
                                localImagePath = user.avatarMxc?.let { uiState.mediaPathCache[it] },
                                presenceBorderColor = colors.surfaceOverlay,
                            )
                            Text(
                                text = user.displayName?.takeIf { it.isNotBlank() } ?: user.matrixUserId,
                                style = type.rowTitle,
                                color = colors.textPrimary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f),
                            )
                            if (isGroupMode) {
                                Checkbox(
                                    checked = isSelected,
                                    onCheckedChange = { checked ->
                                        selectedMemberIds = if (checked) {
                                            selectedMemberIds + user.actorId
                                        } else {
                                            selectedMemberIds - user.actorId
                                        }
                                    },
                                )
                            }
                        }
                    }
                }
            }

            if (isGroupMode) {
                Button(
                    onClick = { onCreateGroup(groupName, groupTopic, selectedMemberIds.toList()) },
                    enabled = groupName.isNotBlank(),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = colors.accent,
                        contentColor = colors.textOnAccent,
                    ),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(ClarityStrings.newChatCreate)
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FolderEditorBottomSheet(
    target: FolderEditorTarget,
    uiState: AlkemioUiState,
    onCreate: (title: String, iconEmoji: String?, roomIds: List<String>) -> Unit,
    onUpdate: (folderId: String, title: String, iconEmoji: String?, isHidden: Boolean, showsUnreadCount: Boolean, roomIds: Set<String>) -> Unit,
    onDelete: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val editing = (target as? FolderEditorTarget.Edit)?.summary

    var title by remember(target) { mutableStateOf(editing?.folder?.title.orEmpty()) }
    var iconEmoji by remember(target) { mutableStateOf(editing?.folder?.iconEmoji.orEmpty()) }
    var showsUnread by remember(target) { mutableStateOf(editing?.folder?.showsUnreadCount ?: true) }
    var isHidden by remember(target) { mutableStateOf(editing?.folder?.isHidden ?: false) }
    var selectedRoomIds by remember(target) {
        mutableStateOf(
            if (editing != null) {
                uiState.allNonArchivedRooms.filter { it.folderIds.contains(editing.folder.id) }.map { it.id }.toSet()
            } else {
                emptySet()
            },
        )
    }
    var confirmDelete by remember { mutableStateOf(false) }

    val emojiChoices = listOf("", "⚡", "💼", "🌿", "⭐", "📌", "🎯", "💬", "🔔", "🚀")

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = colors.surfaceOverlay,
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = ClaritySpace.s20.dp)
                .padding(bottom = ClaritySpace.s24.dp),
        ) {
            Text(
                text = if (editing != null) ClarityStrings.foldersEditFolder else ClarityStrings.foldersNewFolder,
                style = type.title,
                color = colors.textPrimary,
            )

            OutlinedTextField(
                value = title,
                onValueChange = { title = it },
                placeholder = { Text(ClarityStrings.foldersNamePlaceholder) },
                singleLine = true,
                keyboardOptions = ClarityProseKeyboardOptions,
                modifier = Modifier.fillMaxWidth(),
            )

            LazyRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                items(emojiChoices) { choice ->
                    val isSel = iconEmoji == choice
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .size(38.dp)
                            .clip(CircleShape)
                            .background(if (isSel) colors.surfaceSelected else colors.surfaceRaised)
                            .border(1.dp, if (isSel) colors.accent else colors.separator, CircleShape)
                            .clickable { iconEmoji = choice },
                    ) {
                        Text(text = choice.ifEmpty { "—" }, style = type.bodySmall, color = colors.textPrimary)
                    }
                }
            }

            if (editing != null) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(text = ClarityStrings.foldersShowUnreadCount, style = type.bodySmall, color = colors.textPrimary, modifier = Modifier.weight(1f))
                    Switch(checked = showsUnread, onCheckedChange = { showsUnread = it })
                }
                if (editing.folder.kind != FfiChatFolderKind.ALL) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Text(text = ClarityStrings.foldersHideFolder, style = type.bodySmall, color = colors.textPrimary, modifier = Modifier.weight(1f))
                        Switch(checked = isHidden, onCheckedChange = { isHidden = it })
                    }
                }
            }

            if (editing == null || editing.folder.kind == FfiChatFolderKind.CUSTOM) {
                Text(text = ClarityStrings.foldersSelectChats, style = type.caption, color = colors.textSecondary)
                LazyColumn(
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                    modifier = Modifier.heightIn(max = 200.dp),
                ) {
                    items(uiState.allNonArchivedRooms, key = { it.id }) { room ->
                        val checked = selectedRoomIds.contains(room.id)
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                                .clickable {
                                    selectedRoomIds = if (checked) selectedRoomIds - room.id else selectedRoomIds + room.id
                                }
                                .padding(vertical = 4.dp),
                        ) {
                            Checkbox(
                                checked = checked,
                                onCheckedChange = { c ->
                                    selectedRoomIds = if (c) selectedRoomIds + room.id else selectedRoomIds - room.id
                                },
                            )
                            Text(
                                text = room.title,
                                style = type.bodySmall,
                                color = colors.textPrimary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
            }

            Row(
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                if (editing != null && editing.folder.kind == FfiChatFolderKind.CUSTOM) {
                    OutlinedButton(
                        onClick = { confirmDelete = true },
                        modifier = Modifier.weight(1f),
                    ) {
                        Text(ClarityStrings.foldersDeleteFolder, color = colors.danger)
                    }
                }
                Button(
                    onClick = {
                        if (editing != null) {
                            onUpdate(
                                editing.folder.id,
                                title,
                                iconEmoji.takeIf { it.isNotBlank() },
                                isHidden,
                                showsUnread,
                                selectedRoomIds,
                            )
                        } else {
                            onCreate(title, iconEmoji.takeIf { it.isNotBlank() }, selectedRoomIds.toList())
                        }
                    },
                    enabled = editing != null || title.isNotBlank(),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = colors.accent,
                        contentColor = colors.textOnAccent,
                    ),
                    modifier = Modifier.weight(1f),
                ) {
                    Text(if (editing != null) ClarityStrings.mediaSave else ClarityStrings.newChatCreate)
                }
            }
        }
    }

    if (confirmDelete && editing != null) {
        AlertDialog(
            onDismissRequest = { confirmDelete = false },
            containerColor = colors.surfaceOverlay,
            title = { Text(ClarityStrings.foldersDeleteFolder, style = type.title, color = colors.textPrimary) },
            text = { Text(ClarityStrings.foldersDeleteFolderConfirm, style = type.bodySmall, color = colors.textSecondary) },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmDelete = false
                        onDelete(editing.folder.id)
                    },
                ) {
                    Text(ClarityStrings.foldersDeleteFolder, color = colors.danger, fontWeight = FontWeight.SemiBold)
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmDelete = false }) {
                    Text(ClarityStrings.signinCancel, color = colors.textSecondary)
                }
            },
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ProfileEditorBottomSheet(
    uiState: AlkemioUiState,
    onSaveProfile: (displayName: String, tagline: String?, description: String?) -> Unit,
    onUploadAvatar: (bytes: ByteArray, mimeType: String, filename: String) -> Unit,
    onRemoveAvatar: () -> Unit,
    onError: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val profile = uiState.myProfile

    var displayName by remember(profile) { mutableStateOf(profile?.displayName.orEmpty()) }
    var tagline by remember(profile) { mutableStateOf(profile?.tagline.orEmpty()) }
    var bio by remember(profile) { mutableStateOf(profile?.description.orEmpty()) }
    var nameError by remember { mutableStateOf<String?>(null) }

    val avatarPickerLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.PickVisualMedia(),
    ) { uri ->
        if (uri != null) {
            scope.launch {
                when (val result = MediaFileHelper.readAvatarBytesGuarded(context, uri)) {
                    is AvatarReadResult.Success -> onUploadAvatar(result.bytes, result.mimeType, result.filename)
                    is AvatarReadResult.Error -> onError(result.message)
                }
            }
        }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = colors.surfaceOverlay,
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = ClaritySpace.s20.dp)
                .padding(bottom = ClaritySpace.s24.dp),
        ) {
            Text(text = ClarityStrings.profileEdit, style = type.title, color = colors.textPrimary)

            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                ClarityAvatar(
                    monogram = profile?.avatarMonogram ?: "ME",
                    colorIndex = profile?.avatarColorIndex ?: 0u,
                    size = 64.dp,
                    localImagePath = profile?.avatarMxcUri?.let { uiState.mediaPathCache[it] },
                    presenceBorderColor = colors.surfaceOverlay,
                )
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (uiState.isUploadingAvatar) {
                        Text(text = ClarityStrings.profileUploadingPhoto, style = type.caption, color = colors.accent)
                    } else {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            OutlinedButton(
                                onClick = {
                                    avatarPickerLauncher.launch(
                                        PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly),
                                    )
                                },
                            ) {
                                Text(ClarityStrings.profileChoosePhoto)
                            }
                            if (!profile?.avatarMxcUri.isNullOrBlank()) {
                                TextButton(onClick = onRemoveAvatar) {
                                    Text(ClarityStrings.profileRemovePhoto, color = colors.danger)
                                }
                            }
                        }
                    }
                }
            }

            OutlinedTextField(
                value = displayName,
                onValueChange = {
                    displayName = it
                    nameError = null
                },
                label = { Text("Display name") },
                isError = nameError != null,
                singleLine = true,
                keyboardOptions = ClarityPlainIdentifierKeyboardOptions,
                modifier = Modifier.fillMaxWidth(),
            )
            if (nameError != null) {
                Text(text = nameError!!, style = type.caption, color = colors.danger)
            }

            OutlinedTextField(
                value = tagline,
                onValueChange = { tagline = it },
                label = { Text("Tagline") },
                singleLine = true,
                keyboardOptions = ClarityProseKeyboardOptions,
                modifier = Modifier.fillMaxWidth(),
            )

            OutlinedTextField(
                value = bio,
                onValueChange = { bio = it },
                label = { Text("Bio") },
                maxLines = 4,
                keyboardOptions = ClarityProseKeyboardOptions,
                modifier = Modifier.fillMaxWidth(),
            )

            Button(
                onClick = {
                    if (displayName.isBlank()) {
                        nameError = ClarityStrings.profileDisplayNameEmptyError
                    } else {
                        onSaveProfile(displayName, tagline, bio)
                    }
                },
                colors = ButtonDefaults.buttonColors(
                    containerColor = colors.accent,
                    contentColor = colors.textOnAccent,
                ),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(ClarityStrings.mediaSave)
            }
        }
    }
}

@Composable
fun QuickSwitcherDialog(
    uiState: AlkemioUiState,
    onQueryChanged: (String) -> Unit,
    onSelectRoom: (String) -> Unit,
    onSelectFolder: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    var query by remember { mutableStateOf("") }

    Dialog(onDismissRequest = onDismiss) {
        Column(
            verticalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(ClarityRadius.r14.dp))
                .background(colors.surfaceOverlay)
                .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r14.dp))
                .padding(16.dp),
        ) {
            OutlinedTextField(
                value = query,
                onValueChange = {
                    query = it
                    onQueryChanged(it)
                },
                placeholder = { Text(ClarityStrings.quickSwitcherPlaceholder) },
                singleLine = true,
                keyboardOptions = ClaritySearchKeyboardOptions,
                modifier = Modifier.fillMaxWidth(),
            )

            LazyColumn(
                verticalArrangement = Arrangement.spacedBy(4.dp),
                modifier = Modifier.height(280.dp),
            ) {
                items(uiState.quickSwitcherResults, key = { "${it.kind}-${it.id}" }) { item ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                            .clickable {
                                if (item.kind == FfiQuickSwitcherKind.FOLDER) {
                                    onSelectFolder(item.id)
                                } else {
                                    onSelectRoom(item.id)
                                }
                            }
                            .padding(horizontal = 10.dp, vertical = 8.dp),
                    ) {
                        if (item.kind == FfiQuickSwitcherKind.FOLDER) {
                            ClarityIconView(icon = ClarityIcon.ActionFolder, size = 20.dp, tint = colors.accent)
                        } else {
                            ClarityAvatar(
                                monogram = item.avatarMonogram,
                                colorIndex = item.avatarColorIndex,
                                size = 32.dp,
                                localImagePath = item.avatarMxc?.let { uiState.mediaPathCache[it] },
                                presenceBorderColor = colors.surfaceOverlay,
                            )
                        }
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = item.title,
                                style = type.rowTitle,
                                color = colors.textPrimary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            if (!item.subtitle.isNullOrBlank()) {
                                Text(
                                    text = item.subtitle!!,
                                    style = type.caption,
                                    color = colors.textSecondary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                    }
                }
            }

            HorizontalDivider(color = colors.separator)
            Text(
                text = ClarityStrings.quickSwitcherFooterHint,
                style = type.badge,
                color = colors.textTertiary,
            )
        }
    }
}
