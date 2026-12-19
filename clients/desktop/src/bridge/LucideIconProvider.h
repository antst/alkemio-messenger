#pragma once

#include <QQuickImageProvider>

namespace alkemio::bridge {

/// Crisp vector Lucide SVG icon provider (`image://alkemio-icon/<name>.svg?color=#RRGGBB`)
/// reading directly from `:/Alkemio/icons/lucide/<name>.svg`, substituting `currentColor`
/// with the exact Clarity token color, and rasterizing at exact device-pixel dimensions.
class LucideIconProvider final : public QQuickImageProvider {
public:
    LucideIconProvider();

    QImage requestImage(const QString &id, QSize *size, const QSize &requestedSize) override;
};

} // namespace alkemio::bridge
