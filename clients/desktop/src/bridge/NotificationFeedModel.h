#pragma once

#include "bridge/BackendTypes.h"

#include <QAbstractListModel>
#include <QVector>

namespace alkemio::bridge {

/// Alkemio In-App Notifications Feed model (Slice 4 / WP-UI4).
class NotificationFeedModel final : public QAbstractListModel {
    Q_OBJECT
    Q_PROPERTY(QString filter READ filter WRITE setFilter NOTIFY filterChanged)
    Q_PROPERTY(int unreadCount READ unreadCount NOTIFY unreadCountChanged)
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)
    Q_PROPERTY(bool hasNextPage READ hasNextPage NOTIFY pageChanged)
    Q_PROPERTY(bool loading READ loading NOTIFY loadingChanged)
    Q_PROPERTY(bool loadFailed READ loadFailed NOTIFY loadingChanged)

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
        BrowserUrlRole,
        HasDocumentTargetRole,
        DocumentIdRole,
        DocumentKindRole,
        DocumentTitleRole,
        DocumentUrlRole,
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

    void setLoading(bool loading, bool failed = false);
    void setPage(const AlkemioNotificationsPageDto &page, bool append);
    void markIdsReadLocally(const QStringList &ids);
    void clear();
    QStringList allUnreadIds() const;

signals:
    void filterChanged();
    void unreadCountChanged();
    void countChanged();
    void pageChanged();
    void loadingChanged();

private:
    void rebuildVisible();
    static QString formatRelativeTimestamp(std::int64_t tsMs);

    QString m_filter = QStringLiteral("all");
    QVector<AlkemioNotificationItemDto> m_allItems;
    QVector<AlkemioNotificationItemDto> m_visibleItems;
    int m_unreadCount = 0;
    QString m_endCursor;
    bool m_hasNextPage = false;
    bool m_loading = false;
    bool m_loadFailed = false;
};

} // namespace alkemio::bridge
