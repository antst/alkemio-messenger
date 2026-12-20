#pragma once

#include "bridge/BackendTypes.h"

#include <QAbstractListModel>
#include <QVariantList>
#include <QVector>

namespace alkemio::bridge {

class SharedContentModel final : public QAbstractListModel {
    Q_OBJECT
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)
    Q_PROPERTY(bool loading READ loading NOTIFY stateChanged)
    Q_PROPERTY(bool hasMore READ hasMore NOTIFY stateChanged)
    Q_PROPERTY(QString errorMessage READ errorMessage NOTIFY stateChanged)

public:
    enum Roles {
        MessageIdRole = Qt::UserRole + 1,
        RoomIdRole,
        SenderIdRole,
        SenderNameRole,
        TimestampMsRole,
        TimeTextRole,
        KindRole,
        MediaKindRole,
        MxcUriRole,
        MimeTypeRole,
        FilenameRole,
        WidthRole,
        HeightRole,
        SizeBytesRole,
        FileSizeTextRole,
        DurationMsRole,
        DurationTextRole,
        IsVoiceNoteRole,
        UrlRole,
        UrlDomainRole,
        TextSnippetRole,
    };

    explicit SharedContentModel(QObject *parent = nullptr);

    int rowCount(const QModelIndex &parent = QModelIndex()) const override;
    QVariant data(const QModelIndex &index, int role = Qt::DisplayRole) const override;
    QHash<int, QByteArray> roleNames() const override;

    bool loading() const { return m_loading; }
    bool hasMore() const { return m_hasMore; }
    QString errorMessage() const { return m_errorMessage; }

    void setLoading(bool loading);
    void setErrorMessage(const QString &error);
    void setItems(QVector<SharedContentItemDto> items, bool hasMore);
    void appendItems(const QVector<SharedContentItemDto> &items, bool hasMore);
    void clear();

    std::optional<std::int64_t> oldestTimestampMs() const;

    Q_INVOKABLE QVariantList mediaLightboxItems() const;

signals:
    void countChanged();
    void stateChanged();

private:
    static QString formatFileSize(std::uint64_t bytes);
    static QString formatDuration(std::uint64_t durationMs);
    static QString formatRelativeDate(std::int64_t timestampMs);

    QVector<SharedContentItemDto> m_items;
    bool m_loading = false;
    bool m_hasMore = false;
    QString m_errorMessage;
};

} // namespace alkemio::bridge
