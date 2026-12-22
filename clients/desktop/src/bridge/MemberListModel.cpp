#include "bridge/MemberListModel.h"

namespace alkemio::bridge {

MemberListModel::MemberListModel(QObject *parent) : QAbstractListModel(parent) {}

int MemberListModel::rowCount(const QModelIndex &parent) const {
    return parent.isValid() ? 0 : static_cast<int>(m_members.size());
}

QVariant MemberListModel::data(const QModelIndex &index, int role) const {
    if (!index.isValid() || index.row() < 0 || index.row() >= m_members.size()) {
        return {};
    }
    const auto &m = m_members.at(index.row());
    switch (role) {
    case ActorIdRole: return m.actorId;
    case DisplayNameRole:
        return m.displayName.isEmpty() ? QStringLiteral("Unknown person") : m.displayName;
    case AvatarMxcRole: return m.avatarMxc;
    case AvatarMonogramRole: return m.avatarMonogram;
    case AvatarColorIndexRole: return static_cast<int>(m.avatarColorIndex);
    case RoleLabelRole:
        switch (m.role) {
        case MemberRole::Admin: return QStringLiteral("Admin");
        case MemberRole::Moderator: return QStringLiteral("Moderator");
        case MemberRole::Member: return QString();
        case MemberRole::ReadOnly: return QStringLiteral("Read-only");
        }
        return {};
    case IsOnlineRole: return m.presence == PresenceState::Online;
    case PresenceRole: return presenceStateToString(m.presence);
    default: return {};
    }
}

QHash<int, QByteArray> MemberListModel::roleNames() const {
    return {
        {ActorIdRole, "actorId"},
        {DisplayNameRole, "displayName"},
        {AvatarMxcRole, "avatarMxc"},
        {AvatarMonogramRole, "avatarMonogram"},
        {AvatarColorIndexRole, "avatarColorIndex"},
        {RoleLabelRole, "roleLabel"},
        {IsOnlineRole, "isOnline"},
        {PresenceRole, "presence"},
    };
}

void MemberListModel::setMembers(const QVector<RoomMemberDto> &members) {
    beginResetModel();
    m_members = members;
    endResetModel();
    emit countChanged();
}

void MemberListModel::updatePresence(const QHash<QString, PresenceState> &presenceByActor) {
    for (int i = 0; i < m_members.size(); ++i) {
        auto &m = m_members[i];
        const auto it = presenceByActor.constFind(m.actorId);
        if (it != presenceByActor.cend() && m.presence != it.value()) {
            m.presence = it.value();
            const QModelIndex idx = index(i, 0);
            emit dataChanged(idx, idx, {IsOnlineRole, PresenceRole});
        }
    }
}

} // namespace alkemio::bridge
