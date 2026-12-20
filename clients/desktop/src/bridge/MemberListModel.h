#pragma once

#include "bridge/BackendTypes.h"

#include <QAbstractListModel>
#include <QVector>

namespace alkemio::bridge {

class MemberListModel final : public QAbstractListModel {
    Q_OBJECT
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)

public:
    enum Roles {
        ActorIdRole = Qt::UserRole + 1,
        DisplayNameRole,
        AvatarMxcRole,
        AvatarMonogramRole,
        AvatarColorIndexRole,
        RoleLabelRole,
        IsOnlineRole,
    };

    explicit MemberListModel(QObject *parent = nullptr);

    int rowCount(const QModelIndex &parent = QModelIndex()) const override;
    QVariant data(const QModelIndex &index, int role = Qt::DisplayRole) const override;
    QHash<int, QByteArray> roleNames() const override;

    void setMembers(const QVector<RoomMemberDto> &members);

signals:
    void countChanged();

private:
    QVector<RoomMemberDto> m_members;
};

} // namespace alkemio::bridge
