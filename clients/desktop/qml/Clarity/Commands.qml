pragma Singleton
import QtQuick

// Temporary cross-platform command shortcuts singleton aligned with `design/commands.json`
// (`scripts/gen-design-assets.py` replaces this 1:1 in Slice 2).
QtObject {
    readonly property string quickSwitcher: "Ctrl+K"
    readonly property string newChat: "Ctrl+N"
    readonly property string openSettings: "Ctrl+,"
    readonly property string searchInChat: "Ctrl+F"
    readonly property string searchEverywhere: "Ctrl+Shift+F"
    readonly property string nextFolder: "Ctrl+Tab"
    readonly property string previousFolder: "Ctrl+Shift+Tab"
    readonly property string nextChat: "Alt+Down"
    readonly property string previousChat: "Alt+Up"
    readonly property string nextUnreadChat: "Alt+Shift+Down"
    readonly property string previousUnreadChat: "Alt+Shift+Up"
    readonly property string toggleChatInfo: "Ctrl+Shift+I"
    readonly property string cancelAction: "Escape"
    readonly property string toggleMuteMic: "Ctrl+D"
    readonly property string toggleCamera: "Ctrl+E"
    readonly property string closeWindow: "Ctrl+W"
    readonly property string quitApp: "Ctrl+Q"
}
