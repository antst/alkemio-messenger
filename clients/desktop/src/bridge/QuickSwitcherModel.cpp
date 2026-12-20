#include "bridge/QuickSwitcherModel.h"

namespace alkemio::bridge {

QuickSwitcherModel::QuickSwitcherModel(QObject *parent) : QAbstractListModel(parent) {}

int QuickSwitcherModel::rowCount(const QModelIndex &parent) const {
    return parent.isValid() ? 0 : static_cast<int>(m_items.size());
}

QVariant QuickSwitcherModel::data(const QModelIndex &index, int role) const {
    if (!index.isValid() || index.row() < 0 || index.row() >= m_items.size()) {
        return {};
    }
    const auto &it = m_items.at(index.row());
    switch (role) {
    case KindRole:
        return (it.kind == QuickSwitcherKind::Folder) ? QStringLiteral("folder") : QStringLiteral("chat");
    case ItemIdRole: return it.id;
    case TitleRole: return it.title;
    case SubtitleRole: return it.subtitle;
    case AvatarMxcRole: return it.avatarMxc;
    case AvatarMonogramRole: return it.avatarMonogram;
    case AvatarColorIndexRole: return static_cast<int>(it.avatarColorIndex);
    case IconEmojiRole: return it.iconEmoji;
    case UnreadCountRole: return it.unreadCount;
    case IsMutedRole: return it.isMuted;
    default: return {};
    }
}

QHash<int, QByteArray> QuickSwitcherModel::roleNames() const {
    return {
        {KindRole, "kind"},
        {ItemIdRole, "itemId"},
        {TitleRole, "title"},
        {SubtitleRole, "subtitle"},
        {AvatarMxcRole, "avatarMxc"},
        {AvatarMonogramRole, "avatarMonogram"},
        {AvatarColorIndexRole, "avatarColorIndex"},
        {IconEmojiRole, "iconEmoji"},
        {UnreadCountRole, "unreadCount"},
        {IsMutedRole, "isMuted"},
    };
}

void QuickSwitcherModel::setItems(const QVector<QuickSwitcherItemDto> &items) {
    beginResetModel();
    m_items = items;
    endResetModel();
    emit countChanged();
}

std::optional<QuickSwitcherItemDto> QuickSwitcherModel::itemAt(int row) const {
    if (row < 0 || row >= m_items.size()) {
        return std::nullopt;
    }
    return m_items.at(row);
}

} // namespace alkemio::bridge
