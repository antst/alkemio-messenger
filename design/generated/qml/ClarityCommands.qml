// GENERATED FILE — DO NOT EDIT BY HAND.
// Source: design/tokens.json, design/strings.json, design/commands.json, design/icons.json
// Regenerate with: python3 scripts/gen-design-assets.py --write

pragma Singleton
import QtQuick 6.8

QtObject {
    readonly property string chord_quickSwitcher: "Ctrl+K"
    readonly property string chord_newChat: "Ctrl+N"
    readonly property string chord_openSettings: "Ctrl+,"
    readonly property string chord_searchInChat: "Ctrl+F"
    readonly property string chord_searchEverywhere: "Ctrl+Shift+F"
    readonly property string chord_selectFolder1To9: "Ctrl+1..9"
    readonly property string chord_nextFolder: "Ctrl+Tab"
    readonly property string chord_previousFolder: "Ctrl+Shift+Tab"
    readonly property string chord_nextChat: "Alt+Down"
    readonly property string chord_previousChat: "Alt+Up"
    readonly property string chord_nextUnreadChat: "Alt+Shift+Down"
    readonly property string chord_previousUnreadChat: "Alt+Shift+Up"
    readonly property string chord_toggleChatInfo: "Ctrl+Shift+I"
    readonly property string chord_sendMessage: "Enter|Ctrl+Enter"
    readonly property string chord_insertNewline: "Shift+Enter"
    readonly property string chord_formatBold: "Ctrl+B"
    readonly property string chord_formatItalic: "Ctrl+I"
    readonly property string chord_formatUnderline: "Ctrl+U"
    readonly property string chord_formatLink: "Ctrl+Shift+K"
    readonly property string chord_editLastMessage: "Up"
    readonly property string chord_cancelAction: "Escape"
    readonly property string chord_toggleMuteMic: "Ctrl+D"
    readonly property string chord_toggleCamera: "Ctrl+E"
    readonly property string chord_lightboxZoomIn: "Ctrl++"
    readonly property string chord_lightboxZoomOut: "Ctrl+-"
    readonly property string chord_lightboxZoomFit: "Ctrl+0"
    readonly property string chord_lightboxZoom100: "Ctrl+1"
    readonly property string chord_closeWindow: "Ctrl+W"
    readonly property string chord_quitApp: "Ctrl+Q"
    readonly property string chord_selectRailSection1To4: "Alt+1..4"

    readonly property var all: [
        { id: "quick_switcher", labelKey: "quick_switcher.placeholder", category: "navigation", desktop: "Ctrl+K", macos: "Cmd+K" },
        { id: "new_chat", labelKey: "chatlist.new_chat", category: "navigation", desktop: "Ctrl+N", macos: "Cmd+N" },
        { id: "open_settings", labelKey: "settings.title", category: "app", desktop: "Ctrl+,", macos: "Cmd+," },
        { id: "search_in_chat", labelKey: "header.search_in_chat", category: "navigation", desktop: "Ctrl+F", macos: "Cmd+F" },
        { id: "search_everywhere", labelKey: "chatlist.search_placeholder", category: "navigation", desktop: "Ctrl+Shift+F", macos: "Cmd+Shift+F" },
        { id: "select_folder_1_to_9", labelKey: "settings.tab_folders", category: "folders", desktop: "Ctrl+1..9", macos: "Cmd+1..9" },
        { id: "next_folder", labelKey: "settings.tab_folders", category: "folders", desktop: "Ctrl+Tab", macos: "Ctrl+Tab" },
        { id: "previous_folder", labelKey: "settings.tab_folders", category: "folders", desktop: "Ctrl+Shift+Tab", macos: "Ctrl+Shift+Tab" },
        { id: "next_chat", labelKey: "nav.chats", category: "navigation", desktop: "Alt+Down", macos: "Option+Down" },
        { id: "previous_chat", labelKey: "nav.chats", category: "navigation", desktop: "Alt+Up", macos: "Option+Up" },
        { id: "next_unread_chat", labelKey: "filter.unread", category: "navigation", desktop: "Alt+Shift+Down", macos: "Option+Shift+Down" },
        { id: "previous_unread_chat", labelKey: "filter.unread", category: "navigation", desktop: "Alt+Shift+Up", macos: "Option+Shift+Up" },
        { id: "toggle_chat_info", labelKey: "header.chat_info", category: "navigation", desktop: "Ctrl+Shift+I", macos: "Cmd+Shift+I" },
        { id: "send_message", labelKey: "composer.placeholder_chat", category: "composer", desktop: "Enter|Ctrl+Enter", macos: "Return|Cmd+Return" },
        { id: "insert_newline", labelKey: "composer.placeholder_chat", category: "composer", desktop: "Shift+Enter", macos: "Shift+Return" },
        { id: "format_bold", labelKey: "composer.placeholder_chat", category: "formatting", desktop: "Ctrl+B", macos: "Cmd+B" },
        { id: "format_italic", labelKey: "composer.placeholder_chat", category: "formatting", desktop: "Ctrl+I", macos: "Cmd+I" },
        { id: "format_underline", labelKey: "composer.placeholder_chat", category: "formatting", desktop: "Ctrl+U", macos: "Cmd+U" },
        { id: "format_link", labelKey: "composer.placeholder_chat", category: "formatting", desktop: "Ctrl+Shift+K", macos: "Cmd+Shift+K" },
        { id: "edit_last_message", labelKey: "timeline.edit_message", category: "composer", desktop: "Up", macos: "Up" },
        { id: "cancel_action", labelKey: "signin.cancel", category: "general", desktop: "Escape", macos: "Escape" },
        { id: "toggle_mute_mic", labelKey: "header.voice_call", category: "calls", desktop: "Ctrl+D", macos: "Cmd+D" },
        { id: "toggle_camera", labelKey: "header.video_call", category: "calls", desktop: "Ctrl+E", macos: "Cmd+E" },
        { id: "lightbox_zoom_in", labelKey: "inspector.shared_media", category: "lightbox", desktop: "Ctrl++", macos: "Cmd++" },
        { id: "lightbox_zoom_out", labelKey: "inspector.shared_media", category: "lightbox", desktop: "Ctrl+-", macos: "Cmd+-" },
        { id: "lightbox_zoom_fit", labelKey: "inspector.shared_media", category: "lightbox", desktop: "Ctrl+0", macos: "Cmd+0" },
        { id: "lightbox_zoom_100", labelKey: "inspector.shared_media", category: "lightbox", desktop: "Ctrl+1", macos: "Cmd+1" },
        { id: "close_window", labelKey: "inspector.close", category: "app", desktop: "Ctrl+W", macos: "Cmd+W" },
        { id: "quit_app", labelKey: "app.name", category: "app", desktop: "Ctrl+Q", macos: "Cmd+Q" },
        { id: "select_rail_section_1_to_4", labelKey: "nav.chats", category: "navigation", desktop: "Alt+1..4", macos: "Option+Cmd+1..4" },
    ]
}
