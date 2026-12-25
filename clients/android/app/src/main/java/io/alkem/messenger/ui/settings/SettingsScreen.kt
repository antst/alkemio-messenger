package io.alkem.messenger.ui.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.alkem.messenger.BuildConfig
import io.alkem.messenger.core.AlkemioUiState
import io.alkem.messenger.design.ClarityAvatar
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityTheme
import uniffi.alkemio_ffi.FfiAccountPrivacySettings
import uniffi.alkemio_ffi.FfiAppPreferences
import uniffi.alkemio_ffi.FfiAppearancePreference
import uniffi.alkemio_ffi.FfiNotificationScope
import uniffi.alkemio_ffi.FfiProfileVisibility
import uniffi.alkemio_ffi.FfiSyncStatus
import uniffi.alkemio_ffi.FfiUserContactPolicy

/**
 * Single-column Clarity Mobile Settings (and tablet dialog content).
 *
 * Strictly uses mobile copy (`"Enable notifications"`, never `"Enable desktop notifications"`),
 * provides Light / Dark / System + High Contrast appearance toggles, notification preferences,
 * privacy switches, connection summary, and confirmed Sign Out.
 */
@Composable
fun SettingsScreen(
    uiState: AlkemioUiState,
    showCloseButton: Boolean,
    onClose: () -> Unit,
    onOpenProfileEditor: () -> Unit,
    onUpdatePreferences: ((FfiAppPreferences) -> FfiAppPreferences) -> Unit,
    onUpdateAccountPrivacy: ((FfiAccountPrivacySettings) -> FfiAccountPrivacySettings) -> Unit,
    onToggleHighContrast: (Boolean) -> Unit,
    onSignOut: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    var showSignOutDialog by remember { mutableStateOf(false) }

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(colors.surfaceCanvas),
    ) {
        // Header
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = ClaritySpace.s16.dp, vertical = 12.dp),
        ) {
            Text(
                text = ClarityStrings.settingsTitle,
                style = if (showCloseButton) type.title else type.display,
                color = colors.textPrimary,
                modifier = Modifier.weight(1f),
            )
            if (showCloseButton) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(34.dp)
                        .clip(CircleShape)
                        .clickable(onClick = onClose),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ActionClose,
                        size = 16.dp,
                        tint = colors.textSecondary,
                        contentDescription = ClarityStrings.inspectorClose,
                    )
                }
            }
        }

        HorizontalDivider(color = colors.separator)

        Column(
            verticalArrangement = Arrangement.spacedBy(ClaritySpace.s16.dp),
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(ClaritySpace.s16.dp),
        ) {
            // Profile Summary Card
            val profile = uiState.myProfile
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(ClaritySpace.s12.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(ClarityRadius.r14.dp))
                    .background(colors.surfaceRaised)
                    .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r14.dp))
                    .clickable(onClick = onOpenProfileEditor)
                    .padding(ClaritySpace.s16.dp),
            ) {
                ClarityAvatar(
                    monogram = profile?.avatarMonogram ?: "ME",
                    colorIndex = profile?.avatarColorIndex ?: 0u,
                    size = 48.dp,
                    localImagePath = profile?.avatarMxcUri?.let { uiState.mediaPathCache[it] },
                    presenceBorderColor = colors.surfaceRaised,
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = profile?.displayName?.takeIf { it.isNotBlank() } ?: "Alkemio Account",
                        style = type.rowTitle,
                        color = colors.textPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        text = if (uiState.isDemoMode) {
                            "Demo Workspace · ${uiState.connectionConfig.homeserverUrl}"
                        } else {
                            uiState.connectionConfig.homeserverUrl
                        },
                        style = type.caption,
                        color = colors.textSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                SyncStatusPill(uiState.syncStatus)
            }

            // Appearance Card (Light / Dark / System + High Contrast)
            SettingsSectionLabel(ClarityStrings.settingsAppearance)
            SettingsCard {
                Column(
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                    modifier = Modifier.padding(ClaritySpace.s16.dp),
                ) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        val current = uiState.appPreferences.appearance
                        AppearanceOptionChip(
                            label = ClarityStrings.settingsAppearanceSystem,
                            selected = current == FfiAppearancePreference.SYSTEM,
                            onClick = {
                                onUpdatePreferences { it.copy(appearance = FfiAppearancePreference.SYSTEM) }
                            },
                            modifier = Modifier.weight(1f),
                        )
                        AppearanceOptionChip(
                            label = ClarityStrings.settingsAppearanceLight,
                            selected = current == FfiAppearancePreference.LIGHT,
                            onClick = {
                                onUpdatePreferences { it.copy(appearance = FfiAppearancePreference.LIGHT) }
                            },
                            modifier = Modifier.weight(1f),
                        )
                        AppearanceOptionChip(
                            label = ClarityStrings.settingsAppearanceDark,
                            selected = current == FfiAppearancePreference.DARK,
                            onClick = {
                                onUpdatePreferences { it.copy(appearance = FfiAppearancePreference.DARK) }
                            },
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
                HorizontalDivider(color = colors.separator)
                SettingsToggleRow(
                    title = "High contrast",
                    subtitle = "Stronger borders and text contrast",
                    checked = uiState.highContrastEnabled,
                    onCheckedChange = onToggleHighContrast,
                )
            }

            // Notifications Card (Mobile copy: "Enable notifications" — never "desktop")
            SettingsSectionLabel(ClarityStrings.settingsTabNotifications)
            SettingsCard {
                SettingsToggleRow(
                    title = "Enable notifications",
                    subtitle = ClarityStrings.settingsNotificationsLocalNote,
                    checked = uiState.appPreferences.notificationsEnabled,
                    onCheckedChange = { enabled ->
                        onUpdatePreferences { it.copy(notificationsEnabled = enabled) }
                    },
                )
                HorizontalDivider(color = colors.separator)
                Column(
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.padding(ClaritySpace.s16.dp),
                ) {
                    Text(
                        text = ClarityStrings.settingsNotificationsScope,
                        style = type.bodySmall,
                        color = colors.textPrimary,
                    )
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        val scope = uiState.appPreferences.notificationScope
                        AppearanceOptionChip(
                            label = ClarityStrings.settingsNotificationsScopeAll,
                            selected = scope == FfiNotificationScope.ALL_MESSAGES,
                            onClick = {
                                onUpdatePreferences { it.copy(notificationScope = FfiNotificationScope.ALL_MESSAGES) }
                            },
                            modifier = Modifier.weight(1.05f),
                        )
                        AppearanceOptionChip(
                            label = ClarityStrings.settingsNotificationsScopeMentions,
                            selected = scope == FfiNotificationScope.MENTIONS_AND_PEOPLE,
                            onClick = {
                                onUpdatePreferences { it.copy(notificationScope = FfiNotificationScope.MENTIONS_AND_PEOPLE) }
                            },
                            modifier = Modifier.weight(1.35f),
                        )
                        AppearanceOptionChip(
                            label = ClarityStrings.settingsNotificationsScopeOff,
                            selected = scope == FfiNotificationScope.NOTHING,
                            onClick = {
                                onUpdatePreferences { it.copy(notificationScope = FfiNotificationScope.NOTHING) }
                            },
                            modifier = Modifier.weight(0.85f),
                        )
                    }
                }
                HorizontalDivider(color = colors.separator)
                SettingsToggleRow(
                    title = ClarityStrings.settingsNotificationsShowPreview,
                    checked = uiState.appPreferences.showMessagePreview,
                    onCheckedChange = { show ->
                        onUpdatePreferences { it.copy(showMessagePreview = show) }
                    },
                )
                HorizontalDivider(color = colors.separator)
                SettingsToggleRow(
                    title = ClarityStrings.settingsNotificationsPlaySound,
                    checked = uiState.appPreferences.playSound,
                    onCheckedChange = { play ->
                        onUpdatePreferences { it.copy(playSound = play) }
                    },
                )
            }

            // Privacy & Chat Display Card
            SettingsSectionLabel(ClarityStrings.settingsTabPrivacy)
            SettingsCard {
                SettingsToggleRow(
                    title = ClarityStrings.settingsPrivacyReadReceipts,
                    checked = uiState.appPreferences.sendReadReceipts,
                    onCheckedChange = { send ->
                        onUpdatePreferences { it.copy(sendReadReceipts = send) }
                    },
                )
                HorizontalDivider(color = colors.separator)
                SettingsToggleRow(
                    title = ClarityStrings.settingsPrivacyTypingIndicators,
                    checked = uiState.appPreferences.sendTypingIndicators,
                    onCheckedChange = { typing ->
                        onUpdatePreferences { it.copy(sendTypingIndicators = typing) }
                    },
                )
                HorizontalDivider(color = colors.separator)
                SettingsToggleRow(
                    title = ClarityStrings.settingsShowLinkPreviews,
                    checked = uiState.appPreferences.showLinkPreviews,
                    onCheckedChange = { previews ->
                        onUpdatePreferences { it.copy(showLinkPreviews = previews) }
                    },
                )
                HorizontalDivider(color = colors.separator)
                SettingsToggleRow(
                    title = ClarityStrings.settingsShowArchivedChats,
                    checked = uiState.appPreferences.showArchivedChats,
                    onCheckedChange = { archived ->
                        onUpdatePreferences { it.copy(showArchivedChats = archived) }
                    },
                )
            }

            // Alkemio Account Privacy Card (Server-backed contactability & visibility)
            val privacy = uiState.accountPrivacySettings
            if (privacy != null) {
                SettingsSectionLabel(ClarityStrings.settingsAccountContactabilityHeader)
                SettingsCard {
                    Column(
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier.padding(ClaritySpace.s16.dp),
                    ) {
                        Text(
                            text = ClarityStrings.settingsAccountWhoCanMessage,
                            style = type.bodySmall,
                            color = colors.textPrimary,
                        )
                        Row(
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            AppearanceOptionChip(
                                label = ClarityStrings.settingsAccountContactAnyone,
                                selected = privacy.chatContact == FfiUserContactPolicy.ANY_REGISTERED,
                                onClick = {
                                    onUpdateAccountPrivacy { it.copy(chatContact = FfiUserContactPolicy.ANY_REGISTERED) }
                                },
                                modifier = Modifier.weight(1f),
                            )
                            AppearanceOptionChip(
                                label = ClarityStrings.settingsAccountContactNobody,
                                selected = privacy.chatContact == FfiUserContactPolicy.NOBODY,
                                onClick = {
                                    onUpdateAccountPrivacy { it.copy(chatContact = FfiUserContactPolicy.NOBODY) }
                                },
                                modifier = Modifier.weight(1f),
                            )
                        }
                    }
                    HorizontalDivider(color = colors.separator)
                    Column(
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier.padding(ClaritySpace.s16.dp),
                    ) {
                        Text(
                            text = ClarityStrings.settingsAccountProfileVisibility,
                            style = type.bodySmall,
                            color = colors.textPrimary,
                        )
                        Row(
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            AppearanceOptionChip(
                                label = ClarityStrings.settingsAccountVisibilityPublic,
                                selected = privacy.profileVisibility == FfiProfileVisibility.PUBLIC,
                                onClick = {
                                    onUpdateAccountPrivacy { it.copy(profileVisibility = FfiProfileVisibility.PUBLIC) }
                                },
                                modifier = Modifier.weight(1f),
                            )
                            AppearanceOptionChip(
                                label = ClarityStrings.settingsAccountVisibilityRegistered,
                                selected = privacy.profileVisibility == FfiProfileVisibility.REGISTERED,
                                onClick = {
                                    onUpdateAccountPrivacy { it.copy(profileVisibility = FfiProfileVisibility.REGISTERED) }
                                },
                                modifier = Modifier.weight(1f),
                            )
                            AppearanceOptionChip(
                                label = ClarityStrings.settingsAccountVisibilityMembers,
                                selected = privacy.profileVisibility == FfiProfileVisibility.MEMBERS,
                                onClick = {
                                    onUpdateAccountPrivacy { it.copy(profileVisibility = FfiProfileVisibility.MEMBERS) }
                                },
                                modifier = Modifier.weight(1f),
                            )
                        }
                    }
                    HorizontalDivider(color = colors.separator)
                    SettingsToggleRow(
                        title = ClarityStrings.settingsAccountAllowEmailContact,
                        checked = privacy.allowEmailContact,
                        onCheckedChange = { allow ->
                            onUpdateAccountPrivacy { it.copy(allowEmailContact = allow) }
                        },
                    )
                    HorizontalDivider(color = colors.separator)
                    SettingsToggleRow(
                        title = ClarityStrings.settingsAccountShowRoles,
                        checked = privacy.showContributionRolesPublicly,
                        onCheckedChange = { show ->
                            onUpdateAccountPrivacy { it.copy(showContributionRolesPublicly = show) }
                        },
                    )
                }
            }

            // Experimental Features Card (default OFF; opt-in Spaces)
            SettingsSectionLabel(ClarityStrings.settingsExperimentalHeader)
            SettingsCard {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(ClaritySpace.s12.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .toggleable(
                            value = uiState.appPreferences.experimentalSpacesEnabled,
                            role = Role.Switch,
                            onValueChange = { enabled ->
                                onUpdatePreferences { it.copy(experimentalSpacesEnabled = enabled) }
                            },
                        )
                        .testTag("settings_experimental_spaces_switch")
                        .padding(horizontal = ClaritySpace.s16.dp, vertical = 12.dp),
                ) {
                    Column(
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                        modifier = Modifier.weight(1f),
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                text = ClarityStrings.settingsExperimentalSpaces,
                                style = type.body,
                                color = colors.textPrimary,
                            )
                            Text(
                                text = ClarityStrings.settingsExperimentalBadge,
                                style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                                color = colors.accentText,
                                modifier = Modifier
                                    .clip(CircleShape)
                                    .background(colors.surfaceSelected)
                                    .padding(horizontal = 8.dp, vertical = 2.dp),
                            )
                        }
                        Text(
                            text = ClarityStrings.settingsExperimentalSpacesNote,
                            style = type.caption,
                            color = colors.textSecondary,
                        )
                    }
                    Switch(
                        checked = uiState.appPreferences.experimentalSpacesEnabled,
                        onCheckedChange = null,
                        colors = SwitchDefaults.colors(
                            checkedThumbColor = colors.textOnAccent,
                            checkedTrackColor = colors.accent,
                        ),
                    )
                }
            }

            // Account & Sign Out Card
            SettingsSectionLabel(ClarityStrings.settingsTabAccount)
            SettingsCard {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { showSignOutDialog = true }
                        .padding(ClaritySpace.s16.dp),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.StatusLogOut,
                        size = 18.dp,
                        tint = colors.danger,
                    )
                    Text(
                        text = ClarityStrings.signinSignOut,
                        style = type.body.copy(fontWeight = FontWeight.Medium),
                        color = colors.danger,
                    )
                }
            }

            Text(
                text = "Alkemio Messenger v${BuildConfig.VERSION_NAME}",
                style = type.caption,
                color = colors.textSecondary,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 8.dp),
            )
            Spacer(Modifier.height(16.dp))
        }
    }

    if (showSignOutDialog) {
        AlertDialog(
            onDismissRequest = { showSignOutDialog = false },
            containerColor = colors.surfaceOverlay,
            title = {
                Text(
                    text = ClarityStrings.settingsSignOutTitle,
                    style = type.title,
                    color = colors.textPrimary,
                )
            },
            text = {
                Text(
                    text = ClarityStrings.settingsSignOutMessage,
                    style = type.bodySmall,
                    color = colors.textSecondary,
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        showSignOutDialog = false
                        onSignOut()
                    },
                ) {
                    Text(
                        text = ClarityStrings.signinSignOut,
                        color = colors.danger,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            },
            dismissButton = {
                TextButton(onClick = { showSignOutDialog = false }) {
                    Text(text = ClarityStrings.signinCancel, color = colors.textSecondary)
                }
            },
        )
    }
}

@Composable
private fun SettingsSectionLabel(title: String) {
    Text(
        text = title.uppercase(),
        style = ClarityTheme.typography.badge,
        color = ClarityTheme.colors.textSecondary,
        modifier = Modifier.padding(horizontal = 4.dp),
    )
}

@Composable
private fun SettingsCard(content: @Composable () -> Unit) {
    val colors = ClarityTheme.colors
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(ClarityRadius.r14.dp))
            .background(colors.surfaceRaised)
            .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r14.dp)),
    ) {
        content()
    }
}

@Composable
private fun SettingsToggleRow(
    title: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
    subtitle: String? = null,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .clickable { onCheckedChange(!checked) }
            .padding(horizontal = ClaritySpace.s16.dp, vertical = 12.dp),
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(2.dp),
            modifier = Modifier.weight(1f),
        ) {
            Text(text = title, style = type.body, color = colors.textPrimary)
            if (!subtitle.isNullOrBlank()) {
                Text(text = subtitle, style = type.caption, color = colors.textSecondary)
            }
        }
        Spacer(Modifier.width(12.dp))
        Switch(
            checked = checked,
            onCheckedChange = onCheckedChange,
            colors = SwitchDefaults.colors(
                checkedThumbColor = colors.textOnAccent,
                checkedTrackColor = colors.accent,
                checkedBorderColor = colors.accent,
                uncheckedThumbColor = colors.textSecondary,
                uncheckedTrackColor = colors.surfaceCanvas,
                uncheckedBorderColor = colors.separator,
            ),
        )
    }
}

@Composable
private fun AppearanceOptionChip(
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
            .background(if (selected) colors.surfaceSelected else colors.surfaceCanvas)
            .border(
                width = 1.dp,
                color = if (selected) colors.accent else colors.separator,
                shape = RoundedCornerShape(ClarityRadius.r10.dp),
            )
            .clickable(onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 9.dp),
    ) {
        Text(
            text = label,
            style = type.caption.copy(fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium),
            color = if (selected) colors.accent else colors.textSecondary,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun SyncStatusPill(status: FfiSyncStatus) {
    val colors = ClarityTheme.colors
    val (label, tint) = when (status) {
        is FfiSyncStatus.Syncing -> ClarityStrings.settingsConnectionConnected to colors.success
        is FfiSyncStatus.Connecting -> ClarityStrings.settingsConnectionConnecting to colors.warning
        is FfiSyncStatus.Backoff -> ClarityStrings.settingsConnectionReconnecting to colors.warning
        is FfiSyncStatus.Idle, is FfiSyncStatus.Disconnected -> ClarityStrings.settingsConnectionOffline to colors.textTertiary
    }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
        modifier = Modifier
            .clip(CircleShape)
            .background(colors.surfaceCanvas)
            .border(1.dp, colors.separator, CircleShape)
            .padding(horizontal = 8.dp, vertical = 4.dp),
    ) {
        Box(
            modifier = Modifier
                .size(7.dp)
                .clip(CircleShape)
                .background(tint),
        )
        Text(
            text = label,
            style = ClarityTheme.typography.badge,
            color = colors.textSecondary,
        )
    }
}
