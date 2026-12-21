#include "board/WhiteboardCanvasItem.h"
#include "bridge/LucideIconProvider.h"

#include <QGuiApplication>
#include <QImage>
#include <QQmlEngine>
#include <QQuickImageProvider>
#include <QQuickStyle>
#include <QtQuickTest>

namespace {

class StubMediaProvider final : public QQuickImageProvider {
public:
    StubMediaProvider() : QQuickImageProvider(QQuickImageProvider::Image) {}
    QImage requestImage(const QString & /*id*/, QSize *size, const QSize &requestedSize) override {
        const QSize s = requestedSize.isValid() ? requestedSize : QSize(16, 16);
        QImage img(s, QImage::Format_ARGB32);
        img.fill(QColor(QStringLiteral("#0B7285")));
        if (size) {
            *size = img.size();
        }
        return img;
    }
};

class QuickTestSetup : public QObject {
    Q_OBJECT
public:
    QuickTestSetup() = default;

public slots:
    void applicationAvailable() {
        QQuickStyle::setStyle(QStringLiteral("Basic"));
    }

    void qmlEngineAvailable(QQmlEngine *engine) {
        alkemio::board::registerBoardQmlTypes();
        engine->addImageProvider(QStringLiteral("alkemio-icon"),
                                 new alkemio::bridge::LucideIconProvider());
        engine->addImageProvider(QStringLiteral("alkemio-media"),
                                 new StubMediaProvider());
    }
};

} // namespace

QUICK_TEST_MAIN_WITH_SETUP(alkemio_clarity_qml, QuickTestSetup)
#include "tst_main.moc"
