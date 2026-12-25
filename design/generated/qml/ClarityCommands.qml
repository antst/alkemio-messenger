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
    readonly property string chord_memoStrikethrough: "Ctrl+Shift+S"
    readonly property string chord_memoInlineCode: "Ctrl+E"
    readonly property string chord_memoHighlight: "Ctrl+Shift+H"
    readonly property string chord_memoLink: "Ctrl+K"
    readonly property string chord_memoParagraph: "Ctrl+Shift+0"
    readonly property string chord_memoHeading: "Ctrl+Shift+1..6"
    readonly property string chord_memoNumberedList: "Ctrl+Shift+7"
    readonly property string chord_memoBulletList: "Ctrl+Shift+8"
    readonly property string chord_memoQuote: "Ctrl+Shift+B"
    readonly property string chord_memoCodeBlock: "Ctrl+Shift+C"
    readonly property string chord_memoIndent: "Tab"
    readonly property string chord_memoOutdent: "Shift+Tab"
    readonly property string chord_memoFind: "Ctrl+F"
    readonly property string chord_docUndo: "Ctrl+Z"
    readonly property string chord_docRedo: "Ctrl+Shift+Z|Ctrl+Y"
    readonly property string chord_docExportPdf: "Ctrl+Shift+E"
    readonly property string chord_activityNext: "Down|J"
    readonly property string chord_activityPrevious: "Up|K"
    readonly property string chord_activityOpen: "Enter"
    readonly property string chord_activityOpenBrowser: "Ctrl+Enter"
    readonly property string chord_activityToggleRead: "M"
    readonly property string chord_activityMarkAllRead: "Shift+M"
    readonly property string chord_activityClearSelection: "Escape"
    readonly property string chord_boardToolSelect: "V|1"
    readonly property string chord_boardToolHand: "H"
    readonly property string chord_boardToolRectangle: "R|2"
    readonly property string chord_boardToolDiamond: "D|3"
    readonly property string chord_boardToolEllipse: "O|4"
    readonly property string chord_boardToolArrow: "A|5"
    readonly property string chord_boardToolLine: "L|6"
    readonly property string chord_boardToolDraw: "P|7"
    readonly property string chord_boardToolText: "T|8"
    readonly property string chord_boardToolImage: "9"
    readonly property string chord_boardToolFrame: "F"
    readonly property string chord_boardToolEraser: "E|0"
    readonly property string chord_boardToolLaser: "K"
    readonly property string chord_boardToolLock: "Q"
    readonly property string chord_boardZoomIn: "Ctrl++"
    readonly property string chord_boardZoomOut: "Ctrl+-"
    readonly property string chord_boardZoomReset: "Ctrl+0"
    readonly property string chord_boardZoomFit: "Shift+1"
    readonly property string chord_boardZoomSelection: "Shift+2"
    readonly property string chord_boardGroup: "Ctrl+G"
    readonly property string chord_boardUngroup: "Ctrl+Shift+G"
    readonly property string chord_boardForward: "Ctrl+]"
    readonly property string chord_boardBackward: "Ctrl+["
    readonly property string chord_boardToFront: "Ctrl+Shift+]"
    readonly property string chord_boardToBack: "Ctrl+Shift+["
    readonly property string chord_boardDuplicate: "Ctrl+D"
    readonly property string chord_boardSelectAll: "Ctrl+A"
    readonly property string chord_boardDelete: "Delete|Backspace"
    readonly property string chord_boardToggleGrid: "Ctrl+'"
    readonly property string chord_boardToggleSnap: "Alt+S"
    readonly property string chord_boardNextFrame: "PageDown"
    readonly property string chord_boardPrevFrame: "PageUp"
    readonly property string chord_boardFind: "Ctrl+F"
    readonly property string chord_boardUndo: "Ctrl+Z"
    readonly property string chord_boardRedo: "Ctrl+Shift+Z|Ctrl+Y"
    readonly property string chord_boardExportPdf: "Ctrl+Shift+E"
    readonly property string chord_spacesOpenOutline: "Ctrl+Shift+I"
    readonly property string chord_spacesToggleDiscussion: "Ctrl+Shift+D"
    readonly property string chord_spacesToggleReview: "Ctrl+Shift+R"
    readonly property string chord_spacesExitReview: "Escape"
    readonly property string chord_spacesJourneyBack: "Ctrl+["
    readonly property string chord_spacesReturnStrip: "Ctrl+Tab"
    readonly property string chord_spacesToggleDockedMemo: "Ctrl+\\"
    readonly property string chord_spacesNextStage: "Alt+Right"
    readonly property string chord_spacesPrevStage: "Alt+Left"

    readonly property var all: [
        { id: "quick_switcher", labelKey: "quick_switcher.placeholder", category: "navigation", desktop: "Ctrl+K", macos: "Cmd+K", scope: "app" },
        { id: "new_chat", labelKey: "chatlist.new_chat", category: "navigation", desktop: "Ctrl+N", macos: "Cmd+N", scope: "app" },
        { id: "open_settings", labelKey: "settings.title", category: "app", desktop: "Ctrl+,", macos: "Cmd+,", scope: "app" },
        { id: "search_in_chat", labelKey: "header.search_in_chat", category: "navigation", desktop: "Ctrl+F", macos: "Cmd+F", scope: "app" },
        { id: "search_everywhere", labelKey: "chatlist.search_placeholder", category: "navigation", desktop: "Ctrl+Shift+F", macos: "Cmd+Shift+F", scope: "app" },
        { id: "select_folder_1_to_9", labelKey: "settings.tab_folders", category: "folders", desktop: "Ctrl+1..9", macos: "Cmd+1..9", scope: "app" },
        { id: "next_folder", labelKey: "settings.tab_folders", category: "folders", desktop: "Ctrl+Tab", macos: "Ctrl+Tab", scope: "app" },
        { id: "previous_folder", labelKey: "settings.tab_folders", category: "folders", desktop: "Ctrl+Shift+Tab", macos: "Ctrl+Shift+Tab", scope: "app" },
        { id: "next_chat", labelKey: "nav.chats", category: "navigation", desktop: "Alt+Down", macos: "Option+Down", scope: "app" },
        { id: "previous_chat", labelKey: "nav.chats", category: "navigation", desktop: "Alt+Up", macos: "Option+Up", scope: "app" },
        { id: "next_unread_chat", labelKey: "filter.unread", category: "navigation", desktop: "Alt+Shift+Down", macos: "Option+Shift+Down", scope: "app" },
        { id: "previous_unread_chat", labelKey: "filter.unread", category: "navigation", desktop: "Alt+Shift+Up", macos: "Option+Shift+Up", scope: "app" },
        { id: "toggle_chat_info", labelKey: "header.chat_info", category: "navigation", desktop: "Ctrl+Shift+I", macos: "Cmd+Shift+I", scope: "app" },
        { id: "send_message", labelKey: "composer.placeholder_chat", category: "composer", desktop: "Enter|Ctrl+Enter", macos: "Return|Cmd+Return", scope: "app" },
        { id: "insert_newline", labelKey: "composer.placeholder_chat", category: "composer", desktop: "Shift+Enter", macos: "Shift+Return", scope: "app" },
        { id: "format_bold", labelKey: "composer.placeholder_chat", category: "formatting", desktop: "Ctrl+B", macos: "Cmd+B", scope: "app" },
        { id: "format_italic", labelKey: "composer.placeholder_chat", category: "formatting", desktop: "Ctrl+I", macos: "Cmd+I", scope: "app" },
        { id: "format_underline", labelKey: "composer.placeholder_chat", category: "formatting", desktop: "Ctrl+U", macos: "Cmd+U", scope: "app" },
        { id: "format_link", labelKey: "composer.placeholder_chat", category: "formatting", desktop: "Ctrl+Shift+K", macos: "Cmd+Shift+K", scope: "app" },
        { id: "edit_last_message", labelKey: "timeline.edit_message", category: "composer", desktop: "Up", macos: "Up", scope: "app" },
        { id: "cancel_action", labelKey: "signin.cancel", category: "general", desktop: "Escape", macos: "Escape", scope: "app" },
        { id: "toggle_mute_mic", labelKey: "header.voice_call", category: "calls", desktop: "Ctrl+D", macos: "Cmd+D", scope: "app" },
        { id: "toggle_camera", labelKey: "header.video_call", category: "calls", desktop: "Ctrl+E", macos: "Cmd+E", scope: "app" },
        { id: "lightbox_zoom_in", labelKey: "inspector.shared_media", category: "lightbox", desktop: "Ctrl++", macos: "Cmd++", scope: "app" },
        { id: "lightbox_zoom_out", labelKey: "inspector.shared_media", category: "lightbox", desktop: "Ctrl+-", macos: "Cmd+-", scope: "app" },
        { id: "lightbox_zoom_fit", labelKey: "inspector.shared_media", category: "lightbox", desktop: "Ctrl+0", macos: "Cmd+0", scope: "app" },
        { id: "lightbox_zoom_100", labelKey: "inspector.shared_media", category: "lightbox", desktop: "Ctrl+1", macos: "Cmd+1", scope: "app" },
        { id: "close_window", labelKey: "inspector.close", category: "app", desktop: "Ctrl+W", macos: "Cmd+W", scope: "app" },
        { id: "quit_app", labelKey: "app.name", category: "app", desktop: "Ctrl+Q", macos: "Cmd+Q", scope: "app" },
        { id: "select_rail_section_1_to_4", labelKey: "nav.chats", category: "navigation", desktop: "Alt+1..4", macos: "Option+Cmd+1..4", scope: "app" },
        { id: "memo_strikethrough", labelKey: "memo.strikethrough", category: "memo", desktop: "Ctrl+Shift+S", macos: "Cmd+Shift+S", scope: "memo" },
        { id: "memo_inline_code", labelKey: "memo.inline_code", category: "memo", desktop: "Ctrl+E", macos: "Cmd+E", scope: "memo" },
        { id: "memo_highlight", labelKey: "memo.highlight", category: "memo", desktop: "Ctrl+Shift+H", macos: "Cmd+Shift+H", scope: "memo" },
        { id: "memo_link", labelKey: "memo.link", category: "memo", desktop: "Ctrl+K", macos: "Cmd+K", scope: "memo" },
        { id: "memo_paragraph", labelKey: "memo.style_text", category: "memo", desktop: "Ctrl+Shift+0", macos: "Cmd+Option+0", scope: "memo" },
        { id: "memo_heading", labelKey: "memo.heading", category: "memo", desktop: "Ctrl+Shift+1..6", macos: "Cmd+Option+1..6", scope: "memo" },
        { id: "memo_numbered_list", labelKey: "memo.numbered_list", category: "memo", desktop: "Ctrl+Shift+7", macos: "Cmd+Shift+7", scope: "memo" },
        { id: "memo_bullet_list", labelKey: "memo.bullet_list", category: "memo", desktop: "Ctrl+Shift+8", macos: "Cmd+Shift+8", scope: "memo" },
        { id: "memo_quote", labelKey: "memo.quote", category: "memo", desktop: "Ctrl+Shift+B", macos: "Cmd+Shift+B", scope: "memo" },
        { id: "memo_code_block", labelKey: "memo.code_block", category: "memo", desktop: "Ctrl+Shift+C", macos: "Cmd+Option+C", scope: "memo" },
        { id: "memo_indent", labelKey: "memo.indent", category: "memo", desktop: "Tab", macos: "Tab", scope: "memo" },
        { id: "memo_outdent", labelKey: "memo.outdent", category: "memo", desktop: "Shift+Tab", macos: "Shift+Tab", scope: "memo" },
        { id: "memo_find", labelKey: "memo.find", category: "memo", desktop: "Ctrl+F", macos: "Cmd+F", scope: "memo" },
        { id: "doc_undo", labelKey: "doc.undo", category: "document", desktop: "Ctrl+Z", macos: "Cmd+Z", scope: "memo" },
        { id: "doc_redo", labelKey: "doc.redo", category: "document", desktop: "Ctrl+Shift+Z|Ctrl+Y", macos: "Cmd+Shift+Z", scope: "memo" },
        { id: "doc_export_pdf", labelKey: "doc.export_pdf", category: "document", desktop: "Ctrl+Shift+E", macos: "Cmd+Shift+E", scope: "memo" },
        { id: "activity_next", labelKey: "feed.activity_next", category: "activity", desktop: "Down|J", macos: "Down|J", scope: "activity" },
        { id: "activity_previous", labelKey: "feed.activity_prev", category: "activity", desktop: "Up|K", macos: "Up|K", scope: "activity" },
        { id: "activity_open", labelKey: "feed.activity_open", category: "activity", desktop: "Enter", macos: "Return", scope: "activity" },
        { id: "activity_open_browser", labelKey: "feed.open_in_browser_action", category: "activity", desktop: "Ctrl+Enter", macos: "Cmd+Return", scope: "activity" },
        { id: "activity_toggle_read", labelKey: "feed.toggle_read", category: "activity", desktop: "M", macos: "M", scope: "activity" },
        { id: "activity_mark_all_read", labelKey: "feed.mark_all_read", category: "activity", desktop: "Shift+M", macos: "Shift+M", scope: "activity" },
        { id: "activity_clear_selection", labelKey: "feed.activity_clear", category: "activity", desktop: "Escape", macos: "Escape", scope: "activity" },
        { id: "board_tool_select", labelKey: "board.tool_select", category: "board", desktop: "V|1", macos: "V|1", scope: "board" },
        { id: "board_tool_hand", labelKey: "board.tool_hand", category: "board", desktop: "H", macos: "H", scope: "board" },
        { id: "board_tool_rectangle", labelKey: "board.tool_rectangle", category: "board", desktop: "R|2", macos: "R|2", scope: "board" },
        { id: "board_tool_diamond", labelKey: "board.tool_diamond", category: "board", desktop: "D|3", macos: "D|3", scope: "board" },
        { id: "board_tool_ellipse", labelKey: "board.tool_ellipse", category: "board", desktop: "O|4", macos: "O|4", scope: "board" },
        { id: "board_tool_arrow", labelKey: "board.tool_arrow", category: "board", desktop: "A|5", macos: "A|5", scope: "board" },
        { id: "board_tool_line", labelKey: "board.tool_line", category: "board", desktop: "L|6", macos: "L|6", scope: "board" },
        { id: "board_tool_draw", labelKey: "board.tool_draw", category: "board", desktop: "P|7", macos: "P|7", scope: "board" },
        { id: "board_tool_text", labelKey: "board.tool_text", category: "board", desktop: "T|8", macos: "T|8", scope: "board" },
        { id: "board_tool_image", labelKey: "board.tool_image", category: "board", desktop: "9", macos: "9", scope: "board" },
        { id: "board_tool_frame", labelKey: "board.tool_frame", category: "board", desktop: "F", macos: "F", scope: "board" },
        { id: "board_tool_eraser", labelKey: "board.tool_eraser", category: "board", desktop: "E|0", macos: "E|0", scope: "board" },
        { id: "board_tool_laser", labelKey: "board.tool_laser", category: "board", desktop: "K", macos: "K", scope: "board" },
        { id: "board_tool_lock", labelKey: "board.tool_lock", category: "board", desktop: "Q", macos: "Q", scope: "board" },
        { id: "board_zoom_in", labelKey: "board.zoom_in", category: "board", desktop: "Ctrl++", macos: "Cmd++", scope: "board" },
        { id: "board_zoom_out", labelKey: "board.zoom_out", category: "board", desktop: "Ctrl+-", macos: "Cmd+-", scope: "board" },
        { id: "board_zoom_reset", labelKey: "board.zoom_reset", category: "board", desktop: "Ctrl+0", macos: "Cmd+0", scope: "board" },
        { id: "board_zoom_fit", labelKey: "board.zoom_fit", category: "board", desktop: "Shift+1", macos: "Shift+1", scope: "board" },
        { id: "board_zoom_selection", labelKey: "board.zoom_selection", category: "board", desktop: "Shift+2", macos: "Shift+2", scope: "board" },
        { id: "board_group", labelKey: "board.group", category: "board", desktop: "Ctrl+G", macos: "Cmd+G", scope: "board" },
        { id: "board_ungroup", labelKey: "board.ungroup", category: "board", desktop: "Ctrl+Shift+G", macos: "Cmd+Shift+G", scope: "board" },
        { id: "board_forward", labelKey: "board.arrange_forward", category: "board", desktop: "Ctrl+]", macos: "Cmd+]", scope: "board" },
        { id: "board_backward", labelKey: "board.arrange_backward", category: "board", desktop: "Ctrl+[", macos: "Cmd+[", scope: "board" },
        { id: "board_to_front", labelKey: "board.arrange_front", category: "board", desktop: "Ctrl+Shift+]", macos: "Cmd+Shift+]", scope: "board" },
        { id: "board_to_back", labelKey: "board.arrange_back", category: "board", desktop: "Ctrl+Shift+[", macos: "Cmd+Shift+[", scope: "board" },
        { id: "board_duplicate", labelKey: "board.duplicate", category: "board", desktop: "Ctrl+D", macos: "Cmd+D", scope: "board" },
        { id: "board_select_all", labelKey: "board.select_all", category: "board", desktop: "Ctrl+A", macos: "Cmd+A", scope: "board" },
        { id: "board_delete", labelKey: "board.delete", category: "board", desktop: "Delete|Backspace", macos: "Delete|Backspace", scope: "board" },
        { id: "board_toggle_grid", labelKey: "board.view_grid", category: "board", desktop: "Ctrl+'", macos: "Cmd+'", scope: "board" },
        { id: "board_toggle_snap", labelKey: "board.view_snap", category: "board", desktop: "Alt+S", macos: "Option+S", scope: "board" },
        { id: "board_next_frame", labelKey: "board.next_frame", category: "board", desktop: "PageDown", macos: "PageDown", scope: "board" },
        { id: "board_prev_frame", labelKey: "board.prev_frame", category: "board", desktop: "PageUp", macos: "PageUp", scope: "board" },
        { id: "board_find", labelKey: "board.find", category: "board", desktop: "Ctrl+F", macos: "Cmd+F", scope: "board" },
        { id: "board_undo", labelKey: "doc.undo", category: "board", desktop: "Ctrl+Z", macos: "Cmd+Z", scope: "board" },
        { id: "board_redo", labelKey: "doc.redo", category: "board", desktop: "Ctrl+Shift+Z|Ctrl+Y", macos: "Cmd+Shift+Z", scope: "board" },
        { id: "board_export_pdf", labelKey: "doc.export_pdf", category: "board", desktop: "Ctrl+Shift+E", macos: "Cmd+Shift+E", scope: "board" },
        { id: "spaces_open_outline", labelKey: "spaces.cmd_outline", category: "spaces", desktop: "Ctrl+Shift+I", macos: "Cmd+Shift+I", scope: "spaces" },
        { id: "spaces_toggle_discussion", labelKey: "spaces.cmd_discussion", category: "spaces", desktop: "Ctrl+Shift+D", macos: "Cmd+Shift+D", scope: "spaces" },
        { id: "spaces_toggle_review", labelKey: "spaces.cmd_review_mode", category: "spaces", desktop: "Ctrl+Shift+R", macos: "Cmd+Shift+R", scope: "spaces" },
        { id: "spaces_exit_review", labelKey: "spaces.cmd_exit_review", category: "spaces", desktop: "Escape", macos: "Escape", scope: "spaces" },
        { id: "spaces_journey_back", labelKey: "spaces.cmd_journey_back", category: "spaces", desktop: "Ctrl+[", macos: "Cmd+[", scope: "spaces" },
        { id: "spaces_return_strip", labelKey: "spaces.cmd_return_strip", category: "spaces", desktop: "Ctrl+Tab", macos: "Ctrl+Tab", scope: "spaces" },
        { id: "spaces_toggle_docked_memo", labelKey: "spaces.cmd_docked_memo", category: "spaces", desktop: "Ctrl+\\", macos: "Cmd+\\", scope: "spaces" },
        { id: "spaces_next_stage", labelKey: "spaces.cmd_next_stage", category: "spaces", desktop: "Alt+Right", macos: "Option+Cmd+Right", scope: "spaces" },
        { id: "spaces_prev_stage", labelKey: "spaces.cmd_prev_stage", category: "spaces", desktop: "Alt+Left", macos: "Option+Cmd+Left", scope: "spaces" },
    ]
}
