import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import QtWebEngine
import Alkemio.Clarity

// Isolated Collabora Online (`WOPI`) QtWebEngineView Host (`ADR-0018`):
// - Off-the-record ephemeral `WebEngineProfile` (zero persisted cookies / cache)
// - Strict origin allowlist via C++ `WopiOriginPolicy::classifyNavigation`
//   (0 = AllowInWebView, 1 = OpenExternalBrowser, 2 = Block `file:`/`javascript:`/`data:`)
Item {
    id: root

    property var wopiController: null
    property string officeTypeLabel: ClarityStrings.officeTypeText
    property string officeTypeIcon: ClarityIcons.docOfficeText

    WebEngineProfile {
        id: ephemeralWopiProfile
        offTheRecord: true
        httpCacheType: WebEngineProfile.NoCache
        persistentCookiesPolicy: WebEngineProfile.NoPersistentCookies
    }

    WebEngineView {
        id: webView
        objectName: "wopiWebEngineView"
        anchors.fill: parent
        profile: ephemeralWopiProfile
        url: (root.wopiController && root.wopiController.editorUrl) ? root.wopiController.editorUrl : "about:blank"

        onNavigationRequested: (request) => {
            const target = request.url.toString()
            if (target === "about:blank") {
                request.accept()
                return
            }
            if (!root.wopiController) {
                request.reject()
                return
            }
            const action = root.wopiController.classifyNavigationUrl(target)
            if (action === 0) {
                request.accept()
            } else if (action === 1) {
                request.reject()
                root.wopiController.openExternalLink(target)
            } else {
                request.reject()
            }
        }

        onNewWindowRequested: (request) => {
            const target = request.requestedUrl.toString()
            if (root.wopiController && root.wopiController.classifyNavigationUrl(target) === 1) {
                root.wopiController.openExternalLink(target)
            }
        }
    }

    Rectangle {
        visible: Boolean(root.wopiController && root.wopiController.loading)
        anchors.fill: parent
        color: ClarityTokens.surfaceCanvas

        ColumnLayout {
            anchors.centerIn: parent
            spacing: ClarityTokens.space_s12

            BusyIndicator {
                Layout.alignment: Qt.AlignHCenter
                running: parent.parent.visible
            }

            Text {
                Layout.alignment: Qt.AlignHCenter
                textFormat: Text.PlainText
                text: ClarityStrings.officeConnecting
                color: ClarityTokens.textSecondary
                font.pixelSize: ClarityTokens.fontSize_bodySmall
            }
        }
    }
}
