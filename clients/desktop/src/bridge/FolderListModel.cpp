#include "bridge/FolderListModel.h"

#include <QVariantList>
#include <QVariantMap>

namespace alkemio::bridge {

namespace {

QString kindToString(ChatFolderKind k) {
    switch (k) {
    case ChatFolderKind::All: return QStringLiteral("all");
    case ChatFolderKind::Unread: return QStringLiteral("unread");
    case ChatFolderKind::People: return QStringLiteral("people");
    case ChatFolderKind::Groups: return QStringLiteral("groups");
    case ChatFolderKind::Custom: return QStringLiteral("custom");
    }
    return QStringLiteral("custom");
}

QString localizedTitleForFolder(const ChatFolderSummaryDto &f) {
    if (!f.title.isEmpty()) {
        return f.title;
    }
    switch (f.kind) {
    case ChatFolderKind::All: return QStringLiteral("All");
    case ChatFolderKind::Unread: return QStringLiteral("Unread");
    case ChatFolderKind::People: return QStringLiteral("People");
    case ChatFolderKind::Groups: return QStringLiteral("Groups");
    case ChatFolderKind::Custom: return QStringLiteral("Folder");
    }
    return QStringLiteral("All");
}

} // namespace

FolderListModel::FolderListModel(QObject *parent) : QAbstractListModel(parent) {}

int FolderListModel::rowCount(const QModelIndex &parent) const {
    return parent.isValid() ? 0 : static_cast<int>(m_visibleFolders.size());
}

QVariant FolderListModel::data(const QModelIndex &index, int role) const {
    if (!index.isValid() || index.row() < 0 || index.row() >= m_visibleFolders.size()) {
        return {};
    }
    const auto &f = m_visibleFolders.at(index.row());
    switch (role) {
    case FolderIdRole: return f.id;
    case KindRole: return kindToString(f.kind);
    case TitleRole: return localizedTitleForFolder(f);
    case IconEmojiRole: return f.iconEmoji;
    case PositionRole: return static_cast<int>(f.position);
    case IsHiddenRole: return f.isHidden;
    case ShowsUnreadCountRole: return f.showsUnreadCount;
    case IsCustomRole: return f.kind == ChatFolderKind::Custom;
    case ChatCountRole: return f.chatCount;
    case UnreadChatCountRole: return f.unreadChatCount;
    case MutedUnreadChatCountRole: return f.mutedUnreadChatCount;
    case MentionCountRole: return f.mentionCount;
    default: return {};
    }
}

QHash<int, QByteArray> FolderListModel::roleNames() const {
    return {
        {FolderIdRole, "folderId"},
        {KindRole, "kind"},
        {TitleRole, "title"},
        {IconEmojiRole, "iconEmoji"},
        {PositionRole, "position"},
        {IsHiddenRole, "isHidden"},
        {ShowsUnreadCountRole, "showsUnreadCount"},
        {IsCustomRole, "isCustom"},
        {ChatCountRole, "chatCount"},
        {UnreadChatCountRole, "unreadChatCount"},
        {MutedUnreadChatCountRole, "mutedUnreadChatCount"},
        {MentionCountRole, "mentionCount"},
    };
}

void FolderListModel::setFolders(const QVector<ChatFolderSummaryDto> &folders) {
    m_allFolders = folders;
    QVector<ChatFolderSummaryDto> visible;
    visible.reserve(folders.size());
    for (const auto &f : folders) {
        if (!f.isHidden || f.kind == ChatFolderKind::All) {
            visible.append(f);
        }
    }
    beginResetModel();
    m_visibleFolders = std::move(visible);
    endResetModel();
    emit countChanged();
}

int FolderListModel::customCount() const {
    int n = 0;
    for (const auto &f : m_allFolders) {
        if (f.kind == ChatFolderKind::Custom) {
            ++n;
        }
    }
    return n;
}

bool FolderListModel::hasCustomUnread() const {
    for (const auto &f : m_allFolders) {
        if (f.kind == ChatFolderKind::Custom && f.showsUnreadCount && f.unreadChatCount > 0) {
            return true;
        }
    }
    return false;
}

QString FolderListModel::folderIdAt(int row) const {
    if (row < 0 || row >= m_visibleFolders.size()) {
        return {};
    }
    return m_visibleFolders.at(row).id;
}

int FolderListModel::indexOfFolder(const QString &folderId) const {
    for (int i = 0; i < m_visibleFolders.size(); ++i) {
        if (m_visibleFolders.at(i).id == folderId) {
            return i;
        }
    }
    return -1;
}

QVariantMap FolderListModel::folderInfo(const QString &folderId) const {
    for (const auto &f : m_allFolders) {
        if (f.id == folderId) {
            QVariantMap m;
            m.insert(QStringLiteral("folderId"), f.id);
            m.insert(QStringLiteral("kind"), kindToString(f.kind));
            m.insert(QStringLiteral("title"), localizedTitleForFolder(f));
            m.insert(QStringLiteral("iconEmoji"), f.iconEmoji);
            m.insert(QStringLiteral("isCustom"), f.kind == ChatFolderKind::Custom);
            m.insert(QStringLiteral("showsUnreadCount"), f.showsUnreadCount);
            m.insert(QStringLiteral("isHidden"), f.isHidden);
            return m;
        }
    }
    return {};
}

QVariantList FolderListModel::customFoldersList() const {
    QVariantList out;
    for (const auto &f : m_allFolders) {
        if (f.kind == ChatFolderKind::Custom) {
            QVariantMap m;
            m.insert(QStringLiteral("folderId"), f.id);
            m.insert(QStringLiteral("title"), f.title);
            m.insert(QStringLiteral("iconEmoji"), f.iconEmoji);
            out.append(m);
        }
    }
    return out;
}

QVariantList FolderListModel::allFoldersList() const {
    QVariantList out;
    out.reserve(m_visibleFolders.size());
    for (const auto &f : m_visibleFolders) {
        QVariantMap m;
        m.insert(QStringLiteral("folderId"), f.id);
        m.insert(QStringLiteral("kind"), kindToString(f.kind));
        m.insert(QStringLiteral("title"), localizedTitleForFolder(f));
        m.insert(QStringLiteral("iconEmoji"), f.iconEmoji);
        m.insert(QStringLiteral("isCustom"), f.kind == ChatFolderKind::Custom);
        out.append(m);
    }
    return out;
}

QStringList FolderListModel::orderedFolderIds() const {
    QStringList ids;
    ids.reserve(m_visibleFolders.size());
    for (const auto &f : m_visibleFolders) {
        ids.append(f.id);
    }
    return ids;
}

} // namespace alkemio::bridge
