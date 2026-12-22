#pragma once

#include "bridge/BackendTypes.h"

#include <QAbstractListModel>
#include <QHash>
#include <QVector>

namespace alkemio::bridge {

/// Captured top-edge viewport anchor before an older-history prepend (0.0px exact restoration,
/// mirroring macOS ADR-0012 `TimelineViewportPlanner`).
struct TimelineViewportAnchor {
    QString messageId;
    double offsetFromViewportTop = 0.0;
};

/// Virtualised flat-grouped timeline model (Clarity §3.5).
class TimelineModel final : public QAbstractListModel {
    Q_OBJECT
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)

public:
    enum Roles {
        MessageIdRole = Qt::UserRole + 1,
        SenderIdRole,
        SenderNameRole,
        SenderAvatarMxcRole,
        SenderAvatarMonogramRole,
        SenderAvatarColorIndexRole,
        SenderPresenceRole,
        SenderIsOnlineRole,
        IsSelfRole,
        TimestampMsRole,
        TimeTextRole,
        BodyPlainRole,
        DisplayBodyPlainRole,
        MediaMxcUriRole,
        MediaFriendlyLabelRole,
        MediaFilenameRole,
        MediaKindRole,
        MediaPreviewSourceRole,
        MediaWidthRole,
        MediaHeightRole,
        MediaSizeBytesRole,
        MediaDurationMsRole,
        IsVoiceNoteRole,
        IsEditedRole,
        IsRedactedRole,
        MentionsMeRole,
        ReplyToIdRole,
        ReplyPreviewSenderRole,
        ReplyPreviewSnippetRole,
        ReplyQuoteExcerptRole,
        ThreadReplyCountRole,
        ReactionsRole,
        SendStateRole,
        IsReadByPeerRole,
        IsGroupStartRole,
        IsGroupEndRole,
        ShowDateSeparatorRole,
        DateLabelRole,
        ShowUnreadDividerRole,
    };

    explicit TimelineModel(QObject *parent = nullptr);

    int rowCount(const QModelIndex &parent = QModelIndex()) const override;
    QVariant data(const QModelIndex &index, int role = Qt::DisplayRole) const override;
    QHash<int, QByteArray> roleNames() const override;

    void setItems(const QVector<TimelineItemDto> &items, const QString &unreadMarkerMessageId = QString());
    void updateSenderPresence(const QHash<QString, PresenceState> &presenceByActor);

    /// Prepends older history rows while keeping existing rows intact; returns the count inserted.
    int prependItems(const QVector<TimelineItemDto> &olderItems);

    Q_INVOKABLE int indexOfMessage(const QString &messageId) const;
    Q_INVOKABLE QVariantMap messageInfo(const QString &messageId) const;
    QString latestSentMessageId(const QString &excludedId = QString()) const;

    /// Given a captured top anchor and the surviving anchor's new contentY (`newRowY`),
    /// returns the exact target `contentY` that restores `0.0px` visual drift.
    Q_INVOKABLE static double computeRestoredContentY(double newRowY, double offsetFromViewportTop) {
        return newRowY - offsetFromViewportTop;
    }

signals:
    void countChanged();
    void olderItemsPrepended(int insertedCount);

private:
    struct PresentationFlags {
        bool isGroupStart = true;
        bool isGroupEnd = true;
        bool showDateSeparator = false;
        QString dateLabel;
        bool showUnreadDivider = false;
    };

    void recomputePresentation();
    static QString formatDateLabel(std::int64_t tsMs);
    static QString formatTimeText(std::int64_t tsMs);

    QString m_unreadMarkerMessageId;
    QVector<TimelineItemDto> m_items;
    QVector<PresentationFlags> m_flags;
    QHash<QString, PresenceState> m_senderPresenceById;
};

} // namespace alkemio::bridge
