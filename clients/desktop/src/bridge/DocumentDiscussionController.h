#pragma once

#include "bridge/AlkemioBackend.h"
#include "bridge/TimelineModel.h"

#include <QObject>
#include <QPointer>
#include <QString>

namespace alkemio::bridge {

/// Independent per-window attached Discussion controller for popped-out Memo & Whiteboard windows
/// (`ADR-0018` — "a discussion never floats alone" + Opus R2 #5 isolation).
/// Owns its own `TimelineModel` and `RoomInterest` lease, completely isolated from the main
/// window's Space workbench discussion drawer or Chats navigation.
class DocumentDiscussionController final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString roomId READ roomId NOTIFY changed)
    Q_PROPERTY(QString title READ title NOTIFY changed)
    Q_PROPERTY(bool hasRoom READ hasRoom NOTIFY changed)
    Q_PROPERTY(bool visible READ visible WRITE setVisible NOTIFY changed)
    Q_PROPERTY(alkemio::bridge::TimelineModel *timeline READ timeline CONSTANT)

public:
    explicit DocumentDiscussionController(AlkemioBackend *backend,
                                          QString slotName,
                                          QString roomId,
                                          QString title,
                                          QObject *parent = nullptr);
    ~DocumentDiscussionController() override;

    QString slotName() const { return m_slotName; }
    QString roomId() const { return m_roomId; }
    QString title() const { return m_title; }
    bool hasRoom() const { return !m_roomId.isEmpty(); }
    bool visible() const { return m_visible; }
    TimelineModel *timeline() const { return m_timeline; }

    void setVisible(bool visible);
    void updateRoom(const QString &roomId, const QString &title);

    Q_INVOKABLE void toggle();
    Q_INVOKABLE void sendMessage(const QString &text);
    Q_INVOKABLE void close();

signals:
    void changed();
    void discussionSendFinished(bool ok);

private:
    void acquireInterest();
    void releaseInterest();
    void refreshTimeline();

    QPointer<AlkemioBackend> m_backend;
    QString m_slotName;
    QString m_roomId;
    QString m_title;
    bool m_visible = false;
    bool m_closed = false;
    TimelineModel *m_timeline = nullptr;
};

} // namespace alkemio::bridge
