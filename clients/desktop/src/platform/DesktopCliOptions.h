#pragma once

#include <QCommandLineParser>
#include <QString>
#include <QStringList>

namespace alkemio::platform {

struct DesktopCliOptions {
    bool demo = false;
    bool minimized = false;
    bool themeExplicit = false;
    QString scene;
    QString theme = QStringLiteral("system");
    int width = 1280;
    int height = 820;
    QString capturePath;
};

/// Configures the canonical CLI parser for `alkemio-desktop` (shared with C++ unit tests
/// so autostart `--minimized` and QA flags never drift from production parsing).
inline void configureDesktopCliParser(QCommandLineParser &parser) {
    parser.setApplicationDescription(QStringLiteral("Alkemio Desktop Messenger"));
    parser.addHelpOption();
    parser.addOption(QCommandLineOption(
        QStringLiteral("demo"), QStringLiteral("Start with mock demo data")));
    parser.addOption(QCommandLineOption(
        QStringLiteral("minimized"), QStringLiteral("Start hidden in the system tray if available")));
    parser.addOption(QCommandLineOption(
        QStringLiteral("scene"), QStringLiteral("Initial visual QA scene"), QStringLiteral("scene")));
    parser.addOption(QCommandLineOption(
        QStringLiteral("theme"), QStringLiteral("Theme override: system | light | dark"),
        QStringLiteral("theme"), QStringLiteral("system")));
    parser.addOption(QCommandLineOption(
        QStringLiteral("width"), QStringLiteral("Initial window width"),
        QStringLiteral("px"), QStringLiteral("1280")));
    parser.addOption(QCommandLineOption(
        QStringLiteral("height"), QStringLiteral("Initial window height"),
        QStringLiteral("px"), QStringLiteral("820")));
    parser.addOption(QCommandLineOption(
        QStringLiteral("capture"), QStringLiteral("Render window to PNG and exit"),
        QStringLiteral("path")));
}

inline bool parseDesktopCliArgs(const QStringList &args, DesktopCliOptions &out, QString *errorText = nullptr) {
    QCommandLineParser parser;
    configureDesktopCliParser(parser);
    if (!parser.parse(args)) {
        if (errorText) {
            *errorText = parser.errorText();
        }
        return false;
    }
    out.demo = parser.isSet(QStringLiteral("demo"));
    out.minimized = parser.isSet(QStringLiteral("minimized"));
    out.scene = parser.value(QStringLiteral("scene"));
    out.theme = parser.value(QStringLiteral("theme"));
    out.themeExplicit = parser.isSet(QStringLiteral("theme"));
    out.width = qMax(1040, parser.value(QStringLiteral("width")).toInt());
    out.height = qMax(620, parser.value(QStringLiteral("height")).toInt());
    out.capturePath = parser.value(QStringLiteral("capture"));
    return true;
}

} // namespace alkemio::platform
