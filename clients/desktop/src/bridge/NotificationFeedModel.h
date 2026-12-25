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
    Q_PROPERTY(QString searchQuery READ searchQuery WRITE setSearchQuery NOTIFY filterChanged)
    Q_PROPERTY(int unreadCount READ unreadCount NOTIFY unreadCountChanged)
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)
    Q_PROPERTY(bool hasNextPage READ hasNextPage NOTIFY pageChanged)
    Q_PROPERTY(bool loading READ loading NOTIFY loadingChanged)
    Q_PROPERTY(bool loadFailed READ loadFailed NOTIFY loadingChanged)
    Q_PROPERTY(QVariantList briefingEntries READ briefingEntries NOTIFY briefingChanged)
    Q_PROPERTY(QVariantList earlierEntries READ earlierEntries NOTIFY briefingChanged)
    Q_PROPERTY(QStringList needsYouIds READ needsYouIds NOTIFY briefingChanged)
    Q_PROPERTY(int needsYouCount READ needsYouCount NOTIFY briefingChanged)
    Q_PROPERTY(int needsYouBadgeCount READ needsYouBadgeCount NOTIFY briefingChanged)
    Q_PROPERTY(int movedCount READ movedCount NOTIFY briefingChanged)
    Q_PROPERTY(int stillOpenCount READ stillOpenCount NOTIFY briefingChanged)
    Q_PROPERTY(int earlierCount READ earlierCount NOTIFY briefingChanged)
    Q_PROPERTY(int distinctSpaceCount READ distinctSpaceCount NOTIFY briefingChanged)
    Q_PROPERTY(bool stillOpenExpandedByDefault READ stillOpenExpandedByDefault NOTIFY briefingChanged)
    Q_PROPERTY(bool stillOpenExpanded READ stillOpenExpanded WRITE setStillOpenExpanded NOTIFY briefingChanged)
    Q_PROPERTY(bool earlierMode READ earlierMode WRITE setEarlierMode NOTIFY briefingChanged)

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
        TargetSpaceNameRole,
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
    QString searchQuery() const { return m_searchQuery; }
    void setSearchQuery(const QString &query);

    int unreadCount() const { return m_unreadCount; }
    bool hasNextPage() const { return m_hasNextPage; }
    QString endCursor() const { return m_endCursor; }
    bool loading() const { return m_loading; }
    bool loadFailed() const { return m_loadFailed; }
    QVariantList briefingEntries() const { return m_briefingEntries; }
    QVariantList earlierEntries() const { return m_earlierEntries; }
    QStringList needsYouIds() const { return m_needsYouIds; }
    int needsYouCount() const { return static_cast<int>(m_needsYouIds.size()); }
    int needsYouBadgeCount() const { return m_needsYouBadgeCount; }
    int movedCount() const { return m_summary.movedCount; }
    int stillOpenCount() const { return m_summary.stillOpenCount; }
    int earlierCount() const { return m_summary.earlierCount; }
    int distinctSpaceCount() const { return m_distinctSpaceCount; }
    bool stillOpenExpandedByDefault() const { return m_stillOpenExpandedByDefault; }
    bool stillOpenExpanded() const { return m_stillOpenExpanded; }
    void setStillOpenExpanded(bool expanded);
    Q_INVOKABLE void toggleStillOpenExpanded();
    bool earlierMode() const { return m_earlierMode; }
    void setEarlierMode(bool enabled);

    static bool isActionableSpaceInvitation(const AlkemioNotificationItemDto &item);
    static QString classifyBucket(const AlkemioNotificationItemDto &item);
    static QVariantMap itemToVariantMap(const AlkemioNotificationItemDto &item);
    bool isItemActionableSpaceInvitation(const AlkemioNotificationItemDto &item) const;
    QString classifyBucketForItem(const AlkemioNotificationItemDto &item) const;
    QString resolveSpaceName(const AlkemioNotificationItemDto &item) const;
    QString resolveSpaceNameById(const QString &spaceId) const;
    QVariantMap itemToVariantMapForModel(const AlkemioNotificationItemDto &item) const;
    QString notificationIdForRequest(const QString &requestId) const;
    const QVector<AlkemioNotificationItemDto> &allItems() const { return m_allItems; }

    void setOpenPolls(const QVariantList &polls);
    void setSpaceNameLookup(const QHash<QString, QString> &spaceNames);
    QVariantMap openPollById(const QString &postId) const;

    void setLoading(bool loading, bool failed = false);
    void setPage(const AlkemioNotificationsPageDto &page, bool append);
    void setUnreadCount(int count);
    QStringList markIdsReadLocally(const QStringList &ids);
    QStringList markIdsUnreadLocally(const QStringList &ids);
    void markRequestRespondedLocally(const QString &requestId);
    void markPollVotedLocally(const QString &postId);
    void markQueueItemCompletedLocally(const QString &notificationId);
    void clearQueueItemCompletedLocally(const QString &notificationId);
    void mergeCompletedQueueItemIds(const QStringList &notificationIds);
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
    bool matchesFilterAndSearch(const AlkemioNotificationItemDto &item) const;
    bool openPollMatchesFilterAndSearch(const QVariantMap &pollPost) const;
    QVector<QVariantMap> activeOpenPollsUnvoted(bool applyFilter) const;
    void rebuildVisible();
    void rebuildBriefing();

    QString m_filter = QStringLiteral("all");
    QString m_searchQuery;
    QVector<AlkemioNotificationItemDto> m_allItems;
    QVector<AlkemioNotificationItemDto> m_visibleItems;
    QVariantList m_openPolls;
    QHash<QString, QString> m_spaceNamesById;
    QVariantList m_briefingEntries;
    QVariantList m_earlierEntries;
    QStringList m_needsYouIds;
    ActivityBriefingSummaryDto m_summary;
    int m_needsYouBadgeCount = 0;
    int m_distinctSpaceCount = 0;
    bool m_stillOpenExpandedByDefault = false;
    bool m_stillOpenExpanded = false;
    bool m_stillOpenUserOverridden = false;
    bool m_earlierMode = false;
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
