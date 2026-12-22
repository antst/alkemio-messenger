#pragma once

#include "bridge/BackendTypes.h"

#include <QAbstractListModel>
#include <QVector>

namespace alkemio::bridge {

/// Filtered, pinned-first chat list model plus unified `BadgeSummary`
/// (computed across all unmuted, non-archived chats so rail and taskbar/title always match).
class RoomListModel final : public QAbstractListModel {
    Q_OBJECT
    Q_PROPERTY(QString filter READ filter WRITE setFilter NOTIFY filterChanged)
    Q_PROPERTY(QString searchQuery READ searchQuery WRITE setSearchQuery NOTIFY searchQueryChanged)
    Q_PROPERTY(int totalUnreadMessages READ totalUnreadMessages NOTIFY badgeSummaryChanged)
    Q_PROPERTY(int totalUnreadChats READ totalUnreadChats NOTIFY badgeSummaryChanged)
    Q_PROPERTY(int totalMentions READ totalMentions NOTIFY badgeSummaryChanged)
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)

public:
    enum Roles {
        RoomIdRole = Qt::UserRole + 1,
        TitleRole,
        TopicRole,
        KindRole,
        AvatarMxcRole,
        AvatarMonogramRole,
        AvatarColorIndexRole,
        UnreadCountRole,
        HighlightCountRole,
        PreviewRole,
        TimestampTextRole,
        IsPinnedRole,
        IsMutedRole,
        IsArchivedRole,
        IsMarkedUnreadRole,
        DraftTextRole,
        IsTypingRole,
        TypingTextRole,
        IsOnlineRole,
        PresenceRole,
        IsAiAssistantRole,
        HasActiveCallRole,
        ActiveCallParticipantsRole,
        FolderIdsRole,
    };

    explicit RoomListModel(QObject *parent = nullptr);

    int rowCount(const QModelIndex &parent = QModelIndex()) const override;
    QVariant data(const QModelIndex &index, int role = Qt::DisplayRole) const override;
    QHash<int, QByteArray> roleNames() const override;

    void setRooms(const QVector<RoomSummaryDto> &rooms);
    void updatePresence(const QHash<QString, PresenceState> &presenceByActor);
    void setAuthoritativeBadgeSummary(BadgeSummary summary);
    std::optional<RoomSummaryDto> roomById(const QString &roomId) const;
    Q_INVOKABLE QString roomIdAt(int row) const;
    Q_INVOKABLE int indexOfRoom(const QString &roomId) const;
    Q_INVOKABLE QVariantList allRoomsForPicker() const;

    QString filter() const { return m_filter; }
    void setFilter(const QString &filter);

    QString searchQuery() const { return m_searchQuery; }
    void setSearchQuery(const QString &query);

    BadgeSummary badgeSummary() const { return m_badge; }
    int totalUnreadMessages() const { return m_badge.unreadMessages; }
    int totalUnreadChats() const { return m_badge.unreadChats; }
    int totalMentions() const { return m_badge.mentions; }

signals:
    void filterChanged();
    void searchQueryChanged();
    void badgeSummaryChanged();
    void countChanged();

private:
    void rebuildVisible();
    void recomputeBadgeSummary();
    bool matchesFilter(const RoomSummaryDto &room) const;
    static QString formatRelativeTimestamp(std::optional<std::int64_t> tsMs);

    QString m_filter = QStringLiteral("all");
    QString m_searchQuery;
    QVector<RoomSummaryDto> m_allRooms;
    QVector<RoomSummaryDto> m_visibleRooms;
    BadgeSummary m_badge;
    bool m_hasAuthoritativeBadge = false;
};

} // namespace alkemio::bridge
