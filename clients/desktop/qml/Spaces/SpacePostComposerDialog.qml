import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// WP-M7-2: Native Post / Response / Forum Discussion Composer & Edit Sheet
// - Local autosave via `savePostComposerDraft` (NEVER auto-publishes!)
// - Disables all editing while `publishing` (Rust owns `publish_state`)
// - Supports all `PostDraftKind` values (`text`, `link`, `memo`, `whiteboard`, `office_text`, `office_sheet`, `office_slides`, `office_drawing`)
Rectangle {
    id: root
    objectName: "spacePostComposerOverlay"

    property var appController: null
    readonly property bool open: Boolean(appController && appController.postComposerOpen)
    readonly property var draft: (appController && appController.postComposerDraft) ? appController.postComposerDraft : ({})
    readonly property bool isEdit: Boolean(appController && appController.postComposerIsEdit)
    readonly property bool isPublishing: Boolean(appController && appController.postComposerPublishing)
    readonly property string errorText: (appController && appController.postComposerError) ? String(appController.postComposerError) : ""
    readonly property bool draftSaved: Boolean(appController && appController.postComposerDraftSaved)
    readonly property bool isResponse: Boolean(draft && draft.parent_is_post)
    readonly property bool isForumPost: Boolean(appController && appController.forumId && draft && draft.space_id === appController.forumId)
    readonly property bool isFailed: (draft && draft.publish_state === "failed") || errorText.length > 0

    property string selectedKind: "text"
    property bool notifyMembers: true
    property bool hydrating: false
    property string hydratedDraftId: ""

    visible: open
    anchors.fill: parent
    z: 60
    color: Qt.rgba(0, 0, 0, ClarityTokens.isDark ? 0.56 : 0.36)

    readonly property var draftKindOptions: [
        { key: "text",           label: ClarityStrings.spacesCreateTextPost,     icon: ClarityIcons.spacesDiscussion },
        { key: "link",           label: ClarityStrings.spacesCreateLinkPost,     icon: ClarityIcons.messageLink },
        { key: "memo",           label: ClarityStrings.spacesCreateMemo,         icon: ClarityIcons.docMemo },
        { key: "whiteboard",     label: ClarityStrings.spacesCreateWhiteboard,   icon: ClarityIcons.docWhiteboard },
        { key: "office_text",    label: ClarityStrings.spacesCreateOfficeDoc,    icon: ClarityIcons.docOfficeText },
        { key: "office_sheet",   label: ClarityStrings.spacesCreateOfficeSheet,  icon: ClarityIcons.docOfficeSheet },
        { key: "office_slides",  label: ClarityStrings.spacesCreateOfficeSlides, icon: ClarityIcons.docOfficeSlides },
        { key: "office_drawing", label: ClarityStrings.officeTypeDrawing,        icon: ClarityIcons.docOfficeDrawing }
    ]

    function hydrateFromDraft() {
        hydrating = true
        const d = root.draft || ({})
        selectedKind = (d.kind && String(d.kind).length > 0) ? String(d.kind) : "text"
        titleInput.text = d.title ? String(d.title) : ""
        taglineInput.text = d.tagline ? String(d.tagline) : ""
        linkInput.text = d.link_url ? String(d.link_url) : ""
        bodyInput.text = d.description ? String(d.description) : ""
        notifyMembers = (d.notify_members !== undefined) ? Boolean(d.notify_members) : true
        hydrating = false
    }

    function collectFields() {
        return {
            kind: root.selectedKind,
            title: titleInput.text,
            tagline: taglineInput.text,
            description: bodyInput.text,
            link_url: root.selectedKind === "link" ? linkInput.text : "",
            notify_members: root.notifyMembers
        }
    }

    function scheduleAutosave() {
        if (hydrating || !root.open || root.isEdit || root.isPublishing) return
        autosaveTimer.restart()
    }

    function flushPendingAutosave() {
        if (!autosaveTimer.running) return
        autosaveTimer.stop()
        if (root.appController && !root.isEdit && !root.isPublishing &&
            (titleInput.text.trim().length > 0 || bodyInput.text.trim().length > 0 || linkInput.text.trim().length > 0)) {
            root.appController.savePostComposerDraft(root.collectFields())
        }
    }

    function requestClose() {
        if (root.isPublishing) return
        flushPendingAutosave()
        if (root.appController) root.appController.closePostComposer()
    }

    onOpenChanged: {
        autosaveTimer.stop()
        if (open) {
            hydratedDraftId = (root.draft && root.draft.id) ? String(root.draft.id) : ""
            hydrateFromDraft()
            Qt.callLater(function() { titleInput.forceActiveFocus() })
        } else {
            hydratedDraftId = ""
        }
    }

    // Blocker #3: NEVER reload fields from `draft` on `onPostComposerChanged` during a failed edit
    // or active compose — only re-hydrate if switching from one non-empty draft ID to a DIFFERENT
    // non-empty draft ID while already visible. When a brand-new composer transitions from `""` to
    // its newly assigned autosave UUID, only record `hydratedDraftId` so in-flight typing is never clobbered.
    Connections {
        target: root.appController
        ignoreUnknownSignals: true
        function onPostComposerChanged() {
            if (!root.open || root.isEdit) return
            const nextId = (root.draft && root.draft.id) ? String(root.draft.id) : ""
            if (nextId.length === 0) return
            if (root.hydratedDraftId.length === 0) {
                root.hydratedDraftId = nextId
                return
            }
            if (nextId !== root.hydratedDraftId) {
                root.hydratedDraftId = nextId
                root.hydrateFromDraft()
            }
        }
    }

    Timer {
        id: autosaveTimer
        interval: 600
        repeat: false
        onTriggered: {
            if (root.appController && root.open && !root.isEdit && !root.isPublishing &&
                (titleInput.text.trim().length > 0 || bodyInput.text.trim().length > 0 || linkInput.text.trim().length > 0)) {
                root.appController.savePostComposerDraft(root.collectFields())
            }
        }
    }

    MouseArea {
        anchors.fill: parent
        onClicked: root.requestClose()
    }

    Keys.onEscapePressed: root.requestClose()

    Rectangle {
        id: dialogCard
        objectName: "spacePostComposerCard"
        anchors.centerIn: parent
        width: Math.min(640, Math.max(420, root.width - 80))
        height: Math.min(root.height - 64, Math.max(420, cardCol.implicitHeight + ClarityTokens.space_s32))
        radius: ClarityTokens.radius_r14
        color: ClarityTokens.surfaceCanvas
        border.width: Clarity.hairline(Screen.devicePixelRatio)
        border.color: ClarityTokens.separator

        MouseArea { anchors.fill: parent }

        ColumnLayout {
            id: cardCol
            anchors.fill: parent
            anchors.margins: ClarityTokens.space_s16
            spacing: ClarityTokens.space_s12

            // Header row
            RowLayout {
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s8

                Text {
                    objectName: "spacePostComposerHeading"
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: root.isEdit
                          ? ClarityStrings.spacesPostEdit
                          : (root.isForumPost
                             ? ClarityStrings.spacesForumNewDiscussion
                             : (root.isResponse ? ClarityStrings.spacesAddResponse : ClarityStrings.spacesNewPost))
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_title
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                }

                Rectangle {
                    visible: !root.isEdit && root.draftSaved && !root.isPublishing
                    objectName: "spacePostComposerSavedBadge"
                    radius: ClarityTokens.radius_capsule
                    color: ClarityTokens.surfaceRaised
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: ClarityTokens.separator
                    implicitHeight: 22
                    implicitWidth: savedLbl.implicitWidth + ClarityTokens.space_s16

                    Text {
                        id: savedLbl
                        anchors.centerIn: parent
                        textFormat: Text.PlainText
                        text: ClarityStrings.spacesDraftSaved
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.Medium
                    }
                }

                ClarityButton {
                    objectName: "spacePostComposerCloseBtn"
                    variant: "icon"
                    implicitWidth: 28
                    implicitHeight: 28
                    enabled: !root.isPublishing
                    iconSource: ClarityIcons.actionClose
                    accessibleLabel: ClarityStrings.inspectorClose
                    onClicked: root.requestClose()
                }
            }

            // Failed publish banner (explicit Retry, NEVER silent!)
            Rectangle {
                visible: root.isFailed
                objectName: "spacePostComposerErrorBanner"
                Layout.fillWidth: true
                implicitHeight: errRow.implicitHeight + ClarityTokens.space_s16
                radius: ClarityTokens.radius_r10
                color: ClarityTokens.surfaceRaised
                border.width: 1
                border.color: ClarityTokens.danger

                RowLayout {
                    id: errRow
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.margins: ClarityTokens.space_s12
                    spacing: ClarityTokens.space_s8

                    ClarityIcon {
                        iconUrl: ClarityIcons.statusAlert
                        size: 16
                        color: ClarityTokens.danger
                    }

                    Text {
                        objectName: "spacePostComposerErrorText"
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: root.errorText.length > 0
                              ? root.errorText
                              : (root.draft && root.draft.last_error
                                 ? String(root.draft.last_error)
                                 : ClarityStrings.spacesDraftPublishFailed)
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        wrapMode: Text.Wrap
                    }
                }
            }

            // Kind selector chips (hidden in Edit mode; forum discussions are text-only)
            Flow {
                visible: !root.isEdit && !root.isForumPost
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s8

                Repeater {
                    model: root.draftKindOptions

                    Rectangle {
                        required property var modelData
                        readonly property bool active: root.selectedKind === modelData.key
                        objectName: "spaceComposerKind_" + modelData.key
                        Accessible.role: Accessible.RadioButton
                        Accessible.name: modelData.label
                        Accessible.checked: active
                        implicitHeight: 28
                        implicitWidth: kindChipRow.implicitWidth + ClarityTokens.space_s16
                        radius: ClarityTokens.radius_capsule
                        color: active ? ClarityTokens.surfaceSelected : ClarityTokens.surfaceRaised
                        border.width: Clarity.hairline(Screen.devicePixelRatio)
                        border.color: active ? ClarityTokens.accent : ClarityTokens.separator
                        opacity: root.isPublishing ? 0.55 : 1.0

                        RowLayout {
                            id: kindChipRow
                            anchors.centerIn: parent
                            spacing: 5

                            ClarityIcon {
                                iconUrl: modelData.icon
                                size: 13
                                color: active ? ClarityTokens.accentText : ClarityTokens.textSecondary
                            }

                            Text {
                                textFormat: Text.PlainText
                                text: modelData.label
                                color: active ? ClarityTokens.accentText : ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: active ? Font.DemiBold : Font.Medium
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            enabled: !root.isPublishing
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.selectedKind = modelData.key
                                root.scheduleAutosave()
                            }
                        }
                    }
                }
            }

            // Scrollable form body
            Flickable {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredHeight: Math.min(340, formCol.implicitHeight)
                clip: true
                contentWidth: width
                contentHeight: formCol.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                ColumnLayout {
                    id: formCol
                    width: parent.width
                    spacing: ClarityTokens.space_s8

                    TextField {
                        id: titleInput
                        objectName: "spacePostComposerTitleInput"
                        Layout.fillWidth: true
                        Layout.preferredHeight: 38
                        enabled: !root.isPublishing
                        placeholderText: ClarityStrings.spacesDraftTitlePlaceholder
                        color: ClarityTokens.textPrimary
                        placeholderTextColor: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_body
                        font.weight: Font.DemiBold
                        leftPadding: ClarityTokens.space_s12
                        rightPadding: ClarityTokens.space_s12
                        onTextEdited: root.scheduleAutosave()

                        background: Rectangle {
                            radius: ClarityTokens.radius_r10
                            color: ClarityTokens.surfaceRaised
                            border.width: titleInput.activeFocus ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                            border.color: titleInput.activeFocus ? ClarityTokens.accent : ClarityTokens.separator
                        }
                    }

                    TextField {
                        id: taglineInput
                        objectName: "spacePostComposerTaglineInput"
                        Layout.fillWidth: true
                        Layout.preferredHeight: 34
                        enabled: !root.isPublishing
                        placeholderText: ClarityStrings.spacesDraftTaglinePlaceholder
                        color: ClarityTokens.textPrimary
                        placeholderTextColor: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                        leftPadding: ClarityTokens.space_s12
                        rightPadding: ClarityTokens.space_s12
                        onTextEdited: root.scheduleAutosave()

                        background: Rectangle {
                            radius: ClarityTokens.radius_r10
                            color: ClarityTokens.surfaceRaised
                            border.width: taglineInput.activeFocus ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                            border.color: taglineInput.activeFocus ? ClarityTokens.accent : ClarityTokens.separator
                        }
                    }

                    TextField {
                        id: linkInput
                        objectName: "spacePostComposerLinkInput"
                        visible: !root.isEdit && root.selectedKind === "link"
                        Layout.fillWidth: true
                        Layout.preferredHeight: 34
                        enabled: !root.isPublishing
                        placeholderText: ClarityStrings.spacesDraftLinkPlaceholder
                        color: ClarityTokens.textPrimary
                        placeholderTextColor: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                        leftPadding: ClarityTokens.space_s12
                        rightPadding: ClarityTokens.space_s12
                        onTextEdited: root.scheduleAutosave()

                        background: Rectangle {
                            radius: ClarityTokens.radius_r10
                            color: ClarityTokens.surfaceRaised
                            border.width: linkInput.activeFocus ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                            border.color: linkInput.activeFocus ? ClarityTokens.accent : ClarityTokens.separator
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 150
                        radius: ClarityTokens.radius_r10
                        color: ClarityTokens.surfaceRaised
                        border.width: bodyInput.activeFocus ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                        border.color: bodyInput.activeFocus ? ClarityTokens.accent : ClarityTokens.separator

                        ScrollView {
                            anchors.fill: parent
                            anchors.margins: ClarityTokens.space_s4
                            clip: true

                            TextArea {
                                id: bodyInput
                                objectName: "spacePostComposerBodyInput"
                                enabled: !root.isPublishing
                                placeholderText: ClarityStrings.spacesDraftBodyPlaceholder
                                color: ClarityTokens.textPrimary
                                placeholderTextColor: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_bodySmall
                                wrapMode: TextArea.Wrap
                                background: null
                                onTextChanged: if (activeFocus) root.scheduleAutosave()

                                ClaritySpellCheck {
                                    objectName: "postComposerBodySpellCheck"
                                    target: bodyInput
                                    enabled: !root.isPublishing
                                }
                            }
                        }
                    }

                    // Notify Space members toggle (only for new Space posts)
                    RowLayout {
                        visible: !root.isEdit && !root.isForumPost
                        Layout.fillWidth: true
                        spacing: ClarityTokens.space_s8

                        CheckBox {
                            id: notifyToggle
                            objectName: "spacePostComposerNotifyToggle"
                            enabled: !root.isPublishing
                            checked: root.notifyMembers
                            text: ClarityStrings.spacesDraftNotifyMembers
                            onToggled: {
                                root.notifyMembers = checked
                                root.scheduleAutosave()
                            }
                            indicator: Rectangle {
                                implicitWidth: 18
                                implicitHeight: 18
                                x: notifyToggle.leftPadding
                                y: parent.height / 2 - height / 2
                                radius: ClarityTokens.radius_r4
                                color: notifyToggle.checked ? ClarityTokens.accent : ClarityTokens.surfaceRaised
                                border.width: 1.5
                                border.color: notifyToggle.checked ? ClarityTokens.accent : ClarityTokens.textSecondary

                                ClarityIcon {
                                    visible: notifyToggle.checked
                                    anchors.centerIn: parent
                                    iconUrl: ClarityIcons.actionCheck
                                    size: 12
                                    color: ClarityTokens.textOnAccent
                                }
                            }
                            contentItem: Text {
                                textFormat: Text.PlainText
                                text: notifyToggle.text
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_secondary
                                verticalAlignment: Text.AlignVCenter
                                leftPadding: notifyToggle.indicator.width + notifyToggle.spacing
                            }
                        }
                    }
                }
            }

            // Footer actions
            RowLayout {
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s8

                ClarityButton {
                    objectName: "spacePostComposerDiscardBtn"
                    visible: Boolean(!root.isEdit && root.draft && root.draft.id && String(root.draft.id).length > 0)
                    variant: "secondary"
                    implicitHeight: 34
                    enabled: !root.isPublishing
                    text: ClarityStrings.spacesDraftDiscard
                    onClicked: {
                        autosaveTimer.stop()
                        if (root.appController && root.draft && root.draft.id) {
                            root.appController.discardPostDraft(String(root.draft.id))
                        }
                    }
                }

                Item { Layout.fillWidth: true }

                ClarityButton {
                    objectName: "spacePostComposerSaveDraftBtn"
                    visible: !root.isEdit
                    variant: "secondary"
                    implicitHeight: 34
                    enabled: !root.isPublishing && titleInput.text.trim().length > 0
                    text: ClarityStrings.spacesDraftSave
                    onClicked: {
                        autosaveTimer.stop()
                        if (root.appController) {
                            root.appController.savePostComposerDraft(root.collectFields())
                        }
                    }
                }

                ClarityButton {
                    objectName: "spacePostComposerPublishBtn"
                    variant: "primary"
                    implicitHeight: 34
                    enabled: !root.isPublishing && titleInput.text.trim().length > 0 &&
                             (root.selectedKind !== "link" || linkInput.text.trim().length > 0)
                    text: root.isPublishing
                          ? ClarityStrings.spacesDraftPublishing
                          : (root.isEdit
                             ? ClarityStrings.mediaSave
                             : (root.isFailed ? ClarityStrings.spacesDraftRetryPublish : ClarityStrings.spacesDraftPublish))
                    onClicked: {
                        autosaveTimer.stop()
                        if (!root.appController) return
                        if (root.isEdit) {
                            root.appController.submitEditPost(root.collectFields())
                        } else {
                            root.appController.publishPostComposerDraft(root.collectFields())
                        }
                    }
                }
            }
        }
    }
}
