#include "bridge/DocumentDiscussionController.h"

namespace alkemio::bridge {

DocumentDiscussionController::DocumentDiscussionController(AlkemioBackend *backend,
                                                           QString roomId,
                                                           QString title,
                                                           QObject *parent)
    : QObject(parent),
      m_backend(backend),
      m_roomId(std::move(roomId)),
      m_title(title.isEmpty() ? QStringLiteral("Discussion") : std::move(title)),
      m_timeline(new TimelineModel(this)) {
    if (m_backend) {
        connect(m_backend, &AlkemioBackend::timelineUpdated, this, [this](const QString &rid) {
            if (!m_closed && m_visible && !m_roomId.isEmpty() && rid == m_roomId) {
                refreshTimeline();
            }
        });
    }
}

DocumentDiscussionController::~DocumentDiscussionController() {
    close();
}

void DocumentDiscussionController::setVisible(bool visible) {
    if (m_closed) {
        return;
    }
    if (visible && m_roomId.isEmpty()) {
        visible = false;
    }
    if (m_visible == visible) {
        return;
    }
    m_visible = visible;
    emit changed();
    if (m_visible) {
        acquireInterest();
    } else {
        releaseInterest();
    }
}

void DocumentDiscussionController::updateRoom(const QString &roomId, const QString &title) {
    if (m_closed) {
        return;
    }
    const QString nextRoom = roomId.trimmed();
    if (!title.isEmpty()) {
        m_title = title;
    }
    if (!nextRoom.isEmpty() && nextRoom != m_roomId) {
        const bool wasVisible = m_visible;
        releaseInterest();
        m_roomId = nextRoom;
        if (wasVisible) {
            acquireInterest();
        }
    }
    emit changed();
}

void DocumentDiscussionController::toggle() {
    setVisible(!m_visible);
}

void DocumentDiscussionController::sendMessage(const QString &text) {
    if (m_closed || !m_backend || m_roomId.isEmpty()) {
        emit discussionSendFinished(false);
        return;
    }
    const QString trimmed = text.trimmed();
    if (trimmed.isEmpty()) {
        emit discussionSendFinished(false);
        return;
    }
    const QString targetRoom = m_roomId;
    QPointer<DocumentDiscussionController> self(this);
    m_backend->sendTextMessage(
        targetRoom, trimmed, QString(),
        [self, targetRoom](BackendResult<TimelineItemDto> res) {
            if (!self) {
                return;
            }
            if (self->m_closed || !res.isOk()) {
                emit self->discussionSendFinished(false);
                return;
            }
            if (self->m_roomId == targetRoom) {
                self->refreshTimeline();
            }
            emit self->discussionSendFinished(true);
        });
}

void DocumentDiscussionController::close() {
    if (m_closed) {
        return;
    }
    m_closed = true;
    if (m_visible) {
        m_visible = false;
        emit changed();
    }
    releaseInterest();
}

void DocumentDiscussionController::acquireInterest() {
    if (m_closed || !m_backend || m_roomId.isEmpty()) {
        return;
    }
    releaseInterest();
    refreshTimeline();
    const quint64 gen = ++m_leaseGen;
    QPointer<DocumentDiscussionController> self(this);
    QPointer<AlkemioBackend> backendPtr(m_backend);
    m_backend->acquireRoomInterest(
        m_roomId, RoomKind::Comments,
        [self, backendPtr, gen](BackendResult<quint64> res) {
            if (!res.isOk() || !res.value || *res.value == 0) {
                return;
            }
            const quint64 leaseId = *res.value;
            if (!self || self->m_closed || !self->m_visible || gen != self->m_leaseGen) {
                if (backendPtr) {
                    backendPtr->releaseRoomInterest(leaseId, [](BackendResult<Unit>) {});
                }
                return;
            }
            self->m_leaseId = leaseId;
            self->refreshTimeline();
        });
}

void DocumentDiscussionController::releaseInterest() {
    ++m_leaseGen;
    if (m_leaseId != 0 && m_backend) {
        const quint64 leaseId = m_leaseId;
        m_leaseId = 0;
        m_backend->releaseRoomInterest(leaseId, [](BackendResult<Unit>) {});
    }
}

void DocumentDiscussionController::refreshTimeline() {
    if (!m_backend || m_roomId.isEmpty() || !m_timeline) {
        return;
    }
    m_timeline->setItems(m_backend->cachedTimeline(m_roomId));
}

} // namespace alkemio::bridge
