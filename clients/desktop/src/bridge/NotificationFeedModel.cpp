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
    case FullTimestampTextRole: return formatFullTimestamp(it.createdAtMs);
    case BrowserUrlRole: return it.browserUrl;
    case HasDocumentTargetRole: return it.hasDocumentTarget;
    case DocumentIdRole: return it.documentId;
    case DocumentKindRole: return it.documentKind;
    case DocumentTitleRole: return it.documentTitle;
    case DocumentUrlRole: return it.documentUrl;
    case TargetRoomIdRole: return it.targetRoomId;
    case TargetMessageIdRole: return it.targetMessageId;
    case TargetSpaceIdRole: return it.targetSpaceId;
    case TargetPostIdRole: return it.targetPostId;
    case TargetRequestIdRole: return it.targetRequestId;
    case RequestAvailableEventsRole: return it.requestAvailableEvents;
    case SectionBucketRole: return classifyBucketForItem(it);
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
        {FullTimestampTextRole, "fullTimestampText"},
        {BrowserUrlRole, "browserUrl"},
        {HasDocumentTargetRole, "hasDocumentTarget"},
        {DocumentIdRole, "documentId"},
        {DocumentKindRole, "documentKind"},
        {DocumentTitleRole, "documentTitle"},
        {DocumentUrlRole, "documentUrl"},
        {TargetRoomIdRole, "targetRoomId"},
        {TargetMessageIdRole, "targetMessageId"},
        {TargetSpaceIdRole, "targetSpaceId"},
        {TargetPostIdRole, "targetPostId"},
        {TargetRequestIdRole, "targetRequestId"},
        {RequestAvailableEventsRole, "requestAvailableEvents"},
        {SectionBucketRole, "sectionBucket"},
    };
}

void NotificationFeedModel::setFilter(const QString &filter) {
    QString normalized = QStringLiteral("all");
    if (filter == QLatin1String("unread")) {
        normalized = QStringLiteral("unread");
    } else if (filter == QLatin1String("mentions")) {
        normalized = QStringLiteral("mentions");
    } else if (filter == QLatin1String("invitations")) {
        normalized = QStringLiteral("invitations");
    }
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
    auto applyRespondedFilter = [this](AlkemioNotificationItemDto &item) {
        if (!item.targetRequestId.isEmpty() && m_respondedRequestIds.contains(item.targetRequestId)) {
            item.targetRequestId.clear();
            item.requestAvailableEvents.clear();
            item.isRead = true;
        }
    };
    if (!append) {
        m_allItems = page.items;
        for (auto &it : m_allItems) {
            applyRespondedFilter(it);
        }
    } else {
        QSet<QString> seen;
        seen.reserve(m_allItems.size());
        for (const auto &it : m_allItems) {
            seen.insert(it.id);
        }
        for (auto it : page.items) {
            if (!seen.contains(it.id)) {
                applyRespondedFilter(it);
                m_allItems.append(std::move(it));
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

void NotificationFeedModel::setUnreadCount(int count) {
    const int clamped = qMax(0, count);
    if (m_unreadCount == clamped) {
        return;
    }
    m_unreadCount = clamped;
    emit unreadCountChanged();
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

void NotificationFeedModel::markIdsUnreadLocally(const QStringList &ids) {
    if (ids.isEmpty()) {
        return;
    }
    const QSet<QString> idSet(ids.begin(), ids.end());
    int newlyUnread = 0;
    for (auto &it : m_allItems) {
        if (it.isRead && idSet.contains(it.id)) {
            it.isRead = false;
            ++newlyUnread;
        }
    }
    if (newlyUnread > 0) {
        m_unreadCount += newlyUnread;
        emit unreadCountChanged();
        rebuildVisible();
    }
}

void NotificationFeedModel::markRequestRespondedLocally(const QString &requestId) {
    const QString rid = requestId.trimmed();
    if (rid.isEmpty()) {
        return;
    }
    m_respondedRequestIds.insert(rid);
    int newlyRead = 0;
    bool changed = false;
    for (auto &it : m_allItems) {
        if (it.targetRequestId == rid) {
            if (!it.isRead) {
                it.isRead = true;
                ++newlyRead;
            }
            it.targetRequestId.clear();
            it.requestAvailableEvents.clear();
            changed = true;
        }
    }
    if (newlyRead > 0) {
        m_unreadCount = qMax(0, m_unreadCount - newlyRead);
        emit unreadCountChanged();
    }
    if (changed) {
        rebuildVisible();
    }
}

bool NotificationFeedModel::isRequestSettled(const QString &requestId) const {
    const QString rid = requestId.trimmed();
    if (rid.isEmpty()) {
        return false;
    }
    return m_settledRequestIds.contains(rid) || m_respondedRequestIds.contains(rid);
}

void NotificationFeedModel::markRequestSettled(const QString &requestId) {
    markRequestsSettled({requestId});
}

void NotificationFeedModel::markRequestsSettled(const QStringList &requestIds) {
    bool changed = false;
    for (const auto &raw : requestIds) {
        const QString rid = raw.trimmed();
        if (rid.isEmpty() || m_settledRequestIds.contains(rid)) {
            continue;
        }
        m_settledRequestIds.insert(rid);
        for (const auto &it : std::as_const(m_allItems)) {
            if (it.targetRequestId == rid) {
                changed = true;
                break;
            }
        }
    }
    if (changed) {
        rebuildVisible();
    }
}

void NotificationFeedModel::clear() {
    m_allItems.clear();
    m_respondedRequestIds.clear();
    m_settledRequestIds.clear();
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

std::optional<AlkemioNotificationItemDto> NotificationFeedModel::notificationById(const QString &id) const {
    if (id.isEmpty()) {
        return std::nullopt;
    }
    for (const auto &it : m_allItems) {
        if (it.id == id) {
            return it;
        }
    }
    return std::nullopt;
}

int NotificationFeedModel::visibleIndexOf(const QString &id) const {
    if (id.isEmpty()) {
        return -1;
    }
    for (int i = 0; i < m_visibleItems.size(); ++i) {
        if (m_visibleItems.at(i).id == id) {
            return i;
        }
    }
    return -1;
}

QString NotificationFeedModel::visibleNotificationIdAt(int row) const {
    if (row < 0 || row >= m_visibleItems.size()) {
        return {};
    }
    return m_visibleItems.at(row).id;
}

QString NotificationFeedModel::notificationIdForRequest(const QString &requestId) const {
    if (requestId.isEmpty()) {
        return {};
    }
    for (const auto &it : m_allItems) {
        if (it.targetRequestId == requestId) {
            return it.id;
        }
    }
    return {};
}

bool NotificationFeedModel::isActionableSpaceInvitationKind(const QString &kind) {
    const QString k = kind.trimmed().toLower();
    // Exact `server-go` open invitee kinds — explicitly excludes admin response/welcome notices
    // (e.g. `space_admin_community_invitation_response`, `organization_admin_associate_invitation_response`).
    return k == QLatin1String("invitation_received") ||
           k == QLatin1String("vc_invited");
}

bool NotificationFeedModel::isActionableSpaceInvitation(const AlkemioNotificationItemDto &item) {
    if (item.targetRequestId.isEmpty() || item.targetSpaceId.isEmpty()) {
        return false;
    }
    if (!isActionableSpaceInvitationKind(item.kind)) {
        return false;
    }
    if (!item.requestAvailableEvents.isEmpty()) {
        bool hasActionVerb = false;
        for (const auto &ev : item.requestAvailableEvents) {
            const QString lower = ev.trimmed().toLower();
            if (lower.contains(QLatin1String("accept")) ||
                lower.contains(QLatin1String("reject")) ||
                lower.contains(QLatin1String("cancel"))) {
                hasActionVerb = true;
                break;
            }
        }
        if (!hasActionVerb) {
            return false;
        }
    }
    return true;
}

bool NotificationFeedModel::matchesFilter(const AlkemioNotificationItemDto &item, const QString &filter) {
    if (filter == QLatin1String("unread")) {
        return !item.isRead;
    }
    if (filter == QLatin1String("mentions")) {
        return item.kind.contains(QLatin1String("mention"), Qt::CaseInsensitive) ||
               item.category.contains(QLatin1String("mention"), Qt::CaseInsensitive);
    }
    if (filter == QLatin1String("invitations")) {
        return isActionableSpaceInvitationKind(item.kind);
    }
    return true;
}

QString NotificationFeedModel::classifyBucket(const AlkemioNotificationItemDto &item) {
    const bool isMention = item.kind.contains(QLatin1String("mention"), Qt::CaseInsensitive) ||
                           item.category.contains(QLatin1String("mention"), Qt::CaseInsensitive);
    const bool isReply = item.kind.contains(QLatin1String("reply"), Qt::CaseInsensitive) ||
                         item.kind.contains(QLatin1String("comment"), Qt::CaseInsensitive);
    const bool isOpenInvite = isActionableSpaceInvitation(item);
    const bool isPoll = item.kind.contains(QLatin1String("poll"), Qt::CaseInsensitive) ||
                        item.category.contains(QLatin1String("poll"), Qt::CaseInsensitive);
    if (!item.isRead) {
        if (isMention || isReply || isOpenInvite || isPoll) {
            return QStringLiteral("needs_you");
        }
        return QStringLiteral("moved");
    }
    if (isOpenInvite || isPoll) {
        return QStringLiteral("still_open");
    }
    return QStringLiteral("earlier");
}

QVariantMap NotificationFeedModel::itemToVariantMap(const AlkemioNotificationItemDto &it) {
    const bool openInvite = isActionableSpaceInvitation(it);
    const QString displayCategory = isActionableSpaceInvitationKind(it.kind)
                                        ? QStringLiteral("Invitation")
                                        : it.category;
    return {
        {QStringLiteral("entryType"), QStringLiteral("item")},
        {QStringLiteral("notificationId"), it.id},
        {QStringLiteral("category"), displayCategory},
        {QStringLiteral("kind"), it.kind},
        {QStringLiteral("title"), it.title},
        {QStringLiteral("body"), it.body},
        {QStringLiteral("actorName"), it.actorName},
        {QStringLiteral("actorAvatarMxc"), it.actorAvatarMxc},
        {QStringLiteral("actorAvatarMonogram"), it.actorAvatarMonogram},
        {QStringLiteral("actorAvatarColorIndex"), it.actorAvatarColorIndex},
        {QStringLiteral("isRead"), it.isRead},
        {QStringLiteral("timestampText"), formatRelativeTimestamp(it.createdAtMs)},
        {QStringLiteral("fullTimestampText"), formatFullTimestamp(it.createdAtMs)},
        {QStringLiteral("browserUrl"), it.browserUrl},
        {QStringLiteral("hasDocumentTarget"), it.hasDocumentTarget},
        {QStringLiteral("documentId"), it.documentId},
        {QStringLiteral("documentKind"), it.documentKind},
        {QStringLiteral("documentTitle"), it.documentTitle},
        {QStringLiteral("documentUrl"), it.documentUrl},
        {QStringLiteral("targetRoomId"), it.targetRoomId},
        {QStringLiteral("targetMessageId"), it.targetMessageId},
        {QStringLiteral("targetSpaceId"), it.targetSpaceId},
        {QStringLiteral("targetPostId"), it.targetPostId},
        {QStringLiteral("targetRequestId"), it.targetRequestId},
        {QStringLiteral("requestAvailableEvents"), it.requestAvailableEvents},
        {QStringLiteral("isActionableSpaceInvitation"), openInvite},
        {QStringLiteral("sectionBucket"), classifyBucket(it)},
    };
}

bool NotificationFeedModel::isItemActionableSpaceInvitation(const AlkemioNotificationItemDto &item) const {
    if (!item.targetRequestId.isEmpty() && isRequestSettled(item.targetRequestId)) {
        return false;
    }
    return isActionableSpaceInvitation(item);
}

QString NotificationFeedModel::classifyBucketForItem(const AlkemioNotificationItemDto &item) const {
    const bool isMention = item.kind.contains(QLatin1String("mention"), Qt::CaseInsensitive) ||
                           item.category.contains(QLatin1String("mention"), Qt::CaseInsensitive);
    const bool isReply = item.kind.contains(QLatin1String("reply"), Qt::CaseInsensitive) ||
                         item.kind.contains(QLatin1String("comment"), Qt::CaseInsensitive);
    const bool isOpenInvite = isItemActionableSpaceInvitation(item);
    const bool isPoll = item.kind.contains(QLatin1String("poll"), Qt::CaseInsensitive) ||
                        item.category.contains(QLatin1String("poll"), Qt::CaseInsensitive);
    if (!item.isRead) {
        if (isMention || isReply || isOpenInvite || isPoll) {
            return QStringLiteral("needs_you");
        }
        return QStringLiteral("moved");
    }
    if (isOpenInvite || isPoll) {
        return QStringLiteral("still_open");
    }
    return QStringLiteral("earlier");
}

QVariantMap NotificationFeedModel::itemToVariantMapForModel(const AlkemioNotificationItemDto &it) const {
    QVariantMap out = itemToVariantMap(it);
    out.insert(QStringLiteral("isActionableSpaceInvitation"), isItemActionableSpaceInvitation(it));
    out.insert(QStringLiteral("sectionBucket"), classifyBucketForItem(it));
    return out;
}

void NotificationFeedModel::rebuildBriefing() {
    QVector<AlkemioNotificationItemDto> needsYou;
    QVector<AlkemioNotificationItemDto> moved;
    QVector<AlkemioNotificationItemDto> stillOpen;
    QVector<AlkemioNotificationItemDto> earlier;
    for (const auto &it : m_visibleItems) {
        const QString bucket = classifyBucketForItem(it);
        if (bucket == QLatin1String("needs_you")) {
            needsYou.append(it);
        } else if (bucket == QLatin1String("moved")) {
            moved.append(it);
        } else if (bucket == QLatin1String("still_open")) {
            stillOpen.append(it);
        } else {
            earlier.append(it);
        }
    }

    QStringList queueIds;
    queueIds.reserve(needsYou.size());
    for (const auto &it : needsYou) {
        queueIds.append(it.id);
    }

    QVariantList entries;
    auto appendSection = [this, &entries](const QString &bucket, const QVector<AlkemioNotificationItemDto> &items) {
        if (items.isEmpty()) {
            return;
        }
        entries.append(QVariantMap{
            {QStringLiteral("entryType"), QStringLiteral("section")},
            {QStringLiteral("bucket"), bucket},
            {QStringLiteral("count"), static_cast<int>(items.size())},
        });
        for (const auto &it : items) {
            entries.append(itemToVariantMapForModel(it));
        }
    };

    appendSection(QStringLiteral("needs_you"), needsYou);
    appendSection(QStringLiteral("moved"), moved);

    if (!m_visibleItems.isEmpty() && (!needsYou.isEmpty() || !moved.isEmpty() || !stillOpen.isEmpty() || !earlier.isEmpty())) {
        entries.append(QVariantMap{
            {QStringLiteral("entryType"), QStringLiteral("caught_up_divider")},
        });
    }

    appendSection(QStringLiteral("still_open"), stillOpen);
    appendSection(QStringLiteral("earlier"), earlier);

    m_briefingEntries = std::move(entries);
    m_needsYouIds = std::move(queueIds);
    emit briefingChanged();
}

void NotificationFeedModel::rebuildVisible() {
    beginResetModel();
    m_visibleItems.clear();
    for (const auto &it : m_allItems) {
        if (!matchesFilter(it, m_filter)) {
            continue;
        }
        m_visibleItems.append(it);
    }
    endResetModel();
    emit countChanged();
    rebuildBriefing();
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

QString NotificationFeedModel::formatFullTimestamp(std::int64_t tsMs) {
    if (tsMs <= 0) {
        return {};
    }
    const QDateTime dt = QDateTime::fromMSecsSinceEpoch(tsMs);
    const QDateTime now = QDateTime::currentDateTime();
    if (dt.date() == now.date()) {
        return QStringLiteral("Today \u00B7 %1").arg(dt.toString(QStringLiteral("HH:mm")));
    }
    if (dt.date().daysTo(now.date()) == 1) {
        return QStringLiteral("Yesterday \u00B7 %1").arg(dt.toString(QStringLiteral("HH:mm")));
    }
    return dt.toString(QStringLiteral("d MMM yyyy \u00B7 HH:mm"));
}

} // namespace alkemio::bridge
