// GENERATED FILE — DO NOT EDIT BY HAND.
// Source: design/tokens.json, design/strings.json, design/commands.json, design/icons.json
// Regenerate with: python3 scripts/gen-design-assets.py --write

import Foundation

/// Shared human-first Clarity copy generated from `design/strings.json`.
public enum ClarityStrings {
    public static let appName = "Alkemio"
    public static let navChats = "Chats"
    public static let navSpaces = "Spaces"
    public static let navActivity = "Activity"
    public static let navCalendar = "Calendar"
    public static let navSettings = "Settings"
    public static let filterAll = "All"
    public static let filterUnread = "Unread"
    public static let filterPeople = "People"
    public static let filterGroups = "Groups"
    public static let filterArchived = "Archived"
    public static let signinTitle = "Welcome to Alkemio"
    public static let signinSubtitle = "Sign in to chat with the people and communities you work with."
    public static let signinPrimaryButton = "Sign in to Alkemio"
    public static let signinBrowserHint = "We'll open your browser to sign in securely."
    public static let signinWaiting = "Finish signing in in your browser…"
    public static let signinReopenBrowser = "Reopen browser"
    public static let signinCancel = "Cancel"
    public static let signinChangeServer = "Change server…"
    public static let signinServerChip = "Server: {host}"
    public static let signinServerDefaultLabel = "Alkemio (default)"
    public static let signinServerCustomLabel = "Custom…"
    public static let signinServerPlaceholder = "https://alkem.io"
    public static let signinRestoring = "Opening your chats…"
    public static let signinRestoringSlow = "Taking longer than usual"
    public static let signinSignOut = "Sign out"
    public static let chatlistSearchPlaceholder = "Search"
    public static let chatlistNewChat = "New Chat"
    public static let chatlistEmptyAll = "No chats yet"
    public static let chatlistEmptyAllCta = "Start a Chat"
    public static let chatlistEmptyUnread = "No unread chats"
    public static let chatlistEmptyPeople = "No people chats yet"
    public static let chatlistEmptyGroups = "No groups yet"
    public static let chatlistDraftPrefix = "Draft:"
    public static let chatlistInCall = "Call in progress"
    public static let chatlistTyping = "typing…"
    public static let newChatTitle = "New Chat"
    public static let newChatSearchPlaceholder = "Search people"
    public static let newChatNewGroup = "New Group"
    public static let newChatGroupNamePlaceholder = "Group name"
    public static let newChatGroupTopicPlaceholder = "Description (optional)"
    public static let newChatCreate = "Create"
    public static let newChatCreating = "Creating…"
    public static let newChatNoResults = "No one found for \"{query}\""
    public static let headerChatInfo = "Chat Info"
    public static let headerSearchInChat = "Search in Chat"
    public static let headerVoiceCall = "Voice Call"
    public static let headerVideoCall = "Video Call"
    public static let headerPeopleCount = "{count} people"
    public static let headerOnline = "Online"
    public static let headerAway = "Away"
    public static let headerOffline = "Offline"
    public static let headerUnknownPerson = "Unknown person"
    public static let timelineNewMessages = "New messages"
    public static let timelineSayHello = "Say hello to start the conversation."
    public static let timelineEdited = "(edited)"
    public static let timelineReplyTo = "Reply to {name}"
    public static let timelineEditMessage = "Edit message"
    public static let timelineDropToAttach = "Drop to attach"
    public static let timelineDropToChat = "to {chat}"
    public static let timelineReactions = "Reactions…"
    public static let timelineViewReactions = "View Reactions"
    public static let timelineReactionsAll = "All"
    public static let timelineReactionsEmpty = "No reactions yet"
    public static let timelineReactionsAdd = "Add reaction"
    public static let timelineReactionsTooltipTwo = "{first} and {second}"
    public static let timelineReactionsTooltipThree = "{first}, {second} and {third}"
    public static let timelineReactionsTooltipOthers = "{first}, {second} and {count} others"
    public static let timelineReactionsLoadError = "Couldn't load reactions"
    public static let timelineRetry = "Retry"
    public static let timelineReply = "Reply"
    public static let timelineMoreActions = "More actions"
    public static let timelineDeleteMessage = "Delete Message"
    public static let timelineCopyMessage = "Copy Message"
    public static let timelineForwardMessage = "Forward…"
    public static let timelineSeenByCount = "{count} Seen"
    public static let timelineReadByTitle = "Read by ({count})"
    public static let timelineReadByEmpty = "No one has read this message yet"
    public static let composerPlaceholderChat = "Message {name}"
    public static let composerPlaceholderThread = "Reply in thread"
    public static let composerPlaceholderCaption = "Add a caption…"
    public static let composerEveryoneLabel = "Everyone in this chat"
    public static let composerNoOneFound = "No one found"
    public static let composerAttachPhotoVideo = "Photo or Video"
    public static let composerAttachFile = "File"
    public static let mediaVoiceMessage = "Voice message"
    public static let mediaAudioMessage = "Audio"
    public static let mediaShowInFolder = "Show in Folder"
    public static let mediaShowInChat = "Show in Chat"
    public static let mediaSave = "Save"
    public static let mediaSaveAs = "Save As…"
    public static let mediaCopyImage = "Copy Image"
    public static let mediaShare = "Share"
    public static let mediaOpenWith = "Open With…"
    public static let mediaFit = "Fit"
    public static let mediaActualSize = "100%"
    public static let mediaZoomIn = "Zoom In"
    public static let mediaZoomOut = "Zoom Out"
    public static let mediaPrevious = "Previous"
    public static let mediaNext = "Next"
    public static let mediaPositionCounter = "{index} of {total}"
    public static let mediaLoadError = "Couldn't load this image"
    public static let inspectorThread = "Thread"
    public static let inspectorChatInfo = "Chat Info"
    public static let inspectorContactInfo = "Contact Info"
    public static let inspectorGroupInfo = "Group Info"
    public static let inspectorSearch = "Search"
    public static let inspectorClose = "Close"
    public static let inspectorNoReplies = "No replies yet"
    public static let inspectorAddPeople = "Add People"
    public static let inspectorPeopleCount = "People ({count})"
    public static let inspectorBannedPeople = "Banned people"
    public static let inspectorLeaveGroup = "Leave Group"
    public static let inspectorViewFullProfile = "View Full Profile…"
    public static let inspectorFolders = "Folders"
    public static let inspectorPinChat = "Pin Chat"
    public static let inspectorUnpinChat = "Unpin Chat"
    public static let inspectorArchiveChat = "Archive Chat"
    public static let inspectorUnarchiveChat = "Unarchive Chat"
    public static let inspectorResetConversation = "Reset Conversation"
    public static let inspectorChangePhoto = "Change Photo"
    public static let inspectorShared = "Shared"
    public static let inspectorSharedMedia = "Media"
    public static let inspectorSharedFiles = "Files"
    public static let inspectorSharedLinks = "Links"
    public static let inspectorSharedEmptyMedia = "No photos or videos shared yet"
    public static let inspectorSharedEmptyFiles = "No files or voice notes shared yet"
    public static let inspectorSharedEmptyLinks = "No links shared yet"
    public static let profileAiAssistant = "AI assistant"
    public static let profileOrganization = "Organization"
    public static let profileMessage = "Message"
    public static let profileCall = "Call"
    public static let profileChangePhoto = "Change"
    public static let profileChoosePhoto = "Choose Photo…"
    public static let profileRemovePhoto = "Remove Photo"
    public static let profileUploadingPhoto = "Uploading photo…"
    public static let profileEdit = "Edit Profile…"
    public static let quickSwitcherPlaceholder = "Jump to a chat or search"
    public static let quickSwitcherRecent = "Recent"
    public static let quickSwitcherChats = "Chats"
    public static let quickSwitcherFolders = "Folders"
    public static let quickSwitcherSearchMessages = "Search messages for \"{query}\""
    public static let quickSwitcherFooterHint = "↵ Open · ↑↓ Navigate · esc Close"
    public static let foldersAll = "All"
    public static let foldersUnread = "Unread"
    public static let foldersPeople = "People"
    public static let foldersGroups = "Groups"
    public static let foldersNewFolder = "New Folder"
    public static let foldersEditFolder = "Edit Folder"
    public static let foldersDeleteFolder = "Delete Folder"
    public static let foldersDeleteFolderConfirm = "Chats stay in your list; only the folder is removed."
    public static let foldersAddToFolder = "Add to Folder"
    public static let foldersRemoveFromFolder = "Remove from Folder"
    public static let foldersMarkAllRead = "Mark Folder as Read"
    public static let foldersNamePlaceholder = "Folder name"
    public static let foldersSelectChats = "Included Chats"
    public static let foldersEmptyTitle = "No chats in this folder"
    public static let foldersEmptyBody = "Right-click any chat to add it here."
    public static let foldersMoreFolders = "More folders"
    public static let foldersShowUnreadCount = "Show unread count"
    public static let foldersHideFolder = "Hide from bar"
    public static let settingsTitle = "Settings"
    public static let settingsTabGeneral = "General"
    public static let settingsTabNotifications = "Notifications & Sounds"
    public static let settingsTabFolders = "Folders"
    public static let settingsTabPrivacy = "Privacy & Account"
    public static let settingsTabAccount = "Account"
    public static let settingsTabAdvanced = "Advanced"
    public static let settingsAlkemioServer = "Alkemio server"
    public static let settingsConnectionConnected = "Connected"
    public static let settingsConnectionConnecting = "Connecting…"
    public static let settingsConnectionReconnecting = "Reconnecting…"
    public static let settingsConnectionOffline = "Offline"
    public static let settingsSignOutTitle = "Sign out of Alkemio?"
    public static let settingsSignOutMessage = "You'll need to sign in again to see your chats on this device."
    public static let settingsSendKey = "Send message with"
    public static let settingsSendKeyEnter = "Enter"
    public static let settingsSendKeyModifier = "⌘/Ctrl + Enter"
    public static let settingsAppearance = "Appearance"
    public static let settingsAppearanceSystem = "System"
    public static let settingsAppearanceLight = "Light"
    public static let settingsAppearanceDark = "Dark"
    public static let settingsShowLinkPreviews = "Show link previews"
    public static let settingsShowArchivedChats = "Show archived chats"
    public static let settingsExperimentalHeader = "Experimental"
    public static let settingsExperimentalBadge = "Experimental"
    public static let settingsExperimentalSpaces = "Enable Spaces"
    public static let settingsExperimentalSpacesNote = "Experimental: preview native Spaces, posts, forums, and collaborative documents inside Alkemio. When off, Space links open in your browser."
    public static let settingsCloseToTray = "Keep running in menu bar / tray"
    public static let settingsLaunchAtLogin = "Launch Alkemio at login"
    public static let settingsNotificationsEnabled = "Enable desktop notifications"
    public static let settingsNotificationsLocalNote = "These notification and sound settings apply only to this app and are separate from your Alkemio web notifications."
    public static let settingsNotificationsScope = "Notify me for"
    public static let settingsNotificationsScopeAll = "All messages"
    public static let settingsNotificationsScopeMentions = "People & mentions"
    public static let settingsNotificationsScopeOff = "Nothing"
    public static let settingsNotificationsShowPreview = "Show message preview in alerts"
    public static let settingsNotificationsPlaySound = "Play sound for incoming messages"
    public static let settingsNotificationsSound = "Notification sound"
    public static let settingsNotificationsSoundDefault = "Chime (Default)"
    public static let settingsNotificationsSoundPop = "Pop"
    public static let settingsNotificationsSoundBell = "Bell"
    public static let settingsNotificationsSoundSoft = "Soft"
    public static let settingsNotificationsSoundNone = "None"
    public static let settingsNotificationsPreviewSound = "Preview"
    public static let settingsNotificationsSoundOpenChat = "Play sound in active chat"
    public static let settingsNotificationsMuteInCall = "Mute sounds during calls"
    public static let settingsNotificationsOsDisabled = "Notifications are turned off in system settings."
    public static let settingsNotificationsOpenSystemSettings = "Open System Settings"
    public static let settingsBadgeMode = "App icon badge"
    public static let settingsBadgeModeMessages = "Unread messages"
    public static let settingsBadgeModeChats = "Unread chats"
    public static let settingsBadgeModeOff = "Off"
    public static let settingsPrivacyReadReceipts = "Send read receipts"
    public static let settingsPrivacyTypingIndicators = "Show when I'm typing"
    public static let settingsAccountContactabilityHeader = "Alkemio Account Privacy"
    public static let settingsAccountContactabilityNote = "These settings sync with your Alkemio account across web and apps."
    public static let settingsAccountWhoCanMessage = "Who can start a chat with me"
    public static let settingsAccountContactAnyone = "Anyone on Alkemio"
    public static let settingsAccountContactNobody = "Nobody"
    public static let settingsAccountAllowEmailContact = "Allow others to contact me by email"
    public static let settingsAccountProfileVisibility = "Profile visibility"
    public static let settingsAccountVisibilityPublic = "Public"
    public static let settingsAccountVisibilityRegistered = "Signed-in members"
    public static let settingsAccountVisibilityMembers = "Shared spaces only"
    public static let settingsAccountShowRoles = "Show contribution roles publicly"
    public static let settingsAccountPrivacyLoading = "Loading account privacy…"
    public static let settingsAccountPrivacyUnavailable = "Account privacy settings unavailable."
    public static let profileAvatarReadError = "Couldn't read that photo."
    public static let profileAvatarEmptyError = "That photo file is empty."
    public static let profileAvatarTypeError = "Please choose a PNG, JPEG, or WebP photo."
    public static let profileAvatarTooLarge = "Please choose an image smaller than 20 MB."
    public static let profileDisplayNameEmptyError = "Display name can't be empty."
    public static let inspectorSharedJump = "Jump"
    public static let inspectorSharedLinkFallback = "Link"
    public static let inspectorSharedOpenLink = "Open link in browser"
    public static let filesBlockedExecutableToast = "For safety, Alkemio opened this file's folder instead of running it."
    public static let actionTryAgain = "Try Again"
    public static let actionRetry = "Retry"
    public static let threadSubtitleOne = "in {chat} · 1 reply"
    public static let threadSubtitleMany = "in {chat} · {count} replies"
    public static let threadReplyPlaceholder = "Reply in thread"
    public static let feedTitle = "Notifications"
    public static let feedTabAll = "All"
    public static let feedTabUnread = "Unread"
    public static let feedTabMentions = "Mentions"
    public static let feedTabInvitations = "Invitations"
    public static let feedMarkAllRead = "Mark all read"
    public static let feedMarkRead = "Mark as read"
    public static let feedMarkUnread = "Mark as unread"
    public static let feedToggleRead = "Toggle read"
    public static let feedOpenInBrowser = "Open in Alkemio"
    public static let feedOpenInBrowserAction = "Open in Browser"
    public static let feedOpenMemo = "Open Memo"
    public static let feedOpenWhiteboard = "Open Whiteboard"
    public static let feedOpenChat = "Open Chat"
    public static let feedCopyLink = "Copy link"
    public static let feedSelectTitle = "Select a notification"
    public static let feedSelectBody = "Choose an update from the list to preview its details or open it."
    public static let feedUnreadCountOne = "1 unread notification"
    public static let feedUnreadCountMany = "{count} unread notifications"
    public static let feedKindMemo = "Memo"
    public static let feedKindWhiteboard = "Whiteboard"
    public static let feedKindSpace = "Space update"
    public static let feedKindInvitation = "Invitation"
    public static let feedKindMention = "Mention"
    public static let feedKindUpdate = "Activity"
    public static let feedStatusRead = "Read"
    public static let feedStatusUnread = "Unread"
    public static let feedWhiteboardBrowserHint = "Whiteboards open in your browser for now."
    public static let feedSpaceBrowserHint = "Space posts and discussions open in Alkemio on the web."
    public static let feedActivityNext = "Next notification"
    public static let feedActivityPrev = "Previous notification"
    public static let feedActivityOpen = "Open notification"
    public static let feedActivityClear = "Clear selection"
    public static let feedEmptyTitle = "You're all caught up"
    public static let feedEmptyBody = "Updates from Alkemio spaces, challenges, and posts appear here."
    public static let feedLoadMore = "Load more"
    public static let feedErrorLoading = "Couldn't load notifications"
    public static let callsLocalYou = "You"
    public static let callsBackToChat = "Back to chat"
    public static let callsExpandStage = "Return to call"
    public static let callsLeave = "Leave"
    public static let callsAccept = "Accept"
    public static let callsAcceptVideo = "Video"
    public static let callsDecline = "Decline"
    public static let callsMuteMic = "Mute microphone"
    public static let callsUnmuteMic = "Unmute microphone"
    public static let callsCameraOn = "Turn camera on"
    public static let callsCameraOff = "Turn camera off"
    public static let callsShareScreen = "Share screen"
    public static let callsStopSharing = "Stop sharing"
    public static let callsParticipants = "People"
    public static let callsAudioDevices = "Audio devices"
    public static let callsLayoutGrid = "Grid"
    public static let callsLayoutSpeaker = "Speaker"
    public static let callsLayoutShareFocus = "Share focus"
    public static let callsIncoming = "{name} is calling…"
    public static let callsInterrupted = "The call was interrupted. Reconnecting…"
    public static let callsJoinFailed = "Couldn't join the call. Try again."
    public static let callsScreenPermission = "Alkemio can't see your screens yet."
    public static let callsScreenTabsScreens = "Screens"
    public static let callsScreenTabsWindows = "Windows"
    public static let callsScreenShareSound = "Share sound"
    public static let callsScreenShowPointer = "Show pointer"
    public static let callsScreenOptimizeFor = "Optimise for"
    public static let callsScreenOptimizeText = "Text"
    public static let callsScreenOptimizeMotion = "Motion"
    public static let callsSharingStatus = "Sharing: {title}"
    public static let callsYouAreSharing = "You're sharing {title}"
    public static let callsUndock = "Undock"
    public static let callsDock = "Dock"
    public static let callsFocusWindow = "Show call"
    public static let callsInSeparateWindow = "In separate window"
    public static let callsChat = "Chat"
    public static let callsHideChat = "Hide chat"
    public static let callsShowChat = "Show chat"
    public static let callsScreenShareTile = "{name}'s screen"
    public static let callsStopBroadcast = "Stop broadcast"
    public static let a11yChatList = "Chats list"
    public static let a11yMessageTimeline = "Messages"
    public static let a11yMessageComposer = "Message composer"
    public static let a11ySendMessage = "Send message"
    public static let a11yAttachFile = "Attach file"
    public static let a11yChooseEmoji = "Choose emoji"
    public static let a11yStartVoiceCall = "Start voice call"
    public static let a11yStartVideoCall = "Start video call"
    public static let a11yToggleInspector = "Toggle chat info"
    public static let a11ySearchInChat = "Search in chat"
    public static let a11yOpenNotifications = "Open notifications"
    public static let a11yOpenSettings = "Open settings"
    public static let a11yEditProfile = "Edit your profile"
    public static let a11yMessageActions = "Message actions"
    public static let errorOffline = "You're offline. We'll keep trying."
    public static let errorUnavailable = "Alkemio is temporarily unavailable. Try again in a moment."
    public static let errorUnauthenticated = "You've been signed out. Sign in again to continue."
    public static let errorSecondFactorRequired = "Two-factor verification is required. Please verify your Alkemio account."
    public static let errorForbidden = "You don't have permission to do that."
    public static let errorNotFound = "That chat or message is no longer available."
    public static let errorRateLimited = "Slow down a little. Try again in {seconds} seconds."
    public static let errorInvalidInput = "That didn't work. Check what you entered and try again."
    public static let errorStorage = "Alkemio couldn't save locally. Check your free disk space."
    public static let errorUnknown = "Something went wrong. Try again."
    public static let errorCopyDetails = "Copy details"
    public static let docKindMemo = "Memo"
    public static let docKindWhiteboard = "Whiteboard"
    public static let docOpening = "Opening…"
    public static let docOpen = "Open"
    public static let docOpenInBrowser = "Open in Browser"
    public static let docCopyLink = "Copy Link"
    public static let docRename = "Rename"
    public static let docDelete = "Delete…"
    public static let docDeleteConfirm = "Delete “{title}”? This can't be undone."
    public static let docUnavailableToast = "This document isn't available."
    public static let docContextLine = "{kind} · {space}"
    public static let docPeopleHere = "{count} people here"
    public static let docFollowingYou = "Following you"
    public static let docJumpToCursor = "Jump to Cursor"
    public static let docStatusConnecting = "Connecting…"
    public static let docStatusLoading = "Loading latest changes…"
    public static let docStatusSaved = "Saved"
    public static let docStatusSaving = "Saving…"
    public static let docStatusSaveDelayed = "Saving is taking longer than usual…"
    public static let docStatusOffline = "Offline — changes are kept on this device"
    public static let docStatusReconnecting = "Reconnecting…"
    public static let docStatusViewOnly = "View only"
    public static let docStatusProblem = "Can't save"
    public static let docBannerDeleted = "This document was deleted."
    public static let docBannerUnavailable = "This document isn't available. It may have been deleted, or you may not have access."
    public static let docBannerNotSaved = "Recent changes couldn't be saved on the server. Export your version so nothing is lost."
    public static let docBannerSizeLimit = "This document has reached its size limit, so your latest change wasn't saved."
    public static let docBannerChangeRefused = "A change couldn't be accepted by the server."
    public static let docBannerAccessChanged = "You can no longer edit this document, and some of your changes weren't saved."
    public static let docBannerSingleEditor = "Someone else is editing right now. This space allows one editor at a time."
    public static let docBannerNoEditAccess = "You can view this document, but you don't have permission to edit it."
    public static let docBannerFull = "This document has the maximum number of people in it right now. We'll keep trying."
    public static let docBannerOffline = "You're offline. Keep working — your changes will sync when you're back."
    public static let docBannerRestored = "Changes from your last session were restored and synced."
    public static let docActionExportMine = "Export My Version"
    public static let docActionReloadSaved = "Reload Saved Version"
    public static let docActionTryAgain = "Try Again"
    public static let docActionRetryNow = "Retry Now"
    public static let docActionDiscard = "Discard"
    public static let docActionKeepOpen = "Keep Open"
    public static let docActionDiscardClose = "Discard and Close"
    public static let docUnsavedTitle = "Some changes can't be saved"
    public static let docUnsavedBody = "These changes can't be saved right now. Keep the document open, export your version, or discard them."
    public static let docQuitSaving = "Saving changes…"
    public static let docQuitNow = "Quit Now"
    public static let docQuitHint = "Unsaved changes stay on this device and sync next time."
    public static let docUndo = "Undo"
    public static let docRedo = "Redo"
    public static let docExportPdf = "Export as PDF…"
    public static let docExportImage = "Export as Image…"
    public static let docExportMarkdown = "Export as Markdown…"
    public static let docExportPdfBusy = "The PDF service is busy. Try again in a moment."
    public static let docExportPdfTooLarge = "This memo is too large to export as PDF."
    public static let docExportFailed = "Exporting failed. Try again."
    public static let docUnsupportedContent = "Unsupported content"
    public static let memoHeading = "Heading"
    public static let memoStyleText = "Text"
    public static let memoStyleHeading = "Heading {level}"
    public static let memoBold = "Bold"
    public static let memoItalic = "Italic"
    public static let memoUnderline = "Underline"
    public static let memoStrikethrough = "Strikethrough"
    public static let memoInlineCode = "Code"
    public static let memoHighlight = "Highlight"
    public static let memoBulletList = "Bullet List"
    public static let memoNumberedList = "Numbered List"
    public static let memoIndent = "Indent"
    public static let memoOutdent = "Outdent"
    public static let memoQuote = "Quote"
    public static let memoCodeBlock = "Code Block"
    public static let memoCodeLanguage = "Language"
    public static let memoDivider = "Divider"
    public static let memoLink = "Link"
    public static let memoLinkUrl = "Address"
    public static let memoLinkText = "Text"
    public static let memoLinkRemove = "Remove Link"
    public static let memoImage = "Image"
    public static let memoImageLoad = "Load image"
    public static let memoImageUploading = "Uploading…"
    public static let memoImageFailed = "Couldn't upload the image."
    public static let memoImageFormat = "Unsupported image format. Use {formats}."
    public static let memoImageTooLarge = "Image is too large. The maximum is {size}."
    public static let memoTable = "Table"
    public static let memoTableRowAbove = "Insert Row Above"
    public static let memoTableRowBelow = "Insert Row Below"
    public static let memoTableColLeft = "Insert Column Left"
    public static let memoTableColRight = "Insert Column Right"
    public static let memoTableDeleteRow = "Delete Row"
    public static let memoTableDeleteCol = "Delete Column"
    public static let memoTableDelete = "Delete Table"
    public static let memoEmbedOpen = "Open in Browser"
    public static let memoEmbedBlocked = "Blocked embed"
    public static let memoSlashHint = "Type to filter"
    public static let memoFind = "Find in memo"
    public static let boardToolSelect = "Select"
    public static let boardToolHand = "Hand"
    public static let boardToolRectangle = "Rectangle"
    public static let boardToolDiamond = "Diamond"
    public static let boardToolEllipse = "Ellipse"
    public static let boardToolArrow = "Arrow"
    public static let boardToolLine = "Line"
    public static let boardToolDraw = "Draw"
    public static let boardToolText = "Text"
    public static let boardToolImage = "Image"
    public static let boardToolFrame = "Frame"
    public static let boardToolEraser = "Eraser"
    public static let boardToolLaser = "Laser Pointer"
    public static let boardToolLock = "Keep tool active"
    public static let boardStyleStroke = "Stroke"
    public static let boardStyleFill = "Fill"
    public static let boardStyleWidth = "Stroke Width"
    public static let boardStyleDash = "Stroke Style"
    public static let boardStyleCorners = "Corners"
    public static let boardStyleTextSize = "Text Size"
    public static let boardStyleArrowType = "Arrow Type"
    public static let boardStyleArrowheads = "Arrowheads"
    public static let boardStyleOpacity = "Opacity"
    public static let boardStyleMore = "More"
    public static let boardStyleSloppiness = "Sloppiness"
    public static let boardStyleMixed = "Mixed"
    public static let boardArrangeFront = "Bring to Front"
    public static let boardArrangeForward = "Bring Forward"
    public static let boardArrangeBackward = "Send Backward"
    public static let boardArrangeBack = "Send to Back"
    public static let boardGroup = "Group"
    public static let boardUngroup = "Ungroup"
    public static let boardDuplicate = "Duplicate"
    public static let boardDelete = "Delete"
    public static let boardSelectAll = "Select All"
    public static let boardLock = "Lock"
    public static let boardZoomIn = "Zoom In"
    public static let boardZoomOut = "Zoom Out"
    public static let boardZoomReset = "Reset Zoom"
    public static let boardZoomFit = "Zoom to Fit"
    public static let boardZoomSelection = "Zoom to Selection"
    public static let boardScrollToContent = "Scroll back to content"
    public static let boardViewGrid = "Show Grid"
    public static let boardViewSnap = "Snap to Objects"
    public static let boardViewMinimap = "Minimap"
    public static let boardViewFingerDraw = "Draw with Finger"
    public static let boardFrames = "Frames"
    public static let boardFramesEmpty = "No frames yet"
    public static let boardNextFrame = "Next Frame"
    public static let boardPrevFrame = "Previous Frame"
    public static let boardFind = "Find on canvas"
    public static let boardFollow = "Follow {name}"
    public static let boardFollowing = "Following {name}"
    public static let boardStopFollowing = "Stop Following"
    public static let boardFollowEnded = "{name} left, so you're no longer following."
    public static let boardReactions = "Reactions"
    public static let boardTimer = "Timer"
    public static let boardTimerStart = "Start"
    public static let boardTimerCancel = "Cancel Timer"
    public static let boardTimerDone = "Time's up"
    public static let boardTimerHint = "The timer stops if you close this whiteboard."
    public static let boardViewOnly = "View only"
    public static let boardViewOnlyPhone = "Whiteboards are view-only on phones. Edit on a tablet or computer."
    public static let boardSharePdf = "Share as PDF"
    public static let boardShareImage = "Share as Image"
    public static let boardExportSvg = "Export as SVG…"
    public static let boardExportFramePdf = "Export Frame as PDF…"
    public static let boardCopyText = "Copy Text"
    public static let boardEmbedPlaceholder = "Embedded content"
    public static let boardImageFailed = "Couldn't load the image."
    public static let spacesTitle = "Spaces"
    public static let spacesContinueWorking = "Continue working"
    public static let spacesPinned = "Pinned"
    public static let spacesAllMySpaces = "All my Spaces"
    public static let spacesPin = "Pin Space"
    public static let spacesUnpin = "Unpin Space"
    public static let spacesClearLens = "All Spaces"
    public static let spacesScopeAll = "All"
    public static let spacesScopeNeedsYou = "Needs you"
    public static let spacesScopePosts = "Posts"
    public static let spacesScopeDocs = "Docs"
    public static let spacesScopeUpdates = "Updates"
    public static let spacesOutline = "Outline"
    public static let spacesSubspaces = "Subspaces"
    public static let spacesStages = "Stages"
    public static let spacesAllStages = "All stages"
    public static let spacesCurrentStage = "Current"
    public static let spacesLeads = "Leads"
    public static let spacesMembers = "Members"
    public static let spacesJoinVideoMeeting = "Join video meeting"
    public static let spacesOpenInBrowser = "Open in browser"
    public static let spacesJoinSpace = "Join Space"
    public static let spacesApplySpace = "Request to join"
    public static let spacesWouldJoinNotice = "Joining also adds you to: {spaces}"
    public static let spacesWelcomeTitle = "Welcome to {space}"
    public static let spacesWelcomeContinue = "Start working"
    public static let spacesReviewMode = "Review Mode"
    public static let spacesResponses = "Responses"
    public static let spacesResponsesCount = "{count} responses"
    public static let spacesAddResponse = "Add response"
    public static let spacesQuoteInDiscussion = "Quote in discussion"
    public static let spacesDiscussion = "Discussion"
    public static let spacesComments = "Comments"
    public static let spacesReturnTo = "Return to {title}"
    public static let spacesPollSubmit = "Submit"
    public static let spacesPollClosed = "Poll closed"
    public static let spacesPollVotesCount = "{count} votes"
    public static let spacesPollVotesOne = "1 vote"
    public static let spacesPollVotesMany = "{count} votes"
    public static let spacesPollChooseOne = "Choose 1"
    public static let spacesPollChooseExact = "Choose {count}"
    public static let spacesPollChooseRange = "Choose {min}–{max}"
    public static let spacesPollChooseAtLeast = "Choose at least {min}"
    public static let spacesResponsesOne = "1 response"
    public static let spacesResponsesMany = "{count} responses"
    public static let spacesMembersOne = "1 member"
    public static let spacesMembersMany = "{count} members"
    public static let spacesOpenInSpace = "Open in Space"
    public static let spacesBackToPost = "Back to post"
    public static let spacesPollVoted = "Vote recorded"
    public static let spacesEmptyList = "Nothing here yet"
    public static let spacesEmptyNeedsYou = "Nothing needs your attention in this Space"
    public static let spacesUpdatesEmpty = "No updates yet"
    public static let spacesUpdatesConnecting = "Loading updates…"
    public static let activityNeedsYou = "Needs you"
    public static let activityMoved = "Moved"
    public static let activityAllCaughtUp = "That's everything"
    public static let activityStillOpen = "Still open"
    public static let activityEarlier = "Earlier"
    public static let activityQueueNext = "Next"
    public static let activityQueueDone = "Done"
    public static let activityAcceptInvite = "Accept"
    public static let activityDeclineInvite = "Decline"
    public static let activityMarkAllRead = "Mark all read"
    public static let officeOpenDocument = "Open document"
    public static let officeConnecting = "Opening document…"
    public static let officeViewOnly = "View only"
    public static let officeOpenInBrowser = "Open in browser"
    public static let officeReload = "Reload"
    public static let officeLoadFailed = "Couldn't open the document."
    public static let officeTypeText = "Document"
    public static let officeTypeSheet = "Spreadsheet"
    public static let officeTypeSlides = "Presentation"
    public static let officeTypeDrawing = "Drawing"
    public static let pdfOpenDocument = "Open PDF"
    public static let pdfKindLabel = "PDF"
    public static let pdfLoading = "Opening PDF…"
    public static let pdfLoadFailed = "Couldn't open this PDF."
    public static let pdfPageOf = "Page {current} of {total}"
    public static let pdfDownload = "Save PDF…"
    public static let pdfShare = "Share PDF"
    public static let pdfSavedTo = "Saved to {filename}"
    public static let activityGroupSummarySingleActor = "{first} · {count} updates on {target}"
    public static let activityGroupSummaryTwo = "{first} and {second} · {count} updates on {target}"
    public static let activityGroupSummaryThree = "{first}, {second} and 1 other · {count} updates on {target}"
    public static let activityGroupSummaryMany = "{first}, {second} and {others} others · {count} updates on {target}"
    public static let activityGroupExpand = "Show {count} updates"
    public static let activityGroupCollapse = "Collapse"
    public static let spacesMemoDock = "Dock memo"
    public static let spacesMemoPopout = "Open in window"
    public static let spacesCmdOutline = "Space outline"
    public static let spacesCmdDiscussion = "Toggle discussion"
    public static let spacesCmdReviewMode = "Toggle responses"
    public static let spacesCmdExitReview = "Exit responses"
    public static let spacesCmdJourneyBack = "Back"
    public static let spacesCmdReturnStrip = "Return to previous item"
    public static let spacesCmdDockedMemo = "Toggle docked memo"
    public static let spacesCmdNextStage = "Next stage"
    public static let spacesCmdPrevStage = "Previous stage"
    public static let activitySinceSpacesOne = "Since {since} · 1 Space"
    public static let activitySinceSpacesMany = "Since {since} · {count} Spaces"
    public static let activitySinceThisMorning = "this morning"
    public static let activitySinceYesterday = "yesterday"
    public static let activityFilterShow = "Show"
    public static let activityFilterEverything = "Everything"
    public static let activityFilterUnreadOnly = "Unread only"
    public static let activityStillOpenCount = "Still open ({count})"
    public static let activityEarlierDisclosure = "Earlier ›"
    public static let activityQueueHeader = "Needs you · {current} / {total}"
    public static let activityGroupNewCount = "{title} · {count} new"
    public static let activityGroupReasonMentioned = "{actor} mentioned you: \"{excerpt}\""
    public static let activityGroupReasonReplied = "{actor} replied to you: \"{excerpt}\""
    public static let activityGroupReasonCommentsOnResponse = "{count} comments on your response"
    public static let activityGroupReasonLatest = "{actor}: \"{excerpt}\""
    public static let activityGroupMoreInDiscussion = "+{count} more in Discussion ›"
    public static let activityOpenInNamedSpace = "Open in {space}"
    public static let spacesOtherSpaces = "Other Spaces"
    public static let spacesNeedsYouBand = "Needs you ({count})"
    public static let spacesNeedsYouMore = "+{count} more"
    public static let spacesThisStage = "This stage"
    public static let spacesReviewHeader = "Review · {title} · {current} / {total}"
    public static let spacesRespondingTo = "Responding to: {title}"
    public static let spacesMemoOpenBeside = "Open beside"
    public static let spacesMemoShowingBeside = "Showing beside ✓"
    public static let spacesMemoDockedBadge = "Docked"
    public static let spacesMemoFromReference = "From: {title}"
    public static let spacesPollResultsHidden = "Vote to see results"
    public static let officeFallbackUnavailable = "Open in browser to view; the discussion stays here."
    public static let spacesWriteCommentPlaceholder = "Write a comment…"
    public static let activityGroupNewSuffix = "{count} new"
    public static let spacesReviewTitlePrefix = "Review · {title}"
    public static let spacesNewPost = "New post"
    public static let spacesQuickCreate = "Create"
    public static let spacesCreateTextPost = "Text post"
    public static let spacesCreateLinkPost = "Link"
    public static let spacesCreateMemo = "Memo"
    public static let spacesCreateWhiteboard = "Whiteboard"
    public static let spacesCreateOfficeDoc = "Document"
    public static let spacesCreateOfficeSheet = "Spreadsheet"
    public static let spacesCreateOfficeSlides = "Presentation"
    public static let spacesDraftBadge = "Draft"
    public static let spacesDraftsSection = "Drafts ({count})"
    public static let spacesDraftSave = "Save draft"
    public static let spacesDraftSaved = "Draft saved"
    public static let spacesDraftDiscard = "Discard draft"
    public static let spacesDraftPublish = "Publish"
    public static let spacesDraftPublishing = "Publishing…"
    public static let spacesDraftPublishFailed = "Couldn't publish. Review and try again."
    public static let spacesDraftRetryPublish = "Retry publish"
    public static let spacesDraftTitlePlaceholder = "Title"
    public static let spacesDraftTaglinePlaceholder = "Short summary (optional)"
    public static let spacesDraftBodyPlaceholder = "Write your post or notes…"
    public static let spacesDraftLinkPlaceholder = "https://…"
    public static let spacesDraftNotifyMembers = "Notify Space members"
    public static let spacesPostEdit = "Edit post"
    public static let spacesPostDelete = "Delete post"
    public static let spacesPostDeleteConfirm = "Delete this post permanently?"
    public static let spacesPostArchive = "Archive"
    public static let spacesPostPublish = "Publish now"
    public static let spacesPostReact = "React"
    public static let spacesRoomWatch = "Watch"
    public static let spacesRoomWatching = "Watching"
    public static let spacesSearchPlaceholder = "Search {space}…"
    public static let spacesSearchAllPlaceholder = "Search Spaces, posts, and documents…"
    public static let spacesSearchNoResults = "No matching results"
    public static let spacesApplyToJoin = "Apply to join"
    public static let spacesApplyMessagePlaceholder = "Tell Space leads why you'd like to join (optional)…"
    public static let spacesApplySubmit = "Submit application"
    public static let spacesApplyPending = "Application pending"
    public static let spacesForumTitle = "Forum"
    public static let spacesForumEmpty = "No discussions yet"
    public static let spacesForumNewDiscussion = "New discussion"
    public static let spacesLiveUpdated = "Updated just now"

    public static let allByKey: [String: String] = [
        "app.name": "Alkemio",
        "nav.chats": "Chats",
        "nav.spaces": "Spaces",
        "nav.activity": "Activity",
        "nav.calendar": "Calendar",
        "nav.settings": "Settings",
        "filter.all": "All",
        "filter.unread": "Unread",
        "filter.people": "People",
        "filter.groups": "Groups",
        "filter.archived": "Archived",
        "signin.title": "Welcome to Alkemio",
        "signin.subtitle": "Sign in to chat with the people and communities you work with.",
        "signin.primary_button": "Sign in to Alkemio",
        "signin.browser_hint": "We'll open your browser to sign in securely.",
        "signin.waiting": "Finish signing in in your browser…",
        "signin.reopen_browser": "Reopen browser",
        "signin.cancel": "Cancel",
        "signin.change_server": "Change server…",
        "signin.server_chip": "Server: {host}",
        "signin.server_default_label": "Alkemio (default)",
        "signin.server_custom_label": "Custom…",
        "signin.server_placeholder": "https://alkem.io",
        "signin.restoring": "Opening your chats…",
        "signin.restoring_slow": "Taking longer than usual",
        "signin.sign_out": "Sign out",
        "chatlist.search_placeholder": "Search",
        "chatlist.new_chat": "New Chat",
        "chatlist.empty_all": "No chats yet",
        "chatlist.empty_all_cta": "Start a Chat",
        "chatlist.empty_unread": "No unread chats",
        "chatlist.empty_people": "No people chats yet",
        "chatlist.empty_groups": "No groups yet",
        "chatlist.draft_prefix": "Draft:",
        "chatlist.in_call": "Call in progress",
        "chatlist.typing": "typing…",
        "new_chat.title": "New Chat",
        "new_chat.search_placeholder": "Search people",
        "new_chat.new_group": "New Group",
        "new_chat.group_name_placeholder": "Group name",
        "new_chat.group_topic_placeholder": "Description (optional)",
        "new_chat.create": "Create",
        "new_chat.creating": "Creating…",
        "new_chat.no_results": "No one found for \"{query}\"",
        "header.chat_info": "Chat Info",
        "header.search_in_chat": "Search in Chat",
        "header.voice_call": "Voice Call",
        "header.video_call": "Video Call",
        "header.people_count": "{count} people",
        "header.online": "Online",
        "header.away": "Away",
        "header.offline": "Offline",
        "header.unknown_person": "Unknown person",
        "timeline.new_messages": "New messages",
        "timeline.say_hello": "Say hello to start the conversation.",
        "timeline.edited": "(edited)",
        "timeline.reply_to": "Reply to {name}",
        "timeline.edit_message": "Edit message",
        "timeline.drop_to_attach": "Drop to attach",
        "timeline.drop_to_chat": "to {chat}",
        "timeline.reactions": "Reactions…",
        "timeline.view_reactions": "View Reactions",
        "timeline.reactions_all": "All",
        "timeline.reactions_empty": "No reactions yet",
        "timeline.reactions_add": "Add reaction",
        "timeline.reactions_tooltip_two": "{first} and {second}",
        "timeline.reactions_tooltip_three": "{first}, {second} and {third}",
        "timeline.reactions_tooltip_others": "{first}, {second} and {count} others",
        "timeline.reactions_load_error": "Couldn't load reactions",
        "timeline.retry": "Retry",
        "timeline.reply": "Reply",
        "timeline.more_actions": "More actions",
        "timeline.delete_message": "Delete Message",
        "timeline.copy_message": "Copy Message",
        "timeline.forward_message": "Forward…",
        "timeline.seen_by_count": "{count} Seen",
        "timeline.read_by_title": "Read by ({count})",
        "timeline.read_by_empty": "No one has read this message yet",
        "composer.placeholder_chat": "Message {name}",
        "composer.placeholder_thread": "Reply in thread",
        "composer.placeholder_caption": "Add a caption…",
        "composer.everyone_label": "Everyone in this chat",
        "composer.no_one_found": "No one found",
        "composer.attach_photo_video": "Photo or Video",
        "composer.attach_file": "File",
        "media.voice_message": "Voice message",
        "media.audio_message": "Audio",
        "media.show_in_folder": "Show in Folder",
        "media.show_in_chat": "Show in Chat",
        "media.save": "Save",
        "media.save_as": "Save As…",
        "media.copy_image": "Copy Image",
        "media.share": "Share",
        "media.open_with": "Open With…",
        "media.fit": "Fit",
        "media.actual_size": "100%",
        "media.zoom_in": "Zoom In",
        "media.zoom_out": "Zoom Out",
        "media.previous": "Previous",
        "media.next": "Next",
        "media.position_counter": "{index} of {total}",
        "media.load_error": "Couldn't load this image",
        "inspector.thread": "Thread",
        "inspector.chat_info": "Chat Info",
        "inspector.contact_info": "Contact Info",
        "inspector.group_info": "Group Info",
        "inspector.search": "Search",
        "inspector.close": "Close",
        "inspector.no_replies": "No replies yet",
        "inspector.add_people": "Add People",
        "inspector.people_count": "People ({count})",
        "inspector.banned_people": "Banned people",
        "inspector.leave_group": "Leave Group",
        "inspector.view_full_profile": "View Full Profile…",
        "inspector.folders": "Folders",
        "inspector.pin_chat": "Pin Chat",
        "inspector.unpin_chat": "Unpin Chat",
        "inspector.archive_chat": "Archive Chat",
        "inspector.unarchive_chat": "Unarchive Chat",
        "inspector.reset_conversation": "Reset Conversation",
        "inspector.change_photo": "Change Photo",
        "inspector.shared": "Shared",
        "inspector.shared_media": "Media",
        "inspector.shared_files": "Files",
        "inspector.shared_links": "Links",
        "inspector.shared_empty_media": "No photos or videos shared yet",
        "inspector.shared_empty_files": "No files or voice notes shared yet",
        "inspector.shared_empty_links": "No links shared yet",
        "profile.ai_assistant": "AI assistant",
        "profile.organization": "Organization",
        "profile.message": "Message",
        "profile.call": "Call",
        "profile.change_photo": "Change",
        "profile.choose_photo": "Choose Photo…",
        "profile.remove_photo": "Remove Photo",
        "profile.uploading_photo": "Uploading photo…",
        "profile.edit": "Edit Profile…",
        "quick_switcher.placeholder": "Jump to a chat or search",
        "quick_switcher.recent": "Recent",
        "quick_switcher.chats": "Chats",
        "quick_switcher.folders": "Folders",
        "quick_switcher.search_messages": "Search messages for \"{query}\"",
        "quick_switcher.footer_hint": "↵ Open · ↑↓ Navigate · esc Close",
        "folders.all": "All",
        "folders.unread": "Unread",
        "folders.people": "People",
        "folders.groups": "Groups",
        "folders.new_folder": "New Folder",
        "folders.edit_folder": "Edit Folder",
        "folders.delete_folder": "Delete Folder",
        "folders.delete_folder_confirm": "Chats stay in your list; only the folder is removed.",
        "folders.add_to_folder": "Add to Folder",
        "folders.remove_from_folder": "Remove from Folder",
        "folders.mark_all_read": "Mark Folder as Read",
        "folders.name_placeholder": "Folder name",
        "folders.select_chats": "Included Chats",
        "folders.empty_title": "No chats in this folder",
        "folders.empty_body": "Right-click any chat to add it here.",
        "folders.more_folders": "More folders",
        "folders.show_unread_count": "Show unread count",
        "folders.hide_folder": "Hide from bar",
        "settings.title": "Settings",
        "settings.tab_general": "General",
        "settings.tab_notifications": "Notifications & Sounds",
        "settings.tab_folders": "Folders",
        "settings.tab_privacy": "Privacy & Account",
        "settings.tab_account": "Account",
        "settings.tab_advanced": "Advanced",
        "settings.alkemio_server": "Alkemio server",
        "settings.connection_connected": "Connected",
        "settings.connection_connecting": "Connecting…",
        "settings.connection_reconnecting": "Reconnecting…",
        "settings.connection_offline": "Offline",
        "settings.sign_out_title": "Sign out of Alkemio?",
        "settings.sign_out_message": "You'll need to sign in again to see your chats on this device.",
        "settings.send_key": "Send message with",
        "settings.send_key_enter": "Enter",
        "settings.send_key_modifier": "⌘/Ctrl + Enter",
        "settings.appearance": "Appearance",
        "settings.appearance_system": "System",
        "settings.appearance_light": "Light",
        "settings.appearance_dark": "Dark",
        "settings.show_link_previews": "Show link previews",
        "settings.show_archived_chats": "Show archived chats",
        "settings.experimental_header": "Experimental",
        "settings.experimental_badge": "Experimental",
        "settings.experimental_spaces": "Enable Spaces",
        "settings.experimental_spaces_note": "Experimental: preview native Spaces, posts, forums, and collaborative documents inside Alkemio. When off, Space links open in your browser.",
        "settings.close_to_tray": "Keep running in menu bar / tray",
        "settings.launch_at_login": "Launch Alkemio at login",
        "settings.notifications_enabled": "Enable desktop notifications",
        "settings.notifications_local_note": "These notification and sound settings apply only to this app and are separate from your Alkemio web notifications.",
        "settings.notifications_scope": "Notify me for",
        "settings.notifications_scope_all": "All messages",
        "settings.notifications_scope_mentions": "People & mentions",
        "settings.notifications_scope_off": "Nothing",
        "settings.notifications_show_preview": "Show message preview in alerts",
        "settings.notifications_play_sound": "Play sound for incoming messages",
        "settings.notifications_sound": "Notification sound",
        "settings.notifications_sound_default": "Chime (Default)",
        "settings.notifications_sound_pop": "Pop",
        "settings.notifications_sound_bell": "Bell",
        "settings.notifications_sound_soft": "Soft",
        "settings.notifications_sound_none": "None",
        "settings.notifications_preview_sound": "Preview",
        "settings.notifications_sound_open_chat": "Play sound in active chat",
        "settings.notifications_mute_in_call": "Mute sounds during calls",
        "settings.notifications_os_disabled": "Notifications are turned off in system settings.",
        "settings.notifications_open_system_settings": "Open System Settings",
        "settings.badge_mode": "App icon badge",
        "settings.badge_mode_messages": "Unread messages",
        "settings.badge_mode_chats": "Unread chats",
        "settings.badge_mode_off": "Off",
        "settings.privacy_read_receipts": "Send read receipts",
        "settings.privacy_typing_indicators": "Show when I'm typing",
        "settings.account_contactability_header": "Alkemio Account Privacy",
        "settings.account_contactability_note": "These settings sync with your Alkemio account across web and apps.",
        "settings.account_who_can_message": "Who can start a chat with me",
        "settings.account_contact_anyone": "Anyone on Alkemio",
        "settings.account_contact_nobody": "Nobody",
        "settings.account_allow_email_contact": "Allow others to contact me by email",
        "settings.account_profile_visibility": "Profile visibility",
        "settings.account_visibility_public": "Public",
        "settings.account_visibility_registered": "Signed-in members",
        "settings.account_visibility_members": "Shared spaces only",
        "settings.account_show_roles": "Show contribution roles publicly",
        "settings.account_privacy_loading": "Loading account privacy…",
        "settings.account_privacy_unavailable": "Account privacy settings unavailable.",
        "profile.avatar_read_error": "Couldn't read that photo.",
        "profile.avatar_empty_error": "That photo file is empty.",
        "profile.avatar_type_error": "Please choose a PNG, JPEG, or WebP photo.",
        "profile.avatar_too_large": "Please choose an image smaller than 20 MB.",
        "profile.display_name_empty_error": "Display name can't be empty.",
        "inspector.shared_jump": "Jump",
        "inspector.shared_link_fallback": "Link",
        "inspector.shared_open_link": "Open link in browser",
        "files.blocked_executable_toast": "For safety, Alkemio opened this file's folder instead of running it.",
        "action.try_again": "Try Again",
        "action.retry": "Retry",
        "thread.subtitle_one": "in {chat} · 1 reply",
        "thread.subtitle_many": "in {chat} · {count} replies",
        "thread.reply_placeholder": "Reply in thread",
        "feed.title": "Notifications",
        "feed.tab_all": "All",
        "feed.tab_unread": "Unread",
        "feed.tab_mentions": "Mentions",
        "feed.tab_invitations": "Invitations",
        "feed.mark_all_read": "Mark all read",
        "feed.mark_read": "Mark as read",
        "feed.mark_unread": "Mark as unread",
        "feed.toggle_read": "Toggle read",
        "feed.open_in_browser": "Open in Alkemio",
        "feed.open_in_browser_action": "Open in Browser",
        "feed.open_memo": "Open Memo",
        "feed.open_whiteboard": "Open Whiteboard",
        "feed.open_chat": "Open Chat",
        "feed.copy_link": "Copy link",
        "feed.select_title": "Select a notification",
        "feed.select_body": "Choose an update from the list to preview its details or open it.",
        "feed.unread_count_one": "1 unread notification",
        "feed.unread_count_many": "{count} unread notifications",
        "feed.kind_memo": "Memo",
        "feed.kind_whiteboard": "Whiteboard",
        "feed.kind_space": "Space update",
        "feed.kind_invitation": "Invitation",
        "feed.kind_mention": "Mention",
        "feed.kind_update": "Activity",
        "feed.status_read": "Read",
        "feed.status_unread": "Unread",
        "feed.whiteboard_browser_hint": "Whiteboards open in your browser for now.",
        "feed.space_browser_hint": "Space posts and discussions open in Alkemio on the web.",
        "feed.activity_next": "Next notification",
        "feed.activity_prev": "Previous notification",
        "feed.activity_open": "Open notification",
        "feed.activity_clear": "Clear selection",
        "feed.empty_title": "You're all caught up",
        "feed.empty_body": "Updates from Alkemio spaces, challenges, and posts appear here.",
        "feed.load_more": "Load more",
        "feed.error_loading": "Couldn't load notifications",
        "calls.local_you": "You",
        "calls.back_to_chat": "Back to chat",
        "calls.expand_stage": "Return to call",
        "calls.leave": "Leave",
        "calls.accept": "Accept",
        "calls.accept_video": "Video",
        "calls.decline": "Decline",
        "calls.mute_mic": "Mute microphone",
        "calls.unmute_mic": "Unmute microphone",
        "calls.camera_on": "Turn camera on",
        "calls.camera_off": "Turn camera off",
        "calls.share_screen": "Share screen",
        "calls.stop_sharing": "Stop sharing",
        "calls.participants": "People",
        "calls.audio_devices": "Audio devices",
        "calls.layout_grid": "Grid",
        "calls.layout_speaker": "Speaker",
        "calls.layout_share_focus": "Share focus",
        "calls.incoming": "{name} is calling…",
        "calls.interrupted": "The call was interrupted. Reconnecting…",
        "calls.join_failed": "Couldn't join the call. Try again.",
        "calls.screen_permission": "Alkemio can't see your screens yet.",
        "calls.screen_tabs_screens": "Screens",
        "calls.screen_tabs_windows": "Windows",
        "calls.screen_share_sound": "Share sound",
        "calls.screen_show_pointer": "Show pointer",
        "calls.screen_optimize_for": "Optimise for",
        "calls.screen_optimize_text": "Text",
        "calls.screen_optimize_motion": "Motion",
        "calls.sharing_status": "Sharing: {title}",
        "calls.you_are_sharing": "You're sharing {title}",
        "calls.undock": "Undock",
        "calls.dock": "Dock",
        "calls.focus_window": "Show call",
        "calls.in_separate_window": "In separate window",
        "calls.chat": "Chat",
        "calls.hide_chat": "Hide chat",
        "calls.show_chat": "Show chat",
        "calls.screen_share_tile": "{name}'s screen",
        "calls.stop_broadcast": "Stop broadcast",
        "a11y.chat_list": "Chats list",
        "a11y.message_timeline": "Messages",
        "a11y.message_composer": "Message composer",
        "a11y.send_message": "Send message",
        "a11y.attach_file": "Attach file",
        "a11y.choose_emoji": "Choose emoji",
        "a11y.start_voice_call": "Start voice call",
        "a11y.start_video_call": "Start video call",
        "a11y.toggle_inspector": "Toggle chat info",
        "a11y.search_in_chat": "Search in chat",
        "a11y.open_notifications": "Open notifications",
        "a11y.open_settings": "Open settings",
        "a11y.edit_profile": "Edit your profile",
        "a11y.message_actions": "Message actions",
        "error.offline": "You're offline. We'll keep trying.",
        "error.unavailable": "Alkemio is temporarily unavailable. Try again in a moment.",
        "error.unauthenticated": "You've been signed out. Sign in again to continue.",
        "error.second_factor_required": "Two-factor verification is required. Please verify your Alkemio account.",
        "error.forbidden": "You don't have permission to do that.",
        "error.not_found": "That chat or message is no longer available.",
        "error.rate_limited": "Slow down a little. Try again in {seconds} seconds.",
        "error.invalid_input": "That didn't work. Check what you entered and try again.",
        "error.storage": "Alkemio couldn't save locally. Check your free disk space.",
        "error.unknown": "Something went wrong. Try again.",
        "error.copy_details": "Copy details",
        "doc.kind_memo": "Memo",
        "doc.kind_whiteboard": "Whiteboard",
        "doc.opening": "Opening…",
        "doc.open": "Open",
        "doc.open_in_browser": "Open in Browser",
        "doc.copy_link": "Copy Link",
        "doc.rename": "Rename",
        "doc.delete": "Delete…",
        "doc.delete_confirm": "Delete “{title}”? This can't be undone.",
        "doc.unavailable_toast": "This document isn't available.",
        "doc.context_line": "{kind} · {space}",
        "doc.people_here": "{count} people here",
        "doc.following_you": "Following you",
        "doc.jump_to_cursor": "Jump to Cursor",
        "doc.status_connecting": "Connecting…",
        "doc.status_loading": "Loading latest changes…",
        "doc.status_saved": "Saved",
        "doc.status_saving": "Saving…",
        "doc.status_save_delayed": "Saving is taking longer than usual…",
        "doc.status_offline": "Offline — changes are kept on this device",
        "doc.status_reconnecting": "Reconnecting…",
        "doc.status_view_only": "View only",
        "doc.status_problem": "Can't save",
        "doc.banner_deleted": "This document was deleted.",
        "doc.banner_unavailable": "This document isn't available. It may have been deleted, or you may not have access.",
        "doc.banner_not_saved": "Recent changes couldn't be saved on the server. Export your version so nothing is lost.",
        "doc.banner_size_limit": "This document has reached its size limit, so your latest change wasn't saved.",
        "doc.banner_change_refused": "A change couldn't be accepted by the server.",
        "doc.banner_access_changed": "You can no longer edit this document, and some of your changes weren't saved.",
        "doc.banner_single_editor": "Someone else is editing right now. This space allows one editor at a time.",
        "doc.banner_no_edit_access": "You can view this document, but you don't have permission to edit it.",
        "doc.banner_full": "This document has the maximum number of people in it right now. We'll keep trying.",
        "doc.banner_offline": "You're offline. Keep working — your changes will sync when you're back.",
        "doc.banner_restored": "Changes from your last session were restored and synced.",
        "doc.action_export_mine": "Export My Version",
        "doc.action_reload_saved": "Reload Saved Version",
        "doc.action_try_again": "Try Again",
        "doc.action_retry_now": "Retry Now",
        "doc.action_discard": "Discard",
        "doc.action_keep_open": "Keep Open",
        "doc.action_discard_close": "Discard and Close",
        "doc.unsaved_title": "Some changes can't be saved",
        "doc.unsaved_body": "These changes can't be saved right now. Keep the document open, export your version, or discard them.",
        "doc.quit_saving": "Saving changes…",
        "doc.quit_now": "Quit Now",
        "doc.quit_hint": "Unsaved changes stay on this device and sync next time.",
        "doc.undo": "Undo",
        "doc.redo": "Redo",
        "doc.export_pdf": "Export as PDF…",
        "doc.export_image": "Export as Image…",
        "doc.export_markdown": "Export as Markdown…",
        "doc.export_pdf_busy": "The PDF service is busy. Try again in a moment.",
        "doc.export_pdf_too_large": "This memo is too large to export as PDF.",
        "doc.export_failed": "Exporting failed. Try again.",
        "doc.unsupported_content": "Unsupported content",
        "memo.heading": "Heading",
        "memo.style_text": "Text",
        "memo.style_heading": "Heading {level}",
        "memo.bold": "Bold",
        "memo.italic": "Italic",
        "memo.underline": "Underline",
        "memo.strikethrough": "Strikethrough",
        "memo.inline_code": "Code",
        "memo.highlight": "Highlight",
        "memo.bullet_list": "Bullet List",
        "memo.numbered_list": "Numbered List",
        "memo.indent": "Indent",
        "memo.outdent": "Outdent",
        "memo.quote": "Quote",
        "memo.code_block": "Code Block",
        "memo.code_language": "Language",
        "memo.divider": "Divider",
        "memo.link": "Link",
        "memo.link_url": "Address",
        "memo.link_text": "Text",
        "memo.link_remove": "Remove Link",
        "memo.image": "Image",
        "memo.image_load": "Load image",
        "memo.image_uploading": "Uploading…",
        "memo.image_failed": "Couldn't upload the image.",
        "memo.image_format": "Unsupported image format. Use {formats}.",
        "memo.image_too_large": "Image is too large. The maximum is {size}.",
        "memo.table": "Table",
        "memo.table_row_above": "Insert Row Above",
        "memo.table_row_below": "Insert Row Below",
        "memo.table_col_left": "Insert Column Left",
        "memo.table_col_right": "Insert Column Right",
        "memo.table_delete_row": "Delete Row",
        "memo.table_delete_col": "Delete Column",
        "memo.table_delete": "Delete Table",
        "memo.embed_open": "Open in Browser",
        "memo.embed_blocked": "Blocked embed",
        "memo.slash_hint": "Type to filter",
        "memo.find": "Find in memo",
        "board.tool_select": "Select",
        "board.tool_hand": "Hand",
        "board.tool_rectangle": "Rectangle",
        "board.tool_diamond": "Diamond",
        "board.tool_ellipse": "Ellipse",
        "board.tool_arrow": "Arrow",
        "board.tool_line": "Line",
        "board.tool_draw": "Draw",
        "board.tool_text": "Text",
        "board.tool_image": "Image",
        "board.tool_frame": "Frame",
        "board.tool_eraser": "Eraser",
        "board.tool_laser": "Laser Pointer",
        "board.tool_lock": "Keep tool active",
        "board.style_stroke": "Stroke",
        "board.style_fill": "Fill",
        "board.style_width": "Stroke Width",
        "board.style_dash": "Stroke Style",
        "board.style_corners": "Corners",
        "board.style_text_size": "Text Size",
        "board.style_arrow_type": "Arrow Type",
        "board.style_arrowheads": "Arrowheads",
        "board.style_opacity": "Opacity",
        "board.style_more": "More",
        "board.style_sloppiness": "Sloppiness",
        "board.style_mixed": "Mixed",
        "board.arrange_front": "Bring to Front",
        "board.arrange_forward": "Bring Forward",
        "board.arrange_backward": "Send Backward",
        "board.arrange_back": "Send to Back",
        "board.group": "Group",
        "board.ungroup": "Ungroup",
        "board.duplicate": "Duplicate",
        "board.delete": "Delete",
        "board.select_all": "Select All",
        "board.lock": "Lock",
        "board.zoom_in": "Zoom In",
        "board.zoom_out": "Zoom Out",
        "board.zoom_reset": "Reset Zoom",
        "board.zoom_fit": "Zoom to Fit",
        "board.zoom_selection": "Zoom to Selection",
        "board.scroll_to_content": "Scroll back to content",
        "board.view_grid": "Show Grid",
        "board.view_snap": "Snap to Objects",
        "board.view_minimap": "Minimap",
        "board.view_finger_draw": "Draw with Finger",
        "board.frames": "Frames",
        "board.frames_empty": "No frames yet",
        "board.next_frame": "Next Frame",
        "board.prev_frame": "Previous Frame",
        "board.find": "Find on canvas",
        "board.follow": "Follow {name}",
        "board.following": "Following {name}",
        "board.stop_following": "Stop Following",
        "board.follow_ended": "{name} left, so you're no longer following.",
        "board.reactions": "Reactions",
        "board.timer": "Timer",
        "board.timer_start": "Start",
        "board.timer_cancel": "Cancel Timer",
        "board.timer_done": "Time's up",
        "board.timer_hint": "The timer stops if you close this whiteboard.",
        "board.view_only": "View only",
        "board.view_only_phone": "Whiteboards are view-only on phones. Edit on a tablet or computer.",
        "board.share_pdf": "Share as PDF",
        "board.share_image": "Share as Image",
        "board.export_svg": "Export as SVG…",
        "board.export_frame_pdf": "Export Frame as PDF…",
        "board.copy_text": "Copy Text",
        "board.embed_placeholder": "Embedded content",
        "board.image_failed": "Couldn't load the image.",
        "spaces.title": "Spaces",
        "spaces.continue_working": "Continue working",
        "spaces.pinned": "Pinned",
        "spaces.all_my_spaces": "All my Spaces",
        "spaces.pin": "Pin Space",
        "spaces.unpin": "Unpin Space",
        "spaces.clear_lens": "All Spaces",
        "spaces.scope_all": "All",
        "spaces.scope_needs_you": "Needs you",
        "spaces.scope_posts": "Posts",
        "spaces.scope_docs": "Docs",
        "spaces.scope_updates": "Updates",
        "spaces.outline": "Outline",
        "spaces.subspaces": "Subspaces",
        "spaces.stages": "Stages",
        "spaces.all_stages": "All stages",
        "spaces.current_stage": "Current",
        "spaces.leads": "Leads",
        "spaces.members": "Members",
        "spaces.join_video_meeting": "Join video meeting",
        "spaces.open_in_browser": "Open in browser",
        "spaces.join_space": "Join Space",
        "spaces.apply_space": "Request to join",
        "spaces.would_join_notice": "Joining also adds you to: {spaces}",
        "spaces.welcome_title": "Welcome to {space}",
        "spaces.welcome_continue": "Start working",
        "spaces.review_mode": "Review Mode",
        "spaces.responses": "Responses",
        "spaces.responses_count": "{count} responses",
        "spaces.add_response": "Add response",
        "spaces.quote_in_discussion": "Quote in discussion",
        "spaces.discussion": "Discussion",
        "spaces.comments": "Comments",
        "spaces.return_to": "Return to {title}",
        "spaces.poll_submit": "Submit",
        "spaces.poll_closed": "Poll closed",
        "spaces.poll_votes_count": "{count} votes",
        "spaces.poll_votes_one": "1 vote",
        "spaces.poll_votes_many": "{count} votes",
        "spaces.poll_choose_one": "Choose 1",
        "spaces.poll_choose_exact": "Choose {count}",
        "spaces.poll_choose_range": "Choose {min}–{max}",
        "spaces.poll_choose_at_least": "Choose at least {min}",
        "spaces.responses_one": "1 response",
        "spaces.responses_many": "{count} responses",
        "spaces.members_one": "1 member",
        "spaces.members_many": "{count} members",
        "spaces.open_in_space": "Open in Space",
        "spaces.back_to_post": "Back to post",
        "spaces.poll_voted": "Vote recorded",
        "spaces.empty_list": "Nothing here yet",
        "spaces.empty_needs_you": "Nothing needs your attention in this Space",
        "spaces.updates_empty": "No updates yet",
        "spaces.updates_connecting": "Loading updates…",
        "activity.needs_you": "Needs you",
        "activity.moved": "Moved",
        "activity.all_caught_up": "That's everything",
        "activity.still_open": "Still open",
        "activity.earlier": "Earlier",
        "activity.queue_next": "Next",
        "activity.queue_done": "Done",
        "activity.accept_invite": "Accept",
        "activity.decline_invite": "Decline",
        "activity.mark_all_read": "Mark all read",
        "office.open_document": "Open document",
        "office.connecting": "Opening document…",
        "office.view_only": "View only",
        "office.open_in_browser": "Open in browser",
        "office.reload": "Reload",
        "office.load_failed": "Couldn't open the document.",
        "office.type_text": "Document",
        "office.type_sheet": "Spreadsheet",
        "office.type_slides": "Presentation",
        "office.type_drawing": "Drawing",
        "pdf.open_document": "Open PDF",
        "pdf.kind_label": "PDF",
        "pdf.loading": "Opening PDF…",
        "pdf.load_failed": "Couldn't open this PDF.",
        "pdf.page_of": "Page {current} of {total}",
        "pdf.download": "Save PDF…",
        "pdf.share": "Share PDF",
        "pdf.saved_to": "Saved to {filename}",
        "activity.group_summary_single_actor": "{first} · {count} updates on {target}",
        "activity.group_summary_two": "{first} and {second} · {count} updates on {target}",
        "activity.group_summary_three": "{first}, {second} and 1 other · {count} updates on {target}",
        "activity.group_summary_many": "{first}, {second} and {others} others · {count} updates on {target}",
        "activity.group_expand": "Show {count} updates",
        "activity.group_collapse": "Collapse",
        "spaces.memo_dock": "Dock memo",
        "spaces.memo_popout": "Open in window",
        "spaces.cmd_outline": "Space outline",
        "spaces.cmd_discussion": "Toggle discussion",
        "spaces.cmd_review_mode": "Toggle responses",
        "spaces.cmd_exit_review": "Exit responses",
        "spaces.cmd_journey_back": "Back",
        "spaces.cmd_return_strip": "Return to previous item",
        "spaces.cmd_docked_memo": "Toggle docked memo",
        "spaces.cmd_next_stage": "Next stage",
        "spaces.cmd_prev_stage": "Previous stage",
        "activity.since_spaces_one": "Since {since} · 1 Space",
        "activity.since_spaces_many": "Since {since} · {count} Spaces",
        "activity.since_this_morning": "this morning",
        "activity.since_yesterday": "yesterday",
        "activity.filter_show": "Show",
        "activity.filter_everything": "Everything",
        "activity.filter_unread_only": "Unread only",
        "activity.still_open_count": "Still open ({count})",
        "activity.earlier_disclosure": "Earlier ›",
        "activity.queue_header": "Needs you · {current} / {total}",
        "activity.group_new_count": "{title} · {count} new",
        "activity.group_reason_mentioned": "{actor} mentioned you: \"{excerpt}\"",
        "activity.group_reason_replied": "{actor} replied to you: \"{excerpt}\"",
        "activity.group_reason_comments_on_response": "{count} comments on your response",
        "activity.group_reason_latest": "{actor}: \"{excerpt}\"",
        "activity.group_more_in_discussion": "+{count} more in Discussion ›",
        "activity.open_in_named_space": "Open in {space}",
        "spaces.other_spaces": "Other Spaces",
        "spaces.needs_you_band": "Needs you ({count})",
        "spaces.needs_you_more": "+{count} more",
        "spaces.this_stage": "This stage",
        "spaces.review_header": "Review · {title} · {current} / {total}",
        "spaces.responding_to": "Responding to: {title}",
        "spaces.memo_open_beside": "Open beside",
        "spaces.memo_showing_beside": "Showing beside ✓",
        "spaces.memo_docked_badge": "Docked",
        "spaces.memo_from_reference": "From: {title}",
        "spaces.poll_results_hidden": "Vote to see results",
        "office.fallback_unavailable": "Open in browser to view; the discussion stays here.",
        "spaces.write_comment_placeholder": "Write a comment…",
        "activity.group_new_suffix": "{count} new",
        "spaces.review_title_prefix": "Review · {title}",
        "spaces.new_post": "New post",
        "spaces.quick_create": "Create",
        "spaces.create_text_post": "Text post",
        "spaces.create_link_post": "Link",
        "spaces.create_memo": "Memo",
        "spaces.create_whiteboard": "Whiteboard",
        "spaces.create_office_doc": "Document",
        "spaces.create_office_sheet": "Spreadsheet",
        "spaces.create_office_slides": "Presentation",
        "spaces.draft_badge": "Draft",
        "spaces.drafts_section": "Drafts ({count})",
        "spaces.draft_save": "Save draft",
        "spaces.draft_saved": "Draft saved",
        "spaces.draft_discard": "Discard draft",
        "spaces.draft_publish": "Publish",
        "spaces.draft_publishing": "Publishing…",
        "spaces.draft_publish_failed": "Couldn't publish. Review and try again.",
        "spaces.draft_retry_publish": "Retry publish",
        "spaces.draft_title_placeholder": "Title",
        "spaces.draft_tagline_placeholder": "Short summary (optional)",
        "spaces.draft_body_placeholder": "Write your post or notes…",
        "spaces.draft_link_placeholder": "https://…",
        "spaces.draft_notify_members": "Notify Space members",
        "spaces.post_edit": "Edit post",
        "spaces.post_delete": "Delete post",
        "spaces.post_delete_confirm": "Delete this post permanently?",
        "spaces.post_archive": "Archive",
        "spaces.post_publish": "Publish now",
        "spaces.post_react": "React",
        "spaces.room_watch": "Watch",
        "spaces.room_watching": "Watching",
        "spaces.search_placeholder": "Search {space}…",
        "spaces.search_all_placeholder": "Search Spaces, posts, and documents…",
        "spaces.search_no_results": "No matching results",
        "spaces.apply_to_join": "Apply to join",
        "spaces.apply_message_placeholder": "Tell Space leads why you'd like to join (optional)…",
        "spaces.apply_submit": "Submit application",
        "spaces.apply_pending": "Application pending",
        "spaces.forum_title": "Forum",
        "spaces.forum_empty": "No discussions yet",
        "spaces.forum_new_discussion": "New discussion",
        "spaces.live_updated": "Updated just now",
    ]

    public static func format(_ template: String, _ values: [String: String]) -> String {
        var out = template
        for (key, value) in values {
            out = out.replacingOccurrences(of: "{\(key)}", with: value)
        }
        return out
    }
}
