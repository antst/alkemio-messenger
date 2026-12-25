#include "board/WhiteboardCanvasItem.h"
#include "bridge/AlkemioController.h"
#include "bridge/LiveAlkemioBackend.h"
#include "bridge/LucideIconProvider.h"
#include "bridge/MediaImageProvider.h"
#include "bridge/MockAlkemioBackend.h"
#include "bridge/PdfPageImageProvider.h"
#include "bridge/SpellCheckHighlighter.h"
#include "platform/DesktopCliOptions.h"
#include "platform/PlatformShim.h"

#include <QApplication>
#include <QCommandLineParser>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QImage>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickImageProvider>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QUrl>
#include <QStandardPaths>
#include <QTimer>
#ifdef ALKEMIO_HAS_QT_WEBENGINE
#include <QtWebEngineQuick>
#endif
#include <iostream>

int main(int argc, char *argv[]) {
#ifdef ALKEMIO_HAS_QT_WEBENGINE
    QtWebEngineQuick::initialize();
#endif
    // Fractional HiDPI passthrough (Wayland & Windows 125%-150%, Clarity §7.2 & §8.1).
    QGuiApplication::setHighDpiScaleFactorRoundingPolicy(
        Qt::HighDpiScaleFactorRoundingPolicy::PassThrough);

    // Ignore platform QStyle palettes so the bespoke Clarity kit renders identically on Linux & Windows.
    QQuickStyle::setStyle(QStringLiteral("Basic"));

    QApplication app(argc, argv);
    app.setOrganizationName(QStringLiteral("Alkemio"));
    app.setApplicationName(QStringLiteral("Alkemio"));
    app.setApplicationDisplayName(QStringLiteral("Alkemio Messenger"));
#ifdef ALKEMIO_DESKTOP_VERSION
    app.setApplicationVersion(QStringLiteral(ALKEMIO_DESKTOP_VERSION));
#endif
    app.setDesktopFileName(QStringLiteral("io.alkem.messenger"));

    QCommandLineParser parser;
    alkemio::platform::configureDesktopCliParser(parser);
    parser.process(app);

    alkemio::platform::DesktopCliOptions cli;
    alkemio::platform::parseDesktopCliArgs(app.arguments(), cli);

    const QString scene = cli.scene;
    const int initialWidth = cli.width;
    const int initialHeight = cli.height;
    const bool useDemo = cli.demo;
    const bool startAuth = useDemo &&
                           (scene == QLatin1String("shell") ||
                            scene == QLatin1String("lightbox") ||
                            scene == QLatin1String("lightbox-zoom") ||
                            scene == QLatin1String("media") ||
                            scene == QLatin1String("reactor") ||
                            scene == QLatin1String("folders") ||
                            scene == QLatin1String("quickswitcher") ||
                            scene == QLatin1String("foldereditor") ||
                            scene == QLatin1String("settings-general") ||
                            scene == QLatin1String("settings-notifications") ||
                            scene == QLatin1String("settings-privacy-account") ||
                            scene == QLatin1String("profile-edit-avatar") ||
                            scene == QLatin1String("inspector-shared-media") ||
                            scene == QLatin1String("inspector-shared-links") ||
                            scene == QLatin1String("call-stage-grid") ||
                            scene == QLatin1String("call-stage-devices") ||
                            scene == QLatin1String("call-stage-share-focus") ||
                            scene == QLatin1String("call-remote-share-focus") ||
                            scene == QLatin1String("call-grid-share-tile") ||
                            scene == QLatin1String("call-docked-chat") ||
                            scene == QLatin1String("call-undocked-chat") ||
                            scene == QLatin1String("call-minimized-incoming") ||
                            scene == QLatin1String("inspector-rich-thread") ||
                            scene == QLatin1String("composer-emoji-mentions") ||
                            scene == QLatin1String("read-by-popover") ||
                            scene == QLatin1String("read-by-context-menu") ||
                            scene == QLatin1String("unified-quote-reply") ||
                            scene == QLatin1String("reordered-folders") ||
                            scene == QLatin1String("notifications-feed") ||
                            scene == QLatin1String("activity-empty-canvas") ||
                            scene == QLatin1String("activity-detail-memo") ||
                            scene == QLatin1String("activity-detail-space") ||
                            scene == QLatin1String("memo-popout") ||
                            scene == QLatin1String("whiteboard-viewer") ||
                            scene == QLatin1String("whiteboard-edit") ||
                            scene == QLatin1String("spaces-switcher") ||
                            scene == QLatin1String("spaces-lens-outline") ||
                            scene == QLatin1String("spaces-poll-quote") ||
                            scene == QLatin1String("spaces-review-mode") ||
                            scene == QLatin1String("spaces-sidebar-switcher") ||
                            scene == QLatin1String("activity-briefing") ||
                            scene == QLatin1String("activity-briefing-expanded") ||
                            scene == QLatin1String("activity-office-pdf") ||
                            scene == QLatin1String("activity-office-detail") ||
                            scene == QLatin1String("activity-grouped-collapsed") ||
                            scene == QLatin1String("activity-grouped-expanded") ||
                            scene == QLatin1String("spaces-docked-memo") ||
                            scene == QLatin1String("spaces-post-composer") ||
                            scene == QLatin1String("spaces-drafts-strip") ||
                            scene == QLatin1String("spaces-add-response") ||
                            scene == QLatin1String("spaces-reactions-watch") ||
                            scene == QLatin1String("spaces-scoped-search") ||
                            scene == QLatin1String("spaces-apply-form") ||
                            scene == QLatin1String("spaces-forum") ||
                            scene == QLatin1String("wopi-office") ||
                            scene == QLatin1String("wopi-office-readonly") ||
                            scene == QLatin1String("pdf-popout") ||
                            scene == QLatin1String("contact-info") ||
                            scene == QLatin1String("group-info") ||
                            scene == QLatin1String("wide-timeline"));

    auto platform = alkemio::platform::createPlatformShim();
    std::unique_ptr<alkemio::bridge::AlkemioBackend> backend;
    alkemio::bridge::LiveAlkemioBackend *liveBackendRaw = nullptr;

#ifdef ALKEMIO_HAS_CPP_BRIDGE
    if (!useDemo) {
        const QString dataRoot = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
        auto live = std::make_unique<alkemio::bridge::LiveAlkemioBackend>(
            dataRoot,
            []() {
                return alkemio::platform::createSecureStoreShim();
            });
        liveBackendRaw = live.get();
        backend = std::move(live);
    }
#endif
    if (!backend) {
        backend = std::make_unique<alkemio::bridge::MockAlkemioBackend>(startAuth);
    }

    alkemio::bridge::AlkemioController controller(std::move(backend), std::move(platform));
    controller.setPersistLayoutEnabled(!useDemo);
    if (!useDemo) {
        controller.loadLayoutSettings();
    }
    if (liveBackendRaw) {
        QObject::connect(&app, &QCoreApplication::aboutToQuit, liveBackendRaw,
                         &alkemio::bridge::LiveAlkemioBackend::shutdownSync);
    }
    controller.setThemePreference(cli.theme, cli.themeExplicit);
    auto syncQuitOnLastWindow = [&app, &controller]() {
        // Keep app alive when main window hides to system tray while pop-out document windows close.
        app.setQuitOnLastWindowClosed(!(controller.closeToTray() && controller.trayAvailable()));
    };
    syncQuitOnLastWindow();
    QObject::connect(&controller, &alkemio::bridge::AlkemioController::preferencesChanged,
                     &app, syncQuitOnLastWindow);
    controller.bootstrap();
    if (scene == QLatin1String("media") ||
        scene == QLatin1String("group-info") ||
        scene == QLatin1String("inspector-shared-media") ||
        scene == QLatin1String("inspector-shared-links")) {
        controller.selectRoom(QStringLiteral("room-core-team"));
    }
    if (useDemo && scene == QLatin1String("profile-edit-avatar")) {
        // Pre-upload demo avatar so Visual QA verifies the 80 px circular photo + Remove Photo button.
        QFile iconFile(QStringLiteral(":/qt/qml/Alkemio/Clarity/resources/branding/alkemio-icon-512.png"));
        if (iconFile.open(QIODevice::ReadOnly)) {
            const QByteArray bytes = iconFile.readAll();
            controller.backend()->uploadMyAvatar(
                bytes, QStringLiteral("image/png"), QStringLiteral("avatar.png"), 1.0,
                [](alkemio::bridge::BackendResult<alkemio::bridge::ActorProfileDto>) {});
            controller.refreshMyProfile();
        }
    }

    const bool startMinimized = cli.minimized && controller.trayAvailable();

    alkemio::board::registerBoardQmlTypes();
    alkemio::bridge::registerSpellCheckQmlTypes();

    class CallVideoFrameImageProvider final : public QQuickImageProvider {
    public:
        explicit CallVideoFrameImageProvider(alkemio::calls::CallVideoHub *hub)
            : QQuickImageProvider(QQuickImageProvider::Image), m_hub(hub) {}
        QImage requestImage(const QString &id, QSize *size, const QSize &requestedSize) override {
            if (!m_hub) return {};
            const QString withoutQuery = id.section(QLatin1Char('?'), 0, 0);
            const QString kind = withoutQuery.section(QLatin1Char('/'), 0, 0);
            const QString encodedParticipant = withoutQuery.section(QLatin1Char('/'), 1);
            const QString participantId = QUrl::fromPercentEncoding(encodedParticipant.toUtf8());
            const bool isScreen = (kind == QLatin1String("screen"));
            QImage img = m_hub->latestFrameImage(participantId, isScreen);
            if (!img.isNull() && requestedSize.isValid() && !requestedSize.isEmpty()) {
                img = img.scaled(requestedSize, Qt::KeepAspectRatio, Qt::SmoothTransformation);
            }
            if (size) {
                *size = img.size();
            }
            return img;
        }
    private:
        alkemio::calls::CallVideoHub *m_hub = nullptr;
    };

    QQmlApplicationEngine engine;
    engine.addImageProvider(QStringLiteral("alkemio-media"),
                            new alkemio::bridge::MediaImageProvider(controller.backend()));
    engine.addImageProvider(QStringLiteral("alkemio-icon"),
                            new alkemio::bridge::LucideIconProvider());
    engine.addImageProvider(QStringLiteral("alkemio-call-frame"),
                            new CallVideoFrameImageProvider(controller.videoHub()));
    engine.addImageProvider(QStringLiteral("alkemio-pdf"),
                            new alkemio::bridge::PdfPageImageProvider());
    engine.rootContext()->setContextProperty(QStringLiteral("AlkemioApp"), &controller);
    engine.rootContext()->setContextProperty(QStringLiteral("AlkemioInitialScene"), scene);
    engine.rootContext()->setContextProperty(QStringLiteral("AlkemioInitialWidth"), initialWidth);
    engine.rootContext()->setContextProperty(QStringLiteral("AlkemioInitialHeight"), initialHeight);
    engine.rootContext()->setContextProperty(QStringLiteral("AlkemioStartMinimized"), startMinimized);

    QObject::connect(&engine, &QQmlApplicationEngine::objectCreationFailed,
                     &app, []() { QCoreApplication::exit(1); },
                     Qt::QueuedConnection);

    engine.loadFromModule("Alkemio.App", "Main");
    if (engine.rootObjects().isEmpty()) {
        return 1;
    }

    const QString capturePath = cli.capturePath;
    if (!capturePath.isEmpty()) {
        auto *rootWindow = qobject_cast<QQuickWindow *>(engine.rootObjects().first());
        if (!rootWindow) {
            std::cerr << "Root object is not a QQuickWindow\n";
            return 2;
        }
        const bool captureSettingsWin =
            scene == QLatin1String("settings-general") ||
            scene == QLatin1String("settings-notifications") ||
            scene == QLatin1String("settings-privacy-account");
        const bool captureMemoWin = (scene == QLatin1String("memo-popout"));
        const bool captureBoardWin =
            (scene == QLatin1String("whiteboard-viewer") || scene == QLatin1String("whiteboard-edit"));
        const bool captureCallWin = (scene == QLatin1String("call-undocked-chat"));
        const bool captureWopiWin =
            (scene == QLatin1String("wopi-office") || scene == QLatin1String("wopi-office-readonly"));
        const bool capturePdfWin = (scene == QLatin1String("pdf-popout"));
        auto doCapture = [rootWindow, captureSettingsWin, captureMemoWin, captureBoardWin, captureCallWin, captureWopiWin, capturePdfWin, capturePath]() {
            QQuickWindow *targetWindow = rootWindow;
            if (captureSettingsWin) {
                if (auto *sw = rootWindow->findChild<QQuickWindow *>(QStringLiteral("settingsWindow"))) {
                    targetWindow = sw;
                }
            } else if (captureMemoWin || captureBoardWin || captureCallWin || captureWopiWin || capturePdfWin) {
                const QString wantName = capturePdfWin
                    ? QStringLiteral("pdfDocumentWindow")
                    : (captureWopiWin
                           ? QStringLiteral("wopiDocumentWindow")
                           : (captureCallWin
                                  ? QStringLiteral("callWindow")
                                  : (captureBoardWin ? QStringLiteral("whiteboardWindow")
                                                     : QStringLiteral("documentWindow"))));
                for (QWindow *w : QGuiApplication::topLevelWindows()) {
                    if (auto *qw = qobject_cast<QQuickWindow *>(w);
                        qw && qw->objectName() == wantName) {
                        targetWindow = qw;
                        break;
                    }
                }
            }
            QDir().mkpath(QFileInfo(capturePath).path());
            const QImage frame = targetWindow->grabWindow();
            if (frame.isNull() || !frame.save(capturePath)) {
                std::cerr << "Failed to capture scene to " << capturePath.toStdString() << "\n";
                QCoreApplication::exit(3);
                return;
            }
            std::cout << "Captured " << frame.width() << "x" << frame.height()
                      << " -> " << capturePath.toStdString() << "\n";
            QCoreApplication::exit(0);
        };
        if (capturePdfWin) {
            auto *poll = new QTimer(&app);
            poll->setInterval(50);
            auto attempts = std::make_shared<int>(0);
            QObject::connect(poll, &QTimer::timeout, &app, [poll, attempts, doCapture]() {
                ++(*attempts);
                bool ready = false;
                for (QWindow *w : QGuiApplication::topLevelWindows()) {
                    if (auto *qw = qobject_cast<QQuickWindow *>(w);
                        qw && qw->objectName() == QLatin1String("pdfDocumentWindow")) {
                        if (auto *img = qw->findChild<QObject *>(QStringLiteral("pdfPageImage_0"))) {
                            if (img->property("status").toInt() == 1) { // Image.Ready
                                ready = true;
                            }
                        }
                        break;
                    }
                }
                if (ready || *attempts >= 60) {
                    poll->stop();
                    QTimer::singleShot(80, poll, doCapture);
                }
            });
            poll->start();
        } else {
            QTimer::singleShot(360, &app, doCapture);
        }
    }

    return app.exec();
}
