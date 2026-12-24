import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import QtWebEngine
import Alkemio.Clarity

// Isolated Collabora Online (`WOPI`) QtWebEngineView Host (`ADR-0018`):
// - Off-the-record ephemeral `WebEngineProfile` (zero persisted cookies / cache)
// - Strict origin allowlist via C++ `WopiOriginPolicy::classifyNavigation`:
//   0 = AllowInWebView (same scheme+host+port, empty userInfo),
//   1 = OpenExternalBrowser (ONLY on main-frame user link clicks!),
//   2 = Block (`file:`, `javascript:`, `data:`, userInfo URLs, untrusted schemes)
// - Handles render-process crashes & downloads safely.
Item {
    id: root

    property var wopiController: null
    property string officeTypeLabel: ClarityStrings.officeTypeText
    property string officeTypeIcon: ClarityIcons.docOfficeText
    property bool renderCrashed: false

    WebEngineProfile {
        id: ephemeralWopiProfile
        offTheRecord: true
        httpCacheType: WebEngineProfile.NoCache
        persistentCookiesPolicy: WebEngineProfile.NoPersistentCookies
        onDownloadRequested: (download) => {
            // Reject unsolicited cross-origin downloads; allow same-origin explicit exports cleanly.
            const urlStr = download.url ? download.url.toString() : ""
            if (root.wopiController && root.wopiController.classifyNavigationUrl(urlStr) === 0) {
                download.accept()
            } else {
                download.cancel()
            }
        }
    }

    WebEngineView {
        id: webView
        objectName: "wopiWebEngineView"
        anchors.fill: parent
        visible: !root.renderCrashed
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
            } else if (action === 1 &&
                       request.isMainFrame &&
                       request.navigationType === WebEngineNavigationRequest.LinkClickedNavigation) {
                request.reject()
                root.wopiController.openExternalLink(target)
            } else {
                request.reject()
            }
        }

        onNewWindowRequested: (request) => {
            const target = request.requestedUrl.toString()
            if (request.userInitiated &&
                root.wopiController &&
                root.wopiController.classifyNavigationUrl(target) === 1) {
                root.wopiController.openExternalLink(target)
            }
        }

        onRenderProcessTerminated: (terminationStatus, exitCode) => {
            root.renderCrashed = true
        }
    }

    // Recovery overlay when the WebEngine render process terminates
    Rectangle {
        visible: root.renderCrashed
        anchors.fill: parent
        color: ClarityTokens.surfaceCanvas

        ColumnLayout {
            anchors.centerIn: parent
            width: Math.min(400, parent.width - ClarityTokens.space_s32 * 2)
            spacing: ClarityTokens.space_s12

            Text {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                textFormat: Text.PlainText
                text: ClarityStrings.officeLoadFailed
                color: ClarityTokens.textPrimary
                font.pixelSize: ClarityTokens.fontSize_rowTitle
                font.weight: Font.DemiBold
                wrapMode: Text.Wrap
            }

            ClarityButton {
                Layout.alignment: Qt.AlignHCenter
                variant: "primary"
                implicitHeight: 36
                iconSource: ClarityIcons.statusRefresh
                text: ClarityStrings.officeReload
                onClicked: {
                    root.renderCrashed = false
                    if (root.wopiController) root.wopiController.reloadSession()
                }
            }
        }
    }

    Rectangle {
        visible: !root.renderCrashed && Boolean(root.wopiController && root.wopiController.loading)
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
