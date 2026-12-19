pragma Singleton
import QtQuick

// Temporary strings singleton aligned with `design/strings.json`
// (`scripts/gen-design-assets.py` replaces this 1:1 in Slice 2).
QtObject {
    readonly property string appName: "Alkemio"
    readonly property string navChats: "Chats"
    readonly property string navSpaces: "Spaces"
    readonly property string navActivity: "Activity"
    readonly property string navCalendar: "Calendar"
    readonly property string navSettings: "Settings"

    readonly property string filterAll: "All"
    readonly property string filterUnread: "Unread"
    readonly property string filterPeople: "People"
    readonly property string filterGroups: "Groups"
    readonly property string filterArchived: "Archived"

    readonly property string signInTitle: "Welcome to Alkemio"
    readonly property string signInSubtitle: "Sign in to chat with the people and communities you work with."
    readonly property string signInPrimaryButton: "Sign in to Alkemio"
    readonly property string signInBrowserHint: "We'll open your browser to sign in securely."
    readonly property string signInWaiting: "Finish signing in in your browser…"
    readonly property string signInReopenBrowser: "Reopen browser"
    readonly property string signInCancel: "Cancel"
    readonly property string signInChangeServer: "Change server…"
    readonly property string signInServerChip: "Server: {host}"
    readonly property string signInServerDefaultLabel: "Alkemio (default)"
    readonly property string signInServerCustomLabel: "Custom…"
    readonly property string signInServerPlaceholder: "https://alkem.io"
    readonly property string signInRestoring: "Opening your chats…"
    readonly property string signInRestoringSlow: "Taking longer than usual"
    readonly property string signInSignOut: "Sign out"

    readonly property string chatListSearchPlaceholder: "Search"
    readonly property string chatListNewChat: "New Chat"
    readonly property string chatListEmptyAll: "No chats yet"
    readonly property string chatListEmptyAllCta: "Start a Chat"
    readonly property string chatListEmptyUnread: "No unread chats"
    readonly property string chatListEmptyPeople: "No people chats yet"
    readonly property string chatListEmptyGroups: "No groups yet"
    readonly property string chatListDraftPrefix: "Draft:"
    readonly property string chatListInCall: "Call in progress"
    readonly property string chatListTyping: "typing…"

    readonly property string headerChatInfo: "Chat Info"
    readonly property string headerSearchInChat: "Search in Chat"
    readonly property string headerVoiceCall: "Voice Call"
    readonly property string headerVideoCall: "Video Call"
    readonly property string headerOnline: "Online"
    readonly property string headerUnknownPerson: "Unknown person"

    readonly property string timelineNewMessages: "New messages"
    readonly property string timelineSayHello: "Say hello to start the conversation."
    readonly property string timelineEdited: "(edited)"

    readonly property string composerPlaceholderChat: "Message {name}"
    readonly property string composerPlaceholderThread: "Reply in thread"

    readonly property string inspectorThread: "Thread"
    readonly property string inspectorChatInfo: "Chat Info"
    readonly property string inspectorSearch: "Search"
    readonly property string inspectorClose: "Close"
    readonly property string inspectorPeople: "People"

    readonly property string quickSwitcherPlaceholder: "Jump to a chat or search"
    readonly property string quickSwitcherFooterHint: "↵ Open · ↑↓ Navigate · esc Close"

    readonly property string settingsTitle: "Settings"
    readonly property string errorCopyDetails: "Copy details"

    function format(templateStr, vars) {
        let out = templateStr
        if (!vars) return out
        for (const k in vars) {
            out = out.split("{" + k + "}").join(String(vars[k]))
        }
        return out
    }
}
