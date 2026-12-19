#include "bridge/AlkemioController.h"
#include "bridge/LiveAlkemioBackend.h"
#include "bridge/LucideIconProvider.h"
#include "bridge/MediaImageProvider.h"
#include "bridge/MockAlkemioBackend.h"
#include "platform/PlatformShim.h"

#include <QApplication>
#include <QCommandLineParser>
#include <QDir>
#include <QFileInfo>
#include <QImage>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QStandardPaths>
#include <QTimer>
#include <iostream>

int main(int argc, char *argv[]) {
    // Fractional HiDPI passthrough (Wayland & Windows 125%-150%, Clarity §7.2 & §8.1).
    QGuiApplication::setHighDpiScaleFactorRoundingPolicy(
        Qt::HighDpiScaleFactorRoundingPolicy::PassThrough);

    // Ignore platform QStyle palettes so the bespoke Clarity kit renders identically on Linux & Windows.
    QQuickStyle::setStyle(QStringLiteral("Basic"));

    QApplication app(argc, argv);
    app.setOrganizationName(QStringLiteral("Alkemio"));
    app.setApplicationName(QStringLiteral("Alkemio"));
    app.setDesktopFileName(QStringLiteral("io.alkem.messenger"));

    QCommandLineParser parser;
    parser.setApplicationDescription(QStringLiteral("Alkemio Desktop Messenger"));
    parser.addHelpOption();
    QCommandLineOption demoOpt(QStringLiteral("demo"), QStringLiteral("Start with mock demo data"));
    QCommandLineOption sceneOpt(QStringLiteral("scene"), QStringLiteral("Initial scene: signin | shell"), QStringLiteral("scene"));
    QCommandLineOption themeOpt(QStringLiteral("theme"), QStringLiteral("Theme override: system | light | dark"), QStringLiteral("theme"), QStringLiteral("system"));
    QCommandLineOption captureOpt(QStringLiteral("capture"), QStringLiteral("Render window to PNG and exit"), QStringLiteral("path"));
    parser.addOption(demoOpt);
    parser.addOption(sceneOpt);
    parser.addOption(themeOpt);
    parser.addOption(captureOpt);
    parser.process(app);

    const QString scene = parser.value(sceneOpt);
    const bool useDemo = parser.isSet(demoOpt);
    const bool startAuth = useDemo &&
                           (scene == QLatin1String("shell") ||
                            scene == QLatin1String("lightbox") ||
                            scene == QLatin1String("media") ||
                            scene == QLatin1String("reactor") ||
                            scene == QLatin1String("folders") ||
                            scene == QLatin1String("quickswitcher") ||
                            scene == QLatin1String("foldereditor"));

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
    if (liveBackendRaw) {
        QObject::connect(&app, &QCoreApplication::aboutToQuit, liveBackendRaw,
                         &alkemio::bridge::LiveAlkemioBackend::shutdownSync);
    }
    controller.setThemePreference(parser.value(themeOpt));
    controller.bootstrap();
    if (scene == QLatin1String("media")) {
        controller.selectRoom(QStringLiteral("room-core-team"));
    }

    QQmlApplicationEngine engine;
    engine.addImageProvider(QStringLiteral("alkemio-media"),
                            new alkemio::bridge::MediaImageProvider(controller.backend()));
    engine.addImageProvider(QStringLiteral("alkemio-icon"),
                            new alkemio::bridge::LucideIconProvider());
    engine.rootContext()->setContextProperty(QStringLiteral("AlkemioApp"), &controller);
    engine.rootContext()->setContextProperty(QStringLiteral("AlkemioInitialScene"), scene);

    QObject::connect(&engine, &QQmlApplicationEngine::objectCreationFailed,
                     &app, []() { QCoreApplication::exit(1); },
                     Qt::QueuedConnection);

    engine.loadFromModule("Alkemio.App", "Main");
    if (engine.rootObjects().isEmpty()) {
        return 1;
    }

    const QString capturePath = parser.value(captureOpt);
    if (!capturePath.isEmpty()) {
        auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().first());
        if (!window) {
            std::cerr << "Root object is not a QQuickWindow\n";
            return 2;
        }
        QTimer::singleShot(250, &app, [window, capturePath]() {
            QDir().mkpath(QFileInfo(capturePath).path());
            const QImage frame = window->grabWindow();
            if (frame.isNull() || !frame.save(capturePath)) {
                std::cerr << "Failed to capture scene to " << capturePath.toStdString() << "\n";
                QCoreApplication::exit(3);
                return;
            }
            std::cout << "Captured " << frame.width() << "x" << frame.height()
                      << " -> " << capturePath.toStdString() << "\n";
            QCoreApplication::exit(0);
        });
    }

    return app.exec();
}
