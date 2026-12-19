import QtQuick
import QtQuick.Controls
import QtTest
import Alkemio.Clarity
import Alkemio.App

Item {
    id: testRoot
    width: 960
    height: 640

    // Lightweight JS mock matching AlkemioController's QML properties for headless QML tests.
    QtObject {
        id: mockApp
        property string authState: "signed_out"
        property string serverUrl: "https://alkem.io"
        property string serverHost: "alkem.io"
        property bool isCustomServer: false
        property int beginSignInCalls: 0
        property int cancelSignInCalls: 0

        function beginSignIn() {
            beginSignInCalls += 1
            authState = "waiting_in_browser"
        }
        function cancelSignIn() {
            cancelSignInCalls += 1
            authState = "signed_out"
        }
        function reopenSignInBrowser() {}
        function setCustomServerUrl(raw) {
            const trimmed = raw.trim()
            if (!trimmed.startsWith("https://")) {
                return "Enter a valid https:// server address."
            }
            serverUrl = trimmed
            serverHost = trimmed.replace("https://", "").split("/")[0]
            isCustomServer = (serverUrl !== "https://alkem.io")
            return ""
        }
        function resetServerToDefault() {
            serverUrl = "https://alkem.io"
            serverHost = "alkem.io"
            isCustomServer = false
        }
    }

    SignInView {
        id: signInView
        anchors.fill: parent
        appController: mockApp
    }

    ClarityButton {
        id: a11yBtn
        variant: "icon"
        iconName: "search"
        accessibleLabel: Strings.headerSearchInChat
    }

    ClarityFlyout {
        id: flyout
        width: 240
        height: 120
    }

    TestCase {
        name: "ClarityComponentsAndSignIn"
        when: windowShown

        function test_clarity_tokens_light_and_dark() {
            Clarity.darkMode = false
            compare(Clarity.surfaceCanvas.toString(), "#ffffff")
            compare(Clarity.accent.toString(), "#0b7285")
            compare(Clarity.textOnAccent.toString(), "#ffffff")
            compare(Clarity.textMeasure, 680)
            compare(Clarity.railWidth, 64)

            Clarity.darkMode = true
            compare(Clarity.surfaceCanvas.toString(), "#1c1e22")
            compare(Clarity.accent.toString(), "#2ec4da")
            compare(Clarity.textOnAccent.toString(), "#062a31")
            Clarity.darkMode = false
        }

        function test_button_has_accessible_name_and_role() {
            compare(a11yBtn.Accessible.role, Accessible.Button)
            compare(a11yBtn.Accessible.name, Strings.headerSearchInChat)
        }

        function test_flyout_clamps_inside_window_with_8px_margin() {
            // Attempting to place flyout past right/bottom edge must clamp >= 8 px inside.
            const p1 = flyout.clampPosition(900, 600, 240, 120, 960, 640)
            verify(p1.x <= 960 - 240 - 8)
            verify(p1.y <= 640 - 120 - 8)
            verify(p1.x >= 8)
            verify(p1.y >= 8)

            // Attempting negative coordinates must clamp to >= 8 px.
            const p2 = flyout.clampPosition(-50, -30, 240, 120, 960, 640)
            compare(p2.x, 8)
            compare(p2.y, 8)
        }

        function test_signin_zero_config_and_custom_server_chip() {
            mockApp.authState = "signed_out"
            mockApp.resetServerToDefault()

            const title = findChild(signInView, "signInTitleText")
            compare(title.text, Strings.signInTitle)

            const chip = findChild(signInView, "customServerChip")
            compare(chip.visible, false)

            // Clicking primary button enters browser waiting state; Cancel returns cleanly.
            const primaryBtn = findChild(signInView, "signInPrimaryButton")
            mouseClick(primaryBtn)
            compare(mockApp.authState, "waiting_in_browser")
            compare(mockApp.beginSignInCalls, 1)

            const cancelBtn = findChild(signInView, "cancelSignInButton")
            mouseClick(cancelBtn)
            compare(mockApp.authState, "signed_out")
            compare(mockApp.cancelSignInCalls, 1)

            // Setting a custom server surfaces the removable "Server: <host>" chip.
            compare(mockApp.setCustomServerUrl("https://acc.alkem.io"), "")
            compare(chip.visible, true)
            mockApp.resetServerToDefault()
            compare(chip.visible, false)
        }
    }
}
