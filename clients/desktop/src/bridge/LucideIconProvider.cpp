#include "bridge/LucideIconProvider.h"

#include <QColor>
#include <QFile>
#include <QPainter>
#include <QSvgRenderer>
#include <QUrl>
#include <QUrlQuery>

namespace alkemio::bridge {

LucideIconProvider::LucideIconProvider() : QQuickImageProvider(QQuickImageProvider::Image) {}

QImage LucideIconProvider::requestImage(const QString &id,
                                        QSize *size,
                                        const QSize &requestedSize) {
    // Expected id: "<name>.svg?color=%23RRGGBB" (or full "qrc:/Alkemio/icons/lucide/<name>.svg?color=...")
    const int queryPos = id.indexOf(QLatin1Char('?'));
    QString iconPart = (queryPos >= 0) ? id.left(queryPos) : id;
    const QString queryPart = (queryPos >= 0) ? id.mid(queryPos + 1) : QString();

    if (iconPart.startsWith(QLatin1String("qrc:/"))) {
        iconPart = iconPart.mid(4); // -> "/Alkemio/icons/lucide/..."
    }
    if (!iconPart.startsWith(QLatin1String("/Alkemio/icons/lucide/"))) {
        if (!iconPart.endsWith(QLatin1String(".svg"))) {
            iconPart += QStringLiteral(".svg");
        }
        iconPart = QStringLiteral("/Alkemio/icons/lucide/") + iconPart;
    }

    QFile file(QLatin1Char(':') + iconPart);
    if (!file.open(QIODevice::ReadOnly)) {
        return {};
    }

    QByteArray svgBytes = file.readAll();

    const QUrlQuery query(queryPart);
    const QString rawColor = QUrl::fromPercentEncoding(query.queryItemValue(QStringLiteral("color")).toUtf8());
    const QColor tint = rawColor.isEmpty() ? QColor(Qt::black) : QColor(rawColor);
    if (tint.isValid()) {
        const QByteArray hex = tint.name(QColor::HexRgb).toUtf8();
        svgBytes.replace("currentColor", hex);
    }

    QSvgRenderer renderer(svgBytes);
    if (!renderer.isValid()) {
        return {};
    }

    const int targetW = (requestedSize.width() > 0) ? requestedSize.width() : 24;
    const int targetH = (requestedSize.height() > 0) ? requestedSize.height() : targetW;
    QImage img(targetW, targetH, QImage::Format_ARGB32_Premultiplied);
    img.fill(Qt::transparent);

    QPainter painter(&img);
    painter.setRenderHint(QPainter::Antialiasing, true);
    painter.setRenderHint(QPainter::SmoothPixmapTransform, true);
    if (tint.isValid() && tint.alphaF() < 0.999) {
        painter.setOpacity(tint.alphaF());
    }
    renderer.render(&painter, QRectF(0, 0, targetW, targetH));
    painter.end();

    if (size) {
        *size = img.size();
    }
    return img;
}

} // namespace alkemio::bridge
