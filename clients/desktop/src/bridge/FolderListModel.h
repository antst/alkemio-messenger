#pragma once

#include "bridge/BackendTypes.h"

#include <QAbstractListModel>
#include <QVector>

namespace alkemio::bridge {

/// Data-driven Chat Folder list model powering `FolderStrip` and Folder Settings (Clarity §6.8).
class FolderListModel final : public QAbstractListModel {
    Q_OBJECT
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)
    Q_PROPERTY(int customCount READ customCount NOTIFY countChanged)
    Q_PROPERTY(bool hasCustomUnread READ hasCustomUnread NOTIFY countChanged)

public:
    enum Roles {
        FolderIdRole = Qt::UserRole + 1,
        KindRole,
        TitleRole,
        IconEmojiRole,
        PositionRole,
        IsHiddenRole,
        ShowsUnreadCountRole,
        IsCustomRole,
        ChatCountRole,
        UnreadChatCountRole,
        MutedUnreadChatCountRole,
        MentionCountRole,
    };

    explicit FolderListModel(QObject *parent = nullptr);

    int rowCount(const QModelIndex &parent = QModelIndex()) const override;
    QVariant data(const QModelIndex &index, int role = Qt::DisplayRole) const override;
    QHash<int, QByteArray> roleNames() const override;

    void setFolders(const QVector<ChatFolderSummaryDto> &folders);
    int customCount() const;
    bool hasCustomUnread() const;

    Q_INVOKABLE QString folderIdAt(int row) const;
    Q_INVOKABLE int indexOfFolder(const QString &folderId) const;
    Q_INVOKABLE QVariantMap folderInfo(const QString &folderId) const;
    Q_INVOKABLE QVariantList customFoldersList() const;
    Q_INVOKABLE QVariantList allFoldersList() const;
    Q_INVOKABLE QStringList orderedFolderIds() const;

signals:
    void countChanged();

private:
    QVector<ChatFolderSummaryDto> m_visibleFolders;
    QVector<ChatFolderSummaryDto> m_allFolders;
};

} // namespace alkemio::bridge
