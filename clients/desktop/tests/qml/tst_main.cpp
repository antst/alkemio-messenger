#include "bridge/LucideIconProvider.h"

#include <QGuiApplication>
#include <QQmlEngine>
#include <QQuickStyle>
#include <QtQuickTest>

namespace {

class QuickTestSetup : public QObject {
    Q_OBJECT
public:
    QuickTestSetup() = default;

public slots:
    void applicationAvailable() {
        QQuickStyle::setStyle(QStringLiteral("Basic"));
    }

    void qmlEngineAvailable(QQmlEngine *engine) {
        engine->addImageProvider(QStringLiteral("alkemio-icon"),
                                 new alkemio::bridge::LucideIconProvider());
    }
};

} // namespace

QUICK_TEST_MAIN_WITH_SETUP(alkemio_clarity_qml, QuickTestSetup)
#include "tst_main.moc"
