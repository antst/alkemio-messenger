import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// WP-M7-2: Space Membership Application Dialog (`SpaceDetail.application_form` + `apply_to_space_json`)
// CRITICAL: Submits each question's `question` string VERBATIM (never trimmed!) and exact `sort_order` double
// so `server-go` (`internal/app/membership_apply.go:172`) matches every submitted answer cleanly.
Rectangle {
    id: root
    objectName: "spaceApplyOverlay"

    property var appController: null
    readonly property bool open: Boolean(appController && appController.spaceApplyDialogOpen)
    readonly property string spaceId: (appController && appController.spaceApplySpaceId) ? String(appController.spaceApplySpaceId) : ""
    readonly property string spaceName: (appController && appController.spaceApplySpaceName) ? String(appController.spaceApplySpaceName) : ""
    readonly property var form: (appController && appController.spaceApplyForm) ? appController.spaceApplyForm : ({})
    readonly property var questions: (form && form.questions) ? form.questions : []
    readonly property string formDescription: (form && form.description) ? String(form.description) : ""
    readonly property int messageMaxLength: (form && form.message_max_length) ? Number(form.message_max_length) : 0
    readonly property bool submitting: Boolean(appController && appController.spaceApplySubmitting)
    readonly property string errorText: (appController && appController.spaceApplyError) ? String(appController.spaceApplyError) : ""

    // Map from question index -> current text value
    property var answerValues: ({})
    property int answersVersion: 0

    visible: open
    anchors.fill: parent
    z: 64
    color: Qt.rgba(0, 0, 0, ClarityTokens.isDark ? 0.56 : 0.36)

    function valueForIndex(idx) {
        const _v = answersVersion
        const raw = answerValues[String(idx)]
        return raw !== undefined ? String(raw) : ""
    }

    function setValueForIndex(idx, val) {
        const copy = Object.assign({}, answerValues)
        copy[String(idx)] = String(val)
        answerValues = copy
        answersVersion += 1
    }

    function codePointLength(str) {
        const s = String(str || "")
        let count = 0
        for (let i = 0; i < s.length; ++i) {
            const c = s.charCodeAt(i)
            if (c >= 0xD800 && c <= 0xDBFF && i + 1 < s.length) {
                const n = s.charCodeAt(i + 1)
                if (n >= 0xDC00 && n <= 0xDFFF) {
                    i += 1
                }
            }
            count += 1
        }
        return count
    }

    readonly property bool canSubmit: {
        const _v = answersVersion
        if (root.submitting) return false
        for (let i = 0; i < root.questions.length; ++i) {
            const q = root.questions[i]
            const val = root.valueForIndex(i)
            if (q && q.required && val.trim().length === 0) return false
            if (q && Number(q.max_length || 0) > 0 && root.codePointLength(val) > Number(q.max_length)) return false
        }
        return true
    }

    function buildAnswersPayload() {
        const out = []
        for (let i = 0; i < root.questions.length; ++i) {
            const q = root.questions[i]
            if (!q) continue
            const val = root.valueForIndex(i)
            if (val.length === 0 && !q.required) continue
            // CRITICAL: NEVER `.trim()` `q.question` — preserve verbatim key + exact `sort_order` double!
            out.push({
                question: String(q.question),
                value: val,
                sort_order: Number(q.sort_order)
            })
        }
        return out
    }

    onOpenChanged: {
        if (open) {
            answerValues = ({})
            answersVersion += 1
            Qt.callLater(function() { root.forceActiveFocus() })
        }
    }

    MouseArea {
        anchors.fill: parent
        onClicked: if (!root.submitting && root.appController) root.appController.closeSpaceApplyDialog()
    }

    Keys.onEscapePressed: {
        if (!root.submitting && root.appController) root.appController.closeSpaceApplyDialog()
    }

    Rectangle {
        id: applyCard
        objectName: "spaceApplyCard"
        anchors.centerIn: parent
        width: Math.min(560, Math.max(400, root.width - 80))
        height: Math.min(root.height - 64, Math.max(360, applyCol.implicitHeight + ClarityTokens.space_s32))
        radius: ClarityTokens.radius_r14
        color: ClarityTokens.surfaceCanvas
        border.width: Clarity.hairline(Screen.devicePixelRatio)
        border.color: ClarityTokens.separator

        MouseArea { anchors.fill: parent }

        ColumnLayout {
            id: applyCol
            anchors.fill: parent
            anchors.margins: ClarityTokens.space_s16
            spacing: ClarityTokens.space_s12

            RowLayout {
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s8

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2

                    Text {
                        objectName: "spaceApplyTitle"
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: ClarityStrings.spacesApplyToJoin
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_title
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                    }

                    Text {
                        visible: root.spaceName.length > 0
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: root.spaceName
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_secondary
                        elide: Text.ElideRight
                    }
                }

                ClarityButton {
                    objectName: "spaceApplyCloseBtn"
                    variant: "icon"
                    implicitWidth: 28
                    implicitHeight: 28
                    enabled: !root.submitting
                    iconSource: ClarityIcons.actionClose
                    accessibleLabel: ClarityStrings.inspectorClose
                    onClicked: if (root.appController) root.appController.closeSpaceApplyDialog()
                }
            }

            Rectangle {
                visible: root.errorText.length > 0
                Layout.fillWidth: true
                implicitHeight: applyErrTxt.implicitHeight + ClarityTokens.space_s16
                radius: ClarityTokens.radius_r10
                color: ClarityTokens.surfaceRaised
                border.width: 1
                border.color: ClarityTokens.danger

                Text {
                    id: applyErrTxt
                    anchors.fill: parent
                    anchors.margins: ClarityTokens.space_s8
                    textFormat: Text.PlainText
                    text: root.errorText
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_caption
                    wrapMode: Text.Wrap
                }
            }

            Flickable {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredHeight: Math.min(440, questionsCol.implicitHeight)
                clip: true
                contentWidth: width
                contentHeight: questionsCol.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                ColumnLayout {
                    id: questionsCol
                    width: parent.width
                    spacing: ClarityTokens.space_s12

                    Text {
                        objectName: "spaceApplyDescription"
                        visible: root.formDescription.length > 0
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: root.formDescription
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                        wrapMode: Text.Wrap
                        lineHeight: 1.4
                    }

                    Repeater {
                        model: root.questions

                        ColumnLayout {
                            required property var modelData
                            required property int index
                            readonly property int maxLen: Number(modelData && modelData.max_length ? modelData.max_length : 0)
                            readonly property string curVal: root.valueForIndex(index)
                            readonly property int curCodePoints: root.codePointLength(curVal)
                            readonly property bool overLimit: maxLen > 0 && curCodePoints > maxLen

                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s4

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 4

                                Text {
                                    objectName: "spaceApplyQuestionLabel_" + index
                                    Layout.fillWidth: true
                                    textFormat: Text.PlainText
                                    text: modelData && modelData.question ? String(modelData.question).trim() : ""
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                                    font.weight: Font.DemiBold
                                    wrapMode: Text.Wrap
                                }

                                Text {
                                    objectName: "spaceApplyRequiredStar_" + index
                                    visible: Boolean(modelData && modelData.required)
                                    Layout.alignment: Qt.AlignTop
                                    textFormat: Text.PlainText
                                    text: "*"
                                    color: ClarityTokens.danger
                                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                                    font.weight: Font.Bold
                                }

                                Text {
                                    objectName: "spaceApplyCounter_" + index
                                    visible: maxLen > 0
                                    Layout.alignment: Qt.AlignTop
                                    textFormat: Text.PlainText
                                    text: curCodePoints + " / " + maxLen
                                    color: overLimit ? ClarityTokens.danger : ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                }
                            }

                            Text {
                                visible: Boolean(modelData && modelData.explanation && String(modelData.explanation).length > 0)
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: modelData && modelData.explanation ? String(modelData.explanation) : ""
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                wrapMode: Text.Wrap
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 82
                                radius: ClarityTokens.radius_r10
                                color: ClarityTokens.surfaceRaised
                                border.width: answerArea.activeFocus || overLimit ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                                border.color: overLimit ? ClarityTokens.danger
                                                        : (answerArea.activeFocus ? ClarityTokens.accent : ClarityTokens.separator)

                                ScrollView {
                                    anchors.fill: parent
                                    anchors.margins: ClarityTokens.space_s4
                                    clip: true

                                    TextArea {
                                        id: answerArea
                                        objectName: "spaceApplyAnswerInput_" + index
                                        enabled: !root.submitting
                                        placeholderText: (modelData && modelData.required)
                                                         ? qsTr("Write your answer…")
                                                         : ClarityStrings.spacesApplyMessagePlaceholder
                                        color: ClarityTokens.textPrimary
                                        placeholderTextColor: ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                                        wrapMode: TextArea.Wrap
                                        background: null
                                        onTextChanged: root.setValueForIndex(index, text)

                                        ClaritySpellCheck {
                                            objectName: "spaceApplySpellCheck_" + index
                                            target: answerArea
                                            enabled: !root.submitting
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s8

                Item { Layout.fillWidth: true }

                ClarityButton {
                    objectName: "spaceApplyCancelBtn"
                    variant: "secondary"
                    implicitHeight: 34
                    enabled: !root.submitting
                    text: ClarityStrings.signinCancel
                    onClicked: if (root.appController) root.appController.closeSpaceApplyDialog()
                }

                ClarityButton {
                    objectName: "spaceApplySubmitBtn"
                    variant: "primary"
                    implicitHeight: 34
                    enabled: root.canSubmit
                    text: ClarityStrings.spacesApplySubmit
                    onClicked: if (root.appController && root.canSubmit) {
                        root.appController.submitSpaceApplication(root.spaceId, root.buildAnswersPayload())
                    }
                }
            }
        }
    }
}
