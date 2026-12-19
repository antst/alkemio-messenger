#include "bridge/RoomListModel.h"

#include <QDateTime>
#include <algorithm>

namespace alkemio::bridge {

RoomListModel::RoomListModel(QObject *parent) : QAbstractListModel(parent) {}

int RoomListModel::rowCount(const QModelIndex &parent) const {
    return parent.isValid() ? 0 : static_cast<int>(m_visibleRooms.size());
}

QVariant RoomListModel::data(const QModelIndex &index, int role) const {
    if (!index.isValid() || index.row() < 0 || index.row() >= m_visibleRooms.size()) {
        return {};
    }
    const auto &r = m_visibleRooms.at(index.row());
    switch (role) {
    case RoomIdRole: return r.id;
    case TitleRole: return r.title;
    case TopicRole: return r.topic;
    case KindRole:
        return (r.kind == RoomKind::Direct) ? QStringLiteral("people") : QStringLiteral("group");
    case AvatarMxcRole: return r.avatarMxc;
    case AvatarMonogramRole: return r.avatarMonogram;
    case AvatarColorIndexRole: return static_cast<int>(r.avatarColorIndex);
    case UnreadCountRole: return static_cast<int>(r.unreadCount);
    case HighlightCountRole: return static_cast<int>(r.highlightCount);
    case PreviewRole: return r.lastMessagePreview;
    case TimestampTextRole: return formatRelativeTimestamp(r.lastMessageTsMs);
    case IsPinnedRole: return r.isPinned;
    case IsMutedRole: return r.isMuted;
    case IsArchivedRole: return r.isArchived;
    case IsMarkedUnreadRole: return r.isMarkedUnread;
    case DraftTextRole: return r.draftText;
    case IsTypingRole: return !r.typingActorIds.isEmpty();
    case IsOnlineRole: return r.kind == RoomKind::Direct && r.peerPresence == PresenceState::Online;
    case IsAiAssistantRole: return r.isAiAssistant;
    case HasActiveCallRole: return !r.activeCallId.isEmpty();
    case ActiveCallParticipantsRole: return r.activeCallParticipants;
    default: return {};
    }
}

QHash<int, QByteArray> RoomListModel::roleNames() const {
    return {
        {RoomIdRole, "roomId"},
        {TitleRole, "title"},
        {TopicRole, "topic"},
        {KindRole, "kind"},
        {AvatarMxcRole, "avatarMxc"},
        {AvatarMonogramRole, "avatarMonogram"},
        {AvatarColorIndexRole, "avatarColorIndex"},
        {UnreadCountRole, "unreadCount"},
        {HighlightCountRole, "highlightCount"},
        {PreviewRole, "preview"},
        {TimestampTextRole, "timestampText"},
        {IsPinnedRole, "isPinned"},
        {IsMutedRole, "isMuted"},
        {IsArchivedRole, "isArchived"},
        {IsMarkedUnreadRole, "isMarkedUnread"},
        {DraftTextRole, "draftText"},
        {IsTypingRole, "isTyping"},
        {IsOnlineRole, "isOnline"},
        {IsAiAssistantRole, "isAiAssistant"},
        {HasActiveCallRole, "hasActiveCall"},
        {ActiveCallParticipantsRole, "activeCallParticipants"},
    };
}

void RoomListModel::setRooms(const QVector<RoomSummaryDto> &rooms) {
    m_allRooms = rooms;
    recomputeBadgeSummary();
    rebuildVisible();
}

std::optional<RoomSummaryDto> RoomListModel::roomById(const QString &roomId) const {
    for (const auto &r : m_allRooms) {
        if (r.id == roomId) {
            return r;
        }
    }
    return std::nullopt;
}

QString RoomListModel::roomIdAt(int row) const {
    if (row < 0 || row >= m_visibleRooms.size()) {
        return {};
    }
    return m_visibleRooms.at(row).id;
}

int RoomListModel::indexOfRoom(const QString &roomId) const {
    for (int i = 0; i < m_visibleRooms.size(); ++i) {
        if (m_visibleRooms.at(i).id == roomId) {
            return i;
        }
    }
    return -1;
}

void RoomListModel::setFilter(const QString &filter) {
    const QString normalized = filter.trimmed().toLower();
    if (normalized == m_filter) {
        return;
    }
    m_filter = normalized;
    emit filterChanged();
    rebuildVisible();
}

void RoomListModel::setSearchQuery(const QString &query) {
    if (query == m_searchQuery) {
        return;
    }
    m_searchQuery = query;
    emit searchQueryChanged();
    rebuildVisible();
}

bool RoomListModel::matchesFilter(const RoomSummaryDto &room) const {
    if (m_filter == QLatin1String("archived")) {
        if (!room.isArchived) {
            return false;
        }
    } else {
        if (room.isArchived) {
            return false;
        }
        if (m_filter == QLatin1String("unread")) {
            if (room.unreadCount == 0 && !room.isMarkedUnread) {
                return false;
            }
        } else if (m_filter == QLatin1String("people")) {
            if (room.kind != RoomKind::Direct) {
                return false;
            }
        } else if (m_filter == QLatin1String("groups")) {
            if (room.kind != RoomKind::Group) {
                return false;
            }
        }
    }

    const QString q = m_searchQuery.trimmed();
    if (!q.isEmpty()) {
        if (!room.title.contains(q, Qt::CaseInsensitive) &&
            !room.lastMessagePreview.contains(q, Qt::CaseInsensitive)) {
            return false;
        }
    }
    return true;
}

void RoomListModel::recomputeBadgeSummary() {
    BadgeSummary next;
    for (const auto &room : m_allRooms) {
        if (room.isArchived || room.isMuted) {
            continue;
        }
        if (room.unreadCount > 0 || room.isMarkedUnread) {
            next.unreadChats += 1;
            next.unreadMessages += static_cast<int>(room.unreadCount > 0 ? room.unreadCount : 1);
        }
        next.mentions += static_cast<int>(room.highlightCount);
    }
    if (next != m_badge) {
        m_badge = next;
        emit badgeSummaryChanged();
    }
}

void RoomListModel::rebuildVisible() {
    QVector<RoomSummaryDto> filtered;
    filtered.reserve(m_allRooms.size());
    for (const auto &room : m_allRooms) {
        if (matchesFilter(room)) {
            filtered.append(room);
        }
    }
    std::stable_sort(filtered.begin(), filtered.end(), [](const RoomSummaryDto &a, const RoomSummaryDto &b) {
        if (a.isPinned != b.isPinned) {
            return a.isPinned;
        }
        const qint64 tsA = a.lastMessageTsMs.value_or(0);
        const qint64 tsB = b.lastMessageTsMs.value_or(0);
        return tsA > tsB;
    });

    beginResetModel();
    m_visibleRooms = std::move(filtered);
    endResetModel();
    emit countChanged();
}

QString RoomListModel::formatRelativeTimestamp(std::optional<std::int64_t> tsMs) {
    if (!tsMs.has_value() || *tsMs <= 0) {
        return {};
    }
    const QDateTime dt = QDateTime::fromMSecsSinceEpoch(*tsMs);
    const QDateTime now = QDateTime::currentDateTime();
    const qint64 diffSec = dt.secsTo(now);
    if (diffSec >= 0 && diffSec < 60) {
        return QStringLiteral("now");
    }
    if (dt.date() == now.date()) {
        return dt.toString(QStringLiteral("HH:mm"));
    }
    if (dt.date().daysTo(now.date()) == 1) {
        return QStringLiteral("Yesterday");
    }
    if (dt.date().daysTo(now.date()) < 7) {
        return dt.toString(QStringLiteral("ddd"));
    }
    return dt.toString(QStringLiteral("d MMM"));
}

} // namespace alkemio::bridge
