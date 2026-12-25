package io.alkem.messenger.ui.auth

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import io.alkem.messenger.BuildConfig
import io.alkem.messenger.core.AlkemioUiState
import io.alkem.messenger.core.AppConnectionConfig
import io.alkem.messenger.core.SessionState
import io.alkem.messenger.design.AlkemioAppMark
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.design.ClarityUrlKeyboardOptions

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SignInScreen(
    uiState: AlkemioUiState,
    onSignIn: (AppConnectionConfig) -> Unit,
    onCancelSignIn: () -> Unit,
    onEnterDemoMode: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography

    var activeServerUrl by rememberSaveable(uiState.connectionConfig.homeserverUrl) {
        mutableStateOf(
            uiState.connectionConfig.homeserverUrl.ifBlank { AppConnectionConfig.DEFAULT_HOMESERVER_URL },
        )
    }
    var showServerSheet by remember { mutableStateOf(false) }
    var useCustomServer by rememberSaveable {
        mutableStateOf(AppConnectionConfig.normalizedHost(activeServerUrl) != "alkem.io")
    }
    var customServerInput by rememberSaveable {
        mutableStateOf(if (useCustomServer) activeServerUrl else "")
    }
    var customServerError by remember { mutableStateOf<String?>(null) }

    val nonDefaultHost = AppConnectionConfig.normalizedHost(activeServerUrl)
        .takeIf { it.isNotEmpty() && it != "alkem.io" }

    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .fillMaxSize()
            .background(colors.surfaceCanvas)
            .systemBarsPadding()
            .padding(horizontal = ClaritySpace.s24.dp, vertical = ClaritySpace.s24.dp),
    ) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(ClaritySpace.s24.dp),
            modifier = Modifier.widthIn(max = 380.dp),
        ) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(ClaritySpace.s12.dp),
            ) {
                AlkemioAppMark(size = 76.dp, cornerRadius = 18.dp)

                Text(
                    text = ClarityStrings.signinTitle,
                    style = type.display,
                    color = colors.textPrimary,
                    textAlign = TextAlign.Center,
                )

                Text(
                    text = ClarityStrings.signinSubtitle,
                    style = type.bodySmall,
                    color = colors.textSecondary,
                    textAlign = TextAlign.Center,
                )
            }

            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(ClaritySpace.s12.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(ClarityRadius.r14.dp))
                    .background(colors.surfaceRaised)
                    .border(
                        width = 1.dp,
                        color = colors.separator,
                        shape = RoundedCornerShape(ClarityRadius.r14.dp),
                    )
                    .padding(ClaritySpace.s20.dp),
            ) {
                if (nonDefaultHost != null) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(colors.surfaceCanvas)
                            .border(1.dp, colors.separator, CircleShape)
                            .padding(horizontal = 10.dp, vertical = 5.dp),
                    ) {
                        Text(
                            text = ClarityStrings.signinServerChip.replace("{host}", nonDefaultHost),
                            style = type.caption,
                            color = colors.textSecondary,
                        )
                        ClarityIconView(
                            icon = ClarityIcon.ActionClose,
                            size = 13.dp,
                            tint = colors.textSecondary,
                            contentDescription = "Use default Alkemio server",
                            modifier = Modifier.clickable {
                                activeServerUrl = AppConnectionConfig.DEFAULT_HOMESERVER_URL
                                useCustomServer = false
                                customServerInput = ""
                                customServerError = null
                            },
                        )
                    }
                }

                if (!uiState.errorBanner.isNullOrBlank()) {
                    Row(
                        verticalAlignment = Alignment.Top,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                            .background(colors.warning.copy(alpha = 0.14f))
                            .padding(12.dp),
                    ) {
                        ClarityIconView(
                            icon = ClarityIcon.StatusAlert,
                            size = 16.dp,
                            tint = colors.warning,
                        )
                        Text(
                            text = uiState.errorBanner,
                            style = type.secondary,
                            color = colors.textPrimary,
                        )
                    }
                }

                if (uiState.sessionState == SessionState.SigningIn) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier.padding(vertical = 8.dp),
                    ) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(18.dp),
                            strokeWidth = 2.dp,
                            color = colors.accent,
                        )
                        Text(
                            text = if (uiState.canCancelSignIn) {
                                ClarityStrings.signinWaiting
                            } else {
                                "Signing in…"
                            },
                            style = type.bodySmall,
                            color = colors.textPrimary,
                        )
                    }
                    if (uiState.canCancelSignIn) {
                        OutlinedButton(
                            onClick = onCancelSignIn,
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Text(ClarityStrings.signinCancel)
                        }
                    }
                } else {
                    Button(
                        onClick = {
                            val resolved = AppConnectionConfig.resolve(
                                selectedServerUrl = activeServerUrl,
                                existingConfig = uiState.connectionConfig,
                            )
                            onSignIn(resolved)
                        },
                        enabled = uiState.sessionState != SessionState.Restoring,
                        colors = ButtonDefaults.buttonColors(
                            containerColor = colors.accent,
                            contentColor = colors.textOnAccent,
                        ),
                        shape = RoundedCornerShape(ClarityRadius.r10.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(48.dp),
                    ) {
                        Text(
                            text = ClarityStrings.signinPrimaryButton,
                            style = type.rowTitle,
                            color = colors.textOnAccent,
                        )
                    }

                    Text(
                        text = ClarityStrings.signinBrowserHint,
                        style = type.caption,
                        color = colors.textSecondary,
                        textAlign = TextAlign.Center,
                    )
                }
            }

            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                TextButton(
                    onClick = {
                        customServerError = null
                        showServerSheet = true
                    },
                    enabled = uiState.sessionState != SessionState.SigningIn,
                ) {
                    Text(
                        text = ClarityStrings.signinChangeServer,
                        style = type.secondary,
                        color = colors.textSecondary,
                    )
                }

                if (BuildConfig.DEBUG) {
                    TextButton(
                        onClick = onEnterDemoMode,
                        enabled = uiState.sessionState != SessionState.SigningIn,
                    ) {
                        Text(
                            text = "Open Demo Workspace",
                            style = type.caption,
                            color = colors.accent,
                        )
                    }
                }
            }
        }
    }

    if (showServerSheet) {
        val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
        ModalBottomSheet(
            onDismissRequest = { showServerSheet = false },
            sheetState = sheetState,
            containerColor = colors.surfaceOverlay,
        ) {
            Column(
                verticalArrangement = Arrangement.spacedBy(ClaritySpace.s12.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = ClaritySpace.s20.dp)
                    .padding(bottom = ClaritySpace.s32.dp),
            ) {
                Text(
                    text = ClarityStrings.settingsAlkemioServer,
                    style = type.title,
                    color = colors.textPrimary,
                )

                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                        .clickable {
                            activeServerUrl = AppConnectionConfig.DEFAULT_HOMESERVER_URL
                            useCustomServer = false
                            customServerError = null
                            showServerSheet = false
                        }
                        .padding(vertical = 12.dp, horizontal = 8.dp),
                ) {
                    ClarityIconView(
                        icon = if (!useCustomServer) ClarityIcon.ActionCheck else ClarityIcon.NavSpaces,
                        size = 18.dp,
                        tint = if (!useCustomServer) colors.accent else colors.textTertiary,
                    )
                    Spacer(Modifier.width(12.dp))
                    Text(
                        text = ClarityStrings.signinServerDefaultLabel,
                        style = type.body,
                        color = colors.textPrimary,
                    )
                }

                HorizontalDivider(color = colors.separator)

                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                        .clickable { useCustomServer = true }
                        .padding(vertical = 12.dp, horizontal = 8.dp),
                ) {
                    ClarityIconView(
                        icon = if (useCustomServer) ClarityIcon.ActionCheck else ClarityIcon.ActionFilter,
                        size = 18.dp,
                        tint = if (useCustomServer) colors.accent else colors.textTertiary,
                    )
                    Spacer(Modifier.width(12.dp))
                    Text(
                        text = ClarityStrings.signinServerCustomLabel,
                        style = type.body,
                        color = colors.textPrimary,
                    )
                }

                if (useCustomServer) {
                    OutlinedTextField(
                        value = customServerInput,
                        onValueChange = {
                            customServerInput = it
                            customServerError = null
                        },
                        placeholder = { Text(ClarityStrings.signinServerPlaceholder) },
                        singleLine = true,
                        isError = customServerError != null,
                        keyboardOptions = ClarityUrlKeyboardOptions,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    if (customServerError != null) {
                        Text(
                            text = customServerError!!,
                            style = type.caption,
                            color = colors.danger,
                        )
                    }
                    Button(
                        onClick = {
                            val trimmed = customServerInput.trim()
                            if (!AppConnectionConfig.isValidHttpsServerUrl(trimmed)) {
                                customServerError = "Enter a valid https:// server address."
                            } else {
                                activeServerUrl = AppConnectionConfig.normalizeServerUrl(trimmed)
                                customServerError = null
                                showServerSheet = false
                            }
                        },
                        colors = ButtonDefaults.buttonColors(
                            containerColor = colors.accent,
                            contentColor = colors.textOnAccent,
                        ),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Text("Use Server")
                    }
                }
            }
        }
    }
}
