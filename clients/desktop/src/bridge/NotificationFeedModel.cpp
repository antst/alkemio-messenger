#include "bridge/NotificationFeedModel.h"

#include <QDateTime>
#include <QSet>

namespace alkemio::bridge {

NotificationFeedModel::NotificationFeedModel(QObject *parent) : QAbstractListModel(parent) {}

int NotificationFeedModel::rowCount(const QModelIndex &parent) const {
    return parent.isValid() ? 0 : static_cast<int>(m_visibleItems.size());
}

QVariant NotificationFeedModel::data(const QModelIndex &index, int role) const {
    if (!index.isValid() || index.row() < 0 || index.row() >= m_visibleItems.size()) {
        return {};
    }
    const auto &it = m_visibleItems.at(index.row());
    switch (role) {
    case NotificationIdRole: return it.id;
    case CategoryRole: return it.category;
    case KindRole: return it.kind;
    case TitleRole: return it.title;
    case BodyRole: return it.body;
    case ActorNameRole: return it.actorName;
    case ActorAvatarMxcRole: return it.actorAvatarMxc;
    case ActorAvatarMonogramRole: return it.actorAvatarMonogram;
    case ActorAvatarColorIndexRole: return it.actorAvatarColorIndex;
    case IsReadRole: return it.isRead;
    case TimestampTextRole: return formatRelativeTimestamp(it.createdAtMs);
    case BrowserUrlRole: return it.browserUrl;
    case HasDocumentTargetRole: return it.hasDocumentTarget;
    case DocumentIdRole: return it.documentId;
    case DocumentKindRole: return it.documentKind;
    case DocumentTitleRole: return it.documentTitle;
    case DocumentUrlRole: return it.documentUrl;
    default: return {};
    }
}

QHash<int, QByteArray> NotificationFeedModel::roleNames() const {
    return {
        {NotificationIdRole, "notificationId"},
        {CategoryRole, "category"},
        {KindRole, "kind"},
        {TitleRole, "title"},
        {BodyRole, "body"},
        {ActorNameRole, "actorName"},
        {ActorAvatarMxcRole, "actorAvatarMxc"},
        {ActorAvatarMonogramRole, "actorAvatarMonogram"},
        {ActorAvatarColorIndexRole, "actorAvatarColorIndex"},
        {IsReadRole, "isRead"},
        {TimestampTextRole, "timestampText"},
        {BrowserUrlRole, "browserUrl"},
        {HasDocumentTargetRole, "hasDocumentTarget"},
        {DocumentIdRole, "documentId"},
        {DocumentKindRole, "documentKind"},
        {DocumentTitleRole, "documentTitle"},
        {DocumentUrlRole, "documentUrl"},
    };
}

void NotificationFeedModel::setFilter(const QString &filter) {
    const QString normalized = (filter == QLatin1String("unread")) ? QStringLiteral("unread") : QStringLiteral("all");
    if (normalized == m_filter) {
        return;
    }
    m_filter = normalized;
    emit filterChanged();
    rebuildVisible();
}

void NotificationFeedModel::setLoading(bool loading, bool failed) {
    if (m_loading == loading && m_loadFailed == failed) {
        return;
    }
    m_loading = loading;
    m_loadFailed = failed;
    emit loadingChanged();
}

void NotificationFeedModel::setPage(const AlkemioNotificationsPageDto &page, bool append) {
    if (!append) {
        m_allItems = page.items;
    } else {
        QSet<QString> seen;
        seen.reserve(m_allItems.size());
        for (const auto &it : m_allItems) {
            seen.insert(it.id);
        }
        for (const auto &it : page.items) {
            if (!seen.contains(it.id)) {
                m_allItems.append(it);
            }
        }
    }

    m_endCursor = page.endCursor;
    m_hasNextPage = page.hasNextPage;
    if (m_unreadCount != page.unreadCount) {
        m_unreadCount = page.unreadCount;
        emit unreadCountChanged();
    }
    setLoading(false, false);
    rebuildVisible();
    emit pageChanged();
}

void NotificationFeedModel::markIdsReadLocally(const QStringList &ids) {
    if (ids.isEmpty()) {
        return;
    }
    const QSet<QString> idSet(ids.begin(), ids.end());
    int newlyRead = 0;
    for (auto &it : m_allItems) {
        if (!it.isRead && idSet.contains(it.id)) {
            it.isRead = true;
            ++newlyRead;
        }
    }
    if (newlyRead > 0) {
        m_unreadCount = qMax(0, m_unreadCount - newlyRead);
        emit unreadCountChanged();
        rebuildVisible();
    }
}

void NotificationFeedModel::clear() {
    m_allItems.clear();
    m_endCursor.clear();
    m_hasNextPage = false;
    if (m_unreadCount != 0) {
        m_unreadCount = 0;
        emit unreadCountChanged();
    }
    setLoading(false, false);
    rebuildVisible();
    emit pageChanged();
}

QStringList NotificationFeedModel::allUnreadIds() const {
    QStringList out;
    for (const auto &it : m_allItems) {
        if (!it.isRead) {
            out.append(it.id);
        }
    }
    return out;
}

void NotificationFeedModel::rebuildVisible() {
    beginResetModel();
    m_visibleItems.clear();
    for (const auto &it : m_allItems) {
        if (m_filter == QLatin1String("unread") && it.isRead) {
            continue;
        }
        m_visibleItems.append(it);
    }
    endResetModel();
    emit countChanged();
}

QString NotificationFeedModel::formatRelativeTimestamp(std::int64_t tsMs) {
    if (tsMs <= 0) {
        return {};
    }
    const QDateTime dt = QDateTime::fromMSecsSinceEpoch(tsMs);
    const QDateTime now = QDateTime::currentDateTime();
    const qint64 secs = dt.secsTo(now);
    if (secs < 60) {
        return QStringLiteral("Just now");
    }
    if (secs < 3600) {
        return QStringLiteral("%1m ago").arg(secs / 60);
    }
    if (dt.date() == now.date()) {
        return dt.toString(QStringLiteral("HH:mm"));
    }
    if (dt.date().daysTo(now.date()) == 1) {
        return QStringLiteral("Yesterday");
    }
    return dt.toString(QStringLiteral("d MMM"));
}

} // namespace alkemio::bridge
