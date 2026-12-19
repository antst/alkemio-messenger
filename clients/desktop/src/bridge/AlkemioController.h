#pragma once

#include "bridge/AlkemioBackend.h"
#include "bridge/FolderListModel.h"
#include "bridge/MemberListModel.h"
#include "bridge/QuickSwitcherModel.h"
#include "bridge/RoomListModel.h"
#include "bridge/TimelineModel.h"
#include "platform/PlatformShim.h"

#include <QHash>
#include <QObject>
#include <QTimer>
#include <QUrl>
#include <memory>

namespace alkemio::bridge {

/// Thin QML-facing controller facade over `AlkemioBackend` and `PlatformShim`.
class AlkemioController final : public QObject {
    Q_OBJECT

    Q_PROPERTY(QString authState READ authState NOTIFY authStateChanged)
    Q_PROPERTY(QString serverUrl READ serverUrl NOTIFY serverChanged)
    Q_PROPERTY(QString serverHost READ serverHost NOTIFY serverChanged)
    Q_PROPERTY(bool isCustomServer READ isCustomServer NOTIFY serverChanged)
    Q_PROPERTY(QString syncBannerText READ syncBannerText NOTIFY syncStateChanged)
    Q_PROPERTY(bool isConnected READ isConnected NOTIFY syncStateChanged)

    Q_PROPERTY(QString themePreference READ themePreference WRITE setThemePreference NOTIFY appearanceChanged)
    Q_PROPERTY(bool darkMode READ darkMode NOTIFY appearanceChanged)
    Q_PROPERTY(bool reducedMotion READ reducedMotion NOTIFY appearanceChanged)
    Q_PROPERTY(bool highContrast READ highContrast NOTIFY appearanceChanged)

    Q_PROPERTY(RoomListModel *rooms READ rooms CONSTANT)
    Q_PROPERTY(FolderListModel *folders READ folders CONSTANT)
    Q_PROPERTY(QuickSwitcherModel *quickSwitcher READ quickSwitcher CONSTANT)
    Q_PROPERTY(TimelineModel *timeline READ timeline CONSTANT)
    Q_PROPERTY(MemberListModel *members READ members CONSTANT)

    Q_PROPERTY(QString selectedFolderId READ selectedFolderId NOTIFY selectedFolderChanged)
    Q_PROPERTY(QString composerText READ composerText WRITE setComposerText NOTIFY composerTextChanged)
    Q_PROPERTY(QString replyingToMessageId READ replyingToMessageId NOTIFY composerActionChanged)
    Q_PROPERTY(QString replyingToSender READ replyingToSender NOTIFY composerActionChanged)
    Q_PROPERTY(QString replyingToSnippet READ replyingToSnippet NOTIFY composerActionChanged)
    Q_PROPERTY(QString editingMessageId READ editingMessageId NOTIFY composerActionChanged)
    Q_PROPERTY(QString editingInitialText READ editingInitialText NOTIFY composerActionChanged)

    Q_PROPERTY(QString selectedRoomId READ selectedRoomId NOTIFY selectedRoomChanged)
    Q_PROPERTY(QString selectedRoomTitle READ selectedRoomTitle NOTIFY selectedRoomChanged)
    Q_PROPERTY(QString selectedRoomSubtitle READ selectedRoomSubtitle NOTIFY selectedRoomChanged)
    Q_PROPERTY(QString selectedRoomMonogram READ selectedRoomMonogram NOTIFY selectedRoomChanged)
    Q_PROPERTY(int selectedRoomColorIndex READ selectedRoomColorIndex NOTIFY selectedRoomChanged)
    Q_PROPERTY(bool selectedRoomIsGroup READ selectedRoomIsGroup NOTIFY selectedRoomChanged)
    Q_PROPERTY(bool selectedRoomIsOnline READ selectedRoomIsOnline NOTIFY selectedRoomChanged)
    Q_PROPERTY(bool selectedRoomIsAi READ selectedRoomIsAi NOTIFY selectedRoomChanged)
    Q_PROPERTY(bool selectedRoomHasActiveCall READ selectedRoomHasActiveCall NOTIFY selectedRoomChanged)
    Q_PROPERTY(QString selectedRoomCallSummary READ selectedRoomCallSummary NOTIFY selectedRoomChanged)

    Q_PROPERTY(QString inspectorMode READ inspectorMode WRITE setInspectorMode NOTIFY inspectorModeChanged)
    Q_PROPERTY(QString windowTitle READ windowTitle NOTIFY windowTitleChanged)

    Q_PROPERTY(QString toastMessage READ toastMessage NOTIFY toastChanged)
    Q_PROPERTY(QString toastDetails READ toastDetails NOTIFY toastChanged)
    Q_PROPERTY(bool hasToast READ hasToast NOTIFY toastChanged)

public:
    static constexpr auto kDefaultServerUrl = "https://alkem.io";

    explicit AlkemioController(std::unique_ptr<AlkemioBackend> backend,
                               std::unique_ptr<alkemio::platform::PlatformShim> platform,
                               QObject *parent = nullptr);

    AlkemioBackend *backend() const { return m_backend.get(); }

    QString authState() const { return m_authState; }
    QString serverUrl() const { return m_serverUrl; }
    QString serverHost() const;
    bool isCustomServer() const { return m_serverUrl != QLatin1String(kDefaultServerUrl); }
    QString syncBannerText() const { return m_syncBannerText; }
    bool isConnected() const { return m_syncStatus.kind == SyncStatusKind::Syncing; }

    QString themePreference() const { return m_themePreference; }
    void setThemePreference(const QString &pref);
    bool darkMode() const;
    bool reducedMotion() const;
    bool highContrast() const;

    RoomListModel *rooms() { return &m_rooms; }
    FolderListModel *folders() { return &m_folders; }
    QuickSwitcherModel *quickSwitcher() { return &m_quickSwitcher; }
    TimelineModel *timeline() { return &m_timeline; }
    MemberListModel *members() { return &m_members; }

    QString selectedFolderId() const { return m_selectedFolderId; }
    QString composerText() const { return m_composerText; }
    void setComposerText(const QString &text);
    QString replyingToMessageId() const { return m_replyingToMessageId; }
    QString replyingToSender() const { return m_replyingToSender; }
    QString replyingToSnippet() const { return m_replyingToSnippet; }
    QString editingMessageId() const { return m_editingMessageId; }
    QString editingInitialText() const { return m_editingInitialText; }

    QString selectedRoomId() const { return m_selectedRoomId; }
    QString selectedRoomTitle() const;
    QString selectedRoomSubtitle() const;
    QString selectedRoomMonogram() const;
    int selectedRoomColorIndex() const;
    bool selectedRoomIsGroup() const;
    bool selectedRoomIsOnline() const;
    bool selectedRoomIsAi() const;
    bool selectedRoomHasActiveCall() const;
    QString selectedRoomCallSummary() const;

    QString inspectorMode() const { return m_inspectorMode; }
    void setInspectorMode(const QString &mode);
    QString windowTitle() const;

    QString toastMessage() const { return m_toastMessage; }
    QString toastDetails() const { return m_toastDetails; }
    bool hasToast() const { return !m_toastMessage.isEmpty(); }

    Q_INVOKABLE void bootstrap();
    Q_INVOKABLE QString setCustomServerUrl(const QString &rawUrl);
    Q_INVOKABLE void resetServerToDefault();
    Q_INVOKABLE void beginSignIn();
    Q_INVOKABLE void reopenSignInBrowser();
    Q_INVOKABLE void cancelSignIn();
    Q_INVOKABLE void completePendingSignIn(const QString &code, const QString &state);
    Q_INVOKABLE void signOut();

    Q_INVOKABLE void selectRoom(const QString &roomId);
    Q_INVOKABLE void selectNextRoom(int delta);
    Q_INVOKABLE void selectFolder(const QString &folderId);
    Q_INVOKABLE void selectFolderByIndex(int index);
    Q_INVOKABLE void stepFolder(int delta);
    Q_INVOKABLE void createFolder(const QString &title, const QString &iconEmoji, const QStringList &roomIds);
    Q_INVOKABLE void updateFolder(const QString &folderId, const QString &title, const QString &iconEmoji, bool showsUnreadCount);
    Q_INVOKABLE void deleteFolder(const QString &folderId);
    Q_INVOKABLE void toggleRoomInFolder(const QString &folderId, const QString &roomId, bool isMember);
    Q_INVOKABLE void markFolderRead(const QString &folderId);
    Q_INVOKABLE void searchQuickSwitcher(const QString &query);
    Q_INVOKABLE void activateQuickSwitcherIndex(int index);

    Q_INVOKABLE void startReply(const QString &messageId, const QString &senderName, const QString &snippet);
    Q_INVOKABLE void startEdit(const QString &messageId, const QString &currentBody);
    Q_INVOKABLE void cancelComposerAction();
    Q_INVOKABLE void submitComposerText(const QString &text);

    Q_INVOKABLE void sendMessage(const QString &text, const QString &replyToId = QString());
    Q_INVOKABLE void toggleReaction(const QString &messageId, const QString &emojiKey);
    Q_INVOKABLE void loadOlderHistory();
    Q_INVOKABLE void toggleInspector(const QString &mode);
    Q_INVOKABLE void dismissToast();
    Q_INVOKABLE void showErrorToast(const BackendError &error);

signals:
    void authStateChanged();
    void serverChanged();
    void syncStateChanged();
    void appearanceChanged();
    void selectedRoomChanged();
    void selectedFolderChanged();
    void composerTextChanged();
    void composerActionChanged();
    void inspectorModeChanged();
    void windowTitleChanged();
    void toastChanged();

private:
    void setAuthState(const QString &state);
    void refreshRoomsAndSelection();
    void refreshFoldersAndBadges();
    void updateAppBadge();
    void showToastInternal(const QString &message, const QString &details = QString());

    std::unique_ptr<AlkemioBackend> m_backend;
    std::unique_ptr<alkemio::platform::PlatformShim> m_platform;

    RoomListModel m_rooms;
    FolderListModel m_folders;
    QuickSwitcherModel m_quickSwitcher;
    TimelineModel m_timeline;
    MemberListModel m_members;

    QString m_selectedFolderId = QStringLiteral("all");
    QString m_composerText;
    QHash<QString, QString> m_localDrafts;
    QString m_replyingToMessageId;
    QString m_replyingToSender;
    QString m_replyingToSnippet;
    QString m_editingMessageId;
    QString m_editingInitialText;

    QString m_authState = QStringLiteral("signed_out");
    QString m_serverUrl = QString::fromLatin1(kDefaultServerUrl);
    QUrl m_pendingAuthorizeUrl;
    QString m_pendingLoginState;
    SyncStatusDto m_syncStatus;
    QString m_syncBannerText;
    QString m_themePreference = QStringLiteral("system");
    QString m_selectedRoomId;
    QString m_inspectorMode;

    QString m_toastMessage;
    QString m_toastDetails;
    QTimer m_toastTimer;
};

} // namespace alkemio::bridge
