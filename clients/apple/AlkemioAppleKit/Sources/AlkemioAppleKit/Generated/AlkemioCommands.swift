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
    public let scope: String
}

public enum ClarityCommands {
    public static let quickSwitcher = ClarityCommand(id: "quick_switcher", labelKey: "quick_switcher.placeholder", category: "navigation", macosChord: "Cmd+K", desktopChord: "Ctrl+K", scope: "app")
    public static let newChat = ClarityCommand(id: "new_chat", labelKey: "chatlist.new_chat", category: "navigation", macosChord: "Cmd+N", desktopChord: "Ctrl+N", scope: "app")
    public static let openSettings = ClarityCommand(id: "open_settings", labelKey: "settings.title", category: "app", macosChord: "Cmd+,", desktopChord: "Ctrl+,", scope: "app")
    public static let searchInChat = ClarityCommand(id: "search_in_chat", labelKey: "header.search_in_chat", category: "navigation", macosChord: "Cmd+F", desktopChord: "Ctrl+F", scope: "app")
    public static let searchEverywhere = ClarityCommand(id: "search_everywhere", labelKey: "chatlist.search_placeholder", category: "navigation", macosChord: "Cmd+Shift+F", desktopChord: "Ctrl+Shift+F", scope: "app")
    public static let selectFolder1To9 = ClarityCommand(id: "select_folder_1_to_9", labelKey: "settings.tab_folders", category: "folders", macosChord: "Cmd+1..9", desktopChord: "Ctrl+1..9", scope: "app")
    public static let nextFolder = ClarityCommand(id: "next_folder", labelKey: "settings.tab_folders", category: "folders", macosChord: "Ctrl+Tab", desktopChord: "Ctrl+Tab", scope: "app")
    public static let previousFolder = ClarityCommand(id: "previous_folder", labelKey: "settings.tab_folders", category: "folders", macosChord: "Ctrl+Shift+Tab", desktopChord: "Ctrl+Shift+Tab", scope: "app")
    public static let nextChat = ClarityCommand(id: "next_chat", labelKey: "nav.chats", category: "navigation", macosChord: "Option+Down", desktopChord: "Alt+Down", scope: "app")
    public static let previousChat = ClarityCommand(id: "previous_chat", labelKey: "nav.chats", category: "navigation", macosChord: "Option+Up", desktopChord: "Alt+Up", scope: "app")
    public static let nextUnreadChat = ClarityCommand(id: "next_unread_chat", labelKey: "filter.unread", category: "navigation", macosChord: "Option+Shift+Down", desktopChord: "Alt+Shift+Down", scope: "app")
    public static let previousUnreadChat = ClarityCommand(id: "previous_unread_chat", labelKey: "filter.unread", category: "navigation", macosChord: "Option+Shift+Up", desktopChord: "Alt+Shift+Up", scope: "app")
    public static let toggleChatInfo = ClarityCommand(id: "toggle_chat_info", labelKey: "header.chat_info", category: "navigation", macosChord: "Cmd+Shift+I", desktopChord: "Ctrl+Shift+I", scope: "app")
    public static let sendMessage = ClarityCommand(id: "send_message", labelKey: "composer.placeholder_chat", category: "composer", macosChord: "Return|Cmd+Return", desktopChord: "Enter|Ctrl+Enter", scope: "app")
    public static let insertNewline = ClarityCommand(id: "insert_newline", labelKey: "composer.placeholder_chat", category: "composer", macosChord: "Shift+Return", desktopChord: "Shift+Enter", scope: "app")
    public static let formatBold = ClarityCommand(id: "format_bold", labelKey: "composer.placeholder_chat", category: "formatting", macosChord: "Cmd+B", desktopChord: "Ctrl+B", scope: "app")
    public static let formatItalic = ClarityCommand(id: "format_italic", labelKey: "composer.placeholder_chat", category: "formatting", macosChord: "Cmd+I", desktopChord: "Ctrl+I", scope: "app")
    public static let formatUnderline = ClarityCommand(id: "format_underline", labelKey: "composer.placeholder_chat", category: "formatting", macosChord: "Cmd+U", desktopChord: "Ctrl+U", scope: "app")
    public static let formatLink = ClarityCommand(id: "format_link", labelKey: "composer.placeholder_chat", category: "formatting", macosChord: "Cmd+Shift+K", desktopChord: "Ctrl+Shift+K", scope: "app")
    public static let editLastMessage = ClarityCommand(id: "edit_last_message", labelKey: "timeline.edit_message", category: "composer", macosChord: "Up", desktopChord: "Up", scope: "app")
    public static let cancelAction = ClarityCommand(id: "cancel_action", labelKey: "signin.cancel", category: "general", macosChord: "Escape", desktopChord: "Escape", scope: "app")
    public static let toggleMuteMic = ClarityCommand(id: "toggle_mute_mic", labelKey: "header.voice_call", category: "calls", macosChord: "Cmd+D", desktopChord: "Ctrl+D", scope: "app")
    public static let toggleCamera = ClarityCommand(id: "toggle_camera", labelKey: "header.video_call", category: "calls", macosChord: "Cmd+E", desktopChord: "Ctrl+E", scope: "app")
    public static let lightboxZoomIn = ClarityCommand(id: "lightbox_zoom_in", labelKey: "inspector.shared_media", category: "lightbox", macosChord: "Cmd++", desktopChord: "Ctrl++", scope: "app")
    public static let lightboxZoomOut = ClarityCommand(id: "lightbox_zoom_out", labelKey: "inspector.shared_media", category: "lightbox", macosChord: "Cmd+-", desktopChord: "Ctrl+-", scope: "app")
    public static let lightboxZoomFit = ClarityCommand(id: "lightbox_zoom_fit", labelKey: "inspector.shared_media", category: "lightbox", macosChord: "Cmd+0", desktopChord: "Ctrl+0", scope: "app")
    public static let lightboxZoom100 = ClarityCommand(id: "lightbox_zoom_100", labelKey: "inspector.shared_media", category: "lightbox", macosChord: "Cmd+1", desktopChord: "Ctrl+1", scope: "app")
    public static let closeWindow = ClarityCommand(id: "close_window", labelKey: "inspector.close", category: "app", macosChord: "Cmd+W", desktopChord: "Ctrl+W", scope: "app")
    public static let quitApp = ClarityCommand(id: "quit_app", labelKey: "app.name", category: "app", macosChord: "Cmd+Q", desktopChord: "Ctrl+Q", scope: "app")
    public static let selectRailSection1To4 = ClarityCommand(id: "select_rail_section_1_to_4", labelKey: "nav.chats", category: "navigation", macosChord: "Option+Cmd+1..4", desktopChord: "Alt+1..4", scope: "app")
    public static let memoStrikethrough = ClarityCommand(id: "memo_strikethrough", labelKey: "memo.strikethrough", category: "memo", macosChord: "Cmd+Shift+S", desktopChord: "Ctrl+Shift+S", scope: "memo")
    public static let memoInlineCode = ClarityCommand(id: "memo_inline_code", labelKey: "memo.inline_code", category: "memo", macosChord: "Cmd+E", desktopChord: "Ctrl+E", scope: "memo")
    public static let memoHighlight = ClarityCommand(id: "memo_highlight", labelKey: "memo.highlight", category: "memo", macosChord: "Cmd+Shift+H", desktopChord: "Ctrl+Shift+H", scope: "memo")
    public static let memoLink = ClarityCommand(id: "memo_link", labelKey: "memo.link", category: "memo", macosChord: "Cmd+K", desktopChord: "Ctrl+K", scope: "memo")
    public static let memoParagraph = ClarityCommand(id: "memo_paragraph", labelKey: "memo.style_text", category: "memo", macosChord: "Cmd+Option+0", desktopChord: "Ctrl+Shift+0", scope: "memo")
    public static let memoHeading = ClarityCommand(id: "memo_heading", labelKey: "memo.heading", category: "memo", macosChord: "Cmd+Option+1..6", desktopChord: "Ctrl+Shift+1..6", scope: "memo")
    public static let memoNumberedList = ClarityCommand(id: "memo_numbered_list", labelKey: "memo.numbered_list", category: "memo", macosChord: "Cmd+Shift+7", desktopChord: "Ctrl+Shift+7", scope: "memo")
    public static let memoBulletList = ClarityCommand(id: "memo_bullet_list", labelKey: "memo.bullet_list", category: "memo", macosChord: "Cmd+Shift+8", desktopChord: "Ctrl+Shift+8", scope: "memo")
    public static let memoQuote = ClarityCommand(id: "memo_quote", labelKey: "memo.quote", category: "memo", macosChord: "Cmd+Shift+B", desktopChord: "Ctrl+Shift+B", scope: "memo")
    public static let memoCodeBlock = ClarityCommand(id: "memo_code_block", labelKey: "memo.code_block", category: "memo", macosChord: "Cmd+Option+C", desktopChord: "Ctrl+Shift+C", scope: "memo")
    public static let memoIndent = ClarityCommand(id: "memo_indent", labelKey: "memo.indent", category: "memo", macosChord: "Tab", desktopChord: "Tab", scope: "memo")
    public static let memoOutdent = ClarityCommand(id: "memo_outdent", labelKey: "memo.outdent", category: "memo", macosChord: "Shift+Tab", desktopChord: "Shift+Tab", scope: "memo")
    public static let memoFind = ClarityCommand(id: "memo_find", labelKey: "memo.find", category: "memo", macosChord: "Cmd+F", desktopChord: "Ctrl+F", scope: "memo")
    public static let docUndo = ClarityCommand(id: "doc_undo", labelKey: "doc.undo", category: "document", macosChord: "Cmd+Z", desktopChord: "Ctrl+Z", scope: "memo")
    public static let docRedo = ClarityCommand(id: "doc_redo", labelKey: "doc.redo", category: "document", macosChord: "Cmd+Shift+Z", desktopChord: "Ctrl+Shift+Z|Ctrl+Y", scope: "memo")
    public static let docExportPdf = ClarityCommand(id: "doc_export_pdf", labelKey: "doc.export_pdf", category: "document", macosChord: "Cmd+Shift+E", desktopChord: "Ctrl+Shift+E", scope: "memo")
    public static let activityNext = ClarityCommand(id: "activity_next", labelKey: "feed.activity_next", category: "activity", macosChord: "Down|J", desktopChord: "Down|J", scope: "activity")
    public static let activityPrevious = ClarityCommand(id: "activity_previous", labelKey: "feed.activity_prev", category: "activity", macosChord: "Up|K", desktopChord: "Up|K", scope: "activity")
    public static let activityOpen = ClarityCommand(id: "activity_open", labelKey: "feed.activity_open", category: "activity", macosChord: "Return", desktopChord: "Enter", scope: "activity")
    public static let activityOpenBrowser = ClarityCommand(id: "activity_open_browser", labelKey: "feed.open_in_browser_action", category: "activity", macosChord: "Cmd+Return", desktopChord: "Ctrl+Enter", scope: "activity")
    public static let activityToggleRead = ClarityCommand(id: "activity_toggle_read", labelKey: "feed.toggle_read", category: "activity", macosChord: "M", desktopChord: "M", scope: "activity")
    public static let activityMarkAllRead = ClarityCommand(id: "activity_mark_all_read", labelKey: "feed.mark_all_read", category: "activity", macosChord: "Shift+M", desktopChord: "Shift+M", scope: "activity")
    public static let activityClearSelection = ClarityCommand(id: "activity_clear_selection", labelKey: "feed.activity_clear", category: "activity", macosChord: "Escape", desktopChord: "Escape", scope: "activity")
    public static let boardToolSelect = ClarityCommand(id: "board_tool_select", labelKey: "board.tool_select", category: "board", macosChord: "V|1", desktopChord: "V|1", scope: "board")
    public static let boardToolHand = ClarityCommand(id: "board_tool_hand", labelKey: "board.tool_hand", category: "board", macosChord: "H", desktopChord: "H", scope: "board")
    public static let boardToolRectangle = ClarityCommand(id: "board_tool_rectangle", labelKey: "board.tool_rectangle", category: "board", macosChord: "R|2", desktopChord: "R|2", scope: "board")
    public static let boardToolDiamond = ClarityCommand(id: "board_tool_diamond", labelKey: "board.tool_diamond", category: "board", macosChord: "D|3", desktopChord: "D|3", scope: "board")
    public static let boardToolEllipse = ClarityCommand(id: "board_tool_ellipse", labelKey: "board.tool_ellipse", category: "board", macosChord: "O|4", desktopChord: "O|4", scope: "board")
    public static let boardToolArrow = ClarityCommand(id: "board_tool_arrow", labelKey: "board.tool_arrow", category: "board", macosChord: "A|5", desktopChord: "A|5", scope: "board")
    public static let boardToolLine = ClarityCommand(id: "board_tool_line", labelKey: "board.tool_line", category: "board", macosChord: "L|6", desktopChord: "L|6", scope: "board")
    public static let boardToolDraw = ClarityCommand(id: "board_tool_draw", labelKey: "board.tool_draw", category: "board", macosChord: "P|7", desktopChord: "P|7", scope: "board")
    public static let boardToolText = ClarityCommand(id: "board_tool_text", labelKey: "board.tool_text", category: "board", macosChord: "T|8", desktopChord: "T|8", scope: "board")
    public static let boardToolImage = ClarityCommand(id: "board_tool_image", labelKey: "board.tool_image", category: "board", macosChord: "9", desktopChord: "9", scope: "board")
    public static let boardToolFrame = ClarityCommand(id: "board_tool_frame", labelKey: "board.tool_frame", category: "board", macosChord: "F", desktopChord: "F", scope: "board")
    public static let boardToolEraser = ClarityCommand(id: "board_tool_eraser", labelKey: "board.tool_eraser", category: "board", macosChord: "E|0", desktopChord: "E|0", scope: "board")
    public static let boardToolLaser = ClarityCommand(id: "board_tool_laser", labelKey: "board.tool_laser", category: "board", macosChord: "K", desktopChord: "K", scope: "board")
    public static let boardToolLock = ClarityCommand(id: "board_tool_lock", labelKey: "board.tool_lock", category: "board", macosChord: "Q", desktopChord: "Q", scope: "board")
    public static let boardZoomIn = ClarityCommand(id: "board_zoom_in", labelKey: "board.zoom_in", category: "board", macosChord: "Cmd++", desktopChord: "Ctrl++", scope: "board")
    public static let boardZoomOut = ClarityCommand(id: "board_zoom_out", labelKey: "board.zoom_out", category: "board", macosChord: "Cmd+-", desktopChord: "Ctrl+-", scope: "board")
    public static let boardZoomReset = ClarityCommand(id: "board_zoom_reset", labelKey: "board.zoom_reset", category: "board", macosChord: "Cmd+0", desktopChord: "Ctrl+0", scope: "board")
    public static let boardZoomFit = ClarityCommand(id: "board_zoom_fit", labelKey: "board.zoom_fit", category: "board", macosChord: "Shift+1", desktopChord: "Shift+1", scope: "board")
    public static let boardZoomSelection = ClarityCommand(id: "board_zoom_selection", labelKey: "board.zoom_selection", category: "board", macosChord: "Shift+2", desktopChord: "Shift+2", scope: "board")
    public static let boardGroup = ClarityCommand(id: "board_group", labelKey: "board.group", category: "board", macosChord: "Cmd+G", desktopChord: "Ctrl+G", scope: "board")
    public static let boardUngroup = ClarityCommand(id: "board_ungroup", labelKey: "board.ungroup", category: "board", macosChord: "Cmd+Shift+G", desktopChord: "Ctrl+Shift+G", scope: "board")
    public static let boardForward = ClarityCommand(id: "board_forward", labelKey: "board.arrange_forward", category: "board", macosChord: "Cmd+]", desktopChord: "Ctrl+]", scope: "board")
    public static let boardBackward = ClarityCommand(id: "board_backward", labelKey: "board.arrange_backward", category: "board", macosChord: "Cmd+[", desktopChord: "Ctrl+[", scope: "board")
    public static let boardToFront = ClarityCommand(id: "board_to_front", labelKey: "board.arrange_front", category: "board", macosChord: "Cmd+Shift+]", desktopChord: "Ctrl+Shift+]", scope: "board")
    public static let boardToBack = ClarityCommand(id: "board_to_back", labelKey: "board.arrange_back", category: "board", macosChord: "Cmd+Shift+[", desktopChord: "Ctrl+Shift+[", scope: "board")
    public static let boardDuplicate = ClarityCommand(id: "board_duplicate", labelKey: "board.duplicate", category: "board", macosChord: "Cmd+D", desktopChord: "Ctrl+D", scope: "board")
    public static let boardSelectAll = ClarityCommand(id: "board_select_all", labelKey: "board.select_all", category: "board", macosChord: "Cmd+A", desktopChord: "Ctrl+A", scope: "board")
    public static let boardDelete = ClarityCommand(id: "board_delete", labelKey: "board.delete", category: "board", macosChord: "Delete|Backspace", desktopChord: "Delete|Backspace", scope: "board")
    public static let boardToggleGrid = ClarityCommand(id: "board_toggle_grid", labelKey: "board.view_grid", category: "board", macosChord: "Cmd+'", desktopChord: "Ctrl+'", scope: "board")
    public static let boardToggleSnap = ClarityCommand(id: "board_toggle_snap", labelKey: "board.view_snap", category: "board", macosChord: "Option+S", desktopChord: "Alt+S", scope: "board")
    public static let boardNextFrame = ClarityCommand(id: "board_next_frame", labelKey: "board.next_frame", category: "board", macosChord: "PageDown", desktopChord: "PageDown", scope: "board")
    public static let boardPrevFrame = ClarityCommand(id: "board_prev_frame", labelKey: "board.prev_frame", category: "board", macosChord: "PageUp", desktopChord: "PageUp", scope: "board")
    public static let boardFind = ClarityCommand(id: "board_find", labelKey: "board.find", category: "board", macosChord: "Cmd+F", desktopChord: "Ctrl+F", scope: "board")
    public static let boardUndo = ClarityCommand(id: "board_undo", labelKey: "doc.undo", category: "board", macosChord: "Cmd+Z", desktopChord: "Ctrl+Z", scope: "board")
    public static let boardRedo = ClarityCommand(id: "board_redo", labelKey: "doc.redo", category: "board", macosChord: "Cmd+Shift+Z", desktopChord: "Ctrl+Shift+Z|Ctrl+Y", scope: "board")
    public static let boardExportPdf = ClarityCommand(id: "board_export_pdf", labelKey: "doc.export_pdf", category: "board", macosChord: "Cmd+Shift+E", desktopChord: "Ctrl+Shift+E", scope: "board")
    public static let spacesOpenOutline = ClarityCommand(id: "spaces_open_outline", labelKey: "spaces.cmd_outline", category: "spaces", macosChord: "Cmd+Shift+I", desktopChord: "Ctrl+Shift+I", scope: "spaces")
    public static let spacesToggleDiscussion = ClarityCommand(id: "spaces_toggle_discussion", labelKey: "spaces.cmd_discussion", category: "spaces", macosChord: "Cmd+Shift+D", desktopChord: "Ctrl+Shift+D", scope: "spaces")
    public static let spacesToggleReview = ClarityCommand(id: "spaces_toggle_review", labelKey: "spaces.cmd_review_mode", category: "spaces", macosChord: "Cmd+Shift+R", desktopChord: "Ctrl+Shift+R", scope: "spaces")
    public static let spacesExitReview = ClarityCommand(id: "spaces_exit_review", labelKey: "spaces.cmd_exit_review", category: "spaces", macosChord: "Escape", desktopChord: "Escape", scope: "spaces")
    public static let spacesJourneyBack = ClarityCommand(id: "spaces_journey_back", labelKey: "spaces.cmd_journey_back", category: "spaces", macosChord: "Cmd+[", desktopChord: "Ctrl+[", scope: "spaces")
    public static let spacesReturnStrip = ClarityCommand(id: "spaces_return_strip", labelKey: "spaces.cmd_return_strip", category: "spaces", macosChord: "Ctrl+Tab", desktopChord: "Ctrl+Tab", scope: "spaces")
    public static let spacesToggleDockedMemo = ClarityCommand(id: "spaces_toggle_docked_memo", labelKey: "spaces.cmd_docked_memo", category: "spaces", macosChord: "Cmd+\\", desktopChord: "Ctrl+\\", scope: "spaces")
    public static let spacesNextStage = ClarityCommand(id: "spaces_next_stage", labelKey: "spaces.cmd_next_stage", category: "spaces", macosChord: "Option+Cmd+Right", desktopChord: "Alt+Right", scope: "spaces")
    public static let spacesPrevStage = ClarityCommand(id: "spaces_prev_stage", labelKey: "spaces.cmd_prev_stage", category: "spaces", macosChord: "Option+Cmd+Left", desktopChord: "Alt+Left", scope: "spaces")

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
        memoStrikethrough,
        memoInlineCode,
        memoHighlight,
        memoLink,
        memoParagraph,
        memoHeading,
        memoNumberedList,
        memoBulletList,
        memoQuote,
        memoCodeBlock,
        memoIndent,
        memoOutdent,
        memoFind,
        docUndo,
        docRedo,
        docExportPdf,
        activityNext,
        activityPrevious,
        activityOpen,
        activityOpenBrowser,
        activityToggleRead,
        activityMarkAllRead,
        activityClearSelection,
        boardToolSelect,
        boardToolHand,
        boardToolRectangle,
        boardToolDiamond,
        boardToolEllipse,
        boardToolArrow,
        boardToolLine,
        boardToolDraw,
        boardToolText,
        boardToolImage,
        boardToolFrame,
        boardToolEraser,
        boardToolLaser,
        boardToolLock,
        boardZoomIn,
        boardZoomOut,
        boardZoomReset,
        boardZoomFit,
        boardZoomSelection,
        boardGroup,
        boardUngroup,
        boardForward,
        boardBackward,
        boardToFront,
        boardToBack,
        boardDuplicate,
        boardSelectAll,
        boardDelete,
        boardToggleGrid,
        boardToggleSnap,
        boardNextFrame,
        boardPrevFrame,
        boardFind,
        boardUndo,
        boardRedo,
        boardExportPdf,
        spacesOpenOutline,
        spacesToggleDiscussion,
        spacesToggleReview,
        spacesExitReview,
        spacesJourneyBack,
        spacesReturnStrip,
        spacesToggleDockedMemo,
        spacesNextStage,
        spacesPrevStage,
    ]
}
