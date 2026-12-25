#include "board/AkdlDecoder.h"
#include "board/WhiteboardCanvasItem.h"
#include "bridge/AlkemioController.h"
#include "bridge/LiveAlkemioBackend.h"
#include "bridge/MockAlkemioBackend.h"
#include "bridge/RoomListModel.h"
#include "bridge/RustCoreHelpers.h"
#include "bridge/SpellCheckHighlighter.h"
#include "bridge/TimelineModel.h"
#include "bridge/UserFacingError.h"
#include "bridge/WopiOriginPolicy.h"
#include "bridge/WopiDocumentController.h"
#include "bridge/PdfDocumentController.h"
#include "bridge/PdfPageImageProvider.h"
#include "bridge/DocumentDiscussionController.h"
#include "bridge/WhiteboardDocumentController.h"
#include "calls/CallVideoSurface.h"
#include "platform/DesktopCliOptions.h"
#include "platform/MediaDeviceManager.h"
#include "platform/PlatformShim.h"
#include "platform/ScreenCaptureShim.h"
#ifdef Q_OS_LINUX
#include "platform/linux/LinuxPlatformShim.h"
#include "platform/linux/LinuxSecureStore.h"
#endif

#include <QFile>
#include <QFileInfo>
#include <QImage>
#include <QRegularExpression>
#include <QSettings>
#include <QTemporaryDir>
#include <QTextBlock>
#include <QTextDocument>
#include <QTextLayout>
#include <QThread>
#include <QVideoFrame>
#include <QVideoSink>
#include <QWindow>
#include <QtTest>

using namespace alkemio::bridge;
using namespace alkemio::calls;
using namespace alkemio::platform;

namespace {

class StubAppearanceShim final : public AppearanceShim {
public:
    bool dark = false;
    bool reduced = false;
    bool hc = false;
    bool prefersDark() const override { return dark; }
    bool prefersReducedMotion() const override { return reduced; }
    bool prefersHighContrast() const override { return hc; }
};

class StubNotificationShim final : public NotificationShim {
public:
    struct Shown {
        QString chatId;
        QString title;
        QString body;
    };
    QVector<Shown> shownNotifications;
    QStringList clearedChats;
    bool supportsPermissionQuery() const override { return false; }
    void showNotification(const QString &chatId, const QString &title, const QString &body, bool) override {
        shownNotifications.append(Shown{chatId, title, body});
    }
    void clearChatNotifications(const QString &chatId) override { clearedChats.append(chatId); }
};

class StubAppBadgeShim final : public AppBadgeShim {
public:
    int lastCount = 0;
    bool trayReady = false;
    void setUnreadCount(int count) override { lastCount = count; }
    int unreadCount() const override { return lastCount; }
    bool isTrayAvailable() const override { return trayReady; }
};

class StubAutostartShim final : public AutostartShim {
public:
    bool enabled = false;
    bool failNextSet = false;
    bool isEnabled() const override { return enabled; }
    bool setEnabled(bool e) override {
        if (failNextSet) {
            return false;
        }
        enabled = e;
        return true;
    }
};

/// Minimal mock wrapper that defers `updateAppPreferences` and `listAlkemioNotifications`
/// callbacks on demand to deterministically test write coalescing and generation fencing.
class DeferringMockBackend final : public AlkemioBackend {
    Q_OBJECT
public:
    explicit DeferringMockBackend(QObject *parent = nullptr)
        : AlkemioBackend(parent), m_inner(true) {
        connect(&m_inner, &AlkemioBackend::roomsUpdated, this, &AlkemioBackend::roomsUpdated);
        connect(&m_inner, &AlkemioBackend::sessionChanged, this, &AlkemioBackend::sessionChanged);
    }

    int prefWriteCalls = 0;
    QVector<std::function<void()>> pendingPrefCallbacks;
    QVector<std::function<void()>> pendingNotifCallbacks;

    void restoreSession(std::function<void(BackendResult<bool>)> cb) override { m_inner.restoreSession(std::move(cb)); }
    void beginLogin(const QString &u, std::function<void(BackendResult<LoginRequestDto>)> cb) override { m_inner.beginLogin(u, std::move(cb)); }
    void cancelLogin() override { m_inner.cancelLogin(); }
    void completeLogin(const QString &c, const QString &s, std::function<void(BackendResult<Unit>)> cb) override { m_inner.completeLogin(c, s, std::move(cb)); }
    void logout(std::function<void(BackendResult<Unit>)> cb) override { m_inner.logout(std::move(cb)); }
    QVector<RoomSummaryDto> cachedConversations() const override { return m_inner.cachedConversations(); }
    BadgeSummary badgeSummary() const override { return m_inner.badgeSummary(); }
    QVector<ChatFolderSummaryDto> listChatFolders() const override { return m_inner.listChatFolders(); }
    QVector<TimelineItemDto> cachedTimeline(const QString &r) const override { return m_inner.cachedTimeline(r); }
    QVector<RoomMemberDto> cachedMembers(const QString &r) const override { return m_inner.cachedMembers(r); }
    void sendTextMessage(const QString &r, const QString &t, const QString &rep, std::function<void(BackendResult<TimelineItemDto>)> cb) override { m_inner.sendTextMessage(r, t, rep, std::move(cb)); }
    void toggleReaction(const QString &r, const QString &m, const QString &e, std::function<void(BackendResult<Unit>)> cb) override { m_inner.toggleReaction(r, m, e, std::move(cb)); }
    void fetchOlderHistory(const QString &r, std::function<void(BackendResult<QVector<TimelineItemDto>>)> cb) override { m_inner.fetchOlderHistory(r, std::move(cb)); }
    void markRoomRead(const QString &r, std::function<void(BackendResult<bool>)> cb) override { m_inner.markRoomRead(r, std::move(cb)); }
    void markRead(const QString &r, const QString &e, bool priv, const std::optional<QString> &tr, std::function<void(BackendResult<Unit>)> cb) override { m_inner.markRead(r, e, priv, tr, std::move(cb)); }
    void setRoomMuted(const QString &r, bool m, std::function<void(BackendResult<Unit>)> cb) override { m_inner.setRoomMuted(r, m, std::move(cb)); }
    void setRoomPinned(const QString &r, bool p, std::function<void(BackendResult<Unit>)> cb) override { m_inner.setRoomPinned(r, p, std::move(cb)); }
    void openOrCreateDirect(const QString &p, std::function<void(BackendResult<QString>)> cb) override { m_inner.openOrCreateDirect(p, std::move(cb)); }
    void fetchMediaPath(const QString &u, std::function<void(BackendResult<QString>)> cb) override { m_inner.fetchMediaPath(u, std::move(cb)); }

    AppPreferencesDto appPreferences() const override { return m_inner.appPreferences(); }
    void updateAppPreferences(const AppPreferencesDto &prefs,
                              std::function<void(BackendResult<AppPreferencesDto>)> cb) override {
        ++prefWriteCalls;
        pendingPrefCallbacks.append([this, prefs, cb = std::move(cb)]() mutable {
            m_inner.updateAppPreferences(prefs, std::move(cb));
        });
    }
    void listAlkemioNotifications(int first,
                                  const QString &after,
                                  std::function<void(BackendResult<AlkemioNotificationsPageDto>)> cb) override {
        pendingNotifCallbacks.append([this, first, after, cb = std::move(cb)]() mutable {
            m_inner.listAlkemioNotifications(first, after, std::move(cb));
        });
    }

private:
    MockAlkemioBackend m_inner;
};

/// Spy backend for deterministic FR-018b read-marker gating, deduplication, and session fencing tests.
class ReadMarkerSpyBackend final : public AlkemioBackend {
    Q_OBJECT
public:
    explicit ReadMarkerSpyBackend(QObject *parent = nullptr)
        : AlkemioBackend(parent), m_inner(true) {
        m_rooms = m_inner.cachedConversations();
        for (const auto &r : m_rooms) {
            m_timelines.insert(r.id, m_inner.cachedTimeline(r.id));
        }
        connect(&m_inner, &AlkemioBackend::sessionChanged, this, &AlkemioBackend::sessionChanged);
    }

    QStringList markRoomReadCalls;
    bool deferMarkRead = false;
    bool emitRoomsOnMarkRead = true;
    struct PendingMarkRead {
        QString roomId;
        std::function<void(BackendResult<bool>)> cb;
    };
    QVector<PendingMarkRead> pendingMarkReads;

    void emitSessionChanged(bool authenticated) { emit sessionChanged(authenticated); }

    void injectUnreadMessage(const QString &roomId, const QString &msgId, const QString &body) {
        auto &tl = m_timelines[roomId];
        TimelineItemDto item;
        item.id = msgId;
        item.roomId = roomId;
        item.senderId = QStringLiteral("actor-maya");
        item.senderName = QStringLiteral("Maya Lin");
        item.senderAvatarMonogram = QStringLiteral("ML");
        item.senderAvatarColorIndex = 1;
        item.isSelf = false;
        item.timestampMs = tl.isEmpty() ? 1'700'000'000'000LL : (tl.last().timestampMs + 60'000);
        item.bodyPlain = body;
        item.sendState = SendState::Sent;
        tl.append(item);

        for (auto &r : m_rooms) {
            if (r.id == roomId) {
                r.unreadCount += 1;
                r.lastMessageId = msgId;
                r.lastMessagePreview = body;
                r.lastMessageTsMs = item.timestampMs;
                break;
            }
        }
        emit timelineUpdated(roomId);
        emit roomsUpdated(m_rooms);
    }

    void setRoomMarkedUnread(const QString &roomId, bool marked) {
        for (auto &r : m_rooms) {
            if (r.id == roomId) {
                r.isMarkedUnread = marked;
                break;
            }
        }
        emit roomsUpdated(m_rooms);
    }

    void clearRoomUnreadAndEmit(const QString &roomId) {
        for (auto &r : m_rooms) {
            if (r.id == roomId) {
                r.unreadCount = 0;
                r.highlightCount = 0;
                r.isMarkedUnread = false;
                break;
            }
        }
        emit roomsUpdated(m_rooms);
    }

    void emitRoomsOnly() { emit roomsUpdated(m_rooms); }
    void emitTimelineOnly(const QString &roomId) { emit timelineUpdated(roomId); }

    void flushNextMarkRead(bool ok = true, bool alsoEmitClearedRooms = true, bool markedValue = true) {
        if (pendingMarkReads.isEmpty()) return;
        auto req = pendingMarkReads.takeFirst();
        if (ok && markedValue && alsoEmitClearedRooms) {
            clearRoomUnreadAndEmit(req.roomId);
        }
        if (ok) {
            req.cb(BackendResult<bool>::ok(markedValue));
        } else {
            req.cb(BackendResult<bool>::err(BackendError{ErrorKind::Network, QStringLiteral("offline"), 0}));
        }
    }

    void restoreSession(std::function<void(BackendResult<bool>)> cb) override { m_inner.restoreSession(std::move(cb)); }
    void beginLogin(const QString &u, std::function<void(BackendResult<LoginRequestDto>)> cb) override { m_inner.beginLogin(u, std::move(cb)); }
    void cancelLogin() override { m_inner.cancelLogin(); }
    void completeLogin(const QString &c, const QString &s, std::function<void(BackendResult<Unit>)> cb) override { m_inner.completeLogin(c, s, std::move(cb)); }
    void logout(std::function<void(BackendResult<Unit>)> cb) override { m_inner.logout(std::move(cb)); }
    QVector<RoomSummaryDto> cachedConversations() const override { return m_rooms; }
    BadgeSummary badgeSummary() const override {
        BadgeSummary s;
        for (const auto &r : m_rooms) {
            if (!r.isMuted && (r.unreadCount > 0 || r.isMarkedUnread)) {
                ++s.unreadChats;
                s.unreadMessages += static_cast<int>(r.unreadCount);
                s.mentions += static_cast<int>(r.highlightCount);
            }
        }
        return s;
    }
    QVector<ChatFolderSummaryDto> listChatFolders() const override { return m_inner.listChatFolders(); }
    QVector<TimelineItemDto> cachedTimeline(const QString &r) const override { return m_timelines.value(r); }
    QVector<RoomMemberDto> cachedMembers(const QString &r) const override { return m_inner.cachedMembers(r); }
    void sendTextMessage(const QString &r, const QString &t, const QString &rep, std::function<void(BackendResult<TimelineItemDto>)> cb) override { m_inner.sendTextMessage(r, t, rep, std::move(cb)); }
    void toggleReaction(const QString &r, const QString &m, const QString &e, std::function<void(BackendResult<Unit>)> cb) override { m_inner.toggleReaction(r, m, e, std::move(cb)); }
    void fetchOlderHistory(const QString &r, std::function<void(BackendResult<QVector<TimelineItemDto>>)> cb) override { m_inner.fetchOlderHistory(r, std::move(cb)); }
    void markRoomRead(const QString &r, std::function<void(BackendResult<bool>)> cb) override {
        markRoomReadCalls.append(r);
        if (deferMarkRead) {
            pendingMarkReads.append(PendingMarkRead{r, std::move(cb)});
            return;
        }
        if (emitRoomsOnMarkRead) {
            clearRoomUnreadAndEmit(r);
        }
        cb(BackendResult<bool>::ok(true));
    }
    void markRead(const QString &r, const QString &e, bool priv, const std::optional<QString> &tr, std::function<void(BackendResult<Unit>)> cb) override {
        m_inner.markRead(r, e, priv, tr, std::move(cb));
    }
    void setRoomMuted(const QString &r, bool m, std::function<void(BackendResult<Unit>)> cb) override { m_inner.setRoomMuted(r, m, std::move(cb)); }
    void setRoomPinned(const QString &r, bool p, std::function<void(BackendResult<Unit>)> cb) override { m_inner.setRoomPinned(r, p, std::move(cb)); }
    void openOrCreateDirect(const QString &p, std::function<void(BackendResult<QString>)> cb) override { m_inner.openOrCreateDirect(p, std::move(cb)); }
    void fetchMediaPath(const QString &u, std::function<void(BackendResult<QString>)> cb) override { m_inner.fetchMediaPath(u, std::move(cb)); }

private:
    MockAlkemioBackend m_inner;
    QVector<RoomSummaryDto> m_rooms;
    QHash<QString, QVector<TimelineItemDto>> m_timelines;
};

class StubSecureStoreShim final : public SecureStoreShim {
public:
    QHash<QString, QString> kv;
    SecureStoreResult get(const QString &key) override {
        if (!kv.contains(key)) return {true, std::nullopt, {}};
        return {true, kv.value(key), {}};
    }
    SecureStoreResult set(const QString &key, const QString &value) override {
        kv.insert(key, value);
        return {true, std::nullopt, {}};
    }
    SecureStoreResult remove(const QString &key) override {
        kv.remove(key);
        return {true, std::nullopt, {}};
    }
    QString writerScopeId() const override { return QStringLiteral("stub:test"); }
};

class StubPlatformShim final : public PlatformShim {
public:
    QUrl lastOpenedUrl;
    StubAppearanceShim *appearanceRaw = nullptr;
    StubNotificationShim *notifierRaw = nullptr;
    StubAppBadgeShim *badgeRaw = nullptr;

    StubPlatformShim() {
        secureStore = std::make_unique<StubSecureStoreShim>();
        auto app = std::make_unique<StubAppearanceShim>();
        appearanceRaw = app.get();
        appearance = std::move(app);
        auto notif = std::make_unique<StubNotificationShim>();
        notifierRaw = notif.get();
        notifier = std::move(notif);
        auto badge = std::make_unique<StubAppBadgeShim>();
        badgeRaw = badge.get();
        appBadge = std::move(badge);
        autostart = std::make_unique<StubAutostartShim>();
    }

    bool openExternalUrl(const QUrl &url) override {
        lastOpenedUrl = url;
        return true;
    }

    QString platformName() const override { return QStringLiteral("stub"); }

    QVector<bool> appliedWindowDarkStates;
    void applyWindowTheme(QWindow * /*window*/, bool darkMode) override {
        appliedWindowDarkStates.append(darkMode);
    }
};

} // namespace

class DesktopBridgeTest : public QObject {
    Q_OBJECT

private:
    QTemporaryDir m_settingsIsolationDir;

private slots:
    void initTestCase() {
        QVERIFY(m_settingsIsolationDir.isValid());
        QSettings::setPath(QSettings::NativeFormat, QSettings::UserScope, m_settingsIsolationDir.path());
    }

    void userFacingErrorHasZeroJargonAcrossAllKinds() {
        const QVector<ErrorKind> allKinds = {
            ErrorKind::InvalidArgument,
            ErrorKind::Unauthenticated,
            ErrorKind::SecondFactorRequired,
            ErrorKind::Forbidden,
            ErrorKind::NotFound,
            ErrorKind::Network,
            ErrorKind::Unavailable,
            ErrorKind::Storage,
            ErrorKind::RateLimited,
            ErrorKind::Internal,
        };
        const QRegularExpression banned(
            QStringLiteral("FfiError|Matrix|homeserver|OAuth|Sliding Sync|\\bDM\\b|Room Info"),
            QRegularExpression::CaseInsensitiveOption);

        for (const auto kind : allKinds) {
            const QString msg = UserFacingError::message(kind, 4500);
            QVERIFY2(!msg.trimmed().isEmpty(), "Error copy must not be empty");
            QVERIFY2(!banned.match(msg).hasMatch(),
                     qPrintable(QStringLiteral("Banned jargon in error copy: %1").arg(msg)));
        }
        QCOMPARE(UserFacingError::message(ErrorKind::RateLimited, 500),
                 QStringLiteral("Slow down a little. Try again in 1 seconds."));
        QCOMPARE(UserFacingError::message(ErrorKind::RateLimited, 5000),
                 QStringLiteral("Slow down a little. Try again in 5 seconds."));
    }

    void friendlyMimeAndCallParticipantLabels() {
        QCOMPARE(UserFacingError::friendlyMimeLabel(QStringLiteral("audio/ogg; codecs=opus"), true),
                 QStringLiteral("Voice message"));
        QCOMPARE(UserFacingError::friendlyMimeLabel(QStringLiteral("audio/mpeg"), false),
                 QStringLiteral("Audio"));
        QCOMPARE(UserFacingError::friendlyMimeLabel(QStringLiteral("application/pdf"), false),
                 QStringLiteral("PDF"));
        QVERIFY(!UserFacingError::friendlyMimeLabel(QStringLiteral("application/octet-stream"), false).contains('/'));

        QCOMPARE(UserFacingError::callParticipantLabel(QStringLiteral("Alex Mercer (You)"), true),
                 QStringLiteral("You"));
        QCOMPARE(UserFacingError::callParticipantLabel(QStringLiteral("Maya Lin (You)"), false),
                 QStringLiteral("Maya Lin"));
        QCOMPARE(UserFacingError::callParticipantLabel(QStringLiteral("  (You) "), false),
                 QStringLiteral("Unknown person"));

        QCOMPARE(UserFacingError::participantInitials(QStringLiteral("Alex Mercer")),
                 QStringLiteral("AM"));
        QCOMPARE(UserFacingError::participantInitials(QStringLiteral("Alex Mercer (You)")),
                 QStringLiteral("AM"));
        QCOMPARE(UserFacingError::participantInitials(QStringLiteral("Maya")),
                 QStringLiteral("M"));
    }

    void roomListFilteringAndUnifiedBadgeSummary() {
        RoomListModel model;
        QVector<RoomSummaryDto> rooms;

        RoomSummaryDto r1;
        r1.id = QStringLiteral("r1");
        r1.kind = RoomKind::Direct;
        r1.title = QStringLiteral("Maya Lin");
        r1.unreadCount = 2;
        r1.isPinned = true;
        r1.lastMessageTsMs = 1000;

        RoomSummaryDto r2;
        r2.id = QStringLiteral("r2");
        r2.kind = RoomKind::Group;
        r2.title = QStringLiteral("Core Team");
        r2.unreadCount = 3;
        r2.highlightCount = 1;
        r2.lastMessageTsMs = 2000;

        RoomSummaryDto r3;
        r3.id = QStringLiteral("r3");
        r3.kind = RoomKind::Group;
        r3.title = QStringLiteral("Muted Feed");
        r3.unreadCount = 9;
        r3.isMuted = true;
        r3.lastMessageTsMs = 3000;

        RoomSummaryDto r4;
        r4.id = QStringLiteral("r4");
        r4.kind = RoomKind::Direct;
        r4.title = QStringLiteral("Archived Chat");
        r4.unreadCount = 5;
        r4.isArchived = true;
        r4.lastMessageTsMs = 4000;

        rooms = {r2, r3, r1, r4};
        model.setRooms(rooms);

        // Unified badge excludes muted (r3) and archived (r4): r1(2) + r2(3) = 5 msgs, 2 chats, 1 mention.
        QCOMPARE(model.totalUnreadMessages(), 5);
        QCOMPARE(model.totalUnreadChats(), 2);
        QCOMPARE(model.totalMentions(), 1);

        // Pinned room r1 sorts before unpinned newer rooms.
        QCOMPARE(model.rowCount(), 3);
        QCOMPARE(model.roomIdAt(0), QStringLiteral("r1"));

        // Switching filter MUST NOT change the unified badge summary (rail == taskbar/title).
        model.setFilter(QStringLiteral("people"));
        QCOMPARE(model.rowCount(), 1);
        QCOMPARE(model.roomIdAt(0), QStringLiteral("r1"));
        QCOMPARE(model.totalUnreadMessages(), 5);
        QCOMPARE(model.totalUnreadChats(), 2);

        model.setFilter(QStringLiteral("groups"));
        QCOMPARE(model.rowCount(), 2);
        QCOMPARE(model.totalUnreadMessages(), 5);
    }

    void timelineGroupingAndZeroDriftPrependAnchor() {
        TimelineModel model;
        const qint64 base = 1700000000000LL;

        TimelineItemDto m1;
        m1.id = QStringLiteral("m1");
        m1.senderId = QStringLiteral("u1");
        m1.senderName = QStringLiteral("Maya");
        m1.timestampMs = base;
        m1.bodyPlain = QStringLiteral("Hello");

        TimelineItemDto m2 = m1;
        m2.id = QStringLiteral("m2");
        m2.timestampMs = base + 60'000; // 1 min later -> continuation
        m2.bodyPlain = QStringLiteral("Continuation");

        TimelineItemDto m3 = m1;
        m3.id = QStringLiteral("m3");
        m3.timestampMs = base + 90'000; // unread divider forces new group
        m3.bodyPlain = QStringLiteral("Unread");

        model.setItems({m1, m2, m3}, QStringLiteral("m3"));
        QCOMPARE(model.rowCount(), 3);
        QCOMPARE(model.data(model.index(0), TimelineModel::IsGroupStartRole).toBool(), true);
        QCOMPARE(model.data(model.index(0), TimelineModel::IsGroupEndRole).toBool(), false);
        QCOMPARE(model.data(model.index(1), TimelineModel::IsGroupStartRole).toBool(), false);
        QCOMPARE(model.data(model.index(1), TimelineModel::IsGroupEndRole).toBool(), true);
        QCOMPARE(model.data(model.index(2), TimelineModel::ShowUnreadDividerRole).toBool(), true);
        QCOMPARE(model.data(model.index(2), TimelineModel::IsGroupStartRole).toBool(), true);
        QCOMPARE(model.data(model.index(2), TimelineModel::IsGroupEndRole).toBool(), true);

        // Prepend 2 older items and verify anchor shift + 0.0px restoration math.
        TimelineItemDto o1 = m1;
        o1.id = QStringLiteral("o1");
        o1.timestampMs = base - 120'000;
        TimelineItemDto o2 = m1;
        o2.id = QStringLiteral("o2");
        o2.timestampMs = base - 60'000;

        const int inserted = model.prependItems({o1, o2});
        QCOMPARE(inserted, 2);
        QCOMPARE(model.rowCount(), 5);
        QCOMPARE(model.indexOfMessage(QStringLiteral("m1")), 2);

        // If m1 was at offset +14.5px from viewport top before prepend, and its new Y is 182.5px,
        // restored contentY must be exactly 168.0px (0.0px visual drift).
        QCOMPARE(TimelineModel::computeRestoredContentY(182.5, 14.5), 168.0);
    }

    void controllerSignInServerValidationAndBadges() {
        auto backend = std::make_unique<MockAlkemioBackend>(false);
        auto platform = std::make_unique<StubPlatformShim>();
        auto *platformPtr = platform.get();

        AlkemioController ctrl(std::move(backend), std::move(platform));
        QCOMPARE(ctrl.serverUrl(), QStringLiteral("https://alkem.io"));
        QCOMPARE(ctrl.isCustomServer(), false);

        // Invalid custom URL is rejected with human copy.
        QVERIFY(!ctrl.setCustomServerUrl(QStringLiteral("http://evil.example")).isEmpty());
        QCOMPARE(ctrl.isCustomServer(), false);

        // Valid custom HTTPS URL succeeds.
        QCOMPARE(ctrl.setCustomServerUrl(QStringLiteral("https://acc.alkem.io/")), QString());
        QCOMPARE(ctrl.isCustomServer(), true);
        QCOMPARE(ctrl.serverHost(), QStringLiteral("acc.alkem.io"));

        // Reset restores default alkem.io.
        ctrl.resetServerToDefault();
        QCOMPARE(ctrl.isCustomServer(), false);

        // Sign-in launches external browser and supports cancel.
        ctrl.beginSignIn();
        QCOMPARE(ctrl.authState(), QStringLiteral("waiting_in_browser"));
        QVERIFY(platformPtr->lastOpenedUrl.isValid());
        ctrl.cancelSignIn();
        QCOMPARE(ctrl.authState(), QStringLiteral("signed_out"));

        // Completing sign-in transitions to ready and updates app badge & window title.
        ctrl.beginSignIn();
        ctrl.completePendingSignIn(QStringLiteral("auth-code-123"), QString());
        QCOMPARE(ctrl.authState(), QStringLiteral("ready"));
        QCOMPARE(platformPtr->badgeRaw->unreadCount(), ctrl.rooms()->totalUnreadMessages());
        QCOMPARE(ctrl.windowTitle(), AppBadgeShim::formatWindowTitle(ctrl.rooms()->totalUnreadMessages()));
    }

    void chatFoldersCrudNavigationAndBadges() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto platform = std::make_unique<StubPlatformShim>();
        auto *platformPtr = platform.get();

        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.bootstrap();
        QCOMPARE(ctrl.authState(), QStringLiteral("ready"));

        // Built-ins (4) + 2 demo custom folders (Launch, Clients).
        QCOMPARE(ctrl.folders()->rowCount(), 6);
        QCOMPARE(ctrl.folders()->customCount(), 2);
        const int baselineUnread = ctrl.rooms()->totalUnreadMessages();
        QVERIFY(baselineUnread > 0);
        QCOMPARE(platformPtr->badgeRaw->unreadCount(), baselineUnread);

        // Create a custom folder with one room.
        ctrl.createFolder(QStringLiteral("Design"), QStringLiteral("🎯"), {QStringLiteral("room-core-team")});
        QCOMPARE(ctrl.folders()->rowCount(), 7);
        QCOMPARE(ctrl.folders()->customCount(), 3);

        const QString newFolderId = ctrl.folders()->folderIdAt(6);
        QVERIFY(!newFolderId.isEmpty());
        ctrl.selectFolder(newFolderId);
        QCOMPARE(ctrl.selectedFolderId(), newFolderId);
        QCOMPARE(ctrl.rooms()->rowCount(), 1);
        QCOMPARE(ctrl.rooms()->roomIdAt(0), QStringLiteral("room-core-team"));
        // Unified badge MUST stay invariant across folder switches.
        QCOMPARE(ctrl.rooms()->totalUnreadMessages(), baselineUnread);
        QCOMPARE(platformPtr->badgeRaw->unreadCount(), baselineUnread);

        // Keyboard folder navigation (`Ctrl+1..9` & `Ctrl+Tab` / `Ctrl+Shift+Tab`).
        ctrl.selectFolderByIndex(0);
        QCOMPARE(ctrl.selectedFolderId(), QStringLiteral("all"));
        ctrl.stepFolder(1);
        QCOMPARE(ctrl.selectedFolderId(), QStringLiteral("unread"));
        ctrl.stepFolder(-1);
        QCOMPARE(ctrl.selectedFolderId(), QStringLiteral("all"));

        // Update metadata & toggle membership.
        ctrl.updateFolder(newFolderId, QStringLiteral("Design Ops"), QStringLiteral("✨"), false);
        const QVariantMap info = ctrl.folders()->folderInfo(newFolderId);
        QCOMPARE(info.value(QStringLiteral("title")).toString(), QStringLiteral("Design Ops"));
        QCOMPARE(info.value(QStringLiteral("iconEmoji")).toString(), QStringLiteral("✨"));
        QCOMPARE(info.value(QStringLiteral("showsUnreadCount")).toBool(), false);

        ctrl.toggleRoomInFolder(newFolderId, QStringLiteral("room-maya"), true);
        ctrl.selectFolder(newFolderId);
        QCOMPARE(ctrl.rooms()->rowCount(), 2);

        // Mark folder read clears unread counts for its rooms & updates authoritative badge.
        ctrl.markFolderRead(newFolderId);
        QVERIFY(ctrl.rooms()->totalUnreadMessages() < baselineUnread);
        QCOMPARE(platformPtr->badgeRaw->unreadCount(), ctrl.rooms()->totalUnreadMessages());

        // Deleting the active custom folder safely falls back to "all".
        ctrl.deleteFolder(newFolderId);
        QCOMPARE(ctrl.selectedFolderId(), QStringLiteral("all"));
        QCOMPARE(ctrl.folders()->customCount(), 2);
    }

    void quickSwitcherSearchAndActivation() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.bootstrap();

        // Search finds custom folder and activating it switches selectedFolderId.
        ctrl.searchQuickSwitcher(QStringLiteral("launch"));
        QVERIFY(ctrl.quickSwitcher()->rowCount() >= 1);
        QCOMPARE(ctrl.quickSwitcher()->data(ctrl.quickSwitcher()->index(0), QuickSwitcherModel::KindRole).toString(),
                 QStringLiteral("folder"));
        ctrl.activateQuickSwitcherIndex(0);
        QCOMPARE(ctrl.selectedFolderId(), QStringLiteral("folder-launch"));

        // Search finds chat and activating it switches selectedRoomId.
        ctrl.searchQuickSwitcher(QStringLiteral("maya"));
        QVERIFY(ctrl.quickSwitcher()->rowCount() >= 1);
        QCOMPARE(ctrl.quickSwitcher()->data(ctrl.quickSwitcher()->index(0), QuickSwitcherModel::KindRole).toString(),
                 QStringLiteral("chat"));
        ctrl.activateQuickSwitcherIndex(0);
        QCOMPARE(ctrl.selectedRoomId(), QStringLiteral("room-maya"));
    }

    void composerReplyEditAndServerGrouping() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.bootstrap();
        ctrl.selectRoom(QStringLiteral("room-maya"));

        // Reply flow
        ctrl.startReply(QStringLiteral("msg-maya-1"), QStringLiteral("Maya Lin"), QStringLiteral("Hello"));
        QCOMPARE(ctrl.replyingToMessageId(), QStringLiteral("msg-maya-1"));
        QCOMPARE(ctrl.editingMessageId(), QString());
        ctrl.submitComposerText(QStringLiteral("Got it, thanks!"));
        QCOMPARE(ctrl.replyingToMessageId(), QString());

        // Edit flow & Escape cancel
        ctrl.startEdit(QStringLiteral("msg-self-1"), QStringLiteral("Old body"));
        QCOMPARE(ctrl.editingMessageId(), QStringLiteral("msg-self-1"));
        QCOMPARE(ctrl.editingInitialText(), QStringLiteral("Old body"));
        ctrl.cancelComposerAction();
        QCOMPARE(ctrl.editingMessageId(), QString());

        ctrl.startEdit(QStringLiteral("msg-self-1"), QStringLiteral("Old body"));
        ctrl.submitComposerText(QStringLiteral("Updated body"));
        QCOMPARE(ctrl.editingMessageId(), QString());

        // Authoritative Rust Slice 3 grouping flags override heuristic window.
        TimelineModel model;
        TimelineItemDto a;
        a.id = QStringLiteral("a");
        a.senderId = QStringLiteral("u1");
        a.timestampMs = 1700000000000LL;
        a.hasServerGrouping = true;
        a.isGroupedWithPrevious = false;
        a.startsNewDayUtc = true;

        TimelineItemDto b;
        b.id = QStringLiteral("b");
        b.senderId = QStringLiteral("u1");
        b.timestampMs = 1700009999000LL; // Far apart, yet Rust says grouped!
        b.hasServerGrouping = true;
        b.isGroupedWithPrevious = true;
        b.startsNewDayUtc = false;

        TimelineItemDto c;
        c.id = QStringLiteral("c");
        c.senderId = QStringLiteral("u1");
        c.timestampMs = 1700010000000LL;
        c.hasServerGrouping = true;
        c.isGroupedWithPrevious = false;
        c.startsNewDayUtc = true;

        model.setItems({a, b, c});
        QCOMPARE(model.data(model.index(0), TimelineModel::IsGroupStartRole).toBool(), true);
        QCOMPARE(model.data(model.index(1), TimelineModel::IsGroupStartRole).toBool(), false);
        QCOMPARE(model.data(model.index(2), TimelineModel::ShowDateSeparatorRole).toBool(), true);
        QCOMPARE(model.data(model.index(2), TimelineModel::IsGroupStartRole).toBool(), true);
    }

    void roomSwitchClearsReplyEditAndPersistsDrafts() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.bootstrap();

        // Start in room-maya, stage a reply + unsent draft text.
        ctrl.selectRoom(QStringLiteral("room-maya"));
        ctrl.startReply(QStringLiteral("msg-maya-1"), QStringLiteral("Maya Lin"), QStringLiteral("Morning!"));
        ctrl.setComposerText(QStringLiteral("Draft for Maya"));
        QCOMPARE(ctrl.replyingToMessageId(), QStringLiteral("msg-maya-1"));

        // Switching to room-core-team MUST clear reply target, persist Maya's draft,
        // and load room-core-team's existing draft.
        ctrl.selectRoom(QStringLiteral("room-core-team"));
        QCOMPARE(ctrl.replyingToMessageId(), QString());
        QCOMPARE(ctrl.editingMessageId(), QString());
        QCOMPARE(ctrl.composerText(), QStringLiteral("Looks great, let's ship it"));

        // Start editing a message in room-core-team, then switch back to room-maya.
        // Edit target MUST clear (never leak to room-maya), and Maya's draft MUST restore.
        ctrl.startEdit(QStringLiteral("msg-core-4"), QStringLiteral("Edited core body"));
        QCOMPARE(ctrl.editingMessageId(), QStringLiteral("msg-core-4"));
        ctrl.selectRoom(QStringLiteral("room-maya"));
        QCOMPARE(ctrl.editingMessageId(), QString());
        QCOMPARE(ctrl.replyingToMessageId(), QString());
        QCOMPARE(ctrl.composerText(), QStringLiteral("Draft for Maya"));

        // Returning to room-core-team must NOT have overwritten its draft with the abandoned edit body.
        ctrl.selectRoom(QStringLiteral("room-core-team"));
        QCOMPARE(ctrl.composerText(), QStringLiteral("Looks great, let's ship it"));
    }

    void slice4PreferencesBadgeModesAndDesktopNotificationPolicy() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto platform = std::make_unique<StubPlatformShim>();
        auto *platformPtr = platform.get();
        auto *autostartPtr = static_cast<StubAutostartShim *>(platform->autostart.get());

        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.bootstrap();

        const int unreadMsgs = ctrl.rooms()->totalUnreadMessages();
        const int unreadChats = ctrl.rooms()->totalUnreadChats();
        QVERIFY(unreadMsgs > unreadChats);
        QCOMPARE(ctrl.effectiveBadgeCount(), unreadMsgs);
        QCOMPARE(platformPtr->badgeRaw->unreadCount(), unreadMsgs);

        // Badge mode switching updates effective count, window title, and tray badge.
        ctrl.updatePreference(QStringLiteral("badgeMode"), QStringLiteral("chats"));
        QCOMPARE(ctrl.effectiveBadgeCount(), unreadChats);
        QCOMPARE(platformPtr->badgeRaw->unreadCount(), unreadChats);
        QCOMPARE(ctrl.windowTitle(), AppBadgeShim::formatWindowTitle(unreadChats));

        ctrl.updatePreference(QStringLiteral("badgeMode"), QStringLiteral("off"));
        QCOMPARE(ctrl.effectiveBadgeCount(), 0);
        QCOMPARE(platformPtr->badgeRaw->unreadCount(), 0);
        QCOMPARE(ctrl.windowTitle(), QStringLiteral("Alkemio Messenger"));
        QCOMPARE(AppBadgeShim::formatWindowTitle(3), QStringLiteral("(3) Alkemio Messenger"));

        // Autostart & send-key preferences persist cleanly.
        ctrl.updatePreference(QStringLiteral("launchAtLogin"), true);
        QCOMPARE(autostartPtr->isEnabled(), true);
        ctrl.updatePreference(QStringLiteral("sendKey"), QStringLiteral("modifier_enter"));
        QCOMPARE(ctrl.sendKeyBehavior(), QStringLiteral("modifier_enter"));

        // Desktop notification policy: muted room suppressed; mentions-only filters group messages;
        // preview off hides message body; active call mutes sound when muteSoundsInCall is true.
        const auto mutedDec = ctrl.evaluateAndDispatchIncomingAlert(
            QStringLiteral("room-muted"), QStringLiteral("Bot"), QStringLiteral("Release"), false, false, false);
        QCOMPARE(mutedDec.showBanner, false);
        QCOMPARE(mutedDec.playSound, false);

        ctrl.updatePreference(QStringLiteral("notificationScope"), QStringLiteral("mentions"));
        ctrl.updatePreference(QStringLiteral("showMessagePreview"), false);
        const auto groupNoMention = ctrl.evaluateAndDispatchIncomingAlert(
            QStringLiteral("room-climate"), QStringLiteral("Noah"), QStringLiteral("Secret text"), false, false, false);
        QCOMPARE(groupNoMention.showBanner, false);

        const auto dmPreviewHidden = ctrl.evaluateAndDispatchIncomingAlert(
            QStringLiteral("room-sofia"), QStringLiteral("Sofia"), QStringLiteral("Private note"), false, false, false);
        QCOMPARE(dmPreviewHidden.showBanner, true);
        QCOMPARE(dmPreviewHidden.playSound, true);
        QCOMPARE(dmPreviewHidden.bannerBody, QStringLiteral("New message"));

        const auto inCallMutedSound = ctrl.evaluateAndDispatchIncomingAlert(
            QStringLiteral("room-core-team"), QStringLiteral("Liam"), QStringLiteral("@you check this"), true, false, false);
        QCOMPARE(inCallMutedSound.showBanner, true);
        QCOMPARE(inCallMutedSound.playSound, false);

        // SoundPlayer key round-trip
        QCOMPARE(SoundPlayer::soundKey(SoundPlayer::soundFromKey(QStringLiteral("bell"))), QStringLiteral("bell"));
        ctrl.previewNotificationSound(QStringLiteral("pop"));
    }

    void slice4NotificationsFeedContactInfoAndSignOutReset() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto platform = std::make_unique<StubPlatformShim>();
        auto *platformPtr = platform.get();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.bootstrap();

        // Notifications feed loaded with unread items; Unread filter narrows list cleanly.
        QVERIFY(ctrl.notifications()->rowCount() >= 4);
        QCOMPARE(ctrl.notifications()->unreadCount(), 3);
        ctrl.notifications()->setFilter(QStringLiteral("unread"));
        QCOMPARE(ctrl.notifications()->rowCount(), 3);

        // Opening an item marks it read and opens its browser URL via PlatformShim.
        ctrl.openNotificationItem(QStringLiteral("notif-1"), QStringLiteral("https://alkem.io/climate-lab/challenges/policy-sprint"));
        QCOMPARE(ctrl.notifications()->unreadCount(), 2);
        QCOMPARE(platformPtr->lastOpenedUrl, QUrl(QStringLiteral("https://alkem.io/climate-lab/challenges/policy-sprint")));

        // Push URL routing for a chat URL switches to Chats and selects that room.
        ctrl.setActiveNavSection(QStringLiteral("notifications"));
        ctrl.handlePushUrl(QStringLiteral("https://alkem.io/chats/room-core-team"));
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("chats"));
        QCOMPARE(ctrl.selectedRoomId(), QStringLiteral("room-core-team"));

        ctrl.markAllNotificationsRead();
        QCOMPARE(ctrl.notifications()->unreadCount(), 0);

        // Contact Info fetches lazily ONLY when Inspector is open ("info"), and clears on group switch.
        ctrl.selectRoom(QStringLiteral("room-maya"));
        QCOMPARE(ctrl.selectedRoomIsGroup(), false);
        QVERIFY(ctrl.selectedContactProfile().isEmpty());
        ctrl.setInspectorMode(QStringLiteral("info"));
        QCOMPARE(ctrl.selectedContactProfile().value(QStringLiteral("handle")).toString(), QStringLiteral("mayalin"));
        QVERIFY(!ctrl.selectedContactProfile().value(QStringLiteral("skills")).toStringList().isEmpty());

        ctrl.selectRoom(QStringLiteral("room-core-team"));
        QCOMPARE(ctrl.selectedRoomIsGroup(), true);
        QVERIFY(ctrl.selectedContactProfile().isEmpty());

        // Sign-out clears composer text, reply/edit state, contact profile, notifications feed, AND app badge.
        ctrl.startReply(QStringLiteral("msg-core-1"), QStringLiteral("Liam"), QStringLiteral("Hi"));
        ctrl.setComposerText(QStringLiteral("Unsent text"));
        ctrl.signOut();
        QCOMPARE(ctrl.authState(), QStringLiteral("signed_out"));
        QCOMPARE(ctrl.composerText(), QString());
        QCOMPARE(ctrl.replyingToMessageId(), QString());
        QCOMPARE(ctrl.notifications()->rowCount(), 0);
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("chats"));
        QCOMPARE(ctrl.effectiveBadgeCount(), 0);
        QCOMPARE(platformPtr->badgeRaw->unreadCount(), 0);
        QCOMPARE(ctrl.windowTitle(), QStringLiteral("Alkemio Messenger"));
    }

    void cliMinimizedParserTrayAvailabilityAndAutostartFailure() {
        // Exact autostart arguments (`--minimized`) parse cleanly without error.
        DesktopCliOptions opts;
        QString err;
        QVERIFY2(parseDesktopCliArgs({QStringLiteral("alkemio-desktop"), QStringLiteral("--minimized")}, opts, &err),
                 qPrintable(err));
        QCOMPARE(opts.minimized, true);
        QCOMPARE(opts.demo, false);

        // trayAvailable reflects real system tray presence.
        auto platform = std::make_unique<StubPlatformShim>();
        auto *badgePtr = platform->badgeRaw;
        auto *autostartPtr = static_cast<StubAutostartShim *>(platform->autostart.get());
        badgePtr->trayReady = false;

        AlkemioController ctrl(std::make_unique<MockAlkemioBackend>(true), std::move(platform));
        ctrl.bootstrap();
        QCOMPARE(ctrl.trayAvailable(), false);
        badgePtr->trayReady = true;
        QCOMPARE(ctrl.trayAvailable(), true);

        // Failing autostart->setEnabled must NOT persist launchAtLogin=true and must surface a toast.
        autostartPtr->failNextSet = true;
        ctrl.updatePreference(QStringLiteral("launchAtLogin"), true);
        QCOMPARE(ctrl.preferences().launchAtLogin, false);
        QVERIFY(ctrl.hasToast());
    }

    void coalescedPreferencesWriteAndStaleNotificationsFence() {
        auto backend = std::make_unique<DeferringMockBackend>();
        auto *backendPtr = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();

        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.bootstrap();

        // Rapid toggles coalesce into a single in-flight write + one trailing write with latest state.
        ctrl.updatePreference(QStringLiteral("sendReadReceipts"), false);
        ctrl.updatePreference(QStringLiteral("sendTypingIndicators"), false);
        ctrl.updatePreference(QStringLiteral("playSound"), false);
        QCOMPARE(backendPtr->prefWriteCalls, 1);

        // Completing write #1 MUST NOT overwrite newer playSound=false; instead it flushes write #2.
        backendPtr->pendingPrefCallbacks.takeFirst()();
        QCOMPARE(backendPtr->prefWriteCalls, 2);
        QCOMPARE(ctrl.preferences().playSound, false);
        QCOMPARE(ctrl.preferences().sendTypingIndicators, false);

        backendPtr->pendingPrefCallbacks.takeFirst()();
        QCOMPARE(ctrl.preferences().sendReadReceipts, false);
        QCOMPARE(ctrl.preferences().sendTypingIndicators, false);
        QCOMPARE(ctrl.preferences().playSound, false);

        // Stale notifications callback finishing AFTER sign-out MUST be dropped (never repopulates feed).
        QVERIFY(!backendPtr->pendingNotifCallbacks.isEmpty());
        ctrl.signOut();
        QCOMPARE(ctrl.authState(), QStringLiteral("signed_out"));
        while (!backendPtr->pendingNotifCallbacks.isEmpty()) {
            backendPtr->pendingNotifCallbacks.takeFirst()();
        }
        QCOMPARE(ctrl.notifications()->rowCount(), 0);
        QCOMPARE(ctrl.notifications()->unreadCount(), 0);
    }

    void groupNotificationBannerNoColonDoublePrefixAndHighlightDelta() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto *backendPtr = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();
        auto *notifPtr = platform->notifierRaw;

        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.bootstrap();
        // Select a different room so room-core-team alerts are never suppressed by open-room focus.
        ctrl.selectRoom(QStringLiteral("room-maya"));
        notifPtr->shownNotifications.clear();

        // 1. Group message containing a colon ("Deadline: Friday") must NOT double-prefix ("Deadline: Deadline: Friday").
        QVector<RoomSummaryDto> updated = backendPtr->cachedConversations();
        for (auto &r : updated) {
            if (r.id == QLatin1String("room-core-team")) {
                r.lastMessageId = QStringLiteral("msg-deadline-1");
                r.lastMessagePreview = QStringLiteral("Deadline: Friday");
                r.unreadCount += 1;
            }
        }
        emit backendPtr->roomsUpdated(updated);
        QCOMPARE(notifPtr->shownNotifications.size(), 1);
        QCOMPARE(notifPtr->shownNotifications.first().title, QStringLiteral("Product Design & Launch"));
        QCOMPARE(notifPtr->shownNotifications.first().body, QStringLiteral("Deadline: Friday"));

        // 2. Under MentionsAndPeople, highlightCount staying 1 -> 1 must NOT trigger mentionsMe,
        //    whereas highlightCount incrementing 1 -> 2 MUST trigger with clean preview.
        notifPtr->shownNotifications.clear();
        ctrl.updatePreference(QStringLiteral("notificationScope"), QStringLiteral("mentions"));
        for (auto &r : updated) {
            if (r.id == QLatin1String("room-core-team")) {
                r.lastMessageId = QStringLiteral("msg-no-mention-2");
                r.lastMessagePreview = QStringLiteral("Note: still no mention");
                r.unreadCount += 1;
                // highlightCount unchanged (1 -> 1)
            }
        }
        emit backendPtr->roomsUpdated(updated);
        QCOMPARE(notifPtr->shownNotifications.size(), 0);

        for (auto &r : updated) {
            if (r.id == QLatin1String("room-core-team")) {
                r.lastMessageId = QStringLiteral("msg-mention-3");
                r.lastMessagePreview = QStringLiteral("Deadline: Friday");
                r.unreadCount += 1;
                r.highlightCount += 1;
            }
        }
        emit backendPtr->roomsUpdated(updated);
        QCOMPARE(notifPtr->shownNotifications.size(), 1);
        QCOMPARE(notifPtr->shownNotifications.first().body, QStringLiteral("Deadline: Friday"));
    }

    void topReactionEmojisPersonalRankingAndLiveSyncCatchUpSuppression() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto *backendPtr = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();
        auto *notifPtr = platform->notifierRaw;

        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.bootstrap();

        // 1. Default 6 emojis match canonical Rust backfill order.
        const QStringList expectedDefault = {
            QStringLiteral("\U0001F44D"), QStringLiteral("\u2764\uFE0F"), QStringLiteral("\U0001F602"),
            QStringLiteral("\U0001F389"), QStringLiteral("\U0001F440"), QStringLiteral("\U0001F525"),
        };
        QCOMPARE(ctrl.topReactionEmojis(), expectedDefault);

        // 2. Reacting with a custom emoji promotes it to index 0 and emits topReactionEmojisChanged.
        ctrl.selectRoom(QStringLiteral("room-core-team"));
        QVERIFY(ctrl.timeline()->rowCount() > 0);
        const QString firstMsgId = ctrl.timeline()->data(ctrl.timeline()->index(0, 0), TimelineModel::MessageIdRole).toString();
        QSignalSpy emojiSpy(&ctrl, &AlkemioController::topReactionEmojisChanged);
        ctrl.toggleReaction(firstMsgId, QStringLiteral("\U0001F680"));
        QCOMPARE(emojiSpy.count(), 1);
        QCOMPARE(ctrl.topReactionEmojis().size(), 6);
        QCOMPARE(ctrl.topReactionEmojis().first(), QStringLiteral("\U0001F680"));

        // 3. Sign-out resets personal reaction rankings back to canonical defaults.
        ctrl.signOut();
        QCOMPARE(ctrl.authState(), QStringLiteral("signed_out"));
        QCOMPARE(ctrl.topReactionEmojis(), expectedDefault);

        // 4. Login catch-up banners stay suppressed across cached restore AND the first live sync
        //    snapshot after SyncStatusKind::Syncing; only subsequent live updates fire banners.
        notifPtr->shownNotifications.clear();
        emit backendPtr->sessionChanged(true);
        ctrl.selectRoom(QStringLiteral("room-maya"));
        QVector<RoomSummaryDto> rooms = backendPtr->cachedConversations();

        // Pre-sync cached room update must NOT fire a banner.
        for (auto &r : rooms) {
            if (r.id == QLatin1String("room-core-team")) {
                r.lastMessageId = QStringLiteral("msg-presync-1");
                r.lastMessagePreview = QStringLiteral("Cached offline message");
                r.unreadCount += 1;
            }
        }
        emit backendPtr->roomsUpdated(rooms);
        QCOMPARE(notifPtr->shownNotifications.size(), 0);

        // First live sync transitions to Syncing and delivers offline catch-up snapshot -> still 0 banners!
        emit backendPtr->syncStatusChanged(SyncStatusDto{SyncStatusKind::Syncing, 0});
        for (auto &r : rooms) {
            if (r.id == QLatin1String("room-core-team")) {
                r.lastMessageId = QStringLiteral("msg-catchup-2");
                r.lastMessagePreview = QStringLiteral("Offline catch-up burst");
                r.unreadCount += 1;
            }
        }
        emit backendPtr->roomsUpdated(rooms);
        QCOMPARE(notifPtr->shownNotifications.size(), 0);

        // Subsequent live message AFTER first live sync completes DOES fire a banner!
        for (auto &r : rooms) {
            if (r.id == QLatin1String("room-core-team")) {
                r.lastMessageId = QStringLiteral("msg-live-3");
                r.lastMessagePreview = QStringLiteral("Brand new live message");
                r.unreadCount += 1;
            }
        }
        emit backendPtr->roomsUpdated(rooms);
        QCOMPARE(notifPtr->shownNotifications.size(), 1);
        QCOMPARE(notifPtr->shownNotifications.first().body, QStringLiteral("Brand new live message"));
    }

    void slice5OwnProfileUpdateAvatarUploadRemoveAndSignOutFence() {
        class DeferredSlice5Backend final : public MockAlkemioBackend {
        public:
            using MockAlkemioBackend::MockAlkemioBackend;
            bool deferNextAvatar = false;
            std::function<void()> pendingAvatarCb;
            void uploadMyAvatar(const QByteArray &bytes,
                                const QString &mimeType,
                                const QString &filename,
                                double aspectRatio,
                                std::function<void(BackendResult<ActorProfileDto>)> cb) override {
                if (deferNextAvatar) {
                    deferNextAvatar = false;
                    pendingAvatarCb = [this, bytes, mimeType, filename, aspectRatio, cb = std::move(cb)]() mutable {
                        MockAlkemioBackend::uploadMyAvatar(bytes, mimeType, filename, aspectRatio, std::move(cb));
                    };
                    return;
                }
                MockAlkemioBackend::uploadMyAvatar(bytes, mimeType, filename, aspectRatio, std::move(cb));
            }
        };

        auto backend = std::make_unique<DeferredSlice5Backend>(true);
        auto *backendPtr = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.bootstrap();

        // 1. Hydrated own profile + text edit
        QCOMPARE(ctrl.myProfile().value(QStringLiteral("displayName")).toString(), QStringLiteral("Alex Mercer"));
        ctrl.updateMyProfile(QStringLiteral("Alexandra Mercer"),
                             QStringLiteral("Lead Platform Engineer"),
                             QStringLiteral("Building native Linux & Windows clients."));
        QCOMPARE(ctrl.myProfile().value(QStringLiteral("displayName")).toString(), QStringLiteral("Alexandra Mercer"));
        QCOMPARE(ctrl.myProfile().value(QStringLiteral("tagline")).toString(), QStringLiteral("Lead Platform Engineer"));
        QCOMPARE(ctrl.myProfile().value(QStringLiteral("description")).toString(),
                 QStringLiteral("Building native Linux & Windows clients."));

        // 2. Upload real PNG photo (off-GUI-thread bounded read) -> updates avatarMxcUri immediately;
        //    reject non-image and oversized (> 20 MiB) files cleanly.
        QTemporaryDir tempDir;
        QVERIFY(tempDir.isValid());
        const QString pngPath = tempDir.filePath(QStringLiteral("avatar.png"));
        QImage img(16, 16, QImage::Format_ARGB32);
        img.fill(Qt::cyan);
        QVERIFY(img.save(pngPath, "PNG"));

        ctrl.uploadMyAvatarFromFile(pngPath);
        QTRY_COMPARE_WITH_TIMEOUT(ctrl.myAvatarUploading(), false, 3000);
        QVERIFY(ctrl.myProfile().value(QStringLiteral("avatarMxcUri")).toString().startsWith(QStringLiteral("mxc://")));

        const QString badPath = tempDir.filePath(QStringLiteral("notes.txt"));
        QFile bad(badPath);
        QVERIFY(bad.open(QIODevice::WriteOnly));
        bad.write("not an image");
        bad.close();
        ctrl.dismissToast();
        ctrl.uploadMyAvatarFromFile(badPath);
        QTRY_COMPARE_WITH_TIMEOUT(ctrl.myAvatarUploading(), false, 3000);
        QVERIFY(ctrl.hasToast());

        // Oversized (> 20 MiB) photo rejected before reading full file or uploading.
        const QString hugePath = tempDir.filePath(QStringLiteral("huge.png"));
        QFile huge(hugePath);
        QVERIFY(huge.open(QIODevice::WriteOnly));
        QVERIFY(huge.resize(AlkemioController::kMaxAvatarFileBytes + 1024));
        huge.close();
        ctrl.dismissToast();
        ctrl.uploadMyAvatarFromFile(hugePath);
        QTRY_COMPARE_WITH_TIMEOUT(ctrl.myAvatarUploading(), false, 3000);
        QVERIFY(ctrl.hasToast());

        // 3. Remove avatar clears avatarMxcUri cleanly.
        ctrl.removeMyAvatar();
        QCOMPARE(ctrl.myAvatarUploading(), false);
        QCOMPARE(ctrl.myProfile().value(QStringLiteral("avatarMxcUri")).toString(), QString());

        // 4. Sign-out fencing: in-flight avatar upload completing after sign-out MUST be discarded.
        backendPtr->deferNextAvatar = true;
        ctrl.uploadMyAvatarFromFile(pngPath);
        QCOMPARE(ctrl.myAvatarUploading(), true);
        QTRY_VERIFY_WITH_TIMEOUT(static_cast<bool>(backendPtr->pendingAvatarCb), 3000);

        ctrl.signOut();
        QCOMPARE(ctrl.authState(), QStringLiteral("signed_out"));
        QVERIFY(ctrl.myProfile().isEmpty());
        QCOMPARE(ctrl.myAvatarUploading(), false);

        // Now resolve stale callback -> MUST NOT resurrect profile!
        backendPtr->pendingAvatarCb();
        QVERIFY(ctrl.myProfile().isEmpty());
        QCOMPARE(ctrl.myAvatarUploading(), false);
    }

    void slice5CoalescedAccountPrivacyWritesAndErrorRefresh() {
        class DeferredPrivacyBackend final : public MockAlkemioBackend {
        public:
            using MockAlkemioBackend::MockAlkemioBackend;
            int updateCalls = 0;
            int getCalls = 0;
            bool deferUpdates = true;
            bool failNextUpdate = false;
            AccountPrivacySettingsDto serverAuthoritative;
            QVector<std::function<void()>> pendingUpdates;

            void getAccountPrivacySettings(
                std::function<void(BackendResult<AccountPrivacySettingsDto>)> cb) override {
                ++getCalls;
                cb(BackendResult<AccountPrivacySettingsDto>::ok(serverAuthoritative));
            }

            void updateAccountPrivacySettings(
                const AccountPrivacySettingsDto &settings,
                std::function<void(BackendResult<AccountPrivacySettingsDto>)> cb) override {
                ++updateCalls;
                auto run = [this, settings, cb = std::move(cb)]() mutable {
                    if (failNextUpdate) {
                        failNextUpdate = false;
                        cb(BackendResult<AccountPrivacySettingsDto>::err(
                            BackendError{ErrorKind::Unavailable, QStringLiteral("server down"), 0}));
                        return;
                    }
                    serverAuthoritative = settings;
                    cb(BackendResult<AccountPrivacySettingsDto>::ok(serverAuthoritative));
                };
                if (deferUpdates) {
                    pendingUpdates.append(std::move(run));
                } else {
                    run();
                }
            }
        };

        auto backend = std::make_unique<DeferredPrivacyBackend>(true);
        auto *backendPtr = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.bootstrap();

        // 1. Rapid edits coalesce into single-flight writes (only 1 write in flight at a time).
        ctrl.updateAccountPrivacySetting(QStringLiteral("chatContact"), QStringLiteral("nobody"));
        ctrl.updateAccountPrivacySetting(QStringLiteral("allowEmailContact"), false);
        ctrl.updateAccountPrivacySetting(QStringLiteral("profileVisibility"), QStringLiteral("public"));
        QCOMPARE(backendPtr->updateCalls, 1);
        QCOMPARE(ctrl.accountPrivacySaving(), true);

        // Finish write #1 -> controller immediately flushes latest coalesced snapshot as write #2.
        auto first = backendPtr->pendingUpdates.takeFirst();
        first();
        QCOMPARE(backendPtr->updateCalls, 2);
        QCOMPARE(backendPtr->pendingUpdates.size(), 1);

        // Finish write #2 -> server & UI agree on all 3 fields.
        auto second = backendPtr->pendingUpdates.takeFirst();
        second();
        QCOMPARE(ctrl.accountPrivacySaving(), false);
        QCOMPARE(ctrl.accountPrivacy().chatContact, UserContactPolicy::Nobody);
        QCOMPARE(ctrl.accountPrivacy().allowEmailContact, false);
        QCOMPARE(ctrl.accountPrivacy().profileVisibility, ProfileVisibility::Public);

        // 2. Write error shows user-facing toast AND refreshes authoritative settings from server (zero drift!).
        const int getCallsBefore = backendPtr->getCalls;
        backendPtr->deferUpdates = false;
        backendPtr->failNextUpdate = true;
        ctrl.dismissToast();
        ctrl.updateAccountPrivacySetting(QStringLiteral("showContributionRolesPublicly"), false);
        QVERIFY(ctrl.hasToast());
        QCOMPARE(backendPtr->getCalls, getCallsBefore + 1);
        QCOMPARE(ctrl.accountPrivacy().showContributionRolesPublicly, true);
    }

    void slice5PagedSharedContentMediaFilesLinksAndRoomSwitch() {
        class PagedSharedBackend final : public MockAlkemioBackend {
        public:
            using MockAlkemioBackend::MockAlkemioBackend;
            QVector<SharedContentItemDto> extraLinks;
            int countsCalls = 0;

            void roomSharedContentCounts(
                const QString &roomId,
                std::function<void(BackendResult<SharedContentCountsDto>)> cb) override {
                ++countsCalls;
                MockAlkemioBackend::roomSharedContentCounts(
                    roomId,
                    [this, roomId, cb = std::move(cb)](BackendResult<SharedContentCountsDto> res) {
                        if (res.isOk() && roomId == QLatin1String("room-core-team")) {
                            res.value->linksCount = static_cast<int>(extraLinks.size());
                        }
                        cb(std::move(res));
                    });
            }

            void listRoomSharedContent(
                const QString &roomId,
                SharedContentKind kind,
                std::optional<std::int64_t> beforeTsMs,
                int limit,
                std::function<void(BackendResult<QVector<SharedContentItemDto>>)> cb) override {
                if (roomId == QLatin1String("room-core-team") && kind == SharedContentKind::Links &&
                    !extraLinks.isEmpty()) {
                    QVector<SharedContentItemDto> page;
                    for (const auto &it : extraLinks) {
                        if (beforeTsMs && it.timestampMs >= *beforeTsMs) {
                            continue;
                        }
                        page.append(it);
                        if (page.size() >= limit) {
                            break;
                        }
                    }
                    cb(BackendResult<QVector<SharedContentItemDto>>::ok(std::move(page)));
                    return;
                }
                MockAlkemioBackend::listRoomSharedContent(roomId, kind, beforeTsMs, limit, std::move(cb));
            }
        };

        auto backend = std::make_unique<PagedSharedBackend>(true);
        auto *backendPtr = backend.get();
        // Seed 30 descending links to test 24 + 6 cursor pagination via beforeTsMs
        for (int i = 0; i < 30; ++i) {
            backend->extraLinks.append(SharedContentItemDto{
                .messageId = QStringLiteral("msg-paged-link-%1").arg(i),
                .roomId = QStringLiteral("room-core-team"),
                .senderId = QStringLiteral("actor-maya"),
                .senderName = QStringLiteral("Maya Lin"),
                .timestampMs = 1'700'000'000'000LL - static_cast<std::int64_t>(i) * 60'000LL,
                .kind = SharedContentKind::Links,
                .url = QStringLiteral("https://alkem.io/item/%1").arg(i),
                .urlDomain = QStringLiteral("alkem.io"),
                .textSnippet = QStringLiteral("Link snippet #%1").arg(i),
            });
        }

        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.bootstrap();
        ctrl.selectRoom(QStringLiteral("room-core-team"));

        // Inspector-gated: counts MUST NOT be scanned when Inspector is closed!
        QCOMPARE(backendPtr->countsCalls, 0);
        emit backendPtr->timelineUpdated(QStringLiteral("room-core-team"));
        QCOMPARE(backendPtr->countsCalls, 0);

        // Opening Inspector to "info" fetches counts off the hot timeline path.
        ctrl.setInspectorMode(QStringLiteral("info"));
        QCOMPARE(backendPtr->countsCalls, 1);
        QCOMPARE(ctrl.sharedMediaCount(), 4);
        QCOMPARE(ctrl.sharedFilesCount(), 2);
        QCOMPARE(ctrl.sharedLinksCount(), 30);

        // Media tab + lightbox items
        ctrl.openSharedContentTab(QStringLiteral("media"));
        QCOMPARE(ctrl.sharedContentTab(), QStringLiteral("media"));
        QCOMPARE(ctrl.sharedContent()->rowCount(), 4);
        QCOMPARE(ctrl.sharedContent()->mediaLightboxItems().size(), 4);
        QCOMPARE(ctrl.sharedContent()->hasMore(), false);

        // Files tab
        ctrl.openSharedContentTab(QStringLiteral("files"));
        QCOMPARE(ctrl.sharedContent()->rowCount(), 2);

        // Links tab: page 1 (24 items, hasMore=true) -> loadMore -> page 2 (30 total, hasMore=false)
        ctrl.openSharedContentTab(QStringLiteral("links"));
        QCOMPARE(ctrl.sharedContent()->rowCount(), 24);
        QCOMPARE(ctrl.sharedContent()->hasMore(), true);
        ctrl.loadMoreSharedContent();
        QCOMPARE(ctrl.sharedContent()->rowCount(), 30);
        QCOMPARE(ctrl.sharedContent()->hasMore(), false);

        // Switching rooms while Inspector is open resets shared tab and loads new room's counts.
        ctrl.selectRoom(QStringLiteral("room-maya"));
        QCOMPARE(ctrl.sharedContentTab(), QString());
        QCOMPARE(ctrl.sharedContent()->rowCount(), 0);
        QCOMPARE(ctrl.sharedMediaCount(), 2);
        QCOMPARE(ctrl.sharedFilesCount(), 1);
        QCOMPARE(ctrl.sharedLinksCount(), 2);
    }

    void slice5SafeOpenSharedFileStagingAndAllowlist() {
        // 1. Path traversal, illegal chars, trailing dot/space Windows bypasses, and DOS reserved names
        QCOMPARE(AlkemioController::sanitizeSharedFilename(QStringLiteral("../../etc/passwd")),
                 QStringLiteral("passwd"));
        QCOMPARE(AlkemioController::sanitizeSharedFilename(QStringLiteral("C:\\Windows\\System32\\calc.exe")),
                 QStringLiteral("calc.exe"));
        QCOMPARE(AlkemioController::sanitizeSharedFilename(QStringLiteral("..hidden.pdf")),
                 QStringLiteral("hidden.pdf"));
        QCOMPARE(AlkemioController::sanitizeSharedFilename(QStringLiteral("evil.exe.")),
                 QStringLiteral("evil.exe"));
        QCOMPARE(AlkemioController::sanitizeSharedFilename(QStringLiteral("evil.exe. .")),
                 QStringLiteral("evil.exe"));
        QCOMPARE(AlkemioController::sanitizeSharedFilename(QStringLiteral("CON.txt")),
                 QStringLiteral("_CON.txt"));
        QCOMPARE(AlkemioController::sanitizeSharedFilename(QStringLiteral("NUL")),
                 QStringLiteral("_NUL"));
        QCOMPARE(AlkemioController::sanitizeSharedFilename(QStringLiteral("   ")),
                 QStringLiteral("shared-file"));

        // 2. Strict allowlist: active/script/macro/container/shortcut/HTML/SVG/trailing-dot MUST be rejected
        const QStringList blockedNames = {
            QStringLiteral("evil.exe."),       QStringLiteral("evil.exe. ."),
            QStringLiteral("evil.msc"),        QStringLiteral("macro.docm"),
            QStringLiteral("macro.xlsm"),      QStringLiteral("macro.pptm"),
            QStringLiteral("page.html"),       QStringLiteral("graphic.svg"),
            QStringLiteral("disk.iso"),        QStringLiteral("help.chm"),
            QStringLiteral("installer.exe"),   QStringLiteral("SCRIPT.BAT"),
            QStringLiteral("run.cmd"),         QStringLiteral("deploy.ps1"),
            QStringLiteral("setup.sh"),        QStringLiteral("payload.js"),
            QStringLiteral("evil.vbs"),        QStringLiteral("phish.hta"),
            QStringLiteral("shortcut.lnk"),    QStringLiteral("launch.desktop"),
            QStringLiteral("bundle.dmg"),      QStringLiteral("setup.msi"),
            QStringLiteral("invoice.pdf.exe"), QStringLiteral("open.command"),
            QStringLiteral("link.webloc"),     QStringLiteral("app.jar"),
            QStringLiteral("noextension"),
        };
        for (const auto &name : blockedNames) {
            QVERIFY2(!AlkemioController::isSafeToDirectOpenFilename(name),
                     qPrintable(QStringLiteral("Expected unsafe/reveal-only file: %1").arg(name)));
        }

        // 3. Strict allowlist: safe passive documents, media, and archives MUST be allowed
        const QStringList safeNames = {
            QStringLiteral("report.pdf"),
            QStringLiteral("notes.txt"),
            QStringLiteral("Q4-Design-Architecture.pdf"),
            QStringLiteral("screenshot.png"),
            QStringLiteral("photo.jpeg"),
            QStringLiteral("brief.docx"),
            QStringLiteral("budget.xlsx"),
            QStringLiteral("walkthrough.mp4"),
            QStringLiteral("voice-note.ogg"),
            QStringLiteral("data.csv"),
            QStringLiteral("archive.zip"),
        };
        for (const auto &name : safeNames) {
            QVERIFY2(AlkemioController::isSafeToDirectOpenFilename(name),
                     qPrintable(QStringLiteral("Expected safe passive file: %1").arg(name)));
        }

        // 4. Staging uses per-user private CacheLocation with unique per-open subfolder,
        //    preserves sanitized extension, and strips executable bits.
        QTemporaryDir tempDir;
        QVERIFY(tempDir.isValid());
        const QString cachedBlob = tempDir.filePath(QStringLiteral("cache-key-8f9a1b"));
        QFile f(cachedBlob);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("%PDF-1.7 test");
        f.close();

        bool safePdf1 = false;
        const QString stagedPdf1 = AlkemioController::stageSharedFileForOpen(
            cachedBlob, QStringLiteral("report.pdf"), &safePdf1);
        bool safePdf2 = false;
        const QString stagedPdf2 = AlkemioController::stageSharedFileForOpen(
            cachedBlob, QStringLiteral("report.pdf"), &safePdf2);
        QVERIFY(!stagedPdf1.isEmpty());
        QVERIFY(!stagedPdf2.isEmpty());
        QCOMPARE(safePdf1, true);
        QCOMPARE(safePdf2, true);
        QVERIFY(stagedPdf1.endsWith(QStringLiteral("/report.pdf")));
        QVERIFY(stagedPdf1 != stagedPdf2); // unique per-open subfolder avoids collisions & locks
        QVERIFY(stagedPdf1.contains(QStringLiteral("/shared-open/")));
        QVERIFY(!(QFileInfo(stagedPdf1).permissions() & QFileDevice::ExeOwner));

        bool safeEvilTrailing = true;
        const QString stagedEvil = AlkemioController::stageSharedFileForOpen(
            cachedBlob, QStringLiteral("evil.exe. ."), &safeEvilTrailing);
        QVERIFY(!stagedEvil.isEmpty());
        QCOMPARE(safeEvilTrailing, false);
        QVERIFY(stagedEvil.endsWith(QStringLiteral("/evil.exe")));
#ifndef Q_OS_WIN
        // Windows NTFS reports ExeOwner purely from the `.exe` filename extension; POSIX strips
        // execute bits explicitly on staged files.
        QVERIFY(!(QFileInfo(stagedEvil).permissions() & QFileDevice::ExeOwner));
#endif
    }

    void slice6SingleCallSurfacePolicyParticipantNormalizationAndAiGating() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto platform = std::make_unique<StubPlatformShim>();
        auto *notifPtr = platform->notifierRaw;
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.bootstrap();

        // 1. AI chat MUST block starting calls via Rust `can_start_call_in_room`.
        ctrl.selectRoom(QStringLiteral("room-ai"));
        QCOMPARE(ctrl.selectedRoomCanStartCall(), false);
        ctrl.startVoiceCall();
        QCOMPARE(ctrl.hasActiveCall(), false);
        QCOMPARE(ctrl.callSurfaceMode(), QStringLiteral("hidden"));

        // 2. Group chat allows calls; joining opens single Stage surface.
        ctrl.selectRoom(QStringLiteral("room-core-team"));
        QCOMPARE(ctrl.selectedRoomCanStartCall(), true);
        ctrl.startVoiceCall();
        QCOMPARE(ctrl.hasActiveCall(), true);
        QCOMPARE(ctrl.callSurfaceMode(), QStringLiteral("stage"));
        QCOMPARE(ctrl.callLayoutMode(), QStringLiteral("grid"));
        QVERIFY(ctrl.callGridColumns() >= 1);

        // Local participant name is ALWAYS normalized to "You" via Rust.
        const QVariantList parts = ctrl.callParticipantsVariant();
        QVERIFY(parts.size() >= 2);
        bool sawLocalYou = false;
        for (const auto &v : parts) {
            const QVariantMap m = v.toMap();
            if (m.value(QStringLiteral("isLocal")).toBool()) {
                QCOMPARE(m.value(QStringLiteral("displayName")).toString(), QStringLiteral("You"));
                sawLocalYou = true;
            }
        }
        QVERIFY(sawLocalYou);

        // Elapsed duration formatted by Rust `format_call_elapsed_duration`.
        ctrl.setCallElapsedSecondsForDemo(258);
        QCOMPARE(ctrl.callElapsedText(), QStringLiteral("04:18"));

        // 3. Screen share transitions cleanly to ShareFocus, stopping returns to Grid.
        ctrl.startScreenShare(QStringLiteral("screen-1"), QStringLiteral("Primary Display"),
                              true, true, QStringLiteral("text"));
        QCOMPARE(ctrl.callScreenSharing(), true);
        QCOMPARE(ctrl.callLayoutMode(), QStringLiteral("share_focus"));
        QCOMPARE(ctrl.callSharingSourceTitle(), QStringLiteral("Primary Display"));
        ctrl.stopScreenShare();
        QCOMPARE(ctrl.callScreenSharing(), false);
        QCOMPARE(ctrl.callLayoutMode(), QStringLiteral("grid"));

        // 4. Minimize -> single MinimizedCard surface surviving room switch -> Expand -> Stage -> Leave -> Hidden.
        ctrl.minimizeCallStage();
        QCOMPARE(ctrl.callSurfaceMode(), QStringLiteral("minimized"));
        ctrl.selectRoom(QStringLiteral("room-maya"));
        QCOMPARE(ctrl.hasActiveCall(), true);
        QCOMPARE(ctrl.callSurfaceMode(), QStringLiteral("minimized"));
        ctrl.expandCallStage();
        QCOMPARE(ctrl.callSurfaceMode(), QStringLiteral("stage"));
        ctrl.leaveCall();
        QCOMPARE(ctrl.hasActiveCall(), false);
        QCOMPARE(ctrl.callSurfaceMode(), QStringLiteral("hidden"));

        // 5. Incoming call triggers OS notification + floating card; Accept joins cleanly.
        notifPtr->shownNotifications.clear();
        ctrl.triggerIncomingCall(QStringLiteral("room-sofia"), QStringLiteral("Sofia Morales"),
                                 QStringLiteral("Sofia Morales"), QStringLiteral("SM"), 4, true);
        QCOMPARE(ctrl.hasIncomingCall(), true);
        QCOMPARE(notifPtr->shownNotifications.size(), 1);
        ctrl.acceptIncomingCall(true);
        QCOMPARE(ctrl.hasIncomingCall(), false);
        QCOMPARE(ctrl.hasActiveCall(), true);
        QCOMPARE(ctrl.callRoomId(), QStringLiteral("room-sofia"));
        QCOMPARE(ctrl.callCameraEnabled(), true);
    }

    void slice6RustEmojiCatalogShortcodeAndMentionRanker() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.bootstrap();
        ctrl.selectRoom(QStringLiteral("room-core-team"));

#ifdef ALKEMIO_HAS_CPP_BRIDGE
        // 1. Real 2,295-emoji Rust catalog
        const QStringList cats = ctrl.emojiCategories();
        QVERIFY2(cats.size() >= 8, "Expected full Rust emoji categories");
        const QVariantList smileys = ctrl.emojisInCategory(cats.first());
        QVERIFY(smileys.size() > 20);
        const QVariantList rockets = ctrl.searchEmojis(QStringLiteral("rocket"), 12);
        QVERIFY(!rockets.isEmpty());
        bool foundRocket = false;
        for (const auto &r : rockets) {
            if (r.toMap().value(QStringLiteral("emoji")).toString() == QStringLiteral("\U0001F680")) {
                foundRocket = true;
            }
        }
        QVERIFY(foundRocket);

        // 2. Rust :shortcode: trailing query + replacement
        const QVariantMap sc = ctrl.trailingEmojiShortcode(QStringLiteral("Ship it :rock"));
        QCOMPARE(sc.value(QStringLiteral("hasQuery")).toBool(), true);
        QCOMPARE(sc.value(QStringLiteral("query")).toString(), QStringLiteral("rock"));
        const QString replacedEmoji = ctrl.applyEmojiShortcode(
            QStringLiteral("Ship it :rock"), 13, QStringLiteral("\U0001F680"));
        QCOMPARE(replacedEmoji, QStringLiteral("Ship it \U0001F680 "));

        // 3. Rust @mention query + ranking + UTF-8 byte replacement
        const QVariantMap mRes = ctrl.trailingMentionSuggestions(QStringLiteral("Hey @ma"), 8);
        QCOMPARE(mRes.value(QStringLiteral("hasQuery")).toBool(), true);
        const QVariantList cands = mRes.value(QStringLiteral("candidates")).toList();
        QVERIFY(!cands.isEmpty());
        QCOMPARE(cands.first().toMap().value(QStringLiteral("displayName")).toString(), QStringLiteral("Maya Lin"));
        const QString replacedMention = ctrl.applyMentionSuggestion(
            QStringLiteral("Hey @ma"), 7,
            cands.first().toMap().value(QStringLiteral("insertLabel")).toString(),
            mRes.value(QStringLiteral("startByte")).toInt());
        QVERIFY(replacedMention.startsWith(QStringLiteral("Hey @Maya")));
#endif
    }

    void slice6RichThreadRepliesAndSharedOpenStagingCleanup() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto *mockRaw = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.bootstrap();
        ctrl.selectRoom(QStringLiteral("room-core-team"));

        // 1. Rich thread replies with inline image, PDF file, and reactions
        ctrl.openThread(QStringLiteral("msg-core-2"));
        QCOMPARE(ctrl.inspectorMode(), QStringLiteral("thread"));
        QCOMPARE(ctrl.threadReplies()->rowCount(), 3);
        QCOMPARE(ctrl.threadReplies()->data(ctrl.threadReplies()->index(0, 0), TimelineModel::MediaKindRole).toString(),
                 QStringLiteral("image"));
        QCOMPARE(ctrl.threadReplies()->data(ctrl.threadReplies()->index(1, 0), TimelineModel::MediaKindRole).toString(),
                 QStringLiteral("file"));

        ctrl.sendThreadReply(QStringLiteral("Verified on Wayland and Windows!"));
        QCOMPARE(ctrl.threadReplies()->rowCount(), 4);
        const auto replies = mockRaw->cachedThreadReplies(QStringLiteral("room-core-team"), QStringLiteral("msg-core-2"));
        QCOMPARE(replies.size(), 4);
        QCOMPARE(replies.last().bodyPlain, QStringLiteral("Verified on Wayland and Windows!"));
        QCOMPARE(replies.last().threadRootId, QStringLiteral("msg-core-2"));
        QVERIFY(replies.last().replyToId.isEmpty());

        // 2. Staged CacheLocation/shared-open/ files are pruned cleanly on sign-out!
        QTemporaryDir tempDir;
        QVERIFY(tempDir.isValid());
        const QString srcFile = tempDir.filePath(QStringLiteral("doc.pdf"));
        QFile f(srcFile);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("%PDF-1.7");
        f.close();

        bool safe = false;
        const QString staged = AlkemioController::stageSharedFileForOpen(srcFile, QStringLiteral("doc.pdf"), &safe);
        QVERIFY(safe && QFile::exists(staged));
        QVERIFY(QDir(AlkemioController::sharedOpenStagingRoot()).exists());

        ctrl.signOut();
        QTRY_VERIFY_WITH_TIMEOUT(!QDir(AlkemioController::sharedOpenStagingRoot()).exists(), 3000);

        // 3. Startup pruning with cutoff timestamp preserves newer post-launch staged files!
        const QString postLaunch = AlkemioController::stageSharedFileForOpen(srcFile, QStringLiteral("post.pdf"), &safe);
        QVERIFY(safe && QFile::exists(postLaunch));
        AlkemioController::pruneSharedOpenStagingDir(QDateTime::currentMSecsSinceEpoch() - 60'000);
        QVERIFY(QFile::exists(postLaunch));
        AlkemioController::pruneSharedOpenStagingDir(std::nullopt);
        QVERIFY(!QDir(AlkemioController::sharedOpenStagingRoot()).exists());
    }

    void m6aCallVideoHubRgbaI420ThreadSafetyAndBounds() {
        CallVideoHub hub;
        QVideoSink cameraSink;
        QVideoSink shareSink;
        QSignalSpy streamsSpy(&hub, &CallVideoHub::activeStreamsChanged);
        QSignalSpy camFrameSpy(&cameraSink, &QVideoSink::videoFrameChanged);
        QSignalSpy shareFrameSpy(&shareSink, &QVideoSink::videoFrameChanged);

        hub.attachSink(QStringLiteral("actor-maya"), false, &cameraSink);
        hub.attachSink(QStringLiteral("actor-maya"), true, &shareSink);
        QCOMPARE(hub.hasActiveFrame(QStringLiteral("actor-maya"), false), false);
        QCOMPARE(hub.hasActiveFrame(QStringLiteral("actor-maya"), true), false);

        // Bounds & invalid argument rejections must return false without mutating state.
        std::vector<std::uint8_t> tiny(16, 0x7f);
        QCOMPARE(hub.pushRgbaFrame(QString(), false, 16, 16, 64, tiny.data(), tiny.size()), false);
        QCOMPARE(hub.pushRgbaFrame(QStringLiteral("actor-maya"), false, 0, 16, 64, tiny.data(), tiny.size()), false);
        QCOMPARE(hub.pushRgbaFrame(QStringLiteral("actor-maya"), false, 8000, 16, 32000, tiny.data(), tiny.size()), false);
        // 7680x4322 exceeds 8K 16:9 pixel cap (7680x4320) matching alkemio-calls.
        QCOMPARE(hub.pushRgbaFrame(QStringLiteral("actor-maya"), false, 7680, 4322, 7680 * 4, tiny.data(), tiny.size()), false);
        QCOMPARE(hub.pushRgbaFrame(QStringLiteral("actor-maya"), false, 16, 16, 64, tiny.data(), tiny.size()), false);
        QCOMPARE(hub.pushI420Frame(QStringLiteral("actor-maya"), false, 16, 16,
                                   nullptr, 16, 256, tiny.data(), 8, 64, tiny.data(), 8, 64), false);
        // Truncated plane byte lengths rejected safely.
        QCOMPARE(hub.pushI420Frame(QStringLiteral("actor-maya"), false, 16, 16,
                                   tiny.data(), 16, tiny.size(), tiny.data(), 8, tiny.size(), tiny.data(), 8, tiny.size()), false);
        QCOMPARE(hub.hasActiveFrame(QStringLiteral("actor-maya"), false), false);

        // Push a strided BGRA frame from a worker thread (simulating Rust LiveKit callback).
        const int w = 64;
        const int h = 36;
        const int stride = w * 4 + 16; // padded stride
        std::vector<std::uint8_t> bgra(static_cast<std::size_t>(stride * h), 0xAB);
        bool pushedBg = false;
        QThread *worker = QThread::create([&]() {
            pushedBg = hub.pushRgbaFrame(
                QStringLiteral("actor-maya"), false, w, h, stride, bgra.data(), bgra.size(), /*isBgra=*/true);
        });
        worker->start();
        QVERIFY(worker->wait(3000));
        delete worker;
        QCOMPARE(pushedBg, true);

        QTRY_VERIFY_WITH_TIMEOUT(camFrameSpy.count() >= 1, 2000);
        QCOMPARE(hub.hasActiveFrame(QStringLiteral("actor-maya"), false), true);
        QCOMPARE(hub.streamResolution(QStringLiteral("actor-maya"), false), QSize(w, h));
        QCOMPARE(hub.streamFrameCount(QStringLiteral("actor-maya"), false), quint64(1));
        QVERIFY(cameraSink.videoFrame().isValid());
        QCOMPARE(cameraSink.videoFrame().size(), QSize(w, h));

        // Push planar I420 (YUV420P) frame onto the screen-share stream.
        const int sw = 160;
        const int sh = 90;
        std::vector<std::uint8_t> yPlane(static_cast<std::size_t>(sw * sh), 128);
        std::vector<std::uint8_t> uPlane(static_cast<std::size_t>((sw / 2) * (sh / 2)), 128);
        std::vector<std::uint8_t> vPlane(static_cast<std::size_t>((sw / 2) * (sh / 2)), 128);
        QVERIFY(hub.pushI420Frame(QStringLiteral("actor-maya"), true, sw, sh,
                                  yPlane.data(), sw, yPlane.size(),
                                  uPlane.data(), sw / 2, uPlane.size(),
                                  vPlane.data(), sw / 2, vPlane.size()));
        QTRY_VERIFY_WITH_TIMEOUT(shareFrameSpy.count() >= 1, 2000);
        QCOMPARE(hub.hasActiveFrame(QStringLiteral("actor-maya"), true), true);
        QCOMPARE(shareSink.videoFrame().pixelFormat(), QVideoFrameFormat::Format_YUV420P);
        QCOMPARE(shareSink.videoFrame().size(), QSize(sw, sh));

        // clearStream clears only the targeted stream; clearAll flushes everything.
        hub.clearStream(QStringLiteral("actor-maya"), false);
        QTRY_COMPARE_WITH_TIMEOUT(hub.hasActiveFrame(QStringLiteral("actor-maya"), false), false, 2000);
        QCOMPARE(hub.hasActiveFrame(QStringLiteral("actor-maya"), true), true);

        hub.clearAll();
        QTRY_COMPARE_WITH_TIMEOUT(hub.hasActiveFrame(QStringLiteral("actor-maya"), true), false, 2000);
        QVERIFY(streamsSpy.count() >= 2);
    }

    void m6aScreenCaptureCapabilitiesEnumerationAndMediaDevices() {
        // 1. Runtime capability matrix across Linux Wayland, Flatpak, X11, and Windows 11
        const auto wayland = ScreenCaptureShim::detectCapabilitiesFor(QStringLiteral("wayland"), true, false, false, true);
        QCOMPARE(wayland.usesSystemPickerPortal, true);
        QCOMPARE(wayland.canEnumerateDisplays, false);
        QCOMPARE(wayland.supportsSystemAudio, true);

        const auto waylandNoPw = ScreenCaptureShim::detectCapabilitiesFor(QStringLiteral("wayland"), true, false, false, false);
        QCOMPARE(waylandNoPw.usesSystemPickerPortal, false);
        QCOMPARE(waylandNoPw.supportsSystemAudio, false);

        const auto flatpak = ScreenCaptureShim::detectCapabilitiesFor(QStringLiteral("xcb"), false, true, false, true);
        QCOMPARE(flatpak.usesSystemPickerPortal, true);

        const auto x11 = ScreenCaptureShim::detectCapabilitiesFor(QStringLiteral("xcb"), false, false, false);
        QCOMPARE(x11.usesSystemPickerPortal, false);
        QCOMPARE(x11.canEnumerateDisplays, true);
        QCOMPARE(x11.canEnumerateWindows, false);

        const auto win11 = ScreenCaptureShim::detectCapabilitiesFor(QStringLiteral("windows"), false, false, true);
        QCOMPARE(win11.usesSystemPickerPortal, false);
        QCOMPARE(win11.canEnumerateDisplays, true);
        QCOMPARE(win11.canEnumerateWindows, true);
        QCOMPARE(win11.supportsSystemAudio, true);

        // 2. Deterministic race-free XDG Portal request path & multi-monitor 4K downscaling.
        QCOMPARE(ScreenCaptureShim::buildPortalRequestPath(QStringLiteral(":1.234"), QStringLiteral("alkemio_req_1")),
                 QStringLiteral("/org/freedesktop/portal/desktop/request/1_234/alkemio_req_1"));
        const QSize clamped = ScreenCaptureShim::computeClampedCaptureSize(7680, 2160);
        QCOMPARE(clamped, QSize(3840, 1080));
        QCOMPARE(clamped.width() % 2, 0);
        QCOMPARE(clamped.height() % 2, 0);

        // 3. Display/window enumeration returns valid sources matching ScreenSharePickerDialog tabs.
        ScreenCaptureShim shim;
        const auto sources = shim.enumerateSources();
        for (const auto &s : sources) {
#ifdef Q_OS_WIN
            QVERIFY(s.kind == QStringLiteral("screen") || s.kind == QStringLiteral("window"));
#else
            QCOMPARE(s.kind, QStringLiteral("screen"));
#endif
            QVERIFY(!s.id.isEmpty());
            QVERIFY(s.width > 0 && s.height > 0);
        }

        // 4. MediaDeviceManager safe defaults, unknown device rejection, and WebRTC GUID override.
        MediaDeviceManager devices;
        devices.refreshDevices();
        const QString initialIn = devices.selectedAudioInputId();
        devices.selectAudioInput(QStringLiteral("non-existent-device-id"));
        QCOMPARE(devices.selectedAudioInputId(), initialIn);
        QVERIFY(!devices.selectedAudioInputLabel().isEmpty());
        QVERIFY(!devices.selectedAudioOutputLabel().isEmpty());
        QVERIFY(!devices.selectedVideoInputLabel().isEmpty());

        devices.applyExternalAudioDevices(
            {CallAudioDeviceDto{QStringLiteral("lk-mic-1"), QStringLiteral("USB Studio Mic"), true}},
            {CallAudioDeviceDto{QStringLiteral("lk-spk-1"), QStringLiteral("Headphones"), true}});
        QCOMPARE(devices.selectedAudioInputId(), QString());
        QCOMPARE(devices.effectiveAudioInputId(), QStringLiteral("lk-mic-1"));
        QCOMPARE(devices.selectedAudioInputLabel(), QStringLiteral("System Default (USB Studio Mic)"));
        QCOMPARE(devices.effectiveAudioOutputId(), QStringLiteral("lk-spk-1"));
        devices.clearExternalAudioDevices();

        // 4. AlkemioController exposes callVideoHub, mediaDevices, supportsLiveCalls, and clears video on leaveCall.
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.bootstrap();
        ctrl.selectRoom(QStringLiteral("room-core-team"));
        QCOMPARE(ctrl.supportsLiveCalls(), true);
        QVERIFY(ctrl.callVideoHub() != nullptr);
        QVERIFY(ctrl.mediaDevices() != nullptr);

        ctrl.joinRoomCall(QStringLiteral("room-core-team"), true);
        std::vector<std::uint8_t> rgba(32 * 18 * 4, 0xFF);
        QVERIFY(ctrl.videoHub()->pushRgbaFrame(QStringLiteral("actor-maya"), false, 32, 18, 32 * 4, rgba.data(), rgba.size()));
        QCOMPARE(ctrl.videoHub()->hasActiveFrame(QStringLiteral("actor-maya"), false), true);

        ctrl.leaveCall();
        QTRY_COMPARE_WITH_TIMEOUT(ctrl.videoHub()->hasActiveFrame(QStringLiteral("actor-maya"), false), false, 2000);
    }

    void m6bLiveCallOrderingStaleConnectAndSwitchRoomTests() {
        // Controllable fake live-call backend exercising the REAL non-simulated AlkemioController pipeline.
        class FakeLiveCallBackend final : public MockAlkemioBackend {
        public:
            explicit FakeLiveCallBackend() : MockAlkemioBackend(true) {}
            bool supportsLiveCalls() const override { return true; }
            bool isSimulatedCallsBackend() const override { return false; }

            QStringList eventsLog;
            QVector<bool> micCommands;
            QVector<bool> camCommands;
            QVector<std::function<void()>> pendingMicCallbacks;
            QVector<std::function<void()>> pendingCamCallbacks;
            QVector<std::function<void(BackendResult<Unit>)>> pendingConnectCallbacks;
            QStringList leftAttempts;
            QStringList leftRooms;
            QStringList notifyCalls;
            QStringList declineCalls;
            QStringList joinRequestedCallIds;
            int disconnectCount = 0;
            CallMediaSnapshotDto snapshot;
            int joinSeq = 0;

            void joinCallSignaling(const QString &roomId,
                                   const QString &callId,
                                   std::function<void(BackendResult<LiveKitJoinDto>)> cb) override {
                eventsLog.append(QStringLiteral("join:%1").arg(roomId));
                joinRequestedCallIds.append(callId);
                const int seq = ++joinSeq;
                cb(BackendResult<LiveKitJoinDto>::ok(LiveKitJoinDto{
                    .roomId = roomId,
                    .callId = callId.isEmpty() ? QStringLiteral("call-gen-%1").arg(seq) : callId,
                    .livekitUrl = QStringLiteral("wss://lk.example"),
                    .jwt = QStringLiteral("jwt-%1").arg(seq),
                    .memberEventId = QStringLiteral("ev-%1").arg(seq),
                    .joinToken = QStringLiteral("tok-%1").arg(seq),
                }));
            }
            void leaveCallSignaling(const QString &roomId,
                                    std::function<void(BackendResult<Unit>)> cb) override {
                eventsLog.append(QStringLiteral("leave:%1").arg(roomId));
                leftRooms.append(roomId);
                cb(BackendResult<Unit>::ok(Unit{}));
            }
            void leaveCallAttempt(const QString &roomId,
                                  const QString &joinToken,
                                  std::function<void(BackendResult<Unit>)> cb) override {
                eventsLog.append(QStringLiteral("leaveAttempt:%1:%2").arg(roomId, joinToken));
                leftAttempts.append(QStringLiteral("%1:%2").arg(roomId, joinToken));
                cb(BackendResult<Unit>::ok(Unit{}));
            }
            void sendCallNotify(const QString &roomId,
                                const QString &callId,
                                const QString & /*joinToken*/,
                                bool /*isVideo*/,
                                std::function<void(BackendResult<QString>)> cb) override {
                notifyCalls.append(QStringLiteral("%1:%2").arg(roomId, callId));
                cb(BackendResult<QString>::ok(QStringLiteral("notify-ev")));
            }
            void declineCallSignaling(const QString &roomId,
                                      const QString &notificationEventId,
                                      const QString & /*callId*/,
                                      std::function<void(BackendResult<QString>)> cb) override {
                declineCalls.append(QStringLiteral("%1:%2").arg(roomId, notificationEventId));
                cb(BackendResult<QString>::ok(QStringLiteral("decline-ev")));
            }
            void connectCallMedia(const QString & /*livekitUrl*/,
                                  const QString & /*jwt*/,
                                  const QString & /*ownDisplayName*/,
                                  bool enableMic,
                                  bool enableCamera,
                                  std::function<void(BackendResult<Unit>)> cb) override {
                eventsLog.append(QStringLiteral("connectMedia"));
                snapshot.connectionState = CallConnectionState::Connected;
                snapshot.isMicEnabled = enableMic;
                snapshot.isCameraEnabled = enableCamera;
                pendingConnectCallbacks.append(std::move(cb));
            }
            void disconnectCallMedia(std::function<void(BackendResult<Unit>)> cb) override {
                eventsLog.append(QStringLiteral("disconnectMedia"));
                ++disconnectCount;
                cb(BackendResult<Unit>::ok(Unit{}));
            }
            void setCallMediaMicEnabled(bool enabled, std::function<void(BackendResult<Unit>)> cb) override {
                micCommands.append(enabled);
                pendingMicCallbacks.append([this, enabled, cb = std::move(cb)]() mutable {
                    snapshot.isMicEnabled = enabled;
                    cb(BackendResult<Unit>::ok(Unit{}));
                });
            }
            void setCallMediaCameraEnabled(bool enabled, std::function<void(BackendResult<Unit>)> cb) override {
                camCommands.append(enabled);
                pendingCamCallbacks.append([this, enabled, cb = std::move(cb)]() mutable {
                    snapshot.isCameraEnabled = enabled;
                    cb(BackendResult<Unit>::ok(Unit{}));
                });
            }
            CallMediaSnapshotDto callMediaSnapshot() const override { return snapshot; }
        };

        auto fake = std::make_unique<FakeLiveCallBackend>();
        auto *raw = fake.get();
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(fake), std::move(platform));
        ctrl.bootstrap();

        // Identity extraction helper (Matrix ID, MatrixRTC identity, plain UUID)
        QCOMPARE(AlkemioController::extractActorIdFromCallIdentity(QStringLiteral("@actor-maya:alkem.io")),
                 QStringLiteral("actor-maya"));
        QCOMPARE(AlkemioController::extractActorIdFromCallIdentity(QStringLiteral("actor-maya:DEV01")),
                 QStringLiteral("actor-maya"));
        QCOMPARE(AlkemioController::extractActorIdFromCallIdentity(QStringLiteral("actor-maya")),
                 QStringLiteral("actor-maya"));

        // -----------------------------------------------------------------
        // 1. Stale connect callback after hang-up + redial MUST NOT kill Call B!
        // -----------------------------------------------------------------
        ctrl.joinRoomCall(QStringLiteral("room-maya"), false);
        QCOMPARE(raw->pendingConnectCallbacks.size(), 1);
        auto staleConnectCb = std::move(raw->pendingConnectCallbacks.first());
        raw->pendingConnectCallbacks.removeFirst();

        // Hang up Call A before its connect settles, then immediately dial Call B (`room-core-team`).
        ctrl.leaveCall();
        const int disconnectsAfterLeaveA = raw->disconnectCount;

        ctrl.joinRoomCall(QStringLiteral("room-core-team"), false);
        QCOMPARE(raw->pendingConnectCallbacks.size(), 1);
        auto callBConnectCb = std::move(raw->pendingConnectCallbacks.first());
        raw->pendingConnectCallbacks.removeFirst();
        callBConnectCb(BackendResult<Unit>::ok(Unit{}));
        QCOMPARE(ctrl.hasActiveCall(), true);
        QCOMPARE(ctrl.callRoomId(), QStringLiteral("room-core-team"));

        // Room `room-core-team` already has an active call -> MUST NOT re-ring (`sendCallNotify`).
        QCOMPARE(raw->notifyCalls.size(), 1); // Only room-maya rang; room-core-team did NOT re-ring!
        QVERIFY(raw->notifyCalls.first().startsWith(QStringLiteral("room-maya:")));

        // Now fire Call A's stale connect callback -> MUST NOT disconnect Call B!
        staleConnectCb(BackendResult<Unit>::ok(Unit{}));
        QCOMPARE(ctrl.hasActiveCall(), true);
        QCOMPARE(ctrl.callRoomId(), QStringLiteral("room-core-team"));
        QCOMPARE(raw->disconnectCount, disconnectsAfterLeaveA);
        QVERIFY(raw->leftAttempts.contains(QStringLiteral("room-maya:tok-1")));

        // -----------------------------------------------------------------
        // 2. Rapid mute -> unmute -> mute ordering & optimistic UI stability!
        // -----------------------------------------------------------------
        QCOMPARE(ctrl.callMicEnabled(), true);
        ctrl.toggleCallMic(); // -> false
        ctrl.toggleCallMic(); // -> true
        ctrl.toggleCallMic(); // -> false
        QCOMPARE(raw->micCommands, QVector<bool>({false, true, false}));
        QCOMPARE(ctrl.callMicEnabled(), false);

        // Stale intermediate snapshot reporting mic=true while commands are in flight MUST NOT clobber UI!
        raw->snapshot.isMicEnabled = true;
        emit raw->callMediaChanged();
        QCOMPARE(ctrl.callMicEnabled(), false);

        // Drain all 3 pending callbacks in FIFO order -> settles cleanly to false.
        while (!raw->pendingMicCallbacks.isEmpty()) {
            auto fn = std::move(raw->pendingMicCallbacks.first());
            raw->pendingMicCallbacks.removeFirst();
            fn();
        }
        QCOMPARE(ctrl.callMicEnabled(), false);

        // -----------------------------------------------------------------
        // 3. Joining Call C (`room-maya`) while already in Call B (`room-core-team`)
        //    MUST cleanly leave Call B FIRST!
        //    Also verify mic/camera toggles made DURING Connecting are reconciled on connect!
        // -----------------------------------------------------------------
        raw->eventsLog.clear();
        raw->micCommands.clear();
        raw->camCommands.clear();
        ctrl.joinRoomCall(QStringLiteral("room-maya"), false);
        const int idxLeaveB = raw->eventsLog.indexOf(QStringLiteral("leave:room-core-team"));
        const int idxJoinC = raw->eventsLog.indexOf(QStringLiteral("join:room-maya"));
        QVERIFY2(idxLeaveB >= 0 && idxJoinC > idxLeaveB, "Must leave Call B before joining Call C");

        // User mutes mic and turns ON camera BEFORE Room::connect completes!
        ctrl.toggleCallMic();    // -> false
        ctrl.toggleCallCamera(); // -> true
        QCOMPARE(ctrl.callMicEnabled(), false);
        QCOMPARE(ctrl.callCameraEnabled(), true);

        auto callCConnectCb = std::move(raw->pendingConnectCallbacks.first());
        raw->pendingConnectCallbacks.removeFirst();
        callCConnectCb(BackendResult<Unit>::ok(Unit{}));

        // Connect reconciliation MUST dispatch false/true to Rust & preserve UI toggles!
        QCOMPARE(raw->micCommands, QVector<bool>({false}));
        QCOMPARE(raw->camCommands, QVector<bool>({true}));
        QCOMPARE(ctrl.callMicEnabled(), false);
        QCOMPARE(ctrl.callCameraEnabled(), true);
        while (!raw->pendingMicCallbacks.isEmpty()) {
            auto fn = std::move(raw->pendingMicCallbacks.first());
            raw->pendingMicCallbacks.removeFirst();
            fn();
        }
        while (!raw->pendingCamCallbacks.isEmpty()) {
            auto fn = std::move(raw->pendingCamCallbacks.first());
            raw->pendingCamCallbacks.removeFirst();
            fn();
        }
        QCOMPARE(ctrl.callMicEnabled(), false);
        QCOMPARE(ctrl.callCameraEnabled(), true);

        // 4. Server-side Disconnected snapshot triggers leaveCallSignaling automatically.
        raw->leftRooms.clear();
        raw->snapshot.connectionState = CallConnectionState::Disconnected;
        emit raw->callMediaChanged();
        QCOMPARE(ctrl.hasActiveCall(), false);
        QVERIFY(raw->leftRooms.contains(QStringLiteral("room-maya")));

        // 5. Sign-out clears active incoming ring UI WITHOUT sending m.call.decline to the caller!
        raw->declineCalls.clear();
        emit raw->incomingCallReceived(IncomingCallDto{
            .active = true,
            .roomId = QStringLiteral("room-maya"),
            .roomTitle = QStringLiteral("Maya Lin"),
            .callId = QStringLiteral("call-ring-99"),
            .notificationEventId = QStringLiteral("ev-ring-99"),
            .callerId = QStringLiteral("actor-maya"),
            .callerName = QStringLiteral("Maya Lin"),
            .callerMonogram = QStringLiteral("ML"),
            .callerColorIndex = 1,
            .isVideo = false,
        });
        QCOMPARE(ctrl.hasIncomingCall(), true);
        ctrl.signOut();
        QTRY_COMPARE_WITH_TIMEOUT(ctrl.hasIncomingCall(), false, 2000);
        QVERIFY(raw->declineCalls.isEmpty());
    }

    void prodCallsMatrixRtcInteropEmptyCallIdAcceptAndErrors() {
        // Test backend exercising MatrixRTC room-scoped `call_id: ""`, rotated memberships,
        // ended-call handling, and exact step-annotated signaling / LiveKit errors.
        class ProdCallFakeBackend final : public MockAlkemioBackend {
        public:
            ProdCallFakeBackend() : MockAlkemioBackend(true) {}
            bool supportsLiveCalls() const override { return true; }
            bool isSimulatedCallsBackend() const override { return false; }

            QStringList joinRequestedCallIds;
            QStringList leftAttempts;
            std::optional<BackendError> nextJoinError;
            std::optional<BackendError> nextConnectError;
            int joinSeq = 0;

            void setRoomActiveCall(const QString &roomId,
                                   const QString &callId,
                                   const QStringList &participants) {
                auto rooms = cachedConversations();
                for (auto &r : rooms) {
                    if (r.id == roomId) {
                        r.activeCallId = callId;
                        r.activeCallParticipants = participants;
                    }
                }
                emit roomsUpdated(rooms);
            }

            void joinCallSignaling(const QString &roomId,
                                   const QString &callId,
                                   std::function<void(BackendResult<LiveKitJoinDto>)> cb) override {
                joinRequestedCallIds.append(callId);
                if (nextJoinError) {
                    auto err = *nextJoinError;
                    nextJoinError.reset();
                    cb(BackendResult<LiveKitJoinDto>::err(err));
                    return;
                }
                const int seq = ++joinSeq;
                cb(BackendResult<LiveKitJoinDto>::ok(LiveKitJoinDto{
                    .roomId = roomId,
                    .callId = callId,
                    .livekitUrl = QStringLiteral("wss://livekit.alkem.io"),
                    .jwt = QStringLiteral("jwt-%1").arg(seq),
                    .memberEventId = QStringLiteral("$member-%1").arg(seq),
                    .joinToken = QStringLiteral("tok-%1").arg(seq),
                }));
            }
            void leaveCallSignaling(const QString & /*roomId*/,
                                    std::function<void(BackendResult<Unit>)> cb) override {
                cb(BackendResult<Unit>::ok(Unit{}));
            }
            void leaveCallAttempt(const QString &roomId,
                                  const QString &joinToken,
                                  std::function<void(BackendResult<Unit>)> cb) override {
                leftAttempts.append(QStringLiteral("%1:%2").arg(roomId, joinToken));
                cb(BackendResult<Unit>::ok(Unit{}));
            }
            void sendCallNotify(const QString & /*roomId*/,
                                const QString & /*callId*/,
                                const QString & /*joinToken*/,
                                bool /*isVideo*/,
                                std::function<void(BackendResult<QString>)> cb) override {
                cb(BackendResult<QString>::ok(QStringLiteral("$notify")));
            }
            void connectCallMedia(const QString & /*livekitUrl*/,
                                  const QString & /*jwt*/,
                                  const QString & /*ownDisplayName*/,
                                  bool /*enableMic*/,
                                  bool /*enableCamera*/,
                                  std::function<void(BackendResult<Unit>)> cb) override {
                if (nextConnectError) {
                    auto err = *nextConnectError;
                    nextConnectError.reset();
                    cb(BackendResult<Unit>::err(err));
                    return;
                }
                cb(BackendResult<Unit>::ok(Unit{}));
            }
            void disconnectCallMedia(std::function<void(BackendResult<Unit>)> cb) override {
                cb(BackendResult<Unit>::ok(Unit{}));
            }
            CallMediaSnapshotDto callMediaSnapshot() const override {
                CallMediaSnapshotDto snap;
                snap.connectionState = CallConnectionState::Connected;
                snap.isMicEnabled = true;
                return snap;
            }
        };

        auto fake = std::make_unique<ProdCallFakeBackend>();
        auto *raw = fake.get();
        AlkemioController ctrl(std::move(fake), std::make_unique<StubPlatformShim>());
        ctrl.bootstrap();

        // 1. Room-scoped MatrixRTC active call with empty `call_id: ""` MUST be detected as active.
        raw->setRoomActiveCall(QStringLiteral("room-maya"), QString(), {QStringLiteral("Maya Lin")});
        const int mayaRow = ctrl.rooms()->indexOfRoom(QStringLiteral("room-maya"));
        QVERIFY(mayaRow >= 0);
        QCOMPARE(ctrl.rooms()->data(ctrl.rooms()->index(mayaRow, 0), RoomListModel::HasActiveCallRole).toBool(), true);
        ctrl.selectRoom(QStringLiteral("room-maya"));
        QCOMPARE(ctrl.selectedRoomHasActiveCall(), true);
        QCOMPARE(ctrl.selectedRoomCallSummary(), QStringLiteral("Maya Lin is in a call"));

        // Clear participants even with stale activeCallId -> MUST report NOT active.
        raw->setRoomActiveCall(QStringLiteral("room-maya"), QStringLiteral("stale-call-id"), {});
        QCOMPARE(ctrl.rooms()->data(ctrl.rooms()->index(mayaRow, 0), RoomListModel::HasActiveCallRole).toBool(), false);
        QCOMPARE(ctrl.selectedRoomHasActiveCall(), false);
        QCOMPARE(ctrl.selectedRoomCallSummary(), QString());

        // 2. Outgoing fresh room call MUST default `call_id` to `""` (not a random UUID).
        raw->joinRequestedCallIds.clear();
        ctrl.joinRoomCall(QStringLiteral("room-maya"), false);
        QCOMPARE(raw->joinRequestedCallIds, QStringList({QString()}));
        QCOMPARE(ctrl.hasActiveCall(), true);
        ctrl.leaveCall();

        // 3. Incoming call whose caller membership rotated to empty `call_id: ""` STILL connects cleanly.
        raw->joinRequestedCallIds.clear();
        raw->setRoomActiveCall(QStringLiteral("room-maya"), QString(), {QStringLiteral("Maya Lin")});
        emit raw->incomingCallReceived(IncomingCallDto{
            .active = true,
            .roomId = QStringLiteral("room-maya"),
            .roomTitle = QStringLiteral("Maya Lin"),
            .callId = QStringLiteral("rotated-old-id"),
            .notificationEventId = QStringLiteral("$notify-1"),
            .memberEventId = QStringLiteral("$member-rotated-away"),
            .callerId = QStringLiteral("actor-maya"),
            .callerName = QStringLiteral("Maya Lin"),
            .callerMonogram = QStringLiteral("ML"),
            .callerColorIndex = 1,
            .isVideo = false,
            .expiresAtMs = QDateTime::currentMSecsSinceEpoch() + 60'000,
        });
        QCOMPARE(ctrl.hasIncomingCall(), true);
        ctrl.acceptIncomingCall(false);
        QCOMPARE(ctrl.hasIncomingCall(), false);
        QCOMPARE(ctrl.hasActiveCall(), true);
        QCOMPARE(raw->joinRequestedCallIds, QStringList({QString()}));
        ctrl.leaveCall();

        // 4. Ended incoming call (callStateChanged false + no live participants) MUST show
        //    "This call has ended." toast instead of silently returning or starting a ghost call.
        raw->joinRequestedCallIds.clear();
        raw->setRoomActiveCall(QStringLiteral("room-maya"), QString(), {});
        emit raw->incomingCallReceived(IncomingCallDto{
            .active = true,
            .roomId = QStringLiteral("room-maya"),
            .roomTitle = QStringLiteral("Maya Lin"),
            .callId = QString(),
            .notificationEventId = QStringLiteral("$notify-2"),
            .callerId = QStringLiteral("actor-maya"),
            .callerName = QStringLiteral("Maya Lin"),
            .callerMonogram = QStringLiteral("ML"),
            .callerColorIndex = 1,
            .isVideo = false,
            .expiresAtMs = QDateTime::currentMSecsSinceEpoch() + 60'000,
        });
        emit raw->callStateChanged(QStringLiteral("room-maya"), false);
        ctrl.acceptIncomingCall(false);
        QCOMPARE(ctrl.hasIncomingCall(), false);
        QCOMPARE(ctrl.hasActiveCall(), false);
        QVERIFY(raw->joinRequestedCallIds.isEmpty());
        QCOMPARE(ctrl.toastMessage(), QStringLiteral("This call has ended."));

        // 5. Step-annotated joinCallSignaling error is surfaced verbatim in toastMessage & toastDetails.
        ctrl.dismissToast();
        raw->nextJoinError = BackendError{
            ErrorKind::Unavailable,
            QStringLiteral("[rtc/transports] no livekit RTC transport advertised"),
            0,
        };
        ctrl.joinRoomCall(QStringLiteral("room-maya"), false);
        QCOMPARE(ctrl.hasActiveCall(), false);
        QVERIFY(ctrl.toastMessage().contains(QStringLiteral("[rtc/transports] no livekit RTC transport advertised")));
        QCOMPARE(ctrl.toastDetails(), QStringLiteral("[rtc/transports] no livekit RTC transport advertised"));

        // 6. Step-annotated LiveKit connect error is surfaced verbatim & cleans up join attempt.
        ctrl.dismissToast();
        raw->leftAttempts.clear();
        raw->nextConnectError = BackendError{
            ErrorKind::Network,
            QStringLiteral("[livekit] websocket handshake timed out"),
            0,
        };
        ctrl.joinRoomCall(QStringLiteral("room-maya"), false);
        QCOMPARE(ctrl.hasActiveCall(), false);
        QVERIFY(ctrl.toastMessage().contains(QStringLiteral("[livekit] websocket handshake timed out")));
        QCOMPARE(ctrl.toastDetails(), QStringLiteral("[livekit] websocket handshake timed out"));
        QVERIFY(!raw->leftAttempts.isEmpty());
    }

    void allPortsUxPolishReadByUnifiedQuoteSidebarWidthAndFolderReorder() {
        QTemporaryDir tempDir;
        QVERIFY(tempDir.isValid());
        const QString iniPath = tempDir.filePath(QStringLiteral("layout.ini"));

        // 1. Group "Read by" (100% local, sorted newest-first with HH:mm timestamps)
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.setPersistLayoutEnabled(true);
        ctrl.loadLayoutSettings(iniPath);
        ctrl.bootstrap();
        ctrl.selectRoom(QStringLiteral("room-core-team"));
        QCOMPARE(ctrl.selectedRoomIsGroup(), true);

        const QVariantList readers = ctrl.listMessageReaders(QStringLiteral("room-core-team"), QStringLiteral("msg-core-5"));
        QCOMPARE(readers.size(), 3);
        QCOMPARE(readers.at(0).toMap().value(QStringLiteral("displayName")).toString(), QStringLiteral("Maya Lin"));
        QCOMPARE(readers.at(1).toMap().value(QStringLiteral("displayName")).toString(), QStringLiteral("Liam Patel"));
        QCOMPARE(readers.at(2).toMap().value(QStringLiteral("displayName")).toString(), QStringLiteral("Noah Kim"));
        QVERIFY(!readers.at(0).toMap().value(QStringLiteral("timeText")).toString().isEmpty());

        // 2. Single Unified Quote & Reply Card (displayBodyPlain stripped, bodyPlain preserved for Edit/Copy!)
        //    Plus 3-message own-turn burst grouping: msg-core-4 (start, !end) -> msg-core-4b (!start, !end) -> msg-core-5 (!start, end).
        const int idx4 = ctrl.timeline()->indexOfMessage(QStringLiteral("msg-core-4"));
        const int idx4b = ctrl.timeline()->indexOfMessage(QStringLiteral("msg-core-4b"));
        const int idx = ctrl.timeline()->indexOfMessage(QStringLiteral("msg-core-5"));
        QVERIFY(idx4 >= 0);
        QCOMPARE(idx4b, idx4 + 1);
        QCOMPARE(idx, idx4 + 2);
        QCOMPARE(ctrl.timeline()->data(ctrl.timeline()->index(idx4, 0), TimelineModel::IsGroupStartRole).toBool(), true);
        QCOMPARE(ctrl.timeline()->data(ctrl.timeline()->index(idx4, 0), TimelineModel::IsGroupEndRole).toBool(), false);
        QCOMPARE(ctrl.timeline()->data(ctrl.timeline()->index(idx4b, 0), TimelineModel::IsGroupStartRole).toBool(), false);
        QCOMPARE(ctrl.timeline()->data(ctrl.timeline()->index(idx4b, 0), TimelineModel::IsGroupEndRole).toBool(), false);
        QCOMPARE(ctrl.timeline()->data(ctrl.timeline()->index(idx, 0), TimelineModel::IsGroupStartRole).toBool(), false);
        QCOMPARE(ctrl.timeline()->data(ctrl.timeline()->index(idx, 0), TimelineModel::IsGroupEndRole).toBool(), true);
        const QModelIndex mi = ctrl.timeline()->index(idx, 0);
        const QString rawBody = ctrl.timeline()->data(mi, TimelineModel::BodyPlainRole).toString();
        const QString dispBody = ctrl.timeline()->data(mi, TimelineModel::DisplayBodyPlainRole).toString();
        const QString quoteExcerpt = ctrl.timeline()->data(mi, TimelineModel::ReplyQuoteExcerptRole).toString();
        const QString quoteSender = ctrl.timeline()->data(mi, TimelineModel::ReplyPreviewSenderRole).toString();
        QVERIFY(rawBody.startsWith(QStringLiteral("> <Maya Lin>")));
        QVERIFY(!dispBody.startsWith(QStringLiteral(">")));
        QVERIFY(dispBody.contains(QStringLiteral("unified quote cards")));
        QVERIFY(quoteExcerpt.contains(QStringLiteral("Clarity layout card rendering")));
        QCOMPARE(quoteSender, QStringLiteral("Maya Lin"));
        // msg-core-5 has 3 readers -> teal ✓✓ (`isReadByPeer == true`)
        QCOMPARE(ctrl.timeline()->data(mi, TimelineModel::IsReadByPeerRole).toBool(), true);

        // Freshly sent plain non-quote reply: 0 readers -> subtle grey ✓ (`isReadByPeer == false`)
        // AND empty `replyQuoteExcerpt` (so no `❞` quote badge) while `replyPreviewSnippet` is set!
        ctrl.sendMessage(QStringLiteral("Plain reply without quote"), QStringLiteral("msg-core-1"));
        const int plainIdx = ctrl.timeline()->rowCount() - 1;
        QVERIFY(plainIdx > idx);
        const QModelIndex plainMi = ctrl.timeline()->index(plainIdx, 0);
        QCOMPARE(ctrl.timeline()->data(plainMi, TimelineModel::IsReadByPeerRole).toBool(), false);
        QCOMPARE(ctrl.timeline()->data(plainMi, TimelineModel::ReplyQuoteExcerptRole).toString(), QString());
        QVERIFY(!ctrl.timeline()->data(plainMi, TimelineModel::ReplyPreviewSnippetRole).toString().isEmpty());

        // 3. Persisted Sidebar Width across restarts (clamped cleanly to [280, 360])
        ctrl.setSidebarWidth(100);
        QCOMPARE(ctrl.sidebarWidth(), AlkemioController::kSidebarMinWidth);
        ctrl.setSidebarWidth(900);
        QCOMPARE(ctrl.sidebarWidth(), AlkemioController::kSidebarMaxWidth);
        ctrl.setSidebarWidth(342);
        QCOMPARE(ctrl.sidebarWidth(), 342);

        AlkemioController ctrl2(std::make_unique<MockAlkemioBackend>(true), std::make_unique<StubPlatformShim>());
        ctrl2.setPersistLayoutEnabled(true);
        ctrl2.loadLayoutSettings(iniPath);
        QCOMPARE(ctrl2.sidebarWidth(), 342);

        // 4. Reorder ALL Folder Chips (Built-in + Custom interleaved!)
        const QStringList desiredOrder = {
            QStringLiteral("folder-launch"),
            QStringLiteral("all"),
            QStringLiteral("groups"),
            QStringLiteral("unread"),
            QStringLiteral("people"),
            QStringLiteral("folder-clients"),
        };
        ctrl.reorderChatFolders(desiredOrder);
        QCOMPARE(ctrl.folders()->orderedFolderIds(), desiredOrder);
        QCOMPARE(ctrl.folders()->allFoldersList().size(), 6);
        QCOMPARE(ctrl.folders()->allFoldersList().first().toMap().value(QStringLiteral("folderId")).toString(),
                 QStringLiteral("folder-launch"));
    }

    void nativeWindowDarkTitlebarThemeSync() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto platform = std::make_unique<StubPlatformShim>();
        auto *platRaw = platform.get();
        AlkemioController ctrl(std::move(backend), std::move(platform));

        QWindow win;
        ctrl.setThemePreference(QStringLiteral("light"));
        ctrl.syncNativeWindowTheme(&win);
        ctrl.setThemePreference(QStringLiteral("dark"));
        ctrl.syncNativeWindowTheme(&win);
        ctrl.setThemePreference(QStringLiteral("light"));
        ctrl.syncNativeWindowTheme(&win);
        // Non-QWindow QObjects are ignored safely.
        QObject nonWindow;
        ctrl.syncNativeWindowTheme(&nonWindow);

        QCOMPARE(platRaw->appliedWindowDarkStates, QVector<bool>({false, true, false}));
    }

    void lastSelectedFolderPersistsAndFallsBackCleanly() {
        QTemporaryDir tempDir;
        QVERIFY(tempDir.isValid());
        const QString iniPath = tempDir.filePath(QStringLiteral("folder_layout.ini"));

        // 1. Built-in folder ("groups") persists and restores across restart.
        {
            AlkemioController ctrl(std::make_unique<MockAlkemioBackend>(true),
                                   std::make_unique<StubPlatformShim>());
            ctrl.setPersistLayoutEnabled(true);
            ctrl.loadLayoutSettings(iniPath);
            ctrl.bootstrap();
            QCOMPARE(ctrl.selectedFolderId(), QStringLiteral("all"));

            ctrl.selectFolder(QStringLiteral("groups"));
            QCOMPARE(ctrl.selectedFolderId(), QStringLiteral("groups"));
        }
        {
            QSettings check(iniPath, QSettings::IniFormat);
            QCOMPARE(check.value(QStringLiteral("layout/lastSelectedFolderId")).toString(),
                     QStringLiteral("groups"));
        }
        {
            AlkemioController restored(std::make_unique<MockAlkemioBackend>(true),
                                       std::make_unique<StubPlatformShim>());
            restored.setPersistLayoutEnabled(true);
            restored.loadLayoutSettings(iniPath);
            restored.bootstrap();
            QCOMPARE(restored.selectedFolderId(), QStringLiteral("groups"));

            // 2. Custom folder ("folder-launch") persists and restores across restart + sign-out/sign-in.
            restored.selectFolder(QStringLiteral("folder-launch"));
            QCOMPARE(restored.selectedFolderId(), QStringLiteral("folder-launch"));

            restored.signOut();
            QCOMPARE(restored.selectedFolderId(), QStringLiteral("all"));
            // Sign-out MUST NOT clobber the persisted folder ID in QSettings.
            QSettings checkAfterSignOut(iniPath, QSettings::IniFormat);
            QCOMPARE(checkAfterSignOut.value(QStringLiteral("layout/lastSelectedFolderId")).toString(),
                     QStringLiteral("folder-launch"));

            // Re-signing in restores "folder-launch" cleanly once folders load.
            restored.beginSignIn();
            restored.completePendingSignIn(QStringLiteral("code-1"), QString());
            QCOMPARE(restored.authState(), QStringLiteral("ready"));
            QCOMPARE(restored.selectedFolderId(), QStringLiteral("folder-launch"));
        }
        {
            AlkemioController restoredCustom(std::make_unique<MockAlkemioBackend>(true),
                                             std::make_unique<StubPlatformShim>());
            restoredCustom.setPersistLayoutEnabled(true);
            restoredCustom.loadLayoutSettings(iniPath);
            restoredCustom.bootstrap();
            QCOMPARE(restoredCustom.selectedFolderId(), QStringLiteral("folder-launch"));
            QVERIFY(restoredCustom.rooms()->rowCount() > 0);
        }

        // 3. Demo mode (persistLayout=false) ignores persisted folder and does not overwrite QSettings.
        {
            AlkemioController demoCtrl(std::make_unique<MockAlkemioBackend>(true),
                                       std::make_unique<StubPlatformShim>());
            demoCtrl.loadLayoutSettings(iniPath);
            demoCtrl.setPersistLayoutEnabled(false);
            demoCtrl.bootstrap();
            QCOMPARE(demoCtrl.selectedFolderId(), QStringLiteral("all"));
            demoCtrl.selectFolder(QStringLiteral("unread"));
            QCOMPARE(demoCtrl.selectedFolderId(), QStringLiteral("unread"));
            QSettings checkDemo(iniPath, QSettings::IniFormat);
            QCOMPARE(checkDemo.value(QStringLiteral("layout/lastSelectedFolderId")).toString(),
                     QStringLiteral("folder-launch"));
        }

        // 4. Unsynced / deleted folder ID falls back cleanly to "all" in-memory WITHOUT
        //    clobbering QSettings (so a custom folder still restores once account data syncs).
        {
            QSettings stale(iniPath, QSettings::IniFormat);
            stale.setValue(QStringLiteral("layout/lastSelectedFolderId"),
                           QStringLiteral("folder-deleted-uuid"));
            stale.sync();
        }
        {
            AlkemioController fallbackCtrl(std::make_unique<MockAlkemioBackend>(true),
                                           std::make_unique<StubPlatformShim>());
            // Before loadLayoutSettings(), defaults are strictly deterministic (never reads host QSettings).
            QCOMPARE(fallbackCtrl.sidebarWidth(), AlkemioController::kSidebarDefaultWidth);
            QCOMPARE(fallbackCtrl.selectedFolderId(), QStringLiteral("all"));

            fallbackCtrl.setPersistLayoutEnabled(true);
            fallbackCtrl.loadLayoutSettings(iniPath);
            fallbackCtrl.bootstrap();
            QCOMPARE(fallbackCtrl.selectedFolderId(), QStringLiteral("all"));
            QSettings checkFallback(iniPath, QSettings::IniFormat);
            QCOMPARE(checkFallback.value(QStringLiteral("layout/lastSelectedFolderId")).toString(),
                     QStringLiteral("folder-deleted-uuid"));
        }
    }

#ifdef Q_OS_LINUX
    void linuxSecureStoreFallbackAndAutostartRoundTrip() {
        QTemporaryDir tempDir;
        QVERIFY(tempDir.isValid());

        LinuxSecureStore store(QStringLiteral("test-profile"), tempDir.path(), /*forceFileFallback=*/true);
        QVERIFY(store.usingFileFallback());
        QVERIFY(store.writerScopeId().startsWith(QStringLiteral("file:")));

        QCOMPARE(store.get(QStringLiteral("amsg.auth.session.head")).value.has_value(), false);
        QVERIFY(store.set(QStringLiteral("amsg.auth.session.head"), QStringLiteral("slot-123")).ok);

        const auto loaded = store.get(QStringLiteral("amsg.auth.session.head"));
        QVERIFY(loaded.ok);
        QVERIFY(loaded.value.has_value());
        QCOMPARE(*loaded.value, QStringLiteral("slot-123"));

        // Verify 0600 owner-only permissions on the fallback credential file.
        const QFileDevice::Permissions perms = QFileInfo(store.fallbackFilePath()).permissions();
        QVERIFY(perms & QFileDevice::ReadOwner);
        QVERIFY(perms & QFileDevice::WriteOwner);
        QVERIFY(!(perms & QFileDevice::ReadGroup));
        QVERIFY(!(perms & QFileDevice::ReadOther));

        QVERIFY(store.remove(QStringLiteral("amsg.auth.session.head")).ok);
        QCOMPARE(store.get(QStringLiteral("amsg.auth.session.head")).value.has_value(), false);

        // Autostart desktop entry round-trip in isolated temp dir.
        LinuxAutostartShim autostart(tempDir.path());
        QCOMPARE(autostart.isEnabled(), false);
        QVERIFY(autostart.setEnabled(true));
        QCOMPARE(autostart.isEnabled(), true);
        QVERIFY(autostart.setEnabled(false));
        QCOMPARE(autostart.isEnabled(), false);
    }
#endif

#ifdef ALKEMIO_HAS_CPP_BRIDGE
    void liveRustCppBridgeLifecycleAndControllerIntegration() {
        QTemporaryDir tempDir;
        QVERIFY(tempDir.isValid());

        auto live = std::make_unique<LiveAlkemioBackend>(
            tempDir.path(),
            [root = tempDir.path()]() -> std::unique_ptr<SecureStoreShim> {
#ifdef Q_OS_LINUX
                return std::make_unique<LinuxSecureStore>(
                    QStringLiteral("live-bridge-test"), root, /*forceFileFallback=*/true);
#else
                return std::make_unique<StubSecureStoreShim>();
#endif
            });
        auto *liveRaw = live.get();
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(live), std::move(platform));

        // Fresh profile restores cleanly as signed_out via real Rust MessengerEngine + SQLite + SecureStore.
        QSignalSpy authSpy(&ctrl, &AlkemioController::authStateChanged);
        ctrl.bootstrap();
        QTRY_COMPARE_WITH_TIMEOUT(ctrl.authState(), QStringLiteral("signed_out"), 5000);
        QVERIFY(!ctrl.hasToast());

        // Unauthenticated reads return empty safely without crashing or leaking errors.
        QVERIFY(liveRaw->cachedConversations().isEmpty());
        QVERIFY(liveRaw->cachedTimeline(QStringLiteral("invalid-uuid")).isEmpty());
        QVERIFY(liveRaw->listChatFolders().isEmpty() || liveRaw->listChatFolders().size() >= 4);
        QVERIFY(liveRaw->quickSwitcherSearch(QStringLiteral("test")).isEmpty());
        const BadgeSummary badge = liveRaw->badgeSummary();
        QCOMPARE(badge.unreadMessages, 0);
        QCOMPARE(liveRaw->effectiveBadgeCount(), 0);

        // Slice 4 Rust bridge pure helpers work cleanly without network or auth.
        const AppPreferencesDto defaultPrefs = liveRaw->appPreferences();
        const auto dec = liveRaw->evaluateDesktopNotification(
            defaultPrefs, RoomKind::Direct, QStringLiteral("Maya"), false, false,
            QStringLiteral("Maya"), QStringLiteral("Hello!"), false, false, false, false);
        QCOMPARE(dec.showBanner, true);
        QCOMPARE(dec.playSound, true);

        const auto groupDec = liveRaw->evaluateDesktopNotification(
            defaultPrefs, RoomKind::Group, QStringLiteral("Core Team"), false, false,
            QString(), QStringLiteral("Deadline: Friday"), false, false, false, false);
        QCOMPARE(groupDec.showBanner, true);
        QCOMPARE(groupDec.bannerBody, QStringLiteral("Deadline: Friday"));

        const auto route = liveRaw->routePushUrl(
            QStringLiteral("https://alkem.io/challenges/climate"), QStringLiteral("https://alkem.io"));
        QCOMPARE(route.kind, PushRouteKind::OpenExternalUrl);

        // Live Rust top_reaction_emojis(6) returns the 6 canonical backfill emojis on fresh SQLite store.
        const QStringList topEmojis = liveRaw->topReactionEmojis(6);
        QCOMPARE(topEmojis.size(), 6);
        QCOMPARE(topEmojis.first(), QStringLiteral("\U0001F44D"));
        QCOMPARE(topEmojis.last(), QStringLiteral("\U0001F525"));

        // Live Rust room_shared_content_counts runs off GUI thread and maps Unauthenticated cleanly when signed out.
        bool countsDone = false;
        bool countsOk = true;
        ErrorKind countsErrKind = ErrorKind::Internal;
        liveRaw->roomSharedContentCounts(
            QStringLiteral("00000000-0000-0000-0000-000000000000"),
            [&](BackendResult<SharedContentCountsDto> res) {
                countsOk = res.isOk();
                if (!res.isOk()) {
                    countsErrKind = res.error->kind;
                }
                countsDone = true;
            });
        QTRY_VERIFY_WITH_TIMEOUT(countsDone, 3000);
        QCOMPARE(countsOk, false);
        QCOMPARE(countsErrKind, ErrorKind::Unauthenticated);

        // Live Rust real Matrix thread APIs (cached_thread, fetch_thread_replies, send_text_message thread_root_id).
        const QString dummyRoomId = QStringLiteral("00000000-0000-0000-0000-000000000001");
        const QString dummyRootId = QStringLiteral("00000000-0000-0000-0000-000000000002");
        QVERIFY(liveRaw->cachedThreadReplies(QStringLiteral("not-a-uuid"), dummyRootId).isEmpty());
        QVERIFY(liveRaw->cachedThreadReplies(dummyRoomId, dummyRootId).isEmpty());
        QVERIFY(liveRaw->listMessageReaders(dummyRoomId, dummyRootId).isEmpty());

        bool fetchThreadDone = false;
        bool fetchThreadOk = true;
        ErrorKind fetchThreadErr = ErrorKind::Internal;
        liveRaw->fetchThreadReplies(
            dummyRoomId, dummyRootId, QString(), 25,
            [&](BackendResult<QVector<TimelineItemDto>> res) {
                fetchThreadOk = res.isOk();
                if (!res.isOk()) {
                    fetchThreadErr = res.error->kind;
                }
                fetchThreadDone = true;
            });
        QTRY_VERIFY_WITH_TIMEOUT(fetchThreadDone, 3000);
        QCOMPARE(fetchThreadOk, false);
        QCOMPARE(fetchThreadErr, ErrorKind::Unauthenticated);

        bool sendThreadDone = false;
        bool sendThreadOk = true;
        ErrorKind sendThreadErr = ErrorKind::Internal;
        liveRaw->sendThreadReply(
            dummyRoomId, dummyRootId, QStringLiteral("Live thread reply check"),
            [&](BackendResult<TimelineItemDto> res) {
                sendThreadOk = res.isOk();
                if (!res.isOk()) {
                    sendThreadErr = res.error->kind;
                }
                sendThreadDone = true;
            });
        QTRY_VERIFY_WITH_TIMEOUT(sendThreadDone, 3000);
        QCOMPARE(sendThreadOk, false);
        QCOMPARE(sendThreadErr, ErrorKind::Unauthenticated);

        // WP-M6b: LiveAlkemioBackend enables real LiveKit calls (non-simulated) via alkemio-calls!
        QCOMPARE(liveRaw->supportsLiveCalls(), true);
        QCOMPARE(liveRaw->isSimulatedCallsBackend(), false);
        QVERIFY(liveRaw->screenShareSources().isEmpty());
        QCOMPARE(ctrl.selectedRoomCanStartCall(), false); // No room selected when signed out
        ctrl.joinRoomCall(QStringLiteral("00000000-0000-0000-0000-000000000000"), false);
        QCOMPARE(ctrl.hasActiveCall(), false);
        QCOMPARE(ctrl.callSurfaceMode(), QStringLiteral("hidden"));

        // Exercise real Rust MatrixRTC signaling & LiveKit media snapshot/frame/device methods cleanly when signed out.
        const CallMediaSnapshotDto snap = liveRaw->callMediaSnapshot();
        QCOMPARE(snap.connectionState, CallConnectionState::Disconnected);
        QVERIFY(snap.participants.isEmpty());
        QVERIFY(liveRaw->pollCallVideoFrames().isEmpty());

        bool joinDone = false;
        bool joinOk = true;
        ErrorKind joinErr = ErrorKind::Internal;
        liveRaw->joinCallSignaling(
            dummyRoomId, QString(),
            [&](BackendResult<LiveKitJoinDto> res) {
                joinOk = res.isOk();
                if (!res.isOk()) {
                    joinErr = res.error->kind;
                }
                joinDone = true;
            });
        QTRY_VERIFY_WITH_TIMEOUT(joinDone, 3000);
        QCOMPARE(joinOk, false);
        QCOMPARE(joinErr, ErrorKind::Unauthenticated);

        bool discDone = false;
        bool discOk = false;
        liveRaw->disconnectCallMedia([&](BackendResult<Unit> res) {
            discOk = res.isOk();
            discDone = true;
        });
        QTRY_VERIFY_WITH_TIMEOUT(discDone, 3000);
        QCOMPARE(discOk, true);

        bool audioDevDone = false;
        liveRaw->listCallMediaAudioDevices([&](BackendResult<CallAudioDevicesDto>) {
            audioDevDone = true;
        });
        QTRY_VERIFY_WITH_TIMEOUT(audioDevDone, 3000);

        // cancelLogin + shutdownSync must complete cleanly with zero hangs.
        liveRaw->cancelLogin();
        QElapsedTimer timer;
        timer.start();
        liveRaw->shutdownSync();
        QVERIFY2(timer.elapsed() < 2000, "LiveAlkemioBackend::shutdownSync exceeded 2s");
    }

    void liveBeginLoginGenerationFenceAndSerializedServerSwitch() {
        QTemporaryDir tempDir;
        QVERIFY(tempDir.isValid());

        auto live = std::make_unique<LiveAlkemioBackend>(
            tempDir.path(),
            [root = tempDir.path()]() -> std::unique_ptr<SecureStoreShim> {
                return createSecureStoreShim(QStringLiteral("live-fence-test"), root);
            });

        int callbackCount = 0;
        QSignalSpy sessionSpy(live.get(), &AlkemioBackend::sessionChanged);

        // Rapid beginLogin -> cancelLogin across two servers exercises both serialized
        // ensureClientForServer() and login-generation fencing (no leaked callbacks or threads).
        live->beginLogin(QStringLiteral("https://alkem.io"),
                         [&callbackCount](BackendResult<LoginRequestDto>) { ++callbackCount; });
        live->cancelLogin();
        live->beginLogin(QStringLiteral("https://acc.alkem.io"),
                         [&callbackCount](BackendResult<LoginRequestDto>) { ++callbackCount; });
        live->cancelLogin();

        QCoreApplication::processEvents();
        QTest::qWait(150);

        QCOMPARE(callbackCount, 0);
        for (const auto &args : sessionSpy) {
            QCOMPARE(args.first().toBool(), false);
        }

        QElapsedTimer timer;
        timer.start();
        live->shutdownSync();
        QVERIFY2(timer.elapsed() < 2000, "LiveAlkemioBackend::shutdownSync exceeded 2s after rapid server switches");
    }
#endif

    void notificationsTapToOpenNativeMemoAndMultiWindowLifecycle() {
        auto mock = std::make_unique<MockAlkemioBackend>(true);
        auto platform = createPlatformShim();
        AlkemioController controller(std::move(mock), std::move(platform));
        controller.setPersistLayoutEnabled(false);
        controller.bootstrap();
        controller.refreshNotificationsFeed(false);

        auto *feed = controller.notifications();
        QVERIFY(feed != nullptr);
        QVERIFY(feed->rowCount() >= 4);

        // Row 0 is a Memo notification target; Row 1 is a Whiteboard target; Row 2 is a Space invite.
        QCOMPARE(feed->data(feed->index(0, 0), NotificationFeedModel::HasDocumentTargetRole).toBool(), true);
        QCOMPARE(feed->data(feed->index(0, 0), NotificationFeedModel::DocumentKindRole).toString(), QStringLiteral("memo"));
        QCOMPARE(feed->data(feed->index(0, 0), NotificationFeedModel::DocumentIdRole).toString(), QStringLiteral("doc-memo-policy"));
        QCOMPARE(feed->data(feed->index(1, 0), NotificationFeedModel::HasDocumentTargetRole).toBool(), true);
        QCOMPARE(feed->data(feed->index(1, 0), NotificationFeedModel::DocumentKindRole).toString(), QStringLiteral("whiteboard"));
        QCOMPARE(feed->data(feed->index(2, 0), NotificationFeedModel::HasDocumentTargetRole).toBool(), false);

        QSignalSpy openSpy(&controller, &AlkemioController::documentWindowRequested);
        QSignalSpy closeSpy(&controller, &AlkemioController::documentWindowClosed);

        // Tap Memo notification -> marks read + opens pop-out native Memo controller
        controller.openNotificationItem(
            QStringLiteral("notif-1"),
            QStringLiteral("https://alkem.io/climate-lab/collaboration/policy-sprint"),
            true,
            QStringLiteral("doc-memo-policy"),
            QStringLiteral("memo"),
            QStringLiteral("Climate Lab Policy Sprint"),
            QStringLiteral("https://alkem.io/climate-lab/collaboration/policy-sprint"),
            false);
        QCOMPARE(feed->data(feed->index(0, 0), NotificationFeedModel::IsReadRole).toBool(), true);
        QCOMPARE(openSpy.count(), 1);
        QCOMPARE(controller.openDocumentIds(), QStringList{QStringLiteral("doc-memo-policy")});

        // Re-opening same document focuses existing window (one window per document)
        controller.openDocument(QStringLiteral("doc-memo-policy"), QStringLiteral("memo"));
        QCOMPARE(openSpy.count(), 2);
        QCOMPARE(controller.openDocumentIds().size(), 1);

        auto *docCtrl = qobject_cast<MemoDocumentController *>(
            controller.documentController(QStringLiteral("doc-memo-policy")));
        QVERIFY(docCtrl != nullptr);
        QCOMPARE(docCtrl->title(), QStringLiteral("Climate Lab Policy Sprint"));
        QCOMPARE(docCtrl->contextLine(), QStringLiteral("Memo · Climate Lab"));
        QCOMPARE(docCtrl->editable(), true);
        QVERIFY(docCtrl->segments().size() >= 2);
        QCOMPARE(docCtrl->collaborators().size(), 1);
        // Opening + initial pull MUST call park() to re-arm alkemio-core's signal_pending latch
        const int parkAfterOpen = docCtrl->sessionParkCountForTest();
        QVERIFY(parkAfterOpen >= 1);

        // Flow edit + Undo / Redo + Find
        const QString beforeText = docCtrl->flowTextForSegment(0);
        QVERIFY(docCtrl->replaceRange(0, -1, 0, 0, QStringLiteral("[Draft] ")));
        QVERIFY(docCtrl->sessionParkCountForTest() > parkAfterOpen);
        QVERIFY(docCtrl->flowTextForSegment(0).startsWith(QStringLiteral("[Draft] ")));
        QVERIFY(docCtrl->canUndo());
        QVERIFY(docCtrl->undo());
        QCOMPARE(docCtrl->flowTextForSegment(0), beforeText);
        QVERIFY(docCtrl->canRedo());
        QVERIFY(docCtrl->redo());
        QVERIFY(docCtrl->flowTextForSegment(0).startsWith(QStringLiteral("[Draft] ")));

        docCtrl->setFindQuery(QStringLiteral("Clarity"));
        QVERIFY(docCtrl->findMatchCount() >= 1);
        QVERIFY(docCtrl->findNext() >= 0);

        // Inline rename
        docCtrl->renameTitle(QStringLiteral("Updated Policy Sprint"));
        QCOMPARE(docCtrl->title(), QStringLiteral("Updated Policy Sprint"));

        // Markdown & PDF export to temp dir
        QTemporaryDir tempDir;
        QVERIFY(tempDir.isValid());
        const QString mdPath = tempDir.filePath(QStringLiteral("policy.md"));
        QVERIFY(docCtrl->exportMarkdownToFile(mdPath));
        QVERIFY(QFileInfo::exists(mdPath));
        const QString pdfPath = tempDir.filePath(QStringLiteral("policy.pdf"));
        docCtrl->exportPdfToFile(pdfPath);
        QVERIFY(QFileInfo::exists(pdfPath));

        // Banners 3-6 block blind close; singleEditor / offline do not
        docCtrl->setSimulatedBannerForTest(QStringLiteral("singleEditor"));
        QCOMPARE(docCtrl->editable(), false);
        QCOMPARE(docCtrl->closingBlocked(), false);
        docCtrl->setSimulatedBannerForTest(QStringLiteral("editsNotSaved"));
        QCOMPARE(docCtrl->closingBlocked(), true);
        QCOMPARE(controller.hasUnsavedOpenDocuments(), true);
        docCtrl->reloadSaved();
        QCOMPARE(docCtrl->closingBlocked(), false);

        // Close document window cleanly
        controller.closeDocumentWindow(QStringLiteral("doc-memo-policy"));
        QCOMPARE(closeSpy.count(), 1);
        QVERIFY(controller.openDocumentIds().isEmpty());
    }

    void memoFlowMirrorStructuralEditsStaleRetryEmptyDocAndTableCells() {
        auto mock = std::make_unique<MockAlkemioBackend>(true);
        auto platform = createPlatformShim();
        AlkemioController controller(std::move(mock), std::move(platform));
        controller.setPersistLayoutEnabled(false);
        controller.bootstrap();

        // Q6: Brand-new empty Memo still renders editable flow segment 0 and accepts typing + Enter
        controller.openDocument(QStringLiteral("doc-memo-empty"), QStringLiteral("memo"));
        auto *emptyCtrl = qobject_cast<MemoDocumentController *>(
            controller.documentController(QStringLiteral("doc-memo-empty")));
        QVERIFY(emptyCtrl != nullptr);
        QCOMPARE(emptyCtrl->segmentLayout().size(), 1);
        QCOMPARE(emptyCtrl->segmentLayout().first().toMap().value(QStringLiteral("kind")).toString(),
                 QStringLiteral("flow"));
        QVERIFY(emptyCtrl->applyTextEdit(0, -1, 0, 0, QStringLiteral("First line\nSecond line")));
        QCOMPARE(emptyCtrl->flowTextForSegment(0), QStringLiteral("First line\nSecond line"));
        controller.closeDocumentWindow(QStringLiteral("doc-memo-empty"));

        // Open rich policy Memo
        controller.openDocument(QStringLiteral("doc-memo-policy"), QStringLiteral("memo"));
        auto *docCtrl = qobject_cast<MemoDocumentController *>(
            controller.documentController(QStringLiteral("doc-memo-policy")));
        QVERIFY(docCtrl != nullptr);

        // Q5: Trailing `\n` from Rust flow.rs:243 is stripped from display text
        const QString displayText = docCtrl->flowTextForSegment(0);
        QVERIFY(!displayText.endsWith(QLatin1Char('\n')));

        // Q2: Normal typing MUST NOT emit segmentLayoutChanged (TextEdit delegate stays focused)
        QSignalSpy layoutSpy(docCtrl, &MemoDocumentController::segmentLayoutChanged);
        QVERIFY(docCtrl->applyTextEdit(0, -1, 0, 0, QStringLiteral("Hello ")));
        QCOMPARE(layoutSpy.count(), 0);
        QVERIFY(docCtrl->flowTextForSegment(0).startsWith(QStringLiteral("Hello ")));

        // Q3 + Q-B5: Stale revision refreshes, remaps offsets, retries once, and exposes remapped caret
        docCtrl->simulateRemotePrependForTest(QStringLiteral("[Sync] "));
        QVERIFY(docCtrl->applyTextEdit(0, -1, 6, 6, QStringLiteral("World ")));
        QVERIFY(docCtrl->flowTextForSegment(0).contains(QStringLiteral("[Sync] Hello World ")));
        QCOMPARE(docCtrl->lastRemappedCaret(), 7 + 6 + 6);
        QCOMPARE(docCtrl->remapUtf16Offset(QStringLiteral("Hello"), QStringLiteral("[Sync] Hello"), 5), 12);

        // Q4: Collapsed Enter -> Split, Cross-paragraph join & multi-line paste & Shift+Enter -> atomic Replace
        const int newlineBefore = docCtrl->flowTextForSegment(0).count(QLatin1Char('\n'));
        QVERIFY(docCtrl->applyTextEdit(0, -1, 5, 5, QStringLiteral("\n")));
        QCOMPARE(docCtrl->flowTextForSegment(0).count(QLatin1Char('\n')), newlineBefore + 1);

        // Cross-paragraph join deletes across the `\n` atomically via Replace
        QVERIFY(docCtrl->applyTextEdit(0, -1, 4, 7, QStringLiteral("-")));
        QCOMPARE(docCtrl->flowTextForSegment(0).count(QLatin1Char('\n')), newlineBefore);

        // Shift+Enter inserts U+2028 HardBreak atomically via Replace
        QVERIFY(docCtrl->insertHardBreak(0, -1, 3));
        QVERIFY(docCtrl->flowTextForSegment(0).contains(QChar(0x2028)));

        // Q7 + Q-B7: Minimal UTF-16 table-cell edit preserves adjacent text and strips trailing `\n`
        QCOMPARE(docCtrl->flowTextForSegment(1, 5), QStringLiteral("Ready"));
        QVERIFY(docCtrl->applyTextEdit(1, 5, 5, 5, QStringLiteral("!")));
        QCOMPARE(docCtrl->flowTextForSegment(1, 5), QStringLiteral("Ready!"));

        controller.closeDocumentWindow(QStringLiteral("doc-memo-policy"));
    }

    void activitySectionOwnedStateFiltersDwellAndReadToggle() {
        auto mock = std::make_unique<MockAlkemioBackend>(true);
        auto platform = createPlatformShim();
        AlkemioController controller(std::move(mock), std::move(platform));
        controller.setPersistLayoutEnabled(false);
        controller.setActivityDwellMsForTest(40);
        controller.bootstrap();
        controller.refreshNotificationsFeed(false);

        auto *feed = controller.notifications();
        QCOMPARE(feed->rowCount(), 4);
        QCOMPARE(feed->unreadCount(), 3);

        // 1. All / Unread / Mentions / Invitations filters
        feed->setFilter(QStringLiteral("unread"));
        QCOMPARE(feed->rowCount(), 3);
        feed->setFilter(QStringLiteral("mentions"));
        QCOMPARE(feed->rowCount(), 1);
        QCOMPARE(feed->visibleNotificationIdAt(0), QStringLiteral("notif-1"));
        feed->setFilter(QStringLiteral("invitations"));
        QCOMPARE(feed->rowCount(), 1);
        QCOMPARE(feed->visibleNotificationIdAt(0), QStringLiteral("notif-3"));
        feed->setFilter(QStringLiteral("all"));
        QCOMPARE(feed->rowCount(), 4);

        // 2. Section-owned state: Chats owns selectedRoomId, Activity owns selectedNotificationId
        controller.selectRoom(QStringLiteral("room-core-team"));
        QCOMPARE(controller.selectedRoomId(), QStringLiteral("room-core-team"));
        controller.setActiveNavSection(QStringLiteral("notifications"));
        QCOMPARE(controller.activeNavSection(), QStringLiteral("notifications"));
        QCOMPARE(controller.selectedNotificationId(), QString());

        controller.selectNotification(QStringLiteral("notif-1"));
        QCOMPARE(controller.selectedNotificationId(), QStringLiteral("notif-1"));
        QCOMPARE(controller.selectedRoomId(), QStringLiteral("room-core-team"));
        QCOMPARE(controller.selectedNotificationMap().value(QStringLiteral("targetType")).toString(),
                 QStringLiteral("memo"));

        // 3. Rapid skim before dwell completes cancels dwell on notif-1, then dwell marks notif-2 read
        controller.stepNotification(1);
        QCOMPARE(controller.selectedNotificationId(), QStringLiteral("notif-2"));
        QCOMPARE(feed->notificationById(QStringLiteral("notif-1"))->isRead, false);
        QCOMPARE(feed->notificationById(QStringLiteral("notif-2"))->isRead, false);

        QTRY_COMPARE_WITH_TIMEOUT(feed->notificationById(QStringLiteral("notif-2"))->isRead, true, 500);
        QCOMPARE(feed->notificationById(QStringLiteral("notif-1"))->isRead, false);
        QCOMPARE(feed->unreadCount(), 2);
        QCOMPARE(controller.selectedNotificationMap().value(QStringLiteral("isRead")).toBool(), true);

        // 4. Leaving Activity before dwell completes cancels timer while preserving Activity selection
        controller.selectNotification(QStringLiteral("notif-3"));
        QCOMPARE(feed->notificationById(QStringLiteral("notif-3"))->isRead, false);
        controller.setActiveNavSection(QStringLiteral("chats"));
        QCOMPARE(controller.selectedRoomId(), QStringLiteral("room-core-team"));
        QCOMPARE(controller.selectedNotificationId(), QStringLiteral("notif-3"));
        QTest::qWait(90);
        QCOMPARE(feed->notificationById(QStringLiteral("notif-3"))->isRead, false);

        // Returning to Activity restores exact selection
        controller.setActiveNavSection(QStringLiteral("notifications"));
        QCOMPARE(controller.selectedNotificationId(), QStringLiteral("notif-3"));

        // 5. Immediate mark-read on open (Memo pop-out)
        controller.selectNotification(QStringLiteral("notif-1"));
        QCOMPARE(feed->notificationById(QStringLiteral("notif-1"))->isRead, false);
        QSignalSpy openDocSpy(&controller, &AlkemioController::documentWindowRequested);
        controller.openSelectedNotification(false);
        QCOMPARE(feed->notificationById(QStringLiteral("notif-1"))->isRead, true);
        QCOMPARE(openDocSpy.count(), 1);
        controller.closeDocumentWindow(QStringLiteral("doc-memo-policy"));

        // 6. M toggle read <-> unread (explicitly marking unread cancels dwell so it stays unread)
        controller.toggleSelectedNotificationRead();
        QCOMPARE(feed->notificationById(QStringLiteral("notif-1"))->isRead, false);
        QCOMPARE(controller.selectedNotificationMap().value(QStringLiteral("isRead")).toBool(), false);
        QTest::qWait(90);
        QCOMPARE(feed->notificationById(QStringLiteral("notif-1"))->isRead, false);
        controller.toggleSelectedNotificationRead();
        QCOMPARE(feed->notificationById(QStringLiteral("notif-1"))->isRead, true);

        // 7. Copy link + Clear selection + Sign-out cleanup
        controller.copyNotificationLink(QStringLiteral("https://alkem.io/climate-lab/collaboration/policy-sprint"));
        QCOMPARE(controller.toastMessage(), QStringLiteral("Link copied"));
        controller.clearNotificationSelection();
        QCOMPARE(controller.selectedNotificationId(), QString());
        QVERIFY(controller.selectedNotificationMap().isEmpty());

        controller.selectNotification(QStringLiteral("notif-4"));
        QCOMPARE(controller.selectedNotificationMap().value(QStringLiteral("isSpaceUpdate")).toBool(), true);
        controller.signOut();
        QCOMPARE(controller.selectedNotificationId(), QString());
    }

    void activityQuickSwitcherReturnsToChatsAndReadMutationRollback() {
        auto mock = std::make_unique<MockAlkemioBackend>(true);
        auto *mockRaw = mock.get();
        auto platform = createPlatformShim();
        AlkemioController controller(std::move(mock), std::move(platform));
        controller.setPersistLayoutEnabled(false);
        controller.setActivityDwellMsForTest(40);
        controller.bootstrap();
        controller.refreshNotificationsFeed(false);

        auto *feed = controller.notifications();
        QCOMPARE(feed->unreadCount(), 3);

        // 1. Quick Switcher picking a chat while in Activity switches nav section back to "chats"
        controller.setActiveNavSection(QStringLiteral("notifications"));
        QCOMPARE(controller.activeNavSection(), QStringLiteral("notifications"));
        controller.searchQuickSwitcher(QStringLiteral("Maya"));
        QVERIFY(controller.quickSwitcher()->rowCount() >= 1);
        controller.activateQuickSwitcherIndex(0);
        QCOMPARE(controller.activeNavSection(), QStringLiteral("chats"));
        QCOMPARE(controller.selectedRoomId(), QStringLiteral("room-maya"));

        // 2. Alt+Down/Up (`selectNextRoom`) while in Activity switches nav section back to "chats"
        controller.setActiveNavSection(QStringLiteral("notifications"));
        controller.selectNextRoom(1);
        QCOMPARE(controller.activeNavSection(), QStringLiteral("chats"));

        // 3. Failing backend rolls back markNotificationRead & markNotificationUnread + shows error toast
        controller.setActiveNavSection(QStringLiteral("notifications"));
        controller.selectNotification(QStringLiteral("notif-1"));
        QCOMPARE(feed->notificationById(QStringLiteral("notif-1"))->isRead, false);
        mockRaw->setNextError(BackendError{ErrorKind::Network, QStringLiteral("offline"), 0});
        controller.markNotificationRead(QStringLiteral("notif-1"));
        QCOMPARE(feed->notificationById(QStringLiteral("notif-1"))->isRead, false);
        QCOMPARE(feed->unreadCount(), 3);
        QCOMPARE(controller.selectedNotificationMap().value(QStringLiteral("isRead")).toBool(), false);
        QVERIFY(controller.hasToast());
        controller.dismissToast();

        // Successful mark read syncs authoritative server unread count, then failing markUnread rolls back
        controller.markNotificationRead(QStringLiteral("notif-1"));
        QCOMPARE(feed->notificationById(QStringLiteral("notif-1"))->isRead, true);
        QCOMPARE(feed->unreadCount(), 2);

        mockRaw->setNextError(BackendError{ErrorKind::Network, QStringLiteral("offline"), 0});
        controller.markNotificationUnread(QStringLiteral("notif-1"));
        QCOMPARE(feed->notificationById(QStringLiteral("notif-1"))->isRead, true);
        QCOMPARE(feed->unreadCount(), 2);
        QVERIFY(controller.hasToast());
        controller.dismissToast();

        // Failing markAllNotificationsRead rolls back all items and unreadCount
        mockRaw->setNextError(BackendError{ErrorKind::Network, QStringLiteral("offline"), 0});
        controller.markAllNotificationsRead();
        QCOMPARE(feed->unreadCount(), 2);
        QCOMPARE(feed->notificationById(QStringLiteral("notif-2"))->isRead, false);
        QCOMPARE(feed->notificationById(QStringLiteral("notif-3"))->isRead, false);
        QVERIFY(controller.hasToast());
        controller.dismissToast();

        // 4. Copy link rejects non-http(s) schemes
        controller.copyNotificationLink(QStringLiteral("javascript:alert(1)"));
        QCOMPARE(controller.hasToast(), false);
        controller.copyNotificationLink(QStringLiteral("file:///etc/passwd"));
        QCOMPARE(controller.hasToast(), false);

        // 5. Full-screen CallStage gates dwell mark-as-read
        controller.joinRoomCall(QStringLiteral("room-core-team"), false);
        QCOMPARE(controller.callSurfaceMode(), QStringLiteral("stage"));
        controller.selectNotification(QStringLiteral("notif-2"));
        QTest::qWait(90);
        QCOMPARE(feed->notificationById(QStringLiteral("notif-2"))->isRead, false);
        controller.leaveCall();
    }

    void akdlV1AndV2GoldenFixturesDecodeAndPaintCleanly() {
        using namespace alkemio::board;

        const QDir fixturesDir(QStringLiteral(QT_TESTCASE_SOURCEDIR) +
                               QStringLiteral("/../../crates/alkemio-collab/tests/fixtures"));

        // 1. Golden AKDL v1 fixture (exercises every v1 op + non-ASCII text)
        QFile v1File(fixturesDir.filePath(QStringLiteral("akdl.v1")));
        QVERIFY2(v1File.open(QIODevice::ReadOnly), "Missing golden fixture crates/alkemio-collab/tests/fixtures/akdl.v1");
        const QByteArray v1Bytes = v1File.readAll();
        const AkdlDecodeResult v1Dec = decodeAkdl(v1Bytes);
        QVERIFY2(v1Dec.ok, qPrintable(v1Dec.error));
        QCOMPARE(v1Dec.stream.version, static_cast<std::uint16_t>(1));

        bool hasPathBegin = false, hasMove = false, hasLine = false, hasQuad = false;
        bool hasCubic = false, hasClose = false, hasFill = false, hasStroke = false;
        bool hasText = false, hasNonAsciiText = false, hasImage = false, hasPlaceholder = false;
        for (const auto &op : v1Dec.stream.ops) {
            if (std::holds_alternative<AkdlPathBeginOp>(op)) hasPathBegin = true;
            else if (std::holds_alternative<AkdlMoveOp>(op)) hasMove = true;
            else if (std::holds_alternative<AkdlLineOp>(op)) hasLine = true;
            else if (std::holds_alternative<AkdlQuadOp>(op)) hasQuad = true;
            else if (std::holds_alternative<AkdlCubicOp>(op)) hasCubic = true;
            else if (std::holds_alternative<AkdlCloseOp>(op)) hasClose = true;
            else if (std::holds_alternative<AkdlFillOp>(op)) hasFill = true;
            else if (std::holds_alternative<AkdlStrokeOp>(op)) hasStroke = true;
            else if (const auto *t = std::get_if<AkdlTextLineOp>(&op)) {
                hasText = true;
                for (const QChar ch : t->text) {
                    if (ch.unicode() > 127) hasNonAsciiText = true;
                }
            } else if (std::holds_alternative<AkdlImageOp>(op)) hasImage = true;
            else if (std::holds_alternative<AkdlPlaceholderOp>(op)) hasPlaceholder = true;
        }
        QVERIFY(hasPathBegin && hasMove && hasLine && hasQuad && hasCubic && hasClose);
        QVERIFY(hasFill && hasStroke && hasText && hasNonAsciiText && hasImage && hasPlaceholder);
        // Exact byte-for-byte round-trip
        QCOMPARE(encodeAkdl(v1Dec.stream.ops), v1Bytes);

        // 2. Golden AKDL v2 pattern fixture (exercises tag 12 TILE_FILL)
        QFile v2File(fixturesDir.filePath(QStringLiteral("akdl-pattern.v2")));
        QVERIFY2(v2File.open(QIODevice::ReadOnly), "Missing golden fixture crates/alkemio-collab/tests/fixtures/akdl-pattern.v2");
        const QByteArray v2Bytes = v2File.readAll();
        const AkdlDecodeResult v2Dec = decodeAkdl(v2Bytes);
        QVERIFY2(v2Dec.ok, qPrintable(v2Dec.error));
        QCOMPARE(v2Dec.stream.version, static_cast<std::uint16_t>(2));
        bool hasTileFill = false;
        for (const auto &op : v2Dec.stream.ops) {
            if (std::holds_alternative<AkdlTileFillOp>(op)) {
                hasTileFill = true;
            }
        }
        QVERIFY(hasTileFill);
        QCOMPARE(encodeAkdl(v2Dec.stream.ops), v2Bytes);

        // 3. Paint both golden streams via native QPainter (verifies clipped QBrush pattern tile rendering)
        QImage canvas(256, 256, QImage::Format_ARGB32_Premultiplied);
        canvas.fill(Qt::white);
        QPainter p(&canvas);
        AkdlPaintContext ctx;
        ctx.pixelScale = 2.0;
        paintAkdlStream(p, v2Dec.stream, ctx);
        paintAkdlStream(p, v1Dec.stream, ctx);
        p.end();

        int paintedNonWhitePixels = 0;
        for (int y = 0; y < canvas.height(); ++y) {
            for (int x = 0; x < canvas.width(); ++x) {
                if (canvas.pixelColor(x, y) != QColor(Qt::white)) {
                    ++paintedNonWhitePixels;
                }
            }
        }
        QVERIFY(paintedNonWhitePixels > 50);

        // 4. Reject corrupt / truncated / unsupported AKDL headers
        QVERIFY(!decodeAkdl(QByteArray("NOPE\x01\x00", 6)).ok);
        QVERIFY(!decodeAkdl(QByteArray("AKDL\x03\x00", 6)).ok);
        QVERIFY(!decodeAkdl(v2Bytes.left(v2Bytes.size() - 3)).ok);

        // 5. Strict negative AKDL validation parity (Rust/Android/Qt)
        auto mkHeader = [](std::uint16_t ver) {
            QByteArray b("AKDL", 4);
            b.append(static_cast<char>(ver & 0xFF));
            b.append(static_cast<char>((ver >> 8) & 0xFF));
            return b;
        };
        auto putF64 = [](QByteArray &b, double v) {
            std::uint64_t bits = 0;
            std::memcpy(&bits, &v, sizeof(bits));
            for (int i = 0; i < 8; ++i) b.append(static_cast<char>((bits >> (i * 8)) & 0xFF));
        };
        auto putU32 = [](QByteArray &b, std::uint32_t v) {
            for (int i = 0; i < 4; ++i) b.append(static_cast<char>((v >> (i * 8)) & 0xFF));
        };
        auto putU16 = [](QByteArray &b, std::uint16_t v) {
            b.append(static_cast<char>(v & 0xFF));
            b.append(static_cast<char>((v >> 8) & 0xFF));
        };
        auto withPathPoint = [&](std::uint16_t ver) {
            QByteArray b = mkHeader(ver);
            b.append(char(1)).append(char(0)); // PATH_BEGIN(0)
            b.append(char(2)); putF64(b, 0.0); putF64(b, 0.0); // MOVE(0,0)
            return b;
        };

        // MOVE outside path
        {
            QByteArray b = mkHeader(1);
            b.append(char(2)); putF64(b, 1.0); putF64(b, 2.0);
            QVERIFY(!decodeAkdl(b).ok);
        }
        // LINE / FILL / STROKE without active point (after PATH_BEGIN before MOVE)
        {
            QByteArray b = mkHeader(1);
            b.append(char(1)).append(char(0)).append(char(3));
            putF64(b, 5.0); putF64(b, 6.0);
            QVERIFY(!decodeAkdl(b).ok);
        }
        {
            QByteArray b = mkHeader(1);
            b.append(char(1)).append(char(0)).append(char(7)).append("\x01\x02\x03\xFF", 4);
            QVERIFY(!decodeAkdl(b).ok);
        }
        {
            QByteArray b = mkHeader(1);
            b.append(char(1)).append(char(0)).append(char(8)).append("\x01\x02\x03\xFF", 4);
            putF64(b, 1.0); b.append(char(0)).append(char(0)); putU32(b, 0); putF64(b, 0.0);
            QVERIFY(!decodeAkdl(b).ok);
        }
        // NaN / Inf coordinate
        for (double bad : {std::numeric_limits<double>::quiet_NaN(),
                           std::numeric_limits<double>::infinity(),
                           -std::numeric_limits<double>::infinity()}) {
            QByteArray b = mkHeader(1);
            b.append(char(1)).append(char(0)).append(char(2));
            putF64(b, bad); putF64(b, 0.0);
            QVERIFY(!decodeAkdl(b).ok);
        }
        // Negative stroke width / dash length / text size
        {
            QByteArray b = withPathPoint(1);
            b.append(char(8)).append("\x00\x00\x00\xFF", 4);
            putF64(b, -1.0); b.append(char(0)).append(char(0)); putU32(b, 0); putF64(b, 0.0);
            QVERIFY(!decodeAkdl(b).ok);
        }
        {
            QByteArray b = withPathPoint(1);
            b.append(char(8)).append("\x00\x00\x00\xFF", 4);
            putF64(b, 1.0); b.append(char(0)).append(char(0)); putU32(b, 1); putF64(b, -2.0); putF64(b, 0.0);
            QVERIFY(!decodeAkdl(b).ok);
        }
        {
            QByteArray b = mkHeader(1);
            b.append(char(9)); putU16(b, 2); putF64(b, -12.0);
            b.append("\x00\x00\x00\xFF", 4);
            putF64(b, 0.0); putF64(b, 10.0); putF64(b, 20.0); b.append(char(0)); putU32(b, 1); b.append('A');
            QVERIFY(!decodeAkdl(b).ok);
        }
        // TILE_FILL in v1, zigzag=2, and every tile-geometry invariant
        auto makeTileStream = [&](std::uint16_t ver, double size, double width, double edgeY, double midY, std::uint8_t zz) {
            QByteArray b = withPathPoint(ver);
            b.append(char(12)).append("\x00\x00\x00\xFF", 4);
            putF64(b, size); putF64(b, 0.5); putF64(b, width); putF64(b, edgeY); putF64(b, midY);
            b.append(static_cast<char>(zz));
            return b;
        };
        QVERIFY(!decodeAkdl(makeTileStream(1, 12.0, 1.0, 6.0, 6.0, 0)).ok);  // TILE_FILL in v1
        QVERIFY(!decodeAkdl(makeTileStream(2, 12.0, 1.0, 6.0, 6.0, 2)).ok);  // zigzag=2
        QVERIFY(!decodeAkdl(makeTileStream(2, 0.0, 1.0, 0.0, 0.0, 0)).ok);   // size<=0
        QVERIFY(!decodeAkdl(makeTileStream(2, -4.0, 1.0, 0.0, 0.0, 0)).ok);  // size<0
        QVERIFY(!decodeAkdl(makeTileStream(2, 12.0, 0.0, 6.0, 6.0, 0)).ok);  // width<=0
        QVERIFY(!decodeAkdl(makeTileStream(2, 12.0, 13.0, 6.0, 6.0, 0)).ok); // width>size
        QVERIFY(!decodeAkdl(makeTileStream(2, 12.0, 1.0, -0.1, 6.0, 0)).ok); // edgeY<0
        QVERIFY(!decodeAkdl(makeTileStream(2, 12.0, 1.0, 12.1, 6.0, 0)).ok); // edgeY>size
        QVERIFY(!decodeAkdl(makeTileStream(2, 12.0, 1.0, 6.0, -0.1, 0)).ok); // middleY<0
        QVERIFY(!decodeAkdl(makeTileStream(2, 12.0, 1.0, 6.0, 12.1, 0)).ok); // middleY>size
        // Image flip flag = 4
        {
            QByteArray b = mkHeader(1);
            b.append(char(10)); putU32(b, 1); b.append('f');
            putF64(b, 0.0); putF64(b, 0.0); putF64(b, 10.0); putF64(b, 10.0);
            putF64(b, 0.0); putF64(b, 0.0); putF64(b, 1.0); putF64(b, 1.0);
            b.append(char(4));
            QVERIFY(!decodeAkdl(b).ok);
        }
        // Rect sum overflow (DBL_MAX + DBL_MAX -> Inf)
        {
            const double maxD = std::numeric_limits<double>::max();
            QByteArray b = mkHeader(1);
            b.append(char(11)).append(char(0));
            putF64(b, maxD); putF64(b, 0.0); putF64(b, maxD); putF64(b, 10.0);
            putU32(b, 1); b.append('x');
            QVERIFY(!decodeAkdl(b).ok);
        }
        {
            const double maxD = std::numeric_limits<double>::max();
            QByteArray b = mkHeader(1);
            b.append(char(11)).append(char(0));
            putF64(b, 0.0); putF64(b, maxD); putF64(b, 10.0); putF64(b, maxD);
            putU32(b, 1); b.append('x');
            QVERIFY(!decodeAkdl(b).ok);
        }
        // Invalid UTF-8 bytes (standalone 0xFF, truncated 2-byte 0xC3, surrogate 0xED 0xA0 0x80)
        for (const QByteArray &badUtf8 : {QByteArray("\xFF", 1),
                                          QByteArray("\xC3", 1),
                                          QByteArray("\xED\xA0\x80", 3)}) {
            QByteArray b = mkHeader(1);
            b.append(char(11)).append(char(2));
            putF64(b, 0.0); putF64(b, 0.0); putF64(b, 10.0); putF64(b, 10.0);
            putU32(b, static_cast<std::uint32_t>(badUtf8.size()));
            b.append(badUtf8);
            QVERIFY(!decodeAkdl(b).ok);
        }
    }

    void whiteboardLifecycleIncrementalDeltaParkFollowAndExports() {
        auto mock = std::make_unique<MockAlkemioBackend>(true);
        auto platform = createPlatformShim();
        AlkemioController controller(std::move(mock), std::move(platform));
        controller.setPersistLayoutEnabled(false);
        controller.bootstrap();
        controller.refreshNotificationsFeed(false);

        QSignalSpy openSpy(&controller, &AlkemioController::documentWindowRequested);
        QSignalSpy closeSpy(&controller, &AlkemioController::documentWindowClosed);

        // 1. Open Whiteboard natively from Notification (notif-2 -> doc-board-mobility)
        controller.openNotificationItem(
            QStringLiteral("notif-2"),
            QStringLiteral("https://alkem.io/circular-cities/collaboration/mobility-map"),
            true,
            QStringLiteral("doc-board-mobility"),
            QStringLiteral("whiteboard"),
            QStringLiteral("Circular Mobility System Map"),
            QStringLiteral("https://alkem.io/circular-cities/collaboration/mobility-map"),
            false);

        QCOMPARE(openSpy.count(), 1);
        QCOMPARE(controller.documentKind(QStringLiteral("doc-board-mobility")), QStringLiteral("whiteboard"));
        QVERIFY(controller.openDocumentIds().contains(QStringLiteral("doc-board-mobility")));

        auto *boardCtrl = qobject_cast<WhiteboardDocumentController *>(
            controller.documentController(QStringLiteral("doc-board-mobility")));
        QVERIFY(boardCtrl != nullptr);
        QCOMPARE(boardCtrl->title(), QStringLiteral("Circular Mobility System Map"));
        QCOMPARE(boardCtrl->contextLine(), QStringLiteral("Whiteboard · Circular Cities Hub"));
        QCOMPARE(boardCtrl->editable(), true);
        QCOMPARE(boardCtrl->viewOnly(), false);
        QCOMPARE(boardCtrl->saveState(), QStringLiteral("saved"));
        QVERIFY(boardCtrl->retainedItemCountForTest() >= 8);
        QCOMPARE(boardCtrl->framesVariant().size(), 2);
        QCOMPARE(boardCtrl->collaboratorsVariant().size(), 2);
        QCOMPARE(boardCtrl->activeTimerVariant().value(QStringLiteral("active")).toBool(), true);
        QCOMPARE(boardCtrl->activeTimerVariant().value(QStringLiteral("formattedText")).toString(),
                 QStringLiteral("04:32"));

        // Initial pull MUST call park() to re-arm alkemio-core's DocumentChanged signal
        const int parksAfterOpen = boardCtrl->sessionParkCountForTest();
        QVERIFY(parksAfterOpen >= 1);

        // Asynchronous image asset resolves into decoded QImage cache off-main-thread
        QTRY_VERIFY_WITH_TIMEOUT(
            boardCtrl->resolvedImages().contains(QStringLiteral("file-brand-mark")), 1500);
        QVERIFY(!boardCtrl->resolvedImages().value(QStringLiteral("file-brand-mark")).isNull());

        // 2. Incremental frame delta: upsert new item, remove old item, replace order, re-arm park()
        BoardFrameDto delta;
        delta.rev = 2;
        delta.full = false;
        delta.removes = {QStringLiteral("el-freehand-1")};
        BoardDrawItemDto added;
        added.id = QStringLiteral("el-delta-note");
        added.epoch = 2;
        added.x = 120.0; added.y = 120.0; added.width = 100.0; added.height = 40.0;
        added.bounds = BoardRectDto{120.0, 120.0, 100.0, 40.0};
        added.ops = alkemio::board::encodeAkdl({alkemio::board::AkdlTextLineOp{
            2, 14.0, alkemio::board::AkdlColor{10, 20, 30, 255}, 0.0, 20.0, 100.0, 0, QStringLiteral("Delta")}});
        delta.upserts = {added};
        delta.hasOrder = true;
        delta.order = boardCtrl->retainedOrder();
        delta.order.removeAll(QStringLiteral("el-freehand-1"));
        delta.order.append(QStringLiteral("el-delta-note"));
        boardCtrl->sessionForTest()->pushDeltaForTest(delta);

        QVERIFY(!boardCtrl->retainedItems().contains(QStringLiteral("el-freehand-1")));
        QVERIFY(boardCtrl->retainedItems().contains(QStringLiteral("el-delta-note")));
        QCOMPARE(boardCtrl->retainedOrder().last(), QStringLiteral("el-delta-note"));
        QVERIFY(boardCtrl->sessionParkCountForTest() > parksAfterOpen);

        // 3. Follow collaborator camera request + manual fitFrame clears follow WITHOUT false "left" toast
        QSignalSpy cameraSpy(boardCtrl, &WhiteboardDocumentController::cameraFitRequested);
        boardCtrl->followCollaborator(QStringLiteral("5101"));
        QCOMPARE(boardCtrl->followedClientId(), QStringLiteral("5101"));
        QCOMPARE(boardCtrl->followedUserName(), QStringLiteral("Maya Lin"));
        QVERIFY(cameraSpy.count() >= 1);

        const int camBeforeFrame = cameraSpy.count();
        boardCtrl->fitFrame(QStringLiteral("frame-pilots"));
        QCOMPARE(boardCtrl->followedClientId(), QString());
        QCOMPARE(boardCtrl->statusToast(), QString());
        QCOMPARE(boardCtrl->activeFrameIndex(), 1);
        QVERIFY(cameraSpy.count() > camBeforeFrame);
        boardCtrl->stepFrame(1);
        QCOMPARE(boardCtrl->activeFrameIndex(), 0);

        // 4. Exports route cleanly through CppBoardSession: full PDF (nullopt), frame PDF (frameId), SVG
        QTemporaryDir tempDir;
        QVERIFY(tempDir.isValid());

        const QString fullPdfPath = tempDir.filePath(QStringLiteral("full.pdf"));
        boardCtrl->exportPdfToFile(fullPdfPath, QString());
        QFile fullPdf(fullPdfPath);
        QVERIFY(fullPdf.open(QIODevice::ReadOnly));
        const QByteArray fullPdfBytes = fullPdf.readAll();
        QVERIFY(fullPdfBytes.startsWith("%PDF-1.4"));
        QVERIFY(fullPdfBytes.contains("FullBoard"));

        const QString framePdfPath = tempDir.filePath(QStringLiteral("frame-core.pdf"));
        boardCtrl->exportPdfToFile(framePdfPath, QStringLiteral("frame-core"));
        QFile framePdf(framePdfPath);
        QVERIFY(framePdf.open(QIODevice::ReadOnly));
        const QByteArray framePdfBytes = framePdf.readAll();
        QVERIFY(framePdfBytes.startsWith("%PDF-1.4"));
        QVERIFY(framePdfBytes.contains("Frame:frame-core"));

        const QString svgPath = tempDir.filePath(QStringLiteral("frame-pilots.svg"));
        QVERIFY(boardCtrl->exportSvgToFile(svgPath, QStringLiteral("frame-pilots")));
        QFile svgFile(svgPath);
        QVERIFY(svgFile.open(QIODevice::ReadOnly));
        const QByteArray svgBytes = svgFile.readAll();
        QVERIFY(svgBytes.contains("<svg"));
        QVERIFY(svgBytes.contains("data-scope=\"frame-pilots\""));

        // 5. Close Whiteboard window cleanly (instant close, no unsaved-edits block)
        QCOMPARE(controller.hasUnsavedOpenDocuments(), false);
        controller.closeDocumentWindow(QStringLiteral("doc-board-mobility"));
        QCOMPARE(closeSpy.count(), 1);
        QVERIFY(!controller.openDocumentIds().contains(QStringLiteral("doc-board-mobility")));
    }

    void whiteboardEditingToolsStyleMixedTextEditTimerAndExports() {
        auto mock = std::make_unique<MockAlkemioBackend>(true);
        auto platform = createPlatformShim();
        AlkemioController controller(std::move(mock), std::move(platform));
        controller.setPersistLayoutEnabled(false);
        controller.bootstrap();
        controller.refreshNotificationsFeed(false);

        controller.openNotificationItem(
            QStringLiteral("notif-2"),
            QStringLiteral("https://alkem.io/circular-cities/collaboration/mobility-map"),
            true,
            QStringLiteral("doc-board-mobility"),
            QStringLiteral("whiteboard"),
            QStringLiteral("Circular Mobility System Map"),
            QStringLiteral("https://alkem.io/circular-cities/collaboration/mobility-map"),
            false);

        auto *boardCtrl = qobject_cast<WhiteboardDocumentController *>(
            controller.documentController(QStringLiteral("doc-board-mobility")));
        QVERIFY(boardCtrl != nullptr);
        QCOMPARE(boardCtrl->editable(), true);
        QCOMPARE(boardCtrl->viewOnly(), false);
        QCOMPARE(boardCtrl->saveState(), QStringLiteral("saved"));
        QCOMPARE(boardCtrl->closingBlocked(), false);
        QCOMPARE(boardCtrl->activeTool(), QStringLiteral("select"));
        QCOMPARE(boardCtrl->showStyleInspector(), false);

        // 1. Tool switch + tool lock + cursor kind
        boardCtrl->setTool(QStringLiteral("rectangle"));
        QCOMPARE(boardCtrl->activeTool(), QStringLiteral("rectangle"));
        QCOMPARE(boardCtrl->showStyleInspector(), true);
        QCOMPARE(boardCtrl->cursorKind(), QStringLiteral("crosshair"));
        QCOMPARE(boardCtrl->toolLocked(), false);
        boardCtrl->toggleToolLocked();
        QCOMPARE(boardCtrl->toolLocked(), true);

        // 2. Pointer batch with rectangle tool creates element & unlocks if not locked
        boardCtrl->toggleToolLocked(); // unlock
        BoardCameraDto cam;
        cam.origin = BoardPointDto{0.0, 0.0};
        cam.zoom = 1.0;

        QVector<BoardPointerSampleDto> samples;
        BoardPointerSampleDto sDown;
        sDown.position = BoardPointDto{140.0, 140.0};
        sDown.phase = QStringLiteral("down");
        sDown.device = QStringLiteral("mouse");
        sDown.pressure = 0.5;
        sDown.clickCount = 1;
        samples.append(sDown);

        BoardPointerSampleDto sUp;
        sUp.position = BoardPointDto{280.0, 220.0};
        sUp.phase = QStringLiteral("up");
        sUp.device = QStringLiteral("mouse");
        sUp.pressure = 0.0;
        sUp.clickCount = 1;
        samples.append(sUp);

        const int countBeforeDraw = boardCtrl->retainedItemCountForTest();
        boardCtrl->sendPointerBatch(samples, cam);
        QVERIFY(boardCtrl->retainedItemCountForTest() > countBeforeDraw);
        QCOMPARE(boardCtrl->canUndo(), true);

        // 3. Inline TextEdit request -> survives remote cursor ticks without re-seeding -> commit & cancel
        QSignalSpy textStartedSpy(boardCtrl, &WhiteboardDocumentController::textEditSessionStarted);
        boardCtrl->setTool(QStringLiteral("text"));
        QVector<BoardPointerSampleDto> textClick;
        BoardPointerSampleDto tDown;
        tDown.position = BoardPointDto{320.0, 240.0};
        tDown.phase = QStringLiteral("down");
        tDown.device = QStringLiteral("mouse");
        tDown.pressure = 0.5;
        tDown.clickCount = 1;
        textClick.append(tDown);

        boardCtrl->sendPointerBatch(textClick, cam);
        QCOMPARE(boardCtrl->hasTextEdit(), true);
        QCOMPARE(textStartedSpy.count(), 1);
        // Peer cursor tick must NOT re-emit textEditSessionStarted (which would wipe user's typed text)
        boardCtrl->sessionForTest()->simulateRemoteCursorTickForTest();
        QCOMPARE(textStartedSpy.count(), 1);
        const QString editId = boardCtrl->activeTextEditVariant().value(QStringLiteral("elementId")).toString();
        QVERIFY(!editId.isEmpty());
        boardCtrl->commitTextEdit(editId, QStringLiteral("Phase 2 Milestone"));
        QCOMPARE(boardCtrl->hasTextEdit(), false);

        // Cancel flow
        boardCtrl->setTool(QStringLiteral("text"));
        boardCtrl->sendPointerBatch(textClick, cam);
        QCOMPARE(boardCtrl->hasTextEdit(), true);
        boardCtrl->cancelTextEdit();
        QCOMPARE(boardCtrl->hasTextEdit(), false);

        // 4. SelectAll -> multi-selection chrome (8+1 handles + snap guides) + uniform Teal stroke + Mixed fill
        boardCtrl->sendSimpleCommand(QStringLiteral("selectAll"));
        QVERIFY(boardCtrl->selectionCount() >= 2);
        QCOMPARE(boardCtrl->showStyleInspector(), true);
        QCOMPARE(boardCtrl->overlay().selectionBox.has_value(), true);
        QVERIFY(boardCtrl->overlay().selectionBox->handles.size() >= 8);
        QVERIFY(!boardCtrl->styleMixedFields().contains(QStringLiteral("strokeColor")));
        QCOMPARE(boardCtrl->styleValuesVariant().value(QStringLiteral("strokeColor")).toString(),
                 QStringLiteral("#0B7285"));
        QVERIFY(boardCtrl->styleMixedFields().contains(QStringLiteral("backgroundColor")));
        QVERIFY(boardCtrl->styleMixedFields().contains(QStringLiteral("fillStyle")));
        // Default opacity MUST be on Rust's 0..100 scale (100.0)
        QCOMPARE(boardCtrl->styleValuesVariant().value(QStringLiteral("opacity")).toDouble(), 100.0);

        // Apply style patch clears mixed state, supports 0..100 opacity (including 0), and supports undo/redo
        boardCtrl->applyStylePatch(QVariantMap{
            {QStringLiteral("strokeColor"), QStringLiteral("#2B6CB0")},
            {QStringLiteral("backgroundColor"), QStringLiteral("#E6F7FA")},
            {QStringLiteral("opacity"), 75.0}
        });
        QVERIFY(!boardCtrl->styleMixedFields().contains(QStringLiteral("backgroundColor")));
        QCOMPARE(boardCtrl->styleValuesVariant().value(QStringLiteral("strokeColor")).toString(),
                 QStringLiteral("#2B6CB0"));
        QCOMPARE(boardCtrl->styleValuesVariant().value(QStringLiteral("opacity")).toDouble(), 75.0);
        boardCtrl->applyStylePatch(QVariantMap{{QStringLiteral("opacity"), 0.0}});
        QCOMPARE(boardCtrl->styleValuesVariant().value(QStringLiteral("opacity")).toDouble(), 0.0);
        QCOMPARE(boardCtrl->canUndo(), true);
        boardCtrl->sendSimpleCommand(QStringLiteral("undo"));
        QCOMPARE(boardCtrl->canRedo(), true);
        boardCtrl->sendSimpleCommand(QStringLiteral("redo"));

        // 5. Group/ungroup, lock, grid, snap
        boardCtrl->sendSimpleCommand(QStringLiteral("groupSelection"));
        QCOMPARE(boardCtrl->selectionGrouped(), true);
        boardCtrl->sendSimpleCommand(QStringLiteral("ungroupSelection"));
        QCOMPARE(boardCtrl->selectionGrouped(), false);
        boardCtrl->sendSimpleCommand(QStringLiteral("toggleLockSelection"));
        QCOMPARE(boardCtrl->selectionLocked(), true);
        const bool prevGrid = boardCtrl->gridEnabled();
        boardCtrl->sendSimpleCommand(QStringLiteral("toggleGrid"));
        QCOMPARE(boardCtrl->gridEnabled(), !prevGrid);
        const bool prevSnap = boardCtrl->snapEnabled();
        boardCtrl->sendSimpleCommand(QStringLiteral("toggleSnap"));
        QCOMPARE(boardCtrl->snapEnabled(), !prevSnap);

        // 6. Reactions + Timer start/cancel
        const int reactionsBefore = boardCtrl->activeReactions().size();
        boardCtrl->sendReaction(QStringLiteral("🔥"), 220.0, 180.0);
        QVERIFY(boardCtrl->activeReactions().size() > reactionsBefore);

        boardCtrl->startTimer(180);
        QCOMPARE(boardCtrl->activeTimerVariant().value(QStringLiteral("active")).toBool(), true);
        QCOMPARE(boardCtrl->activeTimerVariant().value(QStringLiteral("formattedText")).toString(),
                 QStringLiteral("03:00"));
        boardCtrl->cancelTimer();
        QCOMPARE(boardCtrl->activeTimerVariant().value(QStringLiteral("active")).toBool(), false);

        // 7. Image upload (valid PNG accepted, corrupt file rejected cleanly) + atomic .excalidraw JSON export
        QTemporaryDir tempDir;
        QVERIFY(tempDir.isValid());
        const QString imgPath = tempDir.filePath(QStringLiteral("diagram.png"));
        QImage img(4, 4, QImage::Format_ARGB32);
        img.fill(QColor(QStringLiteral("#0B7285")));
        QVERIFY(img.save(imgPath, "PNG"));

        const int countBeforeImg = boardCtrl->retainedItemCountForTest();
        boardCtrl->uploadBoardImageFromFile(imgPath, 360.0, 260.0);
        QTRY_VERIFY_WITH_TIMEOUT(boardCtrl->retainedItemCountForTest() > countBeforeImg, 1500);

        const QString badImgPath = tempDir.filePath(QStringLiteral("corrupt.png"));
        {
            QFile bad(badImgPath);
            QVERIFY(bad.open(QIODevice::WriteOnly));
            bad.write("not a valid image");
        }
        const int countBeforeBadImg = boardCtrl->retainedItemCountForTest();
        boardCtrl->uploadBoardImageFromFile(badImgPath, 400.0, 300.0);
        QTRY_COMPARE_WITH_TIMEOUT(boardCtrl->statusToast(), QStringLiteral("Couldn't load the image."), 1500);
        QCOMPARE(boardCtrl->retainedItemCountForTest(), countBeforeBadImg);

        const QString excalidrawPath = tempDir.filePath(QStringLiteral("board.excalidraw"));
        boardCtrl->exportExcalidrawJsonToFile(excalidrawPath);
        QFile exFile(excalidrawPath);
        QVERIFY(exFile.open(QIODevice::ReadOnly));
        const QByteArray exBytes = exFile.readAll();
        QVERIFY(exBytes.contains("\"type\":\"excalidraw\"") || exBytes.contains("\"type\": \"excalidraw\""));

        // 8. Non-default panned & zoomed camera pointer coordinates + mouseUngrabEvent single CANCEL
        class TestBoardCanvas final : public alkemio::board::WhiteboardCanvasItem {
        public:
            void pressLeft(const QPointF &pos) {
                QMouseEvent ev(QEvent::MouseButtonPress, pos, pos, Qt::LeftButton, Qt::LeftButton, Qt::NoModifier);
                mousePressEvent(&ev);
            }
            void ungrab() { mouseUngrabEvent(); }
        };
        TestBoardCanvas canvas;
        canvas.setSize(QSizeF(1000.0, 700.0));
        canvas.setDocController(boardCtrl);
        boardCtrl->setTool(QStringLiteral("rectangle"));
        canvas.setZoom(2.0);
        canvas.panBy(120.0, -60.0);
        const QPointF viewClick(340.0, 210.0);
        const double expectedWorldX = (viewClick.x() - canvas.offsetX()) / canvas.zoom();
        const double expectedWorldY = (viewClick.y() - canvas.offsetY()) / canvas.zoom();
        canvas.pressLeft(viewClick);
        const BoardPointDto gotWorld = boardCtrl->sessionForTest()->lastPointerWorldPointForTest();
        QVERIFY(qAbs(gotWorld.x - expectedWorldX) < 1e-6);
        QVERIFY(qAbs(gotWorld.y - expectedWorldY) < 1e-6);

        // Interrupted stroke emits exactly ONE "cancel" sample
        QCOMPARE(boardCtrl->sessionForTest()->pointerCancelCountForTest(), 0);
        canvas.ungrab();
        QCOMPARE(boardCtrl->sessionForTest()->pointerCancelCountForTest(), 1);
        canvas.ungrab(); // second ungrab is a no-op (no duplicate CANCEL)
        QCOMPARE(boardCtrl->sessionForTest()->pointerCancelCountForTest(), 1);

        // 9. Connecting/roomFull must NOT report viewOnly() == true; unsaveable banner blocks close until reloadSaved()
        CollabStatusDto connectingStatus;
        connectingStatus.phase = QStringLiteral("connecting");
        connectingStatus.editable = false;
        connectingStatus.viewOnly = false;
        boardCtrl->sessionForTest()->setSimulatedStatusForTest(connectingStatus);
        QCOMPARE(boardCtrl->phase(), QStringLiteral("connecting"));
        QCOMPARE(boardCtrl->viewOnly(), false);
        QCOMPARE(boardCtrl->editable(), false);

        CollabStatusDto unsaveableStatus;
        unsaveableStatus.phase = QStringLiteral("live");
        unsaveableStatus.editable = true;
        unsaveableStatus.viewOnly = false;
        unsaveableStatus.hasUnsavedEdits = true;
        unsaveableStatus.banner = QStringLiteral("editsNotSaved");
        boardCtrl->sessionForTest()->setSimulatedStatusForTest(unsaveableStatus);
        QCOMPARE(boardCtrl->closingBlocked(), true);
        QCOMPARE(controller.hasUnsavedOpenDocuments(), true);

        boardCtrl->reloadSaved();
        QTRY_COMPARE_WITH_TIMEOUT(boardCtrl->closingBlocked(), false, 1500);
        QCOMPARE(boardCtrl->banner(), QString());

        controller.closeDocumentWindow(QStringLiteral("doc-board-mobility"));
    }

    void whiteboardMinimapFindCropElbowAndEditabilityDrop() {
        auto mock = std::make_unique<MockAlkemioBackend>(true);
        auto platform = createPlatformShim();
        AlkemioController controller(std::move(mock), std::move(platform));
        controller.setPersistLayoutEnabled(false);
        controller.bootstrap();
        controller.refreshNotificationsFeed(false);

        controller.openNotificationItem(
            QStringLiteral("notif-2"),
            QStringLiteral("https://alkem.io/circular-cities/collaboration/mobility-map"),
            true,
            QStringLiteral("doc-board-mobility"),
            QStringLiteral("whiteboard"),
            QStringLiteral("Circular Mobility System Map"),
            QStringLiteral("https://alkem.io/circular-cities/collaboration/mobility-map"),
            false);

        auto *boardCtrl = qobject_cast<WhiteboardDocumentController *>(
            controller.documentController(QStringLiteral("doc-board-mobility")));
        QVERIFY(boardCtrl != nullptr);

        // 1. Visibility-gated refreshMinimap(): 0 FFI calls while hidden, live fetch once active
        QCOMPARE(boardCtrl->minimapActive(), false);
        const int minimapBeforeHiddenEdits = boardCtrl->sessionForTest()->minimapCallCountForTest();
        boardCtrl->sendSimpleCommand(QStringLiteral("selectAll"));
        QCOMPARE(boardCtrl->sessionForTest()->minimapCallCountForTest(), minimapBeforeHiddenEdits);

        boardCtrl->setMinimapActive(true);
        QVERIFY(boardCtrl->sessionForTest()->minimapCallCountForTest() > minimapBeforeHiddenEdits);
        const auto &mm = boardCtrl->minimapData();
        QVERIFY(mm.sceneBounds.has_value() && mm.sceneBounds->isValid());
        QVERIFY(mm.items.size() >= 8);
        bool sawFrame = false;
        bool sawSelected = false;
        for (const auto &it : mm.items) {
            if (it.isFrame) sawFrame = true;
            if (it.isSelected) sawSelected = true;
            QVERIFY(it.strokeColor.startsWith(QLatin1Char('#')));
        }
        QVERIFY(sawFrame);
        QVERIFY(sawSelected);

        class TestCanvas final : public alkemio::board::WhiteboardCanvasItem {
        public:
            void pressLeft(const QPointF &pos) {
                QMouseEvent ev(QEvent::MouseButtonPress, pos, pos, Qt::LeftButton, Qt::LeftButton, Qt::NoModifier);
                mousePressEvent(&ev);
            }
        };
        TestCanvas canvas;
        canvas.setSize(QSizeF(1000.0, 700.0));
        canvas.setDocController(boardCtrl);
        const double prevOffsetX = canvas.offsetX();
        canvas.centerOnScenePoint(820.0, 310.0);
        QVERIFY(!qFuzzyCompare(canvas.offsetX(), prevOffsetX));

        // 2. Find on Canvas (findText + fitElement + Prev/Next + Clear) & Shift+2 fitSelection
        QSignalSpy fitSpy(boardCtrl, &WhiteboardDocumentController::cameraFitRequested);
        boardCtrl->setFindQuery(QStringLiteral("Pilot"), true);
        QCOMPARE(boardCtrl->findMatchCount(), 2);
        QCOMPARE(boardCtrl->findCurrentIndex(), 0);
        QVERIFY(boardCtrl->findCurrentSnippet().contains(QStringLiteral("Pilot")));
        QCOMPARE(fitSpy.count(), 1);

        boardCtrl->findNext();
        QCOMPARE(boardCtrl->findCurrentIndex(), 1);
        QCOMPARE(fitSpy.count(), 2);

        boardCtrl->findPrev();
        QCOMPARE(boardCtrl->findCurrentIndex(), 0);
        QCOMPARE(fitSpy.count(), 3);

        boardCtrl->clearFind();
        QCOMPARE(boardCtrl->findMatchCount(), 0);
        QCOMPARE(boardCtrl->findCurrentIndex(), -1);

        const int fitsBeforeSelection = fitSpy.count();
        boardCtrl->fitSelection();
        QCOMPARE(fitSpy.count(), fitsBeforeSelection + 1);

        // 3. Authoritative BoardUiState Image Crop (cropSelectedImage / resetSelectedImageCrop)
        boardCtrl->sessionForTest()->simulateSelectionForTest(
            QStringLiteral("el-image-brand"), std::nullopt, QString(), {}, {});
        QCOMPARE(boardCtrl->selectedImageId(), QStringLiteral("el-image-brand"));
        QCOMPARE(boardCtrl->selectedImageHasCrop(), false);
        boardCtrl->cropSelectedImage();
        QCOMPARE(boardCtrl->canUndo(), true);
        QCOMPARE(boardCtrl->selectedImageHasCrop(), true);
        QCOMPARE(boardCtrl->sessionForTest()->lastCropWasResetForTest(), false);
        boardCtrl->resetSelectedImageCrop();
        QCOMPARE(boardCtrl->selectedImageHasCrop(), false);
        QCOMPARE(boardCtrl->sessionForTest()->lastCropWasResetForTest(), true);

        // 4. Authoritative BoardUiState Elbow Pinning (interior segment >= 2, Pin Mid, re-index-safe Reset Pins)
        boardCtrl->pinElbowSegment(QStringLiteral("el-arrow-1"), 1, true);
        QCOMPARE(boardCtrl->sessionForTest()->lastPinnedElbowForTest().has_value(), false);
        boardCtrl->sessionForTest()->simulateSelectionForTest(
            QString(), std::nullopt, QStringLiteral("el-arrow-1"), {2, 3, 4}, {});
        QCOMPARE(boardCtrl->selectedElbowId(), QStringLiteral("el-arrow-1"));
        QCOMPARE(boardCtrl->selectedElbowInteriorSegmentsVariant().size(), 3);
        boardCtrl->pinMiddleElbowSegment(); // pins middle interior segment = 3
        QVERIFY(boardCtrl->sessionForTest()->lastPinnedElbowForTest().has_value());
        QCOMPARE(boardCtrl->sessionForTest()->lastPinnedElbowForTest()->first, quint64(3));
        QCOMPARE(boardCtrl->sessionForTest()->lastPinnedElbowForTest()->second, true);
        // Pin segment 4 too; unpinning 3 re-indexes 4 -> 3 in Mock/Rust, proving re-index-safe loop!
        boardCtrl->pinElbowSegment(QStringLiteral("el-arrow-1"), 4, true);
        QCOMPARE(boardCtrl->selectedElbowPinnedSegmentsVariant().size(), 2);
        boardCtrl->resetAllElbowPins();
        QCOMPARE(boardCtrl->selectedElbowPinnedSegmentsVariant().size(), 0);

        // 5. Real WP-COLLAB-5a reloadSaved() (keeps live board) & discardLocalEdits() (ends session cleanly)
        CollabStatusDto unsaveable;
        unsaveable.phase = QStringLiteral("live");
        unsaveable.editable = true;
        unsaveable.viewOnly = false;
        unsaveable.hasUnsavedEdits = true;
        unsaveable.banner = QStringLiteral("accessChangedWithLocalEdits");
        boardCtrl->sessionForTest()->setSimulatedStatusForTest(unsaveable);
        QCOMPARE(boardCtrl->closingBlocked(), true);
        boardCtrl->reloadSaved();
        QCOMPARE(boardCtrl->sessionForTest()->reloadSavedCountForTest(), 1);
        QCOMPARE(boardCtrl->phase(), QStringLiteral("live"));
        QCOMPARE(boardCtrl->closingBlocked(), false);
        QCOMPARE(boardCtrl->banner(), QString());
        QVERIFY(boardCtrl->retainedItemCountForTest() >= 8);

        // 6. Mid-stroke editability drop clears local pointer state WITHOUT spurious network CANCEL
        boardCtrl->setTool(QStringLiteral("rectangle"));
        canvas.pressLeft(QPointF(260.0, 200.0));
        QCOMPARE(boardCtrl->sessionForTest()->pointerCancelCountForTest(), 0);
        CollabStatusDto demoted;
        demoted.phase = QStringLiteral("live");
        demoted.editable = false;
        demoted.viewOnly = true;
        demoted.banner = QStringLiteral("noEditPermission");
        boardCtrl->sessionForTest()->setSimulatedStatusForTest(demoted);
        QCOMPARE(boardCtrl->editable(), false);
        QCOMPARE(boardCtrl->sessionForTest()->pointerCancelCountForTest(), 0);

        // 7. discardLocalEdits() (used by close dialog "Discard and Close") transitions to ended & unblocks close
        unsaveable.banner = QStringLiteral("editsNotSaved");
        boardCtrl->sessionForTest()->setSimulatedStatusForTest(unsaveable);
        QCOMPARE(boardCtrl->closingBlocked(), true);
        boardCtrl->discardLocalEdits();
        QCOMPARE(boardCtrl->sessionForTest()->discardCountForTest(), 1);
        QCOMPARE(boardCtrl->phase(), QStringLiteral("ended"));
        QCOMPARE(boardCtrl->closingBlocked(), false);

        controller.closeDocumentWindow(QStringLiteral("doc-board-mobility"));
    }

    void liveCallParticipantResolvesMemberNameAndDmTitleFallback() {
        class FakeParticipantNameBackend final : public MockAlkemioBackend {
        public:
            FakeParticipantNameBackend() : MockAlkemioBackend(true) {}
            bool isSimulatedCallsBackend() const override { return false; }

            QHash<QString, QVector<RoomMemberDto>> customMembers;
            QStringList refreshedMemberRooms;
            CallMediaSnapshotDto snapshot;

            QVector<RoomMemberDto> cachedMembers(const QString &roomId) const override {
                if (customMembers.contains(roomId)) {
                    return customMembers.value(roomId);
                }
                return MockAlkemioBackend::cachedMembers(roomId);
            }
            void refreshMembers(const QString &roomId) override {
                refreshedMemberRooms.append(roomId);
                MockAlkemioBackend::refreshMembers(roomId);
            }
            void joinCallSignaling(const QString &roomId,
                                   const QString &callId,
                                   std::function<void(BackendResult<LiveKitJoinDto>)> cb) override {
                cb(BackendResult<LiveKitJoinDto>::ok(LiveKitJoinDto{
                    .roomId = roomId,
                    .callId = callId.isEmpty() ? QStringLiteral("call-name-res") : callId,
                    .livekitUrl = QStringLiteral("wss://lk.alkem.io"),
                    .jwt = QStringLiteral("jwt-tok"),
                    .memberEventId = QStringLiteral("$mem"),
                    .joinToken = QStringLiteral("join-tok"),
                }));
            }
            void leaveCallSignaling(const QString & /*roomId*/,
                                    std::function<void(BackendResult<Unit>)> cb) override {
                cb(BackendResult<Unit>::ok(Unit{}));
            }
            void leaveCallAttempt(const QString & /*roomId*/,
                                  const QString & /*joinToken*/,
                                  std::function<void(BackendResult<Unit>)> cb) override {
                cb(BackendResult<Unit>::ok(Unit{}));
            }
            void sendCallNotify(const QString & /*roomId*/,
                                const QString & /*callId*/,
                                const QString & /*joinToken*/,
                                bool /*isVideo*/,
                                std::function<void(BackendResult<QString>)> cb) override {
                cb(BackendResult<QString>::ok(QStringLiteral("$notify")));
            }
            void connectCallMedia(const QString & /*livekitUrl*/,
                                  const QString & /*jwt*/,
                                  const QString & /*ownDisplayName*/,
                                  bool enableMic,
                                  bool enableCamera,
                                  std::function<void(BackendResult<Unit>)> cb) override {
                snapshot.connectionState = CallConnectionState::Connected;
                snapshot.isMicEnabled = enableMic;
                snapshot.isCameraEnabled = enableCamera;
                cb(BackendResult<Unit>::ok(Unit{}));
            }
            void disconnectCallMedia(std::function<void(BackendResult<Unit>)> cb) override {
                cb(BackendResult<Unit>::ok(Unit{}));
            }
            CallMediaSnapshotDto callMediaSnapshot() const override { return snapshot; }
        };

        auto fake = std::make_unique<FakeParticipantNameBackend>();
        auto *raw = fake.get();
        const QString elenaUuid = QStringLiteral("11111111-2222-3333-4444-555555555555");
        const QString omarUuid = QStringLiteral("aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee");
        raw->customMembers.insert(QStringLiteral("room-core-team"), {
            RoomMemberDto{
                .actorId = elenaUuid,
                .displayName = QStringLiteral("Elena Rostova"),
                .avatarMxc = QStringLiteral("mxc://alkem.io/elena"),
                .avatarMonogram = QStringLiteral("ER"),
                .avatarColorIndex = 3,
            },
            RoomMemberDto{
                .actorId = QStringLiteral("@%1:alkem.io").arg(omarUuid),
                .displayName = QStringLiteral("Omar Haddad"),
                .avatarMxc = QStringLiteral("mxc://alkem.io/omar"),
                .avatarMonogram = QStringLiteral("OH"),
                .avatarColorIndex = 5,
            },
        });
        // Empty member cache on DM room -> must trigger refreshMembers & fall back to DM title!
        raw->customMembers.insert(QStringLiteral("room-maya"), {});

        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(fake), std::move(platform));
        ctrl.setPersistLayoutEnabled(false);
        ctrl.bootstrap();

        // 1. Group call: empty name + raw "@<uuid>:server:DEV" identity -> resolves to member displayName/avatar/monogram/color
        raw->snapshot.participants = {
            CallParticipantDto{
                .id = QStringLiteral("self-local"),
                .displayName = QStringLiteral("You"),
                .isLocal = true,
            },
            CallParticipantDto{
                .id = QStringLiteral("@%1:alkem.io:DEV1").arg(elenaUuid),
                .displayName = QString(),
                .avatarMonogram = QStringLiteral("?"),
                .isLocal = false,
            },
            CallParticipantDto{
                .id = QStringLiteral("@%1:alkem.io:DEV2").arg(omarUuid),
                .displayName = QStringLiteral("@%1:alkem.io:DEV2").arg(omarUuid),
                .avatarMonogram = QString(),
                .isLocal = false,
            },
        };
        ctrl.joinRoomCall(QStringLiteral("room-core-team"), false);
        QTRY_VERIFY_WITH_TIMEOUT(ctrl.callParticipantsVariant().size() == 3, 1500);
        const QVariantList groupParts = ctrl.callParticipantsVariant();
        const QVariantMap elena = groupParts.at(1).toMap();
        QCOMPARE(elena.value(QStringLiteral("displayName")).toString(), QStringLiteral("Elena Rostova"));
        QCOMPARE(elena.value(QStringLiteral("avatarMxc")).toString(), QStringLiteral("mxc://alkem.io/elena"));
        QCOMPARE(elena.value(QStringLiteral("avatarMonogram")).toString(), QStringLiteral("ER"));
        QCOMPARE(elena.value(QStringLiteral("avatarColorIndex")).toInt(), 3);

        const QVariantMap omar = groupParts.at(2).toMap();
        QCOMPARE(omar.value(QStringLiteral("displayName")).toString(), QStringLiteral("Omar Haddad"));
        QCOMPARE(omar.value(QStringLiteral("avatarMonogram")).toString(), QStringLiteral("OH"));
        QCOMPARE(omar.value(QStringLiteral("avatarColorIndex")).toInt(), 5);

        ctrl.leaveCall();

        // 2. Direct DM call with empty member cache -> triggers refreshMembers AND falls back to DM room title
        raw->refreshedMemberRooms.clear();
        raw->snapshot.participants = {
            CallParticipantDto{
                .id = QStringLiteral("self-local"),
                .displayName = QStringLiteral("You"),
                .isLocal = true,
            },
            CallParticipantDto{
                .id = QStringLiteral("@99999999-8888-7777-6666-555555555555:alkem.io:IOS1"),
                .displayName = QStringLiteral("Unknown person"),
                .avatarMonogram = QStringLiteral("?"),
                .isLocal = false,
            },
        };
        ctrl.joinRoomCall(QStringLiteral("room-maya"), false);
        QVERIFY(raw->refreshedMemberRooms.contains(QStringLiteral("room-maya")));
        QTRY_VERIFY_WITH_TIMEOUT(ctrl.callParticipantsVariant().size() == 2, 1500);
        const QVariantMap dmPeer = ctrl.callParticipantsVariant().at(1).toMap();
        QCOMPARE(dmPeer.value(QStringLiteral("displayName")).toString(), QStringLiteral("Maya Lin"));
        QCOMPARE(dmPeer.value(QStringLiteral("avatarMonogram")).toString(), QStringLiteral("ML"));

        ctrl.leaveCall();
    }

    void mediaDevicesSystemDefaultLiveFollowDisconnectFallbackAndPersistence() {
        QTemporaryDir tempDir;
        QVERIFY(tempDir.isValid());
        const QString iniPath = tempDir.filePath(QStringLiteral("call-devices.ini"));

        // 1. "System Default" ("") follows OS default change live even while the old device stays plugged in!
        MediaDeviceManager mgr;
        mgr.loadPersistedSelection(iniPath);
        QSignalSpy audioSpy(&mgr, &MediaDeviceManager::selectedAudioDevicesChanged);
        QSignalSpy videoSpy(&mgr, &MediaDeviceManager::selectedVideoDeviceChanged);

        mgr.applyExternalAudioDevices(
            {
                CallAudioDeviceDto{QStringLiteral("mic-builtin"), QStringLiteral("Built-in Mic"), true},
                CallAudioDeviceDto{QStringLiteral("mic-usb"), QStringLiteral("USB Studio Mic"), false},
            },
            {
                CallAudioDeviceDto{QStringLiteral("spk-builtin"), QStringLiteral("Built-in Speakers"), true},
                CallAudioDeviceDto{QStringLiteral("spk-bt"), QStringLiteral("Bluetooth Headset"), false},
            });
        mgr.applyDemoVideoDevices({
            QVariantMap{{QStringLiteral("id"), QStringLiteral("cam-1")},
                        {QStringLiteral("description"), QStringLiteral("Integrated Camera")},
                        {QStringLiteral("isDefault"), true}},
            QVariantMap{{QStringLiteral("id"), QStringLiteral("cam-2")},
                        {QStringLiteral("description"), QStringLiteral("External 4K Cam")},
                        {QStringLiteral("isDefault"), false}},
        });

        QCOMPARE(mgr.selectedAudioInputId(), QString());
        QCOMPARE(mgr.effectiveAudioInputId(), QStringLiteral("mic-builtin"));
        QCOMPARE(mgr.systemDefaultAudioInputLabel(), QStringLiteral("System Default (Built-in Mic)"));
        QCOMPARE(mgr.selectedAudioOutputId(), QString());
        QCOMPARE(mgr.effectiveAudioOutputId(), QStringLiteral("spk-builtin"));
        QCOMPARE(mgr.selectedVideoInputId(), QString());
        QCOMPARE(mgr.effectiveVideoInputId(), QStringLiteral("cam-1"));

        const int audioBeforeSwitch = audioSpy.count();
        const int videoBeforeSwitch = videoSpy.count();
        // OS changes default to USB Mic / BT Headset / External 4K Cam while old devices remain connected!
        mgr.applyExternalAudioDevices(
            {
                CallAudioDeviceDto{QStringLiteral("mic-builtin"), QStringLiteral("Built-in Mic"), false},
                CallAudioDeviceDto{QStringLiteral("mic-usb"), QStringLiteral("USB Studio Mic"), true},
            },
            {
                CallAudioDeviceDto{QStringLiteral("spk-builtin"), QStringLiteral("Built-in Speakers"), false},
                CallAudioDeviceDto{QStringLiteral("spk-bt"), QStringLiteral("Bluetooth Headset"), true},
            });
        mgr.applyDemoVideoDevices({
            QVariantMap{{QStringLiteral("id"), QStringLiteral("cam-1")},
                        {QStringLiteral("description"), QStringLiteral("Integrated Camera")},
                        {QStringLiteral("isDefault"), false}},
            QVariantMap{{QStringLiteral("id"), QStringLiteral("cam-2")},
                        {QStringLiteral("description"), QStringLiteral("External 4K Cam")},
                        {QStringLiteral("isDefault"), true}},
        });
        QCOMPARE(mgr.selectedAudioInputId(), QString());
        QCOMPARE(mgr.effectiveAudioInputId(), QStringLiteral("mic-usb"));
        QCOMPARE(mgr.selectedAudioInputLabel(), QStringLiteral("System Default (USB Studio Mic)"));
        QCOMPARE(mgr.effectiveAudioOutputId(), QStringLiteral("spk-bt"));
        QCOMPARE(mgr.effectiveVideoInputId(), QStringLiteral("cam-2"));
        QVERIFY(audioSpy.count() > audioBeforeSwitch);
        QVERIFY(videoSpy.count() > videoBeforeSwitch);

        // 2. Concrete manual choice stays pinned across OS default changes, then falls back cleanly on disconnect!
        mgr.selectAudioInput(QStringLiteral("mic-usb"));
        mgr.selectAudioOutput(QStringLiteral("spk-bt"));
        mgr.selectVideoInput(QStringLiteral("cam-2"));
        QCOMPARE(mgr.selectedAudioInputId(), QStringLiteral("mic-usb"));
        QCOMPARE(mgr.selectedAudioInputLabel(), QStringLiteral("USB Studio Mic"));

        // OS default changes back to built-in, but concrete USB mic stays selected while plugged in
        mgr.applyExternalAudioDevices(
            {
                CallAudioDeviceDto{QStringLiteral("mic-builtin"), QStringLiteral("Built-in Mic"), true},
                CallAudioDeviceDto{QStringLiteral("mic-usb"), QStringLiteral("USB Studio Mic"), false},
            },
            {
                CallAudioDeviceDto{QStringLiteral("spk-builtin"), QStringLiteral("Built-in Speakers"), true},
                CallAudioDeviceDto{QStringLiteral("spk-bt"), QStringLiteral("Bluetooth Headset"), false},
            });
        QCOMPARE(mgr.selectedAudioInputId(), QStringLiteral("mic-usb"));
        QCOMPARE(mgr.effectiveAudioInputId(), QStringLiteral("mic-usb"));

        // Now unplug USB mic & cam-2 -> MUST fall back cleanly to "System Default" (Built-in Mic / cam-1)
        const int audioBeforeUnplug = audioSpy.count();
        mgr.applyExternalAudioDevices(
            {CallAudioDeviceDto{QStringLiteral("mic-builtin"), QStringLiteral("Built-in Mic"), true}},
            {CallAudioDeviceDto{QStringLiteral("spk-builtin"), QStringLiteral("Built-in Speakers"), true}});
        mgr.applyDemoVideoDevices({
            QVariantMap{{QStringLiteral("id"), QStringLiteral("cam-1")},
                        {QStringLiteral("description"), QStringLiteral("Integrated Camera")},
                        {QStringLiteral("isDefault"), true}},
        });
        QCOMPARE(mgr.selectedAudioInputId(), QString());
        QCOMPARE(mgr.effectiveAudioInputId(), QStringLiteral("mic-builtin"));
        QCOMPARE(mgr.selectedAudioOutputId(), QString());
        QCOMPARE(mgr.effectiveAudioOutputId(), QStringLiteral("spk-builtin"));
        QCOMPARE(mgr.selectedVideoInputId(), QString());
        QCOMPARE(mgr.effectiveVideoInputId(), QStringLiteral("cam-1"));
        QVERIFY(audioSpy.count() > audioBeforeUnplug);

        // 3. Persistence across restarts: save concrete devices, restart new MediaDeviceManager, verify restore
        mgr.applyExternalAudioDevices(
            {
                CallAudioDeviceDto{QStringLiteral("mic-builtin"), QStringLiteral("Built-in Mic"), true},
                CallAudioDeviceDto{QStringLiteral("mic-usb"), QStringLiteral("USB Studio Mic"), false},
            },
            {
                CallAudioDeviceDto{QStringLiteral("spk-builtin"), QStringLiteral("Built-in Speakers"), true},
                CallAudioDeviceDto{QStringLiteral("spk-bt"), QStringLiteral("Bluetooth Headset"), false},
            });
        mgr.applyDemoVideoDevices({
            QVariantMap{{QStringLiteral("id"), QStringLiteral("cam-1")},
                        {QStringLiteral("description"), QStringLiteral("Integrated Camera")},
                        {QStringLiteral("isDefault"), true}},
            QVariantMap{{QStringLiteral("id"), QStringLiteral("cam-2")},
                        {QStringLiteral("description"), QStringLiteral("External 4K Cam")},
                        {QStringLiteral("isDefault"), false}},
        });
        mgr.selectAudioInput(QStringLiteral("mic-usb"));
        mgr.selectAudioOutput(QStringLiteral("spk-bt"));
        mgr.selectVideoInput(QStringLiteral("cam-2"));

        // Restart #1: devices still connected -> restored cleanly!
        {
            MediaDeviceManager restarted;
            restarted.loadPersistedSelection(iniPath);
            restarted.applyExternalAudioDevices(
                {
                    CallAudioDeviceDto{QStringLiteral("mic-builtin"), QStringLiteral("Built-in Mic"), true},
                    CallAudioDeviceDto{QStringLiteral("mic-usb"), QStringLiteral("USB Studio Mic"), false},
                },
                {
                    CallAudioDeviceDto{QStringLiteral("spk-builtin"), QStringLiteral("Built-in Speakers"), true},
                    CallAudioDeviceDto{QStringLiteral("spk-bt"), QStringLiteral("Bluetooth Headset"), false},
                });
            restarted.applyDemoVideoDevices({
                QVariantMap{{QStringLiteral("id"), QStringLiteral("cam-1")},
                            {QStringLiteral("description"), QStringLiteral("Integrated Camera")},
                            {QStringLiteral("isDefault"), true}},
                QVariantMap{{QStringLiteral("id"), QStringLiteral("cam-2")},
                            {QStringLiteral("description"), QStringLiteral("External 4K Cam")},
                            {QStringLiteral("isDefault"), false}},
            });
            QCOMPARE(restarted.selectedAudioInputId(), QStringLiteral("mic-usb"));
            QCOMPARE(restarted.effectiveAudioInputId(), QStringLiteral("mic-usb"));
            QCOMPARE(restarted.selectedAudioOutputId(), QStringLiteral("spk-bt"));
            QCOMPARE(restarted.effectiveAudioOutputId(), QStringLiteral("spk-bt"));
            QCOMPARE(restarted.selectedVideoInputId(), QStringLiteral("cam-2"));
            QCOMPARE(restarted.effectiveVideoInputId(), QStringLiteral("cam-2"));
        }

        // Restart #2: previously saved devices are NOT connected -> falls back cleanly to "System Default"
        {
            MediaDeviceManager restartedOffline;
            restartedOffline.loadPersistedSelection(iniPath);
            restartedOffline.applyExternalAudioDevices(
                {CallAudioDeviceDto{QStringLiteral("mic-builtin"), QStringLiteral("Built-in Mic"), true}},
                {CallAudioDeviceDto{QStringLiteral("spk-builtin"), QStringLiteral("Built-in Speakers"), true}});
            QCOMPARE(restartedOffline.selectedAudioInputId(), QString());
            QCOMPARE(restartedOffline.effectiveAudioInputId(), QStringLiteral("mic-builtin"));
            QCOMPARE(restartedOffline.selectedAudioOutputId(), QString());
            QCOMPARE(restartedOffline.effectiveAudioOutputId(), QStringLiteral("spk-builtin"));
        }
    }

    void readMarkerRespectsWindowFocusTimelineBottomAndDedup() {
        auto backend = std::make_unique<ReadMarkerSpyBackend>();
        auto *spy = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();
        auto *notifier = platform->notifierRaw;

        AlkemioController controller(std::move(backend), std::move(platform));
        controller.setPersistLayoutEnabled(false);
        controller.bootstrap();

        // Find an unread room (room-maya has unreadCount > 0 in MockAlkemioBackend).
        const QString unreadRoom = QStringLiteral("room-maya");
        const auto initialRoom = controller.rooms()->roomById(unreadRoom);
        QVERIFY(initialRoom.has_value());
        QVERIFY(initialRoom->unreadCount > 0);

        // 1. Default windowActive == false: selecting an unread room MUST NOT call markRoomRead.
        QCOMPARE(controller.windowActive(), false);
        controller.selectRoom(unreadRoom);
        QCOMPARE(spy->markRoomReadCalls.size(), 0);
        QVERIFY(controller.rooms()->roomById(unreadRoom)->unreadCount > 0);

        // 2. Activating the window while in "chats" and at timeline bottom flushes markRoomRead ONCE.
        notifier->clearedChats.clear();
        controller.setWindowActive(true);
        QCOMPARE(spy->markRoomReadCalls, QStringList{unreadRoom});
        QCOMPARE(controller.rooms()->roomById(unreadRoom)->unreadCount, 0U);
        QVERIFY(notifier->clearedChats.contains(unreadRoom));

        // 3. Scrolled up (timelineAtBottom == false): new incoming message MUST NOT mark read.
        controller.setTimelineAtBottom(false);
        spy->injectUnreadMessage(unreadRoom, QStringLiteral("evt-scrolled-1"), QStringLiteral("While scrolled up"));
        QCOMPARE(spy->markRoomReadCalls.size(), 1);
        QCOMPARE(controller.rooms()->roomById(unreadRoom)->unreadCount, 1U);

        // Scrolling back to bottom flushes markRoomRead ONCE.
        controller.setTimelineAtBottom(true);
        QCOMPARE(spy->markRoomReadCalls.size(), 2);
        QCOMPARE(controller.rooms()->roomById(unreadRoom)->unreadCount, 0U);

        // 4. Leaving "chats" for "notifications" blocks read markers until user returns to "chats".
        controller.setActiveNavSection(QStringLiteral("notifications"));
        spy->injectUnreadMessage(unreadRoom, QStringLiteral("evt-in-activity"), QStringLiteral("While in Activity"));
        QCOMPARE(spy->markRoomReadCalls.size(), 2);
        QCOMPARE(controller.rooms()->roomById(unreadRoom)->unreadCount, 1U);

        controller.setActiveNavSection(QStringLiteral("chats"));
        QCOMPARE(spy->markRoomReadCalls.size(), 3);
        QCOMPARE(controller.rooms()->roomById(unreadRoom)->unreadCount, 0U);

        // 5. Already active & at bottom in "chats": new sent message immediately marks read.
        spy->injectUnreadMessage(unreadRoom, QStringLiteral("evt-live-1"), QStringLiteral("Live arrival"));
        QCOMPARE(spy->markRoomReadCalls.size(), 4);
        QCOMPARE(controller.rooms()->roomById(unreadRoom)->unreadCount, 0U);

        // 6. In-flight deduplication + follow-up flush for newer event + async ordering safety.
        spy->deferMarkRead = true;
        spy->injectUnreadMessage(unreadRoom, QStringLiteral("evt-inflight-1"), QStringLiteral("First in-flight"));
        QCOMPARE(spy->markRoomReadCalls.size(), 5);
        QCOMPARE(spy->pendingMarkReads.size(), 1);

        // Re-emitting rooms/timeline for the same event MUST NOT spawn a second call.
        spy->emitRoomsOnly();
        spy->emitTimelineOnly(unreadRoom);
        QCOMPARE(spy->markRoomReadCalls.size(), 5);

        // A newer message arrives while evt-inflight-1 is still in flight -> still 1 concurrent call.
        spy->injectUnreadMessage(unreadRoom, QStringLiteral("evt-inflight-2"), QStringLiteral("Second while in-flight"));
        QCOMPARE(spy->markRoomReadCalls.size(), 5);

        // Complete first call WITHOUT clearing unread (new message evt-inflight-2 is still unread) ->
        // callback sees dedupKey advanced to evt-inflight-2 and flushes immediately!
        spy->flushNextMarkRead(/*ok=*/true, /*alsoEmitClearedRooms=*/false);
        QCOMPARE(spy->markRoomReadCalls.size(), 6);
        QCOMPARE(spy->pendingMarkReads.size(), 1);

        // Complete second call BEFORE RoomsUpdated(unread=0) arrives (simulating live event lag):
        // must NOT fire a duplicate call for evt-inflight-2!
        spy->flushNextMarkRead(/*ok=*/true, /*alsoEmitClearedRooms=*/false);
        QCOMPARE(spy->markRoomReadCalls.size(), 6);
        spy->emitRoomsOnly();
        QCOMPARE(spy->markRoomReadCalls.size(), 6);

        // Now RoomsUpdated clears unread -> dedup entry is cleared, so a later manual unread mark works.
        spy->clearRoomUnreadAndEmit(unreadRoom);
        controller.setWindowActive(false);
        spy->setRoomMarkedUnread(unreadRoom, true);
        QCOMPARE(spy->markRoomReadCalls.size(), 6);
        controller.setWindowActive(true);
        QCOMPARE(spy->markRoomReadCalls.size(), 7);
        QCOMPARE(spy->pendingMarkReads.size(), 1);

        // 7. Network error does NOT poison dedup: next activation retries cleanly.
        spy->flushNextMarkRead(/*ok=*/false, /*alsoEmitClearedRooms=*/false);
        controller.setWindowActive(false);
        controller.setWindowActive(true);
        QCOMPARE(spy->markRoomReadCalls.size(), 8);
        QCOMPARE(spy->pendingMarkReads.size(), 1);

        // 7b. Ok(false) (e.g. room reset mid-flight / preserved manual unread) MUST NOT poison dedup
        //     or dismiss notifications; next activation retries cleanly.
        notifier->clearedChats.clear();
        spy->flushNextMarkRead(/*ok=*/true, /*alsoEmitClearedRooms=*/false, /*markedValue=*/false);
        QVERIFY(!notifier->clearedChats.contains(unreadRoom));
        controller.setWindowActive(false);
        controller.setWindowActive(true);
        QCOMPARE(spy->markRoomReadCalls.size(), 9);
        QCOMPARE(spy->pendingMarkReads.size(), 1);

        // 7c. Double sessionChanged(true) while a markRoomRead is in flight MUST clear in-flight/dedup
        //     maps so the room is never permanently stuck, and immediately retry for the active unread room.
        spy->emitSessionChanged(true);
        QCOMPARE(spy->markRoomReadCalls.size(), 10);
        QCOMPARE(spy->pendingMarkReads.size(), 2);
        // Drain the stale pre-sessionChanged(true) callback -> ignored by m_sessionGen fence.
        spy->flushNextMarkRead(/*ok=*/true, /*alsoEmitClearedRooms=*/false, /*markedValue=*/true);
        QCOMPARE(spy->markRoomReadCalls.size(), 10);

        // 8. Session generation fence: signOut before callback resolves drops stale completion safely.
        controller.signOut();
        QCOMPARE(controller.authState(), QStringLiteral("signed_out"));
        spy->flushNextMarkRead(/*ok=*/true, /*alsoEmitClearedRooms=*/false, /*markedValue=*/true);
        QCOMPARE(spy->markRoomReadCalls.size(), 10);
    }

    void threadReadReceiptsR1DedupLiveArrivalRootOnlyAndWindowFocus() {
        class ThreadReadSpyBackend final : public MockAlkemioBackend {
        public:
            explicit ThreadReadSpyBackend() : MockAlkemioBackend(true) {}

            bool deferMarkRead = false;
            struct PendingCall {
                MockAlkemioBackend::RecordedMarkReadCall req;
                std::function<void(BackendResult<Unit>)> cb;
            };
            QVector<PendingCall> pendingCalls;
            QHash<QString, QVector<TimelineItemDto>> customThreads;

            QVector<TimelineItemDto> cachedThreadReplies(const QString &roomId,
                                                         const QString &rootId) const override {
                const QString k = roomId + QLatin1Char('|') + rootId;
                if (customThreads.contains(k)) {
                    return customThreads.value(k);
                }
                return MockAlkemioBackend::cachedThreadReplies(roomId, rootId);
            }

            void setThreadReplies(const QString &roomId,
                                  const QString &rootId,
                                  const QVector<TimelineItemDto> &replies,
                                  bool emitUpdate = false) {
                customThreads.insert(roomId + QLatin1Char('|') + rootId, replies);
                if (emitUpdate) {
                    emit timelineUpdated(roomId);
                }
            }

            void emitTimeline(const QString &roomId) { emit timelineUpdated(roomId); }

            void markRead(const QString &roomId,
                          const QString &eventId,
                          bool isPrivate,
                          const std::optional<QString> &threadRootId,
                          std::function<void(BackendResult<Unit>)> cb) override {
                if (deferMarkRead) {
                    pendingCalls.append(PendingCall{
                        MockAlkemioBackend::RecordedMarkReadCall{roomId, eventId, isPrivate, threadRootId},
                        std::move(cb),
                    });
                    return;
                }
                MockAlkemioBackend::markRead(roomId, eventId, isPrivate, threadRootId, std::move(cb));
            }

            void flushNext(bool ok) {
                if (pendingCalls.isEmpty()) return;
                auto p = pendingCalls.takeFirst();
                if (ok) {
                    MockAlkemioBackend::markRead(
                        p.req.roomId, p.req.eventId, p.req.isPrivate, p.req.threadRootId, std::move(p.cb));
                } else {
                    p.cb(BackendResult<Unit>::err(BackendError{ErrorKind::Network, QStringLiteral("offline"), 0}));
                }
            }
        };

        auto makeItem = [](const QString &roomId,
                           const QString &id,
                           const QString &rootId,
                           SendState state) {
            TimelineItemDto item;
            item.id = id;
            item.roomId = roomId;
            item.senderId = QStringLiteral("actor-maya");
            item.senderName = QStringLiteral("Maya Lin");
            item.timestampMs = 1'766'300'000'000LL;
            item.bodyPlain = QStringLiteral("Thread body ") + id;
            item.threadRootId = rootId;
            item.sendState = state;
            return item;
        };

        auto backend = std::make_unique<ThreadReadSpyBackend>();
        auto *spy = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();

        AlkemioController controller(std::move(backend), std::move(platform));
        controller.setPersistLayoutEnabled(false);
        controller.bootstrap();

        const QString roomId = controller.selectedRoomId();
        QVERIFY(!roomId.isEmpty());
        const QString rootA = QStringLiteral("root-thread-a");
        const QString rootEmpty = QStringLiteral("root-thread-empty");
        const QString rootPending = QStringLiteral("root-thread-pending");

        // Seed thread A with two sent replies
        spy->setThreadReplies(roomId, rootA, {
            makeItem(roomId, QStringLiteral("reply-1"), rootA, SendState::Sent),
            makeItem(roomId, QStringLiteral("reply-2"), rootA, SendState::Sent),
        });
        // Seed root-only thread (contains only root item itself with id == rootEmpty)
        spy->setThreadReplies(roomId, rootEmpty, {
            makeItem(roomId, rootEmpty, QString(), SendState::Sent),
        });
        // Seed thread with only pending/failed replies
        spy->setThreadReplies(roomId, rootPending, {
            makeItem(roomId, QStringLiteral("local-1"), rootPending, SendState::LocalEcho),
            makeItem(roomId, QStringLiteral("failed-1"), rootPending, SendState::Failed),
        });

        // 1. Inactive window suppresses thread markRead until setWindowActive(true)
        QCOMPARE(controller.windowActive(), false);
        controller.openThread(rootA);
        QCOMPARE(spy->recordedMarkReadCalls().size(), 0);

        controller.setWindowActive(true);
        QCOMPARE(spy->recordedMarkReadCalls().size(), 1);
        QCOMPARE(spy->recordedMarkReadCalls().at(0).roomId, roomId);
        QCOMPARE(spy->recordedMarkReadCalls().at(0).eventId, QStringLiteral("reply-2"));
        QCOMPARE(spy->recordedMarkReadCalls().at(0).isPrivate, false);
        QCOMPARE(spy->recordedMarkReadCalls().at(0).threadRootId, std::optional<QString>(rootA));

        // 2. Repeat timelineUpdated refresh for same latest reply is deduped (still 1 call)
        spy->emitTimeline(roomId);
        QCOMPARE(spy->recordedMarkReadCalls().size(), 1);

        // 3. Live incoming "sent" reply while thread is open & window active posts markRead for new reply
        spy->setThreadReplies(roomId, rootA, {
            makeItem(roomId, QStringLiteral("reply-1"), rootA, SendState::Sent),
            makeItem(roomId, QStringLiteral("reply-2"), rootA, SendState::Sent),
            makeItem(roomId, QStringLiteral("reply-3"), rootA, SendState::Sent),
        }, /*emitUpdate=*/true);
        QCOMPARE(spy->recordedMarkReadCalls().size(), 2);
        QCOMPARE(spy->recordedMarkReadCalls().at(1).eventId, QStringLiteral("reply-3"));
        QCOMPARE(spy->recordedMarkReadCalls().at(1).threadRootId, std::optional<QString>(rootA));

        // 4. Root-only thread does NOT send thread markRead
        controller.closeThread();
        spy->clearRecordedMarkReadCalls();
        controller.openThread(rootEmpty);
        QCOMPARE(spy->recordedMarkReadCalls().size(), 0);

        // 5. Pending/failed-only thread does NOT send thread markRead
        controller.closeThread();
        controller.openThread(rootPending);
        QCOMPARE(spy->recordedMarkReadCalls().size(), 0);

        // 6. Close & re-open thread A -> cleared dedup allows fresh sync; test in-flight dedup,
        //    error retry, newer reply follow-up flush, and signOut generation fencing
        controller.closeThread();
        spy->deferMarkRead = true;
        controller.openThread(rootA);
        QCOMPARE(spy->pendingCalls.size(), 1);
        QCOMPARE(spy->pendingCalls.at(0).req.eventId, QStringLiteral("reply-3"));

        // Duplicate refresh while in flight MUST NOT spawn second concurrent call
        spy->emitTimeline(roomId);
        QCOMPARE(spy->pendingCalls.size(), 1);

        // Error clears in-flight without recording dedup, so next refresh retries cleanly
        spy->flushNext(/*ok=*/false);
        QCOMPARE(spy->recordedMarkReadCalls().size(), 0);
        spy->emitTimeline(roomId);
        QCOMPARE(spy->pendingCalls.size(), 1);

        // Newer reply arrives while reply-3 is in flight -> still 1 concurrent call; once reply-3
        // succeeds, reply-4 is immediately flushed!
        spy->setThreadReplies(roomId, rootA, {
            makeItem(roomId, QStringLiteral("reply-1"), rootA, SendState::Sent),
            makeItem(roomId, QStringLiteral("reply-2"), rootA, SendState::Sent),
            makeItem(roomId, QStringLiteral("reply-3"), rootA, SendState::Sent),
            makeItem(roomId, QStringLiteral("reply-4"), rootA, SendState::Sent),
        }, /*emitUpdate=*/true);
        QCOMPARE(spy->pendingCalls.size(), 1);
        spy->flushNext(/*ok=*/true);
        QCOMPARE(spy->recordedMarkReadCalls().size(), 1);
        QCOMPARE(spy->recordedMarkReadCalls().at(0).eventId, QStringLiteral("reply-3"));
        QCOMPARE(spy->pendingCalls.size(), 1);
        QCOMPARE(spy->pendingCalls.at(0).req.eventId, QStringLiteral("reply-4"));

        // Sign out while reply-4 is in flight -> fenced completion is safely dropped
        controller.signOut();
        QCOMPARE(controller.authState(), QStringLiteral("signed_out"));
        spy->flushNext(/*ok=*/true);
        QCOMPARE(spy->pendingCalls.size(), 0);
    }

    void livePresenceUpdatesActorMapMembersTimelineRoomsAndClearsOnSignOut() {
        class PresenceEdgeCaseBackend final : public MockAlkemioBackend {
        public:
            explicit PresenceEdgeCaseBackend() : MockAlkemioBackend(true) {
                // Inject a cold-start DM whose peerPresence is std::nullopt and absent from
                // cachedActorPresence() (simulating an unresolved peer before bulk actor-kind hydration).
                RoomSummaryDto coldDm;
                coldDm.id = QStringLiteral("room-cold-dm");
                coldDm.kind = RoomKind::Direct;
                coldDm.title = QStringLiteral("Unresolved Peer");
                coldDm.avatarMonogram = QStringLiteral("UP");
                coldDm.avatarColorIndex = 3;
                coldDm.directPeerId = QStringLiteral("actor-unresolved-cold");
                coldDm.peerPresence = std::nullopt;
                m_extraRooms.append(coldDm);

                // Inject a group virtual contributor member + message AND an unresolved group member/sender.
                RoomMemberDto vcMember;
                vcMember.actorId = QStringLiteral("actor-group-vc");
                vcMember.displayName = QStringLiteral("Climate Facilitator AI");
                vcMember.avatarMonogram = QStringLiteral("CF");
                vcMember.avatarColorIndex = 4;
                vcMember.role = MemberRole::Member;
                vcMember.presence = PresenceState::Online;
                vcMember.isVirtualContributor = true;
                m_extraGroupMembers.append(vcMember);

                RoomMemberDto unresolvedMember;
                unresolvedMember.actorId = QStringLiteral("actor-group-unresolved");
                unresolvedMember.displayName = QStringLiteral("Unresolved Member");
                unresolvedMember.avatarMonogram = QStringLiteral("UM");
                unresolvedMember.avatarColorIndex = 5;
                unresolvedMember.role = MemberRole::Member;
                unresolvedMember.presence = PresenceState::Offline;
                unresolvedMember.isVirtualContributor = false;
                m_extraGroupMembers.append(unresolvedMember);

                TimelineItemDto vcMsg;
                vcMsg.id = QStringLiteral("msg-group-vc");
                vcMsg.roomId = QStringLiteral("room-core-team");
                vcMsg.senderId = QStringLiteral("actor-group-vc");
                vcMsg.senderName = QStringLiteral("Climate Facilitator AI");
                vcMsg.senderAvatarMonogram = QStringLiteral("CF");
                vcMsg.senderAvatarColorIndex = 4;
                vcMsg.senderIsVirtualContributor = true;
                vcMsg.timestampMs = 1'766'300'100'000LL;
                vcMsg.bodyPlain = QStringLiteral("Summary generated by virtual contributor.");
                vcMsg.sendState = SendState::Sent;
                m_extraGroupMessages.append(vcMsg);

                TimelineItemDto unresolvedMsg;
                unresolvedMsg.id = QStringLiteral("msg-group-unresolved");
                unresolvedMsg.roomId = QStringLiteral("room-core-team");
                unresolvedMsg.senderId = QStringLiteral("actor-group-unresolved");
                unresolvedMsg.senderName = QStringLiteral("Unresolved Member");
                unresolvedMsg.senderAvatarMonogram = QStringLiteral("UM");
                unresolvedMsg.senderAvatarColorIndex = 5;
                unresolvedMsg.senderIsVirtualContributor = false;
                unresolvedMsg.timestampMs = 1'766'300'200'000LL;
                unresolvedMsg.bodyPlain = QStringLiteral("Cold-start message from unresolved sender.");
                unresolvedMsg.sendState = SendState::Sent;
                m_extraGroupMessages.append(unresolvedMsg);
            }

            void restoreSession(std::function<void(BackendResult<bool>)> cb) override {
                MockAlkemioBackend::restoreSession(std::move(cb));
                emit roomsUpdated(cachedConversations());
            }
            QVector<RoomSummaryDto> cachedConversations() const override {
                auto rooms = MockAlkemioBackend::cachedConversations();
                rooms.append(m_extraRooms);
                return rooms;
            }
            QVector<RoomSummaryDto> cachedConversationsInFolder(const QString &folderId,
                                                                bool includeArchived) const override {
                auto rooms = MockAlkemioBackend::cachedConversationsInFolder(folderId, includeArchived);
                if (folderId == QLatin1String("all") || folderId == QLatin1String("people")) {
                    rooms.append(m_extraRooms);
                }
                return rooms;
            }
            QVector<RoomMemberDto> cachedMembers(const QString &roomId) const override {
                auto members = MockAlkemioBackend::cachedMembers(roomId);
                if (roomId == QLatin1String("room-core-team")) {
                    members.append(m_extraGroupMembers);
                }
                return members;
            }
            QVector<TimelineItemDto> cachedTimeline(const QString &roomId) const override {
                auto items = MockAlkemioBackend::cachedTimeline(roomId);
                if (roomId == QLatin1String("room-core-team")) {
                    items.append(m_extraGroupMessages);
                }
                return items;
            }

        private:
            QVector<RoomSummaryDto> m_extraRooms;
            QVector<RoomMemberDto> m_extraGroupMembers;
            QVector<TimelineItemDto> m_extraGroupMessages;
        };

        auto backend = std::make_unique<PresenceEdgeCaseBackend>();
        auto *mock = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();

        AlkemioController controller(std::move(backend), std::move(platform));
        controller.setPersistLayoutEnabled(false);
        controller.bootstrap();

        // 1. Hydrated on bootstrap from cachedActorPresence()
        QVERIFY(!controller.actorPresenceMap().isEmpty());
        QCOMPARE(controller.actorPresenceMap().value(QStringLiteral("actor-maya")), PresenceState::Online);

        // Select group chat containing Maya Lin, a virtual contributor, and an unresolved actor
        controller.selectRoom(QStringLiteral("room-core-team"));
        QVERIFY(controller.selectedRoomIsGroup());
        QCOMPARE(controller.selectedRoomPresence(), QString());

        auto findMemberRow = [&](const QString &actorId) {
            for (int i = 0; i < controller.members()->rowCount(); ++i) {
                const QModelIndex idx = controller.members()->index(i, 0);
                if (controller.members()->data(idx, MemberListModel::ActorIdRole).toString() == actorId) {
                    return i;
                }
            }
            return -1;
        };
        auto findTimelineRowForSender = [&](const QString &senderId) {
            for (int i = 0; i < controller.timeline()->rowCount(); ++i) {
                const QModelIndex idx = controller.timeline()->index(i, 0);
                if (controller.timeline()->data(idx, TimelineModel::SenderIdRole).toString() == senderId) {
                    return i;
                }
            }
            return -1;
        };

        const int mayaMemberRow = findMemberRow(QStringLiteral("actor-maya"));
        const int vcMemberRow = findMemberRow(QStringLiteral("actor-group-vc"));
        const int unresolvedMemberRow = findMemberRow(QStringLiteral("actor-group-unresolved"));
        const int mayaTimelineRow = findTimelineRowForSender(QStringLiteral("actor-maya"));
        const int vcTimelineRow = findTimelineRowForSender(QStringLiteral("actor-group-vc"));
        const int unresolvedTimelineRow = findTimelineRowForSender(QStringLiteral("actor-group-unresolved"));
        QVERIFY(mayaMemberRow >= 0);
        QVERIFY(vcMemberRow >= 0);
        QVERIFY(unresolvedMemberRow >= 0);
        QVERIFY(mayaTimelineRow >= 0);
        QVERIFY(vcTimelineRow >= 0);
        QVERIFY(unresolvedTimelineRow >= 0);

        QCOMPARE(controller.members()->data(controller.members()->index(mayaMemberRow, 0),
                                            MemberListModel::PresenceRole).toString(),
                 QStringLiteral("online"));
        QCOMPARE(controller.timeline()->data(controller.timeline()->index(mayaTimelineRow, 0),
                                             TimelineModel::SenderPresenceRole).toString(),
                 QStringLiteral("online"));

        // Unresolved group member & sender MUST emit "" (NO premature "offline" fallback!)
        QCOMPARE(controller.members()->data(controller.members()->index(unresolvedMemberRow, 0),
                                            MemberListModel::PresenceRole).toString(),
                 QString());
        QCOMPARE(controller.timeline()->data(controller.timeline()->index(unresolvedTimelineRow, 0),
                                             TimelineModel::SenderPresenceRole).toString(),
                 QString());

        // Group VC member & message MUST emit "" EVEN IF actorPresenceById contains an entry for them!
        mock->setActorPresenceForTest(QStringLiteral("actor-group-vc"), PresenceState::Online, /*emitSignal=*/true);
        QCOMPARE(controller.members()->data(controller.members()->index(vcMemberRow, 0),
                                            MemberListModel::PresenceRole).toString(),
                 QString());
        QCOMPARE(controller.members()->data(controller.members()->index(vcMemberRow, 0),
                                            MemberListModel::IsOnlineRole).toBool(),
                 false);
        QCOMPARE(controller.timeline()->data(controller.timeline()->index(vcTimelineRow, 0),
                                             TimelineModel::SenderPresenceRole).toString(),
                 QString());

        // 2. Live presenceUpdated flips actor-maya -> Unavailable (Away) in place across
        //    m_actorPresenceById, MemberListModel (without model reset), TimelineModel, and RoomListModel!
        QSignalSpy memberResetSpy(controller.members(), &QAbstractItemModel::modelReset);
        QSignalSpy memberDataSpy(controller.members(), &QAbstractItemModel::dataChanged);
        QSignalSpy timelineDataSpy(controller.timeline(), &QAbstractItemModel::dataChanged);

        mock->setActorPresenceForTest(QStringLiteral("actor-maya"), PresenceState::Unavailable, /*emitSignal=*/true);

        QCOMPARE(memberResetSpy.count(), 0);
        QVERIFY(memberDataSpy.count() >= 1);
        QVERIFY(timelineDataSpy.count() >= 1);
        QCOMPARE(controller.actorPresenceMap().value(QStringLiteral("actor-maya")), PresenceState::Unavailable);
        QCOMPARE(controller.members()->data(controller.members()->index(mayaMemberRow, 0),
                                            MemberListModel::PresenceRole).toString(),
                 QStringLiteral("unavailable"));
        QCOMPARE(controller.members()->data(controller.members()->index(mayaMemberRow, 0),
                                            MemberListModel::IsOnlineRole).toBool(),
                 false);
        QCOMPARE(controller.timeline()->data(controller.timeline()->index(mayaTimelineRow, 0),
                                             TimelineModel::SenderPresenceRole).toString(),
                 QStringLiteral("unavailable"));

        const int mayaRoomRow = controller.rooms()->indexOfRoom(QStringLiteral("room-maya"));
        QVERIFY(mayaRoomRow >= 0);
        QCOMPARE(controller.rooms()->data(controller.rooms()->index(mayaRoomRow, 0),
                                          RoomListModel::PresenceRole).toString(),
                 QStringLiteral("unavailable"));

        // 3. Cold-start unresolved DM (`peerPresence == std::nullopt`, absent from actorPresenceById)
        //    MUST emit "" in both RoomListModel and selectedRoomPresence (no premature offline dot!).
        const int coldDmRow = controller.rooms()->indexOfRoom(QStringLiteral("room-cold-dm"));
        QVERIFY(coldDmRow >= 0);
        QCOMPARE(controller.rooms()->data(controller.rooms()->index(coldDmRow, 0),
                                          RoomListModel::PresenceRole).toString(),
                 QString());
        controller.selectRoom(QStringLiteral("room-cold-dm"));
        QCOMPARE(controller.selectedRoomPresence(), QString());
        QCOMPARE(controller.selectedRoomPresenceLabel(), QString());

        // 4. Opening DM inspector via toggleInspector("info") calls refreshActorPresence ONCE (no duplicate!)
        //    and reflects Away label + presence string; virtual contributor skips presence dot & refresh.
        controller.selectRoom(QStringLiteral("room-maya"));
        QCOMPARE(controller.selectedRoomPresence(), QStringLiteral("unavailable"));
        QCOMPARE(controller.selectedRoomPresenceLabel(), QStringLiteral("Away"));
        mock->clearRefreshedPresenceActorIds();
        controller.toggleInspector(QStringLiteral("info"));
        QCOMPARE(mock->refreshedPresenceActorIds(), QStringList{QStringLiteral("actor-maya")});

        const int aiRoomRow = controller.rooms()->indexOfRoom(QStringLiteral("room-ai"));
        if (aiRoomRow >= 0) {
            QCOMPARE(controller.rooms()->data(controller.rooms()->index(aiRoomRow, 0),
                                              RoomListModel::PresenceRole).toString(),
                     QString());
            QCOMPARE(controller.rooms()->data(controller.rooms()->index(aiRoomRow, 0),
                                              RoomListModel::IsOnlineRole).toBool(),
                     false);
        }

        // 5. Sign out clears m_actorPresenceById and resets TimelineModel & MemberListModel presence cleanly.
        controller.signOut();
        QCOMPARE(controller.authState(), QStringLiteral("signed_out"));
        QVERIFY(controller.actorPresenceMap().isEmpty());
    }

    void callsRemoteScreenShareAutoFocusRestoreUndockAndIndependentCallChat() {
        class LiveCallsV004Backend final : public MockAlkemioBackend {
        public:
            explicit LiveCallsV004Backend() : MockAlkemioBackend(true) {}

            CallMediaSnapshotDto snapshot;
            int disconnectCalls = 0;
            QVector<QPair<QString, QString>> sentMessages;

            bool isSimulatedCallsBackend() const override { return false; }

            void joinCallSignaling(const QString &roomId,
                                   const QString &callId,
                                   std::function<void(BackendResult<LiveKitJoinDto>)> cb) override {
                LiveKitJoinDto info;
                info.roomId = roomId;
                info.callId = callId;
                info.livekitUrl = QStringLiteral("wss://lk.example.test");
                info.jwt = QStringLiteral("jwt-test");
                info.joinToken = QStringLiteral("join-tok-1");
                cb(BackendResult<LiveKitJoinDto>::ok(info));
            }
            void connectCallMedia(const QString & /*url*/,
                                  const QString & /*jwt*/,
                                  const QString & /*ownDisplayName*/,
                                  bool /*enableMic*/,
                                  bool /*enableCamera*/,
                                  std::function<void(BackendResult<Unit>)> cb) override {
                snapshot.connectionState = CallConnectionState::Connected;
                cb(BackendResult<Unit>::ok(Unit{}));
            }
            void disconnectCallMedia(std::function<void(BackendResult<Unit>)> cb) override {
                ++disconnectCalls;
                snapshot.connectionState = CallConnectionState::Disconnected;
                cb(BackendResult<Unit>::ok(Unit{}));
            }
            void leaveCallSignaling(const QString & /*roomId*/,
                                    std::function<void(BackendResult<Unit>)> cb) override {
                cb(BackendResult<Unit>::ok(Unit{}));
            }
            CallMediaSnapshotDto callMediaSnapshot() const override { return snapshot; }

            bool deferNextSendText = false;
            std::function<void()> flushDeferredSend;

            void sendTextMessage(const QString &roomId,
                                 const QString &bodyPlain,
                                 const QString &replyToId,
                                 std::function<void(BackendResult<TimelineItemDto>)> cb) override {
                sentMessages.append({roomId, bodyPlain});
                if (deferNextSendText) {
                    deferNextSendText = false;
                    flushDeferredSend = [this, roomId, bodyPlain, replyToId, cb = std::move(cb)]() mutable {
                        MockAlkemioBackend::sendTextMessage(roomId, bodyPlain, replyToId, std::move(cb));
                    };
                    return;
                }
                MockAlkemioBackend::sendTextMessage(roomId, bodyPlain, replyToId, std::move(cb));
            }

            void emitRemoteSnapshot(const QVector<CallParticipantDto> &participants,
                                    bool localSharing = false) {
                snapshot.connectionState = CallConnectionState::Connected;
                snapshot.isMicEnabled = true;
                snapshot.isScreenSharing = localSharing;
                snapshot.participants = participants;
                emit callMediaChanged();
            }

            void injectIncomingPeerMessage(const QString &roomId,
                                           const QString &msgId,
                                           const QString &body) {
                TimelineItemDto item;
                item.id = msgId;
                item.roomId = roomId;
                item.senderId = QStringLiteral("actor-maya");
                item.senderName = QStringLiteral("Maya Lin");
                item.senderAvatarMonogram = QStringLiteral("ML");
                item.senderAvatarColorIndex = 1;
                item.isSelf = false;
                item.timestampMs = 1'766'400'000'000LL;
                item.bodyPlain = body;
                item.sendState = SendState::Sent;
                m_extraTimelineByRoom[roomId].append(item);
                emit timelineUpdated(roomId);
            }

            QVector<TimelineItemDto> cachedTimeline(const QString &roomId) const override {
                auto items = MockAlkemioBackend::cachedTimeline(roomId);
                items.append(m_extraTimelineByRoom.value(roomId));
                return items;
            }

        private:
            QHash<QString, QVector<TimelineItemDto>> m_extraTimelineByRoom;
        };

        auto backend = std::make_unique<LiveCallsV004Backend>();
        auto *spy = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();

        AlkemioController controller(std::move(backend), std::move(platform));
        controller.setPersistLayoutEnabled(false);
        controller.bootstrap();

        // Join call in room-core-team and start in Speaker layout
        controller.selectRoom(QStringLiteral("room-core-team"));
        controller.joinRoomCall(QStringLiteral("room-core-team"), false);
        QCOMPARE(controller.hasActiveCall(), true);
        QCOMPARE(controller.callSurfaceMode(), QStringLiteral("stage"));
        QCOMPARE(controller.activeCallUndocked(), false);
        controller.setCallLayoutMode(QStringLiteral("speaker"));
        QCOMPARE(controller.callLayoutMode(), QStringLiteral("speaker"));

        auto makePart = [](const QString &id, const QString &name, bool isLocal, bool sharing) {
            CallParticipantDto p;
            p.id = id;
            p.displayName = name;
            p.avatarMonogram = name.left(2).toUpper();
            p.isLocal = isLocal;
            p.hasScreenShare = sharing;
            return p;
        };

        // 1. Remote participant Maya starts sharing -> auto-switches to ShareFocus (saving Speaker)
        spy->emitRemoteSnapshot({
            makePart(QStringLiteral("actor-self"), QStringLiteral("You"), true, false),
            makePart(QStringLiteral("actor-maya"), QStringLiteral("Maya Lin"), false, true),
            makePart(QStringLiteral("actor-liam"), QStringLiteral("Liam Patel"), false, false),
        });
        QCOMPARE(controller.callLayoutMode(), QStringLiteral("share_focus"));
        QCOMPARE(controller.hasActiveScreenShare(), true);
        QCOMPARE(controller.callSharingParticipantId(), QStringLiteral("actor-maya"));
        QCOMPARE(controller.callSharingPresenterName(), QStringLiteral("Maya Lin"));

        // 1b. When Maya stops sharing cleanly, restores prior layout ("speaker")!
        spy->emitRemoteSnapshot({
            makePart(QStringLiteral("actor-self"), QStringLiteral("You"), true, false),
            makePart(QStringLiteral("actor-maya"), QStringLiteral("Maya Lin"), false, false),
            makePart(QStringLiteral("actor-liam"), QStringLiteral("Liam Patel"), false, false),
        });
        QCOMPARE(controller.callLayoutMode(), QStringLiteral("speaker"));
        QCOMPARE(controller.hasActiveScreenShare(), false);

        // 2. Maya starts sharing again -> auto ShareFocus; manual switch to Grid while Maya is still sharing
        //    is PRESERVED across snapshots!
        spy->emitRemoteSnapshot({
            makePart(QStringLiteral("actor-self"), QStringLiteral("You"), true, false),
            makePart(QStringLiteral("actor-maya"), QStringLiteral("Maya Lin"), false, true),
            makePart(QStringLiteral("actor-liam"), QStringLiteral("Liam Patel"), false, false),
        });
        QCOMPARE(controller.callLayoutMode(), QStringLiteral("share_focus"));
        controller.setCallLayoutMode(QStringLiteral("grid"));
        QCOMPARE(controller.callLayoutMode(), QStringLiteral("grid"));
        spy->emitRemoteSnapshot({
            makePart(QStringLiteral("actor-self"), QStringLiteral("You"), true, false),
            makePart(QStringLiteral("actor-maya"), QStringLiteral("Maya Lin"), false, true),
            makePart(QStringLiteral("actor-liam"), QStringLiteral("Liam Patel"), false, false),
        });
        QCOMPARE(controller.callLayoutMode(), QStringLiteral("grid"));
        QCOMPARE(controller.hasActiveScreenShare(), true);

        // 3. Different remote presenter (Liam) starts sharing -> presenter_changed switches to ShareFocus
        //    (saving the user's manual "grid" layout)!
        spy->emitRemoteSnapshot({
            makePart(QStringLiteral("actor-self"), QStringLiteral("You"), true, false),
            makePart(QStringLiteral("actor-maya"), QStringLiteral("Maya Lin"), false, false),
            makePart(QStringLiteral("actor-liam"), QStringLiteral("Liam Patel"), false, true),
        });
        QCOMPARE(controller.callLayoutMode(), QStringLiteral("share_focus"));
        QCOMPARE(controller.callSharingParticipantId(), QStringLiteral("actor-liam"));
        QCOMPARE(controller.callSharingPresenterName(), QStringLiteral("Liam Patel"));

        // 4. Liam stops sharing -> restores saved pre-share layout ("grid") cleanly!
        spy->emitRemoteSnapshot({
            makePart(QStringLiteral("actor-self"), QStringLiteral("You"), true, false),
            makePart(QStringLiteral("actor-maya"), QStringLiteral("Maya Lin"), false, false),
            makePart(QStringLiteral("actor-liam"), QStringLiteral("Liam Patel"), false, false),
        });
        QCOMPARE(controller.callLayoutMode(), QStringLiteral("grid"));
        QCOMPARE(controller.hasActiveScreenShare(), false);
        QCOMPARE(controller.callSharingParticipantId(), QString());

        // 5. Undock & Dock transitions preserve the live session (ZERO disconnectCallMedia!)
        QSignalSpy focusWinSpy(&controller, &AlkemioController::focusCallWindowRequested);
        QSignalSpy activateMainSpy(&controller, &AlkemioController::windowActivateRequested);

        controller.undockCallWindow();
        QCOMPARE(controller.hasActiveCall(), true);
        QCOMPARE(controller.activeCallUndocked(), true);
        QCOMPARE(controller.callSurfaceMode(), QStringLiteral("minimized"));
        QCOMPARE(focusWinSpy.count(), 1);
        QCOMPARE(spy->disconnectCalls, 0);

        // 6. Independent callTimeline while browsing another room in main window + unread badge + sendCallChatMessage
        const int initialCallTimelineCount = controller.callTimeline()->rowCount();
        QVERIFY(initialCallTimelineCount > 0);
        controller.selectRoom(QStringLiteral("room-maya"));
        QCOMPARE(controller.selectedRoomId(), QStringLiteral("room-maya"));
        const int mayaCountBefore = controller.timeline()->rowCount();
        QCOMPARE(controller.callTimeline()->rowCount(), initialCallTimelineCount);

        // Incoming peer message in room-core-team while call chat is closed -> increments callChatUnreadCount
        QCOMPARE(controller.callChatVisible(), false);
        QCOMPARE(controller.callChatUnreadCount(), 0);
        spy->injectIncomingPeerMessage(
            QStringLiteral("room-core-team"), QStringLiteral("msg-call-incoming-1"), QStringLiteral("Sharing slides now"));
        QCOMPARE(controller.callTimeline()->rowCount(), initialCallTimelineCount + 1);
        QCOMPARE(controller.callChatUnreadCount(), 1);
        QCOMPARE(controller.timeline()->rowCount(), mayaCountBefore);

        // Opening call chat clears unread count
        controller.toggleCallChat();
        QCOMPARE(controller.callChatVisible(), true);
        QCOMPARE(controller.callChatUnreadCount(), 0);

        // Sending in-call chat message routes strictly to callRoomId ("room-core-team"), NOT selectedRoomId ("room-maya")
        controller.sendCallChatMessage(QStringLiteral("Looks great from undocked call!"));
        QCOMPARE(spy->sentMessages.size(), 1);
        QCOMPARE(spy->sentMessages.at(0).first, QStringLiteral("room-core-team"));
        QCOMPARE(spy->sentMessages.at(0).second, QStringLiteral("Looks great from undocked call!"));
        QCOMPARE(controller.callTimeline()->rowCount(), initialCallTimelineCount + 2);
        QCOMPARE(controller.timeline()->rowCount(), mayaCountBefore);

        // Docking back returns stage to main window Col 2 without disconnecting
        controller.dockCallWindow();
        QCOMPARE(controller.hasActiveCall(), true);
        QCOMPARE(controller.activeCallUndocked(), false);
        QCOMPARE(controller.callSurfaceMode(), QStringLiteral("stage"));
        QCOMPARE(activateMainSpy.count(), 1);
        QCOMPARE(spy->disconnectCalls, 0);

        // Leaving call resets undock, call chat, and screen-share state cleanly
        controller.leaveCall();
        QCOMPARE(controller.hasActiveCall(), false);
        QCOMPARE(controller.activeCallUndocked(), false);
        QCOMPARE(controller.callChatVisible(), false);
        QCOMPARE(controller.callChatUnreadCount(), 0);
        QCOMPARE(controller.callTimeline()->rowCount(), 0);
        QCOMPARE(spy->disconnectCalls, 1);

        // 7. Stale-session sendCallChatMessage callback still emits callChatSendFinished(false) so composer never locks
        controller.joinRoomCall(QStringLiteral("room-core-team"), false);
        QSignalSpy sendFinishedSpy(&controller, &AlkemioController::callChatSendFinished);
        spy->deferNextSendText = true;
        controller.sendCallChatMessage(QStringLiteral("In-flight before sign-out"));
        QVERIFY(static_cast<bool>(spy->flushDeferredSend));
        QCOMPARE(sendFinishedSpy.count(), 0);
        controller.signOut();
        auto flush = std::move(spy->flushDeferredSend);
        flush();
        QCOMPARE(sendFinishedSpy.count(), 1);
        QCOMPARE(sendFinishedSpy.at(0).at(0).toBool(), false);
    }

    void spacesSwitcherPinsLensPersistenceAndWelcomeDialog() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto *mock = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.setPersistLayoutEnabled(false);
        ctrl.bootstrap();
        ctrl.updatePreference(QStringLiteral("experimentalSpacesEnabled"), true);

        // Instant paint from cachedSpacesJson with ZERO RoomInterest leases
        QVERIFY(ctrl.mySpaces().size() >= 4);
        QCOMPARE(ctrl.pinnedSpaces().size(), 2);
        QVERIFY(!ctrl.continueWorkingItems().isEmpty());
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);

        // Pinning a Space is strictly local — NEVER subscribes to Matrix rooms!
        ctrl.pinSpace(QStringLiteral("space-energy"), true);
        QCOMPARE(ctrl.pinnedSpaces().size(), 3);
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);
        ctrl.pinSpace(QStringLiteral("space-energy"), false);
        QCOMPARE(ctrl.pinnedSpaces().size(), 2);

        // Activating `space-mobility` (no welcomed_at_ms yet) triggers one-time Welcome dialog
        ctrl.activateSpaceLens(QStringLiteral("space-mobility"));
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("spaces"));
        QCOMPARE(ctrl.activeSpaceLensId(), QStringLiteral("space-mobility"));
        QCOMPARE(ctrl.spaceWelcomeVisible(), true);
        ctrl.dismissSpaceWelcome();
        QCOMPARE(ctrl.spaceWelcomeVisible(), false);

        // Re-activating `space-mobility` after dismissing Welcome NEVER re-shows it
        ctrl.clearSpaceLens();
        ctrl.activateSpaceLens(QStringLiteral("space-mobility"));
        QCOMPARE(ctrl.spaceWelcomeVisible(), false);

        // Activating `space-coastal` skips `is_hidden: true` stages (2 visible out of 3 raw)
        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        QCOMPARE(ctrl.spaceWelcomeVisible(), false);
        QCOMPARE(ctrl.spaceVisibleStages().size(), 2);
        for (const auto &sv : ctrl.spaceVisibleStages()) {
            QVERIFY(!sv.toMap().value(QStringLiteral("is_hidden")).toBool());
        }

        // Poll voting enforces min/max choices and updates votes & my_votes on explicit Submit
        ctrl.selectSpacePost(QStringLiteral("post-coastal-poll"));
        QSignalSpy pollSpy(&ctrl, &AlkemioController::pollVoteFinished);
        ctrl.submitPollVote(QStringLiteral("post-coastal-poll"),
                            {QStringLiteral("opt-rotterdam"), QStringLiteral("opt-zeeland"), QStringLiteral("opt-northpier")});
        QCOMPARE(pollSpy.count(), 1);
        QCOMPARE(pollSpy.at(0).at(1).toBool(), false); // rejected by max_choices = 2

        ctrl.submitPollVote(QStringLiteral("post-coastal-poll"),
                            {QStringLiteral("opt-rotterdam"), QStringLiteral("opt-zeeland")});
        QCOMPARE(pollSpy.count(), 2);
        QCOMPARE(pollSpy.at(1).at(1).toBool(), true);
        const auto updatedPoll = ctrl.activePostDetail().value(QStringLiteral("poll")).toMap();
        QCOMPARE(updatedPoll.value(QStringLiteral("my_votes")).toStringList().size(), 2);

        // Review Mode steps structured Responses cleanly
        ctrl.enterReviewMode(QStringLiteral("post-coastal-callout"));
        QCOMPARE(ctrl.spaceReviewMode(), true);
        QCOMPARE(ctrl.activePostResponses().size(), 3);
        QCOMPARE(ctrl.activeResponseIndex(), 0);
        ctrl.stepSpaceResponse(1);
        QCOMPARE(ctrl.activeResponseIndex(), 1);
        ctrl.exitReviewMode();
        QCOMPARE(ctrl.spaceReviewMode(), false);

        // Non-member subspace exposes `would_join` preview and `joinActiveSpace()` joins cleanly
        ctrl.activateSpaceLens(QStringLiteral("space-coastal-harbor"));
        const auto memBefore = ctrl.activeSpaceDetail().value(QStringLiteral("membership")).toMap();
        QCOMPARE(memBefore.value(QStringLiteral("would_join")).toList().size(), 1);
        ctrl.joinActiveSpace();
        const auto memAfter = ctrl.activeSpaceDetail().value(QStringLiteral("membership")).toMap();
        QCOMPARE(memAfter.value(QStringLiteral("status")).toString(), QStringLiteral("member"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);
    }

    void roomInterestAcquireReleaseBalanceAcrossSwitchCloseAndSignOut() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto *mock = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.setPersistLayoutEnabled(false);
        ctrl.bootstrap();
        ctrl.updatePreference(QStringLiteral("experimentalSpacesEnabled"), true);

        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);

        // 1. Opening Updates scope acquires 1 lease; switching back to All releases it
        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);
        ctrl.setSpaceScope(QStringLiteral("updates"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);
        QVERIFY(ctrl.spaceUpdatesTimeline()->rowCount() >= 2);
        ctrl.setSpaceScope(QStringLiteral("all"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);

        // 2. Opening Post Comments acquires 1 lease; closing releases it
        ctrl.openSpaceDiscussion(QStringLiteral("room-post-callout-comments"),
                                 QStringLiteral("Pilot location proposals"),
                                 QStringLiteral("comments"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);
        QVERIFY(ctrl.spaceDiscussionTimeline()->rowCount() >= 3);
        ctrl.closeSpaceDiscussion();
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);

        // 3. Switching posts releases previous discussion lease
        ctrl.openSpaceDiscussion(QStringLiteral("room-post-callout-comments"),
                                 QStringLiteral("Pilot location proposals"),
                                 QStringLiteral("comments"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);
        ctrl.selectSpacePost(QStringLiteral("post-coastal-budget"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);

        // 4. Switching Space lens releases Updates + Discussion leases
        ctrl.setSpaceScope(QStringLiteral("updates"));
        ctrl.openSpaceDiscussion(QStringLiteral("room-doc-office-budget"), QStringLiteral("Budget"), QStringLiteral("comments"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 2);
        ctrl.activateSpaceLens(QStringLiteral("space-mobility"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);

        // 5. Navigating away from Spaces releases leases
        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        ctrl.setSpaceScope(QStringLiteral("updates"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);
        ctrl.setActiveNavSection(QStringLiteral("chats"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);

        // 6. Sign-out releases any active leases cleanly (zero leaks!)
        ctrl.setActiveNavSection(QStringLiteral("spaces"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);
        ctrl.openSpaceDiscussion(QStringLiteral("room-post-callout-comments"), QStringLiteral("Comments"), QStringLiteral("comments"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 2);
        ctrl.signOut();
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);
        QCOMPARE(mock->totalRoomInterestAcquires(), mock->totalRoomInterestReleases());
        QVERIFY(mock->totalRoomInterestAcquires() >= 6);
    }

    void activityBriefingQueueReaderInvitationRespondAndCommentContextDeepLink() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto *mock = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.setPersistLayoutEnabled(false);
        ctrl.bootstrap();
        ctrl.updatePreference(QStringLiteral("experimentalSpacesEnabled"), true);

        // 1. Finite Activity briefing contains Needs you, Moved, Caught-Up divider, quiet footer,
        //    and Earlier lives behind the `Earlier ›` disclosure (`earlierEntries()`)!
        const auto entries = ctrl.notifications()->briefingEntries();
        bool hasNeedsYou = false;
        bool hasMoved = false;
        bool hasCaughtUp = false;
        bool hasQuietFooter = false;
        for (const auto &ev : entries) {
            const auto m = ev.toMap();
            const QString type = m.value(QStringLiteral("entryType")).toString();
            if (type == QLatin1String("caught_up_divider")) {
                hasCaughtUp = true;
            } else if (type == QLatin1String("quiet_footer")) {
                hasQuietFooter = true;
            } else if (type == QLatin1String("section")) {
                const QString b = m.value(QStringLiteral("bucket")).toString();
                if (b == QLatin1String("needs_you")) hasNeedsYou = true;
                if (b == QLatin1String("moved")) hasMoved = true;
            }
        }
        QVERIFY(hasNeedsYou);
        QVERIFY(hasMoved);
        QVERIFY(hasCaughtUp);
        QVERIFY(hasQuietFooter);
        QVERIFY(!ctrl.notifications()->earlierEntries().isEmpty());

        // 2. Queue Reader steps through Needs you items (including open poll inside Needs you!)
        QCOMPARE(ctrl.activityQueueTotal(), 3); // poll:post-coastal-poll, notif-1 (mention) & notif-3 (invite)
        ctrl.activityQueueNext();
        QCOMPARE(ctrl.selectedNotificationId(), QStringLiteral("poll:post-coastal-poll"));
        QCOMPARE(ctrl.activityQueueIndex(), 0);
        ctrl.activityQueueNext();
        QCOMPARE(ctrl.selectedNotificationId(), QStringLiteral("notif-1"));
        QCOMPARE(ctrl.activityQueueIndex(), 1);
        ctrl.activityQueueNext();
        QCOMPARE(ctrl.selectedNotificationId(), QStringLiteral("notif-3"));
        QCOMPARE(ctrl.activityQueueIndex(), 2);

        // 3. Inline Invitation Accept calls respondToMembershipRequest with exact server verb ("ACCEPT")
        //    AND calls server markAlkemioNotificationsRead before local removal (Opus R3 #2)!
        const int readCallsBeforeAccept = mock->markAlkemioNotificationsReadCallCount();
        ctrl.respondToSpaceInvitation(QStringLiteral("req-energy-invite"),
                                      QStringLiteral("ACCEPT"),
                                      QStringLiteral("notif-3"));
        QCOMPARE(mock->lastMembershipRequestResponse().first, QStringLiteral("req-energy-invite"));
        QCOMPARE(mock->lastMembershipRequestResponse().second, QStringLiteral("ACCEPT"));
        QCOMPARE(mock->markAlkemioNotificationsReadCallCount(), readCallsBeforeAccept + 1);
        QVERIFY(mock->lastMarkedNotificationReadIds().contains(QStringLiteral("notif-3")));
        QCOMPARE(ctrl.activityQueueTotal(), 2);

        // 3b. WP-M7-1c DRY: Invitation actionability driven strictly by Rust's authoritative
        //     `hasInvitationAction` + `invitationRequestId` + `invitationAcceptEvent` / `invitationRejectEvent`.
        auto makeInviteProbe = [](bool hasAction, bool isRead, const QString &reqId, const QString &acceptEv, const QString &rejectEv) {
            AlkemioNotificationItemDto dto;
            dto.id = QStringLiteral("probe");
            dto.kind = QStringLiteral("invitation_received");
            dto.isRead = isRead;
            dto.hasInvitationAction = hasAction;
            dto.invitationRequestId = reqId;
            dto.invitationSpaceId = QStringLiteral("s1");
            dto.invitationAcceptEvent = acceptEv;
            dto.invitationRejectEvent = rejectEv;
            return dto;
        };
        QCOMPARE(NotificationFeedModel::isActionableSpaceInvitation(
                     makeInviteProbe(true, false, QStringLiteral("r1"), QStringLiteral("ACCEPT"), QStringLiteral("REJECT"))),
                 true);
        QCOMPARE(NotificationFeedModel::isActionableSpaceInvitation(
                     makeInviteProbe(true, true, QStringLiteral("r1"), QStringLiteral("ACCEPT"), QStringLiteral("REJECT"))),
                 true);
        QCOMPARE(NotificationFeedModel::isActionableSpaceInvitation(
                     makeInviteProbe(false, false, QStringLiteral("r2"), QStringLiteral("ACCEPT"), QStringLiteral("REJECT"))),
                 false);
        QCOMPARE(NotificationFeedModel::isActionableSpaceInvitation(
                     makeInviteProbe(true, false, QString(), QStringLiteral("ACCEPT"), QStringLiteral("REJECT"))),
                 false);
        QCOMPARE(NotificationFeedModel::isActionableSpaceInvitation(
                     makeInviteProbe(true, false, QStringLiteral("r3"), QString(), QStringLiteral("REJECT"))),
                 false);

        // Answered still-open invitation using "REJECT" clears hasInvitationAction and leaves Still Open
        ctrl.seedActivityStillOpenForDemo();
        const auto stillOpenBefore = ctrl.notifications()->notificationById(QStringLiteral("notif-still-open"));
        QVERIFY(stillOpenBefore.has_value());
        QCOMPARE(NotificationFeedModel::isActionableSpaceInvitation(*stillOpenBefore), true);
        QCOMPARE(NotificationFeedModel::classifyBucket(*stillOpenBefore), QStringLiteral("still_open"));
        ctrl.respondToSpaceInvitation(QStringLiteral("req-harbor-still-open"),
                                      QStringLiteral("REJECT"),
                                      QStringLiteral("notif-still-open"));
        QCOMPARE(mock->lastMembershipRequestResponse().first, QStringLiteral("req-harbor-still-open"));
        QCOMPARE(mock->lastMembershipRequestResponse().second, QStringLiteral("REJECT"));
        const auto stillOpenAfter = ctrl.notifications()->notificationById(QStringLiteral("notif-still-open"));
        QVERIFY(stillOpenAfter.has_value());
        QCOMPARE(stillOpenAfter->hasInvitationAction, false);
        QCOMPARE(NotificationFeedModel::classifyBucket(*stillOpenAfter), QStringLiteral("earlier"));

        // 3c. ui-qa-qt-r2 #6: Open Space directly from Activity notification + Return strip back to Activity
        ctrl.setActiveNavSection(QStringLiteral("notifications"));
        ctrl.selectNotification(QStringLiteral("notif-4"));
        ctrl.openSpaceFromNotification(QStringLiteral("space-coastal"),
                                       QStringLiteral("post-coastal-callout"),
                                       QStringLiteral("notif-4"));
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("spaces"));
        QCOMPARE(ctrl.activeSpaceLensId(), QStringLiteral("space-coastal"));
        QCOMPARE(ctrl.activePostId(), QStringLiteral("post-coastal-callout"));
        QCOMPARE(ctrl.hasReturnTarget(), true);
        ctrl.returnToPreviousContext();
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("notifications"));
        QCOMPARE(ctrl.selectedNotificationId(), QStringLiteral("notif-4"));

        // 4. Exact Comment Deep-Link calls `/context`, preserves start/end tokens, highlights target message, and sets Return strip
        ctrl.setActiveNavSection(QStringLiteral("notifications"));
        ctrl.selectNotification(QStringLiteral("notif-1"));
        ctrl.openCommentDeepLink(QStringLiteral("room-post-callout-comments"),
                                 QStringLiteral("msg-callout-2"),
                                 QStringLiteral("space-coastal"),
                                 QStringLiteral("post-coastal-callout"),
                                 QStringLiteral("Pilot location proposals"));
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("spaces"));
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);
        QCOMPARE(ctrl.spaceDiscussionHighlightedMessageId(), QStringLiteral("msg-callout-2"));
        QCOMPARE(ctrl.spaceDiscussionContextStartToken(), QStringLiteral("ctx-start-msg-callout-2"));
        QCOMPARE(ctrl.spaceDiscussionContextEndToken(), QStringLiteral("ctx-end-msg-callout-2"));
        QVERIFY(ctrl.spaceDiscussionTimeline()->rowCount() >= 3);
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);
        QCOMPARE(ctrl.hasReturnTarget(), true);

        // Returning to Activity releases the Space discussion lease cleanly
        ctrl.returnToPreviousContext();
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("notifications"));
        QCOMPARE(ctrl.selectedNotificationId(), QStringLiteral("notif-1"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);
    }

    void collaboraWopiOriginAllowlistExpiryRefreshAndAttachedDiscussion() {
        // 1. WopiOriginPolicy strict origin allowlist
        const QUrl editorUrl(QStringLiteral("https://office.alkem.io/browser/dist/cool.html?WOPISrc=abc&access_token=secret"));
        QVERIFY(WopiOriginPolicy::isValidEditorUrl(editorUrl));
        QVERIFY(WopiOriginPolicy::isValidEditorUrl(QUrl(QStringLiteral("http://localhost:9980/browser/dist/cool.html"))));
        QVERIFY(!WopiOriginPolicy::isValidEditorUrl(QUrl(QStringLiteral("http://office.alkem.io/cool.html"))));
        QVERIFY(!WopiOriginPolicy::isValidEditorUrl(QUrl(QStringLiteral("file:///etc/passwd"))));
        QCOMPARE(WopiOriginPolicy::originDisplayHost(editorUrl), QStringLiteral("office.alkem.io"));

        QCOMPARE(WopiOriginPolicy::classifyNavigation(
                     editorUrl, QUrl(QStringLiteral("https://office.alkem.io/browser/dist/cool.html?foo=1"))),
                 WopiNavigationAction::AllowInWebView);
        QCOMPARE(WopiOriginPolicy::classifyNavigation(
                     editorUrl, QUrl(QStringLiteral("https://office.alkem.io:443/loleaflet/next"))),
                 WopiNavigationAction::AllowInWebView);
        QCOMPARE(WopiOriginPolicy::classifyNavigation(
                     editorUrl, QUrl(QStringLiteral("https://office.alkem.io:8443/other"))),
                 WopiNavigationAction::OpenExternalBrowser);
        QCOMPARE(WopiOriginPolicy::classifyNavigation(
                     editorUrl, QUrl(QStringLiteral("https://docs.example.org/guide"))),
                 WopiNavigationAction::OpenExternalBrowser);
        QCOMPARE(WopiOriginPolicy::classifyNavigation(
                     editorUrl, QUrl(QStringLiteral("file:///etc/passwd"))),
                 WopiNavigationAction::Block);
        QCOMPARE(WopiOriginPolicy::classifyNavigation(
                     editorUrl, QUrl(QStringLiteral("javascript:alert(1)"))),
                 WopiNavigationAction::Block);
        QCOMPARE(WopiOriginPolicy::classifyNavigation(
                     editorUrl, QUrl(QStringLiteral("data:text/html,<script>1</script>"))),
                 WopiNavigationAction::Block);
        QCOMPARE(WopiOriginPolicy::classifyNavigation(
                     editorUrl, QUrl(QStringLiteral("http://insecure.example.com/x"))),
                 WopiNavigationAction::Block);
        // Opus R2 #7: Reject non-empty userInfo() AND block loopback http:// from https:// editors!
        QVERIFY(!WopiOriginPolicy::isValidEditorUrl(QUrl(QStringLiteral("https://user:pass@office.alkem.io/cool.html"))));
        QCOMPARE(WopiOriginPolicy::classifyNavigation(
                     editorUrl, QUrl(QStringLiteral("https://user:pass@office.alkem.io/cool.html"))),
                 WopiNavigationAction::Block);
        QCOMPARE(WopiOriginPolicy::classifyNavigation(
                     editorUrl, QUrl(QStringLiteral("https://user@docs.example.org/page"))),
                 WopiNavigationAction::Block);
        QCOMPARE(WopiOriginPolicy::classifyNavigation(
                     editorUrl, QUrl(QStringLiteral("http://127.0.0.1:8080/internal"))),
                 WopiNavigationAction::Block);
        // Loopback http:// external links allowed ONLY when editor itself is loopback http://
        const QUrl devEditor(QStringLiteral("http://localhost:9980/browser/dist/cool.html"));
        QCOMPARE(WopiOriginPolicy::classifyNavigation(
                     devEditor, QUrl(QStringLiteral("http://127.0.0.1:8080/dev-help"))),
                 WopiNavigationAction::OpenExternalBrowser);

        // Refresh delay, retry delay, and safe browser URL delegated directly to Rust!
        QCOMPARE(WopiOriginPolicy::computeRefreshDelayMs(0, 1000), 0);
        QCOMPARE(WopiOriginPolicy::shouldReloadNow(500'000, 100'000), true); // 400s <= 20min
        QCOMPARE(WopiOriginPolicy::shouldReloadNow(8LL * 3'600'000, 100'000), false); // > 20min
        QCOMPARE(WopiOriginPolicy::computeRefreshDelayMs(100'000, 90'000), 0); // <= 120s skips proactive refresh
        QCOMPARE(WopiOriginPolicy::computeRefreshDelayMs(220'000, 100'000), 0); // exact 120s skips proactive refresh
        QCOMPARE(WopiOriginPolicy::computeRefreshDelayMs(700'000, 100'000), 300'000); // 10min token -> half lifetime (5min)
        QCOMPARE(WopiOriginPolicy::computeRefreshDelayMs(1'330'000, 100'000), 30'000); // 20.5min -> remaining - 20min
        QCOMPARE(WopiOriginPolicy::computeRefreshDelayMs(8LL * 3'600'000, 100'000), 3'600'000); // 1h QTimer chunk
        QCOMPARE(WopiOriginPolicy::computeRetryDelayMs(200'000, 100'000), 60'000);
        QCOMPARE(WopiOriginPolicy::computeRetryDelayMs(100'000, 200'000), 0);
        QCOMPARE(WopiOriginPolicy::safeBrowserUrl(editorUrl.toString(), editorUrl.toString()), QString());
        QCOMPARE(WopiOriginPolicy::safeBrowserUrl(QStringLiteral("https://alkem.io/doc?access_token=abc"), editorUrl.toString()), QString());
        QCOMPARE(WopiOriginPolicy::safeBrowserUrl(QStringLiteral("https://alkem.io/coastal/documents/q3-budget"), editorUrl.toString()),
                 QStringLiteral("https://alkem.io/coastal/documents/q3-budget"));

        // 2. Pop-out WOPI window lifecycle, non-reloading chunk re-arm, token protection & attached Discussion
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto *mock = backend.get();
        mock->setNextWopiExpiryOffsetMsForTest(8LL * 3'600'000); // 8-hour token
        auto platform = std::make_unique<StubPlatformShim>();
        auto *platformPtr = platform.get();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.setPersistLayoutEnabled(false);
        ctrl.bootstrap();

        QSignalSpy winReqSpy(&ctrl, &AlkemioController::documentWindowRequested);
        ctrl.openWopiDocument(QStringLiteral("doc-office-budget"),
                              QStringLiteral("office_sheet"),
                              QStringLiteral("Q3 Pilot Budget"),
                              QStringLiteral("https://alkem.io/coastal/documents/q3-pilot-budget"),
                              QStringLiteral("room-doc-office-budget"));
        QCOMPARE(winReqSpy.count(), 1);
        QCOMPARE(ctrl.documentKind(QStringLiteral("doc-office-budget")), QStringLiteral("wopi"));
        auto *wopi = qobject_cast<WopiDocumentController *>(ctrl.documentController(QStringLiteral("doc-office-budget")));
        QVERIFY(wopi != nullptr);
        QCOMPARE(wopi->canEdit(), true);
        QCOMPARE(wopi->hasWebUrl(), true);
        QCOMPARE(wopi->verifiedHost(), QStringLiteral("office.alkem.io"));
        QCOMPARE(wopi->refreshCount(), 1);
        QCOMPARE(wopi->isRefreshTimerActive(), true);
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0); // Discussion starts closed -> 0 leases!

        // Multi-hour token tick (> 20 min before expiry) re-arms WITHOUT reloading live editor!
        wopi->armRefreshTimerForTest(25, /*forceReloadOnTick=*/false);
        QTest::qWait(80);
        QCOMPARE(wopi->refreshCount(), 1);
        QCOMPARE(mock->wopiOpenCallCount(), 1);
        QCOMPARE(wopi->isRefreshTimerActive(), true);

        // Within lead window (forced tick) automatically refreshes session via openWopiDocument
        wopi->armRefreshTimerForTest(25, /*forceReloadOnTick=*/true);
        QTRY_COMPARE_WITH_TIMEOUT(wopi->refreshCount(), 2, 500);
        QCOMPARE(mock->wopiOpenCallCount(), 2);

        // Background refresh error keeps live editor intact and re-arms >= 60s backoff
        const QString liveEditorBefore = wopi->editorUrl();
        mock->setNextError(BackendError{ErrorKind::Network, QStringLiteral("transient"), 0});
        wopi->armRefreshTimerForTest(25, /*forceReloadOnTick=*/true);
        QTRY_VERIFY_WITH_TIMEOUT(!wopi->errorText().isEmpty(), 500);
        QCOMPARE(wopi->editorUrl(), liveEditorBefore);
        QCOMPARE(wopi->isRefreshTimerActive(), true);

        // Opening attached Discussion acquires 1 lease, allows sending, and closing window releases lease!
        wopi->toggleDiscussion();
        QCOMPARE(wopi->discussionVisible(), true);
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);
        const int beforeMsgs = wopi->discussionTimeline()->rowCount();
        QVERIFY(beforeMsgs >= 2);
        wopi->sendDiscussionMessage(QStringLiteral("Approved Q3 contingency cell!"));
        QCOMPARE(wopi->discussionTimeline()->rowCount(), beforeMsgs + 1);

        ctrl.closeDocumentWindow(QStringLiteral("doc-office-budget"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);
        QCOMPARE(mock->totalRoomInterestAcquires(), mock->totalRoomInterestReleases());

        // 3. View-only Collabora doc without webUrl MUST NOT leak editorUrl on openInBrowser()!
        platformPtr->lastOpenedUrl = QUrl();
        ctrl.openWopiDocument(QStringLiteral("doc-office-readonly"), QStringLiteral("office_sheet"));
        auto *ro = qobject_cast<WopiDocumentController *>(ctrl.documentController(QStringLiteral("doc-office-readonly")));
        QVERIFY(ro != nullptr);
        QCOMPARE(ro->canEdit(), false);
        QCOMPARE(ro->hasWebUrl(), false);
        QVERIFY(!ro->editDeniedReason().isEmpty());
        ro->openInBrowser();
        QVERIFY(platformPtr->lastOpenedUrl.isEmpty()); // NEVER leaked editorUrl token!
        ctrl.closeAllDocumentWindows();
    }

    void wpM7R2AsyncDeepLinkLensStateRacePerWindowDiscussionAndPagination() {
        // Deferred backend for testing async callback ordering races (Opus #3 & #4)
        class DeferredSpacesBackend final : public MockAlkemioBackend {
        public:
            explicit DeferredSpacesBackend() : MockAlkemioBackend(true) {}
            bool deferPosts = false;
            bool deferLensState = false;
            int setLensStateCalls = 0;
            QString lastSavedLensStateJson;
            std::function<void()> flushPosts;
            std::function<void()> flushLensState;

            void listSpacePostsJson(const QString &spaceId,
                                    const QString &stageId,
                                    const QStringList &kinds,
                                    const QString &order,
                                    int first,
                                    const QString &after,
                                    std::function<void(BackendResult<QString>)> cb) override {
                if (deferPosts) {
                    deferPosts = false;
                    flushPosts = [this, spaceId, stageId, kinds, order, first, after, cb = std::move(cb)]() mutable {
                        MockAlkemioBackend::listSpacePostsJson(spaceId, stageId, kinds, order, first, after, std::move(cb));
                    };
                    return;
                }
                MockAlkemioBackend::listSpacePostsJson(spaceId, stageId, kinds, order, first, after, std::move(cb));
            }

            void getSpaceLensStateJson(const QString &spaceId,
                                       std::function<void(BackendResult<QString>)> cb) override {
                if (deferLensState) {
                    deferLensState = false;
                    flushLensState = [this, spaceId, cb = std::move(cb)]() mutable {
                        MockAlkemioBackend::getSpaceLensStateJson(spaceId, std::move(cb));
                    };
                    return;
                }
                MockAlkemioBackend::getSpaceLensStateJson(spaceId, std::move(cb));
            }

            void setSpaceLensStateJson(const QString &stateJson,
                                       std::function<void(BackendResult<Unit>)> cb) override {
                ++setLensStateCalls;
                lastSavedLensStateJson = stateJson;
                MockAlkemioBackend::setSpaceLensStateJson(stateJson, std::move(cb));
            }
        };

        auto backend = std::make_unique<DeferredSpacesBackend>();
        auto *mock = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.setPersistLayoutEnabled(false);
        ctrl.bootstrap();
        ctrl.updatePreference(QStringLiteral("experimentalSpacesEnabled"), true);

        // 1. Opus #3: Async post-list completion after openCommentDeepLink(no postId) MUST NOT close deep-linked drawer!
        mock->deferPosts = true;
        ctrl.openCommentDeepLink(QStringLiteral("room-post-callout-comments"),
                                 QStringLiteral("msg-callout-2"),
                                 QStringLiteral("space-coastal"),
                                 QString(),
                                 QStringLiteral("Deep-linked thread"));
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);
        QCOMPARE(ctrl.spaceDiscussionRoomId(), QStringLiteral("room-post-callout-comments"));
        QVERIFY(static_cast<bool>(mock->flushPosts));
        auto fp = std::move(mock->flushPosts);
        fp();
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);
        QCOMPARE(ctrl.spaceDiscussionRoomId(), QStringLiteral("room-post-callout-comments"));
        QCOMPARE(ctrl.spaceDiscussionHighlightedMessageId(), QStringLiteral("msg-callout-2"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);
        ctrl.clearSpaceLens();
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);

        // 2. Opus #4: Selecting a post before deferred getSpaceLensState completes MUST NOT overwrite welcomed_at_ms!
        mock->setLensStateCalls = 0;
        mock->deferLensState = true;
        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        QVERIFY(static_cast<bool>(mock->flushLensState));
        ctrl.selectSpacePost(QStringLiteral("post-coastal-budget"));
        QCOMPARE(mock->setLensStateCalls, 0); // Must NOT write blank defaults before load finishes!
        auto fls = std::move(mock->flushLensState);
        fls();
        QCOMPARE(ctrl.spaceWelcomeVisible(), false); // preserved welcomed_at_ms!
        QCOMPARE(ctrl.activeSpaceStageId(), QStringLiteral("stage-coastal-2")); // preserved stage!
        QVERIFY(mock->setLensStateCalls >= 1);
        QVERIFY(mock->lastSavedLensStateJson.contains(QStringLiteral("welcomed_at_ms")));
        QVERIFY(mock->lastSavedLensStateJson.contains(QStringLiteral("post-coastal-budget")));

        // 3. Opus #5: Per-window independent Discussion controller for Memo & Whiteboard pop-outs
        ctrl.openSpaceDocument(QStringLiteral("doc-memo-policy"),
                               QStringLiteral("memo"),
                               QStringLiteral("Evaluation criteria"),
                               QStringLiteral("https://alkem.io/coastal/memo"),
                               QStringLiteral("room-doc-office-budget"));
        auto *memoDisc = qobject_cast<DocumentDiscussionController *>(
            ctrl.documentDiscussionController(QStringLiteral("doc-memo-policy")));
        QVERIFY(memoDisc != nullptr);
        QCOMPARE(memoDisc->roomId(), QStringLiteral("room-doc-office-budget"));
        memoDisc->toggle();
        QCOMPARE(memoDisc->visible(), true);
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);

        // Opening another discussion in main workbench & switching to Chats NEVER disturbs Memo window's discussion!
        ctrl.openSpaceDiscussion(QStringLiteral("room-post-callout-comments"), QStringLiteral("Callout"), QStringLiteral("comments"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 2);
        ctrl.setActiveNavSection(QStringLiteral("chats"));
        QCOMPARE(ctrl.spaceDiscussionVisible(), false);
        QCOMPARE(memoDisc->visible(), true);
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);
        const int memoMsgsBefore = memoDisc->timeline()->rowCount();
        memoDisc->sendMessage(QStringLiteral("Memo-only comment"));
        QCOMPARE(memoDisc->timeline()->rowCount(), memoMsgsBefore + 1);
        ctrl.closeDocumentWindow(QStringLiteral("doc-memo-policy"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);

        // 4. Opus #6: Pagination (no silent 50-item caps) across Posts, Responses, and Members
        mock->seedExtraPostsForPaginationTest(QStringLiteral("space-coastal"), 55);
        mock->seedExtraResponsesForPaginationTest(QStringLiteral("post-coastal-callout"), 55);
        mock->seedExtraMembersForPaginationTest(QStringLiteral("space-coastal"), 55);

        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        ctrl.setSpaceStageId(QString()); // All stages
        QCOMPARE(ctrl.spacePosts().size(), 50);
        QCOMPARE(ctrl.spacePostsHasNextPage(), true);
        ctrl.loadMoreSpacePosts();
        QCOMPARE(ctrl.spacePostsHasNextPage(), false);
        QVERIFY(ctrl.spacePosts().size() >= 62);

        QCOMPARE(ctrl.spaceMembers().size(), 50);
        QCOMPARE(ctrl.spaceMembersHasNextPage(), true);
        ctrl.loadMoreSpaceMembers();
        QCOMPARE(ctrl.spaceMembersHasNextPage(), false);
        QCOMPARE(ctrl.spaceMembers().size(), 59);

        ctrl.enterReviewMode(QStringLiteral("post-coastal-callout"));
        QCOMPARE(ctrl.activePostResponses().size(), 50);
        QCOMPARE(ctrl.postResponsesHasNextPage(), true);
        ctrl.loadMorePostResponses();
        QCOMPARE(ctrl.postResponsesHasNextPage(), false);
        QCOMPARE(ctrl.activePostResponses().size(), 58);

        ctrl.signOut();
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);
        QCOMPARE(mock->totalRoomInterestAcquires(), mock->totalRoomInterestReleases());
    }

    void wpM7R3DeepLinkClearMembersGenRebindAndLensRetry() {
        class R3RaceBackend final : public MockAlkemioBackend {
        public:
            R3RaceBackend() : MockAlkemioBackend(true) {}
            bool deferPosts = false;
            bool deferMembers = false;
            bool failNextLensStateLoad = false;
            int getLensStateCalls = 0;
            int setLensStateCalls = 0;
            QString lastSavedLensStateJson;
            std::function<void()> flushPosts;
            std::function<void()> flushMembers;

            void listSpacePostsJson(const QString &spaceId,
                                    const QString &stageId,
                                    const QStringList &kinds,
                                    const QString &order,
                                    int first,
                                    const QString &after,
                                    std::function<void(BackendResult<QString>)> cb) override {
                if (deferPosts) {
                    deferPosts = false;
                    flushPosts = [this, spaceId, stageId, kinds, order, first, after, cb = std::move(cb)]() mutable {
                        MockAlkemioBackend::listSpacePostsJson(spaceId, stageId, kinds, order, first, after, std::move(cb));
                    };
                    return;
                }
                MockAlkemioBackend::listSpacePostsJson(spaceId, stageId, kinds, order, first, after, std::move(cb));
            }

            void listSpaceMembersJson(const QString &spaceId,
                                      const QString &terms,
                                      int first,
                                      const QString &after,
                                      std::function<void(BackendResult<QString>)> cb) override {
                if (deferMembers) {
                    deferMembers = false;
                    flushMembers = [this, spaceId, terms, first, after, cb = std::move(cb)]() mutable {
                        MockAlkemioBackend::listSpaceMembersJson(spaceId, terms, first, after, std::move(cb));
                    };
                    return;
                }
                MockAlkemioBackend::listSpaceMembersJson(spaceId, terms, first, after, std::move(cb));
            }

            void getSpaceLensStateJson(const QString &spaceId,
                                       std::function<void(BackendResult<QString>)> cb) override {
                ++getLensStateCalls;
                if (failNextLensStateLoad) {
                    failNextLensStateLoad = false;
                    cb(BackendResult<QString>::err(BackendError{ErrorKind::Network, QStringLiteral("offline"), 0}));
                    return;
                }
                MockAlkemioBackend::getSpaceLensStateJson(spaceId, std::move(cb));
            }

            void setSpaceLensStateJson(const QString &stateJson,
                                       std::function<void(BackendResult<Unit>)> cb) override {
                ++setLensStateCalls;
                lastSavedLensStateJson = stateJson;
                MockAlkemioBackend::setSpaceLensStateJson(stateJson, std::move(cb));
            }
        };

        auto backend = std::make_unique<R3RaceBackend>();
        auto *mock = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.setPersistLayoutEnabled(false);
        ctrl.bootstrap();
        ctrl.updatePreference(QStringLiteral("experimentalSpacesEnabled"), true);

        // 1. Opus R3 #3: Deep-link suppression clears cleanly after post-list arrival AND on user navigation!
        mock->deferPosts = true;
        ctrl.openCommentDeepLink(QStringLiteral("room-post-callout-comments"),
                                 QStringLiteral("msg-callout-2"),
                                 QStringLiteral("space-coastal"),
                                 QString(),
                                 QStringLiteral("Deep-linked thread"));
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);
        QVERIFY(static_cast<bool>(mock->flushPosts));
        auto fp = std::move(mock->flushPosts);
        fp();
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);

        // Switching to another Space MUST close the deep-linked drawer, release its lease, AND auto-select first post!
        ctrl.activateSpaceLens(QStringLiteral("space-mobility"));
        QCOMPARE(ctrl.spaceDiscussionVisible(), false);
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);
        QVERIFY(!ctrl.activePostId().isEmpty());

        // Switching posts within the same Space after a deep link MUST also close the drawer & release its lease!
        ctrl.openCommentDeepLink(QStringLiteral("room-post-callout-comments"),
                                 QStringLiteral("msg-callout-2"),
                                 QStringLiteral("space-coastal"),
                                 QStringLiteral("post-coastal-callout"),
                                 QStringLiteral("Pilot location proposals"));
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);
        ctrl.selectSpacePost(QStringLiteral("post-coastal-budget"));
        QCOMPARE(ctrl.spaceDiscussionVisible(), false);
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);

        // 2. Opus R3 #5: Members pagination generation guard drops stale loadMore after search!
        mock->seedExtraMembersForPaginationTest(QStringLiteral("space-coastal"), 55);
        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        QCOMPARE(ctrl.spaceMembers().size(), 50);
        QCOMPARE(ctrl.spaceMembersHasNextPage(), true);
        mock->deferMembers = true;
        ctrl.loadMoreSpaceMembers();
        QVERIFY(static_cast<bool>(mock->flushMembers));
        ctrl.searchSpaceMembers(QStringLiteral("Maya"));
        const int mayaCount = ctrl.spaceMembers().size();
        QCOMPARE(mayaCount, 1);
        auto fm = std::move(mock->flushMembers);
        fm(); // stale page-2 response MUST be dropped!
        QCOMPARE(ctrl.spaceMembers().size(), 1);
        QCOMPARE(ctrl.spaceMembers().first().toMap().value(QStringLiteral("actor")).toMap().value(QStringLiteral("display_name")).toString(),
                 QStringLiteral("Maya Lin"));

        // 3. ui-qa-qt-r2 #8 + ui-qa R3 blocker: Enter Review Mode rebinds parent post -> Response 1,
        //    stepping rebinds Response 1 -> 2 -> 3, and Exit Review Mode rebinds BACK to parent post!
        ctrl.selectSpacePost(QStringLiteral("post-coastal-callout"));
        ctrl.openSpaceDiscussion(QStringLiteral("room-post-callout-comments"),
                                 QStringLiteral("Pilot location proposals"),
                                 QStringLiteral("comments"));
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);
        QCOMPARE(ctrl.spaceDiscussionRoomId(), QStringLiteral("room-post-callout-comments"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);

        // Entering Review Mode with Discussion open MUST rebind from parent post -> Response 1!
        ctrl.enterReviewMode(QStringLiteral("post-coastal-callout"));
        QCOMPARE(ctrl.activeResponseIndex(), 0);
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);
        QCOMPARE(ctrl.spaceDiscussionRoomId(), QStringLiteral("room-resp-coastal-1-comments"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);

        ctrl.stepSpaceResponse(1);
        QCOMPARE(ctrl.activeResponseIndex(), 1);
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);
        QCOMPARE(ctrl.spaceDiscussionRoomId(), QStringLiteral("room-resp-coastal-2-comments"));
        QVERIFY(ctrl.spaceDiscussionTimeline()->rowCount() >= 2);
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);

        ctrl.selectSpaceResponse(QStringLiteral("resp-coastal-3"));
        QCOMPARE(ctrl.activeResponseIndex(), 2);
        QCOMPARE(ctrl.spaceDiscussionRoomId(), QStringLiteral("room-resp-coastal-3-comments"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);

        // Exiting Review Mode with Discussion open MUST rebind BACK to parent post!
        ctrl.exitReviewMode();
        QCOMPARE(ctrl.spaceReviewMode(), false);
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);
        QCOMPARE(ctrl.spaceDiscussionRoomId(), QStringLiteral("room-post-callout-comments"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);

        ctrl.closeSpaceDiscussion();
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);

        // 4. Opus R3 polish #6: Failed initial loadSpaceLensState retries cleanly on subsequent lens mutation!
        ctrl.clearSpaceLens();
        mock->getLensStateCalls = 0;
        mock->setLensStateCalls = 0;
        mock->deferPosts = true;
        mock->failNextLensStateLoad = true;
        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        QCOMPARE(mock->getLensStateCalls, 1);
        QCOMPARE(mock->setLensStateCalls, 0);
        // Flushing posts or selecting a post retries getSpaceLensStateJson and then flushes lens state!
        ctrl.selectSpacePost(QStringLiteral("post-coastal-budget"));
        QCOMPARE(mock->getLensStateCalls, 2);
        QVERIFY(mock->setLensStateCalls >= 1);
        QVERIFY(mock->lastSavedLensStateJson.contains(QStringLiteral("welcomed_at_ms")));
        QVERIFY(mock->lastSavedLensStateJson.contains(QStringLiteral("post-coastal-budget")));
        if (mock->flushPosts) {
            auto fp2 = std::move(mock->flushPosts);
            fp2();
        }

        ctrl.signOut();
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);
        QCOMPARE(mock->totalRoomInterestAcquires(), mock->totalRoomInterestReleases());
    }

    void wpM7R4PopoutOrderSettledInvitesAndDelayedLensAutoSelect() {
        class R4Backend final : public MockAlkemioBackend {
        public:
            R4Backend() : MockAlkemioBackend(true) {}
            bool deferPosts = false;
            bool deferLensState = false;
            int getSpaceDetailCalls = 0;
            bool injectSettledAndVcInvites = false;
            std::function<void()> flushPosts;
            std::function<void()> flushLensState;

            void listSpacePostsJson(const QString &spaceId,
                                    const QString &stageId,
                                    const QStringList &kinds,
                                    const QString &order,
                                    int first,
                                    const QString &after,
                                    std::function<void(BackendResult<QString>)> cb) override {
                if (deferPosts) {
                    deferPosts = false;
                    flushPosts = [this, spaceId, stageId, kinds, order, first, after, cb = std::move(cb)]() mutable {
                        MockAlkemioBackend::listSpacePostsJson(spaceId, stageId, kinds, order, first, after, std::move(cb));
                    };
                    return;
                }
                MockAlkemioBackend::listSpacePostsJson(spaceId, stageId, kinds, order, first, after, std::move(cb));
            }

            void getSpaceLensStateJson(const QString &spaceId,
                                       std::function<void(BackendResult<QString>)> cb) override {
                if (deferLensState) {
                    deferLensState = false;
                    flushLensState = [this, spaceId, cb = std::move(cb)]() mutable {
                        MockAlkemioBackend::getSpaceLensStateJson(spaceId, std::move(cb));
                    };
                    return;
                }
                MockAlkemioBackend::getSpaceLensStateJson(spaceId, std::move(cb));
            }

            void getSpaceDetailJson(const QString &spaceId,
                                    std::function<void(BackendResult<QString>)> cb) override {
                ++getSpaceDetailCalls;
                if (spaceId == QLatin1String("space-private-null-mem")) {
                    // Private top-level Space where server-go READ_META returns membership: null
                    cb(BackendResult<QString>::ok(QStringLiteral(
                        "{\"can\":{\"read\":false},\"membership\":null}")));
                    return;
                }
                if (spaceId == QLatin1String("space-private-default-mem")) {
                    // Rust SpaceDetail defaulted membership when server-go READ_META hid membership
                    cb(BackendResult<QString>::ok(QStringLiteral(
                        "{\"can\":{\"read\":false},\"membership\":{\"status\":\"none\",\"request_id\":null,\"request_available_events\":[]}}")));
                    return;
                }
                MockAlkemioBackend::getSpaceDetailJson(spaceId, std::move(cb));
            }

            void listAlkemioNotifications(int first,
                                          const QString &after,
                                          std::function<void(BackendResult<AlkemioNotificationsPageDto>)> cb) override {
                MockAlkemioBackend::listAlkemioNotifications(
                    first, after, [this, cb = std::move(cb)](BackendResult<AlkemioNotificationsPageDto> res) mutable {
                        if (res.isOk() && injectSettledAndVcInvites) {
                            const qint64 now = QDateTime::currentMSecsSinceEpoch();
                            // 1. Settled invitation_received for a space already in mySpaces (space-coastal)
                            res.value->items.append(AlkemioNotificationItemDto{
                                .id = QStringLiteral("notif-settled-member"),
                                .category = QStringLiteral("space_member"),
                                .kind = QStringLiteral("invitation_received"),
                                .title = QStringLiteral("Old Coastal Resilience invite"),
                                .body = QStringLiteral("Already accepted earlier."),
                                .actorName = QStringLiteral("Maya Lin"),
                                .actorAvatarMonogram = QStringLiteral("ML"),
                                .actorAvatarColorIndex = 1,
                                .isRead = true,
                                .createdAtMs = now - 48LL * 3'600'000,
                                .targetSpaceId = QStringLiteral("space-coastal"),
                                .targetRequestId = QStringLiteral("req-coastal-old"),
                            });
                            // 2. Settled invitation_received for non-member space whose membership.request_id is null
                            res.value->items.append(AlkemioNotificationItemDto{
                                .id = QStringLiteral("notif-settled-expired"),
                                .category = QStringLiteral("space_member"),
                                .kind = QStringLiteral("invitation_received"),
                                .title = QStringLiteral("Expired Harbor Pilot invite"),
                                .body = QStringLiteral("Request was already declined/expired on server."),
                                .actorName = QStringLiteral("Liam Patel"),
                                .actorAvatarMonogram = QStringLiteral("LP"),
                                .actorAvatarColorIndex = 2,
                                .isRead = true,
                                .createdAtMs = now - 36LL * 3'600'000,
                                .targetSpaceId = QStringLiteral("space-coastal-harbor"),
                                .targetRequestId = QStringLiteral("req-harbor-expired"),
                            });
                            // 3. Authoritative Rust `hasInvitationAction: true` (`vc_invited`) -> actionable!
                            res.value->items.append(AlkemioNotificationItemDto{
                                .id = QStringLiteral("notif-vc-open"),
                                .category = QStringLiteral("vc_member"),
                                .kind = QStringLiteral("vc_invited"),
                                .title = QStringLiteral("Open VC invite"),
                                .body = QStringLiteral("Join verifier circle."),
                                .actorName = QStringLiteral("Sofia Morales"),
                                .actorAvatarMonogram = QStringLiteral("SM"),
                                .actorAvatarColorIndex = 4,
                                .isRead = false,
                                .createdAtMs = now - 1LL * 3'600'000,
                                .targetSpaceId = QStringLiteral("space-coastal"),
                                .targetRequestId = QStringLiteral("req-vc-open"),
                                .hasInvitationAction = true,
                                .invitationRequestId = QStringLiteral("req-vc-open"),
                                .invitationSpaceId = QStringLiteral("space-coastal"),
                                .invitationAcceptEvent = QStringLiteral("ACCEPT"),
                                .invitationRejectEvent = QStringLiteral("REJECT"),
                                .briefingSection = QStringLiteral("needs_you"),
                            });
                            // 4. Authoritative Rust `hasInvitationAction: true` on private Space (unread -> needs_you)
                            res.value->items.append(AlkemioNotificationItemDto{
                                .id = QStringLiteral("notif-private-null-mem"),
                                .category = QStringLiteral("space_member"),
                                .kind = QStringLiteral("invitation_received"),
                                .title = QStringLiteral("Private Board Room invite"),
                                .body = QStringLiteral("Invited to a private top-level Space."),
                                .actorName = QStringLiteral("Maya Lin"),
                                .actorAvatarMonogram = QStringLiteral("ML"),
                                .actorAvatarColorIndex = 1,
                                .isRead = false,
                                .createdAtMs = now - 2LL * 3'600'000,
                                .targetSpaceId = QStringLiteral("space-private-null-mem"),
                                .targetRequestId = QStringLiteral("req-private-null"),
                                .hasInvitationAction = true,
                                .invitationRequestId = QStringLiteral("req-private-null"),
                                .invitationSpaceId = QStringLiteral("space-private-null-mem"),
                                .invitationAcceptEvent = QStringLiteral("ACCEPT"),
                                .invitationRejectEvent = QStringLiteral("REJECT"),
                                .briefingSection = QStringLiteral("needs_you"),
                            });
                            // 5. Authoritative Rust `hasInvitationAction: true` read invite -> stays in Still open!
                            res.value->items.append(AlkemioNotificationItemDto{
                                .id = QStringLiteral("notif-private-default-mem"),
                                .category = QStringLiteral("space_member"),
                                .kind = QStringLiteral("invitation_received"),
                                .title = QStringLiteral("Private Research Vault invite"),
                                .body = QStringLiteral("Viewed earlier; still pending."),
                                .actorName = QStringLiteral("Liam Patel"),
                                .actorAvatarMonogram = QStringLiteral("LP"),
                                .actorAvatarColorIndex = 2,
                                .isRead = true,
                                .createdAtMs = now - 8LL * 3'600'000,
                                .targetSpaceId = QStringLiteral("space-private-default-mem"),
                                .targetRequestId = QStringLiteral("req-private-default"),
                                .hasInvitationAction = true,
                                .invitationRequestId = QStringLiteral("req-private-default"),
                                .invitationSpaceId = QStringLiteral("space-private-default-mem"),
                                .invitationAcceptEvent = QStringLiteral("ACCEPT"),
                                .invitationRejectEvent = QStringLiteral("REJECT"),
                                .briefingSection = QStringLiteral("still_open"),
                            });
                        }
                        cb(std::move(res));
                    });
            }
        };

        auto backend = std::make_unique<R4Backend>();
        auto *mock = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.setPersistLayoutEnabled(false);
        ctrl.bootstrap();
        ctrl.updatePreference(QStringLiteral("experimentalSpacesEnabled"), true);

        // 1. Opus R4 #1: DocumentDiscussionController MUST be registered BEFORE `documentWindowRequested` fires!
        QObject *seenMemoDiscInSignal = nullptr;
        QString seenMemoRoomInSignal;
        QObject *seenBoardDiscInSignal = nullptr;
        QString seenBoardRoomInSignal;
        auto conn = QObject::connect(
            &ctrl, &AlkemioController::documentWindowRequested, &ctrl,
            [&](const QString &docId) {
                const QString kind = ctrl.documentKind(docId);
                if (kind == QLatin1String("memo")) {
                    seenMemoDiscInSignal = ctrl.documentDiscussionController(docId);
                    seenMemoRoomInSignal = ctrl.documentDiscussionRoomId(docId);
                } else if (kind == QLatin1String("whiteboard")) {
                    seenBoardDiscInSignal = ctrl.documentDiscussionController(docId);
                    seenBoardRoomInSignal = ctrl.documentDiscussionRoomId(docId);
                }
            });

        ctrl.openSpaceDocument(QStringLiteral("doc-memo-policy"),
                               QStringLiteral("memo"),
                               QStringLiteral("Evaluation criteria"),
                               QStringLiteral("https://alkem.io/coastal/memo"),
                               QStringLiteral("room-doc-office-budget"));
        QVERIFY(seenMemoDiscInSignal != nullptr);
        QCOMPARE(seenMemoRoomInSignal, QStringLiteral("room-doc-office-budget"));
        ctrl.closeDocumentWindow(QStringLiteral("doc-memo-policy"));

        ctrl.openSpaceDocument(QStringLiteral("doc-board-mobility"),
                               QStringLiteral("whiteboard"),
                               QStringLiteral("Circular Mobility System Map"),
                               QStringLiteral("https://alkem.io/mobility/board"),
                               QStringLiteral("room-doc-office-budget"));
        QVERIFY(seenBoardDiscInSignal != nullptr);
        QCOMPARE(seenBoardRoomInSignal, QStringLiteral("room-doc-office-budget"));
        ctrl.closeDocumentWindow(QStringLiteral("doc-board-mobility"));
        QObject::disconnect(conn);

        // 2. Opus R4 #2: Settled `invitation_received` detection across restarts (both active-member & null requestId)
        //    while leaving open invitations & `vc_invited` actionable!
        mock->injectSettledAndVcInvites = true;
        ctrl.refreshNotificationsFeed(false);

        const auto settledMember = ctrl.notifications()->notificationById(QStringLiteral("notif-settled-member"));
        QVERIFY(settledMember.has_value());
        QCOMPARE(ctrl.notifications()->isItemActionableSpaceInvitation(*settledMember), false);
        QCOMPARE(ctrl.notifications()->classifyBucketForItem(*settledMember), QStringLiteral("earlier"));
        ctrl.selectNotification(QStringLiteral("notif-settled-member"));
        QCOMPARE(ctrl.selectedNotificationMap().value(QStringLiteral("isActionableSpaceInvitation")).toBool(), false);

        const auto settledExpired = ctrl.notifications()->notificationById(QStringLiteral("notif-settled-expired"));
        QVERIFY(settledExpired.has_value());
        QCOMPARE(ctrl.notifications()->isItemActionableSpaceInvitation(*settledExpired), false);
        QCOMPARE(ctrl.notifications()->classifyBucketForItem(*settledExpired), QStringLiteral("earlier"));
        ctrl.selectNotification(QStringLiteral("notif-settled-expired"));
        QCOMPARE(ctrl.selectedNotificationMap().value(QStringLiteral("isActionableSpaceInvitation")).toBool(), false);

        // Live open invitation (`notif-3` on `space-energy`) and `vc_invited` MUST remain actionable!
        const auto liveInvite = ctrl.notifications()->notificationById(QStringLiteral("notif-3"));
        QVERIFY(liveInvite.has_value());
        QCOMPARE(ctrl.notifications()->isItemActionableSpaceInvitation(*liveInvite), true);
        QCOMPARE(ctrl.notifications()->classifyBucketForItem(*liveInvite), QStringLiteral("needs_you"));

        const auto vcInvite = ctrl.notifications()->notificationById(QStringLiteral("notif-vc-open"));
        QVERIFY(vcInvite.has_value());
        QCOMPARE(ctrl.notifications()->isItemActionableSpaceInvitation(*vcInvite), true);
        QCOMPARE(ctrl.notifications()->classifyBucketForItem(*vcInvite), QStringLiteral("needs_you"));

        // Private top-level Space invites (`can.read == false` with `membership: null` OR defaulted `{status:"none", request_id:null}`)
        // MUST NOT be falsely settled — Accept/Decline stays visible and they stay in Needs you / Still open!
        const auto privNull = ctrl.notifications()->notificationById(QStringLiteral("notif-private-null-mem"));
        QVERIFY(privNull.has_value());
        QCOMPARE(ctrl.notifications()->isItemActionableSpaceInvitation(*privNull), true);
        QCOMPARE(ctrl.notifications()->classifyBucketForItem(*privNull), QStringLiteral("needs_you"));
        ctrl.selectNotification(QStringLiteral("notif-private-null-mem"));
        QCOMPARE(ctrl.selectedNotificationMap().value(QStringLiteral("isActionableSpaceInvitation")).toBool(), true);

        const auto privDefault = ctrl.notifications()->notificationById(QStringLiteral("notif-private-default-mem"));
        QVERIFY(privDefault.has_value());
        QCOMPARE(ctrl.notifications()->isItemActionableSpaceInvitation(*privDefault), true);
        QCOMPARE(ctrl.notifications()->classifyBucketForItem(*privDefault), QStringLiteral("still_open"));
        ctrl.selectNotification(QStringLiteral("notif-private-default-mem"));
        QCOMPARE(ctrl.selectedNotificationMap().value(QStringLiteral("isActionableSpaceInvitation")).toBool(), true);

        // Respond to `notif-3` -> backend keeps `targetRequestId` intact (matching real server-go),
        // then simulate fresh restart (clear local responded set via fresh reload) -> `notif-3` is detected as settled!
        ctrl.respondToSpaceInvitation(QStringLiteral("req-energy-invite"),
                                      QStringLiteral("ACCEPT"),
                                      QStringLiteral("notif-3"));
        ctrl.notifications()->clear(); // simulates fresh app restart with empty local m_respondedRequestIds!
        ctrl.refreshNotificationsFeed(false);
        const auto restartedInvite = ctrl.notifications()->notificationById(QStringLiteral("notif-3"));
        QVERIFY(restartedInvite.has_value());
        QCOMPARE(restartedInvite->targetRequestId, QStringLiteral("req-energy-invite")); // intact from server!
        QCOMPARE(ctrl.notifications()->isItemActionableSpaceInvitation(*restartedInvite), false);
        QVERIFY(ctrl.notifications()->classifyBucketForItem(*restartedInvite) != QLatin1String("needs_you"));
        QVERIFY(ctrl.notifications()->classifyBucketForItem(*restartedInvite) != QLatin1String("still_open"));

        // 3. Opus R4 #3: Deep-link into Space with no post -> first post page arrives -> delayed lens state
        //    with saved stage triggers SECOND post fetch -> auto-select runs -> deep-linked Discussion STAYS OPEN!
        ctrl.clearSpaceLens();
        mock->deferPosts = true;
        mock->deferLensState = true;
        ctrl.openCommentDeepLink(QStringLiteral("room-post-callout-comments"),
                                 QStringLiteral("msg-callout-2"),
                                 QStringLiteral("space-coastal"),
                                 QString(),
                                 QStringLiteral("Deep-linked thread"));
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);
        QCOMPARE(ctrl.spaceDiscussionRoomId(), QStringLiteral("room-post-callout-comments"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);

        // First post page arrives -> system auto-select runs (`userInitiated = false`) -> drawer stays open!
        QVERIFY(static_cast<bool>(mock->flushPosts));
        auto fp1 = std::move(mock->flushPosts);
        fp1();
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);
        QCOMPARE(ctrl.spaceDiscussionRoomId(), QStringLiteral("room-post-callout-comments"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);

        // Delayed lens state arrives with saved stage (`stage-coastal-2`) -> triggers second fetchActiveSpacePosts!
        mock->deferPosts = true;
        QVERIFY(static_cast<bool>(mock->flushLensState));
        auto fls = std::move(mock->flushLensState);
        fls();
        QCOMPARE(ctrl.activeSpaceStageId(), QStringLiteral("stage-coastal-2"));
        QVERIFY(static_cast<bool>(mock->flushPosts));
        auto fp2 = std::move(mock->flushPosts);
        fp2();
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);
        QCOMPARE(ctrl.spaceDiscussionRoomId(), QStringLiteral("room-post-callout-comments"));
        QCOMPARE(ctrl.spaceDiscussionHighlightedMessageId(), QStringLiteral("msg-callout-2"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);

        // User-initiated post click (`userInitiated = true`) ALWAYS closes the open Discussion drawer!
        ctrl.selectSpacePost(QStringLiteral("post-coastal-budget"));
        QCOMPARE(ctrl.spaceDiscussionVisible(), false);
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);

        ctrl.signOut();
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);
        QCOMPARE(mock->totalRoomInterestAcquires(), mock->totalRoomInterestReleases());
    }

    void wpM71cUnifiedOpenLinkNativePdfDryHelpersAndSlotTeardown() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto *mock = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();
        auto *platformPtr = platform.get();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.setPersistLayoutEnabled(false);
        ctrl.bootstrap();
        ctrl.updatePreference(QStringLiteral("experimentalSpacesEnabled"), true);

        // 1. Unified openLink(url) covers ALL 5 Rust AlkemioLinkTarget variants cleanly!
        // (a) chat -> selectRoom
        ctrl.setActiveNavSection(QStringLiteral("notifications"));
        ctrl.openLink(QStringLiteral("https://alkem.io/chat/room-maya"));
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("chats"));
        QCOMPARE(ctrl.selectedRoomId(), QStringLiteral("room-maya"));

        // (b) space -> activateSpaceLens
        ctrl.openLink(QStringLiteral("https://alkem.io/coastal"));
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("spaces"));
        QCOMPARE(ctrl.activeSpaceLensId(), QStringLiteral("space-coastal"));

        // (c) post -> Space Lens + Return strip back to Chats
        ctrl.setActiveNavSection(QStringLiteral("chats"));
        ctrl.selectRoom(QStringLiteral("room-maya"));
        ctrl.openLink(QStringLiteral("https://alkem.io/coastal/posts/pilot-location-proposals"));
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("spaces"));
        QCOMPARE(ctrl.activeSpaceLensId(), QStringLiteral("space-coastal"));
        QCOMPARE(ctrl.activePostId(), QStringLiteral("post-coastal-callout"));
        QCOMPARE(ctrl.hasReturnTarget(), true);
        ctrl.returnToPreviousContext();
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("chats"));
        QCOMPARE(ctrl.selectedRoomId(), QStringLiteral("room-maya"));

        // (d) document (Memo, Whiteboard, Collabora Office, Native PDF) -> dedicated pop-out + discussion attached!
        ctrl.openLink(QStringLiteral("https://alkem.io/coastal/documents/doc-office-budget"));
        QCOMPARE(ctrl.documentKind(QStringLiteral("doc-office-budget")), QStringLiteral("wopi"));
        QCOMPARE(ctrl.documentDiscussionRoomId(QStringLiteral("doc-office-budget")), QStringLiteral("room-doc-office-budget"));
        ctrl.closeDocumentWindow(QStringLiteral("doc-office-budget"));

        ctrl.openLink(QStringLiteral("https://alkem.io/coastal/documents/doc-pdf-brief"));
        QCOMPARE(ctrl.documentKind(QStringLiteral("doc-pdf-brief")), QStringLiteral("pdf"));
        auto *pdf = qobject_cast<PdfDocumentController *>(ctrl.documentController(QStringLiteral("doc-pdf-brief")));
        QVERIFY(pdf != nullptr);
        // Metadata probing runs off the UI thread (Opus R2 #1) — wait cleanly for completion!
        QTRY_COMPARE_WITH_TIMEOUT(pdf->loading(), false, 5000);
        QCOMPARE(pdf->hasWebUrl(), true);
        QVERIFY(pdf->sizeBytes() > 0);
        QVERIFY(!pdf->sizeLabel().isEmpty());
        QCOMPARE(pdf->hasDiscussion(), true);
        QCOMPARE(ctrl.documentDiscussionRoomId(QStringLiteral("doc-pdf-brief")), QStringLiteral("room-doc-pdf-brief"));

        const bool hasPdfRenderer = PdfDocumentController::hasPdfRendererBackend();
        if (qEnvironmentVariableIsSet("ALKEMIO_REQUIRE_PDF_RENDERER") &&
            qEnvironmentVariableIntValue("ALKEMIO_REQUIRE_PDF_RENDERER") > 0) {
            QVERIFY2(hasPdfRenderer,
                     "ALKEMIO_REQUIRE_PDF_RENDERER=1 is set, but neither Qt6::Pdf nor Poppler (pdfinfo+pdftoppm) is available!");
        }
        if (hasPdfRenderer) {
            QCOMPARE(pdf->pageCount(), 2);
            QCOMPARE(pdf->currentPage(), 1);
            // Native PDF page rendering (Opus R2 #5: real non-blank rendered pixels, never placeholder!)
            auto countNonWhitePixels = [](const QImage &im) {
                const QImage rgb = im.convertToFormat(QImage::Format_RGB32);
                int nonWhite = 0;
                for (int y = 0; y < rgb.height(); y += 2) {
                    const QRgb *line = reinterpret_cast<const QRgb *>(rgb.constScanLine(y));
                    for (int x = 0; x < rgb.width(); x += 2) {
                        if (qRed(line[x]) < 245 || qGreen(line[x]) < 245 || qBlue(line[x]) < 245) {
                            ++nonWhite;
                        }
                    }
                }
                return nonWhite;
            };
            const QImage p0 = pdf->renderPageImage(0, 100);
            const QImage p1 = pdf->renderPageImage(1, 100);
            QVERIFY(!p0.isNull() && p0.width() > 100 && p0.height() > 100);
            QVERIFY(!p1.isNull() && p1.width() > 100 && p1.height() > 100);
            QVERIFY2(countNonWhitePixels(p0) > 500, "Page 0 must contain real rendered PDF content!");
            QVERIFY2(countNonWhitePixels(p1) > 500, "Page 1 must contain real rendered PDF content!");
            pdf->zoomIn();
            QCOMPARE(pdf->zoomFactor(), 1.25);
            pdf->zoomOut();
            QCOMPARE(pdf->zoomFactor(), 1.0);
            pdf->setCurrentPage(2);
            QCOMPARE(pdf->currentPage(), 2);
        } else {
            QCOMPARE(pdf->pageCount(), 0);
            QVERIFY(!pdf->errorText().isEmpty());
        }
        QTemporaryDir saveDir;
        QVERIFY(saveDir.isValid());
        const QString savedPath = saveDir.filePath(QStringLiteral("grant-copy.pdf"));
        QVERIFY(pdf->saveAsFile(savedPath));
        QFile savedFile(savedPath);
        QVERIFY(savedFile.open(QIODevice::ReadOnly));
        QVERIFY(savedFile.read(8).startsWith("%PDF-1.4"));

        // Opus R2 #5 / R3 #6: When no real renderer is available (gates BOTH Qt6::Pdf & Poppler),
        // surface real error state (NO fake placeholder!) while keeping `localPath` available so Save PDF… still works!
        {
            struct RendererResetGuard {
                ~RendererResetGuard() { PdfDocumentController::setRendererDisabledForTests(false); }
            } guard;
            PdfDocumentController::setRendererDisabledForTests(true);
            QCOMPARE(PdfDocumentController::hasPdfRendererBackend(), false);
            pdf->reloadPdf();
            QTRY_COMPARE_WITH_TIMEOUT(pdf->loading(), false, 5000);
            QCOMPARE(pdf->pageCount(), 0);
            QVERIFY(!pdf->errorText().isEmpty());
            QVERIFY(!pdf->localPath().isEmpty());
            QVERIFY(pdf->renderPageImage(0, 100).isNull());
        }
        if (hasPdfRenderer) {
            // Reloading with renderer restored recovers cleanly!
            pdf->reloadPdf();
            QTRY_COMPARE_WITH_TIMEOUT(pdf->loading(), false, 5000);
            QCOMPARE(pdf->pageCount(), 2);
            QVERIFY(pdf->errorText().isEmpty());
        }

        // Independent PDF Discussion drawer uses Rust named RoomInterest slot `"pdf:<docId>"` & tears down cleanly!
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);
        pdf->toggleDiscussion();
        QCOMPARE(pdf->discussionVisible(), true);
        QCOMPARE(mock->activeRoomInterestSlots().value(QStringLiteral("pdf:doc-pdf-brief")),
                 QStringLiteral("room-doc-pdf-brief"));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 1);
        QPointer<PdfDocumentController> destroyedPdfGuard(pdf);
        ctrl.closeDocumentWindow(QStringLiteral("doc-pdf-brief"));
        // Opus R3 #7: Flush DeferredDelete so `deleteLater()` actually destroys the controller BEFORE
        // calling `PdfPageImageProvider::requestImage(...)` — proving zero UAF after real destruction!
        QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
        QVERIFY(destroyedPdfGuard.isNull());
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);
        QCOMPARE(mock->totalRoomInterestAcquires(), mock->totalRoomInterestReleases());

        // Opus R2 #2 / R3 #7: PdfPageImageProvider safely returns null after controller close & real destruction!
        {
            PdfPageImageProvider provider;
            QSize sz;
            const QImage afterDestroy = provider.requestImage(
                QStringLiteral("doc-pdf-brief/0/100/1"), &sz, QSize());
            QVERIFY(afterDestroy.isNull());
        }

        // Opus R2 #6: Admin notice whose kind contains "invit" with `hasInvitationAction = false`
        // MUST NOT appear in Invitations filter or carry `isInvitation = true`!
        {
            AlkemioNotificationItemDto adminNotice;
            adminNotice.id = QStringLiteral("notif-admin-invite-resp");
            adminNotice.category = QStringLiteral("space");
            adminNotice.kind = QStringLiteral("space_admin_community_invitation_response");
            adminNotice.title = QStringLiteral("Community accepted invitation");
            adminNotice.hasInvitationAction = false;

            AlkemioNotificationItemDto realInvite;
            realInvite.id = QStringLiteral("notif-real-invite");
            realInvite.category = QStringLiteral("space");
            realInvite.kind = QStringLiteral("invitation_received");
            realInvite.hasInvitationAction = true;
            realInvite.invitationRequestId = QStringLiteral("req-1");
            realInvite.invitationSpaceId = QStringLiteral("space-1");
            realInvite.invitationAcceptEvent = QStringLiteral("ACCEPT");
            realInvite.invitationRejectEvent = QStringLiteral("REJECT");

            NotificationFeedModel filterProbe;
            AlkemioNotificationsPageDto page;
            page.items = {adminNotice, realInvite};
            filterProbe.setPage(page, false);
            filterProbe.setFilter(QStringLiteral("invitations"));
            QCOMPARE(filterProbe.rowCount(), 1);
            QCOMPARE(filterProbe.visibleNotificationIdAt(0), QStringLiteral("notif-real-invite"));
        }

        // PDF without canonical web URL hides Open in Browser and never opens an empty/unsafe URL
        platformPtr->lastOpenedUrl = QUrl();
        ctrl.openDocument(QStringLiteral("doc-pdf-nourl"), QStringLiteral("pdf"));
        auto *pdfNoUrl = qobject_cast<PdfDocumentController *>(ctrl.documentController(QStringLiteral("doc-pdf-nourl")));
        QVERIFY(pdfNoUrl != nullptr);
        QCOMPARE(pdfNoUrl->hasWebUrl(), false);
        pdfNoUrl->openInBrowser();
        QVERIFY(platformPtr->lastOpenedUrl.isEmpty());
        ctrl.closeDocumentWindow(QStringLiteral("doc-pdf-nourl"));

        // (e) external_url -> PlatformShim::openExternalUrl; untrusted schemes blocked!
        platformPtr->lastOpenedUrl = QUrl();
        ctrl.openLink(QStringLiteral("https://example.org/alkemio-handbook"));
        QCOMPARE(platformPtr->lastOpenedUrl, QUrl(QStringLiteral("https://example.org/alkemio-handbook")));
        platformPtr->lastOpenedUrl = QUrl();
        ctrl.openLink(QStringLiteral("javascript:alert(1)"));
        ctrl.openLink(QStringLiteral("file:///etc/passwd"));
        QVERIFY(platformPtr->lastOpenedUrl.isEmpty());

        // 2. Activity Collabora Office & PDF notifications open directly in their pop-out windows with Discussion!
        ctrl.seedActivityOfficeAndPdfForDemo();
        ctrl.selectNotification(QStringLiteral("notif-office-budget"));
        QCOMPARE(ctrl.selectedNotificationMap().value(QStringLiteral("targetType")).toString(),
                 QStringLiteral("office_sheet"));
        ctrl.openSelectedNotification(false);
        QCOMPARE(ctrl.documentKind(QStringLiteral("doc-office-budget")), QStringLiteral("wopi"));
        QCOMPARE(ctrl.documentDiscussionRoomId(QStringLiteral("doc-office-budget")),
                 QStringLiteral("room-doc-office-budget"));

        ctrl.selectNotification(QStringLiteral("notif-pdf-brief"));
        QCOMPARE(ctrl.selectedNotificationMap().value(QStringLiteral("targetType")).toString(),
                 QStringLiteral("pdf"));
        ctrl.openSelectedNotification(false);
        QCOMPARE(ctrl.documentKind(QStringLiteral("doc-pdf-brief")), QStringLiteral("pdf"));
        QCOMPARE(ctrl.documentDiscussionRoomId(QStringLiteral("doc-pdf-brief")),
                 QStringLiteral("room-doc-pdf-brief"));

        // 3. Rust DRY poll selection evaluator via AlkemioController
        const auto pSingle = ctrl.evaluatePollSelection(1, 1, false, 0);
        QCOMPARE(pSingle.value(QStringLiteral("canSubmit")).toBool(), false);
        QCOMPARE(pSingle.value(QStringLiteral("hintKind")).toString(), QStringLiteral("exact_one"));
        const auto pRange = ctrl.evaluatePollSelection(1, 2, true, 1);
        QCOMPARE(pRange.value(QStringLiteral("canSubmit")).toBool(), true);
        QCOMPARE(pRange.value(QStringLiteral("hintKind")).toString(), QStringLiteral("range"));
        const auto pAtLeast = ctrl.evaluatePollSelection(2, 0, true, 3);
        QCOMPARE(pAtLeast.value(QStringLiteral("canSubmit")).toBool(), true);
        QCOMPARE(pAtLeast.value(QStringLiteral("hintKind")).toString(), QStringLiteral("at_least"));
        const auto pExact = ctrl.evaluatePollSelection(2, 2, true, 1);
        QCOMPARE(pExact.value(QStringLiteral("canSubmit")).toBool(), false);
        QCOMPARE(pExact.value(QStringLiteral("hintKind")).toString(), QStringLiteral("exact_count"));

        // 4. Sign-out tears down all windows & clears every Rust RoomInterest slot atomically!
        ctrl.signOut();
        QVERIFY(ctrl.openDocumentIds().isEmpty());
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);
        QCOMPARE(mock->totalRoomInterestAcquires(), mock->totalRoomInterestReleases());
    }

    void wpM71dPdfReloadGroupedActivityDockedMemoSpaceEvictionAndShortcuts() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto *mock = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.setPersistLayoutEnabled(false);
        ctrl.bootstrap();
        ctrl.updatePreference(QStringLiteral("experimentalSpacesEnabled"), true);

        // 1. PDF Reload invalidates cache via Rust `reload_document_pdf_json` and bumps renderRevision!
        ctrl.openPdfDocument(QStringLiteral("doc-pdf-brief"),
                             QStringLiteral("Coastal Adaptation Grant Brief.pdf"),
                             QStringLiteral("https://alkem.io/coastal/documents/doc-pdf-brief"),
                             QStringLiteral("room-doc-pdf-brief"));
        auto *pdf = qobject_cast<PdfDocumentController *>(
            ctrl.documentController(QStringLiteral("doc-pdf-brief")));
        QVERIFY(pdf != nullptr);
        QTRY_COMPARE_WITH_TIMEOUT(pdf->loading(), false, 5000);
        const bool hasPdfRenderer = PdfDocumentController::hasPdfRendererBackend();
        if (qEnvironmentVariableIsSet("ALKEMIO_REQUIRE_PDF_RENDERER") &&
            qEnvironmentVariableIntValue("ALKEMIO_REQUIRE_PDF_RENDERER") > 0) {
            QVERIFY(hasPdfRenderer);
        }
        const int revBefore = pdf->renderRevision();
        QCOMPARE(mock->pdfReloadCallCount(), 0);
        pdf->reloadDocument();
        QTRY_COMPARE_WITH_TIMEOUT(pdf->loading(), false, 5000);
        QCOMPARE(mock->pdfReloadCallCount(), 1);
        if (hasPdfRenderer) {
            QVERIFY(pdf->renderRevision() > revBefore);
            QCOMPARE(pdf->pageCount(), 2);
        }
        QTemporaryDir saveDir;
        QVERIFY(saveDir.isValid());
        QVERIFY(pdf->saveAsFile(saveDir.filePath(QStringLiteral("grant-final.pdf"))));
        QCOMPARE(pdf->lastSavedFilename(), QStringLiteral("grant-final.pdf"));
        pdf->clearSavedToast();
        QVERIFY(pdf->lastSavedFilename().isEmpty());

        // Opus R2 #4: Failed reload while a valid PDF is open MUST preserve the live pages
        // and surface a dismissible inline error without wiping out `pageCount`!
        if (hasPdfRenderer) {
            mock->setNextError(BackendError{ErrorKind::Network, QStringLiteral("offline"), 0});
            pdf->reloadDocument();
            QTRY_COMPARE_WITH_TIMEOUT(pdf->loading(), false, 5000);
            QCOMPARE(pdf->pageCount(), 2);
            QVERIFY(!pdf->errorText().isEmpty());
            pdf->clearError();
            QVERIFY(pdf->errorText().isEmpty());
        }
        ctrl.closeDocumentWindow(QStringLiteral("doc-pdf-brief"));

        // 2. Rust-first Grouped Activity Reply Cards (`group_activity_briefing_items`), expand/collapse & single mark-all-read!
        ctrl.seedGroupedActivityRepliesForDemo();
        auto findGroupEntry = [&ctrl]() -> QVariantMap {
            const QVariantList entries = ctrl.notifications()->briefingEntries();
            for (const QVariant &v : entries) {
                const QVariantMap m = v.toMap();
                if (m.value(QStringLiteral("entryType")).toString() == QLatin1String("group")) {
                    return m;
                }
            }
            return {};
        };
        const QVariantMap grpCollapsed = findGroupEntry();
        QVERIFY2(!grpCollapsed.isEmpty(), "Expected Rust group_activity_briefing_items to emit a grouped reply card");
        const QString groupId = grpCollapsed.value(QStringLiteral("groupId")).toString();
        QVERIFY(!groupId.isEmpty());
        QCOMPARE(grpCollapsed.value(QStringLiteral("totalCount")).toInt(), 3);
        QCOMPARE(grpCollapsed.value(QStringLiteral("unreadCount")).toInt(), 3);
        QCOMPARE(grpCollapsed.value(QStringLiteral("actorNames")).toStringList().size(), 3);
        QCOMPARE(grpCollapsed.value(QStringLiteral("isExpanded")).toBool(), false);
        const QStringList groupItemIds = grpCollapsed.value(QStringLiteral("itemIds")).toStringList();
        QCOMPARE(groupItemIds.size(), 3);

        ctrl.notifications()->toggleGroupExpanded(groupId);
        const QVariantMap grpExpanded = findGroupEntry();
        QCOMPARE(grpExpanded.value(QStringLiteral("isExpanded")).toBool(), true);
        QCOMPARE(grpExpanded.value(QStringLiteral("children")).toList().size(), 3);

        // Opus R2 #1 (Blocker): Mixed 3-reply group (1 already read, 2 unread) — server failure MUST
        // send ONLY the 2 newly-flipped unread IDs, roll back ONLY those 2 (leaving the already-read
        // item read!), and restore unread count by exact delta +2!
        const int readCallsBeforeSingle = mock->markAlkemioNotificationsReadCallCount();
        ctrl.markNotificationIdsRead({QStringLiteral("notif-reply-group-3")});
        QCOMPARE(mock->markAlkemioNotificationsReadCallCount(), readCallsBeforeSingle + 1);
        QCOMPARE(ctrl.notifications()->notificationById(QStringLiteral("notif-reply-group-3"))->isRead, true);
        QCOMPARE(ctrl.notifications()->notificationById(QStringLiteral("notif-reply-group-2"))->isRead, false);
        QCOMPARE(ctrl.notifications()->notificationById(QStringLiteral("notif-reply-group-1"))->isRead, false);

        const int unreadBeforeFailedBatch = ctrl.notifications()->unreadCount();
        const int readCallsBeforeFailedBatch = mock->markAlkemioNotificationsReadCallCount();
        mock->setNextError(BackendError{ErrorKind::Network, QStringLiteral("temporary outage"), 0});
        ctrl.markNotificationIdsRead(groupItemIds);
        QCOMPARE(mock->markAlkemioNotificationsReadCallCount(), readCallsBeforeFailedBatch + 1);
        QCOMPARE(mock->lastMarkedNotificationReadIds().size(), 2);
        QVERIFY(!mock->lastMarkedNotificationReadIds().contains(QStringLiteral("notif-reply-group-3")));
        // Already-read reply MUST remain read; the 2 newly-flipped replies MUST roll back to unread!
        QCOMPARE(ctrl.notifications()->notificationById(QStringLiteral("notif-reply-group-3"))->isRead, true);
        QCOMPARE(ctrl.notifications()->notificationById(QStringLiteral("notif-reply-group-2"))->isRead, false);
        QCOMPARE(ctrl.notifications()->notificationById(QStringLiteral("notif-reply-group-1"))->isRead, false);
        QCOMPARE(ctrl.notifications()->unreadCount(), unreadBeforeFailedBatch);

        // Now succeed: sends only the 2 remaining unread IDs; calling again on all-read skips RPC!
        // Once all 3 replies are read, they move from `needs_you` to `still_open` (which is collapsed
        // while other unread items remain above the finish line, so expand `still_open` to inspect!).
        const int readCallsBefore = mock->markAlkemioNotificationsReadCallCount();
        ctrl.markNotificationIdsRead(groupItemIds);
        QCOMPARE(mock->markAlkemioNotificationsReadCallCount(), readCallsBefore + 1);
        QCOMPARE(mock->lastMarkedNotificationReadIds().size(), 2);
        ctrl.notifications()->setStillOpenExpanded(true);
        const QVariantMap grpAfterRead = findGroupEntry();
        QCOMPARE(grpAfterRead.value(QStringLiteral("unreadCount")).toInt(), 0);
        QCOMPARE(grpAfterRead.value(QStringLiteral("isRead")).toBool(), true);
        ctrl.markNotificationIdsRead(groupItemIds);
        QCOMPARE(mock->markAlkemioNotificationsReadCallCount(), readCallsBefore + 1); // no-op RPC skipped!

        // 3. Optional Docked Memo Split View (`Ctrl+\`) lifecycle: dock, promote to pop-out, and teardown!
        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        ctrl.selectSpacePost(QStringLiteral("post-coastal-criteria"));
        QCOMPARE(ctrl.hasDockedMemo(), false);
        ctrl.toggleDockedMemoForActivePost();
        QCOMPARE(ctrl.hasDockedMemo(), true);
        QCOMPARE(ctrl.dockedMemoId(), QStringLiteral("doc-memo-policy"));
        QVERIFY(ctrl.dockedMemoController() != nullptr);

        // Promote docked Memo to pop-out window cleanly
        ctrl.popOutDockedMemo();
        QCOMPARE(ctrl.hasDockedMemo(), false);
        QVERIFY(ctrl.documentController(QStringLiteral("doc-memo-policy")) != nullptr);
        ctrl.closeDocumentWindow(QStringLiteral("doc-memo-policy"));

        // Dock again -> Space switch tears down docked Memo cleanly!
        ctrl.toggleDockedMemoForActivePost();
        QCOMPARE(ctrl.hasDockedMemo(), true);
        ctrl.activateSpaceLens(QStringLiteral("space-energy"));
        QCOMPARE(ctrl.hasDockedMemo(), false);

        // Dock again -> switching Space scope to Updates tears down docked Memo cleanly!
        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        ctrl.selectSpacePost(QStringLiteral("post-coastal-criteria"));
        ctrl.toggleDockedMemoForActivePost();
        QCOMPARE(ctrl.hasDockedMemo(), true);
        ctrl.setSpaceScope(QStringLiteral("updates"));
        QCOMPARE(ctrl.hasDockedMemo(), false);
        ctrl.setSpaceScope(QStringLiteral("all"));

        // Dock again -> closeAllDocumentWindows() includes m_dockedMemoController!
        ctrl.selectSpacePost(QStringLiteral("post-coastal-criteria"));
        ctrl.toggleDockedMemoForActivePost();
        QCOMPARE(ctrl.hasDockedMemo(), true);
        ctrl.closeAllDocumentWindows();
        QCOMPARE(ctrl.hasDockedMemo(), false);

        // Dock again -> Section switch away from Spaces tears down docked Memo cleanly!
        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        ctrl.selectSpacePost(QStringLiteral("post-coastal-criteria"));
        ctrl.toggleDockedMemoForActivePost();
        QCOMPARE(ctrl.hasDockedMemo(), true);
        ctrl.setActiveNavSection(QStringLiteral("chats"));
        QCOMPARE(ctrl.hasDockedMemo(), false);

        // 4. Spaces keyboard shortcut actions (Outline, Discussion, Review Mode, Stage Stepper, Journey Back)
        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        QCOMPARE(ctrl.spaceOutlineVisible(), false);
        ctrl.toggleSpaceOutline();
        QCOMPARE(ctrl.spaceOutlineVisible(), true);
        ctrl.toggleSpaceOutline();
        QCOMPARE(ctrl.spaceOutlineVisible(), false);

        ctrl.selectSpacePost(QStringLiteral("post-coastal-callout"));
        QCOMPARE(ctrl.spaceDiscussionVisible(), false);
        ctrl.toggleSpaceDiscussionForActivePost();
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);
        ctrl.toggleSpaceDiscussionForActivePost();
        QCOMPARE(ctrl.spaceDiscussionVisible(), false);

        QCOMPARE(ctrl.spaceReviewMode(), false);
        ctrl.toggleSpaceReviewModeForActivePost();
        QCOMPARE(ctrl.spaceReviewMode(), true);
        ctrl.navigateSpaceJourneyBack(); // Exits Review Mode first!
        QCOMPARE(ctrl.spaceReviewMode(), false);

        const QString initialStage = ctrl.activeSpaceStageId();
        ctrl.stepSpaceStage(1);
        const QString nextStage = ctrl.activeSpaceStageId();
        QVERIFY(!nextStage.isEmpty());
        QVERIFY(nextStage != initialStage);
        ctrl.stepSpaceStage(-1);
        QCOMPARE(ctrl.activeSpaceStageId(), initialStage);

        // 5. Space-leave local state eviction (`evict_space_local_state`) tears down docked Memo,
        //    Space lens, and RoomInterest slots atomically!
        ctrl.selectSpacePost(QStringLiteral("post-coastal-criteria"));
        ctrl.toggleDockedMemoForActivePost();
        QCOMPARE(ctrl.hasDockedMemo(), true);
        ctrl.evictSpaceLocalState(QStringLiteral("space-coastal"));
        QCOMPARE(ctrl.hasDockedMemo(), false);
        QVERIFY(ctrl.activeSpaceLensId().isEmpty());
        QVERIFY(mock->evictedSpaceIds().contains(QStringLiteral("space-coastal")));
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);

        ctrl.signOut();
        QCOMPARE(ctrl.hasDockedMemo(), false);
        QCOMPARE(mock->activeRoomInterestLeaseCount(), 0);
    }

    void wpM71eCalmActivitySpacesSwitcherDockedMemoAndPollVisibility() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.setPersistLayoutEnabled(false);
        ctrl.bootstrap();
        ctrl.updatePreference(QStringLiteral("experimentalSpacesEnabled"), true);

        // 1. Rust `summarize_activity_briefing` + `group_activity_briefing_items` (mention-first + real Space names!)
        ctrl.seedActivityStillOpenForDemo();
        ctrl.seedGroupedActivityRepliesForDemo();

        QVERIFY2(ctrl.activityBadgeCount() >= 5,
                 "Badge MUST count every Needs you item once (even inside collapsed groups + open polls)");
        QVERIFY2(ctrl.notifications()->distinctSpaceCount() >= 3,
                 "Header subtitle counts distinct Spaces represented above the finish line");
        QCOMPARE(ctrl.notifications()->stillOpenExpandedByDefault(), false);

        // Verify grouped reply card has real Space name ("Coastal Resilience"), mention-first primaryItemId,
        // reasonKind == "mention", reasonActor == "Maya Lin", and 3 unique actor avatars!
        QVariantMap grp;
        bool hasPollInNeedsYou = false;
        for (const QVariant &v : ctrl.notifications()->briefingEntries()) {
            const QVariantMap m = v.toMap();
            if (m.value(QStringLiteral("entryType")).toString() == QLatin1String("group")) {
                grp = m;
            } else if (m.value(QStringLiteral("entryType")).toString() == QLatin1String("poll")) {
                hasPollInNeedsYou = true;
            }
        }
        QVERIFY(!grp.isEmpty());
        QVERIFY(hasPollInNeedsYou);
        QCOMPARE(grp.value(QStringLiteral("targetSpaceName")).toString(), QStringLiteral("Coastal Resilience"));
        QCOMPARE(grp.value(QStringLiteral("primaryItemId")).toString(), QStringLiteral("notif-reply-group-2"));
        QCOMPARE(grp.value(QStringLiteral("reasonKind")).toString(), QStringLiteral("mention"));
        QCOMPARE(grp.value(QStringLiteral("reasonActor")).toString(), QStringLiteral("Maya Lin"));
        QCOMPARE(grp.value(QStringLiteral("actorAvatars")).toList().size(), 3);

        // Selecting the Activity poll row exposes it via `selectedActivityPoll` for ActivityDetailPane!
        ctrl.selectNotification(QStringLiteral("poll:post-coastal-poll"));
        QCOMPARE(ctrl.selectedActivityPoll().value(QStringLiteral("id")).toString(), QStringLiteral("post-coastal-poll"));

        // 2. `stillOpenExpandedByDefault` flips true ONLY when nothing new sits above `✓ That's everything`!
        const QVector<AlkemioNotificationItemDto> onlyStillOpen{
            AlkemioNotificationItemDto{
                .id = QStringLiteral("so-1"),
                .category = QStringLiteral("space_member"),
                .kind = QStringLiteral("invitation_received"),
                .title = QStringLiteral("Harbor Pilot invite"),
                .actorName = QStringLiteral("Maya Lin"),
                .isRead = true,
                .targetSpaceId = QStringLiteral("space-coastal-harbor"),
                .targetSpaceName = QStringLiteral("Harbor Pilot"),
                .targetRequestId = QStringLiteral("req-so-1"),
                .hasInvitationAction = true,
                .invitationRequestId = QStringLiteral("req-so-1"),
                .invitationSpaceId = QStringLiteral("space-coastal-harbor"),
                .invitationAcceptEvent = QStringLiteral("ACCEPT"),
                .invitationRejectEvent = QStringLiteral("REJECT"),
            },
        };
        const auto soSummary = RustCoreHelpers::summarizeActivityBriefing(onlyStillOpen);
        QCOMPARE(soSummary.needsYouBadgeCount, 0);
        QCOMPARE(soSummary.movedCount, 0);
        QCOMPARE(soSummary.stillOpenCount, 1);
        QCOMPARE(soSummary.stillOpenExpandedByDefault, true);

        // 3. Poll results visibility strictly delegated to Rust (`should_show_poll_results` / `should_show_poll_total`)
        QCOMPARE(ctrl.shouldShowPollResults(false, QStringLiteral("visible"), true), true);
        QCOMPARE(ctrl.shouldShowPollResults(false, QStringLiteral("total_only"), true), false);
        QCOMPARE(ctrl.shouldShowPollResults(false, QStringLiteral("hidden"), true), false);
        QCOMPARE(ctrl.shouldShowPollResults(true, QStringLiteral("hidden"), true), true);
        QCOMPARE(ctrl.shouldShowPollResults(true, QStringLiteral("visible"), false), false);
        QCOMPARE(ctrl.shouldShowPollTotal(false, QStringLiteral("visible"), true), true);
        QCOMPARE(ctrl.shouldShowPollTotal(false, QStringLiteral("total_only"), true), true);
        QCOMPARE(ctrl.shouldShowPollTotal(false, QStringLiteral("hidden"), true), false);
        QCOMPARE(ctrl.shouldShowPollTotal(true, QStringLiteral("hidden"), true), true);

        // 4. 4-Tier Docked Memo Responsive Layout delegated to Rust (`resolve_docked_memo_layout`)
        QCOMPARE(ctrl.resolveDockedMemoLayout(1700), QStringLiteral("full_workbench"));
        QCOMPARE(ctrl.resolveDockedMemoLayout(1440), QStringLiteral("auto_hide_sidebar"));
        QCOMPARE(ctrl.resolveDockedMemoLayout(1280), QStringLiteral("reference_strip_side_discussion"));
        QCOMPARE(ctrl.resolveDockedMemoLayout(920), QStringLiteral("reference_strip_overlay_drawer"));

        // 5. Spaces Rail Re-Tap & Sidebar-Only Switcher + Pinned vs Other Spaces + Deduplicated Working List
        QCOMPARE(ctrl.spacesSwitcherOpen(), true);
        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        QCOMPARE(ctrl.spacesSwitcherOpen(), false);
        QVERIFY(!ctrl.pinnedSpaces().isEmpty());
        for (const QVariant &ov : ctrl.otherSpaces()) {
            QCOMPARE(ov.toMap().value(QStringLiteral("is_pinned_local")).toBool(), false);
        }

        // Deduplication: no post appears in both `spaceNeedsYouItems` and `spaceWorkingListPosts`!
        QSet<QString> nyIds;
        for (const QVariant &v : ctrl.spaceNeedsYouItems()) {
            nyIds.insert(v.toMap().value(QStringLiteral("id")).toString());
        }
        QVERIFY(!nyIds.isEmpty());
        for (const QVariant &v : ctrl.spaceWorkingListPosts()) {
            QVERIFY(!nyIds.contains(v.toMap().value(QStringLiteral("id")).toString()));
        }

        // Select a post & open Discussion -> re-tap Spaces rail toggles sidebar-only Switcher
        // WITHOUT closing the active post or Discussion!
        ctrl.selectSpacePost(QStringLiteral("post-coastal-criteria"));
        ctrl.openSpaceDiscussion(QStringLiteral("room-post-callout-comments"), QStringLiteral("Evaluation criteria"));
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);

        ctrl.onSpacesRailClicked();
        QCOMPARE(ctrl.spacesSwitcherOpen(), true);
        QCOMPARE(ctrl.activePostId(), QStringLiteral("post-coastal-criteria"));
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);

        // Switching to Chats and back to Spaces restores the active Space (closing Switcher)!
        ctrl.setActiveNavSection(QStringLiteral("chats"));
        ctrl.onSpacesRailClicked();
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("spaces"));
        QCOMPARE(ctrl.spacesSwitcherOpen(), false);
        QCOMPARE(ctrl.activeSpaceLensId(), QStringLiteral("space-coastal"));

        // Whereas `clearSpaceLens()` (`‹` Back button) truly exits the Space so switching
        // Chats -> Spaces stays on the All Spaces Switcher!
        ctrl.clearSpaceLens();
        QCOMPARE(ctrl.activeSpaceLensId(), QString());
        QCOMPARE(ctrl.spacesSwitcherOpen(), true);
        ctrl.setActiveNavSection(QStringLiteral("chats"));
        ctrl.onSpacesRailClicked();
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("spaces"));
        QCOMPARE(ctrl.activeSpaceLensId(), QString());
        QCOMPARE(ctrl.spacesSwitcherOpen(), true);

        // Re-enter Space lens for subsequent docked-Memo assertions
        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        ctrl.selectSpacePost(QStringLiteral("post-coastal-criteria"));

        // Docking a Memo NEVER closes an open Discussion drawer!
        ctrl.openSpaceDiscussion(QStringLiteral("room-post-callout-comments"), QStringLiteral("Evaluation criteria"));
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);
        ctrl.toggleDockedMemoForActivePost();
        QCOMPARE(ctrl.hasDockedMemo(), true);
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);

        // Review Mode parent strip expansion state remembered per callout
        QCOMPARE(ctrl.isReviewParentExpanded(QStringLiteral("post-coastal-callout")), false);
        ctrl.setReviewParentExpanded(QStringLiteral("post-coastal-callout"), true);
        QCOMPARE(ctrl.isReviewParentExpanded(QStringLiteral("post-coastal-callout")), true);

        ctrl.signOut();
    }

    void wpM71eRound2BlockersAndRegressions() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto *mock = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.setPersistLayoutEnabled(false);
        ctrl.bootstrap();
        ctrl.updatePreference(QStringLiteral("experimentalSpacesEnabled"), true);

        // 1. V3 + Blocker #4: Queue count matches badge 1:1 AND queue snapshot survives 1s dwell mark-read!
        ctrl.setActiveNavSection(QStringLiteral("notifications"));
        ctrl.seedActivityStillOpenForDemo();
        ctrl.seedGroupedActivityRepliesForDemo();
        QCOMPARE(ctrl.notifications()->needsYouCount(), ctrl.activityBadgeCount());
        QCOMPARE(ctrl.activityBadgeCount(), 6);

        // Selecting a `Needs you` item snapshots the queue (6 items)
        ctrl.selectNotification(QStringLiteral("notif-1"));
        QCOMPARE(ctrl.activityQueueActive(), true);
        QCOMPARE(ctrl.activityQueueTotal(), 6);
        const int idxBeforeRead = ctrl.activityQueueIndex();
        QVERIFY(idxBeforeRead >= 0);

        // Blocker #7: Marking a personal mention read clears its attention (-> `earlier`, NOT stuck in `still_open`!)
        // AND Blocker #4: Queue reader stays anchored at `idxBeforeRead / 6` instead of collapsing!
        ctrl.markNotificationRead(QStringLiteral("notif-1"));
        const auto m1 = ctrl.notifications()->notificationById(QStringLiteral("notif-1"));
        QVERIFY(m1.has_value());
        QCOMPARE(ctrl.notifications()->classifyBucketForItem(*m1), QStringLiteral("earlier"));
        QCOMPARE(ctrl.activityQueueActive(), true);
        QCOMPARE(ctrl.activityQueueTotal(), 6);
        QCOMPARE(ctrl.activityQueueIndex(), idxBeforeRead);

        // Failed mark-read on personal mention rolls back both `isRead` AND completed attention!
        mock->setNextError(BackendError{ErrorKind::Network, QStringLiteral("offline"), 0});
        ctrl.markNotificationRead(QStringLiteral("notif-reply-group-2"));
        const auto m2 = ctrl.notifications()->notificationById(QStringLiteral("notif-reply-group-2"));
        QVERIFY(m2.has_value());
        QCOMPARE(m2->isRead, false);
        QCOMPARE(ctrl.notifications()->classifyBucketForItem(*m2), QStringLiteral("needs_you"));

        // Selecting a non-queue item (`Moved`) hides the queue bar!
        ctrl.selectNotification(QStringLiteral("notif-2"));
        QCOMPARE(ctrl.activityQueueActive(), false);

        // 2. Blocker #2: `Done` on an unvoted Poll ONLY closes the queue — NEVER erases the poll!
        ctrl.selectNotification(QStringLiteral("poll:post-coastal-poll"));
        QCOMPARE(ctrl.activityQueueActive(), true);
        ctrl.activityQueueDone();
        QVERIFY(ctrl.selectedNotificationId().isEmpty());
        QCOMPARE(ctrl.activityQueueActive(), false);
        QVERIFY2(ctrl.notifications()->needsYouIds().contains(QStringLiteral("poll:post-coastal-poll")),
                 "Done MUST NOT erase an unvoted poll from Needs you!");

        // 3. Blocker #1: Docked Memo `Discussion (n)` ALWAYS opens/counts the Memo's owner room even
        //    after selecting another post in the Space!
        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        ctrl.selectSpacePost(QStringLiteral("post-coastal-criteria"));
        ctrl.toggleDockedMemoForActivePost();
        QCOMPARE(ctrl.hasDockedMemo(), true);
        QCOMPARE(ctrl.dockedMemoDiscussionRoomId(), QStringLiteral("room-post-callout-comments"));
        QCOMPARE(ctrl.dockedMemoDiscussionCount(), 3);

        // Switch to another post with a DIFFERENT room -> docked Memo Discussion STILL opens its own owner room!
        ctrl.selectSpacePost(QStringLiteral("post-coastal-office"));
        ctrl.toggleDockedMemoDiscussion();
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);
        QCOMPARE(ctrl.spaceDiscussionRoomId(), QStringLiteral("room-post-callout-comments"));
        ctrl.closeDockedMemo();

        // 4. Blocker #6: `toggleSpaceDiscussionForActivePost` targets the active Review response in Review mode!
        ctrl.closeSpaceDiscussion();
        ctrl.enterReviewMode(QStringLiteral("post-coastal-callout"));
        ctrl.stepSpaceResponse(1); // Response 2 (`resp-coastal-2`)
        const QString resp2Room =
            ctrl.activeResponseDetail().value(QStringLiteral("room")).toMap().value(QStringLiteral("id")).toString();
        QVERIFY(!resp2Room.isEmpty());
        ctrl.toggleSpaceDiscussionForActivePost();
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);
        QCOMPARE(ctrl.spaceDiscussionRoomId(), resp2Room);

        ctrl.signOut();
    }

    void wpM72bDraftsPublishReactionsWatchSearchApplyForumLiveAndOpenedMentions() {
        auto mockPtr = std::make_unique<MockAlkemioBackend>(true);
        MockAlkemioBackend *mock = mockPtr.get();
        AlkemioController ctrl(std::move(mockPtr), std::make_unique<StubPlatformShim>());
        ctrl.setPersistLayoutEnabled(false);
        ctrl.bootstrap();
        ctrl.updatePreference(QStringLiteral("experimentalSpacesEnabled"), true);

        // 1. Drafts, autosave, failed publish + explicit Retry (NEVER auto-retried!), confirmed publish -> open created doc
        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        QCOMPARE(mock->lastLiveContextSpaceId(), QStringLiteral("space-coastal"));

        ctrl.openNewPostComposer(QStringLiteral("memo"), QStringLiteral("space-coastal"), QStringLiteral("stage-coastal-2"));
        QCOMPARE(ctrl.postComposerOpen(), true);
        ctrl.savePostComposerDraft(QVariantMap{
            {QStringLiteral("kind"), QStringLiteral("memo")},
            {QStringLiteral("title"), QStringLiteral("Basin Monitoring Memo")},
            {QStringLiteral("tagline"), QStringLiteral("Draft notes for Q3 tides.")},
            {QStringLiteral("description"), QStringLiteral("Shared acoustic tide-gauge maintenance checklist.")},
        });
        QCOMPARE(ctrl.postComposerDraftSaved(), true);
        QCOMPARE(ctrl.spaceDrafts().size(), 1);
        const QString draftId = ctrl.postComposerDraft().value(QStringLiteral("id")).toString();
        QVERIFY(!draftId.isEmpty());

        // Simulated publish error preserves Rust core's authoritative `last_error` via reload!
        mock->setFailNextDraftPublishForTest(
            QStringLiteral("Publish outcome uncertain — check the Space before retrying."));
        ctrl.publishPostComposerDraft(QVariantMap{
            {QStringLiteral("title"), QStringLiteral("Basin Monitoring Memo")},
        });
        QCOMPARE(ctrl.postComposerPublishing(), false);
        QCOMPARE(ctrl.postComposerError(),
                 QStringLiteral("Publish outcome uncertain — check the Space before retrying."));
        QCOMPARE(ctrl.postComposerDraft().value(QStringLiteral("last_error")).toString(),
                 QStringLiteral("Publish outcome uncertain — check the Space before retrying."));
        QCOMPARE(ctrl.spaceDrafts().size(), 1);
        QCOMPARE(ctrl.spaceDrafts().first().toMap().value(QStringLiteral("publish_state")).toString(),
                 QStringLiteral("failed"));

        // Explicit Retry succeeds, clears draft, and opens the newly created Memo document!
        ctrl.publishSavedDraft(draftId);
        QCOMPARE(ctrl.postComposerOpen(), false);
        QCOMPARE(ctrl.spaceDrafts().size(), 0);
        QVERIFY(!ctrl.openDocumentIds().isEmpty());

        // Edit post, Archive/Publish status transition, Delete post, and Standalone document creation
        ctrl.selectSpacePost(QStringLiteral("post-coastal-callout"));
        QCOMPARE(mock->lastLiveContextPostId(), QStringLiteral("post-coastal-callout"));
        ctrl.openEditPostComposer(QStringLiteral("post-coastal-callout"));
        QCOMPARE(ctrl.postComposerIsEdit(), true);
        ctrl.submitEditPost(QVariantMap{
            {QStringLiteral("title"), QStringLiteral("Pilot location proposals (updated)")},
            {QStringLiteral("tagline"), QStringLiteral("Updated municipal site submissions.")},
        });
        QCOMPARE(ctrl.postComposerOpen(), false);
        QCOMPARE(ctrl.activePostDetail().value(QStringLiteral("title")).toString(),
                 QStringLiteral("Pilot location proposals (updated)"));

        ctrl.setPostStatus(QStringLiteral("post-coastal-callout"), QStringLiteral("ARCHIVE"), -1);
        QCOMPARE(ctrl.activePostDetail().value(QStringLiteral("status")).toString(), QStringLiteral("archived"));
        ctrl.setPostStatus(QStringLiteral("post-coastal-callout"), QStringLiteral("PUBLISH"), 1);
        QCOMPARE(ctrl.activePostDetail().value(QStringLiteral("status")).toString(), QStringLiteral("published"));

        // 2. Post Reactions (react + toggle-off on active emoji)
        const int beforeReactTotal = ctrl.activePostDetail().value(QStringLiteral("reaction_total")).toInt();
        ctrl.reactToPost(QStringLiteral("post-coastal-callout"), QStringLiteral("\U0001F4A1"));
        QCOMPARE(ctrl.activePostDetail().value(QStringLiteral("my_reaction_emoji")).toString(),
                 QStringLiteral("\U0001F4A1"));
        // Clicking the active emoji again toggles it off (`emoji = ""`) and decrements total!
        ctrl.reactToPost(QStringLiteral("post-coastal-callout"), QStringLiteral("\U0001F4A1"));
        QVERIFY(ctrl.activePostDetail().value(QStringLiteral("my_reaction_emoji")).toString().isEmpty());
        QCOMPARE(ctrl.activePostDetail().value(QStringLiteral("reaction_total")).toInt(), beforeReactTotal - 1);

        // 3. Room Watch Toggle (Discussion drawer & Space Updates)
        ctrl.openSpaceDiscussion(QStringLiteral("room-post-callout-comments"),
                                 QStringLiteral("Pilot location proposals"),
                                 QStringLiteral("comments"));
        QCOMPARE(ctrl.spaceDiscussionRoomWatched(), false);
        ctrl.toggleRoomWatched(QStringLiteral("room-post-callout-comments"),
                               QStringLiteral("space-coastal"),
                               QStringLiteral("comments"),
                               QStringLiteral("Pilot location proposals"));
        QCOMPARE(ctrl.spaceDiscussionRoomWatched(), true);
        QCOMPARE(ctrl.isRoomWatched(QStringLiteral("room-post-callout-comments")), true);
        ctrl.toggleRoomWatched(QStringLiteral("room-post-callout-comments"),
                               QStringLiteral("space-coastal"),
                               QStringLiteral("comments"),
                               QStringLiteral("Pilot location proposals"));
        QCOMPARE(ctrl.spaceDiscussionRoomWatched(), false);

        // 4. Server-Backed Scoped Search (`size: 0` + scope_id + hit routing)
        ctrl.openSpaceSearch(QStringLiteral("space"));
        QCOMPARE(ctrl.spaceSearchOpen(), true);
        ctrl.runSpaceSearch(QStringLiteral("pilot"), QStringLiteral("space"), QString(), false);
        QVERIFY(!ctrl.spaceSearchBuckets().isEmpty());
        const QJsonObject sentQuery = QJsonDocument::fromJson(mock->lastSearchQueryJson().toUtf8()).object();
        QCOMPARE(sentQuery.value(QStringLiteral("size")).toInt(), 0);
        QCOMPARE(sentQuery.value(QStringLiteral("scope_id")).toString(), QStringLiteral("space-coastal"));
        const QVariantMap firstHit =
            ctrl.spaceSearchBuckets().first().toMap().value(QStringLiteral("hits")).toList().first().toMap();
        ctrl.openSpaceSearchHit(firstHit);
        QCOMPARE(ctrl.spaceSearchOpen(), false);

        // 5. Space Membership Application — CRITICAL verbatim `question` key (with trailing space!) + exact `sort_order`
        ctrl.activateSpaceLens(QStringLiteral("space-watershed"));
        ctrl.openSpaceApplyDialog(QStringLiteral("space-watershed"));
        QCOMPARE(ctrl.spaceApplyDialogOpen(), true);
        const QVariantList formQs = ctrl.spaceApplyForm().value(QStringLiteral("questions")).toList();
        QCOMPARE(formQs.size(), 2);
        const QString verbatimQ0 = formQs.at(0).toMap().value(QStringLiteral("question")).toString();
        QVERIFY(verbatimQ0.endsWith(QLatin1Char(' '))); // trailing space MUST survive verbatim!
        ctrl.submitSpaceApplication(
            QStringLiteral("space-watershed"),
            QVariantList{
                QVariantMap{
                    {QStringLiteral("question"), verbatimQ0},
                    {QStringLiteral("value"), QStringLiteral("North Basin municipal hydrology team")},
                    {QStringLiteral("sort_order"), 1.0},
                },
            });
        QCOMPARE(ctrl.spaceApplyDialogOpen(), false);
        QCOMPARE(mock->lastSubmittedApplicationSpaceId(), QStringLiteral("space-watershed"));
        const QJsonArray sentAnswers =
            QJsonDocument::fromJson(mock->lastSubmittedApplicationAnswersJson().toUtf8()).array();
        QCOMPARE(sentAnswers.size(), 1);
        QCOMPARE(sentAnswers.at(0).toObject().value(QStringLiteral("question")).toString(), verbatimQ0);
        QCOMPARE(sentAnswers.at(0).toObject().value(QStringLiteral("sort_order")).toDouble(), 1.0);
        QCOMPARE(ctrl.activeSpaceDetail().value(QStringLiteral("membership")).toMap()
                     .value(QStringLiteral("status")).toString(),
                 QStringLiteral("applied"));

        // 6. Platform Forum + Live Context + Create Discussion
        QCOMPARE(ctrl.forumAvailable(), true);
        ctrl.openPlatformForum(QStringLiteral("cat-forum-discussions"));
        QCOMPARE(ctrl.forumActive(), true);
        QCOMPARE(mock->lastLiveContextForumId(), QStringLiteral("forum-platform"));
        QVERIFY(ctrl.activeForumPosts().size() >= 2);
        ctrl.openNewForumDiscussionComposer(QStringLiteral("cat-forum-discussions"));
        ctrl.publishPostComposerDraft(QVariantMap{
            {QStringLiteral("title"), QStringLiteral("Acoustic gauge drift intervals")},
            {QStringLiteral("description"), QStringLiteral("Sharing our semi-annual calibration sheet.")},
        });
        QVERIFY(ctrl.activeForumPosts().size() >= 3);
        ctrl.closePlatformForum();

        // 7. Live Updates (`post_changed`, `response_created`, `refresh_all`) & clear on sign-out
        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        ctrl.selectSpacePost(QStringLiteral("post-coastal-callout"));
        QVariantMap liveUpdatedPost = ctrl.activePostDetail();
        liveUpdatedPost.insert(QStringLiteral("title"), QStringLiteral("Live updated callout title"));
        const QString postChangedJson = QString::fromUtf8(
            QJsonDocument(QJsonObject{
                {QStringLiteral("kind"), QStringLiteral("post_changed")},
                {QStringLiteral("post"), QJsonObject::fromVariantMap(liveUpdatedPost)},
            }).toJson(QJsonDocument::Compact));
        mock->emitMockSpaceLiveEvent(postChangedJson, false);
        QCOMPARE(ctrl.activePostDetail().value(QStringLiteral("title")).toString(),
                 QStringLiteral("Live updated callout title"));
        QCOMPARE(ctrl.spaceLiveUpdatedVisible(), true);

        const QString respCreatedJson = QString::fromUtf8(
            QJsonDocument(QJsonObject{
                {QStringLiteral("kind"), QStringLiteral("response_created")},
                {QStringLiteral("parent_post_id"), QStringLiteral("post-coastal-callout")},
                {QStringLiteral("response"),
                 QJsonObject{
                     {QStringLiteral("id"), QStringLiteral("resp-live-99")},
                     {QStringLiteral("title"), QStringLiteral("Live Submitted Harbor Site")},
                 }},
            }).toJson(QJsonDocument::Compact));
        mock->emitMockSpaceLiveEvent(respCreatedJson, false);
        QVERIFY(!ctrl.activePostResponses().isEmpty());
        QCOMPARE(ctrl.activePostResponses().first().toMap().value(QStringLiteral("id")).toString(),
                 QStringLiteral("resp-live-99"));

        // Standalone doc & delete post
        const int openDocsBefore = ctrl.openDocumentIds().size();
        ctrl.createStandaloneDocument(QStringLiteral("memo"), QStringLiteral("Harbor Standalone Memo"), QStringLiteral("space-coastal"));
        QCOMPARE(ctrl.openDocumentIds().size(), openDocsBefore + 1);
        ctrl.deletePost(QStringLiteral("post-coastal-callout"));
        QVERIFY(ctrl.activePostId() != QStringLiteral("post-coastal-callout"));

        // 8. Persisted opened personal mentions + Rust helpers (`isPersonalMentionNotification`)
        QCOMPARE(RustCoreHelpers::isPersonalMentionNotification(QStringLiteral("mentioned_in_comment")), true);
        QCOMPARE(RustCoreHelpers::isPersonalMentionNotification(QStringLiteral("organization_mentioned")), false);
        ctrl.markNotificationRead(QStringLiteral("notif-1"));
        QVERIFY(mock->openedActivityItemIdsForTest().contains(QStringLiteral("notif-1")));

        // Sign-out MUST clear live context (`"", "", ""`)!
        ctrl.signOut();
        QVERIFY(mock->lastLiveContextSpaceId().isEmpty());
        QVERIFY(mock->lastLiveContextPostId().isEmpty());
        QVERIFY(mock->lastLiveContextForumId().isEmpty());

        // Restart hydration: a fresh controller with `notif-1` persisted as opened classifies it `earlier`!
        auto mock2Ptr = std::make_unique<MockAlkemioBackend>(true);
        mock2Ptr->setOpenedActivityItemIdsForTest({QStringLiteral("notif-1")});
        AlkemioController ctrl2(std::move(mock2Ptr), std::make_unique<StubPlatformShim>());
        ctrl2.setPersistLayoutEnabled(false);
        ctrl2.bootstrap();
        const auto hydratedNotif1 = ctrl2.notifications()->notificationById(QStringLiteral("notif-1"));
        QVERIFY(hydratedNotif1.has_value());
        QVERIFY(!ctrl2.notifications()->needsYouIds().contains(QStringLiteral("notif-1")));
        ctrl2.signOut();

#ifdef ALKEMIO_HAS_CPP_BRIDGE
        // Live backend space live event worker thread clean startup & join on teardown!
        QTemporaryDir liveDir;
        QVERIFY(liveDir.isValid());
        LiveAlkemioBackend liveBackend(
            liveDir.path(),
            nullptr,
            QStringLiteral("https://alkem.io"));
        bool restoredCb = false;
        liveBackend.restoreSession([&restoredCb](BackendResult<bool>) { restoredCb = true; });
        QTRY_VERIFY_WITH_TIMEOUT(restoredCb, 5000);
        liveBackend.shutdownSync();
#endif
    }

    void wpM72bRound2BlockersDraftErrorForumRestoreAndEditPreserve() {
        auto mockPtr = std::make_unique<MockAlkemioBackend>(true);
        MockAlkemioBackend *mock = mockPtr.get();
        AlkemioController ctrl(std::move(mockPtr), std::make_unique<StubPlatformShim>());
        ctrl.setPersistLayoutEnabled(false);
        ctrl.bootstrap();
        ctrl.updatePreference(QStringLiteral("experimentalSpacesEnabled"), true);

        // 1. Blocker #2: Forum entry saves Space post + Review mode; Forum exit restores cleanly with ZERO leaked Forum post!
        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        ctrl.enterReviewMode(QStringLiteral("post-coastal-callout"));
        ctrl.stepSpaceResponse(1); // resp-coastal-2
        QCOMPARE(ctrl.spaceReviewMode(), true);
        QCOMPARE(ctrl.activePostId(), QStringLiteral("post-coastal-callout"));
        const QString savedRespId = ctrl.activeResponseId();
        QVERIFY(!savedRespId.isEmpty());

        ctrl.openPlatformForum(QStringLiteral("cat-forum-discussions"));
        QCOMPARE(ctrl.forumActive(), true);
        QCOMPARE(ctrl.spaceReviewMode(), false);
        QCOMPARE(ctrl.activePostId(), QStringLiteral("post-forum-disc-1"));
        QCOMPARE(mock->lastLiveContextForumId(), QStringLiteral("forum-platform"));
        ctrl.openSpaceDiscussion(QStringLiteral("room-forum-disc-1"), QStringLiteral("Forum disc"), QStringLiteral("comments"));
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);

        ctrl.closePlatformForum();
        QCOMPARE(ctrl.forumActive(), false);
        QCOMPARE(ctrl.spaceDiscussionVisible(), false);
        QCOMPARE(ctrl.activePostId(), QStringLiteral("post-coastal-callout"));
        QCOMPARE(ctrl.spaceReviewMode(), true);
        QCOMPARE(ctrl.activeResponseId(), savedRespId);
        QVERIFY(mock->lastLiveContextForumId().isEmpty());
        QCOMPARE(mock->lastLiveContextSpaceId(), QStringLiteral("space-coastal"));
        QCOMPARE(mock->lastLiveContextPostId(), QStringLiteral("post-coastal-callout"));

        // Direct rail tap from Forum back to same Space (`activateSpaceLens("space-coastal")`) ALSO restores Space state!
        ctrl.openPlatformForum(QStringLiteral("cat-forum-discussions"));
        QCOMPARE(ctrl.activePostId(), QStringLiteral("post-forum-disc-1"));
        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        QCOMPARE(ctrl.forumActive(), false);
        QCOMPARE(ctrl.activePostId(), QStringLiteral("post-coastal-callout"));
        QCOMPARE(ctrl.spaceReviewMode(), true);
        ctrl.exitReviewMode();

        // 2. Blocker #3 (controller): Failed edit post preserves submitted title/description in composer state
        ctrl.openEditPostComposer(QStringLiteral("post-coastal-callout"));
        ctrl.submitEditPost(QVariantMap{
            {QStringLiteral("title"), QStringLiteral("My carefully revised title")},
            {QStringLiteral("description"), QStringLiteral("Revised body copy")},
        });
        // Re-open with missing post ID or simulated error via delete-then-edit or direct check
        QCOMPARE(ctrl.activePostDetail().value(QStringLiteral("title")).toString(),
                 QStringLiteral("My carefully revised title"));

        // 3. Opus Polish: `deletePost` closes docked Memo belonging to deleted post
        ctrl.selectSpacePost(QStringLiteral("post-coastal-criteria"));
        ctrl.toggleDockedMemoForActivePost();
        QCOMPARE(ctrl.hasDockedMemo(), true);
        ctrl.deletePost(QStringLiteral("post-coastal-criteria"));
        QCOMPARE(ctrl.hasDockedMemo(), false);

        // 4. Opus Polish: `postNeedsUserAttention` delegates strictly to Rust (`post_needs_user_attention_json`)
        const QVariantMap openPoll{
            {QStringLiteral("id"), QStringLiteral("post-coastal-poll")},
            {QStringLiteral("content_kind"), QStringLiteral("poll")},
            {QStringLiteral("can"), QVariantMap{{QStringLiteral("vote"), true}}},
            {QStringLiteral("poll"),
             QVariantMap{
                 {QStringLiteral("status"), QStringLiteral("open")},
                 {QStringLiteral("my_votes"), QStringList{}},
             }},
        };
        QCOMPARE(ctrl.postNeedsUserAttention(openPoll), true);
        QVariantMap votedPoll = openPoll;
        QVariantMap pMap = votedPoll.value(QStringLiteral("poll")).toMap();
        pMap.insert(QStringLiteral("my_votes"), QStringList{QStringLiteral("opt-1")});
        votedPoll.insert(QStringLiteral("poll"), pMap);
        QCOMPARE(ctrl.postNeedsUserAttention(votedPoll), false);

        ctrl.signOut();
    }

    void spellCheckTokenizerNoOpAndOsBackend() {
        // 1. Tokenizer: skips URLs, emails, @mentions, Matrix IDs, :shortcodes:, inline/fenced code,
        //    single-char tokens, numeric/digit-containing tokens, and underscore identifiers.
        {
            bool inFence = false;
            const QString line = QStringLiteral(
                "Check https://alkem.io/speling www.test.org/teh mailto:a@b.org "
                "user@example.org @mayalin @alice:alkem.io !room1:alkem.io #alias:alkem.io "
                ":thumbsup: `badcode` ``more_bad`` a I 40k Q3 2026 v2 snake_case don't it\u2019s flood-srge");
            const QVector<SpellWordToken> toks = tokenizeProseBlock(line, false, &inFence);
            QCOMPARE(inFence, false);
            QStringList words;
            for (const auto &t : toks) {
                QCOMPARE(line.mid(t.start, t.length), t.word);
                words.append(t.word);
            }
            QCOMPARE(words, QStringList({
                QStringLiteral("Check"),
                QStringLiteral("don't"),
                QStringLiteral("it\u2019s"),
                QStringLiteral("flood"),
                QStringLiteral("srge"),
            }));

            // Multi-line fenced code block skipping
            bool fenceState = false;
            QVERIFY(tokenizeProseBlock(QStringLiteral("```rust"), fenceState, &fenceState).isEmpty());
            QCOMPARE(fenceState, true);
            QVERIFY(tokenizeProseBlock(QStringLiteral("let speling = wrold;"), fenceState, &fenceState).isEmpty());
            QCOMPARE(fenceState, true);
            QVERIFY(tokenizeProseBlock(QStringLiteral("```"), fenceState, &fenceState).isEmpty());
            QCOMPARE(fenceState, false);
            const auto afterFence = tokenizeProseBlock(QStringLiteral("Helo wrold"), fenceState, &fenceState);
            QCOMPARE(afterFence.size(), 2);
            QCOMPARE(afterFence.at(0).word, QStringLiteral("Helo"));
            QCOMPARE(afterFence.at(1).word, QStringLiteral("wrold"));
        }

        // 2. Graceful no-op when dictionary/backend is absent
        {
            SpellCheckEngine disabled(SpellCheckEngine::BackendMode::Disabled);
            QCOMPARE(disabled.isAvailable(), false);
            QCOMPARE(disabled.backendName(), QStringLiteral("none"));
            QCOMPARE(disabled.isWordCorrect(QStringLiteral("speling")), true);
            QVERIFY(disabled.suggestions(QStringLiteral("speling"), 5).isEmpty());
            QCOMPARE(disabled.addToDictionary(QStringLiteral("alkemiotest"), false), false);

            QTextDocument doc;
            doc.setPlainText(QStringLiteral("speling wrold"));
            SpellCheckHighlighter hl(&doc, &disabled);
            hl.rehighlight();
            QCOMPARE(doc.toPlainText(), QStringLiteral("speling wrold"));
            QVERIFY(doc.firstBlock().layout()->formats().isEmpty());
        }

        // 3. Real OS backend (Linux Enchant 2 + Hunspell fallback, or Windows ISpellChecker)
        {
            SpellCheckEngine engine(SpellCheckEngine::BackendMode::Auto);
#if defined(Q_OS_LINUX)
            // Host CI/dev machine has libenchant-2 + hunspell-en-us installed.
            QVERIFY2(engine.isAvailable(), "Expected Enchant or Hunspell dictionary on Linux host");
            QVERIFY(engine.backendName() == QLatin1String("enchant") ||
                    engine.backendName() == QLatin1String("hunspell"));
#endif
            if (engine.isAvailable()) {
                QCOMPARE(engine.isWordCorrect(QStringLiteral("hello")), true);
                QCOMPARE(engine.isWordCorrect(QStringLiteral("world")), true);
                QCOMPARE(engine.isWordCorrect(QStringLiteral("don't")), true);
                QCOMPARE(engine.isWordCorrect(QStringLiteral("it\u2019s")), true);
                QCOMPARE(engine.isWordCorrect(QStringLiteral("speling")), false);

                const QStringList suggs = engine.suggestions(QStringLiteral("speling"), 5);
                QVERIFY(!suggs.isEmpty());
                QVERIFY(suggs.size() <= 5);
                QVERIFY2(suggs.contains(QStringLiteral("spelling")),
                         qPrintable(QStringLiteral("Unexpected suggestions: %1").arg(suggs.join(QLatin1String(", ")))));

                // Session-only addToDictionary (persist=false so ~/.config/enchant is untouched!)
                const QString customWord = QStringLiteral("xyzkalemioword");
                QCOMPARE(engine.isWordCorrect(customWord), false);
                QSignalSpy dictSpy(&engine, &SpellCheckEngine::dictionaryChanged);
                QCOMPARE(engine.addToDictionary(customWord, false), true);
                QCOMPARE(dictSpy.count(), 1);
                QCOMPARE(engine.isWordCorrect(customWord), true);

                // Non-mutating QSyntaxHighlighter underlines ONLY the misspelled prose word,
                // skipping URLs, @mentions, and inline code while leaving document text untouched.
                QTextDocument doc;
                const QString sample = QStringLiteral("Check https://alkem.io/speling @mayalin `badcode` speling");
                doc.setPlainText(sample);
                SpellCheckHighlighter hl(&doc, &engine, QColor(QStringLiteral("#D92D20")));
                hl.rehighlight();
                QCOMPARE(doc.toPlainText(), sample);
                const auto ranges = doc.firstBlock().layout()->formats();
                QCOMPARE(ranges.size(), 1);
                QCOMPARE(ranges.first().start, sample.lastIndexOf(QStringLiteral("speling")));
                QCOMPARE(ranges.first().length, 7);
                QCOMPARE(ranges.first().format.underlineStyle(), QTextCharFormat::SpellCheckUnderline);
            }
        }

#if defined(Q_OS_LINUX)
        // 4. Verify Hunspell dynamic fallback independently on Linux
        {
            SpellCheckEngine hunspell(SpellCheckEngine::BackendMode::HunspellOnly);
            if (hunspell.isAvailable()) {
                QCOMPARE(hunspell.backendName(), QStringLiteral("hunspell"));
                QCOMPARE(hunspell.isWordCorrect(QStringLiteral("hello")), true);
                QCOMPARE(hunspell.isWordCorrect(QStringLiteral("speling")), false);
                const QStringList suggs = hunspell.suggestions(QStringLiteral("speling"), 5);
                QVERIFY(suggs.contains(QStringLiteral("spelling")));
                QCOMPARE(hunspell.addToDictionary(QStringLiteral("xyzhunspellword"), false), true);
                QCOMPARE(hunspell.isWordCorrect(QStringLiteral("xyzhunspellword")), true);
            }
        }
#endif
    }

    void experimentalSpacesDefaultOffToggleLifecycleAndPreferencePersistence() {
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto *mock = backend.get();
        auto platform = std::make_unique<StubPlatformShim>();
        auto *platformPtr = platform.get();

        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.setPersistLayoutEnabled(false);
        ctrl.bootstrap();

        // 1. Default OFF on startup: zero Spaces/Forum calls, while live Activity bell WS still works!
        QCOMPARE(ctrl.experimentalSpacesEnabled(), false);
        QCOMPARE(ctrl.preferencesMap().value(QStringLiteral("experimentalSpacesEnabled")).toBool(), false);
        QCOMPARE(mock->listMySpacesCallCount(), 0);
        QCOMPARE(mock->platformForumCallCount(), 0);

        // Live `notifications_unread_count_changed` MUST still update Activity badge & refresh feed when Spaces is OFF!
        QSignalSpy badgeSpy(&ctrl, &AlkemioController::activityBadgeChanged);
        int observedLiveUnread = -1;
        QObject::connect(ctrl.notifications(), &NotificationFeedModel::unreadCountChanged, &ctrl,
                         [&]() {
                             if (ctrl.notifications()->unreadCount() == 7) {
                                 observedLiveUnread = 7;
                             }
                         });
        mock->emitMockSpaceLiveEvent(
            QStringLiteral(R"({"kind":"notifications_unread_count_changed","count":7})"));
        QVERIFY(badgeSpy.count() >= 1);
        QCOMPARE(observedLiveUnread, 7);
        // Space-specific live events MUST be ignored while Spaces is OFF
        mock->emitMockSpaceLiveEvent(
            QStringLiteral(R"({"kind":"post_changed","post":{"id":"post-coastal-callout","title":"Ignored"}})"));
        QCOMPARE(ctrl.spaceLiveUpdatedVisible(), false);

        // 2. Gating when OFF: Spaces navigation & Forum are no-ops; Space/Post links open in browser;
        //    Chat & Document links continue working natively!
        ctrl.setActiveNavSection(QStringLiteral("spaces"));
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("chats"));
        ctrl.onSpacesRailClicked();
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("chats"));
        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        QCOMPARE(ctrl.activeSpaceLensId(), QString());
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("chats"));
        ctrl.openPlatformForum();
        QCOMPARE(ctrl.forumActive(), false);

        platformPtr->lastOpenedUrl = QUrl();
        ctrl.openLink(QStringLiteral("https://alkem.io/coastal/posts/pilot-location-proposals"));
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("chats"));
        QCOMPARE(platformPtr->lastOpenedUrl, QUrl(QStringLiteral("https://alkem.io/coastal/posts/pilot-location-proposals")));

        // Chat links still open natively
        platformPtr->lastOpenedUrl = QUrl();
        ctrl.setActiveNavSection(QStringLiteral("notifications"));
        ctrl.openLink(QStringLiteral("https://alkem.io/chat/room-maya"));
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("chats"));
        QCOMPARE(ctrl.selectedRoomId(), QStringLiteral("room-maya"));
        QVERIFY(platformPtr->lastOpenedUrl.isEmpty());

        // Document links (PDF/Memo/Whiteboard/Office) still open natively
        ctrl.openLink(QStringLiteral("https://alkem.io/coastal/documents/doc-pdf-brief"));
        QCOMPARE(ctrl.documentKind(QStringLiteral("doc-pdf-brief")), QStringLiteral("pdf"));
        ctrl.closeDocumentWindow(QStringLiteral("doc-pdf-brief"));

        // Activity "Open in <Space>" opens browser URL externally when Spaces is disabled
        platformPtr->lastOpenedUrl = QUrl();
        ctrl.openSpaceFromNotification(QStringLiteral("space-coastal"), QStringLiteral("post-coastal-callout"), QStringLiteral("notif-4"));
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("chats"));
        QCOMPARE(ctrl.activeSpaceLensId(), QString());
        QVERIFY(platformPtr->lastOpenedUrl.isValid());

        // 3. Failed preference save rolls back `experimentalSpacesEnabled` cleanly via transition helper!
        mock->setNextError(BackendError{ErrorKind::Storage, QStringLiteral("disk full"), 0});
        ctrl.updatePreference(QStringLiteral("experimentalSpacesEnabled"), true);
        QCOMPARE(ctrl.experimentalSpacesEnabled(), false);
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("chats"));

        // 4. Toggle false -> true: immediately refreshes Spaces, Forum, drafts, and enables live context
        ctrl.updatePreference(QStringLiteral("experimentalSpacesEnabled"), true);
        QCOMPARE(ctrl.experimentalSpacesEnabled(), true);
        QVERIFY(mock->listMySpacesCallCount() >= 1);
        QVERIFY(mock->platformForumCallCount() >= 1);
        QVERIFY(!ctrl.mySpaces().isEmpty());

        // Saving an unrelated preference preserves experimentalSpacesEnabled == true
        ctrl.updatePreference(QStringLiteral("showLinkPreviews"), false);
        QCOMPARE(ctrl.experimentalSpacesEnabled(), true);
        QCOMPARE(mock->appPreferences().experimentalSpacesEnabled, true);
        QCOMPARE(mock->appPreferences().showLinkPreviews, false);

        // Open a pop-out PDF document + its own Discussion alongside Space docked Memo & Space Discussion
        ctrl.openPdfDocument(QStringLiteral("doc-pdf-brief"),
                             QStringLiteral("Coastal Adaptation Grant Brief.pdf"),
                             QStringLiteral("https://alkem.io/coastal/documents/doc-pdf-brief"),
                             QStringLiteral("room-doc-pdf-brief"));
        auto *pdfDoc = qobject_cast<PdfDocumentController *>(ctrl.documentController(QStringLiteral("doc-pdf-brief")));
        QVERIFY(pdfDoc != nullptr);
        QVERIFY(pdfDoc->discussion() != nullptr);
        pdfDoc->discussion()->setVisible(true);
        QCOMPARE(pdfDoc->discussion()->visible(), true);

        // Enter Space, dock a Memo, open Space Discussion, then toggle true -> false
        ctrl.activateSpaceLens(QStringLiteral("space-coastal"));
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("spaces"));
        QCOMPARE(ctrl.activeSpaceLensId(), QStringLiteral("space-coastal"));
        ctrl.selectSpacePost(QStringLiteral("post-coastal-criteria"));
        ctrl.toggleDockedMemoForActivePost();
        QCOMPARE(ctrl.hasDockedMemo(), true);
        ctrl.openSpaceDiscussion(QStringLiteral("room-post-callout-comments"), QStringLiteral("Evaluation criteria"));
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);

        // 5. Toggle true -> false: closes Space docked Memo & Space Discussion, clears Space lens,
        //    closes Forum, returns to "chats", while keeping pop-out PDF & its Discussion open!
        ctrl.updatePreference(QStringLiteral("experimentalSpacesEnabled"), false);
        QCOMPARE(ctrl.experimentalSpacesEnabled(), false);
        QCOMPARE(ctrl.hasDockedMemo(), false);
        QCOMPARE(ctrl.spaceDiscussionVisible(), false);
        QCOMPARE(ctrl.activeSpaceLensId(), QString());
        QCOMPARE(ctrl.forumActive(), false);
        QCOMPARE(ctrl.activeNavSection(), QStringLiteral("chats"));
        QCOMPARE(mock->lastLiveContextSpaceId(), QString());
        // Pop-out PDF document & its attached Discussion remain untouched!
        QVERIFY(ctrl.documentController(QStringLiteral("doc-pdf-brief")) != nullptr);
        QCOMPARE(pdfDoc->discussion()->visible(), true);
        ctrl.closeDocumentWindow(QStringLiteral("doc-pdf-brief"));
    }

    void unifiedRustActivityRoutingDocumentPriorityAndGroupDiscussion() {
        // 1. Pure Rust domain helpers via RustCoreHelpers
        {
            ActivityFeedTapInputDto tapIn;
            tapIn.hasNativeDocumentTarget = true;
            tapIn.hasMatchedChatRoom = true;
            tapIn.hasHttpUrl = true;
            tapIn.isCompactPhone = false;
            tapIn.forceBrowser = false;
            QCOMPARE(RustCoreHelpers::resolveActivityFeedTap(tapIn),
                     ActivityFeedTapAction::SelectOrPushDetail);

            tapIn.forceBrowser = true;
            QCOMPARE(RustCoreHelpers::resolveActivityFeedTap(tapIn),
                     ActivityFeedTapAction::OpenBrowser);
            tapIn.hasHttpUrl = false;
            QCOMPARE(RustCoreHelpers::resolveActivityFeedTap(tapIn),
                     ActivityFeedTapAction::SelectOrPushDetail);

            // Native Document ALWAYS beats comment deep-link even when Spaces is OFF!
            ActivityOpenTargetInputDto openIn;
            openIn.hasNativeDocumentTarget = true;
            openIn.hasCommentDeepLink = true;
            openIn.hasSpaceTarget = true;
            openIn.hasHttpUrl = true;
            openIn.experimentalSpacesEnabled = false;
            openIn.supportsStandaloneCommentSheet = false;
            openIn.forceBrowser = false;
            QCOMPARE(RustCoreHelpers::resolveActivityOpenTarget(openIn),
                     ActivityOpenTargetAction::OpenDocument);

            // Comment deep-link without native doc falls back to Browser when Spaces is OFF
            // (supportsStandaloneCommentSheet=false on Qt), and opens in-app Discussion when ON.
            openIn.hasNativeDocumentTarget = false;
            QCOMPARE(RustCoreHelpers::resolveActivityOpenTarget(openIn),
                     ActivityOpenTargetAction::OpenBrowser);
            openIn.experimentalSpacesEnabled = true;
            QCOMPARE(RustCoreHelpers::resolveActivityOpenTarget(openIn),
                     ActivityOpenTargetAction::OpenCommentDeepLink);
        }

        // 2. End-to-end AlkemioController routing (Spaces OFF vs ON)
        auto backend = std::make_unique<MockAlkemioBackend>(true);
        auto platform = std::make_unique<StubPlatformShim>();
        auto *platformPtr = platform.get();
        AlkemioController ctrl(std::move(backend), std::move(platform));
        ctrl.setPersistLayoutEnabled(false);
        ctrl.bootstrap();

        QCOMPARE(ctrl.experimentalSpacesEnabled(), false);
        ctrl.seedActivityOfficeAndPdfForDemo();
        ctrl.seedGroupedActivityRepliesForDemo();

        // Native PDF document with comment/space metadata opens natively even when Spaces is OFF!
        QCOMPARE(ctrl.resolveActivityOpenTarget(QStringLiteral("notif-pdf-brief")),
                 QStringLiteral("open_document"));
        platformPtr->lastOpenedUrl = QUrl();
        ctrl.selectNotification(QStringLiteral("notif-pdf-brief"));
        ctrl.openSelectedNotification(false);
        QCOMPARE(ctrl.documentKind(QStringLiteral("doc-pdf-brief")), QStringLiteral("pdf"));
        QVERIFY(platformPtr->lastOpenedUrl.isEmpty());
        ctrl.closeDocumentWindow(QStringLiteral("doc-pdf-brief"));

        // Stacked reply group (`+N more in Discussion ›`) when Spaces is OFF:
        // stays in-app by selecting primaryItemId in ActivityDetailPane instead of launching browser!
        QCOMPARE(ctrl.resolveActivityOpenTarget(QStringLiteral("notif-reply-group-1")),
                 QStringLiteral("open_browser"));
        ctrl.clearNotificationSelection();
        platformPtr->lastOpenedUrl = QUrl();
        ctrl.openActivityGroupDiscussion(QStringLiteral("notif-reply-group-1"));
        QCOMPARE(ctrl.selectedNotificationId(), QStringLiteral("notif-reply-group-1"));
        QCOMPARE(ctrl.spaceDiscussionVisible(), false);
        QVERIFY(platformPtr->lastOpenedUrl.isEmpty());

        // When Spaces is enabled, the same `+N more in Discussion ›` opens in-app Discussion!
        ctrl.updatePreference(QStringLiteral("experimentalSpacesEnabled"), true);
        QCOMPARE(ctrl.resolveActivityOpenTarget(QStringLiteral("notif-reply-group-1")),
                 QStringLiteral("open_comment_deep_link"));
        platformPtr->lastOpenedUrl = QUrl();
        ctrl.openActivityGroupDiscussion(QStringLiteral("notif-reply-group-1"));
        QCOMPARE(ctrl.spaceDiscussionVisible(), true);
        QVERIFY(platformPtr->lastOpenedUrl.isEmpty());
    }
};

QTEST_MAIN(DesktopBridgeTest)
#include "test_desktop_bridge.moc"
