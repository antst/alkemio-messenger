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

    HoverToolbar {
        id: hoverBar
    }

    ReactorFlyout {
        id: reactorFlyout
    }

    MediaLightboxOverlay {
        id: lightbox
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

        function test_hover_toolbar_non_colliding_position() {
            // Normal row at y=160: centered on row top edge, trailing inset 16 px.
            const pNormal = hoverBar.computeToolbarPosition(160, 900, 210, 34)
            compare(pNormal.x, 900 - 210 - Clarity.rowGutter)
            compare(pNormal.y, 160 - 17)

            // First visible row at y=4: clamped inside top edge (>= 4 px, never clipped).
            const pTop = hoverBar.computeToolbarPosition(4, 900, 210, 34)
            verify(pTop.y >= Clarity.s4)
        }

        function test_reactor_flyout_tabs_and_clamped_height() {
            const sample = [
                { emoji: "👍", displayName: "You", isSelf: true, monogram: "AM", colorIndex: 0 },
                { emoji: "👍", displayName: "Maya Lin", isSelf: false, monogram: "ML", colorIndex: 1 },
                { emoji: "🔥", displayName: "Liam Patel", isSelf: false, monogram: "LP", colorIndex: 2 }
            ]
            reactorFlyout.reactors = sample
            reactorFlyout.selectedTab = "all"
            compare(reactorFlyout.width, 300)
            // Tabs: All (3), 👍 (2), 🔥 (1)
            compare(reactorFlyout.emojiTabs.length, 3)
            compare(reactorFlyout.filteredReactors.length, 3)
            compare(reactorFlyout.visibleRowCount, 3) // min 3 rows

            reactorFlyout.selectedTab = "🔥"
            compare(reactorFlyout.filteredReactors.length, 1)
            compare(reactorFlyout.visibleRowCount, 3) // still >= 3 rows height (120 px)
        }

        function test_lightbox_fit_zoom_and_carousel() {
            // Large 2400x1600 image inside 960x640 must fit without clipping (< 1.0)
            const largeFit = lightbox.computeFitScale(2400, 1600, 960, 640)
            verify(largeFit < 1.0 && largeFit > 0.2)
            verify(2400 * largeFit <= 960)
            verify(1600 * largeFit <= 640)

            // Small 200x150 image must never upscale past 100% (1.0)
            compare(lightbox.computeFitScale(200, 150, 960, 640), 1.0)

            lightbox.openAt([
                { source: "", width: 2400, height: 1600, senderName: "Maya Lin", dateText: "Today" },
                { source: "", width: 1200, height: 800, senderName: "Liam Patel", dateText: "Yesterday" }
            ], 0)
            compare(lightbox.open, true)
            compare(lightbox.currentIndex, 0)
            verify(lightbox.zoomScale < 1.0)

            lightbox.toggleFitAndActual()
            compare(lightbox.zoomScale, 1.0)

            lightbox.stepCarousel(1)
            compare(lightbox.currentIndex, 1)
            verify(lightbox.zoomScale <= 1.0)

            lightbox.close()
            compare(lightbox.open, false)
        }
    }
}
