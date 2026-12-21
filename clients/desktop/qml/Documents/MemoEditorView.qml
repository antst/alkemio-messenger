import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Native Clarity Memo Editor Canvas (`WP-COLLAB-1b`):
// - Floating formatting palette (zero second persistent bar, 8 px below header)
// - Flow segments backed by `QTextDocument` Flow Mirror with 1:1 UTF-16 offset sync
// - Remote collaborator carets positioned via `TextEdit.positionToRectangle`
// - Native table segments with horizontal scroll & editable cells
// - Slash menu (`/`), link popover (`Ctrl+K`), inline find bar (`Ctrl+F`)
Item {
    id: root

    property var docController: null
    property bool findBarVisible: false
    property bool linkPopoverVisible: false
    property bool slashMenuVisible: false
    property string slashFilter: ""
    property int activeSegmentIndex: 0
    property int activeSelectionStart: 0
    property int activeSelectionEnd: 0

    function openFind() {
        findBarVisible = true
        findInput.forceActiveFocus()
        findInput.selectAll()
    }

    function openLinkPopover() {
        if (!docController || !docController.editable) return
        linkPopoverVisible = true
        linkUrlInput.forceActiveFocus()
    }

    function toggleMarkOnSelection(markKind, href) {
        if (!docController || !docController.editable) return
        const s = Math.min(activeSelectionStart, activeSelectionEnd)
        const e = Math.max(activeSelectionStart, activeSelectionEnd)
        if (e <= s) return
        docController.toggleMark(activeSegmentIndex, -1, s, e, markKind, href || "")
    }

    function applyBlockStyleAtCaret(blockKind, level) {
        if (!docController || !docController.editable) return
        docController.applyBlockStyle(activeSegmentIndex, activeSelectionEnd, blockKind, level || 1)
    }

    function jumpToOffset(segmentIdx, offset) {
        if (segmentIdx === 0 && segmentRepeater.count > 0) {
            const segItem = segmentRepeater.itemAt(0)
            if (segItem && typeof segItem.focusOffset === "function") {
                segItem.focusOffset(offset)
            }
        }
    }

    Rectangle {
        anchors.fill: parent
        color: ClarityTokens.surfaceCanvas
    }

    // Inline Find bar (`Ctrl+F`)
    Rectangle {
        id: findBar
        visible: root.findBarVisible
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.topMargin: ClarityTokens.space_s8
        anchors.rightMargin: ClarityTokens.space_s16
        z: 40
        width: 310
        height: 40
        radius: ClarityTokens.radius_r10
        color: ClarityTokens.surfaceOverlay
        border.width: Clarity.hairline(Screen.devicePixelRatio)
        border.color: ClarityTokens.separator

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: ClarityTokens.space_s12
            anchors.rightMargin: ClarityTokens.space_s8
            spacing: ClarityTokens.space_s4

            TextField {
                id: findInput
                Layout.fillWidth: true
                placeholderText: ClarityStrings.memoFind
                color: ClarityTokens.textPrimary
                placeholderTextColor: ClarityTokens.textTertiary
                font.pixelSize: ClarityTokens.fontSize_bodySmall
                background: null
                onTextChanged: if (root.docController) root.docController.setFindQuery(text)
                Keys.onReturnPressed: {
                    if (root.docController) {
                        const pos = root.docController.findNext()
                        if (pos >= 0) root.jumpToOffset(0, pos)
                    }
                }
                Keys.onEscapePressed: root.findBarVisible = false
            }

            Text {
                visible: root.docController && root.docController.findQuery.length > 0
                text: root.docController && root.docController.findMatchCount > 0
                      ? ((root.docController.findCurrentIndex + 1) + "/" + root.docController.findMatchCount)
                      : "0/0"
                color: ClarityTokens.textTertiary
                font.pixelSize: ClarityTokens.fontSize_caption
            }

            ClarityButton {
                variant: "icon"
                implicitWidth: 26
                implicitHeight: 26
                iconSource: ClarityIcons.actionChevronUp
                accessibleLabel: ClarityStrings.mediaPrevious
                onClicked: {
                    if (root.docController) {
                        const pos = root.docController.findPrev()
                        if (pos >= 0) root.jumpToOffset(0, pos)
                    }
                }
            }

            ClarityButton {
                variant: "icon"
                implicitWidth: 26
                implicitHeight: 26
                iconSource: ClarityIcons.actionChevronDown
                accessibleLabel: ClarityStrings.mediaNext
                onClicked: {
                    if (root.docController) {
                        const pos = root.docController.findNext()
                        if (pos >= 0) root.jumpToOffset(0, pos)
                    }
                }
            }

            ClarityButton {
                variant: "icon"
                implicitWidth: 26
                implicitHeight: 26
                iconSource: ClarityIcons.actionClose
                accessibleLabel: ClarityStrings.inspectorClose
                onClicked: root.findBarVisible = false
            }
        }
    }

    // Floating Formatting Palette (Clarity single-bar rule: 8 px below header, centered, scrollable on narrow windows)
    ClarityCard {
        id: formattingPalette
        objectName: "memoFormattingPalette"
        visible: root.docController && root.docController.editable
        anchors.top: parent.top
        anchors.topMargin: ClarityTokens.space_s8
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(parent.width - ClarityTokens.space_s24, paletteRow.implicitWidth + ClarityTokens.space_s16)
        height: 44
        surfaceColor: ClarityTokens.surfaceOverlay
        cornerRadius: ClarityTokens.radius_r14
        elevation: 1
        z: 30

        Flickable {
            anchors.fill: parent
            anchors.leftMargin: ClarityTokens.space_s8
            anchors.rightMargin: ClarityTokens.space_s8
            contentWidth: paletteRow.implicitWidth
            contentHeight: height
            clip: true
            boundsBehavior: Flickable.StopAtBounds

            Row {
                id: paletteRow
                anchors.verticalCenter: parent.verticalCenter
                spacing: ClarityTokens.space_s2

                ClarityButton {
                    variant: "ghost"
                    implicitHeight: 32
                    iconSource: ClarityIcons.memoHeading
                    text: ClarityStrings.memoStyleText
                    onClicked: styleMenu.popup()
                    Menu {
                        id: styleMenu
                        MenuItem { text: ClarityStrings.memoStyleText; onTriggered: root.applyBlockStyleAtCaret("paragraph", 0) }
                        MenuItem { text: ClarityStrings.format(ClarityStrings.memoStyleHeading, { level: 1 }); onTriggered: root.applyBlockStyleAtCaret("heading", 1) }
                        MenuItem { text: ClarityStrings.format(ClarityStrings.memoStyleHeading, { level: 2 }); onTriggered: root.applyBlockStyleAtCaret("heading", 2) }
                        MenuItem { text: ClarityStrings.format(ClarityStrings.memoStyleHeading, { level: 3 }); onTriggered: root.applyBlockStyleAtCaret("heading", 3) }
                        MenuItem { text: ClarityStrings.format(ClarityStrings.memoStyleHeading, { level: 4 }); onTriggered: root.applyBlockStyleAtCaret("heading", 4) }
                    }
                }

                Rectangle { width: 1; height: 18; anchors.verticalCenter: parent.verticalCenter; color: ClarityTokens.separator }

                ClarityButton { variant: "icon"; implicitWidth: 32; implicitHeight: 32; iconSource: ClarityIcons.memoBold; accessibleLabel: ClarityStrings.memoBold; onClicked: root.toggleMarkOnSelection("bold") }
                ClarityButton { variant: "icon"; implicitWidth: 32; implicitHeight: 32; iconSource: ClarityIcons.memoItalic; accessibleLabel: ClarityStrings.memoItalic; onClicked: root.toggleMarkOnSelection("italic") }
                ClarityButton { variant: "icon"; implicitWidth: 32; implicitHeight: 32; iconSource: ClarityIcons.memoUnderline; accessibleLabel: ClarityStrings.memoUnderline; onClicked: root.toggleMarkOnSelection("underline") }
                ClarityButton { variant: "icon"; implicitWidth: 32; implicitHeight: 32; iconSource: ClarityIcons.memoStrikethrough; accessibleLabel: ClarityStrings.memoStrikethrough; onClicked: root.toggleMarkOnSelection("strike") }
                ClarityButton { variant: "icon"; implicitWidth: 32; implicitHeight: 32; iconSource: ClarityIcons.memoCode; accessibleLabel: ClarityStrings.memoInlineCode; onClicked: root.toggleMarkOnSelection("code") }
                ClarityButton { variant: "icon"; implicitWidth: 32; implicitHeight: 32; iconSource: ClarityIcons.memoHighlight; accessibleLabel: ClarityStrings.memoHighlight; onClicked: root.toggleMarkOnSelection("highlight") }

                Rectangle { width: 1; height: 18; anchors.verticalCenter: parent.verticalCenter; color: ClarityTokens.separator }

                ClarityButton { variant: "icon"; implicitWidth: 32; implicitHeight: 32; iconSource: ClarityIcons.memoBulletList; accessibleLabel: ClarityStrings.memoBulletList; onClicked: root.applyBlockStyleAtCaret("bulletList", 0) }
                ClarityButton { variant: "icon"; implicitWidth: 32; implicitHeight: 32; iconSource: ClarityIcons.memoNumberedList; accessibleLabel: ClarityStrings.memoNumberedList; onClicked: root.applyBlockStyleAtCaret("orderedList", 0) }
                ClarityButton { variant: "icon"; implicitWidth: 32; implicitHeight: 32; iconSource: ClarityIcons.memoQuote; accessibleLabel: ClarityStrings.memoQuote; onClicked: root.applyBlockStyleAtCaret("blockquote", 0) }
                ClarityButton { variant: "icon"; implicitWidth: 32; implicitHeight: 32; iconSource: ClarityIcons.memoCodeBlock; accessibleLabel: ClarityStrings.memoCodeBlock; onClicked: root.applyBlockStyleAtCaret("codeBlock", 0) }
                ClarityButton { variant: "icon"; implicitWidth: 32; implicitHeight: 32; iconSource: ClarityIcons.memoDivider; accessibleLabel: ClarityStrings.memoDivider; onClicked: if (root.docController) root.docController.insertDivider(root.activeSegmentIndex, root.activeSelectionEnd) }

                Rectangle { width: 1; height: 18; anchors.verticalCenter: parent.verticalCenter; color: ClarityTokens.separator }

                ClarityButton { variant: "icon"; implicitWidth: 32; implicitHeight: 32; iconSource: ClarityIcons.messageLink; accessibleLabel: ClarityStrings.memoLink; onClicked: root.openLinkPopover() }
                ClarityButton { variant: "icon"; implicitWidth: 32; implicitHeight: 32; iconSource: ClarityIcons.memoTable; accessibleLabel: ClarityStrings.memoTable; onClicked: if (root.docController) root.docController.insertTable(3, 3) }

                Rectangle { width: 1; height: 18; anchors.verticalCenter: parent.verticalCenter; color: ClarityTokens.separator }

                ClarityButton {
                    variant: "icon"
                    implicitWidth: 32
                    implicitHeight: 32
                    iconSource: ClarityIcons.memoUndo
                    accessibleLabel: ClarityStrings.docUndo
                    enabled: root.docController && root.docController.canUndo
                    onClicked: if (root.docController) root.docController.undo()
                }
                ClarityButton {
                    variant: "icon"
                    implicitWidth: 32
                    implicitHeight: 32
                    iconSource: ClarityIcons.memoRedo
                    accessibleLabel: ClarityStrings.docRedo
                    enabled: root.docController && root.docController.canRedo
                    onClicked: if (root.docController) root.docController.redo()
                }
            }
        }
    }

    // Link Popover (`Ctrl+K`)
    ClarityCard {
        visible: root.linkPopoverVisible
        anchors.top: formattingPalette.bottom
        anchors.topMargin: ClarityTokens.space_s8
        anchors.horizontalCenter: parent.horizontalCenter
        width: 340
        height: 48
        surfaceColor: ClarityTokens.surfaceOverlay
        cornerRadius: ClarityTokens.radius_r10
        elevation: 2
        z: 45

        RowLayout {
            anchors.fill: parent
            anchors.margins: ClarityTokens.space_s8
            spacing: ClarityTokens.space_s8

            TextField {
                id: linkUrlInput
                Layout.fillWidth: true
                placeholderText: ClarityStrings.memoLinkUrl
                color: ClarityTokens.textPrimary
                placeholderTextColor: ClarityTokens.textTertiary
                font.pixelSize: ClarityTokens.fontSize_bodySmall
                background: Rectangle {
                    radius: ClarityTokens.radius_r6
                    color: ClarityTokens.surfaceRaised
                }
                Keys.onReturnPressed: {
                    root.toggleMarkOnSelection("link", text)
                    text = ""
                    root.linkPopoverVisible = false
                }
                Keys.onEscapePressed: root.linkPopoverVisible = false
            }

            ClarityButton {
                variant: "primary"
                implicitHeight: 30
                text: ClarityStrings.memoLink
                onClicked: {
                    root.toggleMarkOnSelection("link", linkUrlInput.text)
                    linkUrlInput.text = ""
                    root.linkPopoverVisible = false
                }
            }
        }
    }

    // Slash Command Menu (`/`)
    ClarityCard {
        visible: root.slashMenuVisible && root.docController && root.docController.editable
        anchors.top: formattingPalette.bottom
        anchors.topMargin: ClarityTokens.space_s8
        anchors.horizontalCenter: parent.horizontalCenter
        width: 240
        height: slashCol.implicitHeight + ClarityTokens.space_s16
        surfaceColor: ClarityTokens.surfaceOverlay
        cornerRadius: ClarityTokens.radius_r10
        elevation: 2
        z: 45

        ColumnLayout {
            id: slashCol
            anchors.fill: parent
            anchors.margins: ClarityTokens.space_s8
            spacing: ClarityTokens.space_s2

            Text {
                text: ClarityStrings.memoSlashHint
                color: ClarityTokens.textTertiary
                font.pixelSize: ClarityTokens.fontSize_caption
            }

            Repeater {
                model: [
                    { label: ClarityStrings.format(ClarityStrings.memoStyleHeading, { level: 1 }), kind: "heading", level: 1 },
                    { label: ClarityStrings.format(ClarityStrings.memoStyleHeading, { level: 2 }), kind: "heading", level: 2 },
                    { label: ClarityStrings.memoBulletList, kind: "bulletList", level: 0 },
                    { label: ClarityStrings.memoNumberedList, kind: "orderedList", level: 0 },
                    { label: ClarityStrings.memoQuote, kind: "blockquote", level: 0 },
                    { label: ClarityStrings.memoCodeBlock, kind: "codeBlock", level: 0 },
                    { label: ClarityStrings.memoDivider, kind: "divider", level: 0 },
                    { label: ClarityStrings.memoTable, kind: "table", level: 0 }
                ]
                delegate: ClarityButton {
                    required property var modelData
                    Layout.fillWidth: true
                    variant: "ghost"
                    implicitHeight: 30
                    text: modelData.label
                    onClicked: {
                        root.slashMenuVisible = false
                        if (!root.docController) return
                        if (modelData.kind === "table") {
                            root.docController.insertTable(3, 3)
                        } else if (modelData.kind === "divider") {
                            root.docController.insertDivider(root.activeSegmentIndex, root.activeSelectionEnd)
                        } else {
                            root.applyBlockStyleAtCaret(modelData.kind, modelData.level)
                        }
                    }
                }
            }
        }
    }

    // Main Scrollable Memo Column (centered 680 px measure)
    ScrollView {
        id: memoScroll
        anchors.fill: parent
        anchors.topMargin: (formattingPalette.visible ? 60 : ClarityTokens.space_s16)
        clip: true
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

        Item {
            width: memoScroll.availableWidth
            implicitHeight: Math.max(memoScroll.availableHeight, contentColumn.implicitHeight + 96)

            ColumnLayout {
                id: contentColumn
                anchors.top: parent.top
                anchors.topMargin: ClarityTokens.space_s16
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(ClarityTokens.layout_textMeasure, Math.max(240, parent.width - 64))
                spacing: ClarityTokens.space_s16

                Repeater {
                    id: segmentRepeater
                    model: root.docController ? root.docController.segments : []

                    delegate: Item {
                        id: segDelegate
                        required property int index
                        required property var modelData

                        Layout.fillWidth: true
                        implicitHeight: modelData.kind === "table" ? tableWrap.implicitHeight : flowWrap.implicitHeight

                        function focusOffset(offset) {
                            if (modelData.kind === "flow") {
                                flowEdit.forceActiveFocus()
                                flowEdit.cursorPosition = Math.max(0, Math.min(offset, flowEdit.length))
                            }
                        }

                        // ---- Flow Segment (`QTextDocument` Flow Mirror) ----
                        Item {
                            id: flowWrap
                            visible: segDelegate.modelData.kind === "flow"
                            width: parent.width
                            implicitHeight: Math.max(120, flowEdit.implicitHeight + 16)

                            property bool syncingFromModel: false
                            property string lastSyncedText: ""

                            function syncFlowDocument() {
                                if (!root.docController || segDelegate.modelData.kind !== "flow") return
                                const savedPos = flowEdit.cursorPosition
                                const savedSelStart = flowEdit.selectionStart
                                const savedSelEnd = flowEdit.selectionEnd
                                syncingFromModel = true
                                root.docController.applyFlowToTextDocument(
                                    flowEdit.textDocument, segDelegate.index, ClarityTokens.dark)
                                lastSyncedText = flowEdit.getText(0, flowEdit.length)
                                const maxLen = flowEdit.length
                                if (savedSelEnd !== savedSelStart) {
                                    flowEdit.select(Math.min(savedSelStart, maxLen), Math.min(savedSelEnd, maxLen))
                                } else {
                                    flowEdit.cursorPosition = Math.min(savedPos, maxLen)
                                }
                                syncingFromModel = false
                            }

                            Component.onCompleted: syncFlowDocument()

                            Connections {
                                target: root.docController
                                function onSnapshotChanged() { flowWrap.syncFlowDocument() }
                            }
                            Connections {
                                target: ClarityTokens
                                function onDarkChanged() { flowWrap.syncFlowDocument() }
                            }

                            TextEdit {
                                id: flowEdit
                                objectName: "memoFlowEdit_" + segDelegate.index
                                width: parent.width
                                wrapMode: TextEdit.Wrap
                                selectByMouse: true
                                persistentSelection: true
                                readOnly: !root.docController || !root.docController.editable
                                color: ClarityTokens.textPrimary
                                selectionColor: ClarityTokens.surfaceSelected
                                selectedTextColor: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_docBody
                                Accessible.role: Accessible.EditableText
                                Accessible.name: root.docController ? root.docController.title : ClarityStrings.docKindMemo

                                onInputMethodComposingChanged: {
                                    if (root.docController) {
                                        root.docController.setComposing(inputMethodComposing)
                                    }
                                }

                                onCursorPositionChanged: {
                                    if (flowWrap.syncingFromModel) return
                                    root.activeSegmentIndex = segDelegate.index
                                    root.activeSelectionStart = selectionStart
                                    root.activeSelectionEnd = selectionEnd
                                    if (root.docController) {
                                        root.docController.updateSelection(
                                            activeFocus, segDelegate.index, -1, selectionStart, selectionEnd)
                                    }
                                }

                                onTextChanged: {
                                    if (flowWrap.syncingFromModel || inputMethodComposing || !root.docController || readOnly) {
                                        return
                                    }
                                    const current = flowEdit.getText(0, flowEdit.length)
                                    const prev = flowWrap.lastSyncedText
                                    if (current === prev) return

                                    // Compute minimal UTF-16 diff span to forward to Rust Flow Mirror.
                                    let prefix = 0
                                    const minLen = Math.min(prev.length, current.length)
                                    while (prefix < minLen && prev.charCodeAt(prefix) === current.charCodeAt(prefix)) {
                                        prefix++
                                    }
                                    let prevEnd = prev.length
                                    let currEnd = current.length
                                    while (prevEnd > prefix && currEnd > prefix &&
                                           prev.charCodeAt(prevEnd - 1) === current.charCodeAt(currEnd - 1)) {
                                        prevEnd--
                                        currEnd--
                                    }
                                    const inserted = current.slice(prefix, currEnd)
                                    if (inserted === "/") {
                                        root.slashMenuVisible = true
                                    } else if (root.slashMenuVisible && inserted.indexOf(" ") >= 0) {
                                        root.slashMenuVisible = false
                                    }
                                    flowWrap.lastSyncedText = current
                                    root.docController.replaceRange(
                                        segDelegate.index, -1, prefix, prevEnd, inserted)
                                }

                                Keys.onEscapePressed: {
                                    if (root.slashMenuVisible) {
                                        root.slashMenuVisible = false
                                    } else if (root.linkPopoverVisible) {
                                        root.linkPopoverVisible = false
                                    } else if (root.findBarVisible) {
                                        root.findBarVisible = false
                                    }
                                }
                            }

                            // Remote Collaborator Carets (2 px bar + color name pill)
                            Repeater {
                                model: root.docController ? root.docController.collaborators : []
                                delegate: Item {
                                    id: caretOverlay
                                    required property var modelData
                                    readonly property bool visibleInSegment:
                                        modelData.hasSelection &&
                                        modelData.head &&
                                        modelData.head.segment === segDelegate.index &&
                                        modelData.head.cell < 0
                                    visible: visibleInSegment
                                    readonly property rect caretRect: {
                                        if (!visibleInSegment) return Qt.rect(0, 0, 0, 0)
                                        // Depend on flow layout & revision so positionToRectangle updates after syncFlowDocument.
                                        const _rev = root.docController ? root.docController.revision : 0
                                        const _h = flowEdit.implicitHeight
                                        const _len = flowEdit.length
                                        if (_len <= 0 || _h <= 0 || _rev < 0) return Qt.rect(0, 0, 0, 0)
                                        return flowEdit.positionToRectangle(
                                            Math.max(0, Math.min(modelData.head.offset, _len)))
                                    }
                                    x: caretRect.x
                                    y: caretRect.y
                                    z: 20

                                    Rectangle {
                                        width: 2
                                        height: Math.max(18, caretOverlay.caretRect.height)
                                        color: caretOverlay.modelData.color || ClarityTokens.accent
                                    }

                                    Rectangle {
                                        y: -18
                                        radius: 3
                                        color: caretOverlay.modelData.color || ClarityTokens.accent
                                        implicitWidth: caretNameText.implicitWidth + 8
                                        implicitHeight: 17

                                        Text {
                                            id: caretNameText
                                            anchors.centerIn: parent
                                            text: caretOverlay.modelData.name || ""
                                            color: "#FFFFFF"
                                            font.pixelSize: 11
                                            font.weight: Font.DemiBold
                                        }
                                    }
                                }
                            }
                        }

                        // ---- Table Segment (native Clarity grid, horizontal scroll when wide) ----
                        Flickable {
                            id: tableWrap
                            visible: segDelegate.modelData.kind === "table"
                            width: parent.width
                            implicitHeight: visible ? tableFrame.implicitHeight + 4 : 0
                            contentWidth: Math.max(width, tableFrame.implicitWidth)
                            contentHeight: implicitHeight
                            clip: true
                            boundsBehavior: Flickable.StopAtBounds

                            readonly property var cellsList: (segDelegate.modelData.cells || [])
                            readonly property int colCount: {
                                let maxCol = 0
                                for (let i = 0; i < cellsList.length; ++i) {
                                    if (cellsList[i].column > maxCol) maxCol = cellsList[i].column
                                }
                                return Math.max(1, maxCol + 1)
                            }

                            Rectangle {
                                id: tableFrame
                                width: Math.max(tableWrap.width, tableWrap.colCount * 140)
                                implicitHeight: tableGrid.implicitHeight
                                radius: ClarityTokens.radius_r6
                                color: ClarityTokens.surfaceCanvas
                                border.width: 1
                                border.color: ClarityTokens.separator
                                clip: true

                                GridLayout {
                                    id: tableGrid
                                    anchors.fill: parent
                                    columns: tableWrap.colCount
                                    rowSpacing: 0
                                    columnSpacing: 0

                                    Repeater {
                                        model: tableWrap.cellsList
                                        delegate: Rectangle {
                                            id: cellBox
                                            required property int index
                                            required property var modelData
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 96
                                            implicitHeight: cellEdit.implicitHeight + 12
                                            color: modelData.header ? ClarityTokens.surfaceRaised : ClarityTokens.surfaceCanvas
                                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                                            border.color: ClarityTokens.separator

                                            TextEdit {
                                                id: cellEdit
                                                anchors.fill: parent
                                                anchors.leftMargin: 8
                                                anchors.rightMargin: 8
                                                anchors.topMargin: 6
                                                anchors.bottomMargin: 6
                                                wrapMode: TextEdit.Wrap
                                                selectByMouse: true
                                                readOnly: !root.docController || !root.docController.editable
                                                color: ClarityTokens.textPrimary
                                                font.pixelSize: ClarityTokens.fontSize_docBody
                                                font.weight: cellBox.modelData.header ? Font.DemiBold : Font.Normal
                                                text: (cellBox.modelData.flow && cellBox.modelData.flow.text) ? cellBox.modelData.flow.text : ""

                                                onEditingFinished: {
                                                    if (!root.docController || readOnly) return
                                                    const orig = (cellBox.modelData.flow && cellBox.modelData.flow.text) ? cellBox.modelData.flow.text : ""
                                                    if (text !== orig) {
                                                        root.docController.replaceRange(
                                                            segDelegate.index, cellBox.index, 0, orig.length, text)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
