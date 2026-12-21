#include "board/AkdlDecoder.h"

#include <QBrush>
#include <QCache>
#include <QFont>
#include <QFontMetricsF>
#include <QPainterPath>
#include <QPen>
#include <QPixmap>
#include <QStringDecoder>
#include <QTransform>
#include <QtMath>
#include <cmath>
#include <cstring>

namespace alkemio::board {

namespace {

class ByteReader {
public:
    explicit ByteReader(const QByteArray &buf)
        : m_data(reinterpret_cast<const std::uint8_t *>(buf.constData())),
          m_size(static_cast<std::size_t>(buf.size())) {}

    std::size_t remaining() const { return m_size - m_pos; }
    bool atEnd() const { return m_pos >= m_size; }

    bool readBytes(std::uint8_t *dst, std::size_t n) {
        if (n > remaining()) {
            return false;
        }
        std::memcpy(dst, m_data + m_pos, n);
        m_pos += n;
        return true;
    }

    bool readU8(std::uint8_t &out) { return readBytes(&out, 1); }

    bool readVariant(std::uint8_t maxVal, std::uint8_t &out) {
        if (!readU8(out) || out > maxVal) {
            return false;
        }
        return true;
    }

    bool readU16LE(std::uint16_t &out) {
        std::uint8_t b[2];
        if (!readBytes(b, 2)) {
            return false;
        }
        out = static_cast<std::uint16_t>(b[0]) | (static_cast<std::uint16_t>(b[1]) << 8);
        return true;
    }

    bool readU32LE(std::uint32_t &out) {
        std::uint8_t b[4];
        if (!readBytes(b, 4)) {
            return false;
        }
        out = static_cast<std::uint32_t>(b[0]) |
              (static_cast<std::uint32_t>(b[1]) << 8) |
              (static_cast<std::uint32_t>(b[2]) << 16) |
              (static_cast<std::uint32_t>(b[3]) << 24);
        return true;
    }

    bool readF64LE(double &out) {
        std::uint8_t b[8];
        if (!readBytes(b, 8)) {
            return false;
        }
        std::uint64_t bits = 0;
        for (int i = 0; i < 8; ++i) {
            bits |= static_cast<std::uint64_t>(b[i]) << (i * 8);
        }
        double val = 0.0;
        std::memcpy(&val, &bits, sizeof(val));
        if (!std::isfinite(val)) {
            return false;
        }
        out = val;
        return true;
    }

    bool readNonNegativeF64(double &out) {
        return readF64LE(out) && out >= 0.0;
    }

    bool readColor(AkdlColor &out) {
        std::uint8_t b[4];
        if (!readBytes(b, 4)) {
            return false;
        }
        out = AkdlColor{b[0], b[1], b[2], b[3]};
        return true;
    }

    bool readRect(alkemio::bridge::BoardRectDto &out) {
        if (!readF64LE(out.x) || !readF64LE(out.y) ||
            !readF64LE(out.width) || !readF64LE(out.height)) {
            return false;
        }
        return std::isfinite(out.x) && std::isfinite(out.y) &&
               out.width >= 0.0 && out.height >= 0.0 &&
               std::isfinite(out.x + out.width) && std::isfinite(out.y + out.height);
    }

    bool readUtf8(QString &out) {
        std::uint32_t len = 0;
        if (!readU32LE(len) || len > remaining()) {
            return false;
        }
        const char *ptr = reinterpret_cast<const char *>(m_data + m_pos);
        m_pos += len;
        QStringDecoder decoder(QStringDecoder::Utf8,
                               QStringDecoder::Flag::Stateless | QStringDecoder::Flag::ConvertInitialBom);
        QString decoded = decoder.decode(QByteArrayView(ptr, static_cast<qsizetype>(len)));
        if (decoder.hasError()) {
            return false;
        }
        out = std::move(decoded);
        return true;
    }

private:
    const std::uint8_t *m_data = nullptr;
    std::size_t m_size = 0;
    std::size_t m_pos = 0;
};

void appendU16LE(QByteArray &out, std::uint16_t v) {
    out.append(static_cast<char>(v & 0xFF));
    out.append(static_cast<char>((v >> 8) & 0xFF));
}

void appendU32LE(QByteArray &out, std::uint32_t v) {
    out.append(static_cast<char>(v & 0xFF));
    out.append(static_cast<char>((v >> 8) & 0xFF));
    out.append(static_cast<char>((v >> 16) & 0xFF));
    out.append(static_cast<char>((v >> 24) & 0xFF));
}

void appendF64LE(QByteArray &out, double v) {
    std::uint64_t bits = 0;
    std::memcpy(&bits, &v, sizeof(bits));
    for (int i = 0; i < 8; ++i) {
        out.append(static_cast<char>((bits >> (i * 8)) & 0xFF));
    }
}

void appendColor(QByteArray &out, const AkdlColor &c) {
    out.append(static_cast<char>(c.r));
    out.append(static_cast<char>(c.g));
    out.append(static_cast<char>(c.b));
    out.append(static_cast<char>(c.a));
}

void appendRect(QByteArray &out, const alkemio::bridge::BoardRectDto &r) {
    appendF64LE(out, r.x);
    appendF64LE(out, r.y);
    appendF64LE(out, r.width);
    appendF64LE(out, r.height);
}

void appendUtf8(QByteArray &out, const QString &s) {
    const QByteArray utf8 = s.toUtf8();
    appendU32LE(out, static_cast<std::uint32_t>(utf8.size()));
    out.append(utf8);
}

Qt::PenCapStyle mapCap(std::uint8_t cap) {
    switch (cap) {
    case 1: return Qt::RoundCap;
    case 2: return Qt::SquareCap;
    default: return Qt::FlatCap;
    }
}

Qt::PenJoinStyle mapJoin(std::uint8_t join) {
    switch (join) {
    case 1: return Qt::RoundJoin;
    case 2: return Qt::BevelJoin;
    default: return Qt::MiterJoin;
    }
}

// Small process-local GUI-thread tile pixmap cache for crisp, allocation-free `TILE_FILL` panning/zooming.
QPixmap cachedTilePixmap(const AkdlTileFillOp &tile, double tileScale) {
    static QCache<QString, QPixmap> s_tileCache(128);
    const int quantScale = qBound(1, static_cast<int>(std::ceil(tileScale * 2.0)), 8); // 0.5x steps up to 4.0x
    const double effScale = quantScale * 0.5;
    const QString key = QStringLiteral("%1:%2:%3:%4:%5:%6:%7:%8:%9")
                            .arg(tile.color.r)
                            .arg(tile.color.g)
                            .arg(tile.color.b)
                            .arg(tile.color.a)
                            .arg(qRound64(tile.size * 100.0))
                            .arg(qRound64(tile.width * 100.0))
                            .arg(qRound64(tile.edgeY * 100.0))
                            .arg(qRound64(tile.middleY * 100.0))
                            .arg(tile.zigzag ? 1 : 0) +
                        QStringLiteral("@%1").arg(quantScale);
    if (auto *hit = s_tileCache.object(key)) {
        return *hit;
    }

    const int px = qBound(4, static_cast<int>(std::round(tile.size * effScale)), 512);
    const double actualScale = static_cast<double>(px) / tile.size;
    QPixmap pm(px, px);
    pm.fill(Qt::transparent);

    QPainter tp(&pm);
    tp.setRenderHint(QPainter::Antialiasing, true);
    tp.scale(actualScale, actualScale);

    QPen pen(tile.color.toQColor(), tile.width, Qt::SolidLine, Qt::FlatCap, Qt::RoundJoin);
    tp.setPen(pen);
    tp.setBrush(Qt::NoBrush);

    auto drawCellStroke = [&](double yOffset) {
        QPainterPath p;
        p.moveTo(0.0, tile.edgeY + yOffset);
        if (tile.zigzag) {
            p.lineTo(tile.size * 0.5, tile.middleY + yOffset);
            p.lineTo(tile.size, tile.edgeY + yOffset);
        } else {
            p.quadTo(tile.size * 0.5, tile.middleY + yOffset, tile.size, tile.edgeY + yOffset);
        }
        tp.drawPath(p);
    };

    // Draw main cell stroke plus wrapped neighbor offsets if stroke thickness touches top/bottom tile edge.
    drawCellStroke(0.0);
    const double halfW = tile.width * 0.6;
    if (std::min(tile.edgeY, tile.middleY) - halfW < 0.0) {
        drawCellStroke(tile.size);
    }
    if (std::max(tile.edgeY, tile.middleY) + halfW > tile.size) {
        drawCellStroke(-tile.size);
    }
    tp.end();

    s_tileCache.insert(key, new QPixmap(pm));
    return pm;
}

} // namespace

AkdlDecodeResult decodeAkdl(const QByteArray &bytes) {
    if (bytes.size() < 6 || std::memcmp(bytes.constData(), "AKDL", 4) != 0) {
        return {false, {}, QStringLiteral("unknown AKDL header")};
    }

    ByteReader reader(bytes);
    std::uint8_t magic[4];
    (void)reader.readBytes(magic, 4);

    std::uint16_t version = 0;
    if (!reader.readU16LE(version) || (version != 1 && version != 2)) {
        return {false, {}, QStringLiteral("unknown AKDL version")};
    }

    AkdlStream stream;
    stream.version = version;
    bool inPath = false;
    bool hasPoint = false;

    while (!reader.atEnd()) {
        std::uint8_t tag = 0;
        if (!reader.readU8(tag)) {
            return {false, {}, QStringLiteral("truncated AKDL operation")};
        }

        switch (tag) {
        case 1: { // PATH_BEGIN
            std::uint8_t rule = 0;
            if (!reader.readVariant(1, rule)) {
                return {false, {}, QStringLiteral("invalid AKDL fill rule")};
            }
            inPath = true;
            hasPoint = false;
            stream.ops.append(AkdlPathBeginOp{rule});
            break;
        }
        case 2: { // MOVE
            if (!inPath) {
                return {false, {}, QStringLiteral("MOVE outside path")};
            }
            AkdlMoveOp op;
            if (!reader.readF64LE(op.x) || !reader.readF64LE(op.y)) {
                return {false, {}, QStringLiteral("invalid AKDL MOVE")};
            }
            hasPoint = true;
            stream.ops.append(op);
            break;
        }
        case 3: { // LINE
            if (!hasPoint) {
                return {false, {}, QStringLiteral("LINE without active point")};
            }
            AkdlLineOp op;
            if (!reader.readF64LE(op.x) || !reader.readF64LE(op.y)) {
                return {false, {}, QStringLiteral("invalid AKDL LINE")};
            }
            stream.ops.append(op);
            break;
        }
        case 4: { // QUAD
            if (!hasPoint) {
                return {false, {}, QStringLiteral("QUAD without active point")};
            }
            AkdlQuadOp op;
            if (!reader.readF64LE(op.cx) || !reader.readF64LE(op.cy) ||
                !reader.readF64LE(op.x) || !reader.readF64LE(op.y)) {
                return {false, {}, QStringLiteral("invalid AKDL QUAD")};
            }
            stream.ops.append(op);
            break;
        }
        case 5: { // CUBIC
            if (!hasPoint) {
                return {false, {}, QStringLiteral("CUBIC without active point")};
            }
            AkdlCubicOp op;
            if (!reader.readF64LE(op.c1x) || !reader.readF64LE(op.c1y) ||
                !reader.readF64LE(op.c2x) || !reader.readF64LE(op.c2y) ||
                !reader.readF64LE(op.x) || !reader.readF64LE(op.y)) {
                return {false, {}, QStringLiteral("invalid AKDL CUBIC")};
            }
            stream.ops.append(op);
            break;
        }
        case 6: { // CLOSE
            if (!hasPoint) {
                return {false, {}, QStringLiteral("CLOSE without active point")};
            }
            stream.ops.append(AkdlCloseOp{});
            break;
        }
        case 7: { // FILL
            if (!hasPoint) {
                return {false, {}, QStringLiteral("FILL without active point")};
            }
            AkdlFillOp op;
            if (!reader.readColor(op.color)) {
                return {false, {}, QStringLiteral("invalid AKDL FILL")};
            }
            stream.ops.append(op);
            break;
        }
        case 8: { // STROKE
            if (!hasPoint) {
                return {false, {}, QStringLiteral("STROKE without active point")};
            }
            AkdlStrokeOp op;
            std::uint32_t dashCount = 0;
            if (!reader.readColor(op.color) ||
                !reader.readNonNegativeF64(op.width) ||
                !reader.readVariant(2, op.cap) ||
                !reader.readVariant(2, op.join) ||
                !reader.readU32LE(dashCount)) {
                return {false, {}, QStringLiteral("invalid AKDL STROKE header")};
            }
            if (static_cast<std::size_t>(dashCount) > reader.remaining() / 8) {
                return {false, {}, QStringLiteral("truncated AKDL dash array")};
            }
            op.dashes.reserve(static_cast<qsizetype>(dashCount));
            for (std::uint32_t i = 0; i < dashCount; ++i) {
                double d = 0.0;
                if (!reader.readNonNegativeF64(d)) {
                    return {false, {}, QStringLiteral("invalid AKDL dash length")};
                }
                op.dashes.append(d);
            }
            if (!reader.readF64LE(op.phase)) {
                return {false, {}, QStringLiteral("invalid AKDL dash phase")};
            }
            stream.ops.append(std::move(op));
            break;
        }
        case 9: { // TEXT_LINE
            AkdlTextLineOp op;
            if (!reader.readU16LE(op.font) ||
                !reader.readNonNegativeF64(op.size) ||
                !reader.readColor(op.color) ||
                !reader.readF64LE(op.x) ||
                !reader.readF64LE(op.baseline) ||
                !reader.readNonNegativeF64(op.width) ||
                !reader.readVariant(2, op.align) ||
                !reader.readUtf8(op.text)) {
                return {false, {}, QStringLiteral("invalid AKDL TEXT_LINE")};
            }
            inPath = false;
            hasPoint = false;
            stream.ops.append(std::move(op));
            break;
        }
        case 10: { // IMAGE
            AkdlImageOp op;
            if (!reader.readUtf8(op.fileId) ||
                !reader.readRect(op.dst) ||
                !reader.readRect(op.crop) ||
                !reader.readVariant(3, op.flip)) {
                return {false, {}, QStringLiteral("invalid AKDL IMAGE")};
            }
            inPath = false;
            hasPoint = false;
            stream.ops.append(std::move(op));
            break;
        }
        case 11: { // PLACEHOLDER
            AkdlPlaceholderOp op;
            if (!reader.readVariant(2, op.kind) ||
                !reader.readRect(op.rect) ||
                !reader.readUtf8(op.label)) {
                return {false, {}, QStringLiteral("invalid AKDL PLACEHOLDER")};
            }
            inPath = false;
            hasPoint = false;
            stream.ops.append(std::move(op));
            break;
        }
        case 12: { // TILE_FILL (v2)
            if (version != 2 || !hasPoint) {
                return {false, {}, QStringLiteral("unexpected AKDL TILE_FILL")};
            }
            AkdlTileFillOp op;
            std::uint8_t zigzagByte = 0;
            if (!reader.readColor(op.color) ||
                !reader.readF64LE(op.size) ||
                !reader.readF64LE(op.angle) ||
                !reader.readF64LE(op.width) ||
                !reader.readF64LE(op.edgeY) ||
                !reader.readF64LE(op.middleY) ||
                !reader.readVariant(1, zigzagByte)) {
                return {false, {}, QStringLiteral("invalid AKDL TILE_FILL")};
            }
            op.zigzag = (zigzagByte != 0);
            if (op.size <= 0.0 || op.width <= 0.0 || op.width > op.size ||
                op.edgeY < 0.0 || op.edgeY > op.size ||
                op.middleY < 0.0 || op.middleY > op.size) {
                return {false, {}, QStringLiteral("invalid AKDL tile geometry")};
            }
            stream.ops.append(op);
            break;
        }
        default:
            return {false, {}, QStringLiteral("unexpected AKDL operation tag")};
        }
    }

    return {true, std::move(stream), {}};
}

QByteArray encodeAkdl(const QVector<AkdlOp> &ops) {
    bool needsV2 = false;
    for (const auto &op : ops) {
        if (std::holds_alternative<AkdlTileFillOp>(op)) {
            needsV2 = true;
            break;
        }
    }
    QByteArray out;
    out.append("AKDL", 4);
    appendU16LE(out, needsV2 ? 2 : 1);

    for (const auto &op : ops) {
        std::visit(
            [&out](const auto &v) {
                using T = std::decay_t<decltype(v)>;
                if constexpr (std::is_same_v<T, AkdlPathBeginOp>) {
                    out.append(static_cast<char>(1));
                    out.append(static_cast<char>(v.fillRule));
                } else if constexpr (std::is_same_v<T, AkdlMoveOp>) {
                    out.append(static_cast<char>(2));
                    appendF64LE(out, v.x);
                    appendF64LE(out, v.y);
                } else if constexpr (std::is_same_v<T, AkdlLineOp>) {
                    out.append(static_cast<char>(3));
                    appendF64LE(out, v.x);
                    appendF64LE(out, v.y);
                } else if constexpr (std::is_same_v<T, AkdlQuadOp>) {
                    out.append(static_cast<char>(4));
                    appendF64LE(out, v.cx);
                    appendF64LE(out, v.cy);
                    appendF64LE(out, v.x);
                    appendF64LE(out, v.y);
                } else if constexpr (std::is_same_v<T, AkdlCubicOp>) {
                    out.append(static_cast<char>(5));
                    appendF64LE(out, v.c1x);
                    appendF64LE(out, v.c1y);
                    appendF64LE(out, v.c2x);
                    appendF64LE(out, v.c2y);
                    appendF64LE(out, v.x);
                    appendF64LE(out, v.y);
                } else if constexpr (std::is_same_v<T, AkdlCloseOp>) {
                    out.append(static_cast<char>(6));
                } else if constexpr (std::is_same_v<T, AkdlFillOp>) {
                    out.append(static_cast<char>(7));
                    appendColor(out, v.color);
                } else if constexpr (std::is_same_v<T, AkdlStrokeOp>) {
                    out.append(static_cast<char>(8));
                    appendColor(out, v.color);
                    appendF64LE(out, v.width);
                    out.append(static_cast<char>(v.cap));
                    out.append(static_cast<char>(v.join));
                    appendU32LE(out, static_cast<std::uint32_t>(v.dashes.size()));
                    for (double d : v.dashes) {
                        appendF64LE(out, d);
                    }
                    appendF64LE(out, v.phase);
                } else if constexpr (std::is_same_v<T, AkdlTextLineOp>) {
                    out.append(static_cast<char>(9));
                    appendU16LE(out, v.font);
                    appendF64LE(out, v.size);
                    appendColor(out, v.color);
                    appendF64LE(out, v.x);
                    appendF64LE(out, v.baseline);
                    appendF64LE(out, v.width);
                    out.append(static_cast<char>(v.align));
                    appendUtf8(out, v.text);
                } else if constexpr (std::is_same_v<T, AkdlImageOp>) {
                    out.append(static_cast<char>(10));
                    appendUtf8(out, v.fileId);
                    appendRect(out, v.dst);
                    appendRect(out, v.crop);
                    out.append(static_cast<char>(v.flip));
                } else if constexpr (std::is_same_v<T, AkdlPlaceholderOp>) {
                    out.append(static_cast<char>(11));
                    out.append(static_cast<char>(v.kind));
                    appendRect(out, v.rect);
                    appendUtf8(out, v.label);
                } else if constexpr (std::is_same_v<T, AkdlTileFillOp>) {
                    out.append(static_cast<char>(12));
                    appendColor(out, v.color);
                    appendF64LE(out, v.size);
                    appendF64LE(out, v.angle);
                    appendF64LE(out, v.width);
                    appendF64LE(out, v.edgeY);
                    appendF64LE(out, v.middleY);
                    out.append(static_cast<char>(v.zigzag ? 1 : 0));
                }
            },
            op);
    }
    return out;
}

QFont excalidrawFontForId(std::uint16_t fontId, double pixelSize) {
    QFont f;
    switch (fontId) {
    case 3: // Cascadia / monospace
    case 8: // Comic Shanns mono
        f.setFamily(QStringLiteral("Liberation Mono"));
        f.setStyleHint(QFont::Monospace);
        break;
    case 2: // Helvetica / normal sans
    case 6: // Nunito
    case 7: // Lilita / sans
    case 9: // Liberation Sans
        f.setFamily(QStringLiteral("Liberation Sans"));
        f.setStyleHint(QFont::SansSerif);
        break;
    default: // Virgil / Excalifont hand-drawn fallback
        f.setFamily(QStringLiteral("DejaVu Sans"));
        f.setStyleHint(QFont::SansSerif);
        break;
    }
    f.setPixelSize(qMax(1, static_cast<int>(std::round(pixelSize))));
    return f;
}

void paintAkdlStream(QPainter &painter, const AkdlStream &stream, const AkdlPaintContext &ctx) {
    QPainterPath currentPath;

    for (const auto &op : stream.ops) {
        std::visit(
            [&](const auto &v) {
                using T = std::decay_t<decltype(v)>;
                if constexpr (std::is_same_v<T, AkdlPathBeginOp>) {
                    currentPath = QPainterPath();
                    currentPath.setFillRule(v.fillRule == 1 ? Qt::OddEvenFill : Qt::WindingFill);
                } else if constexpr (std::is_same_v<T, AkdlMoveOp>) {
                    currentPath.moveTo(v.x, v.y);
                } else if constexpr (std::is_same_v<T, AkdlLineOp>) {
                    currentPath.lineTo(v.x, v.y);
                } else if constexpr (std::is_same_v<T, AkdlQuadOp>) {
                    currentPath.quadTo(v.cx, v.cy, v.x, v.y);
                } else if constexpr (std::is_same_v<T, AkdlCubicOp>) {
                    currentPath.cubicTo(v.c1x, v.c1y, v.c2x, v.c2y, v.x, v.y);
                } else if constexpr (std::is_same_v<T, AkdlCloseOp>) {
                    currentPath.closeSubpath();
                } else if constexpr (std::is_same_v<T, AkdlFillOp>) {
                    painter.fillPath(currentPath, QBrush(v.color.toQColor()));
                } else if constexpr (std::is_same_v<T, AkdlTileFillOp>) {
                    // Native clipped QBrush(QPixmap) pattern tiling with QTransform rotation
                    // (zero per-line path loops across world extent).
                    const double scale = qBound(1.5, ctx.pixelScale * 2.0, 4.0);
                    const QPixmap tile = cachedTilePixmap(v, scale);
                    const double invScale = v.size / static_cast<double>(tile.width());
                    QBrush brush(tile);
                    QTransform xf;
                    xf.rotateRadians(v.angle);
                    xf.scale(invScale, invScale);
                    brush.setTransform(xf);
                    painter.fillPath(currentPath, brush);
                } else if constexpr (std::is_same_v<T, AkdlStrokeOp>) {
                    if (v.width <= 0.0 || v.color.a == 0) {
                        return;
                    }
                    QPen pen(v.color.toQColor(), v.width, Qt::SolidLine, mapCap(v.cap), mapJoin(v.join));
                    if (!v.dashes.isEmpty()) {
                        QVector<qreal> pattern;
                        pattern.reserve(v.dashes.size() + (v.dashes.size() % 2));
                        for (double d : v.dashes) {
                            pattern.append(qMax(0.01, d / v.width));
                        }
                        if (pattern.size() % 2 == 1) {
                            // Qt requires an even number of dash lengths; duplicate to match SVG spec.
                            const int n = pattern.size();
                            for (int i = 0; i < n; ++i) {
                                pattern.append(pattern.at(i));
                            }
                        }
                        pen.setDashPattern(pattern);
                        pen.setDashOffset(v.phase / v.width);
                    }
                    painter.strokePath(currentPath, pen);
                } else if constexpr (std::is_same_v<T, AkdlTextLineOp>) {
                    if (v.text.isEmpty() || v.size <= 0.0) {
                        return;
                    }
                    const QFont font = excalidrawFontForId(v.font, v.size);
                    painter.setFont(font);
                    painter.setPen(v.color.toQColor());
                    const QFontMetricsF fm(font);
                    const double advance = fm.horizontalAdvance(v.text);
                    double drawX = v.x;
                    if (v.align == 1) {
                        drawX = v.x - advance * 0.5;
                    } else if (v.align == 2) {
                        drawX = v.x - advance;
                    }
                    painter.drawText(QPointF(drawX, v.baseline), v.text);
                } else if constexpr (std::is_same_v<T, AkdlImageOp>) {
                    const QRectF dstRect(v.dst.x, v.dst.y, v.dst.width, v.dst.height);
                    const QImage *img = nullptr;
                    if (ctx.images) {
                        const auto it = ctx.images->constFind(v.fileId);
                        if (it != ctx.images->constEnd()) {
                            img = &it.value();
                        }
                    }
                    if (img && !img->isNull()) {
                        const double iw = static_cast<double>(img->width());
                        const double ih = static_cast<double>(img->height());
                        const QRectF srcRect = (v.crop.width > 0.0 && v.crop.height > 0.0)
                                                   ? QRectF(v.crop.x * iw, v.crop.y * ih,
                                                            v.crop.width * iw, v.crop.height * ih)
                                                   : QRectF(0.0, 0.0, iw, ih);
                        painter.save();
                        const bool flipH = (v.flip & 1) != 0;
                        const bool flipV = (v.flip & 2) != 0;
                        if (flipH || flipV) {
                            painter.translate(dstRect.center());
                            painter.scale(flipH ? -1.0 : 1.0, flipV ? -1.0 : 1.0);
                            painter.translate(-dstRect.center());
                        }
                        painter.drawImage(dstRect, *img, srcRect);
                        painter.restore();
                    } else {
                        painter.save();
                        painter.setPen(QPen(QColor(0x86, 0x8E, 0x96), 1.0));
                        painter.setBrush(ctx.darkMode ? QColor(0x25, 0x28, 0x2D) : QColor(0xF1, 0xF3, 0xF5));
                        painter.drawRoundedRect(dstRect, 6.0, 6.0);
                        painter.restore();
                    }
                } else if constexpr (std::is_same_v<T, AkdlPlaceholderOp>) {
                    const QRectF rect(v.rect.x, v.rect.y, v.rect.width, v.rect.height);
                    painter.save();
                    const QColor bg = (v.kind == 1) ? QColor(0xFD, 0xF2, 0xF2) : QColor(0xF1, 0xF3, 0xF5);
                    const QColor border = (v.kind == 1) ? QColor(0xD9, 0x2D, 0x20) : QColor(0x86, 0x8E, 0x96);
                    painter.setPen(QPen(border, 1.0, v.kind == 2 ? Qt::DashLine : Qt::SolidLine));
                    painter.setBrush(bg);
                    painter.drawRoundedRect(rect, 6.0, 6.0);
                    const QFont font = excalidrawFontForId(2, 12.0);
                    painter.setFont(font);
                    painter.setPen(QColor(0x46, 0x46, 0x4E));
                    const QString label = v.label.isEmpty()
                                              ? (v.kind == 2 ? QStringLiteral("Embedded content")
                                                             : (v.kind == 1 ? QStringLiteral("Couldn't load the image.")
                                                                            : QStringLiteral("Loading image\u2026")))
                                              : v.label;
                    painter.drawText(rect.adjusted(10.0, 8.0, -10.0, -8.0),
                                     Qt::AlignVCenter | Qt::AlignLeft | Qt::TextWordWrap, label);
                    painter.restore();
                }
            },
            op);
    }
}

} // namespace alkemio::board
