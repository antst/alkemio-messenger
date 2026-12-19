#include "bridge/AlkemioController.h"
#include "bridge/LiveAlkemioBackend.h"
#include "bridge/MockAlkemioBackend.h"
#include "bridge/RoomListModel.h"
#include "bridge/TimelineModel.h"
#include "bridge/UserFacingError.h"
#include "platform/PlatformShim.h"
#ifdef Q_OS_LINUX
#include "platform/linux/LinuxPlatformShim.h"
#include "platform/linux/LinuxSecureStore.h"
#endif

#include <QFile>
#include <QFileInfo>
#include <QRegularExpression>
#include <QTemporaryDir>
#include <QtTest>

using namespace alkemio::bridge;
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
    QStringList clearedChats;
    bool supportsPermissionQuery() const override { return false; }
    void showNotification(const QString &, const QString &, const QString &, bool) override {}
    void clearChatNotifications(const QString &chatId) override { clearedChats.append(chatId); }
};

class StubAppBadgeShim final : public AppBadgeShim {
public:
    int lastCount = 0;
    void setUnreadCount(int count) override { lastCount = count; }
    int unreadCount() const override { return lastCount; }
};

class StubAutostartShim final : public AutostartShim {
public:
    bool enabled = false;
    bool isEnabled() const override { return enabled; }
    bool setEnabled(bool e) override {
        enabled = e;
        return true;
    }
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
};

} // namespace

class DesktopBridgeTest : public QObject {
    Q_OBJECT

private slots:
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
        QCOMPARE(model.data(model.index(1), TimelineModel::IsGroupStartRole).toBool(), false);
        QCOMPARE(model.data(model.index(2), TimelineModel::ShowUnreadDividerRole).toBool(), true);
        QCOMPARE(model.data(model.index(2), TimelineModel::IsGroupStartRole).toBool(), true);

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
};

QTEST_MAIN(DesktopBridgeTest)
#include "test_desktop_bridge.moc"
