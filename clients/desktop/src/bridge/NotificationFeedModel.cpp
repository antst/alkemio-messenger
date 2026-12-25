#include "bridge/NotificationFeedModel.h"
#include "bridge/RustCoreHelpers.h"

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
    case DocumentDiscussionRoomIdRole: return it.documentDiscussionRoomId;
    case TargetRoomIdRole: return it.targetRoomId;
    case TargetMessageIdRole: return it.targetMessageId;
    case TargetSpaceIdRole: return it.targetSpaceId;
    case TargetPostIdRole: return it.targetPostId;
    case TargetRequestIdRole: return it.targetRequestId;
    case HasInvitationActionRole: return isItemActionableSpaceInvitation(it);
    case InvitationRequestIdRole: return it.invitationRequestId;
    case InvitationSpaceIdRole: return it.invitationSpaceId;
    case InvitationAcceptEventRole: return it.invitationAcceptEvent;
    case InvitationRejectEventRole: return it.invitationRejectEvent;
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
        {DocumentDiscussionRoomIdRole, "documentDiscussionRoomId"},
        {TargetRoomIdRole, "targetRoomId"},
        {TargetMessageIdRole, "targetMessageId"},
        {TargetSpaceIdRole, "targetSpaceId"},
        {TargetPostIdRole, "targetPostId"},
        {TargetRequestIdRole, "targetRequestId"},
        {HasInvitationActionRole, "hasInvitationAction"},
        {InvitationRequestIdRole, "invitationRequestId"},
        {InvitationSpaceIdRole, "invitationSpaceId"},
        {InvitationAcceptEventRole, "invitationAcceptEvent"},
        {InvitationRejectEventRole, "invitationRejectEvent"},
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
    auto applyLocalState = [this](AlkemioNotificationItemDto &item) {
        const QString reqId = !item.invitationRequestId.isEmpty()
                                  ? item.invitationRequestId
                                  : item.targetRequestId;
        if (!reqId.isEmpty() && m_respondedRequestIds.contains(reqId)) {
            item.hasInvitationAction = false;
            item.invitationRequestId.clear();
            item.invitationSpaceId.clear();
            item.invitationAcceptEvent.clear();
            item.invitationRejectEvent.clear();
            item.isRead = true;
        }
    };
    if (!append) {
        m_allItems = page.items;
        for (auto &it : m_allItems) {
            applyLocalState(it);
        }
    } else {
        QSet<QString> seen;
        seen.reserve(m_allItems.size());
        for (const auto &it : m_allItems) {
            seen.insert(it.id);
        }
        for (auto it : page.items) {
            if (!seen.contains(it.id)) {
                applyLocalState(it);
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

QStringList NotificationFeedModel::markIdsReadLocally(const QStringList &ids) {
    QStringList flipped;
    if (ids.isEmpty()) {
        return flipped;
    }
    const QSet<QString> idSet(ids.begin(), ids.end());
    for (auto &it : m_allItems) {
        if (!it.isRead && idSet.contains(it.id)) {
            it.isRead = true;
            flipped.append(it.id);
        }
    }
    if (!flipped.isEmpty()) {
        m_unreadCount = qMax(0, m_unreadCount - static_cast<int>(flipped.size()));
        emit unreadCountChanged();
        rebuildVisible();
    }
    return flipped;
}

QStringList NotificationFeedModel::markIdsUnreadLocally(const QStringList &ids) {
    QStringList flipped;
    if (ids.isEmpty()) {
        return flipped;
    }
    const QSet<QString> idSet(ids.begin(), ids.end());
    for (auto &it : m_allItems) {
        if (it.isRead && idSet.contains(it.id)) {
            it.isRead = false;
            flipped.append(it.id);
        }
    }
    if (!flipped.isEmpty()) {
        m_unreadCount += static_cast<int>(flipped.size());
        emit unreadCountChanged();
        rebuildVisible();
    }
    return flipped;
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
        if (it.invitationRequestId == rid || it.targetRequestId == rid) {
            if (!it.isRead) {
                it.isRead = true;
                ++newlyRead;
            }
            it.hasInvitationAction = false;
            it.invitationRequestId.clear();
            it.invitationSpaceId.clear();
            it.invitationAcceptEvent.clear();
            it.invitationRejectEvent.clear();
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

void NotificationFeedModel::markPollVotedLocally(const QString &postId) {
    const QString pid = postId.trimmed();
    if (pid.isEmpty() || m_votedPollPostIds.contains(pid)) {
        return;
    }
    m_votedPollPostIds.insert(pid);
    rebuildVisible();
}

void NotificationFeedModel::markQueueItemCompletedLocally(const QString &notificationId) {
    const QString nid = notificationId.trimmed();
    if (nid.isEmpty() || m_completedQueueItemIds.contains(nid)) {
        return;
    }
    m_completedQueueItemIds.insert(nid);
    rebuildVisible();
}

void NotificationFeedModel::toggleGroupExpanded(const QString &groupId) {
    const QString gid = groupId.trimmed();
    if (gid.isEmpty()) {
        return;
    }
    if (m_expandedGroupIds.contains(gid)) {
        m_expandedGroupIds.remove(gid);
    } else {
        m_expandedGroupIds.insert(gid);
    }
    rebuildBriefing();
}

void NotificationFeedModel::setGroupExpanded(const QString &groupId, bool expanded) {
    const QString gid = groupId.trimmed();
    if (gid.isEmpty()) {
        return;
    }
    const bool already = m_expandedGroupIds.contains(gid);
    if (already == expanded) {
        return;
    }
    if (expanded) {
        m_expandedGroupIds.insert(gid);
    } else {
        m_expandedGroupIds.remove(gid);
    }
    rebuildBriefing();
}

bool NotificationFeedModel::isGroupExpanded(const QString &groupId) const {
    return m_expandedGroupIds.contains(groupId.trimmed());
}

void NotificationFeedModel::clear() {
    m_allItems.clear();
    m_respondedRequestIds.clear();
    m_votedPollPostIds.clear();
    m_completedQueueItemIds.clear();
    m_expandedGroupIds.clear();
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
        if (it.invitationRequestId == requestId || it.targetRequestId == requestId) {
            return it.id;
        }
    }
    return {};
}

bool NotificationFeedModel::isActionableSpaceInvitation(const AlkemioNotificationItemDto &item) {
    // WP-M7-1c DRY: strictly driven by Rust's authoritative `has_invitation_action` / `invitation_*`.
    return item.hasInvitationAction &&
           !item.invitationRequestId.trimmed().isEmpty() &&
           !item.invitationAcceptEvent.trimmed().isEmpty() &&
           !item.invitationRejectEvent.trimmed().isEmpty();
}

bool NotificationFeedModel::isItemActionableSpaceInvitation(const AlkemioNotificationItemDto &item) const {
    if (!isActionableSpaceInvitation(item)) {
        return false;
    }
    return !m_respondedRequestIds.contains(item.invitationRequestId);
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
        return item.hasInvitationAction;
    }
    return true;
}

QString NotificationFeedModel::classifyBucket(const AlkemioNotificationItemDto &item) {
    return RustCoreHelpers::classifyActivityBriefingSection(item);
}

QString NotificationFeedModel::classifyBucketForItem(const AlkemioNotificationItemDto &item) const {
    const QStringList answered(m_respondedRequestIds.begin(), m_respondedRequestIds.end());
    const QStringList voted(m_votedPollPostIds.begin(), m_votedPollPostIds.end());
    const QStringList completed(m_completedQueueItemIds.begin(), m_completedQueueItemIds.end());
    return RustCoreHelpers::classifyActivityBriefingSection(item, answered, voted, completed);
}

QVariantMap NotificationFeedModel::itemToVariantMap(const AlkemioNotificationItemDto &it) {
    const bool openInvite = isActionableSpaceInvitation(it);
    const QString displayCategory = openInvite ? QStringLiteral("Invitation") : it.category;
    const QString bucket = classifyBucket(it);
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
        {QStringLiteral("documentDiscussionRoomId"), it.documentDiscussionRoomId},
        {QStringLiteral("targetRoomId"), it.targetRoomId},
        {QStringLiteral("targetMessageId"), it.targetMessageId},
        {QStringLiteral("targetSpaceId"), it.targetSpaceId},
        {QStringLiteral("targetPostId"), it.targetPostId},
        {QStringLiteral("targetRequestId"), it.targetRequestId},
        {QStringLiteral("hasInvitationAction"), openInvite},
        {QStringLiteral("invitationRequestId"), it.invitationRequestId},
        {QStringLiteral("invitationSpaceId"), it.invitationSpaceId},
        {QStringLiteral("invitationAcceptEvent"), it.invitationAcceptEvent},
        {QStringLiteral("invitationRejectEvent"), it.invitationRejectEvent},
        {QStringLiteral("isActionableSpaceInvitation"), openInvite},
        {QStringLiteral("briefingSection"), bucket},
        {QStringLiteral("sectionBucket"), bucket},
    };
}

QVariantMap NotificationFeedModel::itemToVariantMapForModel(const AlkemioNotificationItemDto &it) const {
    QVariantMap out = itemToVariantMap(it);
    const bool openInvite = isItemActionableSpaceInvitation(it);
    const QString bucket = classifyBucketForItem(it);
    out.insert(QStringLiteral("hasInvitationAction"), openInvite);
    out.insert(QStringLiteral("isActionableSpaceInvitation"), openInvite);
    out.insert(QStringLiteral("briefingSection"), bucket);
    out.insert(QStringLiteral("sectionBucket"), bucket);
    return out;
}

void NotificationFeedModel::rebuildBriefing() {
    const QStringList answered(m_respondedRequestIds.begin(), m_respondedRequestIds.end());
    const QStringList voted(m_votedPollPostIds.begin(), m_votedPollPostIds.end());
    const QStringList completed(m_completedQueueItemIds.begin(), m_completedQueueItemIds.end());

    QHash<QString, AlkemioNotificationItemDto> byId;
    byId.reserve(m_visibleItems.size());
    for (const auto &it : m_visibleItems) {
        byId.insert(it.id, it);
    }

    const QVector<ActivityBriefingGroupDto> groups =
        RustCoreHelpers::groupActivityBriefingItems(m_visibleItems, answered, voted, completed);

    QVector<ActivityBriefingGroupDto> needsYou;
    QVector<ActivityBriefingGroupDto> moved;
    QVector<ActivityBriefingGroupDto> stillOpen;
    QVector<ActivityBriefingGroupDto> earlier;
    for (const auto &g : groups) {
        if (g.section == QLatin1String("needs_you")) {
            needsYou.append(g);
        } else if (g.section == QLatin1String("moved")) {
            moved.append(g);
        } else if (g.section == QLatin1String("still_open")) {
            stillOpen.append(g);
        } else {
            earlier.append(g);
        }
    }

    QStringList queueIds;
    queueIds.reserve(needsYou.size());
    for (const auto &g : needsYou) {
        if (!g.primaryItemId.isEmpty()) {
            queueIds.append(g.primaryItemId);
        }
    }

    QVariantList entries;
    auto appendSection = [this, &entries, &byId](const QString &bucket,
                                                 const QVector<ActivityBriefingGroupDto> &secGroups) {
        if (secGroups.isEmpty()) {
            return;
        }
        int totalItems = 0;
        for (const auto &g : secGroups) {
            totalItems += qMax(1, g.totalCount);
        }
        entries.append(QVariantMap{
            {QStringLiteral("entryType"), QStringLiteral("section")},
            {QStringLiteral("bucket"), bucket},
            {QStringLiteral("count"), totalItems},
        });
        for (const auto &g : secGroups) {
            const auto primIt = byId.constFind(g.primaryItemId);
            if (!g.isGrouped || g.totalCount < 2) {
                if (primIt != byId.constEnd()) {
                    entries.append(itemToVariantMapForModel(*primIt));
                }
                continue;
            }
            QVariantList children;
            children.reserve(g.itemIds.size());
            for (const QString &cid : g.itemIds) {
                const auto cit = byId.constFind(cid);
                if (cit != byId.constEnd()) {
                    children.append(itemToVariantMapForModel(*cit));
                }
            }
            const QVariantMap primMap =
                (primIt != byId.constEnd()) ? itemToVariantMapForModel(*primIt) : QVariantMap{};
            entries.append(QVariantMap{
                {QStringLiteral("entryType"), QStringLiteral("group")},
                {QStringLiteral("groupId"), g.groupId},
                {QStringLiteral("bucket"), bucket},
                {QStringLiteral("primaryItemId"), g.primaryItemId},
                {QStringLiteral("itemIds"), g.itemIds},
                {QStringLiteral("targetPostId"), g.targetPostId},
                {QStringLiteral("targetTitle"), g.targetTitle},
                {QStringLiteral("actorNames"), g.actorNames},
                {QStringLiteral("totalCount"), g.totalCount},
                {QStringLiteral("unreadCount"), g.unreadCount},
                {QStringLiteral("isRead"), g.unreadCount == 0},
                {QStringLiteral("timestampText"), formatRelativeTimestamp(g.latestCreatedAtMs)},
                {QStringLiteral("isExpanded"), m_expandedGroupIds.contains(g.groupId)},
                {QStringLiteral("primaryItem"), primMap},
                {QStringLiteral("children"), children},
            });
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
