#include "bridge/TimelineModel.h"
#include "bridge/UserFacingError.h"

#include <QDateTime>
#include <QSet>
#include <QVariantList>
#include <QVariantMap>

namespace alkemio::bridge {

namespace {
constexpr qint64 kGroupWindowMs = 5 * 60 * 1000; // 5 minutes between continuation rows
}

TimelineModel::TimelineModel(QObject *parent) : QAbstractListModel(parent) {}

int TimelineModel::rowCount(const QModelIndex &parent) const {
    return parent.isValid() ? 0 : static_cast<int>(m_items.size());
}

QVariant TimelineModel::data(const QModelIndex &index, int role) const {
    if (!index.isValid() || index.row() < 0 || index.row() >= m_items.size()) {
        return {};
    }
    const auto &item = m_items.at(index.row());
    const auto &flags = m_flags.at(index.row());

    switch (role) {
    case MessageIdRole: return item.id;
    case SenderIdRole: return item.senderId;
    case SenderNameRole:
        return item.senderName.isEmpty() ? QStringLiteral("Unknown person") : item.senderName;
    case SenderAvatarMxcRole: return item.senderAvatarMxc;
    case SenderAvatarMonogramRole: return item.senderAvatarMonogram;
    case SenderAvatarColorIndexRole: return static_cast<int>(item.senderAvatarColorIndex);
    case SenderPresenceRole: {
        if (item.senderIsVirtualContributor || item.senderId.isEmpty()) {
            return QString();
        }
        const auto it = m_senderPresenceById.constFind(item.senderId);
        if (it == m_senderPresenceById.cend()) {
            return QString();
        }
        return presenceStateToString(it.value());
    }
    case IsSelfRole: return item.isSelf;
    case TimestampMsRole: return static_cast<qint64>(item.timestampMs);
    case TimeTextRole: return formatTimeText(item.timestampMs);
    case BodyPlainRole: return item.bodyPlain;
    case DisplayBodyPlainRole:
        return item.displayBodyPlain.isEmpty() ? item.bodyPlain : item.displayBodyPlain;
    case MediaMxcUriRole: return item.mediaMxcUri;
    case MediaFriendlyLabelRole:
        return UserFacingError::friendlyMimeLabel(item.mediaMimeType, item.isVoiceNote);
    case MediaFilenameRole: return item.mediaFilename;
    case MediaKindRole: {
        if (!item.mediaKind.isEmpty()) return item.mediaKind;
        if (item.isVoiceNote || item.mediaMimeType.startsWith(QLatin1String("audio/"))) return QStringLiteral("audio");
        if (item.mediaMimeType.startsWith(QLatin1String("video/"))) return QStringLiteral("video");
        if (item.mediaMimeType.startsWith(QLatin1String("image/"))) return QStringLiteral("image");
        if (!item.mediaMxcUri.isEmpty() || !item.mediaFilename.isEmpty()) return QStringLiteral("file");
        return QString();
    }
    case MediaPreviewSourceRole: return item.mediaPreviewSource;
    case MediaWidthRole: return item.mediaWidth;
    case MediaHeightRole: return item.mediaHeight;
    case MediaSizeBytesRole: return static_cast<qint64>(item.mediaSizeBytes);
    case MediaDurationMsRole: return static_cast<qint64>(item.mediaDurationMs);
    case IsVoiceNoteRole: return item.isVoiceNote;
    case IsEditedRole: return item.isEdited;
    case IsRedactedRole: return item.isRedacted;
    case MentionsMeRole: return item.mentionsMe;
    case ReplyToIdRole: return item.replyToId;
    case ReplyPreviewSenderRole: return item.replyPreviewSender;
    case ReplyPreviewSnippetRole: return item.replyPreviewSnippet;
    case ReplyQuoteExcerptRole: return item.replyQuoteExcerpt;
    case ThreadReplyCountRole: return static_cast<int>(item.threadReplyCount);
    case ReactionsRole: {
        QVariantList list;
        list.reserve(item.reactions.size());
        for (const auto &rx : item.reactions) {
            QVariantMap m;
            m.insert(QStringLiteral("key"), rx.key);
            m.insert(QStringLiteral("count"), static_cast<int>(rx.count));
            m.insert(QStringLiteral("reactedByMe"), rx.reactedByMe);
            m.insert(QStringLiteral("sampleNames"), rx.sampleReactorNames);
            list.append(m);
        }
        return list;
    }
    case SendStateRole:
        switch (item.sendState) {
        case SendState::LocalEcho: return QStringLiteral("sending");
        case SendState::Sent: return QStringLiteral("sent");
        case SendState::Failed: return QStringLiteral("failed");
        }
        return QStringLiteral("sent");
    case IsReadByPeerRole: return item.isReadByPeer;
    case IsGroupStartRole: return flags.isGroupStart;
    case IsGroupEndRole: return flags.isGroupEnd;
    case ShowDateSeparatorRole: return flags.showDateSeparator;
    case DateLabelRole: return flags.dateLabel;
    case ShowUnreadDividerRole: return flags.showUnreadDivider;
    default: return {};
    }
}

QHash<int, QByteArray> TimelineModel::roleNames() const {
    return {
        {MessageIdRole, "messageId"},
        {SenderIdRole, "senderId"},
        {SenderNameRole, "senderName"},
        {SenderAvatarMxcRole, "senderAvatarMxc"},
        {SenderAvatarMonogramRole, "senderAvatarMonogram"},
        {SenderAvatarColorIndexRole, "senderAvatarColorIndex"},
        {SenderPresenceRole, "senderPresence"},
        {IsSelfRole, "isSelf"},
        {TimestampMsRole, "timestampMs"},
        {TimeTextRole, "timeText"},
        {BodyPlainRole, "bodyPlain"},
        {DisplayBodyPlainRole, "displayBodyPlain"},
        {MediaMxcUriRole, "mediaMxcUri"},
        {MediaFriendlyLabelRole, "mediaFriendlyLabel"},
        {MediaFilenameRole, "mediaFilename"},
        {MediaKindRole, "mediaKind"},
        {MediaPreviewSourceRole, "mediaPreviewSource"},
        {MediaWidthRole, "mediaWidth"},
        {MediaHeightRole, "mediaHeight"},
        {MediaSizeBytesRole, "mediaSizeBytes"},
        {MediaDurationMsRole, "mediaDurationMs"},
        {IsVoiceNoteRole, "isVoiceNote"},
        {IsEditedRole, "isEdited"},
        {IsRedactedRole, "isRedacted"},
        {MentionsMeRole, "mentionsMe"},
        {ReplyToIdRole, "replyToId"},
        {ReplyPreviewSenderRole, "replyPreviewSender"},
        {ReplyPreviewSnippetRole, "replyPreviewSnippet"},
        {ReplyQuoteExcerptRole, "replyQuoteExcerpt"},
        {ThreadReplyCountRole, "threadReplyCount"},
        {ReactionsRole, "reactions"},
        {SendStateRole, "sendState"},
        {IsReadByPeerRole, "isReadByPeer"},
        {IsGroupStartRole, "isGroupStart"},
        {IsGroupEndRole, "isGroupEnd"},
        {ShowDateSeparatorRole, "showDateSeparator"},
        {DateLabelRole, "dateLabel"},
        {ShowUnreadDividerRole, "showUnreadDivider"},
    };
}

void TimelineModel::setItems(const QVector<TimelineItemDto> &items,
                             const QString &unreadMarkerMessageId) {
    beginResetModel();
    m_unreadMarkerMessageId = unreadMarkerMessageId;
    m_items = items;
    recomputePresentation();
    endResetModel();
    emit countChanged();
}

void TimelineModel::updateSenderPresence(const QHash<QString, PresenceState> &presenceByActor) {
    const QHash<QString, PresenceState> previous = m_senderPresenceById;
    m_senderPresenceById = presenceByActor;
    for (int i = 0; i < m_items.size(); ++i) {
        const auto &item = m_items.at(i);
        if (item.senderIsVirtualContributor || item.senderId.isEmpty()) {
            continue;
        }
        const auto prevIt = previous.constFind(item.senderId);
        const auto nextIt = m_senderPresenceById.constFind(item.senderId);
        const std::optional<PresenceState> oldState =
            (prevIt != previous.cend()) ? std::optional<PresenceState>(prevIt.value()) : std::nullopt;
        const std::optional<PresenceState> newState =
            (nextIt != m_senderPresenceById.cend()) ? std::optional<PresenceState>(nextIt.value()) : std::nullopt;
        if (oldState != newState) {
            const QModelIndex idx = index(i, 0);
            emit dataChanged(idx, idx, {SenderPresenceRole});
        }
    }
}

int TimelineModel::prependItems(const QVector<TimelineItemDto> &olderItems) {
    if (olderItems.isEmpty()) {
        return 0;
    }
    QSet<QString> existingIds;
    existingIds.reserve(m_items.size());
    for (const auto &it : m_items) {
        existingIds.insert(it.id);
    }

    QVector<TimelineItemDto> fresh;
    fresh.reserve(olderItems.size());
    for (const auto &it : olderItems) {
        if (!existingIds.contains(it.id)) {
            fresh.append(it);
        }
    }
    if (fresh.isEmpty()) {
        return 0;
    }

    const int insertCount = static_cast<int>(fresh.size());
    beginInsertRows(QModelIndex(), 0, insertCount - 1);
    QVector<TimelineItemDto> combined;
    combined.reserve(m_items.size() + insertCount);
    combined.append(fresh);
    combined.append(m_items);
    m_items = std::move(combined);
    recomputePresentation();
    endInsertRows();

    // The former row 0 (now at insertCount) may change its date separator / grouping flags.
    if (insertCount < m_items.size()) {
        const QModelIndex boundary = index(insertCount, 0);
        emit dataChanged(boundary, boundary,
                         {IsGroupStartRole, IsGroupEndRole, ShowDateSeparatorRole, DateLabelRole});
    }

    emit countChanged();
    emit olderItemsPrepended(insertCount);
    return insertCount;
}

int TimelineModel::indexOfMessage(const QString &messageId) const {
    for (int i = 0; i < m_items.size(); ++i) {
        if (m_items.at(i).id == messageId) {
            return i;
        }
    }
    return -1;
}

QVariantMap TimelineModel::messageInfo(const QString &messageId) const {
    const int idx = indexOfMessage(messageId);
    if (idx < 0) {
        return {};
    }
    const auto &it = m_items.at(idx);
    return {
        {QStringLiteral("messageId"), it.id},
        {QStringLiteral("senderName"), it.senderName},
        {QStringLiteral("bodyPlain"), it.bodyPlain},
        {QStringLiteral("displayBodyPlain"), it.displayBodyPlain.isEmpty() ? it.bodyPlain : it.displayBodyPlain},
        {QStringLiteral("replyPreviewSender"), it.replyPreviewSender},
        {QStringLiteral("replyPreviewSnippet"), it.replyPreviewSnippet},
        {QStringLiteral("replyQuoteExcerpt"), it.replyQuoteExcerpt},
        {QStringLiteral("isSelf"), it.isSelf},
        {QStringLiteral("isReadByPeer"), it.isReadByPeer},
    };
}

QString TimelineModel::latestSentMessageId(const QString &excludedId) const {
    for (auto it = m_items.crbegin(); it != m_items.crend(); ++it) {
        if (it->sendState == SendState::Sent && !it->id.isEmpty() && it->id != excludedId) {
            return it->id;
        }
    }
    return {};
}

void TimelineModel::recomputePresentation() {
    m_flags.resize(m_items.size());
    for (int i = 0; i < m_items.size(); ++i) {
        PresentationFlags f;
        const auto &cur = m_items.at(i);
        const QDate curDate = QDateTime::fromMSecsSinceEpoch(cur.timestampMs).date();
        f.showUnreadDivider = !m_unreadMarkerMessageId.isEmpty() && cur.id == m_unreadMarkerMessageId;

        if (i == 0) {
            f.showDateSeparator = true;
            f.dateLabel = formatDateLabel(cur.timestampMs);
            f.isGroupStart = true;
        } else if (cur.hasServerGrouping) {
            // Honor authoritative Rust Slice 3 grouping flags directly (zero duplicated grouping logic).
            f.showDateSeparator = cur.startsNewDayUtc;
            if (f.showDateSeparator) {
                f.dateLabel = formatDateLabel(cur.timestampMs);
            }
            f.isGroupStart = f.showDateSeparator || f.showUnreadDivider || !cur.isGroupedWithPrevious;
        } else {
            const auto &prev = m_items.at(i - 1);
            const QDate prevDate = QDateTime::fromMSecsSinceEpoch(prev.timestampMs).date();
            if (curDate != prevDate) {
                f.showDateSeparator = true;
                f.dateLabel = formatDateLabel(cur.timestampMs);
            }
            const bool sameSender = (cur.senderId == prev.senderId);
            const bool withinWindow = (cur.timestampMs - prev.timestampMs) <= kGroupWindowMs &&
                                      (cur.timestampMs >= prev.timestampMs);
            // Date pill and unread divider both start a new group (Clarity §3.5).
            f.isGroupStart = f.showDateSeparator || f.showUnreadDivider || !sameSender || !withinWindow;
        }
        m_flags[i] = std::move(f);
    }
    for (int i = 0; i < m_flags.size(); ++i) {
        m_flags[i].isGroupEnd = (i + 1 >= m_flags.size()) || m_flags[i + 1].isGroupStart;
    }
}

QString TimelineModel::formatDateLabel(std::int64_t tsMs) {
    const QDate date = QDateTime::fromMSecsSinceEpoch(tsMs).date();
    const QDate today = QDate::currentDate();
    if (date == today) {
        return QStringLiteral("Today");
    }
    if (date.daysTo(today) == 1) {
        return QStringLiteral("Yesterday");
    }
    return date.toString(QStringLiteral("d MMMM yyyy"));
}

QString TimelineModel::formatTimeText(std::int64_t tsMs) {
    return QDateTime::fromMSecsSinceEpoch(tsMs).toString(QStringLiteral("HH:mm"));
}

} // namespace alkemio::bridge
