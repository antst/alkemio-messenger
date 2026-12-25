import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Native Clarity Memo Editor Canvas (`WP-COLLAB-1b`):
// - Floating formatting palette (zero second persistent bar, 8 px below header)
// - Persistent Flow delegates backed by `QTextDocument` Flow Mirror with 1:1 UTF-16 offset sync
// - Crisp blockquote left bar + full-width padded code-block containers behind `TextEdit`
// - Remote collaborator carets positioned via `TextEdit.positionToRectangle`
// - Native table segments with horizontal scroll & persistent editable cells
// - Slash menu (`/`), link popover (`Ctrl+K`), inline find bar (`Ctrl+F`)
Item {
    id: root

    property var docController: null
    property bool findBarVisible: false
    property bool linkPopoverVisible: false
    property bool slashMenuVisible: false
    property int slashTriggerOffset: -1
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

    function stripSlashTriggerIfPresent() {
        if (!docController || slashTriggerOffset < 0) return
        const flowText = docController.flowTextForSegment(activeSegmentIndex, -1)
        if (slashTriggerOffset < flowText.length && flowText.charAt(slashTriggerOffset) === "/") {
            docController.applyTextEdit(activeSegmentIndex, -1, slashTriggerOffset, slashTriggerOffset + 1, "")
            activeSelectionStart = slashTriggerOffset
            activeSelectionEnd = slashTriggerOffset
        }
        slashTriggerOffset = -1
    }

    function jumpToOffset(segmentIdx, offset) {
        if (segmentIdx >= 0 && segmentIdx < segmentRepeater.count) {
            const segItem = segmentRepeater.itemAt(segmentIdx)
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
                color: ClarityTokens.textSecondary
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

    // Floating Formatting Palette (Clarity single-bar rule on desktop, adaptive compact/wrapping on docked panes so Undo/Redo never clip)
    ClarityCard {
        id: formattingPalette
        objectName: "memoFormattingPalette"
        readonly property bool compactMode: root.width < 680
        readonly property int btnSize: compactMode ? 24 : 32
        visible: root.docController && root.docController.editable
        anchors.top: parent.top
        anchors.topMargin: ClarityTokens.space_s8
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(parent.width - ClarityTokens.space_s16, compactMode ? 552 : 664)
        height: Math.max(40, paletteFlow.implicitHeight + ClarityTokens.space_s12)
        surfaceColor: ClarityTokens.surfaceOverlay
        cornerRadius: ClarityTokens.radius_r14
        elevation: 1
        z: 30

        Flow {
            id: paletteFlow
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.leftMargin: ClarityTokens.space_s8
            anchors.rightMargin: ClarityTokens.space_s8
            spacing: formattingPalette.compactMode ? 1 : ClarityTokens.space_s2

            ClarityButton {
                variant: "ghost"
                implicitHeight: formattingPalette.btnSize
                implicitWidth: formattingPalette.compactMode ? 58 : Math.max(76, contentItem.implicitWidth + ClarityTokens.space_s16)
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

            Item {
                width: formattingPalette.compactMode ? 5 : 9
                height: formattingPalette.btnSize
                Rectangle { anchors.centerIn: parent; width: 1; height: 16; color: ClarityTokens.separator }
            }

            ClarityButton { variant: "icon"; implicitWidth: formattingPalette.btnSize; implicitHeight: formattingPalette.btnSize; iconSource: ClarityIcons.memoBold; accessibleLabel: ClarityStrings.memoBold; onClicked: root.toggleMarkOnSelection("bold") }
            ClarityButton { variant: "icon"; implicitWidth: formattingPalette.btnSize; implicitHeight: formattingPalette.btnSize; iconSource: ClarityIcons.memoItalic; accessibleLabel: ClarityStrings.memoItalic; onClicked: root.toggleMarkOnSelection("italic") }
            ClarityButton { variant: "icon"; implicitWidth: formattingPalette.btnSize; implicitHeight: formattingPalette.btnSize; iconSource: ClarityIcons.memoUnderline; accessibleLabel: ClarityStrings.memoUnderline; onClicked: root.toggleMarkOnSelection("underline") }
            ClarityButton { variant: "icon"; implicitWidth: formattingPalette.btnSize; implicitHeight: formattingPalette.btnSize; iconSource: ClarityIcons.memoStrikethrough; accessibleLabel: ClarityStrings.memoStrikethrough; onClicked: root.toggleMarkOnSelection("strike") }
            ClarityButton { variant: "icon"; implicitWidth: formattingPalette.btnSize; implicitHeight: formattingPalette.btnSize; iconSource: ClarityIcons.memoCode; accessibleLabel: ClarityStrings.memoInlineCode; onClicked: root.toggleMarkOnSelection("code") }
            ClarityButton { variant: "icon"; implicitWidth: formattingPalette.btnSize; implicitHeight: formattingPalette.btnSize; iconSource: ClarityIcons.memoHighlight; accessibleLabel: ClarityStrings.memoHighlight; onClicked: root.toggleMarkOnSelection("highlight") }

            Item {
                width: formattingPalette.compactMode ? 5 : 9
                height: formattingPalette.btnSize
                Rectangle { anchors.centerIn: parent; width: 1; height: 16; color: ClarityTokens.separator }
            }

            ClarityButton { variant: "icon"; implicitWidth: formattingPalette.btnSize; implicitHeight: formattingPalette.btnSize; iconSource: ClarityIcons.memoBulletList; accessibleLabel: ClarityStrings.memoBulletList; onClicked: root.applyBlockStyleAtCaret("bulletList", 0) }
            ClarityButton { variant: "icon"; implicitWidth: formattingPalette.btnSize; implicitHeight: formattingPalette.btnSize; iconSource: ClarityIcons.memoNumberedList; accessibleLabel: ClarityStrings.memoNumberedList; onClicked: root.applyBlockStyleAtCaret("orderedList", 0) }
            ClarityButton { variant: "icon"; implicitWidth: formattingPalette.btnSize; implicitHeight: formattingPalette.btnSize; iconSource: ClarityIcons.memoQuote; accessibleLabel: ClarityStrings.memoQuote; onClicked: root.applyBlockStyleAtCaret("blockquote", 0) }
            ClarityButton { variant: "icon"; implicitWidth: formattingPalette.btnSize; implicitHeight: formattingPalette.btnSize; iconSource: ClarityIcons.memoCodeBlock; accessibleLabel: ClarityStrings.memoCodeBlock; onClicked: root.applyBlockStyleAtCaret("codeBlock", 0) }
            ClarityButton { variant: "icon"; implicitWidth: formattingPalette.btnSize; implicitHeight: formattingPalette.btnSize; iconSource: ClarityIcons.memoDivider; accessibleLabel: ClarityStrings.memoDivider; onClicked: if (root.docController) root.docController.insertDivider(root.activeSegmentIndex, root.activeSelectionEnd) }

            Item {
                width: formattingPalette.compactMode ? 5 : 9
                height: formattingPalette.btnSize
                Rectangle { anchors.centerIn: parent; width: 1; height: 16; color: ClarityTokens.separator }
            }

            ClarityButton { variant: "icon"; implicitWidth: formattingPalette.btnSize; implicitHeight: formattingPalette.btnSize; iconSource: ClarityIcons.messageLink; accessibleLabel: ClarityStrings.memoLink; onClicked: root.openLinkPopover() }
            ClarityButton { variant: "icon"; implicitWidth: formattingPalette.btnSize; implicitHeight: formattingPalette.btnSize; iconSource: ClarityIcons.memoTable; accessibleLabel: ClarityStrings.memoTable; onClicked: if (root.docController) root.docController.insertTable(3, 3) }

            Item {
                width: formattingPalette.compactMode ? 5 : 9
                height: formattingPalette.btnSize
                Rectangle { anchors.centerIn: parent; width: 1; height: 16; color: ClarityTokens.separator }
            }

            ClarityButton {
                objectName: "memoUndoBtn"
                variant: "icon"
                implicitWidth: formattingPalette.btnSize
                implicitHeight: formattingPalette.btnSize
                iconSource: ClarityIcons.memoUndo
                accessibleLabel: ClarityStrings.docUndo
                enabled: root.docController && root.docController.canUndo
                opacity: enabled ? 1.0 : 0.4
                onClicked: if (root.docController) root.docController.undo()
            }
            ClarityButton {
                objectName: "memoRedoBtn"
                variant: "icon"
                implicitWidth: formattingPalette.btnSize
                implicitHeight: formattingPalette.btnSize
                iconSource: ClarityIcons.memoRedo
                accessibleLabel: ClarityStrings.docRedo
                enabled: root.docController && root.docController.canRedo
                opacity: enabled ? 1.0 : 0.4
                onClicked: if (root.docController) root.docController.redo()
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

    // Slash Command Menu (`/`) — strips the triggering `/` before applying the chosen block/insert command.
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
                color: ClarityTokens.textSecondary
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
                        root.stripSlashTriggerIfPresent()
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
        anchors.topMargin: (formattingPalette.visible ? (formattingPalette.height + ClarityTokens.space_s16) : ClarityTokens.space_s16)
        clip: true
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

        Item {
            width: memoScroll.availableWidth
            implicitHeight: contentColumn.implicitHeight + 96

            ColumnLayout {
                id: contentColumn
                anchors.top: parent.top
                anchors.topMargin: ClarityTokens.space_s16
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(ClarityTokens.layout_textMeasure, Math.max(240, parent.width - 64))
                spacing: ClarityTokens.space_s16

                // Q2 + Q6: Driven by `segmentLayout` (structural signature only) so focused TextEdit
                // delegates survive every keystroke, formatting change, and remote update intact!
                Repeater {
                    id: segmentRepeater
                    model: root.docController ? root.docController.segmentLayout : []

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
                            implicitHeight: Math.max(120, flowEdit.implicitHeight + 24)

                            property bool syncingFromModel: false
                            property string lastSyncedText: ""
                            property var blockDecorations: []

                            function syncFlowDocument() {
                                if (!root.docController || segDelegate.modelData.kind !== "flow") return
                                const hadFocus = flowEdit.activeFocus
                                const prevText = root.docController.readRawFlowText(flowEdit.textDocument)
                                const savedPos = flowEdit.cursorPosition
                                const savedSelStart = flowEdit.selectionStart
                                const savedSelEnd = flowEdit.selectionEnd
                                syncingFromModel = true
                                root.docController.applyFlowToTextDocument(
                                    flowEdit.textDocument, segDelegate.index, ClarityTokens.dark)
                                const nextText = root.docController.readRawFlowText(flowEdit.textDocument)
                                lastSyncedText = nextText
                                blockDecorations = root.docController.decoratedBlocksForSegment(segDelegate.index)
                                const maxLen = flowEdit.length
                                if (savedSelEnd !== savedSelStart) {
                                    const mStart = (prevText === nextText)
                                        ? savedSelStart
                                        : root.docController.remapUtf16Offset(prevText, nextText, savedSelStart)
                                    const mEnd = (prevText === nextText)
                                        ? savedSelEnd
                                        : root.docController.remapUtf16Offset(prevText, nextText, savedSelEnd)
                                    flowEdit.select(Math.min(mStart, maxLen), Math.min(mEnd, maxLen))
                                } else {
                                    const mPos = (prevText === nextText)
                                        ? savedPos
                                        : root.docController.remapUtf16Offset(prevText, nextText, savedPos)
                                    flowEdit.cursorPosition = Math.min(mPos, maxLen)
                                }
                                if (hadFocus && !flowEdit.activeFocus) {
                                    flowEdit.forceActiveFocus()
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

                            // Crisp Block Decorations behind `flowEdit` (blockquote left bar + padded code-block box)
                            Repeater {
                                model: flowWrap.blockDecorations
                                delegate: Item {
                                    id: decoItem
                                    required property var modelData
                                    readonly property rect startRect: {
                                        const _rev = root.docController ? root.docController.revision : 0
                                        const _h = flowEdit.implicitHeight
                                        const _len = flowEdit.length
                                        if (_len <= 0 || _h <= 0 || _rev < 0) return Qt.rect(0, 0, 0, 0)
                                        return flowEdit.positionToRectangle(
                                            Math.max(0, Math.min(modelData.start, _len)))
                                    }
                                    readonly property rect endRect: {
                                        const _rev = root.docController ? root.docController.revision : 0
                                        const _h = flowEdit.implicitHeight
                                        const _len = flowEdit.length
                                        if (_len <= 0 || _h <= 0 || _rev < 0) return Qt.rect(0, 0, 0, 0)
                                        const target = Math.max(modelData.start, modelData.end)
                                        return flowEdit.positionToRectangle(
                                            Math.max(0, Math.min(target, _len)))
                                    }
                                    readonly property real blockTop: startRect.y
                                    readonly property real blockHeight: Math.max(
                                        startRect.height,
                                        (endRect.y + endRect.height) - startRect.y)
                                    visible: blockHeight > 0
                                    z: 1

                                    // Code block: full-width padded surfaceRaised rounded container
                                    Rectangle {
                                        visible: decoItem.modelData.kind === "codeBlock"
                                        x: 0
                                        y: decoItem.blockTop - 8
                                        width: flowWrap.width
                                        height: decoItem.blockHeight + 16
                                        radius: ClarityTokens.radius_r6
                                        color: ClarityTokens.surfaceRaised
                                        border.width: Clarity.hairline(Screen.devicePixelRatio)
                                        border.color: ClarityTokens.separator
                                    }

                                    // Blockquote: crisp 3 px left bar (Clarity textTertiary, matching timeline quote rule)
                                    Rectangle {
                                        visible: decoItem.modelData.kind === "blockquote"
                                        x: 2
                                        y: decoItem.blockTop + 2
                                        width: 3
                                        height: Math.max(18, decoItem.blockHeight - 4)
                                        radius: 2
                                        color: ClarityTokens.textTertiary
                                    }
                                }
                            }

                            TextEdit {
                                id: flowEdit
                                objectName: "memoFlowEdit_" + segDelegate.index
                                z: 10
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

                                ClaritySpellCheck {
                                    objectName: "memoFlowSpellCheck_" + segDelegate.index
                                    target: flowEdit
                                    enabled: !flowEdit.readOnly
                                    replaceHandler: function(start, end, replacement) {
                                        if (!root.docController || flowEdit.readOnly) return
                                        flowEdit.forceActiveFocus()
                                        if (root.docController.applyTextEdit(segDelegate.index, -1, start, end, replacement)) {
                                            const remapped = root.docController.lastRemappedCaret()
                                            const finalCaret = remapped >= 0 ? remapped : (start + replacement.length)
                                            flowEdit.cursorPosition = Math.min(finalCaret, flowEdit.length)
                                        }
                                    }
                                }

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

                                // Intercept structural keys & undo/redo so Rust CRDT handles them directly (Q4).
                                Keys.onPressed: (event) => {
                                    if (!root.docController || readOnly) return
                                    const ctrl = (event.modifiers & Qt.ControlModifier) !== 0
                                    const shift = (event.modifiers & Qt.ShiftModifier) !== 0

                                    // Intercept Ctrl+Z / Ctrl+Shift+Z / Ctrl+Y so Rust undo/redo runs instead of Qt's.
                                    if (ctrl && event.key === Qt.Key_Z) {
                                        event.accepted = true
                                        if (shift) root.docController.redo()
                                        else root.docController.undo()
                                        return
                                    }
                                    if (ctrl && event.key === Qt.Key_Y) {
                                        event.accepted = true
                                        root.docController.redo()
                                        return
                                    }

                                    // Enter -> Split / atomic Replace; Shift+Enter -> single atomic Replace("\u2028").
                                    if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                        event.accepted = true
                                        const lo = Math.min(selectionStart, selectionEnd)
                                        const hi = Math.max(selectionStart, selectionEnd)
                                        const payload = shift ? "\u2028" : "\n"
                                        if (root.docController.applyTextEdit(segDelegate.index, -1, lo, hi, payload)) {
                                            const remapped = root.docController.lastRemappedCaret()
                                            const finalCaret = remapped >= 0 ? remapped : (lo + 1)
                                            flowEdit.cursorPosition = Math.min(finalCaret, flowEdit.length)
                                        }
                                        return
                                    }
                                }

                                onTextChanged: {
                                    if (flowWrap.syncingFromModel || inputMethodComposing || !root.docController || readOnly) {
                                        return
                                    }
                                    const current = root.docController.readRawFlowText(flowEdit.textDocument)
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
                                        root.slashTriggerOffset = prefix
                                    } else if (root.slashMenuVisible && (inserted.indexOf(" ") >= 0 || inserted.length === 0)) {
                                        root.slashMenuVisible = false
                                        root.slashTriggerOffset = -1
                                    }
                                    const targetCaret = prefix + inserted.length
                                    const accepted = root.docController.applyTextEdit(
                                        segDelegate.index, -1, prefix, prevEnd, inserted)
                                    if (accepted) {
                                        const remapped = root.docController.lastRemappedCaret()
                                        const finalCaret = remapped >= 0 ? remapped : targetCaret
                                        flowEdit.cursorPosition = Math.min(finalCaret, flowEdit.length)
                                    }
                                }

                                Keys.onEscapePressed: {
                                    if (root.slashMenuVisible) {
                                        root.slashMenuVisible = false
                                        root.slashTriggerOffset = -1
                                    } else if (root.linkPopoverVisible) {
                                        root.linkPopoverVisible = false
                                    } else if (root.findBarVisible) {
                                        root.findBarVisible = false
                                    }
                                }
                            }

                            // Remote Collaborator Carets (2 px bar + color name pill, positioned cleanly without covering H1)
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
                                        const _rev = root.docController ? root.docController.revision : 0
                                        const _h = flowEdit.implicitHeight
                                        const _len = flowEdit.length
                                        if (_len <= 0 || _h <= 0 || _rev < 0) return Qt.rect(0, 0, 0, 0)
                                        return flowEdit.positionToRectangle(
                                            Math.max(0, Math.min(modelData.head.offset, _len)))
                                    }
                                    // Offset 1.5 px left of glyph edge so caret never collides with the first letter
                                    x: Math.max(0, caretRect.x - 1.5)
                                    y: caretRect.y
                                    z: 20

                                    readonly property color barColor: {
                                        const base = caretOverlay.modelData.color || ClarityTokens.accent
                                        return ClarityTokens.dark ? Qt.lighter(base, 1.55) : base
                                    }
                                    readonly property color pillColor: caretOverlay.modelData.color || ClarityTokens.accent

                                    Rectangle {
                                        width: 2
                                        height: Math.max(18, caretOverlay.caretRect.height)
                                        color: caretOverlay.barColor
                                    }

                                    Rectangle {
                                        // Place name pill above caret when room exists (H1 has 22 px bottom clearance),
                                        // otherwise tuck neatly below the line so it never clips or covers H1.
                                        y: caretOverlay.caretRect.y >= 22 ? -18 : (caretOverlay.caretRect.height + 2)
                                        radius: 3
                                        color: caretOverlay.pillColor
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

                        // ---- Table Segment (native Clarity grid, persistent cells, stripped trailing `\n` per Q7) ----
                        Flickable {
                            id: tableWrap
                            visible: segDelegate.modelData.kind === "table"
                            width: parent.width
                            implicitHeight: visible ? tableFrame.implicitHeight + 4 : 0
                            contentWidth: Math.max(width, tableFrame.implicitWidth)
                            contentHeight: implicitHeight
                            clip: true
                            boundsBehavior: Flickable.StopAtBounds

                            readonly property int colCount: Math.max(1, segDelegate.modelData.colCount || 1)
                            readonly property int cellCount: segDelegate.modelData.cellCount || 0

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
                                        model: tableWrap.cellCount
                                        delegate: Rectangle {
                                            id: cellBox
                                            required property int index
                                            readonly property bool isHeader:
                                                root.docController ? root.docController.tableCellHeader(segDelegate.index, cellBox.index) : false
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 96
                                            implicitHeight: cellEdit.implicitHeight + 12
                                            color: isHeader ? ClarityTokens.surfaceRaised : ClarityTokens.surfaceCanvas
                                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                                            border.color: ClarityTokens.separator

                                            TextEdit {
                                                id: cellEdit
                                                objectName: "memoTableCellEdit_" + segDelegate.index + "_" + cellBox.index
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
                                                font.weight: cellBox.isHeader ? Font.DemiBold : Font.Normal

                                                ClaritySpellCheck {
                                                    objectName: "memoCellSpellCheck_" + segDelegate.index + "_" + cellBox.index
                                                    target: cellEdit
                                                    enabled: !cellEdit.readOnly
                                                    replaceHandler: function(start, end, replacement) {
                                                        if (!root.docController || cellEdit.readOnly) return
                                                        cellEdit.forceActiveFocus()
                                                        cellEdit.cellHasPendingEdit = true
                                                        const accepted = root.docController.applyTextEdit(
                                                            segDelegate.index, cellBox.index, start, end, replacement)
                                                        cellEdit.cellHasPendingEdit = false
                                                        cellEdit.syncCell()
                                                        if (accepted) {
                                                            const remapped = root.docController.lastRemappedCaret()
                                                            const finalCaret = remapped >= 0 ? remapped : (start + replacement.length)
                                                            cellEdit.cursorPosition = Math.min(finalCaret, cellEdit.length)
                                                        }
                                                    }
                                                }

                                                property bool syncingCell: false
                                                property bool cellHasPendingEdit: false
                                                property string lastSyncedCellText: ""

                                                function syncCell() {
                                                    if (!root.docController) return
                                                    // Q-B6 + Qt #3: Never wipe in-progress typing or active IME composition in a focused cell.
                                                    if (inputMethodComposing || (activeFocus && cellHasPendingEdit)) return
                                                    const next = root.docController.flowTextForSegment(segDelegate.index, cellBox.index)
                                                    const currRaw = root.docController.readRawFlowText(cellEdit.textDocument)
                                                    if (next !== currRaw || lastSyncedCellText !== next) {
                                                        const savedPos = cursorPosition
                                                        syncingCell = true
                                                        text = next
                                                        lastSyncedCellText = next
                                                        const mapped = (currRaw === next)
                                                            ? savedPos
                                                            : root.docController.remapUtf16Offset(currRaw, next, savedPos)
                                                        cursorPosition = Math.min(mapped, cellEdit.length)
                                                        syncingCell = false
                                                    }
                                                }

                                                Component.onCompleted: syncCell()

                                                onInputMethodComposingChanged: {
                                                    if (!inputMethodComposing) {
                                                        const current = root.docController
                                                            ? root.docController.readRawFlowText(cellEdit.textDocument)
                                                            : text
                                                        if (current !== lastSyncedCellText) {
                                                            commitCellDiff()
                                                        }
                                                    }
                                                }

                                                Connections {
                                                    target: root.docController
                                                    function onSnapshotChanged() { cellEdit.syncCell() }
                                                }

                                                function commitCellDiff() {
                                                    if (syncingCell || inputMethodComposing || !root.docController || readOnly) return
                                                    const current = root.docController.readRawFlowText(cellEdit.textDocument)
                                                    const prev = lastSyncedCellText
                                                    if (current === prev) return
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
                                                    const targetCaret = prefix + inserted.length
                                                    cellHasPendingEdit = true
                                                    const accepted = root.docController.applyTextEdit(
                                                        segDelegate.index, cellBox.index, prefix, prevEnd, inserted)
                                                    cellHasPendingEdit = false
                                                    if (accepted) {
                                                        // Refresh cell text & baseline immediately after accepted edit so both
                                                        // back-to-back keystrokes AND rare concurrent remote edits during stale retries stay in sync!
                                                        syncCell()
                                                        const remapped = root.docController.lastRemappedCaret()
                                                        const finalCaret = remapped >= 0 ? remapped : targetCaret
                                                        cellEdit.cursorPosition = Math.min(finalCaret, cellEdit.length)
                                                    } else {
                                                        syncCell()
                                                    }
                                                }

                                                Keys.onPressed: (event) => {
                                                    if (!root.docController || readOnly) return
                                                    const ctrl = (event.modifiers & Qt.ControlModifier) !== 0
                                                    const shift = (event.modifiers & Qt.ShiftModifier) !== 0
                                                    if (ctrl && event.key === Qt.Key_Z) {
                                                        event.accepted = true
                                                        if (shift) root.docController.redo()
                                                        else root.docController.undo()
                                                        return
                                                    }
                                                    if (ctrl && event.key === Qt.Key_Y) {
                                                        event.accepted = true
                                                        root.docController.redo()
                                                        return
                                                    }
                                                }

                                                // Q-B6 & Q-B7: Use toRawText() + minimal UTF-16 diffs on every edit so
                                                // formatting marks and U+00A0/U+2028 survive untouched!
                                                onTextChanged: commitCellDiff()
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
