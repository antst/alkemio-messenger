#pragma once

#include "bridge/BackendTypes.h"

#include <QAbstractListModel>
#include <QVector>

namespace alkemio::bridge {

/// Unified `Ctrl+K` Quick Switcher model ranking both Chats and Folders (Clarity §3.9 & §6.9).
class QuickSwitcherModel final : public QAbstractListModel {
    Q_OBJECT
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)

public:
    enum Roles {
        KindRole = Qt::UserRole + 1,
        ItemIdRole,
        TitleRole,
        SubtitleRole,
        AvatarMxcRole,
        AvatarMonogramRole,
        AvatarColorIndexRole,
        IconEmojiRole,
        UnreadCountRole,
        IsMutedRole,
    };

    explicit QuickSwitcherModel(QObject *parent = nullptr);

    int rowCount(const QModelIndex &parent = QModelIndex()) const override;
    QVariant data(const QModelIndex &index, int role = Qt::DisplayRole) const override;
    QHash<int, QByteArray> roleNames() const override;

    void setItems(const QVector<QuickSwitcherItemDto> &items);
    std::optional<QuickSwitcherItemDto> itemAt(int row) const;

signals:
    void countChanged();

private:
    QVector<QuickSwitcherItemDto> m_items;
};

} // namespace alkemio::bridge
