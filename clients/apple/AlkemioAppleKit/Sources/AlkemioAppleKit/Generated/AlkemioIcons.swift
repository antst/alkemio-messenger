// GENERATED FILE — DO NOT EDIT BY HAND.
// Source: design/tokens.json, design/strings.json, design/commands.json, design/icons.json
// Regenerate with: python3 scripts/gen-design-assets.py --write

import SwiftUI

/// Bundled Lucide vector icon set generated from `design/icons.json` and `design/icons/lucide/*.svg`.
public enum ClarityIcon: String, CaseIterable, Hashable, Sendable {
    case navChats = "nav.chats"
    case navSpaces = "nav.spaces"
    case navActivity = "nav.activity"
    case navCalendar = "nav.calendar"
    case navSettings = "nav.settings"
    case actionNewChat = "action.new_chat"
    case actionSearch = "action.search"
    case actionFilter = "action.filter"
    case actionPin = "action.pin"
    case actionUnpin = "action.unpin"
    case actionMute = "action.mute"
    case actionUnmute = "action.unmute"
    case actionArchive = "action.archive"
    case actionUnarchive = "action.unarchive"
    case actionFolder = "action.folder"
    case actionFolderPlus = "action.folder_plus"
    case actionMore = "action.more"
    case actionClose = "action.close"
    case actionCheck = "action.check"
    case actionCheckDouble = "action.check_double"
    case actionChevronRight = "action.chevron_right"
    case actionChevronLeft = "action.chevron_left"
    case actionChevronDown = "action.chevron_down"
    case actionChevronUp = "action.chevron_up"
    case actionPlus = "action.plus"
    case actionMinus = "action.minus"
    case messageReply = "message.reply"
    case messageThread = "message.thread"
    case messageReact = "message.react"
    case messageEdit = "message.edit"
    case messageCopy = "message.copy"
    case messageForward = "message.forward"
    case messageDelete = "message.delete"
    case messageLink = "message.link"
    case messageExternalLink = "message.external_link"
    case messageJumpBottom = "message.jump_bottom"
    case messageInfo = "message.info"
    case composerAttach = "composer.attach"
    case composerSend = "composer.send"
    case composerEmoji = "composer.emoji"
    case composerImage = "composer.image"
    case composerVideo = "composer.video"
    case composerFile = "composer.file"
    case composerAudio = "composer.audio"
    case composerMic = "composer.mic"
    case composerMicOff = "composer.mic_off"
    case mediaPlay = "media.play"
    case mediaPause = "media.pause"
    case mediaDownload = "media.download"
    case mediaShare = "media.share"
    case mediaZoomIn = "media.zoom_in"
    case mediaZoomOut = "media.zoom_out"
    case mediaMaximize = "media.maximize"
    case mediaFolderOpen = "media.folder_open"
    case peopleUser = "people.user"
    case peopleUsers = "people.users"
    case peopleUserPlus = "people.user_plus"
    case peopleCamera = "people.camera"
    case callPhone = "call.phone"
    case callPhoneOff = "call.phone_off"
    case callVideo = "call.video"
    case callVideoOff = "call.video_off"
    case callScreenShare = "call.screen_share"
    case callScreenShareOff = "call.screen_share_off"
    case callSpeaker = "call.speaker"
    case callUndock = "call.undock"
    case callDock = "call.dock"
    case callChat = "call.chat"
    case statusAlert = "status.alert"
    case statusWifiOff = "status.wifi_off"
    case statusSparkles = "status.sparkles"
    case statusLock = "status.lock"
    case statusLogOut = "status.log_out"
    case statusRefresh = "status.refresh"
    case docMemo = "doc.memo"
    case docWhiteboard = "doc.whiteboard"
    case docPopOut = "doc.pop_out"
    case docSaved = "doc.saved"
    case docSaving = "doc.saving"
    case docOffline = "doc.offline"
    case docSaveDelayed = "doc.save_delayed"
    case docViewOnly = "doc.view_only"
    case docExport = "doc.export"
    case docShare = "doc.share"
    case docFollow = "doc.follow"
    case docPeople = "doc.people"
    case memoHeading = "memo.heading"
    case memoBold = "memo.bold"
    case memoItalic = "memo.italic"
    case memoUnderline = "memo.underline"
    case memoStrikethrough = "memo.strikethrough"
    case memoCode = "memo.code"
    case memoHighlight = "memo.highlight"
    case memoBulletList = "memo.bullet_list"
    case memoNumberedList = "memo.numbered_list"
    case memoIndent = "memo.indent"
    case memoOutdent = "memo.outdent"
    case memoQuote = "memo.quote"
    case memoCodeBlock = "memo.code_block"
    case memoDivider = "memo.divider"
    case memoTable = "memo.table"
    case memoImage = "memo.image"
    case memoUndo = "memo.undo"
    case memoRedo = "memo.redo"
    case boardSelect = "board.select"
    case boardHand = "board.hand"
    case boardRectangle = "board.rectangle"
    case boardDiamond = "board.diamond"
    case boardEllipse = "board.ellipse"
    case boardArrow = "board.arrow"
    case boardLine = "board.line"
    case boardDraw = "board.draw"
    case boardText = "board.text"
    case boardImage = "board.image"
    case boardFrame = "board.frame"
    case boardEraser = "board.eraser"
    case boardLaser = "board.laser"
    case boardLock = "board.lock"
    case boardZoomOut = "board.zoom_out"
    case boardFit = "board.fit"
    case boardGrid = "board.grid"
    case boardSnap = "board.snap"
    case boardMinimap = "board.minimap"
    case boardFrames = "board.frames"
    case boardFront = "board.front"
    case boardBack = "board.back"
    case boardGroup = "board.group"
    case boardUngroup = "board.ungroup"
    case boardDuplicate = "board.duplicate"
    case boardDelete = "board.delete"
    case boardReaction = "board.reaction"
    case boardTimer = "board.timer"
    case boardArrowStraight = "board.arrow_straight"
    case boardArrowCurved = "board.arrow_curved"
    case boardArrowElbow = "board.arrow_elbow"
    case docOfficeText = "doc.office_text"
    case docOfficeSheet = "doc.office_sheet"
    case docOfficeSlides = "doc.office_slides"
    case docOfficeDrawing = "doc.office_drawing"
    case spacesOutline = "spaces.outline"
    case spacesQuote = "spaces.quote"
    case spacesDiscussion = "spaces.discussion"
    case spacesPoll = "spaces.poll"
    case spacesStage = "spaces.stage"

    public var lucideName: String {
        switch self {
        case .navChats: return "message-circle"
        case .navSpaces: return "compass"
        case .navActivity: return "bell"
        case .navCalendar: return "calendar"
        case .navSettings: return "settings"
        case .actionNewChat: return "square-pen"
        case .actionSearch: return "search"
        case .actionFilter: return "sliders-horizontal"
        case .actionPin: return "pin"
        case .actionUnpin: return "pin-off"
        case .actionMute: return "bell-off"
        case .actionUnmute: return "bell"
        case .actionArchive: return "archive"
        case .actionUnarchive: return "archive-restore"
        case .actionFolder: return "folder"
        case .actionFolderPlus: return "folder-plus"
        case .actionMore: return "ellipsis"
        case .actionClose: return "x"
        case .actionCheck: return "check"
        case .actionCheckDouble: return "check-check"
        case .actionChevronRight: return "chevron-right"
        case .actionChevronLeft: return "chevron-left"
        case .actionChevronDown: return "chevron-down"
        case .actionChevronUp: return "chevron-up"
        case .actionPlus: return "plus"
        case .actionMinus: return "minus"
        case .messageReply: return "reply"
        case .messageThread: return "message-square-text"
        case .messageReact: return "smile-plus"
        case .messageEdit: return "pencil"
        case .messageCopy: return "copy"
        case .messageForward: return "forward"
        case .messageDelete: return "trash-2"
        case .messageLink: return "link"
        case .messageExternalLink: return "external-link"
        case .messageJumpBottom: return "arrow-down"
        case .messageInfo: return "info"
        case .composerAttach: return "paperclip"
        case .composerSend: return "arrow-up"
        case .composerEmoji: return "smile"
        case .composerImage: return "image"
        case .composerVideo: return "film"
        case .composerFile: return "file-text"
        case .composerAudio: return "volume-2"
        case .composerMic: return "mic"
        case .composerMicOff: return "mic-off"
        case .mediaPlay: return "play"
        case .mediaPause: return "pause"
        case .mediaDownload: return "download"
        case .mediaShare: return "share"
        case .mediaZoomIn: return "zoom-in"
        case .mediaZoomOut: return "zoom-out"
        case .mediaMaximize: return "maximize-2"
        case .mediaFolderOpen: return "folder-open"
        case .peopleUser: return "user"
        case .peopleUsers: return "users"
        case .peopleUserPlus: return "user-plus"
        case .peopleCamera: return "camera"
        case .callPhone: return "phone"
        case .callPhoneOff: return "phone-off"
        case .callVideo: return "video"
        case .callVideoOff: return "video-off"
        case .callScreenShare: return "monitor-up"
        case .callScreenShareOff: return "monitor-off"
        case .callSpeaker: return "volume-2"
        case .callUndock: return "external-link"
        case .callDock: return "picture-in-picture-2"
        case .callChat: return "message-circle"
        case .statusAlert: return "circle-alert"
        case .statusWifiOff: return "wifi-off"
        case .statusSparkles: return "sparkles"
        case .statusLock: return "lock"
        case .statusLogOut: return "log-out"
        case .statusRefresh: return "refresh-cw"
        case .docMemo: return "file-text"
        case .docWhiteboard: return "presentation"
        case .docPopOut: return "picture-in-picture-2"
        case .docSaved: return "cloud-check"
        case .docSaving: return "cloud-upload"
        case .docOffline: return "cloud-off"
        case .docSaveDelayed: return "cloud-alert"
        case .docViewOnly: return "eye"
        case .docExport: return "download"
        case .docShare: return "share-2"
        case .docFollow: return "locate-fixed"
        case .docPeople: return "users"
        case .memoHeading: return "heading"
        case .memoBold: return "bold"
        case .memoItalic: return "italic"
        case .memoUnderline: return "underline"
        case .memoStrikethrough: return "strikethrough"
        case .memoCode: return "code"
        case .memoHighlight: return "highlighter"
        case .memoBulletList: return "list"
        case .memoNumberedList: return "list-ordered"
        case .memoIndent: return "indent-increase"
        case .memoOutdent: return "indent-decrease"
        case .memoQuote: return "text-quote"
        case .memoCodeBlock: return "square-code"
        case .memoDivider: return "minus"
        case .memoTable: return "table"
        case .memoImage: return "image"
        case .memoUndo: return "undo-2"
        case .memoRedo: return "redo-2"
        case .boardSelect: return "mouse-pointer-2"
        case .boardHand: return "hand"
        case .boardRectangle: return "square"
        case .boardDiamond: return "diamond"
        case .boardEllipse: return "circle"
        case .boardArrow: return "move-up-right"
        case .boardLine: return "minus"
        case .boardDraw: return "pencil"
        case .boardText: return "type"
        case .boardImage: return "image"
        case .boardFrame: return "frame"
        case .boardEraser: return "eraser"
        case .boardLaser: return "wand"
        case .boardLock: return "lock"
        case .boardZoomOut: return "zoom-out"
        case .boardFit: return "maximize"
        case .boardGrid: return "grid-3x3"
        case .boardSnap: return "magnet"
        case .boardMinimap: return "map"
        case .boardFrames: return "gallery-vertical"
        case .boardFront: return "bring-to-front"
        case .boardBack: return "send-to-back"
        case .boardGroup: return "group"
        case .boardUngroup: return "ungroup"
        case .boardDuplicate: return "copy"
        case .boardDelete: return "trash-2"
        case .boardReaction: return "smile-plus"
        case .boardTimer: return "timer"
        case .boardArrowStraight: return "minus"
        case .boardArrowCurved: return "spline"
        case .boardArrowElbow: return "corner-down-right"
        case .docOfficeText: return "file-text"
        case .docOfficeSheet: return "table"
        case .docOfficeSlides: return "presentation"
        case .docOfficeDrawing: return "frame"
        case .spacesOutline: return "list"
        case .spacesQuote: return "text-quote"
        case .spacesDiscussion: return "message-square-text"
        case .spacesPoll: return "sliders-horizontal"
        case .spacesStage: return "gallery-vertical"
        }
    }
}

public struct ClarityIconShape: Shape {
    public let icon: ClarityIcon

    public init(_ icon: ClarityIcon) {
        self.icon = icon
    }

    public func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24.0
        let ox = rect.minX + (rect.width - 24.0 * s) / 2.0
        let oy = rect.minY + (rect.height - 24.0 * s) / 2.0
        @inline(__always) func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * s, y: oy + y * s)
        }
        var p = Path()
        switch icon.lucideName {
        case "archive":
            p.addRoundedRect(in: CGRect(x: ox + 2.000 * s, y: oy + 3.000 * s, width: 20.000 * s, height: 5.000 * s), cornerSize: CGSize(width: 1.000 * s, height: 1.000 * s))
            p.move(to: pt(4.000, 8.000))
            p.addLine(to: pt(4.000, 19.000))
            p.addCurve(to: pt(6.000, 21.000), control1: pt(4.000, 20.105), control2: pt(4.895, 21.000))
            p.addLine(to: pt(18.000, 21.000))
            p.addCurve(to: pt(20.000, 19.000), control1: pt(19.105, 21.000), control2: pt(20.000, 20.105))
            p.addLine(to: pt(20.000, 8.000))
            p.move(to: pt(10.000, 12.000))
            p.addLine(to: pt(14.000, 12.000))
        case "archive-restore":
            p.move(to: pt(12.000, 13.000))
            p.addLine(to: pt(12.000, 21.000))
            p.move(to: pt(20.000, 8.000))
            p.addLine(to: pt(20.000, 19.000))
            p.addCurve(to: pt(18.000, 21.000), control1: pt(20.000, 20.105), control2: pt(19.105, 21.000))
            p.addLine(to: pt(16.000, 21.000))
            p.move(to: pt(4.000, 8.000))
            p.addLine(to: pt(4.000, 19.000))
            p.addCurve(to: pt(6.000, 21.000), control1: pt(4.000, 20.105), control2: pt(4.895, 21.000))
            p.addLine(to: pt(8.000, 21.000))
            p.move(to: pt(9.000, 16.000))
            p.addLine(to: pt(12.000, 13.000))
            p.addLine(to: pt(15.000, 16.000))
            p.addRoundedRect(in: CGRect(x: ox + 2.000 * s, y: oy + 3.000 * s, width: 20.000 * s, height: 5.000 * s), cornerSize: CGSize(width: 1.000 * s, height: 1.000 * s))
        case "arrow-down":
            p.move(to: pt(12.000, 5.000))
            p.addLine(to: pt(12.000, 19.000))
            p.move(to: pt(19.000, 12.000))
            p.addLine(to: pt(12.000, 19.000))
            p.addLine(to: pt(5.000, 12.000))
        case "arrow-up":
            p.move(to: pt(5.000, 12.000))
            p.addLine(to: pt(12.000, 5.000))
            p.addLine(to: pt(19.000, 12.000))
            p.move(to: pt(12.000, 19.000))
            p.addLine(to: pt(12.000, 5.000))
        case "bell":
            p.move(to: pt(10.268, 21.000))
            p.addCurve(to: pt(12.000, 22.000), control1: pt(10.625, 21.619), control2: pt(11.286, 22.000))
            p.addCurve(to: pt(13.732, 21.000), control1: pt(12.714, 22.000), control2: pt(13.375, 21.619))
            p.move(to: pt(3.262, 15.326))
            p.addCurve(to: pt(3.086, 16.403), control1: pt(2.995, 15.619), control2: pt(2.926, 16.041))
            p.addCurve(to: pt(4.000, 17.000), control1: pt(3.245, 16.766), control2: pt(3.604, 17.000))
            p.addLine(to: pt(20.000, 17.000))
            p.addCurve(to: pt(20.915, 16.405), control1: pt(20.396, 17.000), control2: pt(20.755, 16.767))
            p.addCurve(to: pt(20.740, 15.327), control1: pt(21.075, 16.042), control2: pt(21.006, 15.620))
            p.addCurve(to: pt(18.000, 8.000), control1: pt(19.410, 13.956), control2: pt(18.000, 12.499))
            p.addCurve(to: pt(12.000, 2.000), control1: pt(18.000, 4.686), control2: pt(15.314, 2.000))
            p.addCurve(to: pt(6.000, 8.000), control1: pt(8.686, 2.000), control2: pt(6.000, 4.686))
            p.addCurve(to: pt(3.262, 15.326), control1: pt(6.000, 12.499), control2: pt(4.589, 13.956))
        case "bell-off":
            p.move(to: pt(10.268, 21.000))
            p.addCurve(to: pt(12.000, 22.000), control1: pt(10.625, 21.619), control2: pt(11.286, 22.000))
            p.addCurve(to: pt(13.732, 21.000), control1: pt(12.714, 22.000), control2: pt(13.375, 21.619))
            p.move(to: pt(17.000, 17.000))
            p.addLine(to: pt(4.000, 17.000))
            p.addCurve(to: pt(3.085, 16.405), control1: pt(3.604, 17.000), control2: pt(3.245, 16.767))
            p.addCurve(to: pt(3.260, 15.327), control1: pt(2.925, 16.042), control2: pt(2.994, 15.620))
            p.addCurve(to: pt(6.000, 8.000), control1: pt(4.590, 13.956), control2: pt(6.000, 12.499))
            p.addCurve(to: pt(6.258, 6.258), control1: pt(6.000, 7.410), control2: pt(6.087, 6.823))
            p.move(to: pt(2.000, 2.000))
            p.addLine(to: pt(22.000, 22.000))
            p.move(to: pt(8.668, 3.010))
            p.addCurve(to: pt(14.829, 2.709), control1: pt(10.509, 1.781), control2: pt(12.877, 1.665))
            p.addCurve(to: pt(18.000, 8.000), control1: pt(16.781, 3.753), control2: pt(18.000, 5.786))
            p.addCurve(to: pt(19.707, 14.050), control1: pt(18.000, 10.687), control2: pt(18.770, 12.653))
        case "bold":
            p.move(to: pt(6.000, 12.000))
            p.addLine(to: pt(15.000, 12.000))
            p.addCurve(to: pt(19.000, 16.000), control1: pt(17.209, 12.000), control2: pt(19.000, 13.791))
            p.addCurve(to: pt(15.000, 20.000), control1: pt(19.000, 18.209), control2: pt(17.209, 20.000))
            p.addLine(to: pt(7.000, 20.000))
            p.addCurve(to: pt(6.000, 19.000), control1: pt(6.448, 20.000), control2: pt(6.000, 19.552))
            p.addLine(to: pt(6.000, 5.000))
            p.addCurve(to: pt(7.000, 4.000), control1: pt(6.000, 4.448), control2: pt(6.448, 4.000))
            p.addLine(to: pt(14.000, 4.000))
            p.addCurve(to: pt(18.000, 8.000), control1: pt(16.209, 4.000), control2: pt(18.000, 5.791))
            p.addCurve(to: pt(14.000, 12.000), control1: pt(18.000, 10.209), control2: pt(16.209, 12.000))
        case "bring-to-front":
            p.addRoundedRect(in: CGRect(x: ox + 8.000 * s, y: oy + 8.000 * s, width: 8.000 * s, height: 8.000 * s), cornerSize: CGSize(width: 2.000 * s, height: 2.000 * s))
            p.move(to: pt(4.000, 10.000))
            p.addCurve(to: pt(2.000, 8.000), control1: pt(2.895, 10.000), control2: pt(2.000, 9.105))
            p.addLine(to: pt(2.000, 4.000))
            p.addCurve(to: pt(4.000, 2.000), control1: pt(2.000, 2.895), control2: pt(2.895, 2.000))
            p.addLine(to: pt(8.000, 2.000))
            p.addCurve(to: pt(10.000, 4.000), control1: pt(9.105, 2.000), control2: pt(10.000, 2.895))
            p.move(to: pt(14.000, 20.000))
            p.addCurve(to: pt(16.000, 22.000), control1: pt(14.000, 21.105), control2: pt(14.895, 22.000))
            p.addLine(to: pt(20.000, 22.000))
            p.addCurve(to: pt(22.000, 20.000), control1: pt(21.105, 22.000), control2: pt(22.000, 21.105))
            p.addLine(to: pt(22.000, 16.000))
            p.addCurve(to: pt(20.000, 14.000), control1: pt(22.000, 14.895), control2: pt(21.105, 14.000))
        case "calendar":
            p.move(to: pt(8.000, 2.000))
            p.addLine(to: pt(8.000, 5.000))
            p.move(to: pt(16.000, 2.000))
            p.addLine(to: pt(16.000, 5.000))
            p.addRoundedRect(in: CGRect(x: ox + 3.000 * s, y: oy + 3.000 * s, width: 18.000 * s, height: 18.000 * s), cornerSize: CGSize(width: 2.000 * s, height: 2.000 * s))
            p.move(to: pt(3.000, 9.000))
            p.addLine(to: pt(21.000, 9.000))
        case "camera":
            p.move(to: pt(13.997, 4.000))
            p.addCurve(to: pt(15.757, 5.050), control1: pt(14.732, 4.000), control2: pt(15.408, 4.403))
            p.addLine(to: pt(16.243, 5.950))
            p.addCurve(to: pt(18.003, 7.000), control1: pt(16.592, 6.597), control2: pt(17.268, 7.000))
            p.addLine(to: pt(20.000, 7.000))
            p.addCurve(to: pt(22.000, 9.000), control1: pt(21.105, 7.000), control2: pt(22.000, 7.895))
            p.addLine(to: pt(22.000, 18.000))
            p.addCurve(to: pt(20.000, 20.000), control1: pt(22.000, 19.105), control2: pt(21.105, 20.000))
            p.addLine(to: pt(4.000, 20.000))
            p.addCurve(to: pt(2.000, 18.000), control1: pt(2.895, 20.000), control2: pt(2.000, 19.105))
            p.addLine(to: pt(2.000, 9.000))
            p.addCurve(to: pt(4.000, 7.000), control1: pt(2.000, 7.895), control2: pt(2.895, 7.000))
            p.addLine(to: pt(5.997, 7.000))
            p.addCurve(to: pt(7.756, 5.952), control1: pt(6.731, 7.000), control2: pt(7.406, 6.598))
            p.addLine(to: pt(8.245, 5.048))
            p.addCurve(to: pt(10.004, 4.000), control1: pt(8.595, 4.402), control2: pt(9.270, 4.000))
            p.closeSubpath()
            p.addEllipse(in: CGRect(x: ox + 9.000 * s, y: oy + 10.000 * s, width: 6.000 * s, height: 6.000 * s))
        case "check":
            p.move(to: pt(20.000, 6.000))
            p.addLine(to: pt(9.000, 17.000))
            p.addLine(to: pt(4.000, 12.000))
        case "check-check":
            p.move(to: pt(18.000, 6.000))
            p.addLine(to: pt(7.000, 17.000))
            p.addLine(to: pt(2.000, 12.000))
            p.move(to: pt(22.000, 10.000))
            p.addLine(to: pt(14.500, 17.500))
            p.addLine(to: pt(13.000, 16.000))
        case "chevron-down":
            p.move(to: pt(6.000, 9.000))
            p.addLine(to: pt(12.000, 15.000))
            p.addLine(to: pt(18.000, 9.000))
        case "chevron-left":
            p.move(to: pt(15.000, 18.000))
            p.addLine(to: pt(9.000, 12.000))
            p.addLine(to: pt(15.000, 6.000))
        case "chevron-right":
            p.move(to: pt(9.000, 18.000))
            p.addLine(to: pt(15.000, 12.000))
            p.addLine(to: pt(9.000, 6.000))
        case "chevron-up":
            p.move(to: pt(18.000, 15.000))
            p.addLine(to: pt(12.000, 9.000))
            p.addLine(to: pt(6.000, 15.000))
        case "circle":
            p.addEllipse(in: CGRect(x: ox + 2.000 * s, y: oy + 2.000 * s, width: 20.000 * s, height: 20.000 * s))
        case "circle-alert":
            p.addEllipse(in: CGRect(x: ox + 2.000 * s, y: oy + 2.000 * s, width: 20.000 * s, height: 20.000 * s))
            p.move(to: pt(12.000, 8.000))
            p.addLine(to: pt(12.000, 12.000))
            p.move(to: pt(12.000, 16.000))
            p.addLine(to: pt(12.010, 16.000))
        case "cloud-alert":
            p.move(to: pt(12.000, 12.000))
            p.addLine(to: pt(12.000, 16.000))
            p.move(to: pt(12.000, 20.000))
            p.addLine(to: pt(12.010, 20.000))
            p.move(to: pt(8.128, 16.949))
            p.addCurve(to: pt(2.004, 10.097), control1: pt(4.663, 16.512), control2: pt(2.050, 13.589))
            p.addCurve(to: pt(7.945, 3.084), control1: pt(1.957, 6.604), control2: pt(4.492, 3.612))
            p.addCurve(to: pt(15.710, 8.000), control1: pt(11.397, 2.556), control2: pt(14.710, 4.654))
            p.addLine(to: pt(17.500, 8.000))
            p.addCurve(to: pt(22.000, 12.500), control1: pt(19.985, 8.000), control2: pt(22.000, 10.015))
            p.addCurve(to: pt(17.500, 17.000), control1: pt(22.000, 14.985), control2: pt(19.985, 17.000))
            p.addLine(to: pt(15.858, 17.000))
        case "cloud-check":
            p.move(to: pt(17.000, 15.000))
            p.addLine(to: pt(11.500, 20.500))
            p.addLine(to: pt(9.000, 18.000))
            p.move(to: pt(5.516, 16.070))
            p.addCurve(to: pt(2.221, 8.261), control1: pt(2.788, 14.503), control2: pt(1.440, 11.309))
            p.addCurve(to: pt(8.866, 3.001), control1: pt(3.002, 5.214), control2: pt(5.720, 3.062))
            p.addCurve(to: pt(15.710, 8.000), control1: pt(12.012, 2.940), control2: pt(14.811, 4.985))
            p.addLine(to: pt(17.500, 8.000))
            p.addCurve(to: pt(21.560, 10.560), control1: pt(19.233, 8.000), control2: pt(20.813, 8.996))
            p.addCurve(to: pt(21.001, 15.327), control1: pt(22.308, 12.124), control2: pt(22.090, 13.978))
        case "cloud-off":
            p.move(to: pt(10.940, 5.274))
            p.addCurve(to: pt(15.710, 10.000), control1: pt(13.231, 5.934), control2: pt(15.029, 7.715))
            p.addLine(to: pt(17.500, 10.000))
            p.addCurve(to: pt(21.192, 11.927), control1: pt(18.972, 10.000), control2: pt(20.350, 10.720))
            p.addCurve(to: pt(21.722, 16.057), control1: pt(22.033, 13.134), control2: pt(22.231, 14.676))
            p.move(to: pt(18.796, 18.810))
            p.addCurve(to: pt(17.500, 19.000), control1: pt(18.376, 18.936), control2: pt(17.939, 19.000))
            p.addLine(to: pt(9.000, 19.000))
            p.addCurve(to: pt(2.199, 13.652), control1: pt(5.771, 18.999), control2: pt(2.961, 16.790))
            p.addCurve(to: pt(5.790, 5.780), control1: pt(1.437, 10.514), control2: pt(2.921, 7.261))
            p.move(to: pt(2.000, 2.000))
            p.addLine(to: pt(22.000, 22.000))
        case "cloud-upload":
            p.move(to: pt(12.000, 13.000))
            p.addLine(to: pt(12.000, 21.000))
            p.move(to: pt(5.000, 16.750))
            p.addCurve(to: pt(2.336, 8.880), control1: pt(2.483, 14.994), control2: pt(1.403, 11.804))
            p.addCurve(to: pt(9.067, 4.009), control1: pt(3.269, 5.956), control2: pt(5.998, 3.981))
            p.addCurve(to: pt(15.710, 9.000), control1: pt(12.136, 4.036), control2: pt(14.829, 6.060))
            p.addLine(to: pt(17.500, 9.000))
            p.addCurve(to: pt(21.933, 12.739), control1: pt(19.691, 9.001), control2: pt(21.563, 10.580))
            p.addCurve(to: pt(19.000, 17.742), control1: pt(22.304, 14.898), control2: pt(21.065, 17.011))
            p.move(to: pt(9.000, 16.000))
            p.addLine(to: pt(12.000, 13.000))
            p.addLine(to: pt(15.000, 16.000))
        case "code":
            p.move(to: pt(16.000, 18.000))
            p.addLine(to: pt(22.000, 12.000))
            p.addLine(to: pt(16.000, 6.000))
            p.move(to: pt(8.000, 6.000))
            p.addLine(to: pt(2.000, 12.000))
            p.addLine(to: pt(8.000, 18.000))
        case "compass":
            p.addEllipse(in: CGRect(x: ox + 2.000 * s, y: oy + 2.000 * s, width: 20.000 * s, height: 20.000 * s))
            p.move(to: pt(16.240, 7.760))
            p.addLine(to: pt(14.436, 13.171))
            p.addCurve(to: pt(13.171, 14.436), control1: pt(14.237, 13.768), control2: pt(13.768, 14.237))
            p.addLine(to: pt(7.760, 16.240))
            p.addLine(to: pt(9.564, 10.829))
            p.addCurve(to: pt(10.829, 9.564), control1: pt(9.763, 10.232), control2: pt(10.232, 9.763))
            p.closeSubpath()
        case "copy":
            p.addRoundedRect(in: CGRect(x: ox + 8.000 * s, y: oy + 8.000 * s, width: 14.000 * s, height: 14.000 * s), cornerSize: CGSize(width: 2.000 * s, height: 2.000 * s))
            p.move(to: pt(4.000, 16.000))
            p.addCurve(to: pt(2.000, 14.000), control1: pt(2.900, 16.000), control2: pt(2.000, 15.100))
            p.addLine(to: pt(2.000, 4.000))
            p.addCurve(to: pt(4.000, 2.000), control1: pt(2.000, 2.900), control2: pt(2.900, 2.000))
            p.addLine(to: pt(14.000, 2.000))
            p.addCurve(to: pt(16.000, 4.000), control1: pt(15.100, 2.000), control2: pt(16.000, 2.900))
        case "corner-down-right":
            p.move(to: pt(15.000, 10.000))
            p.addLine(to: pt(20.000, 15.000))
            p.addLine(to: pt(15.000, 20.000))
            p.move(to: pt(4.000, 4.000))
            p.addLine(to: pt(4.000, 11.000))
            p.addCurve(to: pt(8.000, 15.000), control1: pt(4.000, 13.209), control2: pt(5.791, 15.000))
            p.addLine(to: pt(20.000, 15.000))
        case "diamond":
            p.move(to: pt(2.700, 10.300))
            p.addCurve(to: pt(1.993, 12.005), control1: pt(2.248, 10.752), control2: pt(1.993, 11.365))
            p.addCurve(to: pt(2.700, 13.710), control1: pt(1.993, 12.645), control2: pt(2.248, 13.258))
            p.addLine(to: pt(10.290, 21.300))
            p.addCurve(to: pt(11.995, 22.007), control1: pt(10.742, 21.752), control2: pt(11.355, 22.007))
            p.addCurve(to: pt(13.700, 21.300), control1: pt(12.635, 22.007), control2: pt(13.248, 21.752))
            p.addLine(to: pt(21.290, 13.710))
            p.addCurve(to: pt(21.997, 12.005), control1: pt(21.742, 13.258), control2: pt(21.997, 12.645))
            p.addCurve(to: pt(21.290, 10.300), control1: pt(21.997, 11.365), control2: pt(21.742, 10.752))
            p.addLine(to: pt(13.700, 2.710))
            p.addCurve(to: pt(11.995, 2.003), control1: pt(13.248, 2.258), control2: pt(12.635, 2.003))
            p.addCurve(to: pt(10.290, 2.710), control1: pt(11.355, 2.003), control2: pt(10.742, 2.258))
            p.closeSubpath()
        case "download":
            p.move(to: pt(12.000, 15.000))
            p.addLine(to: pt(12.000, 3.000))
            p.move(to: pt(21.000, 15.000))
            p.addLine(to: pt(21.000, 19.000))
            p.addCurve(to: pt(19.000, 21.000), control1: pt(21.000, 20.105), control2: pt(20.105, 21.000))
            p.addLine(to: pt(5.000, 21.000))
            p.addCurve(to: pt(3.000, 19.000), control1: pt(3.895, 21.000), control2: pt(3.000, 20.105))
            p.addLine(to: pt(3.000, 15.000))
            p.move(to: pt(7.000, 10.000))
            p.addLine(to: pt(12.000, 15.000))
            p.addLine(to: pt(17.000, 10.000))
        case "ellipsis":
            p.addEllipse(in: CGRect(x: ox + 11.000 * s, y: oy + 11.000 * s, width: 2.000 * s, height: 2.000 * s))
            p.addEllipse(in: CGRect(x: ox + 18.000 * s, y: oy + 11.000 * s, width: 2.000 * s, height: 2.000 * s))
            p.addEllipse(in: CGRect(x: ox + 4.000 * s, y: oy + 11.000 * s, width: 2.000 * s, height: 2.000 * s))
        case "eraser":
            p.move(to: pt(21.000, 21.000))
            p.addLine(to: pt(8.000, 21.000))
            p.addCurve(to: pt(6.580, 20.413), control1: pt(7.467, 21.001), control2: pt(6.956, 20.790))
            p.addLine(to: pt(2.586, 16.414))
            p.addCurve(to: pt(2.586, 13.586), control1: pt(1.805, 15.633), control2: pt(1.805, 14.367))
            p.addLine(to: pt(12.586, 3.586))
            p.addCurve(to: pt(14.001, 3.000), control1: pt(12.961, 3.211), control2: pt(13.470, 3.000))
            p.addCurve(to: pt(15.415, 3.586), control1: pt(14.531, 3.000), control2: pt(15.040, 3.211))
            p.addLine(to: pt(21.414, 9.586))
            p.addCurve(to: pt(21.414, 12.414), control1: pt(22.195, 10.367), control2: pt(22.195, 11.633))
            p.addLine(to: pt(12.834, 21.000))
            p.move(to: pt(5.082, 11.090))
            p.addLine(to: pt(13.910, 19.918))
        case "external-link":
            p.move(to: pt(15.000, 3.000))
            p.addLine(to: pt(21.000, 3.000))
            p.addLine(to: pt(21.000, 9.000))
            p.move(to: pt(10.000, 14.000))
            p.addLine(to: pt(21.000, 3.000))
            p.move(to: pt(18.000, 13.000))
            p.addLine(to: pt(18.000, 19.000))
            p.addCurve(to: pt(16.000, 21.000), control1: pt(18.000, 20.105), control2: pt(17.105, 21.000))
            p.addLine(to: pt(5.000, 21.000))
            p.addCurve(to: pt(3.000, 19.000), control1: pt(3.895, 21.000), control2: pt(3.000, 20.105))
            p.addLine(to: pt(3.000, 8.000))
            p.addCurve(to: pt(5.000, 6.000), control1: pt(3.000, 6.895), control2: pt(3.895, 6.000))
            p.addLine(to: pt(11.000, 6.000))
        case "eye":
            p.move(to: pt(2.062, 12.348))
            p.addCurve(to: pt(2.062, 11.652), control1: pt(1.979, 12.123), control2: pt(1.979, 11.877))
            p.addCurve(to: pt(12.000, 5.001), control1: pt(3.722, 7.627), control2: pt(7.646, 5.001))
            p.addCurve(to: pt(21.938, 11.652), control1: pt(16.354, 5.001), control2: pt(20.278, 7.627))
            p.addCurve(to: pt(21.938, 12.348), control1: pt(22.021, 11.877), control2: pt(22.021, 12.123))
            p.addCurve(to: pt(12.000, 18.999), control1: pt(20.278, 16.373), control2: pt(16.354, 18.999))
            p.addCurve(to: pt(2.062, 12.348), control1: pt(7.646, 18.999), control2: pt(3.722, 16.373))
            p.addEllipse(in: CGRect(x: ox + 9.000 * s, y: oy + 9.000 * s, width: 6.000 * s, height: 6.000 * s))
        case "file-text":
            p.move(to: pt(6.000, 22.000))
            p.addCurve(to: pt(4.000, 20.000), control1: pt(4.895, 22.000), control2: pt(4.000, 21.105))
            p.addLine(to: pt(4.000, 4.000))
            p.addCurve(to: pt(6.000, 2.000), control1: pt(4.000, 2.895), control2: pt(4.895, 2.000))
            p.addLine(to: pt(14.000, 2.000))
            p.addCurve(to: pt(15.704, 2.706), control1: pt(14.639, 1.999), control2: pt(15.253, 2.253))
            p.addLine(to: pt(19.292, 6.294))
            p.addCurve(to: pt(20.000, 8.000), control1: pt(19.746, 6.745), control2: pt(20.001, 7.360))
            p.addLine(to: pt(20.000, 20.000))
            p.addCurve(to: pt(18.000, 22.000), control1: pt(20.000, 21.105), control2: pt(19.105, 22.000))
            p.closeSubpath()
            p.move(to: pt(14.000, 2.000))
            p.addLine(to: pt(14.000, 7.000))
            p.addCurve(to: pt(15.000, 8.000), control1: pt(14.000, 7.552), control2: pt(14.448, 8.000))
            p.addLine(to: pt(20.000, 8.000))
            p.move(to: pt(10.000, 9.000))
            p.addLine(to: pt(8.000, 9.000))
            p.move(to: pt(16.000, 13.000))
            p.addLine(to: pt(8.000, 13.000))
            p.move(to: pt(16.000, 17.000))
            p.addLine(to: pt(8.000, 17.000))
        case "film":
            p.addRoundedRect(in: CGRect(x: ox + 3.000 * s, y: oy + 3.000 * s, width: 18.000 * s, height: 18.000 * s), cornerSize: CGSize(width: 2.000 * s, height: 2.000 * s))
            p.move(to: pt(7.000, 3.000))
            p.addLine(to: pt(7.000, 21.000))
            p.move(to: pt(3.000, 7.500))
            p.addLine(to: pt(7.000, 7.500))
            p.move(to: pt(3.000, 12.000))
            p.addLine(to: pt(21.000, 12.000))
            p.move(to: pt(3.000, 16.500))
            p.addLine(to: pt(7.000, 16.500))
            p.move(to: pt(17.000, 3.000))
            p.addLine(to: pt(17.000, 21.000))
            p.move(to: pt(17.000, 7.500))
            p.addLine(to: pt(21.000, 7.500))
            p.move(to: pt(17.000, 16.500))
            p.addLine(to: pt(21.000, 16.500))
        case "folder":
            p.move(to: pt(20.000, 20.000))
            p.addCurve(to: pt(22.000, 18.000), control1: pt(21.105, 20.000), control2: pt(22.000, 19.105))
            p.addLine(to: pt(22.000, 8.000))
            p.addCurve(to: pt(20.000, 6.000), control1: pt(22.000, 6.895), control2: pt(21.105, 6.000))
            p.addLine(to: pt(12.100, 6.000))
            p.addCurve(to: pt(10.410, 5.100), control1: pt(11.420, 6.007), control2: pt(10.784, 5.668))
            p.addLine(to: pt(9.600, 3.900))
            p.addCurve(to: pt(7.930, 3.000), control1: pt(9.230, 3.338), control2: pt(8.603, 3.000))
            p.addLine(to: pt(4.000, 3.000))
            p.addCurve(to: pt(2.000, 5.000), control1: pt(2.895, 3.000), control2: pt(2.000, 3.895))
            p.addLine(to: pt(2.000, 18.000))
            p.addCurve(to: pt(4.000, 20.000), control1: pt(2.000, 19.105), control2: pt(2.895, 20.000))
            p.closeSubpath()
        case "folder-open":
            p.move(to: pt(6.000, 14.000))
            p.addLine(to: pt(7.500, 11.100))
            p.addCurve(to: pt(9.240, 10.000), control1: pt(7.832, 10.440), control2: pt(8.501, 10.017))
            p.addLine(to: pt(20.000, 10.000))
            p.addCurve(to: pt(21.584, 10.774), control1: pt(20.619, 9.999), control2: pt(21.204, 10.285))
            p.addCurve(to: pt(21.940, 12.500), control1: pt(21.963, 11.263), control2: pt(22.095, 11.900))
            p.addLine(to: pt(20.400, 18.500))
            p.addCurve(to: pt(18.450, 20.000), control1: pt(20.171, 19.388), control2: pt(19.367, 20.006))
            p.addLine(to: pt(4.000, 20.000))
            p.addCurve(to: pt(2.000, 18.000), control1: pt(2.895, 20.000), control2: pt(2.000, 19.105))
            p.addLine(to: pt(2.000, 5.000))
            p.addCurve(to: pt(4.000, 3.000), control1: pt(2.000, 3.895), control2: pt(2.895, 3.000))
            p.addLine(to: pt(7.900, 3.000))
            p.addCurve(to: pt(9.590, 3.900), control1: pt(8.580, 2.993), control2: pt(9.216, 3.332))
            p.addLine(to: pt(10.400, 5.100))
            p.addCurve(to: pt(12.070, 6.000), control1: pt(10.770, 5.662), control2: pt(11.397, 6.000))
            p.addLine(to: pt(18.000, 6.000))
            p.addCurve(to: pt(20.000, 8.000), control1: pt(19.105, 6.000), control2: pt(20.000, 6.895))
            p.addLine(to: pt(20.000, 10.000))
        case "folder-plus":
            p.move(to: pt(12.000, 10.000))
            p.addLine(to: pt(12.000, 16.000))
            p.move(to: pt(9.000, 13.000))
            p.addLine(to: pt(15.000, 13.000))
            p.move(to: pt(20.000, 20.000))
            p.addCurve(to: pt(22.000, 18.000), control1: pt(21.105, 20.000), control2: pt(22.000, 19.105))
            p.addLine(to: pt(22.000, 8.000))
            p.addCurve(to: pt(20.000, 6.000), control1: pt(22.000, 6.895), control2: pt(21.105, 6.000))
            p.addLine(to: pt(12.100, 6.000))
            p.addCurve(to: pt(10.410, 5.100), control1: pt(11.420, 6.007), control2: pt(10.784, 5.668))
            p.addLine(to: pt(9.600, 3.900))
            p.addCurve(to: pt(7.930, 3.000), control1: pt(9.230, 3.338), control2: pt(8.603, 3.000))
            p.addLine(to: pt(4.000, 3.000))
            p.addCurve(to: pt(2.000, 5.000), control1: pt(2.895, 3.000), control2: pt(2.000, 3.895))
            p.addLine(to: pt(2.000, 18.000))
            p.addCurve(to: pt(4.000, 20.000), control1: pt(2.000, 19.105), control2: pt(2.895, 20.000))
            p.closeSubpath()
        case "forward":
            p.move(to: pt(15.000, 17.000))
            p.addLine(to: pt(20.000, 12.000))
            p.addLine(to: pt(15.000, 7.000))
            p.move(to: pt(4.000, 18.000))
            p.addLine(to: pt(4.000, 16.000))
            p.addCurve(to: pt(8.000, 12.000), control1: pt(4.000, 13.791), control2: pt(5.791, 12.000))
            p.addLine(to: pt(20.000, 12.000))
        case "frame":
            p.move(to: pt(22.000, 6.000))
            p.addLine(to: pt(2.000, 6.000))
            p.move(to: pt(22.000, 18.000))
            p.addLine(to: pt(2.000, 18.000))
            p.move(to: pt(6.000, 2.000))
            p.addLine(to: pt(6.000, 22.000))
            p.move(to: pt(18.000, 2.000))
            p.addLine(to: pt(18.000, 22.000))
        case "gallery-vertical":
            p.move(to: pt(3.000, 2.000))
            p.addLine(to: pt(21.000, 2.000))
            p.addRoundedRect(in: CGRect(x: ox + 3.000 * s, y: oy + 6.000 * s, width: 18.000 * s, height: 12.000 * s), cornerSize: CGSize(width: 2.000 * s, height: 2.000 * s))
            p.move(to: pt(3.000, 22.000))
            p.addLine(to: pt(21.000, 22.000))
        case "grid-3x3":
            p.addRoundedRect(in: CGRect(x: ox + 3.000 * s, y: oy + 3.000 * s, width: 18.000 * s, height: 18.000 * s), cornerSize: CGSize(width: 2.000 * s, height: 2.000 * s))
            p.move(to: pt(3.000, 9.000))
            p.addLine(to: pt(21.000, 9.000))
            p.move(to: pt(3.000, 15.000))
            p.addLine(to: pt(21.000, 15.000))
            p.move(to: pt(9.000, 3.000))
            p.addLine(to: pt(9.000, 21.000))
            p.move(to: pt(15.000, 3.000))
            p.addLine(to: pt(15.000, 21.000))
        case "group":
            p.move(to: pt(3.000, 7.000))
            p.addLine(to: pt(3.000, 5.000))
            p.addCurve(to: pt(5.000, 3.000), control1: pt(3.000, 3.900), control2: pt(3.900, 3.000))
            p.addLine(to: pt(7.000, 3.000))
            p.move(to: pt(17.000, 3.000))
            p.addLine(to: pt(19.000, 3.000))
            p.addCurve(to: pt(21.000, 5.000), control1: pt(20.100, 3.000), control2: pt(21.000, 3.900))
            p.addLine(to: pt(21.000, 7.000))
            p.move(to: pt(21.000, 17.000))
            p.addLine(to: pt(21.000, 19.000))
            p.addCurve(to: pt(19.000, 21.000), control1: pt(21.000, 20.100), control2: pt(20.100, 21.000))
            p.addLine(to: pt(17.000, 21.000))
            p.move(to: pt(7.000, 21.000))
            p.addLine(to: pt(5.000, 21.000))
            p.addCurve(to: pt(3.000, 19.000), control1: pt(3.900, 21.000), control2: pt(3.000, 20.100))
            p.addLine(to: pt(3.000, 17.000))
            p.addRoundedRect(in: CGRect(x: ox + 7.000 * s, y: oy + 7.000 * s, width: 7.000 * s, height: 5.000 * s), cornerSize: CGSize(width: 1.000 * s, height: 1.000 * s))
            p.addRoundedRect(in: CGRect(x: ox + 10.000 * s, y: oy + 12.000 * s, width: 7.000 * s, height: 5.000 * s), cornerSize: CGSize(width: 1.000 * s, height: 1.000 * s))
        case "hand":
            p.move(to: pt(18.000, 11.000))
            p.addLine(to: pt(18.000, 6.000))
            p.addCurve(to: pt(16.000, 4.000), control1: pt(18.000, 4.895), control2: pt(17.105, 4.000))
            p.addCurve(to: pt(14.000, 6.000), control1: pt(14.895, 4.000), control2: pt(14.000, 4.895))
            p.move(to: pt(14.000, 10.000))
            p.addLine(to: pt(14.000, 4.000))
            p.addCurve(to: pt(12.000, 2.000), control1: pt(14.000, 2.895), control2: pt(13.105, 2.000))
            p.addCurve(to: pt(10.000, 4.000), control1: pt(10.895, 2.000), control2: pt(10.000, 2.895))
            p.addLine(to: pt(10.000, 6.000))
            p.move(to: pt(10.000, 10.500))
            p.addLine(to: pt(10.000, 6.000))
            p.addCurve(to: pt(8.000, 4.000), control1: pt(10.000, 4.895), control2: pt(9.105, 4.000))
            p.addCurve(to: pt(6.000, 6.000), control1: pt(6.895, 4.000), control2: pt(6.000, 4.895))
            p.addLine(to: pt(6.000, 14.000))
            p.move(to: pt(18.000, 8.000))
            p.addCurve(to: pt(20.000, 6.000), control1: pt(18.000, 6.895), control2: pt(18.895, 6.000))
            p.addCurve(to: pt(22.000, 8.000), control1: pt(21.105, 6.000), control2: pt(22.000, 6.895))
            p.addLine(to: pt(22.000, 14.000))
            p.addCurve(to: pt(14.000, 22.000), control1: pt(22.000, 18.418), control2: pt(18.418, 22.000))
            p.addLine(to: pt(12.000, 22.000))
            p.addCurve(to: pt(6.010, 19.660), control1: pt(9.200, 22.000), control2: pt(7.500, 21.140))
            p.addLine(to: pt(2.410, 16.060))
            p.addCurve(to: pt(2.483, 13.303), control1: pt(1.695, 15.269), control2: pt(1.727, 14.056))
            p.addCurve(to: pt(5.240, 13.240), control1: pt(3.238, 12.550), control2: pt(4.451, 12.523))
            p.addLine(to: pt(7.000, 15.000))
        case "heading":
            p.move(to: pt(18.000, 20.000))
            p.addLine(to: pt(18.000, 4.000))
            p.move(to: pt(6.000, 12.000))
            p.addLine(to: pt(18.000, 12.000))
            p.move(to: pt(6.000, 20.000))
            p.addLine(to: pt(6.000, 4.000))
        case "highlighter":
            p.move(to: pt(9.000, 11.000))
            p.addLine(to: pt(3.000, 17.000))
            p.addLine(to: pt(3.000, 20.000))
            p.addLine(to: pt(12.000, 20.000))
            p.addLine(to: pt(15.000, 17.000))
            p.move(to: pt(22.000, 12.000))
            p.addLine(to: pt(17.400, 16.600))
            p.addCurve(to: pt(14.600, 16.600), control1: pt(16.622, 17.362), control2: pt(15.378, 17.362))
            p.addLine(to: pt(9.400, 11.400))
            p.addCurve(to: pt(9.400, 8.600), control1: pt(8.638, 10.622), control2: pt(8.638, 9.378))
            p.addLine(to: pt(14.000, 4.000))
        case "image":
            p.addRoundedRect(in: CGRect(x: ox + 3.000 * s, y: oy + 3.000 * s, width: 18.000 * s, height: 18.000 * s), cornerSize: CGSize(width: 2.000 * s, height: 2.000 * s))
            p.addEllipse(in: CGRect(x: ox + 7.000 * s, y: oy + 7.000 * s, width: 4.000 * s, height: 4.000 * s))
            p.move(to: pt(21.000, 15.000))
            p.addLine(to: pt(17.914, 11.914))
            p.addCurve(to: pt(15.086, 11.914), control1: pt(17.133, 11.133), control2: pt(15.867, 11.133))
            p.addLine(to: pt(6.000, 21.000))
        case "indent-decrease":
            p.move(to: pt(21.000, 5.000))
            p.addLine(to: pt(11.000, 5.000))
            p.move(to: pt(21.000, 12.000))
            p.addLine(to: pt(11.000, 12.000))
            p.move(to: pt(21.000, 19.000))
            p.addLine(to: pt(11.000, 19.000))
            p.move(to: pt(7.000, 8.000))
            p.addLine(to: pt(3.000, 12.000))
            p.addLine(to: pt(7.000, 16.000))
        case "indent-increase":
            p.move(to: pt(21.000, 5.000))
            p.addLine(to: pt(11.000, 5.000))
            p.move(to: pt(21.000, 12.000))
            p.addLine(to: pt(11.000, 12.000))
            p.move(to: pt(21.000, 19.000))
            p.addLine(to: pt(11.000, 19.000))
            p.move(to: pt(3.000, 8.000))
            p.addLine(to: pt(7.000, 12.000))
            p.addLine(to: pt(3.000, 16.000))
        case "info":
            p.addEllipse(in: CGRect(x: ox + 2.000 * s, y: oy + 2.000 * s, width: 20.000 * s, height: 20.000 * s))
            p.move(to: pt(12.000, 16.000))
            p.addLine(to: pt(12.000, 12.000))
            p.move(to: pt(12.000, 8.000))
            p.addLine(to: pt(12.010, 8.000))
        case "italic":
            p.move(to: pt(19.000, 4.000))
            p.addLine(to: pt(10.000, 4.000))
            p.move(to: pt(14.000, 20.000))
            p.addLine(to: pt(5.000, 20.000))
            p.move(to: pt(15.000, 4.000))
            p.addLine(to: pt(9.000, 20.000))
        case "link":
            p.move(to: pt(11.000, 6.000))
            p.addLine(to: pt(12.500, 4.500))
            p.addCurve(to: pt(17.842, 3.536), control1: pt(13.936, 3.156), control2: pt(16.027, 2.778))
            p.addCurve(to: pt(20.915, 8.010), control1: pt(19.657, 4.293), control2: pt(20.860, 6.044))
            p.addCurve(to: pt(19.500, 11.500), control1: pt(20.916, 9.313), control2: pt(20.408, 10.566))
            p.addLine(to: pt(18.000, 13.000))
            p.move(to: pt(13.000, 18.000))
            p.addLine(to: pt(11.500, 19.500))
            p.addCurve(to: pt(6.158, 20.464), control1: pt(10.064, 20.844), control2: pt(7.973, 21.222))
            p.addCurve(to: pt(3.085, 15.990), control1: pt(4.343, 19.707), control2: pt(3.140, 17.956))
            p.addCurve(to: pt(4.500, 12.500), control1: pt(3.084, 14.687), control2: pt(3.592, 13.434))
            p.addLine(to: pt(6.000, 11.000))
            p.move(to: pt(9.000, 15.000))
            p.addLine(to: pt(15.000, 9.000))
        case "list":
            p.move(to: pt(3.000, 5.000))
            p.addLine(to: pt(3.010, 5.000))
            p.move(to: pt(3.000, 12.000))
            p.addLine(to: pt(3.010, 12.000))
            p.move(to: pt(3.000, 19.000))
            p.addLine(to: pt(3.010, 19.000))
            p.move(to: pt(8.000, 5.000))
            p.addLine(to: pt(21.000, 5.000))
            p.move(to: pt(8.000, 12.000))
            p.addLine(to: pt(21.000, 12.000))
            p.move(to: pt(8.000, 19.000))
            p.addLine(to: pt(21.000, 19.000))
        case "list-ordered":
            p.move(to: pt(11.000, 5.000))
            p.addLine(to: pt(21.000, 5.000))
            p.move(to: pt(11.000, 12.000))
            p.addLine(to: pt(21.000, 12.000))
            p.move(to: pt(11.000, 19.000))
            p.addLine(to: pt(21.000, 19.000))
            p.move(to: pt(4.000, 4.000))
            p.addLine(to: pt(5.000, 4.000))
            p.addLine(to: pt(5.000, 9.000))
            p.move(to: pt(4.000, 9.000))
            p.addLine(to: pt(6.000, 9.000))
            p.move(to: pt(6.500, 20.000))
            p.addLine(to: pt(3.400, 20.000))
            p.addCurve(to: pt(6.000, 16.500), control1: pt(3.400, 19.000), control2: pt(6.000, 18.075))
            p.addCurve(to: pt(5.048, 15.103), control1: pt(6.000, 15.883), control2: pt(5.622, 15.329))
            p.addCurve(to: pt(3.400, 15.480), control1: pt(4.473, 14.878), control2: pt(3.820, 15.027))
        case "locate-fixed":
            p.move(to: pt(2.000, 12.000))
            p.addLine(to: pt(5.000, 12.000))
            p.move(to: pt(19.000, 12.000))
            p.addLine(to: pt(22.000, 12.000))
            p.move(to: pt(12.000, 2.000))
            p.addLine(to: pt(12.000, 5.000))
            p.move(to: pt(12.000, 19.000))
            p.addLine(to: pt(12.000, 22.000))
            p.addEllipse(in: CGRect(x: ox + 5.000 * s, y: oy + 5.000 * s, width: 14.000 * s, height: 14.000 * s))
            p.addEllipse(in: CGRect(x: ox + 9.000 * s, y: oy + 9.000 * s, width: 6.000 * s, height: 6.000 * s))
        case "lock":
            p.addRoundedRect(in: CGRect(x: ox + 3.000 * s, y: oy + 11.000 * s, width: 18.000 * s, height: 11.000 * s), cornerSize: CGSize(width: 2.000 * s, height: 2.000 * s))
            p.move(to: pt(7.000, 11.000))
            p.addLine(to: pt(7.000, 7.000))
            p.addCurve(to: pt(12.000, 2.000), control1: pt(7.000, 4.239), control2: pt(9.239, 2.000))
            p.addCurve(to: pt(17.000, 7.000), control1: pt(14.761, 2.000), control2: pt(17.000, 4.239))
            p.addLine(to: pt(17.000, 11.000))
        case "log-out":
            p.move(to: pt(16.000, 17.000))
            p.addLine(to: pt(21.000, 12.000))
            p.addLine(to: pt(16.000, 7.000))
            p.move(to: pt(21.000, 12.000))
            p.addLine(to: pt(9.000, 12.000))
            p.move(to: pt(9.000, 21.000))
            p.addLine(to: pt(5.000, 21.000))
            p.addCurve(to: pt(3.000, 19.000), control1: pt(3.895, 21.000), control2: pt(3.000, 20.105))
            p.addLine(to: pt(3.000, 5.000))
            p.addCurve(to: pt(5.000, 3.000), control1: pt(3.000, 3.895), control2: pt(3.895, 3.000))
            p.addLine(to: pt(9.000, 3.000))
        case "magnet":
            p.move(to: pt(12.000, 15.000))
            p.addLine(to: pt(16.000, 19.000))
            p.move(to: pt(2.352, 10.648))
            p.addCurve(to: pt(2.352, 12.352), control1: pt(1.882, 11.119), control2: pt(1.882, 11.881))
            p.addLine(to: pt(4.648, 14.648))
            p.addCurve(to: pt(6.352, 14.648), control1: pt(5.119, 15.118), control2: pt(5.881, 15.118))
            p.addLine(to: pt(12.381, 8.619))
            p.addCurve(to: pt(15.381, 8.619), control1: pt(13.209, 7.791), control2: pt(14.553, 7.791))
            p.addCurve(to: pt(15.381, 11.619), control1: pt(16.209, 9.447), control2: pt(16.209, 10.791))
            p.addLine(to: pt(9.352, 17.648))
            p.addCurve(to: pt(9.352, 19.352), control1: pt(8.882, 18.119), control2: pt(8.882, 18.881))
            p.addLine(to: pt(11.648, 21.648))
            p.addCurve(to: pt(13.352, 21.648), control1: pt(12.119, 22.118), control2: pt(12.881, 22.118))
            p.addLine(to: pt(19.717, 15.281))
            p.addCurve(to: pt(19.716, 4.281), control1: pt(22.754, 12.243), control2: pt(22.754, 7.318))
            p.addCurve(to: pt(8.716, 4.282), control1: pt(16.678, 1.244), control2: pt(11.753, 1.244))
            p.closeSubpath()
            p.move(to: pt(5.000, 8.000))
            p.addLine(to: pt(9.000, 12.000))
        case "map":
            p.move(to: pt(14.106, 5.553))
            p.addCurve(to: pt(15.894, 5.553), control1: pt(14.669, 5.834), control2: pt(15.331, 5.834))
            p.addLine(to: pt(19.553, 3.723))
            p.addCurve(to: pt(20.526, 3.767), control1: pt(19.863, 3.568), control2: pt(20.232, 3.585))
            p.addCurve(to: pt(21.000, 4.619), control1: pt(20.821, 3.950), control2: pt(21.001, 4.272))
            p.addLine(to: pt(21.000, 17.383))
            p.addCurve(to: pt(20.447, 18.277), control1: pt(21.000, 17.762), control2: pt(20.786, 18.108))
            p.addLine(to: pt(15.894, 20.554))
            p.addCurve(to: pt(14.106, 20.554), control1: pt(15.331, 20.835), control2: pt(14.669, 20.835))
            p.addLine(to: pt(9.894, 18.448))
            p.addCurve(to: pt(8.106, 18.448), control1: pt(9.331, 18.167), control2: pt(8.669, 18.167))
            p.addLine(to: pt(4.447, 20.278))
            p.addCurve(to: pt(3.473, 20.233), control1: pt(4.137, 20.433), control2: pt(3.768, 20.416))
            p.addCurve(to: pt(3.000, 19.381), control1: pt(3.178, 20.051), control2: pt(2.999, 19.728))
            p.addLine(to: pt(3.000, 6.618))
            p.addCurve(to: pt(3.553, 5.724), control1: pt(3.000, 6.239), control2: pt(3.214, 5.893))
            p.addLine(to: pt(8.106, 3.447))
            p.addCurve(to: pt(9.894, 3.447), control1: pt(8.669, 3.166), control2: pt(9.331, 3.166))
            p.closeSubpath()
            p.move(to: pt(15.000, 5.764))
            p.addLine(to: pt(15.000, 20.764))
            p.move(to: pt(9.000, 3.236))
            p.addLine(to: pt(9.000, 18.236))
        case "maximize":
            p.move(to: pt(8.000, 3.000))
            p.addLine(to: pt(5.000, 3.000))
            p.addCurve(to: pt(3.000, 5.000), control1: pt(3.895, 3.000), control2: pt(3.000, 3.895))
            p.addLine(to: pt(3.000, 8.000))
            p.move(to: pt(21.000, 8.000))
            p.addLine(to: pt(21.000, 5.000))
            p.addCurve(to: pt(19.000, 3.000), control1: pt(21.000, 3.895), control2: pt(20.105, 3.000))
            p.addLine(to: pt(16.000, 3.000))
            p.move(to: pt(3.000, 16.000))
            p.addLine(to: pt(3.000, 19.000))
            p.addCurve(to: pt(5.000, 21.000), control1: pt(3.000, 20.105), control2: pt(3.895, 21.000))
            p.addLine(to: pt(8.000, 21.000))
            p.move(to: pt(16.000, 21.000))
            p.addLine(to: pt(19.000, 21.000))
            p.addCurve(to: pt(21.000, 19.000), control1: pt(20.105, 21.000), control2: pt(21.000, 20.105))
            p.addLine(to: pt(21.000, 16.000))
        case "maximize-2":
            p.move(to: pt(15.000, 3.000))
            p.addLine(to: pt(21.000, 3.000))
            p.addLine(to: pt(21.000, 9.000))
            p.move(to: pt(21.000, 3.000))
            p.addLine(to: pt(14.000, 10.000))
            p.move(to: pt(3.000, 21.000))
            p.addLine(to: pt(10.000, 14.000))
            p.move(to: pt(9.000, 21.000))
            p.addLine(to: pt(3.000, 21.000))
            p.addLine(to: pt(3.000, 15.000))
        case "message-circle":
            p.move(to: pt(2.992, 16.342))
            p.addCurve(to: pt(3.086, 17.509), control1: pt(3.139, 16.713), control2: pt(3.172, 17.119))
            p.addLine(to: pt(2.021, 20.799))
            p.addCurve(to: pt(2.314, 21.727), control1: pt(1.951, 21.138), control2: pt(2.062, 21.489))
            p.addCurve(to: pt(3.257, 21.967), control1: pt(2.565, 21.965), control2: pt(2.922, 22.056))
            p.addLine(to: pt(6.670, 20.969))
            p.addCurve(to: pt(7.769, 21.061), control1: pt(7.038, 20.896), control2: pt(7.419, 20.928))
            p.addCurve(to: pt(20.208, 17.713), control1: pt(12.178, 23.120), control2: pt(17.428, 21.707))
            p.addCurve(to: pt(19.028, 4.886), control1: pt(22.987, 13.720), control2: pt(22.489, 8.306))
            p.addCurve(to: pt(6.187, 3.863), control1: pt(15.567, 1.467), control2: pt(10.147, 1.035))
            p.addCurve(to: pt(2.992, 16.342), control1: pt(2.228, 6.692), control2: pt(0.880, 11.959))
        case "message-square-text":
            p.move(to: pt(22.000, 17.000))
            p.addCurve(to: pt(20.000, 19.000), control1: pt(22.000, 18.105), control2: pt(21.105, 19.000))
            p.addLine(to: pt(6.828, 19.000))
            p.addCurve(to: pt(5.414, 19.586), control1: pt(6.298, 19.000), control2: pt(5.789, 19.211))
            p.addLine(to: pt(3.212, 21.788))
            p.addCurve(to: pt(2.438, 21.942), control1: pt(3.009, 21.991), control2: pt(2.704, 22.052))
            p.addCurve(to: pt(2.000, 21.286), control1: pt(2.173, 21.832), control2: pt(2.000, 21.573))
            p.addLine(to: pt(2.000, 5.000))
            p.addCurve(to: pt(4.000, 3.000), control1: pt(2.000, 3.895), control2: pt(2.895, 3.000))
            p.addLine(to: pt(20.000, 3.000))
            p.addCurve(to: pt(22.000, 5.000), control1: pt(21.105, 3.000), control2: pt(22.000, 3.895))
            p.closeSubpath()
            p.move(to: pt(7.000, 11.000))
            p.addLine(to: pt(17.000, 11.000))
            p.move(to: pt(7.000, 15.000))
            p.addLine(to: pt(13.000, 15.000))
            p.move(to: pt(7.000, 7.000))
            p.addLine(to: pt(15.000, 7.000))
        case "mic":
            p.move(to: pt(12.000, 19.000))
            p.addLine(to: pt(12.000, 22.000))
            p.move(to: pt(19.000, 10.000))
            p.addLine(to: pt(19.000, 12.000))
            p.addCurve(to: pt(12.000, 19.000), control1: pt(19.000, 15.866), control2: pt(15.866, 19.000))
            p.addCurve(to: pt(5.000, 12.000), control1: pt(8.134, 19.000), control2: pt(5.000, 15.866))
            p.addLine(to: pt(5.000, 10.000))
            p.addRoundedRect(in: CGRect(x: ox + 9.000 * s, y: oy + 2.000 * s, width: 6.000 * s, height: 13.000 * s), cornerSize: CGSize(width: 3.000 * s, height: 3.000 * s))
        case "mic-off":
            p.move(to: pt(12.000, 19.000))
            p.addLine(to: pt(12.000, 22.000))
            p.move(to: pt(15.000, 9.340))
            p.addLine(to: pt(15.000, 5.000))
            p.addCurve(to: pt(12.684, 2.097), control1: pt(14.992, 3.613), control2: pt(14.034, 2.413))
            p.addCurve(to: pt(9.320, 3.670), control1: pt(11.334, 1.781), control2: pt(9.943, 2.431))
            p.move(to: pt(16.950, 16.950))
            p.addCurve(to: pt(9.321, 18.468), control1: pt(14.948, 18.952), control2: pt(11.937, 19.551))
            p.addCurve(to: pt(5.000, 12.000), control1: pt(6.705, 17.384), control2: pt(5.000, 14.831))
            p.addLine(to: pt(5.000, 10.000))
            p.move(to: pt(18.890, 13.230))
            p.addCurve(to: pt(19.000, 12.000), control1: pt(18.963, 12.824), control2: pt(19.000, 12.412))
            p.addLine(to: pt(19.000, 10.000))
            p.move(to: pt(2.000, 2.000))
            p.addLine(to: pt(22.000, 22.000))
            p.move(to: pt(9.000, 9.000))
            p.addLine(to: pt(9.000, 12.000))
            p.addCurve(to: pt(10.852, 14.769), control1: pt(9.001, 13.213), control2: pt(9.732, 14.305))
            p.addCurve(to: pt(14.120, 14.120), control1: pt(11.973, 15.233), control2: pt(13.262, 14.977))
        case "minus":
            p.move(to: pt(5.000, 12.000))
            p.addLine(to: pt(19.000, 12.000))
        case "monitor-off":
            p.move(to: pt(12.000, 17.000))
            p.addLine(to: pt(12.000, 21.000))
            p.move(to: pt(17.000, 17.000))
            p.addLine(to: pt(4.000, 17.000))
            p.addCurve(to: pt(2.000, 15.000), control1: pt(2.895, 17.000), control2: pt(2.000, 16.105))
            p.addLine(to: pt(2.000, 5.000))
            p.addCurve(to: pt(3.184, 3.174), control1: pt(2.000, 4.211), control2: pt(2.464, 3.496))
            p.move(to: pt(2.000, 2.000))
            p.addLine(to: pt(22.000, 22.000))
            p.move(to: pt(8.000, 21.000))
            p.addLine(to: pt(16.000, 21.000))
            p.move(to: pt(8.656, 3.000))
            p.addLine(to: pt(20.000, 3.000))
            p.addCurve(to: pt(22.000, 5.000), control1: pt(21.105, 3.000), control2: pt(22.000, 3.895))
            p.addLine(to: pt(22.000, 15.000))
            p.addCurve(to: pt(21.707, 16.042), control1: pt(22.000, 15.368), control2: pt(21.899, 15.728))
        case "monitor-up":
            p.move(to: pt(9.000, 10.000))
            p.addLine(to: pt(12.000, 7.000))
            p.addLine(to: pt(15.000, 10.000))
            p.move(to: pt(12.000, 13.000))
            p.addLine(to: pt(12.000, 7.000))
            p.addRoundedRect(in: CGRect(x: ox + 2.000 * s, y: oy + 3.000 * s, width: 20.000 * s, height: 14.000 * s), cornerSize: CGSize(width: 2.000 * s, height: 2.000 * s))
            p.move(to: pt(12.000, 17.000))
            p.addLine(to: pt(12.000, 21.000))
            p.move(to: pt(8.000, 21.000))
            p.addLine(to: pt(16.000, 21.000))
        case "mouse-pointer-2":
            p.move(to: pt(13.970, 15.760))
            p.addCurve(to: pt(15.770, 13.960), control1: pt(14.273, 14.923), control2: pt(14.933, 14.263))
            p.addLine(to: pt(21.480, 11.880))
            p.addCurve(to: pt(21.996, 10.949), control1: pt(21.817, 11.695), control2: pt(22.017, 11.332))
            p.addCurve(to: pt(21.380, 10.080), control1: pt(21.975, 10.565), control2: pt(21.735, 10.227))
            p.addLine(to: pt(4.380, 3.080))
            p.addCurve(to: pt(3.301, 3.301), control1: pt(4.009, 2.931), control2: pt(3.584, 3.018))
            p.addCurve(to: pt(3.080, 4.380), control1: pt(3.018, 3.584), control2: pt(2.931, 4.009))
            p.addLine(to: pt(10.080, 21.380))
            p.addCurve(to: pt(11.024, 21.993), control1: pt(10.239, 21.759), control2: pt(10.613, 22.002))
            p.addCurve(to: pt(11.940, 21.340), control1: pt(11.434, 21.984), control2: pt(11.798, 21.725))
            p.closeSubpath()
        case "move-up-right":
            p.move(to: pt(13.000, 5.000))
            p.addLine(to: pt(19.000, 5.000))
            p.addLine(to: pt(19.000, 11.000))
            p.move(to: pt(19.000, 5.000))
            p.addLine(to: pt(5.000, 19.000))
        case "paperclip":
            p.move(to: pt(16.000, 6.000))
            p.addLine(to: pt(7.586, 14.586))
            p.addCurve(to: pt(7.586, 17.415), control1: pt(6.805, 15.367), control2: pt(6.805, 16.634))
            p.addCurve(to: pt(10.415, 17.415), control1: pt(8.367, 18.196), control2: pt(9.634, 18.196))
            p.addLine(to: pt(18.829, 8.829))
            p.addCurve(to: pt(18.829, 3.172), control1: pt(20.391, 7.267), control2: pt(20.391, 4.734))
            p.addCurve(to: pt(13.172, 3.172), control1: pt(17.267, 1.610), control2: pt(14.734, 1.610))
            p.addLine(to: pt(4.793, 11.723))
            p.addCurve(to: pt(3.201, 17.537), control1: pt(3.257, 13.235), control2: pt(2.649, 15.454))
            p.addCurve(to: pt(7.464, 21.800), control1: pt(3.753, 19.621), control2: pt(5.380, 21.248))
            p.addCurve(to: pt(13.278, 20.208), control1: pt(9.547, 22.352), control2: pt(11.766, 21.744))
            p.addLine(to: pt(21.657, 11.657))
        case "pause":
            p.addRoundedRect(in: CGRect(x: ox + 14.000 * s, y: oy + 3.000 * s, width: 5.000 * s, height: 18.000 * s), cornerSize: CGSize(width: 1.000 * s, height: 1.000 * s))
            p.addRoundedRect(in: CGRect(x: ox + 5.000 * s, y: oy + 3.000 * s, width: 5.000 * s, height: 18.000 * s), cornerSize: CGSize(width: 1.000 * s, height: 1.000 * s))
        case "pencil":
            p.move(to: pt(21.174, 6.812))
            p.addCurve(to: pt(21.174, 2.826), control1: pt(22.275, 5.711), control2: pt(22.275, 3.926))
            p.addCurve(to: pt(17.188, 2.825), control1: pt(20.074, 1.725), control2: pt(18.289, 1.724))
            p.addLine(to: pt(3.842, 16.174))
            p.addCurve(to: pt(3.342, 17.004), control1: pt(3.610, 16.406), control2: pt(3.438, 16.691))
            p.addLine(to: pt(2.021, 21.356))
            p.addCurve(to: pt(2.147, 21.853), control1: pt(1.968, 21.532), control2: pt(2.017, 21.723))
            p.addCurve(to: pt(2.644, 21.978), control1: pt(2.277, 21.983), control2: pt(2.468, 22.031))
            p.addLine(to: pt(6.997, 20.658))
            p.addCurve(to: pt(7.827, 20.161), control1: pt(7.310, 20.563), control2: pt(7.595, 20.392))
            p.closeSubpath()
            p.move(to: pt(15.000, 5.000))
            p.addLine(to: pt(19.000, 9.000))
        case "phone":
            p.move(to: pt(13.832, 16.568))
            p.addCurve(to: pt(15.045, 16.265), control1: pt(14.257, 16.763), control2: pt(14.761, 16.637))
            p.addLine(to: pt(15.400, 15.800))
            p.addCurve(to: pt(17.000, 15.000), control1: pt(15.778, 15.296), control2: pt(16.370, 15.000))
            p.addLine(to: pt(20.000, 15.000))
            p.addCurve(to: pt(22.000, 17.000), control1: pt(21.105, 15.000), control2: pt(22.000, 15.895))
            p.addLine(to: pt(22.000, 20.000))
            p.addCurve(to: pt(20.000, 22.000), control1: pt(22.000, 21.105), control2: pt(21.105, 22.000))
            p.addCurve(to: pt(2.000, 4.000), control1: pt(10.059, 22.000), control2: pt(2.000, 13.941))
            p.addCurve(to: pt(4.000, 2.000), control1: pt(2.000, 2.895), control2: pt(2.895, 2.000))
            p.addLine(to: pt(7.000, 2.000))
            p.addCurve(to: pt(9.000, 4.000), control1: pt(8.105, 2.000), control2: pt(9.000, 2.895))
            p.addLine(to: pt(9.000, 7.000))
            p.addCurve(to: pt(8.200, 8.600), control1: pt(9.000, 7.630), control2: pt(8.704, 8.222))
            p.addLine(to: pt(7.732, 8.951))
            p.addCurve(to: pt(7.440, 10.184), control1: pt(7.353, 9.240), control2: pt(7.231, 9.756))
            p.addCurve(to: pt(13.832, 16.568), control1: pt(8.807, 12.960), control2: pt(11.054, 15.205))
        case "phone-off":
            p.move(to: pt(10.100, 13.900))
            p.addCurve(to: pt(13.832, 16.568), control1: pt(11.189, 14.988), control2: pt(12.450, 15.890))
            p.addCurve(to: pt(15.045, 16.265), control1: pt(14.257, 16.763), control2: pt(14.761, 16.637))
            p.addLine(to: pt(15.400, 15.800))
            p.addCurve(to: pt(17.000, 15.000), control1: pt(15.778, 15.296), control2: pt(16.370, 15.000))
            p.addLine(to: pt(20.000, 15.000))
            p.addCurve(to: pt(22.000, 17.000), control1: pt(21.105, 15.000), control2: pt(22.000, 15.895))
            p.addLine(to: pt(22.000, 20.000))
            p.addCurve(to: pt(20.000, 22.000), control1: pt(22.000, 21.105), control2: pt(21.105, 22.000))
            p.addCurve(to: pt(7.272, 16.728), control1: pt(15.226, 22.000), control2: pt(10.648, 20.104))
            p.move(to: pt(22.000, 2.000))
            p.addLine(to: pt(2.000, 22.000))
            p.move(to: pt(4.760, 13.582))
            p.addCurve(to: pt(2.000, 4.000), control1: pt(2.956, 10.712), control2: pt(1.999, 7.390))
            p.addCurve(to: pt(4.000, 2.000), control1: pt(2.000, 2.895), control2: pt(2.895, 2.000))
            p.addLine(to: pt(7.000, 2.000))
            p.addCurve(to: pt(9.000, 4.000), control1: pt(8.105, 2.000), control2: pt(9.000, 2.895))
            p.addLine(to: pt(9.000, 7.000))
            p.addCurve(to: pt(8.200, 8.600), control1: pt(9.000, 7.630), control2: pt(8.704, 8.222))
            p.addLine(to: pt(7.732, 8.951))
            p.addCurve(to: pt(7.440, 10.184), control1: pt(7.353, 9.240), control2: pt(7.231, 9.756))
            p.addCurve(to: pt(7.684, 10.657), control1: pt(7.518, 10.343), control2: pt(7.600, 10.501))
        case "picture-in-picture-2":
            p.move(to: pt(21.000, 9.000))
            p.addLine(to: pt(21.000, 6.000))
            p.addCurve(to: pt(19.000, 4.000), control1: pt(21.000, 4.895), control2: pt(20.105, 4.000))
            p.addLine(to: pt(4.000, 4.000))
            p.addCurve(to: pt(2.000, 6.000), control1: pt(2.895, 4.000), control2: pt(2.000, 4.895))
            p.addLine(to: pt(2.000, 16.000))
            p.addCurve(to: pt(4.000, 18.000), control1: pt(2.000, 17.100), control2: pt(2.900, 18.000))
            p.addLine(to: pt(8.000, 18.000))
            p.addRoundedRect(in: CGRect(x: ox + 12.000 * s, y: oy + 13.000 * s, width: 10.000 * s, height: 7.000 * s), cornerSize: CGSize(width: 2.000 * s, height: 2.000 * s))
        case "pin":
            p.move(to: pt(12.000, 17.000))
            p.addLine(to: pt(12.000, 22.000))
            p.move(to: pt(9.000, 10.760))
            p.addCurve(to: pt(7.890, 12.550), control1: pt(9.000, 11.519), control2: pt(8.570, 12.212))
            p.addLine(to: pt(6.110, 13.450))
            p.addCurve(to: pt(5.000, 15.240), control1: pt(5.430, 13.788), control2: pt(5.000, 14.481))
            p.addLine(to: pt(5.000, 16.000))
            p.addCurve(to: pt(6.000, 17.000), control1: pt(5.000, 16.552), control2: pt(5.448, 17.000))
            p.addLine(to: pt(18.000, 17.000))
            p.addCurve(to: pt(19.000, 16.000), control1: pt(18.552, 17.000), control2: pt(19.000, 16.552))
            p.addLine(to: pt(19.000, 15.240))
            p.addCurve(to: pt(17.890, 13.450), control1: pt(19.000, 14.481), control2: pt(18.570, 13.788))
            p.addLine(to: pt(16.110, 12.550))
            p.addCurve(to: pt(15.000, 10.760), control1: pt(15.430, 12.212), control2: pt(15.000, 11.519))
            p.addLine(to: pt(15.000, 7.000))
            p.addCurve(to: pt(16.000, 6.000), control1: pt(15.000, 6.448), control2: pt(15.448, 6.000))
            p.addCurve(to: pt(18.000, 4.000), control1: pt(17.105, 6.000), control2: pt(18.000, 5.105))
            p.addCurve(to: pt(16.000, 2.000), control1: pt(18.000, 2.895), control2: pt(17.105, 2.000))
            p.addLine(to: pt(8.000, 2.000))
            p.addCurve(to: pt(6.000, 4.000), control1: pt(6.895, 2.000), control2: pt(6.000, 2.895))
            p.addCurve(to: pt(8.000, 6.000), control1: pt(6.000, 5.105), control2: pt(6.895, 6.000))
            p.addCurve(to: pt(9.000, 7.000), control1: pt(8.552, 6.000), control2: pt(9.000, 6.448))
            p.closeSubpath()
        case "pin-off":
            p.move(to: pt(12.000, 17.000))
            p.addLine(to: pt(12.000, 22.000))
            p.move(to: pt(15.000, 9.340))
            p.addLine(to: pt(15.000, 7.000))
            p.addCurve(to: pt(16.000, 6.000), control1: pt(15.000, 6.448), control2: pt(15.448, 6.000))
            p.addCurve(to: pt(18.000, 4.000), control1: pt(17.105, 6.000), control2: pt(18.000, 5.105))
            p.addCurve(to: pt(16.000, 2.000), control1: pt(18.000, 2.895), control2: pt(17.105, 2.000))
            p.addLine(to: pt(7.890, 2.000))
            p.move(to: pt(2.000, 2.000))
            p.addLine(to: pt(22.000, 22.000))
            p.move(to: pt(9.000, 9.000))
            p.addLine(to: pt(9.000, 10.760))
            p.addCurve(to: pt(7.890, 12.550), control1: pt(9.000, 11.519), control2: pt(8.570, 12.212))
            p.addLine(to: pt(6.110, 13.450))
            p.addCurve(to: pt(5.000, 15.240), control1: pt(5.430, 13.788), control2: pt(5.000, 14.481))
            p.addLine(to: pt(5.000, 16.000))
            p.addCurve(to: pt(6.000, 17.000), control1: pt(5.000, 16.552), control2: pt(5.448, 17.000))
            p.addLine(to: pt(17.000, 17.000))
        case "play":
            p.move(to: pt(5.000, 5.000))
            p.addCurve(to: pt(6.004, 3.265), control1: pt(5.000, 4.284), control2: pt(5.383, 3.622))
            p.addCurve(to: pt(8.008, 3.272), control1: pt(6.625, 2.908), control2: pt(7.389, 2.911))
            p.addLine(to: pt(20.005, 10.270))
            p.addCurve(to: pt(21.001, 11.998), control1: pt(20.621, 10.628), control2: pt(21.001, 11.286))
            p.addCurve(to: pt(20.008, 13.728), control1: pt(21.002, 12.710), control2: pt(20.624, 13.369))
            p.addLine(to: pt(8.008, 20.728))
            p.addCurve(to: pt(6.004, 20.735), control1: pt(7.389, 21.089), control2: pt(6.625, 21.092))
            p.addCurve(to: pt(5.000, 19.000), control1: pt(5.383, 20.378), control2: pt(5.000, 19.716))
            p.closeSubpath()
        case "plus":
            p.move(to: pt(5.000, 12.000))
            p.addLine(to: pt(19.000, 12.000))
            p.move(to: pt(12.000, 5.000))
            p.addLine(to: pt(12.000, 19.000))
        case "presentation":
            p.move(to: pt(2.000, 3.000))
            p.addLine(to: pt(22.000, 3.000))
            p.move(to: pt(21.000, 3.000))
            p.addLine(to: pt(21.000, 14.000))
            p.addCurve(to: pt(19.000, 16.000), control1: pt(21.000, 15.105), control2: pt(20.105, 16.000))
            p.addLine(to: pt(5.000, 16.000))
            p.addCurve(to: pt(3.000, 14.000), control1: pt(3.895, 16.000), control2: pt(3.000, 15.105))
            p.addLine(to: pt(3.000, 3.000))
            p.move(to: pt(7.000, 21.000))
            p.addLine(to: pt(12.000, 16.000))
            p.addLine(to: pt(17.000, 21.000))
        case "redo-2":
            p.move(to: pt(15.000, 14.000))
            p.addLine(to: pt(20.000, 9.000))
            p.addLine(to: pt(15.000, 4.000))
            p.move(to: pt(20.000, 9.000))
            p.addLine(to: pt(9.500, 9.000))
            p.addCurve(to: pt(4.000, 14.500), control1: pt(6.462, 9.000), control2: pt(4.000, 11.462))
            p.addCurve(to: pt(9.500, 20.000), control1: pt(4.000, 17.538), control2: pt(6.462, 20.000))
            p.addLine(to: pt(13.000, 20.000))
        case "refresh-cw":
            p.move(to: pt(3.000, 12.000))
            p.addCurve(to: pt(12.000, 3.000), control1: pt(3.000, 7.029), control2: pt(7.029, 3.000))
            p.addCurve(to: pt(18.740, 5.740), control1: pt(14.516, 3.009), control2: pt(16.931, 3.991))
            p.addLine(to: pt(21.000, 8.000))
            p.move(to: pt(21.000, 3.000))
            p.addLine(to: pt(21.000, 8.000))
            p.addLine(to: pt(16.000, 8.000))
            p.move(to: pt(21.000, 12.000))
            p.addCurve(to: pt(12.000, 21.000), control1: pt(21.000, 16.971), control2: pt(16.971, 21.000))
            p.addCurve(to: pt(5.260, 18.260), control1: pt(9.484, 20.991), control2: pt(7.069, 20.009))
            p.addLine(to: pt(3.000, 16.000))
            p.move(to: pt(8.000, 16.000))
            p.addLine(to: pt(3.000, 16.000))
            p.addLine(to: pt(3.000, 21.000))
        case "reply":
            p.move(to: pt(20.000, 18.000))
            p.addLine(to: pt(20.000, 16.000))
            p.addCurve(to: pt(16.000, 12.000), control1: pt(20.000, 13.791), control2: pt(18.209, 12.000))
            p.addLine(to: pt(4.000, 12.000))
            p.move(to: pt(9.000, 17.000))
            p.addLine(to: pt(4.000, 12.000))
            p.addLine(to: pt(9.000, 7.000))
        case "search":
            p.move(to: pt(21.000, 21.000))
            p.addLine(to: pt(16.660, 16.660))
            p.addEllipse(in: CGRect(x: ox + 3.000 * s, y: oy + 3.000 * s, width: 16.000 * s, height: 16.000 * s))
        case "send-to-back":
            p.addRoundedRect(in: CGRect(x: ox + 14.000 * s, y: oy + 14.000 * s, width: 8.000 * s, height: 8.000 * s), cornerSize: CGSize(width: 2.000 * s, height: 2.000 * s))
            p.addRoundedRect(in: CGRect(x: ox + 2.000 * s, y: oy + 2.000 * s, width: 8.000 * s, height: 8.000 * s), cornerSize: CGSize(width: 2.000 * s, height: 2.000 * s))
            p.move(to: pt(7.000, 14.000))
            p.addLine(to: pt(7.000, 15.000))
            p.addCurve(to: pt(9.000, 17.000), control1: pt(7.000, 16.105), control2: pt(7.895, 17.000))
            p.addLine(to: pt(10.000, 17.000))
            p.move(to: pt(14.000, 7.000))
            p.addLine(to: pt(15.000, 7.000))
            p.addCurve(to: pt(17.000, 9.000), control1: pt(16.105, 7.000), control2: pt(17.000, 7.895))
            p.addLine(to: pt(17.000, 10.000))
        case "settings":
            p.move(to: pt(9.671, 4.136))
            p.addCurve(to: pt(12.000, 2.017), control1: pt(9.785, 2.935), control2: pt(10.794, 2.017))
            p.addCurve(to: pt(14.330, 4.136), control1: pt(13.207, 2.017), control2: pt(14.216, 2.935))
            p.addCurve(to: pt(15.491, 5.957), control1: pt(14.397, 4.896), control2: pt(14.831, 5.575))
            p.addCurve(to: pt(17.649, 6.051), control1: pt(16.152, 6.338), control2: pt(16.957, 6.373))
            p.addCurve(to: pt(20.643, 7.011), control1: pt(18.745, 5.553), control2: pt(20.040, 5.969))
            p.addCurve(to: pt(19.979, 10.084), control1: pt(21.245, 8.054), control2: pt(20.958, 9.383))
            p.addCurve(to: pt(18.983, 11.999), control1: pt(19.355, 10.522), control2: pt(18.983, 11.237))
            p.addCurve(to: pt(19.979, 13.915), control1: pt(18.983, 12.762), control2: pt(19.355, 13.477))
            p.addCurve(to: pt(20.643, 16.988), control1: pt(20.958, 14.616), control2: pt(21.245, 15.945))
            p.addCurve(to: pt(17.649, 17.948), control1: pt(20.040, 18.030), control2: pt(18.745, 18.446))
            p.addCurve(to: pt(15.491, 18.042), control1: pt(16.957, 17.626), control2: pt(16.152, 17.661))
            p.addCurve(to: pt(14.330, 19.863), control1: pt(14.831, 18.424), control2: pt(14.397, 19.103))
            p.addCurve(to: pt(12.001, 21.982), control1: pt(14.216, 21.064), control2: pt(13.207, 21.982))
            p.addCurve(to: pt(9.671, 19.863), control1: pt(10.794, 21.982), control2: pt(9.785, 21.064))
            p.addCurve(to: pt(8.509, 18.042), control1: pt(9.604, 19.103), control2: pt(9.170, 18.423))
            p.addCurve(to: pt(6.351, 17.948), control1: pt(7.848, 17.660), control2: pt(7.043, 17.625))
            p.addCurve(to: pt(3.357, 16.988), control1: pt(5.255, 18.446), control2: pt(3.960, 18.030))
            p.addCurve(to: pt(4.021, 13.915), control1: pt(2.755, 15.945), control2: pt(3.042, 14.616))
            p.addCurve(to: pt(5.017, 11.999), control1: pt(4.645, 13.477), control2: pt(5.017, 12.762))
            p.addCurve(to: pt(4.021, 10.084), control1: pt(5.017, 11.237), control2: pt(4.645, 10.522))
            p.addCurve(to: pt(3.359, 7.013), control1: pt(3.044, 9.383), control2: pt(2.757, 8.054))
            p.addCurve(to: pt(6.350, 6.051), control1: pt(3.961, 5.971), control2: pt(5.254, 5.555))
            p.addCurve(to: pt(8.508, 5.957), control1: pt(7.042, 6.373), control2: pt(7.847, 6.338))
            p.addCurve(to: pt(9.669, 4.136), control1: pt(9.168, 5.575), control2: pt(9.602, 4.896))
            p.addEllipse(in: CGRect(x: ox + 9.000 * s, y: oy + 9.000 * s, width: 6.000 * s, height: 6.000 * s))
        case "share":
            p.move(to: pt(12.000, 2.000))
            p.addLine(to: pt(12.000, 15.000))
            p.move(to: pt(16.000, 6.000))
            p.addLine(to: pt(12.000, 2.000))
            p.addLine(to: pt(8.000, 6.000))
            p.move(to: pt(4.000, 12.000))
            p.addLine(to: pt(4.000, 20.000))
            p.addCurve(to: pt(6.000, 22.000), control1: pt(4.000, 21.105), control2: pt(4.895, 22.000))
            p.addLine(to: pt(18.000, 22.000))
            p.addCurve(to: pt(20.000, 20.000), control1: pt(19.105, 22.000), control2: pt(20.000, 21.105))
            p.addLine(to: pt(20.000, 12.000))
        case "share-2":
            p.addEllipse(in: CGRect(x: ox + 15.000 * s, y: oy + 2.000 * s, width: 6.000 * s, height: 6.000 * s))
            p.addEllipse(in: CGRect(x: ox + 3.000 * s, y: oy + 9.000 * s, width: 6.000 * s, height: 6.000 * s))
            p.addEllipse(in: CGRect(x: ox + 15.000 * s, y: oy + 16.000 * s, width: 6.000 * s, height: 6.000 * s))
            p.move(to: pt(8.590, 13.510))
            p.addLine(to: pt(15.420, 17.490))
            p.move(to: pt(15.410, 6.510))
            p.addLine(to: pt(8.590, 10.490))
        case "sliders-horizontal":
            p.move(to: pt(10.000, 5.000))
            p.addLine(to: pt(3.000, 5.000))
            p.move(to: pt(12.000, 19.000))
            p.addLine(to: pt(3.000, 19.000))
            p.move(to: pt(14.000, 3.000))
            p.addLine(to: pt(14.000, 7.000))
            p.move(to: pt(16.000, 17.000))
            p.addLine(to: pt(16.000, 21.000))
            p.move(to: pt(21.000, 12.000))
            p.addLine(to: pt(12.000, 12.000))
            p.move(to: pt(21.000, 19.000))
            p.addLine(to: pt(16.000, 19.000))
            p.move(to: pt(21.000, 5.000))
            p.addLine(to: pt(14.000, 5.000))
            p.move(to: pt(8.000, 10.000))
            p.addLine(to: pt(8.000, 14.000))
            p.move(to: pt(8.000, 12.000))
            p.addLine(to: pt(3.000, 12.000))
        case "smile":
            p.move(to: pt(15.000, 10.000))
            p.addLine(to: pt(15.000, 9.000))
            p.move(to: pt(16.472, 15.000))
            p.addCurve(to: pt(12.001, 16.999), control1: pt(15.334, 16.272), control2: pt(13.708, 16.999))
            p.addCurve(to: pt(7.529, 15.000), control1: pt(10.293, 16.999), control2: pt(8.667, 16.272))
            p.move(to: pt(9.000, 10.000))
            p.addLine(to: pt(9.000, 9.000))
            p.addEllipse(in: CGRect(x: ox + 2.000 * s, y: oy + 2.000 * s, width: 20.000 * s, height: 20.000 * s))
        case "smile-plus":
            p.move(to: pt(13.267, 2.080))
            p.addCurve(to: pt(3.023, 7.594), control1: pt(9.025, 1.538), control2: pt(4.907, 3.755))
            p.addCurve(to: pt(4.929, 19.071), control1: pt(1.139, 11.434), control2: pt(1.905, 16.046))
            p.addCurve(to: pt(16.406, 20.977), control1: pt(7.954, 22.095), control2: pt(12.566, 22.861))
            p.addCurve(to: pt(21.920, 10.733), control1: pt(20.245, 19.093), control2: pt(22.462, 14.975))
            p.move(to: pt(15.000, 10.000))
            p.addLine(to: pt(15.000, 9.000))
            p.move(to: pt(16.000, 5.000))
            p.addLine(to: pt(22.000, 5.000))
            p.move(to: pt(16.472, 15.000))
            p.addCurve(to: pt(12.001, 16.999), control1: pt(15.334, 16.272), control2: pt(13.708, 16.999))
            p.addCurve(to: pt(7.529, 15.000), control1: pt(10.293, 16.999), control2: pt(8.667, 16.272))
            p.move(to: pt(19.000, 2.000))
            p.addLine(to: pt(19.000, 8.000))
            p.move(to: pt(9.000, 10.000))
            p.addLine(to: pt(9.000, 9.000))
        case "sparkles":
            p.move(to: pt(11.017, 2.814))
            p.addCurve(to: pt(12.000, 1.998), control1: pt(11.105, 2.341), control2: pt(11.519, 1.998))
            p.addCurve(to: pt(12.983, 2.814), control1: pt(12.481, 1.998), control2: pt(12.895, 2.341))
            p.addLine(to: pt(14.034, 8.372))
            p.addCurve(to: pt(15.628, 9.966), control1: pt(14.187, 9.181), control2: pt(14.819, 9.813))
            p.addLine(to: pt(21.186, 11.017))
            p.addCurve(to: pt(22.002, 12.000), control1: pt(21.659, 11.105), control2: pt(22.002, 11.519))
            p.addCurve(to: pt(21.186, 12.983), control1: pt(22.002, 12.481), control2: pt(21.659, 12.895))
            p.addLine(to: pt(15.628, 14.034))
            p.addCurve(to: pt(14.034, 15.628), control1: pt(14.819, 14.187), control2: pt(14.187, 14.819))
            p.addLine(to: pt(12.983, 21.186))
            p.addCurve(to: pt(12.000, 22.002), control1: pt(12.895, 21.659), control2: pt(12.481, 22.002))
            p.addCurve(to: pt(11.017, 21.186), control1: pt(11.519, 22.002), control2: pt(11.105, 21.659))
            p.addLine(to: pt(9.966, 15.628))
            p.addCurve(to: pt(8.372, 14.034), control1: pt(9.813, 14.819), control2: pt(9.181, 14.187))
            p.addLine(to: pt(2.814, 12.983))
            p.addCurve(to: pt(1.998, 12.000), control1: pt(2.341, 12.895), control2: pt(1.998, 12.481))
            p.addCurve(to: pt(2.814, 11.017), control1: pt(1.998, 11.519), control2: pt(2.341, 11.105))
            p.addLine(to: pt(8.372, 9.966))
            p.addCurve(to: pt(9.966, 8.372), control1: pt(9.181, 9.813), control2: pt(9.813, 9.181))
            p.closeSubpath()
            p.move(to: pt(20.000, 2.000))
            p.addLine(to: pt(20.000, 6.000))
            p.move(to: pt(22.000, 4.000))
            p.addLine(to: pt(18.000, 4.000))
            p.addEllipse(in: CGRect(x: ox + 2.000 * s, y: oy + 18.000 * s, width: 4.000 * s, height: 4.000 * s))
        case "spline":
            p.addEllipse(in: CGRect(x: ox + 17.000 * s, y: oy + 3.000 * s, width: 4.000 * s, height: 4.000 * s))
            p.addEllipse(in: CGRect(x: ox + 3.000 * s, y: oy + 17.000 * s, width: 4.000 * s, height: 4.000 * s))
            p.move(to: pt(5.000, 17.000))
            p.addCurve(to: pt(17.000, 5.000), control1: pt(5.000, 10.373), control2: pt(10.373, 5.000))
        case "square":
            p.addRoundedRect(in: CGRect(x: ox + 3.000 * s, y: oy + 3.000 * s, width: 18.000 * s, height: 18.000 * s), cornerSize: CGSize(width: 2.000 * s, height: 2.000 * s))
        case "square-code":
            p.move(to: pt(10.000, 9.000))
            p.addLine(to: pt(7.000, 12.000))
            p.addLine(to: pt(10.000, 15.000))
            p.move(to: pt(14.000, 15.000))
            p.addLine(to: pt(17.000, 12.000))
            p.addLine(to: pt(14.000, 9.000))
            p.addRoundedRect(in: CGRect(x: ox + 3.000 * s, y: oy + 3.000 * s, width: 18.000 * s, height: 18.000 * s), cornerSize: CGSize(width: 2.000 * s, height: 2.000 * s))
        case "square-pen":
            p.move(to: pt(12.000, 3.000))
            p.addLine(to: pt(5.000, 3.000))
            p.addCurve(to: pt(3.000, 5.000), control1: pt(3.895, 3.000), control2: pt(3.000, 3.895))
            p.addLine(to: pt(3.000, 19.000))
            p.addCurve(to: pt(5.000, 21.000), control1: pt(3.000, 20.105), control2: pt(3.895, 21.000))
            p.addLine(to: pt(19.000, 21.000))
            p.addCurve(to: pt(21.000, 19.000), control1: pt(20.105, 21.000), control2: pt(21.000, 20.105))
            p.addLine(to: pt(21.000, 12.000))
            p.move(to: pt(18.375, 2.625))
            p.addCurve(to: pt(21.375, 2.625), control1: pt(19.203, 1.797), control2: pt(20.547, 1.797))
            p.addCurve(to: pt(21.375, 5.625), control1: pt(22.203, 3.453), control2: pt(22.203, 4.797))
            p.addLine(to: pt(12.362, 14.639))
            p.addCurve(to: pt(11.509, 15.144), control1: pt(12.125, 14.876), control2: pt(11.831, 15.050))
            p.addLine(to: pt(8.636, 15.984))
            p.addCurve(to: pt(8.142, 15.858), control1: pt(8.461, 16.035), control2: pt(8.272, 15.987))
            p.addCurve(to: pt(8.016, 15.364), control1: pt(8.013, 15.728), control2: pt(7.965, 15.539))
            p.addLine(to: pt(8.856, 12.491))
            p.addCurve(to: pt(9.362, 11.639), control1: pt(8.951, 12.169), control2: pt(9.125, 11.876))
            p.closeSubpath()
        case "strikethrough":
            p.move(to: pt(16.000, 4.000))
            p.addLine(to: pt(9.000, 4.000))
            p.addCurve(to: pt(6.549, 5.267), control1: pt(8.026, 3.999), control2: pt(7.112, 4.472))
            p.addCurve(to: pt(6.170, 8.000), control1: pt(5.987, 6.063), control2: pt(5.845, 7.082))
            p.move(to: pt(14.000, 12.000))
            p.addCurve(to: pt(18.000, 16.000), control1: pt(16.209, 12.000), control2: pt(18.000, 13.791))
            p.addCurve(to: pt(14.000, 20.000), control1: pt(18.000, 18.209), control2: pt(16.209, 20.000))
            p.addLine(to: pt(6.000, 20.000))
            p.move(to: pt(4.000, 12.000))
            p.addLine(to: pt(20.000, 12.000))
        case "table":
            p.move(to: pt(12.000, 3.000))
            p.addLine(to: pt(12.000, 21.000))
            p.addRoundedRect(in: CGRect(x: ox + 3.000 * s, y: oy + 3.000 * s, width: 18.000 * s, height: 18.000 * s), cornerSize: CGSize(width: 2.000 * s, height: 2.000 * s))
            p.move(to: pt(3.000, 9.000))
            p.addLine(to: pt(21.000, 9.000))
            p.move(to: pt(3.000, 15.000))
            p.addLine(to: pt(21.000, 15.000))
        case "text-quote":
            p.move(to: pt(17.000, 5.000))
            p.addLine(to: pt(3.000, 5.000))
            p.move(to: pt(21.000, 12.000))
            p.addLine(to: pt(8.000, 12.000))
            p.move(to: pt(21.000, 19.000))
            p.addLine(to: pt(8.000, 19.000))
            p.move(to: pt(3.000, 12.000))
            p.addLine(to: pt(3.000, 19.000))
        case "timer":
            p.move(to: pt(10.000, 2.000))
            p.addLine(to: pt(14.000, 2.000))
            p.move(to: pt(12.000, 14.000))
            p.addLine(to: pt(15.000, 11.000))
            p.addEllipse(in: CGRect(x: ox + 4.000 * s, y: oy + 6.000 * s, width: 16.000 * s, height: 16.000 * s))
        case "trash-2":
            p.move(to: pt(10.000, 11.000))
            p.addLine(to: pt(10.000, 17.000))
            p.move(to: pt(14.000, 11.000))
            p.addLine(to: pt(14.000, 17.000))
            p.move(to: pt(19.000, 6.000))
            p.addLine(to: pt(19.000, 20.000))
            p.addCurve(to: pt(17.000, 22.000), control1: pt(19.000, 21.105), control2: pt(18.105, 22.000))
            p.addLine(to: pt(7.000, 22.000))
            p.addCurve(to: pt(5.000, 20.000), control1: pt(5.895, 22.000), control2: pt(5.000, 21.105))
            p.addLine(to: pt(5.000, 6.000))
            p.move(to: pt(3.000, 6.000))
            p.addLine(to: pt(21.000, 6.000))
            p.move(to: pt(8.000, 6.000))
            p.addLine(to: pt(8.000, 4.000))
            p.addCurve(to: pt(10.000, 2.000), control1: pt(8.000, 2.895), control2: pt(8.895, 2.000))
            p.addLine(to: pt(14.000, 2.000))
            p.addCurve(to: pt(16.000, 4.000), control1: pt(15.105, 2.000), control2: pt(16.000, 2.895))
            p.addLine(to: pt(16.000, 6.000))
        case "type":
            p.move(to: pt(12.000, 4.000))
            p.addLine(to: pt(12.000, 20.000))
            p.move(to: pt(4.000, 7.000))
            p.addLine(to: pt(4.000, 5.000))
            p.addCurve(to: pt(5.000, 4.000), control1: pt(4.000, 4.448), control2: pt(4.448, 4.000))
            p.addLine(to: pt(19.000, 4.000))
            p.addCurve(to: pt(20.000, 5.000), control1: pt(19.552, 4.000), control2: pt(20.000, 4.448))
            p.addLine(to: pt(20.000, 7.000))
            p.move(to: pt(9.000, 20.000))
            p.addLine(to: pt(15.000, 20.000))
        case "underline":
            p.move(to: pt(6.000, 4.000))
            p.addLine(to: pt(6.000, 10.000))
            p.addCurve(to: pt(12.000, 16.000), control1: pt(6.000, 13.314), control2: pt(8.686, 16.000))
            p.addCurve(to: pt(18.000, 10.000), control1: pt(15.314, 16.000), control2: pt(18.000, 13.314))
            p.addLine(to: pt(18.000, 4.000))
            p.move(to: pt(4.000, 20.000))
            p.addLine(to: pt(20.000, 20.000))
        case "undo-2":
            p.move(to: pt(9.000, 14.000))
            p.addLine(to: pt(4.000, 9.000))
            p.addLine(to: pt(9.000, 4.000))
            p.move(to: pt(4.000, 9.000))
            p.addLine(to: pt(14.500, 9.000))
            p.addCurve(to: pt(20.000, 14.500), control1: pt(17.538, 9.000), control2: pt(20.000, 11.462))
            p.addCurve(to: pt(14.500, 20.000), control1: pt(20.000, 17.538), control2: pt(17.538, 20.000))
            p.addLine(to: pt(11.000, 20.000))
        case "ungroup":
            p.addRoundedRect(in: CGRect(x: ox + 11.000 * s, y: oy + 14.000 * s, width: 10.000 * s, height: 7.000 * s), cornerSize: CGSize(width: 2.000 * s, height: 2.000 * s))
            p.addRoundedRect(in: CGRect(x: ox + 3.000 * s, y: oy + 3.000 * s, width: 10.000 * s, height: 7.000 * s), cornerSize: CGSize(width: 2.000 * s, height: 2.000 * s))
        case "user":
            p.move(to: pt(19.000, 21.000))
            p.addLine(to: pt(19.000, 19.000))
            p.addCurve(to: pt(15.000, 15.000), control1: pt(19.000, 16.791), control2: pt(17.209, 15.000))
            p.addLine(to: pt(9.000, 15.000))
            p.addCurve(to: pt(5.000, 19.000), control1: pt(6.791, 15.000), control2: pt(5.000, 16.791))
            p.addLine(to: pt(5.000, 21.000))
            p.addEllipse(in: CGRect(x: ox + 8.000 * s, y: oy + 3.000 * s, width: 8.000 * s, height: 8.000 * s))
        case "user-plus":
            p.move(to: pt(16.000, 21.000))
            p.addLine(to: pt(16.000, 19.000))
            p.addCurve(to: pt(12.000, 15.000), control1: pt(16.000, 16.791), control2: pt(14.209, 15.000))
            p.addLine(to: pt(6.000, 15.000))
            p.addCurve(to: pt(2.000, 19.000), control1: pt(3.791, 15.000), control2: pt(2.000, 16.791))
            p.addLine(to: pt(2.000, 21.000))
            p.addEllipse(in: CGRect(x: ox + 5.000 * s, y: oy + 3.000 * s, width: 8.000 * s, height: 8.000 * s))
            p.move(to: pt(19.000, 8.000))
            p.addLine(to: pt(19.000, 14.000))
            p.move(to: pt(22.000, 11.000))
            p.addLine(to: pt(16.000, 11.000))
        case "users":
            p.move(to: pt(16.000, 21.000))
            p.addLine(to: pt(16.000, 19.000))
            p.addCurve(to: pt(12.000, 15.000), control1: pt(16.000, 16.791), control2: pt(14.209, 15.000))
            p.addLine(to: pt(6.000, 15.000))
            p.addCurve(to: pt(2.000, 19.000), control1: pt(3.791, 15.000), control2: pt(2.000, 16.791))
            p.addLine(to: pt(2.000, 21.000))
            p.move(to: pt(16.000, 3.128))
            p.addCurve(to: pt(18.996, 7.000), control1: pt(17.764, 3.585), control2: pt(18.996, 5.177))
            p.addCurve(to: pt(16.000, 10.872), control1: pt(18.996, 8.823), control2: pt(17.764, 10.415))
            p.move(to: pt(22.000, 21.000))
            p.addLine(to: pt(22.000, 19.000))
            p.addCurve(to: pt(19.000, 15.130), control1: pt(21.999, 17.177), control2: pt(20.765, 15.586))
            p.addEllipse(in: CGRect(x: ox + 5.000 * s, y: oy + 3.000 * s, width: 8.000 * s, height: 8.000 * s))
        case "video":
            p.move(to: pt(16.000, 13.000))
            p.addLine(to: pt(21.223, 16.482))
            p.addCurve(to: pt(21.736, 16.507), control1: pt(21.376, 16.584), control2: pt(21.574, 16.594))
            p.addCurve(to: pt(22.000, 16.066), control1: pt(21.898, 16.420), control2: pt(22.000, 16.250))
            p.addLine(to: pt(22.000, 7.870))
            p.addCurve(to: pt(21.749, 7.436), control1: pt(22.000, 7.691), control2: pt(21.904, 7.525))
            p.addCurve(to: pt(21.248, 7.438), control1: pt(21.594, 7.347), control2: pt(21.403, 7.348))
            p.addLine(to: pt(16.000, 10.500))
            p.addRoundedRect(in: CGRect(x: ox + 2.000 * s, y: oy + 6.000 * s, width: 14.000 * s, height: 12.000 * s), cornerSize: CGSize(width: 2.000 * s, height: 2.000 * s))
        case "video-off":
            p.move(to: pt(10.660, 6.000))
            p.addLine(to: pt(14.000, 6.000))
            p.addCurve(to: pt(16.000, 8.000), control1: pt(15.105, 6.000), control2: pt(16.000, 6.895))
            p.addLine(to: pt(16.000, 10.500))
            p.addLine(to: pt(21.248, 7.438))
            p.addCurve(to: pt(21.749, 7.436), control1: pt(21.403, 7.348), control2: pt(21.594, 7.347))
            p.addCurve(to: pt(22.000, 7.870), control1: pt(21.904, 7.525), control2: pt(22.000, 7.691))
            p.addLine(to: pt(22.000, 16.066))
            p.move(to: pt(16.000, 16.000))
            p.addCurve(to: pt(14.000, 18.000), control1: pt(16.000, 17.105), control2: pt(15.105, 18.000))
            p.addLine(to: pt(4.000, 18.000))
            p.addCurve(to: pt(2.000, 16.000), control1: pt(2.895, 18.000), control2: pt(2.000, 17.105))
            p.addLine(to: pt(2.000, 8.000))
            p.addCurve(to: pt(4.000, 6.000), control1: pt(2.000, 6.895), control2: pt(2.895, 6.000))
            p.addLine(to: pt(6.000, 6.000))
            p.move(to: pt(2.000, 2.000))
            p.addLine(to: pt(22.000, 22.000))
        case "volume-2":
            p.move(to: pt(11.000, 4.702))
            p.addCurve(to: pt(10.565, 4.052), control1: pt(11.000, 4.417), control2: pt(10.828, 4.161))
            p.addCurve(to: pt(9.797, 4.204), control1: pt(10.301, 3.943), control2: pt(9.999, 4.003))
            p.addLine(to: pt(6.413, 7.587))
            p.addCurve(to: pt(5.416, 8.000), control1: pt(6.149, 7.852), control2: pt(5.790, 8.001))
            p.addLine(to: pt(3.000, 8.000))
            p.addCurve(to: pt(2.000, 9.000), control1: pt(2.448, 8.000), control2: pt(2.000, 8.448))
            p.addLine(to: pt(2.000, 15.000))
            p.addCurve(to: pt(3.000, 16.000), control1: pt(2.000, 15.552), control2: pt(2.448, 16.000))
            p.addLine(to: pt(5.416, 16.000))
            p.addCurve(to: pt(6.413, 16.413), control1: pt(5.790, 15.999), control2: pt(6.149, 16.148))
            p.addLine(to: pt(9.796, 19.797))
            p.addCurve(to: pt(10.565, 19.950), control1: pt(9.998, 19.999), control2: pt(10.301, 20.060))
            p.addCurve(to: pt(11.000, 19.298), control1: pt(10.829, 19.841), control2: pt(11.000, 19.583))
            p.closeSubpath()
            p.move(to: pt(16.000, 9.000))
            p.addCurve(to: pt(16.000, 15.000), control1: pt(17.333, 10.778), control2: pt(17.333, 13.222))
            p.move(to: pt(19.364, 18.364))
            p.addCurve(to: pt(22.000, 12.000), control1: pt(21.052, 16.676), control2: pt(22.000, 14.387))
            p.addCurve(to: pt(19.364, 5.636), control1: pt(22.000, 9.613), control2: pt(21.052, 7.324))
        case "wand":
            p.move(to: pt(15.000, 4.000))
            p.addLine(to: pt(15.000, 2.000))
            p.move(to: pt(15.000, 16.000))
            p.addLine(to: pt(15.000, 14.000))
            p.move(to: pt(8.000, 9.000))
            p.addLine(to: pt(10.000, 9.000))
            p.move(to: pt(20.000, 9.000))
            p.addLine(to: pt(22.000, 9.000))
            p.move(to: pt(17.800, 11.800))
            p.addLine(to: pt(19.000, 13.000))
            p.move(to: pt(15.000, 9.000))
            p.addLine(to: pt(15.010, 9.000))
            p.move(to: pt(17.800, 6.200))
            p.addLine(to: pt(19.000, 5.000))
            p.move(to: pt(3.000, 21.000))
            p.addLine(to: pt(12.000, 12.000))
            p.move(to: pt(12.200, 6.200))
            p.addLine(to: pt(11.000, 5.000))
        case "wifi-off":
            p.move(to: pt(12.000, 20.000))
            p.addLine(to: pt(12.010, 20.000))
            p.move(to: pt(8.500, 16.429))
            p.addCurve(to: pt(15.500, 16.429), control1: pt(10.444, 14.523), control2: pt(13.556, 14.523))
            p.move(to: pt(5.000, 12.859))
            p.addCurve(to: pt(10.170, 10.169), control1: pt(6.418, 11.469), control2: pt(8.218, 10.532))
            p.move(to: pt(19.000, 12.859))
            p.addCurve(to: pt(16.993, 11.336), control1: pt(18.398, 12.269), control2: pt(17.724, 11.757))
            p.move(to: pt(2.000, 8.820))
            p.addCurve(to: pt(6.177, 6.177), control1: pt(3.237, 7.714), control2: pt(4.648, 6.821))
            p.move(to: pt(22.000, 8.820))
            p.addCurve(to: pt(10.712, 5.056), control1: pt(18.917, 6.063), control2: pt(14.833, 4.701))
            p.move(to: pt(2.000, 2.000))
            p.addLine(to: pt(22.000, 22.000))
        case "x":
            p.move(to: pt(18.000, 6.000))
            p.addLine(to: pt(6.000, 18.000))
            p.move(to: pt(6.000, 6.000))
            p.addLine(to: pt(18.000, 18.000))
        case "zoom-in":
            p.addEllipse(in: CGRect(x: ox + 3.000 * s, y: oy + 3.000 * s, width: 16.000 * s, height: 16.000 * s))
            p.move(to: pt(21.000, 21.000))
            p.addLine(to: pt(16.650, 16.650))
            p.move(to: pt(11.000, 8.000))
            p.addLine(to: pt(11.000, 14.000))
            p.move(to: pt(8.000, 11.000))
            p.addLine(to: pt(14.000, 11.000))
        case "zoom-out":
            p.addEllipse(in: CGRect(x: ox + 3.000 * s, y: oy + 3.000 * s, width: 16.000 * s, height: 16.000 * s))
            p.move(to: pt(21.000, 21.000))
            p.addLine(to: pt(16.650, 16.650))
            p.move(to: pt(8.000, 11.000))
            p.addLine(to: pt(14.000, 11.000))
        default:
            break
        }
        return p
    }
}

public struct ClarityIconView: View {
    public let icon: ClarityIcon
    public let size: CGFloat
    public let lineWidth: CGFloat

    public init(_ icon: ClarityIcon, size: CGFloat = 15, lineWidth: CGFloat = 1.75) {
        self.icon = icon
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        ClarityIconShape(icon)
            .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
    }
}
