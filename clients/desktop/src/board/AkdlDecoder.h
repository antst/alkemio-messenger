#pragma once

#include "bridge/BackendTypes.h"

#include <QByteArray>
#include <QColor>
#include <QHash>
#include <QImage>
#include <QPainter>
#include <QString>
#include <QVector>
#include <cstdint>
#include <variant>

namespace alkemio::board {

struct AkdlColor {
    std::uint8_t r = 0;
    std::uint8_t g = 0;
    std::uint8_t b = 0;
    std::uint8_t a = 255;

    QColor toQColor() const { return QColor(r, g, b, a); }
    bool operator==(const AkdlColor &) const = default;
};

struct AkdlPathBeginOp {
    std::uint8_t fillRule = 0; // 0 = nonzero, 1 = even-odd
};
struct AkdlMoveOp {
    double x = 0.0;
    double y = 0.0;
};
struct AkdlLineOp {
    double x = 0.0;
    double y = 0.0;
};
struct AkdlQuadOp {
    double cx = 0.0;
    double cy = 0.0;
    double x = 0.0;
    double y = 0.0;
};
struct AkdlCubicOp {
    double c1x = 0.0;
    double c1y = 0.0;
    double c2x = 0.0;
    double c2y = 0.0;
    double x = 0.0;
    double y = 0.0;
};
struct AkdlCloseOp {};
struct AkdlFillOp {
    AkdlColor color;
};
struct AkdlStrokeOp {
    AkdlColor color;
    double width = 1.0;
    std::uint8_t cap = 0;  // 0=butt, 1=round, 2=square
    std::uint8_t join = 0; // 0=miter, 1=round, 2=bevel
    QVector<double> dashes;
    double phase = 0.0;
};
struct AkdlTextLineOp {
    std::uint16_t font = 2;
    double size = 16.0;
    AkdlColor color;
    double x = 0.0;
    double baseline = 0.0;
    double width = 0.0;
    std::uint8_t align = 0; // 0=left, 1=center, 2=right
    QString text;
};
struct AkdlImageOp {
    QString fileId;
    alkemio::bridge::BoardRectDto dst;
    alkemio::bridge::BoardRectDto crop;
    std::uint8_t flip = 0; // bit 0 = flipH, bit 1 = flipV
};
struct AkdlPlaceholderOp {
    std::uint8_t kind = 0; // 0=pending image, 1=failed image, 2=embed
    alkemio::bridge::BoardRectDto rect;
    QString label;
};
struct AkdlTileFillOp {
    AkdlColor color;
    double size = 12.0;
    double angle = 0.0; // radians
    double width = 1.0;
    double edgeY = 6.0;
    double middleY = 6.0;
    bool zigzag = false;
};

using AkdlOp = std::variant<
    AkdlPathBeginOp,
    AkdlMoveOp,
    AkdlLineOp,
    AkdlQuadOp,
    AkdlCubicOp,
    AkdlCloseOp,
    AkdlFillOp,
    AkdlStrokeOp,
    AkdlTextLineOp,
    AkdlImageOp,
    AkdlPlaceholderOp,
    AkdlTileFillOp>;

struct AkdlStream {
    std::uint16_t version = 1;
    QVector<AkdlOp> ops;
};

struct AkdlDecodeResult {
    bool ok = false;
    AkdlStream stream;
    QString error;
};

struct AkdlPaintContext {
    const QHash<QString, QImage> *images = nullptr;
    bool darkMode = false;
    double pixelScale = 1.0;
};

/// Decodes an AKDL v1 or v2 binary display-list stream with strict bounds & finiteness validation.
AkdlDecodeResult decodeAkdl(const QByteArray &bytes);

/// Encodes operations into canonical AKDL v1 (no TileFill) or v2 (with TileFill) bytes.
QByteArray encodeAkdl(const QVector<AkdlOp> &ops);

/// Maps Excalidraw font ID (`u16`) to a native Qt `QFont` configured at `pixelSize`.
QFont excalidrawFontForId(std::uint16_t fontId, double pixelSize);

/// Executes a decoded AKDL v1/v2 stream into `painter` in the draw item's local coordinate system.
/// Uses native clipped `QBrush(QPixmap)` pattern tiling with `QTransform` rotation for `TILE_FILL`.
void paintAkdlStream(QPainter &painter, const AkdlStream &stream, const AkdlPaintContext &ctx);

} // namespace alkemio::board
