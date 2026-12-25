#include "board/WhiteboardCanvasItem.h"
#include "bridge/AlkemioController.h"
#include "bridge/LucideIconProvider.h"
#include "bridge/MockAlkemioBackend.h"
#include "bridge/PdfPageImageProvider.h"
#include "bridge/SpellCheckHighlighter.h"
#include "platform/PlatformShim.h"

#include <QGuiApplication>
#include <QImage>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQuickImageProvider>
#include <QQuickStyle>
#include <QtQuickTest>
#include <memory>

namespace {

class StubMediaProvider final : public QQuickImageProvider {
public:
    StubMediaProvider() : QQuickImageProvider(QQuickImageProvider::Image) {}
    QImage requestImage(const QString & /*id*/, QSize *size, const QSize &requestedSize) override {
        const QSize s = requestedSize.isValid() ? requestedSize : QSize(16, 16);
        QImage img(s, QImage::Format_ARGB32);
        img.fill(QColor(QStringLiteral("#0B7285")));
        if (size) {
            *size = img.size();
        }
        return img;
    }
};

class GapFillTestBackend final : public alkemio::bridge::AlkemioBackend {
    Q_OBJECT
public:
    explicit GapFillTestBackend(QObject *parent = nullptr)
        : AlkemioBackend(parent), m_inner(true) {
        m_rooms = m_inner.cachedConversations();
        for (auto &r : m_rooms) {
            r.unreadCount = 0;
            r.highlightCount = 0;
            r.isMarkedUnread = false;
            m_timelines.insert(r.id, m_inner.cachedTimeline(r.id));
        }
        connect(&m_inner, &AlkemioBackend::sessionChanged, this, &AlkemioBackend::sessionChanged);
    }

    void seedGapState(const QString &roomId) {
        using namespace alkemio::bridge;
        const qint64 nowMs = 1'766'300'000'000LL;
        TimelineItemDto oldMsg;
        oldMsg.id = QStringLiteral("evt-yesterday");
        oldMsg.roomId = roomId;
        oldMsg.senderId = QStringLiteral("actor-maya");
        oldMsg.senderName = QStringLiteral("Maya Lin");
        oldMsg.senderAvatarMonogram = QStringLiteral("ML");
        oldMsg.senderAvatarColorIndex = 1;
        oldMsg.timestampMs = nowMs - 86'400'000LL;
        oldMsg.bodyPlain = QStringLiteral("Yesterday's cached message before offline gap.");
        oldMsg.sendState = SendState::Sent;

        TimelineItemDto latestMsg;
        latestMsg.id = QStringLiteral("evt-latest");
        latestMsg.roomId = roomId;
        latestMsg.senderId = QStringLiteral("actor-liam");
        latestMsg.senderName = QStringLiteral("Liam Patel");
        latestMsg.senderAvatarMonogram = QStringLiteral("LP");
        latestMsg.senderAvatarColorIndex = 2;
        latestMsg.timestampMs = nowMs;
        latestMsg.bodyPlain = QStringLiteral("Today's latest Sliding Sync message at bottom.");
        latestMsg.sendState = SendState::Sent;

        m_timelines.insert(roomId, {oldMsg, latestMsg});
        emit timelineUpdated(roomId);
    }

    void hydrateGapFill(const QString &roomId, int intermediateCount) {
        using namespace alkemio::bridge;
        const qint64 nowMs = 1'766'300'000'000LL;
        QVector<TimelineItemDto> full;
        full.reserve(intermediateCount + 2);

        TimelineItemDto oldMsg;
        oldMsg.id = QStringLiteral("evt-yesterday");
        oldMsg.roomId = roomId;
        oldMsg.senderId = QStringLiteral("actor-maya");
        oldMsg.senderName = QStringLiteral("Maya Lin");
        oldMsg.senderAvatarMonogram = QStringLiteral("ML");
        oldMsg.senderAvatarColorIndex = 1;
        oldMsg.timestampMs = nowMs - 86'400'000LL;
        oldMsg.bodyPlain = QStringLiteral("Yesterday's cached message before offline gap.");
        oldMsg.sendState = SendState::Sent;
        full.append(oldMsg);

        for (int i = 0; i < intermediateCount; ++i) {
            TimelineItemDto mid;
            mid.id = QStringLiteral("evt-gap-%1").arg(i);
            mid.roomId = roomId;
            mid.senderId = (i % 2 == 0) ? QStringLiteral("actor-maya") : QStringLiteral("actor-liam");
            mid.senderName = (i % 2 == 0) ? QStringLiteral("Maya Lin") : QStringLiteral("Liam Patel");
            mid.senderAvatarMonogram = (i % 2 == 0) ? QStringLiteral("ML") : QStringLiteral("LP");
            mid.senderAvatarColorIndex = static_cast<std::uint8_t>((i % 2) + 1);
            mid.timestampMs = nowMs - 3'600'000LL + static_cast<qint64>(i) * 60'000LL;
            mid.bodyPlain = QStringLiteral("Hydrated gap-fill message #%1 with wrapping multi-line copy to verify sticky bottom pinning across model reset.").arg(i);
            mid.sendState = SendState::Sent;
            full.append(mid);
        }

        TimelineItemDto latestMsg;
        latestMsg.id = QStringLiteral("evt-latest");
        latestMsg.roomId = roomId;
        latestMsg.senderId = QStringLiteral("actor-liam");
        latestMsg.senderName = QStringLiteral("Liam Patel");
        latestMsg.senderAvatarMonogram = QStringLiteral("LP");
        latestMsg.senderAvatarColorIndex = 2;
        latestMsg.timestampMs = nowMs;
        latestMsg.bodyPlain = QStringLiteral("Today's latest Sliding Sync message at bottom.");
        latestMsg.sendState = SendState::Sent;
        full.append(latestMsg);

        m_timelines.insert(roomId, full);
        emit timelineUpdated(roomId);
    }

    void replaceSameCount(const QString &roomId) {
        auto tl = m_timelines.value(roomId);
        if (!tl.isEmpty()) {
            tl.last().bodyPlain = QStringLiteral("Updated latest message (identical count modelReset).");
            m_timelines.insert(roomId, tl);
            emit timelineUpdated(roomId);
        }
    }

    void emitSameRoomRoomsUpdated() { emit roomsUpdated(m_rooms); }

    void restoreSession(std::function<void(alkemio::bridge::BackendResult<bool>)> cb) override { m_inner.restoreSession(std::move(cb)); }
    void beginLogin(const QString &u, std::function<void(alkemio::bridge::BackendResult<alkemio::bridge::LoginRequestDto>)> cb) override { m_inner.beginLogin(u, std::move(cb)); }
    void cancelLogin() override { m_inner.cancelLogin(); }
    void completeLogin(const QString &c, const QString &s, std::function<void(alkemio::bridge::BackendResult<alkemio::bridge::Unit>)> cb) override { m_inner.completeLogin(c, s, std::move(cb)); }
    void logout(std::function<void(alkemio::bridge::BackendResult<alkemio::bridge::Unit>)> cb) override { m_inner.logout(std::move(cb)); }
    QVector<alkemio::bridge::RoomSummaryDto> cachedConversations() const override { return m_rooms; }
    alkemio::bridge::BadgeSummary badgeSummary() const override { return {}; }
    QVector<alkemio::bridge::ChatFolderSummaryDto> listChatFolders() const override { return m_inner.listChatFolders(); }
    QVector<alkemio::bridge::TimelineItemDto> cachedTimeline(const QString &r) const override { return m_timelines.value(r); }
    QVector<alkemio::bridge::RoomMemberDto> cachedMembers(const QString &r) const override { return m_inner.cachedMembers(r); }
    void sendTextMessage(const QString &r, const QString &t, const QString &rep, std::function<void(alkemio::bridge::BackendResult<alkemio::bridge::TimelineItemDto>)> cb) override { m_inner.sendTextMessage(r, t, rep, std::move(cb)); }
    void toggleReaction(const QString &r, const QString &m, const QString &e, std::function<void(alkemio::bridge::BackendResult<alkemio::bridge::Unit>)> cb) override { m_inner.toggleReaction(r, m, e, std::move(cb)); }
    void fetchOlderHistory(const QString &r, std::function<void(alkemio::bridge::BackendResult<QVector<alkemio::bridge::TimelineItemDto>>)> cb) override { m_inner.fetchOlderHistory(r, std::move(cb)); }
    void markRoomRead(const QString &r, std::function<void(alkemio::bridge::BackendResult<bool>)> cb) override {
        m_inner.markRoomRead(r, std::move(cb));
    }
    void markRead(const QString &r,
                  const QString &e,
                  bool priv,
                  const std::optional<QString> &tr,
                  std::function<void(alkemio::bridge::BackendResult<alkemio::bridge::Unit>)> cb) override {
        m_inner.markRead(r, e, priv, tr, std::move(cb));
    }
    void setRoomMuted(const QString &r, bool m, std::function<void(alkemio::bridge::BackendResult<alkemio::bridge::Unit>)> cb) override { m_inner.setRoomMuted(r, m, std::move(cb)); }
    void setRoomPinned(const QString &r, bool p, std::function<void(alkemio::bridge::BackendResult<alkemio::bridge::Unit>)> cb) override { m_inner.setRoomPinned(r, p, std::move(cb)); }
    void openOrCreateDirect(const QString &p, std::function<void(alkemio::bridge::BackendResult<QString>)> cb) override { m_inner.openOrCreateDirect(p, std::move(cb)); }
    void fetchMediaPath(const QString &u, std::function<void(alkemio::bridge::BackendResult<QString>)> cb) override { m_inner.fetchMediaPath(u, std::move(cb)); }

private:
    alkemio::bridge::MockAlkemioBackend m_inner;
    QVector<alkemio::bridge::RoomSummaryDto> m_rooms;
    QHash<QString, QVector<alkemio::bridge::TimelineItemDto>> m_timelines;
};

class NoopPlatformShim final : public alkemio::platform::PlatformShim {
public:
    bool openExternalUrl(const QUrl &) override { return true; }
    QString platformName() const override { return QStringLiteral("qml-test"); }
};

class GapFillTimelineHarness final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QObject *controller READ controller CONSTANT)
public:
    explicit GapFillTimelineHarness(QObject *parent = nullptr) : QObject(parent) {
        auto backend = std::make_unique<GapFillTestBackend>();
        m_backend = backend.get();
        auto platform = std::make_unique<NoopPlatformShim>();
        m_controller = std::make_unique<alkemio::bridge::AlkemioController>(
            std::move(backend), std::move(platform));
        m_controller->setPersistLayoutEnabled(false);
        m_controller->bootstrap();
    }

    QObject *controller() const { return m_controller.get(); }

    Q_INVOKABLE void seedGapState() {
        if (m_backend && m_controller) {
            m_backend->seedGapState(m_controller->selectedRoomId());
        }
    }
    Q_INVOKABLE void hydrateGapFill(int intermediateCount) {
        if (m_backend && m_controller) {
            m_backend->hydrateGapFill(m_controller->selectedRoomId(), intermediateCount);
        }
    }
    Q_INVOKABLE void replaceSameCount() {
        if (m_backend && m_controller) {
            m_backend->replaceSameCount(m_controller->selectedRoomId());
        }
    }
    Q_INVOKABLE void emitSameRoomRoomsUpdated() {
        if (m_backend) {
            m_backend->emitSameRoomRoomsUpdated();
        }
    }
    Q_INVOKABLE void selectAlternateHydratedRoom(int intermediateCount) {
        if (!m_backend || !m_controller) return;
        const auto rooms = m_backend->cachedConversations();
        for (const auto &r : rooms) {
            if (r.id != m_controller->selectedRoomId()) {
                m_backend->hydrateGapFill(r.id, intermediateCount);
                m_controller->selectRoom(r.id);
                return;
            }
        }
    }

private:
    GapFillTestBackend *m_backend = nullptr;
    std::unique_ptr<alkemio::bridge::AlkemioController> m_controller;
};

class QuickTestSetup : public QObject {
    Q_OBJECT
public:
    QuickTestSetup() = default;

public slots:
    void applicationAvailable() {
        QQuickStyle::setStyle(QStringLiteral("Basic"));
    }

    void qmlEngineAvailable(QQmlEngine *engine) {
        alkemio::board::registerBoardQmlTypes();
        alkemio::bridge::registerSpellCheckQmlTypes();
        engine->addImageProvider(QStringLiteral("alkemio-icon"),
                                 new alkemio::bridge::LucideIconProvider());
        engine->addImageProvider(QStringLiteral("alkemio-media"),
                                 new StubMediaProvider());
        engine->addImageProvider(QStringLiteral("alkemio-call-frame"),
                                 new StubMediaProvider());
        engine->addImageProvider(QStringLiteral("alkemio-pdf"),
                                 new alkemio::bridge::PdfPageImageProvider());
        if (!m_gapFillHarness) {
            m_gapFillHarness = std::make_unique<GapFillTimelineHarness>();
        }
        engine->rootContext()->setContextProperty(QStringLiteral("GapFillHarness"),
                                                  m_gapFillHarness.get());
    }

private:
    std::unique_ptr<GapFillTimelineHarness> m_gapFillHarness;
};

} // namespace

QUICK_TEST_MAIN_WITH_SETUP(alkemio_clarity_qml, QuickTestSetup)
#include "tst_main.moc"
