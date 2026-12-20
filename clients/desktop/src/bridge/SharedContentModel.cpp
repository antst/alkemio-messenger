#include "bridge/SharedContentModel.h"

#include <QDateTime>
#include <QUrl>
#include <QVariantMap>

namespace alkemio::bridge {

SharedContentModel::SharedContentModel(QObject *parent) : QAbstractListModel(parent) {}

int SharedContentModel::rowCount(const QModelIndex &parent) const {
    return parent.isValid() ? 0 : static_cast<int>(m_items.size());
}

QVariant SharedContentModel::data(const QModelIndex &index, int role) const {
    if (!index.isValid() || index.row() < 0 || index.row() >= m_items.size()) {
        return {};
    }
    const auto &it = m_items.at(index.row());
    switch (role) {
    case MessageIdRole: return it.messageId;
    case RoomIdRole: return it.roomId;
    case SenderIdRole: return it.senderId;
    case SenderNameRole: return it.senderName;
    case TimestampMsRole: return static_cast<qint64>(it.timestampMs);
    case TimeTextRole: return formatRelativeDate(it.timestampMs);
    case KindRole:
        switch (it.kind) {
        case SharedContentKind::Media: return QStringLiteral("media");
        case SharedContentKind::Files: return QStringLiteral("files");
        case SharedContentKind::Links: return QStringLiteral("links");
        }
        return QStringLiteral("media");
    case MediaKindRole: return it.mediaKind;
    case MxcUriRole: return it.mxcUri;
    case MimeTypeRole: return it.mimeType;
    case FilenameRole: return it.filename;
    case WidthRole: return it.width;
    case HeightRole: return it.height;
    case SizeBytesRole: return static_cast<qulonglong>(it.sizeBytes);
    case FileSizeTextRole: return formatFileSize(it.sizeBytes);
    case DurationMsRole: return static_cast<qulonglong>(it.durationMs);
    case DurationTextRole: return formatDuration(it.durationMs);
    case IsVoiceNoteRole: return it.isVoiceNote;
    case UrlRole: return it.url;
    case UrlDomainRole: return it.urlDomain;
    case TextSnippetRole: return it.textSnippet;
    }
    return {};
}

QHash<int, QByteArray> SharedContentModel::roleNames() const {
    return {
        {MessageIdRole, "messageId"},
        {RoomIdRole, "roomId"},
        {SenderIdRole, "senderId"},
        {SenderNameRole, "senderName"},
        {TimestampMsRole, "timestampMs"},
        {TimeTextRole, "timeText"},
        {KindRole, "kind"},
        {MediaKindRole, "mediaKind"},
        {MxcUriRole, "mxcUri"},
        {MimeTypeRole, "mimeType"},
        {FilenameRole, "filename"},
        {WidthRole, "width"},
        {HeightRole, "height"},
        {SizeBytesRole, "sizeBytes"},
        {FileSizeTextRole, "fileSizeText"},
        {DurationMsRole, "durationMs"},
        {DurationTextRole, "durationText"},
        {IsVoiceNoteRole, "isVoiceNote"},
        {UrlRole, "url"},
        {UrlDomainRole, "urlDomain"},
        {TextSnippetRole, "textSnippet"},
    };
}

void SharedContentModel::setLoading(bool loading) {
    if (m_loading == loading) {
        return;
    }
    m_loading = loading;
    emit stateChanged();
}

void SharedContentModel::setErrorMessage(const QString &error) {
    if (m_errorMessage == error) {
        return;
    }
    m_errorMessage = error;
    emit stateChanged();
}

void SharedContentModel::setItems(QVector<SharedContentItemDto> items, bool hasMore) {
    beginResetModel();
    m_items = std::move(items);
    m_hasMore = hasMore;
    m_errorMessage.clear();
    endResetModel();
    emit countChanged();
    emit stateChanged();
}

void SharedContentModel::appendItems(const QVector<SharedContentItemDto> &items, bool hasMore) {
    QVector<SharedContentItemDto> deduped;
    deduped.reserve(items.size());
    for (const auto &cand : items) {
        bool exists = false;
        for (const auto &cur : m_items) {
            if (cur.messageId == cand.messageId && cur.url == cand.url && cur.mxcUri == cand.mxcUri) {
                exists = true;
                break;
            }
        }
        if (!exists) {
            deduped.append(cand);
        }
    }
    if (!deduped.isEmpty()) {
        const int start = static_cast<int>(m_items.size());
        beginInsertRows(QModelIndex(), start, start + static_cast<int>(deduped.size()) - 1);
        for (const auto &it : deduped) {
            m_items.append(it);
        }
        endInsertRows();
        emit countChanged();
    }
    m_hasMore = hasMore;
    m_errorMessage.clear();
    emit stateChanged();
}

void SharedContentModel::clear() {
    if (m_items.isEmpty() && !m_loading && !m_hasMore && m_errorMessage.isEmpty()) {
        return;
    }
    beginResetModel();
    m_items.clear();
    m_loading = false;
    m_hasMore = false;
    m_errorMessage.clear();
    endResetModel();
    emit countChanged();
    emit stateChanged();
}

std::optional<std::int64_t> SharedContentModel::oldestTimestampMs() const {
    if (m_items.isEmpty()) {
        return std::nullopt;
    }
    std::int64_t oldest = m_items.first().timestampMs;
    for (const auto &it : m_items) {
        if (it.timestampMs < oldest) {
            oldest = it.timestampMs;
        }
    }
    return oldest;
}

QVariantList SharedContentModel::mediaLightboxItems() const {
    QVariantList out;
    out.reserve(m_items.size());
    for (const auto &it : m_items) {
        QVariantMap m;
        const QString src = it.mxcUri.isEmpty()
            ? QString()
            : (QStringLiteral("image://alkemio-media/") +
               QString::fromUtf8(QUrl::toPercentEncoding(it.mxcUri)));
        m.insert(QStringLiteral("source"), src);
        m.insert(QStringLiteral("mxcUri"), it.mxcUri);
        m.insert(QStringLiteral("mediaKind"), it.mediaKind.isEmpty() ? QStringLiteral("image") : it.mediaKind);
        m.insert(QStringLiteral("filename"), it.filename);
        m.insert(QStringLiteral("width"), it.width > 0 ? it.width : 1200);
        m.insert(QStringLiteral("height"), it.height > 0 ? it.height : 800);
        m.insert(QStringLiteral("senderName"), it.senderName);
        m.insert(QStringLiteral("dateText"), formatRelativeDate(it.timestampMs));
        out.append(m);
    }
    return out;
}

QString SharedContentModel::formatFileSize(std::uint64_t bytes) {
    if (bytes == 0) {
        return QString();
    }
    if (bytes < 1024) {
        return QStringLiteral("%1 B").arg(bytes);
    }
    if (bytes < 1024 * 1024) {
        return QStringLiteral("%1 KB").arg(static_cast<double>(bytes) / 1024.0, 0, 'f', 1);
    }
    return QStringLiteral("%1 MB").arg(static_cast<double>(bytes) / (1024.0 * 1024.0), 0, 'f', 1);
}

QString SharedContentModel::formatDuration(std::uint64_t durationMs) {
    if (durationMs == 0) {
        return QString();
    }
    const std::uint64_t totalSec = durationMs / 1000;
    const std::uint64_t hours = totalSec / 3600;
    const std::uint64_t mins = (totalSec % 3600) / 60;
    const std::uint64_t secs = totalSec % 60;
    if (hours > 0) {
        return QStringLiteral("%1:%2:%3")
            .arg(hours)
            .arg(mins, 2, 10, QLatin1Char('0'))
            .arg(secs, 2, 10, QLatin1Char('0'));
    }
    return QStringLiteral("%1:%2")
        .arg(mins)
        .arg(secs, 2, 10, QLatin1Char('0'));
}

QString SharedContentModel::formatRelativeDate(std::int64_t timestampMs) {
    if (timestampMs <= 0) {
        return QString();
    }
    const QDateTime dt = QDateTime::fromMSecsSinceEpoch(timestampMs);
    const QDate today = QDate::currentDate();
    if (dt.date() == today) {
        return dt.toString(QStringLiteral("HH:mm"));
    }
    if (dt.date() == today.addDays(-1)) {
        return QStringLiteral("Yesterday");
    }
    return dt.toString(QStringLiteral("MMM d"));
}

} // namespace alkemio::bridge
