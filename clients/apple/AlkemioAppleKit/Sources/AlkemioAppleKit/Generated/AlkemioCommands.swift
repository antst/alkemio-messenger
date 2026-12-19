// GENERATED FILE — DO NOT EDIT BY HAND.
// Source: design/tokens.json, design/strings.json, design/commands.json, design/icons.json
// Regenerate with: python3 scripts/gen-design-assets.py --write

import Foundation

/// Cross-platform keyboard command table generated from `design/commands.json`.
public struct ClarityCommand: Identifiable, Hashable, Sendable {
    public let id: String
    public let labelKey: String
    public let category: String
    public let macosChord: String
    public let desktopChord: String
}

public enum ClarityCommands {
    public static let quickSwitcher = ClarityCommand(id: "quick_switcher", labelKey: "quick_switcher.placeholder", category: "navigation", macosChord: "Cmd+K", desktopChord: "Ctrl+K")
    public static let newChat = ClarityCommand(id: "new_chat", labelKey: "chatlist.new_chat", category: "navigation", macosChord: "Cmd+N", desktopChord: "Ctrl+N")
    public static let openSettings = ClarityCommand(id: "open_settings", labelKey: "settings.title", category: "app", macosChord: "Cmd+,", desktopChord: "Ctrl+,")
    public static let searchInChat = ClarityCommand(id: "search_in_chat", labelKey: "header.search_in_chat", category: "navigation", macosChord: "Cmd+F", desktopChord: "Ctrl+F")
    public static let searchEverywhere = ClarityCommand(id: "search_everywhere", labelKey: "chatlist.search_placeholder", category: "navigation", macosChord: "Cmd+Shift+F", desktopChord: "Ctrl+Shift+F")
    public static let selectFolder1To9 = ClarityCommand(id: "select_folder_1_to_9", labelKey: "settings.tab_folders", category: "folders", macosChord: "Cmd+1..9", desktopChord: "Ctrl+1..9")
    public static let nextFolder = ClarityCommand(id: "next_folder", labelKey: "settings.tab_folders", category: "folders", macosChord: "Ctrl+Tab", desktopChord: "Ctrl+Tab")
    public static let previousFolder = ClarityCommand(id: "previous_folder", labelKey: "settings.tab_folders", category: "folders", macosChord: "Ctrl+Shift+Tab", desktopChord: "Ctrl+Shift+Tab")
    public static let nextChat = ClarityCommand(id: "next_chat", labelKey: "nav.chats", category: "navigation", macosChord: "Option+Down", desktopChord: "Alt+Down")
    public static let previousChat = ClarityCommand(id: "previous_chat", labelKey: "nav.chats", category: "navigation", macosChord: "Option+Up", desktopChord: "Alt+Up")
    public static let nextUnreadChat = ClarityCommand(id: "next_unread_chat", labelKey: "filter.unread", category: "navigation", macosChord: "Option+Shift+Down", desktopChord: "Alt+Shift+Down")
    public static let previousUnreadChat = ClarityCommand(id: "previous_unread_chat", labelKey: "filter.unread", category: "navigation", macosChord: "Option+Shift+Up", desktopChord: "Alt+Shift+Up")
    public static let toggleChatInfo = ClarityCommand(id: "toggle_chat_info", labelKey: "header.chat_info", category: "navigation", macosChord: "Cmd+Shift+I", desktopChord: "Ctrl+Shift+I")
    public static let sendMessage = ClarityCommand(id: "send_message", labelKey: "composer.placeholder_chat", category: "composer", macosChord: "Return|Cmd+Return", desktopChord: "Enter|Ctrl+Enter")
    public static let insertNewline = ClarityCommand(id: "insert_newline", labelKey: "composer.placeholder_chat", category: "composer", macosChord: "Shift+Return", desktopChord: "Shift+Enter")
    public static let formatBold = ClarityCommand(id: "format_bold", labelKey: "composer.placeholder_chat", category: "formatting", macosChord: "Cmd+B", desktopChord: "Ctrl+B")
    public static let formatItalic = ClarityCommand(id: "format_italic", labelKey: "composer.placeholder_chat", category: "formatting", macosChord: "Cmd+I", desktopChord: "Ctrl+I")
    public static let formatUnderline = ClarityCommand(id: "format_underline", labelKey: "composer.placeholder_chat", category: "formatting", macosChord: "Cmd+U", desktopChord: "Ctrl+U")
    public static let formatLink = ClarityCommand(id: "format_link", labelKey: "composer.placeholder_chat", category: "formatting", macosChord: "Cmd+Shift+K", desktopChord: "Ctrl+Shift+K")
    public static let editLastMessage = ClarityCommand(id: "edit_last_message", labelKey: "timeline.edit_message", category: "composer", macosChord: "Up", desktopChord: "Up")
    public static let cancelAction = ClarityCommand(id: "cancel_action", labelKey: "signin.cancel", category: "general", macosChord: "Escape", desktopChord: "Escape")
    public static let toggleMuteMic = ClarityCommand(id: "toggle_mute_mic", labelKey: "header.voice_call", category: "calls", macosChord: "Cmd+D", desktopChord: "Ctrl+D")
    public static let toggleCamera = ClarityCommand(id: "toggle_camera", labelKey: "header.video_call", category: "calls", macosChord: "Cmd+E", desktopChord: "Ctrl+E")
    public static let lightboxZoomIn = ClarityCommand(id: "lightbox_zoom_in", labelKey: "inspector.shared_media", category: "lightbox", macosChord: "Cmd++", desktopChord: "Ctrl++")
    public static let lightboxZoomOut = ClarityCommand(id: "lightbox_zoom_out", labelKey: "inspector.shared_media", category: "lightbox", macosChord: "Cmd+-", desktopChord: "Ctrl+-")
    public static let lightboxZoomFit = ClarityCommand(id: "lightbox_zoom_fit", labelKey: "inspector.shared_media", category: "lightbox", macosChord: "Cmd+0", desktopChord: "Ctrl+0")
    public static let lightboxZoom100 = ClarityCommand(id: "lightbox_zoom_100", labelKey: "inspector.shared_media", category: "lightbox", macosChord: "Cmd+1", desktopChord: "Ctrl+1")
    public static let closeWindow = ClarityCommand(id: "close_window", labelKey: "inspector.close", category: "app", macosChord: "Cmd+W", desktopChord: "Ctrl+W")
    public static let quitApp = ClarityCommand(id: "quit_app", labelKey: "app.name", category: "app", macosChord: "Cmd+Q", desktopChord: "Ctrl+Q")
    public static let selectRailSection1To4 = ClarityCommand(id: "select_rail_section_1_to_4", labelKey: "nav.chats", category: "navigation", macosChord: "Option+Cmd+1..4", desktopChord: "Alt+1..4")

    public static let all: [ClarityCommand] = [
        quickSwitcher,
        newChat,
        openSettings,
        searchInChat,
        searchEverywhere,
        selectFolder1To9,
        nextFolder,
        previousFolder,
        nextChat,
        previousChat,
        nextUnreadChat,
        previousUnreadChat,
        toggleChatInfo,
        sendMessage,
        insertNewline,
        formatBold,
        formatItalic,
        formatUnderline,
        formatLink,
        editLastMessage,
        cancelAction,
        toggleMuteMic,
        toggleCamera,
        lightboxZoomIn,
        lightboxZoomOut,
        lightboxZoomFit,
        lightboxZoom100,
        closeWindow,
        quitApp,
        selectRailSection1To4,
    ]
}
