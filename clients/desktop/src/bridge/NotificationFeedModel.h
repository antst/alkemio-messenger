#pragma once

#include "bridge/BackendTypes.h"

#include <QAbstractListModel>
#include <QSet>
#include <QString>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>
#include <QVector>
#include <optional>

namespace alkemio::bridge {

/// Model backing the Alkemio Activity / Notifications pane (`ADR-0016` + `ADR-0018` finite briefing).
/// Delegates section classification (`needs_you`, `moved`, `still_open`, `earlier`) directly to
/// Rust `classify_activity_briefing_section` and renders invitation CTAs strictly from Rust's
/// authoritative `has_invitation_action` / `invitation_*` fields.
class NotificationFeedModel final : public QAbstractListModel {
    Q_OBJECT
    Q_PROPERTY(QString filter READ filter WRITE setFilter NOTIFY filterChanged)
    Q_PROPERTY(int unreadCount READ unreadCount NOTIFY unreadCountChanged)
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)
    Q_PROPERTY(bool hasNextPage READ hasNextPage NOTIFY pageChanged)
    Q_PROPERTY(bool loading READ loading NOTIFY loadingChanged)
    Q_PROPERTY(bool loadFailed READ loadFailed NOTIFY loadingChanged)
    Q_PROPERTY(QVariantList briefingEntries READ briefingEntries NOTIFY briefingChanged)
    Q_PROPERTY(QStringList needsYouIds READ needsYouIds NOTIFY briefingChanged)
    Q_PROPERTY(int needsYouCount READ needsYouCount NOTIFY briefingChanged)

public:
    enum Roles {
        NotificationIdRole = Qt::UserRole + 1,
        CategoryRole,
        KindRole,
        TitleRole,
        BodyRole,
        ActorNameRole,
        ActorAvatarMxcRole,
        ActorAvatarMonogramRole,
        ActorAvatarColorIndexRole,
        IsReadRole,
        TimestampTextRole,
        FullTimestampTextRole,
        BrowserUrlRole,
        HasDocumentTargetRole,
        DocumentIdRole,
        DocumentKindRole,
        DocumentTitleRole,
        DocumentUrlRole,
        DocumentDiscussionRoomIdRole,
        TargetRoomIdRole,
        TargetMessageIdRole,
        TargetSpaceIdRole,
        TargetPostIdRole,
        TargetRequestIdRole,
        HasInvitationActionRole,
        InvitationRequestIdRole,
        InvitationSpaceIdRole,
        InvitationAcceptEventRole,
        InvitationRejectEventRole,
        SectionBucketRole,
    };

    explicit NotificationFeedModel(QObject *parent = nullptr);

    int rowCount(const QModelIndex &parent = QModelIndex()) const override;
    QVariant data(const QModelIndex &index, int role = Qt::DisplayRole) const override;
    QHash<int, QByteArray> roleNames() const override;

    QString filter() const { return m_filter; }
    void setFilter(const QString &filter);

    int unreadCount() const { return m_unreadCount; }
    bool hasNextPage() const { return m_hasNextPage; }
    QString endCursor() const { return m_endCursor; }
    bool loading() const { return m_loading; }
    bool loadFailed() const { return m_loadFailed; }
    QVariantList briefingEntries() const { return m_briefingEntries; }
    QStringList needsYouIds() const { return m_needsYouIds; }
    int needsYouCount() const { return static_cast<int>(m_needsYouIds.size()); }

    static bool isActionableSpaceInvitation(const AlkemioNotificationItemDto &item);
    static QString classifyBucket(const AlkemioNotificationItemDto &item);
    static QVariantMap itemToVariantMap(const AlkemioNotificationItemDto &item);
    bool isItemActionableSpaceInvitation(const AlkemioNotificationItemDto &item) const;
    QString classifyBucketForItem(const AlkemioNotificationItemDto &item) const;
    QVariantMap itemToVariantMapForModel(const AlkemioNotificationItemDto &item) const;
    QString notificationIdForRequest(const QString &requestId) const;
    const QVector<AlkemioNotificationItemDto> &allItems() const { return m_allItems; }

    void setLoading(bool loading, bool failed = false);
    void setPage(const AlkemioNotificationsPageDto &page, bool append);
    void setUnreadCount(int count);
    QStringList markIdsReadLocally(const QStringList &ids);
    QStringList markIdsUnreadLocally(const QStringList &ids);
    void markRequestRespondedLocally(const QString &requestId);
    void markPollVotedLocally(const QString &postId);
    void markQueueItemCompletedLocally(const QString &notificationId);
    Q_INVOKABLE void toggleGroupExpanded(const QString &groupId);
    Q_INVOKABLE void setGroupExpanded(const QString &groupId, bool expanded);
    Q_INVOKABLE bool isGroupExpanded(const QString &groupId) const;
    void clear();
    QStringList allUnreadIds() const;

    std::optional<AlkemioNotificationItemDto> notificationById(const QString &id) const;
    int visibleIndexOf(const QString &id) const;
    QString visibleNotificationIdAt(int row) const;

    static QString formatRelativeTimestamp(std::int64_t tsMs);
    static QString formatFullTimestamp(std::int64_t tsMs);

signals:
    void filterChanged();
    void unreadCountChanged();
    void countChanged();
    void pageChanged();
    void loadingChanged();
    void briefingChanged();

private:
    static bool matchesFilter(const AlkemioNotificationItemDto &item, const QString &filter);
    void rebuildVisible();
    void rebuildBriefing();

    QString m_filter = QStringLiteral("all");
    QVector<AlkemioNotificationItemDto> m_allItems;
    QVector<AlkemioNotificationItemDto> m_visibleItems;
    QVariantList m_briefingEntries;
    QStringList m_needsYouIds;
    QSet<QString> m_respondedRequestIds;
    QSet<QString> m_votedPollPostIds;
    QSet<QString> m_completedQueueItemIds;
    QSet<QString> m_expandedGroupIds;
    int m_unreadCount = 0;
    QString m_endCursor;
    bool m_hasNextPage = false;
    bool m_loading = false;
    bool m_loadFailed = false;
};

} // namespace alkemio::bridge
