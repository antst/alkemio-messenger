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
    public static let feedMarkAllRead = "Mark all read"
    public static let feedOpenInBrowser = "Open in Alkemio"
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
        "feed.mark_all_read": "Mark all read",
        "feed.open_in_browser": "Open in Alkemio",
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
    ]

    public static func format(_ template: String, _ values: [String: String]) -> String {
        var out = template
        for (key, value) in values {
            out = out.replacingOccurrences(of: "{\(key)}", with: value)
        }
        return out
    }
}
