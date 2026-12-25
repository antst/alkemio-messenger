#pragma once

#include "bridge/AlkemioBackend.h"
#include "bridge/FolderListModel.h"
#include "bridge/MemberListModel.h"
#include "bridge/MemoDocumentController.h"
#include "bridge/NotificationFeedModel.h"
#include "bridge/QuickSwitcherModel.h"
#include "bridge/RoomListModel.h"
#include "bridge/SharedContentModel.h"
#include "bridge/SoundPlayer.h"
#include "bridge/TimelineModel.h"
#include "bridge/WhiteboardDocumentController.h"
#include "bridge/WopiDocumentController.h"
#include "bridge/PdfDocumentController.h"
#include "bridge/DocumentDiscussionController.h"
#include "calls/CallVideoSurface.h"
#include "calls/LocalCameraCapture.h"
#include "platform/MediaDeviceManager.h"
#include "platform/PlatformShim.h"
#include "platform/ScreenCaptureShim.h"

#include <QHash>
#include <QMutex>
#include <QObject>
#include <QSet>
#include <QThreadPool>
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
    Q_PROPERTY(NotificationFeedModel *notifications READ notifications CONSTANT)
    Q_PROPERTY(SharedContentModel *sharedContent READ sharedContent CONSTANT)
    Q_PROPERTY(TimelineModel *timeline READ timeline CONSTANT)
    Q_PROPERTY(MemberListModel *members READ members CONSTANT)

    Q_PROPERTY(QString activeNavSection READ activeNavSection WRITE setActiveNavSection NOTIFY activeNavSectionChanged)
    Q_PROPERTY(bool windowActive READ windowActive WRITE setWindowActive NOTIFY windowActiveChanged)
    Q_PROPERTY(bool timelineAtBottom READ timelineAtBottom WRITE setTimelineAtBottom NOTIFY timelineAtBottomChanged)
    Q_PROPERTY(QString selectedNotificationId READ selectedNotificationId NOTIFY selectedNotificationChanged)
    Q_PROPERTY(QVariantMap selectedNotification READ selectedNotificationMap NOTIFY selectedNotificationChanged)
    Q_PROPERTY(QVariantMap selectedActivityPoll READ selectedActivityPoll NOTIFY selectedNotificationChanged)
    Q_PROPERTY(int activityBadgeCount READ activityBadgeCount NOTIFY activityBadgeChanged)
    Q_PROPERTY(QVariantMap preferences READ preferencesMap NOTIFY preferencesChanged)
    Q_PROPERTY(bool experimentalSpacesEnabled READ experimentalSpacesEnabled NOTIFY preferencesChanged)
    Q_PROPERTY(bool closeToTray READ closeToTray NOTIFY preferencesChanged)
    Q_PROPERTY(bool trayAvailable READ trayAvailable CONSTANT)
    Q_PROPERTY(QString sendKeyBehavior READ sendKeyBehavior NOTIFY preferencesChanged)
    Q_PROPERTY(int effectiveBadgeCount READ effectiveBadgeCount NOTIFY windowTitleChanged)

    Q_PROPERTY(QVariantMap selectedContactProfile READ selectedContactProfile NOTIFY selectedContactProfileChanged)
    Q_PROPERTY(bool selectedContactProfileLoading READ selectedContactProfileLoading NOTIFY selectedContactProfileChanged)

    Q_PROPERTY(QVariantMap myProfile READ myProfile NOTIFY myProfileChanged)
    Q_PROPERTY(bool myProfileLoading READ myProfileLoading NOTIFY myProfileChanged)
    Q_PROPERTY(bool myProfileSaving READ myProfileSaving NOTIFY myProfileChanged)
    Q_PROPERTY(bool myAvatarUploading READ myAvatarUploading NOTIFY myProfileChanged)

    Q_PROPERTY(QVariantMap accountPrivacy READ accountPrivacyMap NOTIFY accountPrivacyChanged)
    Q_PROPERTY(bool accountPrivacyLoading READ accountPrivacyLoading NOTIFY accountPrivacyChanged)
    Q_PROPERTY(bool accountPrivacySaving READ accountPrivacySaving NOTIFY accountPrivacyChanged)

    Q_PROPERTY(int sharedMediaCount READ sharedMediaCount NOTIFY sharedContentCountsChanged)
    Q_PROPERTY(int sharedFilesCount READ sharedFilesCount NOTIFY sharedContentCountsChanged)
    Q_PROPERTY(int sharedLinksCount READ sharedLinksCount NOTIFY sharedContentCountsChanged)
    Q_PROPERTY(QString sharedContentTab READ sharedContentTab WRITE setSharedContentTab NOTIFY sharedContentTabChanged)

    Q_PROPERTY(QString selectedFolderId READ selectedFolderId NOTIFY selectedFolderChanged)
    Q_PROPERTY(QString composerText READ composerText WRITE setComposerText NOTIFY composerTextChanged)
    Q_PROPERTY(QString replyingToMessageId READ replyingToMessageId NOTIFY composerActionChanged)
    Q_PROPERTY(QString replyingToSender READ replyingToSender NOTIFY composerActionChanged)
    Q_PROPERTY(QString replyingToSnippet READ replyingToSnippet NOTIFY composerActionChanged)
    Q_PROPERTY(QString editingMessageId READ editingMessageId NOTIFY composerActionChanged)
    Q_PROPERTY(QString editingInitialText READ editingInitialText NOTIFY composerActionChanged)

    Q_PROPERTY(QString selectedRoomId READ selectedRoomId NOTIFY selectedRoomChanged)
    Q_PROPERTY(QString selectedRoomTitle READ selectedRoomTitle NOTIFY selectedRoomChanged)
    Q_PROPERTY(QString selectedRoomTopic READ selectedRoomTopic NOTIFY selectedRoomChanged)
    Q_PROPERTY(QString selectedRoomSubtitle READ selectedRoomSubtitle NOTIFY selectedRoomChanged)
    Q_PROPERTY(QString selectedRoomMonogram READ selectedRoomMonogram NOTIFY selectedRoomChanged)
    Q_PROPERTY(int selectedRoomColorIndex READ selectedRoomColorIndex NOTIFY selectedRoomChanged)
    Q_PROPERTY(bool selectedRoomIsGroup READ selectedRoomIsGroup NOTIFY selectedRoomChanged)
    Q_PROPERTY(bool selectedRoomIsOnline READ selectedRoomIsOnline NOTIFY selectedRoomChanged)
    Q_PROPERTY(QString selectedRoomPresence READ selectedRoomPresence NOTIFY selectedRoomChanged)
    Q_PROPERTY(QString selectedRoomPresenceLabel READ selectedRoomPresenceLabel NOTIFY selectedRoomChanged)
    Q_PROPERTY(bool selectedRoomIsAi READ selectedRoomIsAi NOTIFY selectedRoomChanged)
    Q_PROPERTY(bool selectedRoomIsMuted READ selectedRoomIsMuted NOTIFY selectedRoomChanged)
    Q_PROPERTY(bool selectedRoomIsPinned READ selectedRoomIsPinned NOTIFY selectedRoomChanged)
    Q_PROPERTY(bool selectedRoomIsArchived READ selectedRoomIsArchived NOTIFY selectedRoomChanged)
    Q_PROPERTY(bool selectedRoomCanEditInfo READ selectedRoomCanEditInfo NOTIFY selectedRoomChanged)
    Q_PROPERTY(bool selectedRoomCanInvite READ selectedRoomCanInvite NOTIFY selectedRoomChanged)
    Q_PROPERTY(bool selectedRoomCanResetConversation READ selectedRoomCanResetConversation NOTIFY selectedRoomChanged)
    Q_PROPERTY(QStringList selectedRoomFolderIds READ selectedRoomFolderIds NOTIFY selectedRoomChanged)
    Q_PROPERTY(bool selectedRoomHasActiveCall READ selectedRoomHasActiveCall NOTIFY selectedRoomChanged)
    Q_PROPERTY(QString selectedRoomCallSummary READ selectedRoomCallSummary NOTIFY selectedRoomChanged)
    Q_PROPERTY(bool selectedRoomCanStartCall READ selectedRoomCanStartCall NOTIFY selectedRoomChanged)

    // Slice 6: Rich Thread Inspector
    Q_PROPERTY(TimelineModel *threadReplies READ threadReplies CONSTANT)
    Q_PROPERTY(QString activeThreadMessageId READ activeThreadMessageId NOTIFY activeThreadChanged)
    Q_PROPERTY(QVariantMap activeThreadRoot READ activeThreadRoot NOTIFY activeThreadChanged)

    // Slice 6 / WP-M6: Single Call Surface, Live Video Hub, Capture & Device Shims
    Q_PROPERTY(bool supportsLiveCalls READ supportsLiveCalls CONSTANT)
    Q_PROPERTY(QObject *callVideoHub READ callVideoHub CONSTANT)
    Q_PROPERTY(QObject *mediaDevices READ mediaDevices CONSTANT)
    Q_PROPERTY(bool hasActiveCall READ hasActiveCall NOTIFY callStateChanged)
    Q_PROPERTY(QString callSurfaceMode READ callSurfaceMode NOTIFY callStateChanged)
    Q_PROPERTY(QString callLayoutMode READ callLayoutMode NOTIFY callStateChanged)
    Q_PROPERTY(int callGridColumns READ callGridColumns NOTIFY callStateChanged)
    Q_PROPERTY(QString callRoomId READ callRoomId NOTIFY callStateChanged)
    Q_PROPERTY(QString callRoomTitle READ callRoomTitle NOTIFY callStateChanged)
    Q_PROPERTY(QString callElapsedText READ callElapsedText NOTIFY callElapsedChanged)
    Q_PROPERTY(bool callMicEnabled READ callMicEnabled NOTIFY callStateChanged)
    Q_PROPERTY(bool callCameraEnabled READ callCameraEnabled NOTIFY callStateChanged)
    Q_PROPERTY(bool callScreenSharing READ callScreenSharing NOTIFY callStateChanged)
    Q_PROPERTY(bool hasActiveScreenShare READ hasActiveScreenShare NOTIFY callStateChanged)
    Q_PROPERTY(QString callSharingSourceTitle READ callSharingSourceTitle NOTIFY callStateChanged)
    Q_PROPERTY(QString callSharingParticipantId READ callSharingParticipantId NOTIFY callStateChanged)
    Q_PROPERTY(QString callSharingPresenterName READ callSharingPresenterName NOTIFY callStateChanged)
    Q_PROPERTY(bool activeCallUndocked READ activeCallUndocked NOTIFY callStateChanged)
    Q_PROPERTY(bool callChatVisible READ callChatVisible NOTIFY callChatChanged)
    Q_PROPERTY(int callChatUnreadCount READ callChatUnreadCount NOTIFY callChatChanged)
    Q_PROPERTY(TimelineModel *callTimeline READ callTimeline CONSTANT)
    Q_PROPERTY(QVariantList callParticipants READ callParticipantsVariant NOTIFY callStateChanged)
    Q_PROPERTY(QVariantMap screenShareCapabilities READ screenShareCapabilitiesMap NOTIFY callStateChanged)
    Q_PROPERTY(QVariantList screenShareSources READ screenShareSourcesVariant NOTIFY callStateChanged)
    Q_PROPERTY(QString screenShareError READ screenShareError NOTIFY callStateChanged)
    Q_PROPERTY(bool hasIncomingCall READ hasIncomingCall NOTIFY incomingCallChanged)
    Q_PROPERTY(QVariantMap incomingCall READ incomingCallMap NOTIFY incomingCallChanged)

    Q_PROPERTY(QString inspectorMode READ inspectorMode WRITE setInspectorMode NOTIFY inspectorModeChanged)
    Q_PROPERTY(int sidebarWidth READ sidebarWidth WRITE setSidebarWidth NOTIFY sidebarWidthChanged)
    Q_PROPERTY(QString windowTitle READ windowTitle NOTIFY windowTitleChanged)

    Q_PROPERTY(QString toastMessage READ toastMessage NOTIFY toastChanged)
    Q_PROPERTY(QString toastDetails READ toastDetails NOTIFY toastChanged)
    Q_PROPERTY(bool hasToast READ hasToast NOTIFY toastChanged)
    Q_PROPERTY(QStringList topReactionEmojis READ topReactionEmojis NOTIFY topReactionEmojisChanged)

    // WP-M7: Native Spaces Lens UX, Actionable Activity Queue, On-Demand RoomInterest & Return Strip
    Q_PROPERTY(QVariantList mySpaces READ mySpaces NOTIFY spacesChanged)
    Q_PROPERTY(QVariantList pinnedSpaces READ pinnedSpaces NOTIFY spacesChanged)
    Q_PROPERTY(QVariantList otherSpaces READ otherSpaces NOTIFY spacesChanged)
    Q_PROPERTY(QVariantList continueWorkingItems READ continueWorkingItems NOTIFY continueWorkingChanged)
    Q_PROPERTY(bool spacesSwitcherOpen READ spacesSwitcherOpen WRITE setSpacesSwitcherOpen NOTIFY spacesSwitcherChanged)
    Q_PROPERTY(QString activeSpaceLensId READ activeSpaceLensId NOTIFY activeSpaceChanged)
    Q_PROPERTY(QVariantMap activeSpaceDetail READ activeSpaceDetail NOTIFY activeSpaceChanged)
    Q_PROPERTY(QString spaceScope READ spaceScope NOTIFY spaceScopeChanged)
    Q_PROPERTY(QString activeSpaceStageId READ activeSpaceStageId NOTIFY spaceScopeChanged)
    Q_PROPERTY(QVariantList spaceVisibleStages READ spaceVisibleStages NOTIFY activeSpaceChanged)
    Q_PROPERTY(QVariantList spacePosts READ spacePosts NOTIFY spacePostsChanged)
    Q_PROPERTY(QVariantList spaceNeedsYouItems READ spaceNeedsYouItems NOTIFY spacePostsChanged)
    Q_PROPERTY(QVariantList spaceWorkingListPosts READ spaceWorkingListPosts NOTIFY spacePostsChanged)
    Q_PROPERTY(bool spacePostsHasNextPage READ spacePostsHasNextPage NOTIFY spacePostsChanged)
    Q_PROPERTY(QVariantList spaceMembers READ spaceMembers NOTIFY spaceMembersChanged)
    Q_PROPERTY(bool spaceMembersHasNextPage READ spaceMembersHasNextPage NOTIFY spaceMembersChanged)
    Q_PROPERTY(QVariantList spaceActivity READ spaceActivity NOTIFY spaceActivityChanged)
    Q_PROPERTY(QString activePostId READ activePostId NOTIFY activePostChanged)
    Q_PROPERTY(QVariantMap activePostDetail READ activePostDetail NOTIFY activePostChanged)
    Q_PROPERTY(bool spaceOutlineVisible READ spaceOutlineVisible WRITE setSpaceOutlineVisible NOTIFY spaceOutlineChanged)
    Q_PROPERTY(bool spaceWelcomeVisible READ spaceWelcomeVisible NOTIFY spaceWelcomeChanged)
    Q_PROPERTY(bool spaceReviewMode READ spaceReviewMode NOTIFY spaceReviewChanged)
    Q_PROPERTY(QVariantList activePostResponses READ activePostResponses NOTIFY spaceReviewChanged)
    Q_PROPERTY(bool postResponsesHasNextPage READ postResponsesHasNextPage NOTIFY spaceReviewChanged)
    Q_PROPERTY(QVariantList activityOpenPolls READ activityOpenPolls NOTIFY activityOpenPollsChanged)
    Q_PROPERTY(QString activeResponseId READ activeResponseId NOTIFY spaceReviewChanged)
    Q_PROPERTY(QVariantMap activeResponseDetail READ activeResponseDetail NOTIFY spaceReviewChanged)
    Q_PROPERTY(int activeResponseIndex READ activeResponseIndex NOTIFY spaceReviewChanged)
    Q_PROPERTY(bool spacesLoading READ spacesLoading NOTIFY spacesChanged)

    Q_PROPERTY(TimelineModel *spaceUpdatesTimeline READ spaceUpdatesTimeline CONSTANT)
    Q_PROPERTY(QString spaceUpdatesRoomId READ spaceUpdatesRoomId NOTIFY spaceUpdatesChanged)
    Q_PROPERTY(bool spaceUpdatesConnected READ spaceUpdatesConnected NOTIFY spaceUpdatesChanged)

    Q_PROPERTY(TimelineModel *spaceDiscussionTimeline READ spaceDiscussionTimeline CONSTANT)
    Q_PROPERTY(QString spaceDiscussionRoomId READ spaceDiscussionRoomId NOTIFY spaceDiscussionChanged)
    Q_PROPERTY(QString spaceDiscussionTitle READ spaceDiscussionTitle NOTIFY spaceDiscussionChanged)
    Q_PROPERTY(bool spaceDiscussionVisible READ spaceDiscussionVisible NOTIFY spaceDiscussionChanged)
    Q_PROPERTY(QString spaceDiscussionHighlightedMessageId READ spaceDiscussionHighlightedMessageId NOTIFY spaceDiscussionChanged)
    Q_PROPERTY(QString spaceDiscussionContextStartToken READ spaceDiscussionContextStartToken NOTIFY spaceDiscussionChanged)
    Q_PROPERTY(QString spaceDiscussionContextEndToken READ spaceDiscussionContextEndToken NOTIFY spaceDiscussionChanged)
    Q_PROPERTY(QString spaceDiscussionDraftPrefill READ spaceDiscussionDraftPrefill NOTIFY spaceDiscussionChanged)

    Q_PROPERTY(QVariantMap returnTarget READ returnTarget NOTIFY returnTargetChanged)
    Q_PROPERTY(bool hasReturnTarget READ hasReturnTarget NOTIFY returnTargetChanged)
    Q_PROPERTY(int activityQueueIndex READ activityQueueIndex NOTIFY selectedNotificationChanged)
    Q_PROPERTY(int activityQueueTotal READ activityQueueTotal NOTIFY selectedNotificationChanged)
    Q_PROPERTY(bool activityQueueActive READ activityQueueActive NOTIFY selectedNotificationChanged)
    Q_PROPERTY(QString dockedMemoId READ dockedMemoId NOTIFY dockedMemoChanged)
    Q_PROPERTY(QString dockedMemoTitle READ dockedMemoTitle NOTIFY dockedMemoChanged)
    Q_PROPERTY(QString dockedMemoDiscussionRoomId READ dockedMemoDiscussionRoomId NOTIFY dockedMemoChanged)
    Q_PROPERTY(QString dockedMemoOwnerTitle READ dockedMemoOwnerTitle NOTIFY dockedMemoChanged)
    Q_PROPERTY(int dockedMemoDiscussionCount READ dockedMemoDiscussionCount NOTIFY dockedMemoChanged)
    Q_PROPERTY(QObject *dockedMemoController READ dockedMemoController NOTIFY dockedMemoChanged)
    Q_PROPERTY(bool hasDockedMemo READ hasDockedMemo NOTIFY dockedMemoChanged)

    // WP-M7-2: Drafts, Composer, Watch, Search, Apply, Forum & Live Updates
    Q_PROPERTY(QVariantList spaceDrafts READ spaceDrafts NOTIFY spaceDraftsChanged)
    Q_PROPERTY(bool postComposerOpen READ postComposerOpen NOTIFY postComposerChanged)
    Q_PROPERTY(QVariantMap postComposerDraft READ postComposerDraft NOTIFY postComposerChanged)
    Q_PROPERTY(bool postComposerIsEdit READ postComposerIsEdit NOTIFY postComposerChanged)
    Q_PROPERTY(bool postComposerPublishing READ postComposerPublishing NOTIFY postComposerChanged)
    Q_PROPERTY(QString postComposerError READ postComposerError NOTIFY postComposerChanged)
    Q_PROPERTY(bool postComposerDraftSaved READ postComposerDraftSaved NOTIFY postComposerChanged)

    Q_PROPERTY(bool spaceUpdatesRoomWatched READ spaceUpdatesRoomWatched NOTIFY watchedRoomsChanged)
    Q_PROPERTY(bool spaceDiscussionRoomWatched READ spaceDiscussionRoomWatched NOTIFY watchedRoomsChanged)

    Q_PROPERTY(bool spaceSearchOpen READ spaceSearchOpen NOTIFY spaceSearchChanged)
    Q_PROPERTY(QString spaceSearchQuery READ spaceSearchQuery NOTIFY spaceSearchChanged)
    Q_PROPERTY(QString spaceSearchScope READ spaceSearchScope NOTIFY spaceSearchChanged)
    Q_PROPERTY(QString spaceSearchCategory READ spaceSearchCategory NOTIFY spaceSearchChanged)
    Q_PROPERTY(QVariantList spaceSearchBuckets READ spaceSearchBuckets NOTIFY spaceSearchChanged)
    Q_PROPERTY(bool spaceSearchLoading READ spaceSearchLoading NOTIFY spaceSearchChanged)
    Q_PROPERTY(bool spaceSearchHasMore READ spaceSearchHasMore NOTIFY spaceSearchChanged)
    Q_PROPERTY(bool spaceSearchHasSearched READ spaceSearchHasSearched NOTIFY spaceSearchChanged)
    Q_PROPERTY(QString spaceSearchError READ spaceSearchError NOTIFY spaceSearchChanged)

    Q_PROPERTY(bool spaceApplyDialogOpen READ spaceApplyDialogOpen NOTIFY spaceApplyChanged)
    Q_PROPERTY(QString spaceApplySpaceId READ spaceApplySpaceId NOTIFY spaceApplyChanged)
    Q_PROPERTY(QString spaceApplySpaceName READ spaceApplySpaceName NOTIFY spaceApplyChanged)
    Q_PROPERTY(QVariantMap spaceApplyForm READ spaceApplyForm NOTIFY spaceApplyChanged)
    Q_PROPERTY(bool spaceApplySubmitting READ spaceApplySubmitting NOTIFY spaceApplyChanged)
    Q_PROPERTY(QString spaceApplyError READ spaceApplyError NOTIFY spaceApplyChanged)

    Q_PROPERTY(bool forumAvailable READ forumAvailable NOTIFY forumChanged)
    Q_PROPERTY(bool forumActive READ forumActive NOTIFY forumChanged)
    Q_PROPERTY(QString forumId READ forumId NOTIFY forumChanged)
    Q_PROPERTY(QVariantList forumCategories READ forumCategories NOTIFY forumChanged)
    Q_PROPERTY(QString activeForumCategoryId READ activeForumCategoryId NOTIFY forumChanged)
    Q_PROPERTY(QVariantMap activeForumCategory READ activeForumCategory NOTIFY forumChanged)
    Q_PROPERTY(QVariantList activeForumPosts READ activeForumPosts NOTIFY forumChanged)

    Q_PROPERTY(bool spaceLiveUpdatedVisible READ spaceLiveUpdatedVisible NOTIFY spaceLiveUpdatedChanged)

public:
    static constexpr auto kDefaultServerUrl = "https://alkem.io";
    // Bounded avatar upload cap (20 MiB) checked off the GUI thread before reading file bytes.
    static constexpr qint64 kMaxAvatarFileBytes = 20LL * 1024 * 1024;

    static QString sanitizeSharedFilename(const QString &filename);
    static bool isSafeToDirectOpenFilename(const QString &filename);
    static QString sharedOpenStagingRoot();
    static void pruneSharedOpenStagingDir(std::optional<std::int64_t> olderThanMs = std::nullopt);
    static QString stageSharedFileForOpen(const QString &cachedPath,
                                          const QString &filename,
                                          bool *outSafeToDirectOpen = nullptr);
    /// Extracts the canonical actor UUID from Matrix (`@<uuid>:<server>`),
    /// MatrixRTC (`<uuid>:<device>`), or plain `<uuid>` LiveKit participant identities.
    static QString extractActorIdFromCallIdentity(const QString &identity);

    explicit AlkemioController(std::unique_ptr<AlkemioBackend> backend,
                               std::unique_ptr<alkemio::platform::PlatformShim> platform,
                               QObject *parent = nullptr);
    ~AlkemioController() override;

    AlkemioBackend *backend() const { return m_backend.get(); }

    QString authState() const { return m_authState; }
    QString serverUrl() const { return m_serverUrl; }
    QString serverHost() const;
    bool isCustomServer() const { return m_serverUrl != QLatin1String(kDefaultServerUrl); }
    QString syncBannerText() const { return m_syncBannerText; }
    bool isConnected() const { return m_syncStatus.kind == SyncStatusKind::Syncing; }

    QString themePreference() const { return m_themePreference; }
    void setThemePreference(const QString &pref, bool isCliOverride = false);
    bool darkMode() const;
    bool reducedMotion() const;
    bool highContrast() const;

    RoomListModel *rooms() { return &m_rooms; }
    FolderListModel *folders() { return &m_folders; }
    QuickSwitcherModel *quickSwitcher() { return &m_quickSwitcher; }
    NotificationFeedModel *notifications() { return &m_notifications; }
    SharedContentModel *sharedContent() { return &m_sharedContent; }
    TimelineModel *timeline() { return &m_timeline; }
    TimelineModel *threadReplies() { return &m_threadReplies; }
    MemberListModel *members() { return &m_members; }

    QString activeNavSection() const { return m_activeNavSection; }
    void setActiveNavSection(const QString &section);
    bool windowActive() const { return m_windowActive; }
    Q_INVOKABLE void setWindowActive(bool active);
    bool timelineAtBottom() const { return m_timelineAtBottom; }
    Q_INVOKABLE void setTimelineAtBottom(bool atBottom);

    QString selectedNotificationId() const { return m_selectedNotificationId; }
    QVariantMap selectedNotificationMap() const;
    QVariantMap selectedActivityPoll() const;
    int activityBadgeCount() const { return m_notifications.needsYouBadgeCount(); }
    void setActivityDwellMsForTest(int ms);

    QVariantMap preferencesMap() const;
    AppPreferencesDto preferences() const { return m_preferences; }
    bool experimentalSpacesEnabled() const { return m_preferences.experimentalSpacesEnabled; }
    bool closeToTray() const { return m_preferences.closeToTray; }
    bool trayAvailable() const;
    QString sendKeyBehavior() const;
    int effectiveBadgeCount() const { return m_cachedEffectiveBadgeCount; }

    QVariantMap selectedContactProfile() const { return m_selectedContactProfile; }
    bool selectedContactProfileLoading() const { return m_selectedContactProfileLoading; }

    QVariantMap myProfile() const { return m_myProfile; }
    bool myProfileLoading() const { return m_myProfileLoading; }
    bool myProfileSaving() const { return m_myProfileSaving; }
    bool myAvatarUploading() const { return m_myAvatarUploading; }

    QVariantMap accountPrivacyMap() const;
    AccountPrivacySettingsDto accountPrivacy() const { return m_accountPrivacy; }
    bool accountPrivacyLoading() const { return m_accountPrivacyLoading; }
    bool accountPrivacySaving() const { return m_accountPrivacyWriteInFlight; }

    int sharedMediaCount() const { return m_sharedCounts.mediaCount; }
    int sharedFilesCount() const { return m_sharedCounts.filesCount; }
    int sharedLinksCount() const { return m_sharedCounts.linksCount; }
    QString sharedContentTab() const { return m_sharedContentTab; }
    void setSharedContentTab(const QString &tab);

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
    QString selectedRoomTopic() const;
    QString selectedRoomSubtitle() const;
    QString selectedRoomMonogram() const;
    int selectedRoomColorIndex() const;
    bool selectedRoomIsGroup() const;
    bool selectedRoomIsOnline() const;
    QString selectedRoomPresence() const;
    QString selectedRoomPresenceLabel() const;
    const QHash<QString, PresenceState> &actorPresenceMap() const { return m_actorPresenceById; }
    bool selectedRoomIsAi() const;
    bool selectedRoomIsMuted() const;
    bool selectedRoomIsPinned() const;
    bool selectedRoomIsArchived() const;
    bool selectedRoomCanEditInfo() const;
    bool selectedRoomCanInvite() const;
    bool selectedRoomCanResetConversation() const;
    QStringList selectedRoomFolderIds() const;
    bool selectedRoomHasActiveCall() const;
    QString selectedRoomCallSummary() const;
    bool selectedRoomCanStartCall() const;

    QString activeThreadMessageId() const { return m_activeThreadMessageId; }
    QVariantMap activeThreadRoot() const { return m_activeThreadRoot; }

    bool hasActiveCall() const { return m_callSession.active; }
    QString callSurfaceMode() const;
    QString callLayoutMode() const;
    int callGridColumns() const;
    QString callRoomId() const { return m_callSession.roomId; }
    QString callRoomTitle() const { return m_callSession.roomTitle; }
    QString callElapsedText() const;
    bool callMicEnabled() const { return m_callSession.isMicEnabled; }
    bool callCameraEnabled() const { return m_callSession.isCameraEnabled; }
    bool callScreenSharing() const { return m_callSession.isScreenSharing; }
    bool hasActiveScreenShare() const { return !callSharingParticipantId().isEmpty(); }
    QString callSharingSourceTitle() const { return m_callSession.sharingSourceTitle; }
    QString callSharingPresenterName() const;
    bool activeCallUndocked() const { return m_activeCallUndocked; }
    bool callChatVisible() const { return m_callChatVisible; }
    int callChatUnreadCount() const { return m_callChatUnreadCount; }
    TimelineModel *callTimeline() { return &m_callTimeline; }
    QVariantList callParticipantsVariant() const;
    QVariantMap screenShareCapabilitiesMap() const;
    QVariantList screenShareSourcesVariant() const;
    bool supportsLiveCalls() const { return m_backend && m_backend->supportsLiveCalls(); }
    QObject *callVideoHub() { return &m_callVideoHub; }
    alkemio::calls::CallVideoHub *videoHub() { return &m_callVideoHub; }
    QObject *mediaDevices() { return &m_mediaDevices; }
    alkemio::platform::ScreenCaptureShim *screenCaptureShim() { return &m_screenCapture; }
    QString callSharingParticipantId() const;

    QString screenShareError() const { return m_callSession.errorMessage; }
    bool hasIncomingCall() const { return m_incomingCall.active; }
    QVariantMap incomingCallMap() const;

    static constexpr int kSidebarMinWidth = 280;
    static constexpr int kSidebarDefaultWidth = 300;
    static constexpr int kSidebarMaxWidth = 360;

    int sidebarWidth() const { return m_sidebarWidth; }
    void setSidebarWidth(int width);
    void setPersistLayoutEnabled(bool enabled);
    void loadLayoutSettings(const QString &overrideIniPath = QString());

    QString inspectorMode() const { return m_inspectorMode; }
    void setInspectorMode(const QString &mode);
    QString windowTitle() const;

    QString toastMessage() const { return m_toastMessage; }
    QString toastDetails() const { return m_toastDetails; }
    bool hasToast() const { return !m_toastMessage.isEmpty(); }
    QStringList topReactionEmojis() const { return m_topReactionEmojis; }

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
    Q_INVOKABLE void reorderChatFolders(const QStringList &orderedIds);
    Q_INVOKABLE QVariantList listMessageReaders(const QString &roomId, const QString &messageId) const;
    Q_INVOKABLE void seedDemoCallDevices();
    Q_INVOKABLE void searchQuickSwitcher(const QString &query);
    Q_INVOKABLE void activateQuickSwitcherIndex(int index);

    Q_INVOKABLE void startReply(const QString &messageId, const QString &senderName, const QString &snippet);
    Q_INVOKABLE void startEdit(const QString &messageId, const QString &currentBody);
    Q_INVOKABLE void cancelComposerAction();
    Q_INVOKABLE void submitComposerText(const QString &text);

    Q_INVOKABLE void sendMessage(const QString &text, const QString &replyToId = QString());
    Q_INVOKABLE void toggleReaction(const QString &messageId, const QString &emojiKey);
    Q_INVOKABLE void refreshTopReactionEmojis();
    Q_INVOKABLE void loadOlderHistory();
    Q_INVOKABLE void toggleInspector(const QString &mode);
    Q_INVOKABLE void toggleSelectedRoomMuted();
    Q_INVOKABLE void toggleSelectedRoomPinned();
    Q_INVOKABLE void toggleSelectedRoomArchived();
    Q_INVOKABLE void refreshSelectedContactProfile();

    Q_INVOKABLE void refreshMyProfile();
    Q_INVOKABLE void updateMyProfile(const QString &displayName,
                                     const QString &tagline,
                                     const QString &description);
    Q_INVOKABLE void pickAndUploadMyAvatar();
    Q_INVOKABLE void uploadMyAvatarFromFile(const QString &fileUrlOrPath);
    Q_INVOKABLE void removeMyAvatar();

    Q_INVOKABLE void refreshAccountPrivacySettings();
    Q_INVOKABLE void updateAccountPrivacySetting(const QString &key, const QVariant &value);

    Q_INVOKABLE void refreshSharedContentCounts();
    Q_INVOKABLE void openSharedContentTab(const QString &tab);
    Q_INVOKABLE void closeSharedContentTab();
    Q_INVOKABLE void loadMoreSharedContent();
    Q_INVOKABLE void openSharedFile(const QString &mxcUri, const QString &filename = QString());

    // Slice 6: Rich Threads
    Q_INVOKABLE void openThread(const QString &rootMessageId);
    Q_INVOKABLE void closeThread();
    Q_INVOKABLE void sendThreadReply(const QString &text);

    // Slice 6: Calls & 2-Step Screen Share
    Q_INVOKABLE void startVoiceCall();
    Q_INVOKABLE void startVideoCall();
    Q_INVOKABLE void joinRoomCall(const QString &roomId, bool withVideo);
    Q_INVOKABLE void leaveCall();
    Q_INVOKABLE void minimizeCallStage();
    Q_INVOKABLE void expandCallStage();
    Q_INVOKABLE void undockCallWindow();
    Q_INVOKABLE void dockCallWindow();
    Q_INVOKABLE void focusCallWindow();
    Q_INVOKABLE void toggleCallChat();
    Q_INVOKABLE void setCallChatVisible(bool visible);
    Q_INVOKABLE void sendCallChatMessage(const QString &text);
    Q_INVOKABLE void setRemoteScreenShareForDemo(const QString &participantId, bool sharing);
    Q_INVOKABLE void setCallChatUnreadCountForDemo(int count);
    Q_INVOKABLE void toggleCallMic();
    Q_INVOKABLE void toggleCallCamera();
    Q_INVOKABLE void setCallLayoutMode(const QString &mode);
    Q_INVOKABLE void startScreenShare(const QString &sourceId,
                                      const QString &title,
                                      bool includeSystemAudio,
                                      bool showCursor,
                                      const QString &optimization);
    Q_INVOKABLE void requestSystemPortalScreenShare(bool includeSystemAudio,
                                                    bool showCursor,
                                                    const QString &optimization);
    Q_INVOKABLE void refreshScreenShareSources();
    Q_INVOKABLE void stopScreenShare();
    Q_INVOKABLE void setScreenShareError(const QString &errorMsg);
    Q_INVOKABLE void triggerIncomingCall(const QString &roomId,
                                         const QString &roomTitle,
                                         const QString &callerName,
                                         const QString &callerMonogram,
                                         int callerColorIndex,
                                         bool isVideo);
    Q_INVOKABLE void acceptIncomingCall(bool withVideo);
    Q_INVOKABLE void declineIncomingCall();
    Q_INVOKABLE void setCallElapsedSecondsForDemo(quint64 elapsedSecs);

    // Slice 6: Shared Rust Emoji Catalog (`:shortcode:`) & `@mention` Autocomplete
    Q_INVOKABLE QStringList emojiCategories() const;
    Q_INVOKABLE QVariantList emojisInCategory(const QString &category) const;
    Q_INVOKABLE QVariantList searchEmojis(const QString &query, int limit = 48) const;
    Q_INVOKABLE QVariantMap trailingEmojiShortcode(const QString &textBeforeCaret) const;
    Q_INVOKABLE QString applyEmojiShortcode(const QString &fullText, int cursorPos, const QString &emoji) const;
    Q_INVOKABLE QVariantMap trailingMentionSuggestions(const QString &textBeforeCaret, int limit = 8) const;
    Q_INVOKABLE QString applyMentionSuggestion(const QString &fullText,
                                               int cursorPos,
                                               const QString &insertLabel,
                                               int startByte) const;

    Q_INVOKABLE void updatePreference(const QString &key, const QVariant &value);
    Q_INVOKABLE void previewNotificationSound(const QString &soundKey);
    Q_INVOKABLE void refreshNotificationsFeed(bool loadMore = false);
    Q_INVOKABLE void selectNotification(const QString &notificationId);
    Q_INVOKABLE void clearNotificationSelection();
    Q_INVOKABLE void stepNotification(int delta);
    Q_INVOKABLE void openSelectedNotification(bool forceBrowser = false);
    Q_INVOKABLE void openActivityGroupDiscussion(const QString &primaryItemId);
    Q_INVOKABLE QString resolveActivityFeedTap(bool hasNativeDocumentTarget,
                                               bool hasMatchedChatRoom,
                                               bool hasHttpUrl,
                                               bool forceBrowser = false) const;
    Q_INVOKABLE QString resolveActivityOpenTarget(const QString &notificationId,
                                                  bool forceBrowser = false) const;
    Q_INVOKABLE void openNotificationItem(const QString &notificationId,
                                          const QString &browserUrl,
                                          bool hasDocumentTarget = false,
                                          const QString &documentId = QString(),
                                          const QString &documentKind = QString(),
                                          const QString &documentTitle = QString(),
                                          const QString &documentUrl = QString(),
                                          bool forceBrowser = false);
    Q_INVOKABLE void markNotificationRead(const QString &notificationId);
    Q_INVOKABLE void markNotificationUnread(const QString &notificationId);
    Q_INVOKABLE void toggleNotificationRead(const QString &notificationId);
    Q_INVOKABLE void toggleSelectedNotificationRead();
    Q_INVOKABLE void markAllNotificationsRead();
    Q_INVOKABLE void markNotificationIdsRead(const QStringList &notificationIds);
    Q_INVOKABLE void copyNotificationLink(const QString &url);
    Q_INVOKABLE QString notificationTargetType(const QString &notificationId) const;
    Q_INVOKABLE void openDocument(const QString &documentId,
                                  const QString &documentKind = QStringLiteral("memo"),
                                  const QString &title = QString(),
                                  const QString &browserUrl = QString(),
                                  const QString &discussionRoomId = QString());
    Q_INVOKABLE void openLink(const QString &url);
    Q_INVOKABLE QVariantMap evaluatePollSelection(int minChoices,
                                                  int maxChoices,
                                                  bool allowsMultiple,
                                                  int selectedCount) const;
    Q_INVOKABLE bool shouldShowPollResults(bool hasVoted,
                                           const QString &resultsVisibility,
                                           bool hasOptionCounts) const;
    Q_INVOKABLE bool shouldShowPollTotal(bool hasVoted,
                                         const QString &resultsVisibility,
                                         bool hasTotal) const;
    Q_INVOKABLE QString resolveDockedMemoLayout(int windowWidthLogical) const;
    Q_INVOKABLE QObject *documentController(const QString &documentId) const;
    Q_INVOKABLE QString documentKind(const QString &documentId) const;
    Q_INVOKABLE QString documentDiscussionRoomId(const QString &documentId) const;
    Q_INVOKABLE QObject *documentDiscussionController(const QString &documentId) const;
    Q_INVOKABLE QStringList openDocumentIds() const;
    Q_INVOKABLE bool hasUnsavedOpenDocuments() const;
    Q_INVOKABLE void closeDocumentWindow(const QString &documentId);
    Q_INVOKABLE void closeAllDocumentWindows();
    Q_INVOKABLE QString promptSaveDocumentFile(const QString &defaultFilename,
                                               const QString &filter);
    Q_INVOKABLE QString promptOpenImageFile();
    Q_INVOKABLE void openExternalUrl(const QString &url);
    Q_INVOKABLE void handlePushUrl(const QString &rawUrl);
    Q_INVOKABLE NotificationDecisionDto evaluateAndDispatchIncomingAlert(const QString &roomId,
                                                                         const QString &senderName,
                                                                         const QString &messagePreview,
                                                                         bool mentionsMe,
                                                                         bool isSelf,
                                                                         bool windowFocused);

    Q_INVOKABLE void dismissToast();
    Q_INVOKABLE void showErrorToast(const BackendError &error);
    Q_INVOKABLE void syncNativeWindowTheme(QObject *windowObj);

    // WP-M7 getters
    QVariantList mySpaces() const { return m_mySpaces; }
    QVariantList pinnedSpaces() const { return m_pinnedSpaces; }
    QVariantList otherSpaces() const { return m_otherSpaces; }
    QVariantList continueWorkingItems() const { return m_continueWorkingItems; }
    bool spacesSwitcherOpen() const { return m_spacesSwitcherOpen || m_activeSpaceLensId.isEmpty(); }
    void setSpacesSwitcherOpen(bool open);
    QString activeSpaceLensId() const { return m_activeSpaceLensId; }
    QVariantMap activeSpaceDetail() const { return m_activeSpaceDetail; }
    QString spaceScope() const { return m_spaceScope; }
    QString activeSpaceStageId() const { return m_activeSpaceStageId; }
    QVariantList spaceVisibleStages() const { return m_spaceVisibleStages; }
    QVariantList spacePosts() const { return m_spacePosts; }
    QVariantList spaceNeedsYouItems() const { return m_spaceNeedsYouItems; }
    QVariantList spaceWorkingListPosts() const { return m_spaceWorkingListPosts; }
    bool spacePostsHasNextPage() const { return m_spacePostsHasNextPage; }
    QVariantList spaceMembers() const { return m_spaceMembers; }
    bool spaceMembersHasNextPage() const { return m_spaceMembersHasNextPage; }
    QVariantList spaceActivity() const { return m_spaceActivity; }
    QString activePostId() const { return m_activePostId; }
    QVariantMap activePostDetail() const { return m_activePostDetail; }
    bool spaceOutlineVisible() const { return m_spaceOutlineVisible; }
    void setSpaceOutlineVisible(bool visible);
    bool spaceWelcomeVisible() const { return m_spaceWelcomeVisible; }
    bool spaceReviewMode() const { return m_spaceReviewMode; }
    QVariantList activePostResponses() const { return m_activePostResponses; }
    bool postResponsesHasNextPage() const { return m_postResponsesHasNextPage; }
    QVariantList activityOpenPolls() const { return m_activityOpenPolls; }
    QString activeResponseId() const { return m_activeResponseId; }
    QVariantMap activeResponseDetail() const { return m_activeResponseDetail; }
    int activeResponseIndex() const;
    bool spacesLoading() const { return m_spacesLoading; }
    TimelineModel *spaceUpdatesTimeline() { return &m_spaceUpdatesTimeline; }
    QString spaceUpdatesRoomId() const { return m_spaceUpdatesRoomId; }
    bool spaceUpdatesConnected() const { return m_spaceUpdatesSlotActive; }
    TimelineModel *spaceDiscussionTimeline() { return &m_spaceDiscussionTimeline; }
    QString spaceDiscussionRoomId() const { return m_spaceDiscussionRoomId; }
    QString spaceDiscussionTitle() const { return m_spaceDiscussionTitle; }
    bool spaceDiscussionVisible() const { return m_spaceDiscussionVisible; }
    QString spaceDiscussionHighlightedMessageId() const { return m_spaceDiscussionHighlightedMessageId; }
    QString spaceDiscussionContextStartToken() const { return m_spaceDiscussionContextStartToken; }
    QString spaceDiscussionContextEndToken() const { return m_spaceDiscussionContextEndToken; }
    QString spaceDiscussionDraftPrefill() const { return m_spaceDiscussionDraftPrefill; }
    QVariantMap returnTarget() const { return m_returnTarget; }
    bool hasReturnTarget() const { return !m_returnTarget.isEmpty(); }
    int activityQueueIndex() const;
    int activityQueueTotal() const;
    bool activityQueueActive() const;

    QString dockedMemoId() const { return m_dockedMemoId; }
    QString dockedMemoTitle() const { return m_dockedMemoTitle; }
    QString dockedMemoDiscussionRoomId() const { return m_dockedMemoDiscussionRoomId; }
    QString dockedMemoOwnerTitle() const { return m_dockedMemoOwnerTitle; }
    int dockedMemoDiscussionCount() const;
    QObject *dockedMemoController() const;
    bool hasDockedMemo() const { return !m_dockedMemoId.isEmpty() && m_dockedMemoController != nullptr; }

    // WP-M7 Q_INVOKABLE actions
    Q_INVOKABLE void refreshSpaces();
    Q_INVOKABLE void evictSpaceLocalState(const QString &spaceId);
    Q_INVOKABLE void onSpacesRailClicked();
    Q_INVOKABLE void openSpacesSidebarSwitcher();
    Q_INVOKABLE void closeSpacesSidebarSwitcher();
    Q_INVOKABLE void activateSpaceLens(const QString &spaceId);
    Q_INVOKABLE void clearSpaceLens();
    Q_INVOKABLE bool isReviewParentExpanded(const QString &calloutId) const;
    Q_INVOKABLE void setReviewParentExpanded(const QString &calloutId, bool expanded);
    Q_INVOKABLE void setSpaceScope(const QString &scope);
    Q_INVOKABLE void setSpaceStageId(const QString &stageId);
    Q_INVOKABLE void stepSpaceStage(int delta);
    Q_INVOKABLE void pinSpace(const QString &spaceId, bool pinned);
    Q_INVOKABLE void openSpaceOutline();
    Q_INVOKABLE void closeSpaceOutline();
    Q_INVOKABLE void toggleSpaceOutline();
    Q_INVOKABLE void dismissSpaceWelcome();
    Q_INVOKABLE void selectSpacePost(const QString &postId, bool userInitiated = true);
    Q_INVOKABLE void closeSpacePost();
    Q_INVOKABLE void enterReviewMode(const QString &postId);
    Q_INVOKABLE void exitReviewMode();
    Q_INVOKABLE void toggleSpaceReviewModeForActivePost();
    Q_INVOKABLE void toggleSpaceDiscussionForActivePost();
    Q_INVOKABLE void navigateSpaceJourneyBack();
    Q_INVOKABLE void dockMemoInSpace(const QString &documentId,
                                     const QString &fallbackTitle = QString(),
                                     const QString &webUrl = QString(),
                                     const QString &discussionRoomId = QString());
    Q_INVOKABLE void closeDockedMemo();
    Q_INVOKABLE void popOutDockedMemo();
    Q_INVOKABLE void toggleDockedMemoForActivePost();
    Q_INVOKABLE void toggleDockedMemoDiscussion();
    Q_INVOKABLE void selectSpaceResponse(const QString &responseId);
    Q_INVOKABLE void stepSpaceResponse(int delta);
    Q_INVOKABLE void submitPollVote(const QString &postId, const QStringList &optionIds);
    Q_INVOKABLE void joinActiveSpace();
    Q_INVOKABLE void respondToSpaceInvitation(const QString &requestId,
                                              const QString &event,
                                              const QString &notificationId = QString());
    Q_INVOKABLE void openContinueWorkingItem(const QVariantMap &item);
    Q_INVOKABLE void openSpaceDocument(const QString &documentId,
                                       const QString &docType,
                                       const QString &title,
                                       const QString &webUrl = QString(),
                                       const QString &discussionRoomId = QString());
    Q_INVOKABLE void openWopiDocument(const QString &documentId,
                                      const QString &docType = QStringLiteral("office_text"),
                                      const QString &title = QString(),
                                      const QString &webUrl = QString(),
                                      const QString &discussionRoomId = QString());
    Q_INVOKABLE void openPdfDocument(const QString &documentId,
                                     const QString &title = QString(),
                                     const QString &webUrl = QString(),
                                     const QString &discussionRoomId = QString());
    Q_INVOKABLE void openSpaceDiscussion(const QString &roomId,
                                         const QString &title,
                                         const QString &roomKind = QStringLiteral("comments"));
    Q_INVOKABLE void closeSpaceDiscussion();
    Q_INVOKABLE void quoteInSpaceDiscussion(const QString &quoteText,
                                            const QString &roomId,
                                            const QString &title);
    Q_INVOKABLE void sendSpaceDiscussionMessage(const QString &text);
    Q_INVOKABLE void sendSpaceUpdatesMessage(const QString &text);
    Q_INVOKABLE void openCommentDeepLink(const QString &roomId,
                                         const QString &eventId,
                                         const QString &spaceId = QString(),
                                         const QString &postId = QString(),
                                         const QString &title = QString());
    Q_INVOKABLE void openSpaceFromNotification(const QString &spaceId,
                                               const QString &postId = QString(),
                                               const QString &notificationId = QString());
    Q_INVOKABLE void activityQueueNext();
    Q_INVOKABLE void activityQueueDone();
    Q_INVOKABLE void returnToPreviousContext();
    Q_INVOKABLE void clearReturnTarget();
    Q_INVOKABLE void searchSpaceMembers(const QString &terms);
    Q_INVOKABLE void loadMoreSpacePosts();
    Q_INVOKABLE void loadMorePostResponses();
    Q_INVOKABLE void loadMoreSpaceMembers();
    Q_INVOKABLE void seedActivityStillOpenForDemo();
    Q_INVOKABLE void seedActivityOfficeAndPdfForDemo();
    Q_INVOKABLE void seedGroupedActivityRepliesForDemo();
    Q_INVOKABLE void seedDraftsForDemo();

    // WP-M7-2 getters & Q_INVOKABLEs
    QVariantList spaceDrafts() const { return m_spaceDrafts; }
    bool postComposerOpen() const { return m_postComposerOpen; }
    QVariantMap postComposerDraft() const { return m_postComposerDraft; }
    bool postComposerIsEdit() const { return m_postComposerIsEdit; }
    bool postComposerPublishing() const { return m_postComposerPublishing; }
    QString postComposerError() const { return m_postComposerError; }
    bool postComposerDraftSaved() const { return m_postComposerDraftSaved; }

    bool spaceUpdatesRoomWatched() const;
    bool spaceDiscussionRoomWatched() const;

    bool spaceSearchOpen() const { return m_spaceSearchOpen; }
    QString spaceSearchQuery() const { return m_spaceSearchQuery; }
    QString spaceSearchScope() const { return m_spaceSearchScope; }
    QString spaceSearchCategory() const { return m_spaceSearchCategory; }
    QVariantList spaceSearchBuckets() const { return m_spaceSearchBuckets; }
    bool spaceSearchLoading() const { return m_spaceSearchLoading; }
    bool spaceSearchHasMore() const { return m_spaceSearchHasMore; }
    bool spaceSearchHasSearched() const { return m_spaceSearchHasSearched; }
    QString spaceSearchError() const { return m_spaceSearchError; }

    bool spaceApplyDialogOpen() const { return m_spaceApplyDialogOpen; }
    QString spaceApplySpaceId() const { return m_spaceApplySpaceId; }
    QString spaceApplySpaceName() const { return m_spaceApplySpaceName; }
    QVariantMap spaceApplyForm() const { return m_spaceApplyForm; }
    bool spaceApplySubmitting() const { return m_spaceApplySubmitting; }
    QString spaceApplyError() const { return m_spaceApplyError; }

    bool forumAvailable() const { return m_forumAvailable; }
    bool forumActive() const { return m_forumActive; }
    QString forumId() const { return m_forumId; }
    QVariantList forumCategories() const { return m_forumCategories; }
    QString activeForumCategoryId() const { return m_activeForumCategoryId; }
    QVariantMap activeForumCategory() const;
    QVariantList activeForumPosts() const;

    bool spaceLiveUpdatedVisible() const { return m_spaceLiveUpdatedVisible; }

    Q_INVOKABLE void refreshSpaceDrafts(const QString &spaceId = QString());
    Q_INVOKABLE void openNewPostComposer(const QString &kind = QStringLiteral("text"),
                                         const QString &spaceId = QString(),
                                         const QString &stageId = QString());
    Q_INVOKABLE void openNewResponseComposer(const QString &parentPostId,
                                             const QString &kind = QStringLiteral("text"));
    Q_INVOKABLE void openNewForumDiscussionComposer(const QString &categoryId = QString());
    Q_INVOKABLE void openDraftInComposer(const QString &draftId);
    Q_INVOKABLE void openEditPostComposer(const QString &postId);
    Q_INVOKABLE void closePostComposer();
    Q_INVOKABLE void savePostComposerDraft(const QVariantMap &fields);
    Q_INVOKABLE void publishPostComposerDraft(const QVariantMap &fields);
    Q_INVOKABLE void publishSavedDraft(const QString &draftId);
    Q_INVOKABLE void discardPostDraft(const QString &draftId);
    Q_INVOKABLE void createStandaloneDocument(const QString &docType,
                                              const QString &title,
                                              const QString &parentId = QString());
    Q_INVOKABLE void submitEditPost(const QVariantMap &fields);
    Q_INVOKABLE void setPostStatus(const QString &postId,
                                   const QString &event,
                                   int notifyMode = -1);
    Q_INVOKABLE void deletePost(const QString &postId);

    Q_INVOKABLE void reactToPost(const QString &postId, const QString &emoji);

    Q_INVOKABLE bool isRoomWatched(const QString &roomId) const;
    Q_INVOKABLE void toggleRoomWatched(const QString &roomId,
                                       const QString &spaceId,
                                       const QString &roomKind,
                                       const QString &title);

    Q_INVOKABLE void openSpaceSearch(const QString &initialScope = QString());
    Q_INVOKABLE void closeSpaceSearch();
    Q_INVOKABLE void runSpaceSearch(const QString &terms,
                                    const QString &scope = QString(),
                                    const QString &category = QString(),
                                    bool loadMore = false);
    Q_INVOKABLE void openSpaceSearchHit(const QVariantMap &hit);

    Q_INVOKABLE void openSpaceApplyDialog(const QString &spaceId = QString());
    Q_INVOKABLE void closeSpaceApplyDialog();
    Q_INVOKABLE void submitSpaceApplication(const QString &spaceId, const QVariantList &answers);

    Q_INVOKABLE void refreshPlatformForum();
    Q_INVOKABLE void openPlatformForum(const QString &categoryId = QString());
    Q_INVOKABLE void selectForumCategory(const QString &categoryId);
    Q_INVOKABLE void closePlatformForum();
    Q_INVOKABLE bool postNeedsUserAttention(const QVariantMap &post) const;

signals:
    void authStateChanged();
    void serverChanged();
    void syncStateChanged();
    void appearanceChanged();
    void activeNavSectionChanged();
    void windowActiveChanged();
    void timelineAtBottomChanged();
    void selectedNotificationChanged();
    void activityBadgeChanged();
    void preferencesChanged();
    void selectedContactProfileChanged();
    void myProfileChanged();
    void accountPrivacyChanged();
    void sharedContentCountsChanged();
    void sharedContentTabChanged();
    void selectedRoomChanged();
    void selectedFolderChanged();
    void composerTextChanged();
    void composerActionChanged();
    void inspectorModeChanged();
    void sidebarWidthChanged();
    void windowTitleChanged();
    void toastChanged();
    void topReactionEmojisChanged();
    void activeThreadChanged();
    void callStateChanged();
    void callChatChanged();
    void callChatSendFinished(bool ok);
    void focusCallWindowRequested();
    void callElapsedChanged();
    void incomingCallChanged();
    void windowActivateRequested();
    void appQuitRequested();
    void documentWindowRequested(const QString &documentId);
    void documentWindowClosed(const QString &documentId);
    void openDocumentIdsChanged();

    // WP-M7 signals
    void spacesChanged();
    void spacesSwitcherChanged();
    void continueWorkingChanged();
    void activeSpaceChanged();
    void spaceScopeChanged();
    void spacePostsChanged();
    void spaceMembersChanged();
    void spaceActivityChanged();
    void activePostChanged();
    void spaceOutlineChanged();
    void spaceWelcomeChanged();
    void spaceReviewChanged();
    void spaceUpdatesChanged();
    void spaceDiscussionChanged();
    void spaceDiscussionQuoteRequested(const QString &prefillText);
    void spaceDiscussionSendFinished(bool ok);
    void spaceUpdatesSendFinished(bool ok);
    void returnTargetChanged();
    void pollVoteFinished(const QString &postId, bool ok);
    void activityOpenPollsChanged();
    void dockedMemoChanged();

    // WP-M7-2 signals
    void spaceDraftsChanged();
    void postComposerChanged();
    void watchedRoomsChanged();
    void spaceSearchChanged();
    void spaceApplyChanged();
    void forumChanged();
    void spaceLiveUpdatedChanged();

private:
    void setAuthState(const QString &state);
    void maybeMarkActiveRoomRead();
    void maybeMarkOpenThreadRead();
    void refreshCachedActorPresence();
    void requestActorPresenceRefresh(const QString &actorId);
    void refreshRoomsAndSelection();
    void refreshFoldersAndBadges();
    void persistLastSelectedFolderId(const QString &folderId);
    void applyRestoredFolderOrFallback();
    void applyLoadedPreferences(const AppPreferencesDto &prefs, bool runTransitions = true);
    void applyExperimentalSpacesTransition(bool wasEnabled, bool nowEnabled);
    ActivityOpenTargetAction resolveActivityOpenTargetForItem(const AlkemioNotificationItemDto &item,
                                                              bool forceBrowser,
                                                              QString *outMatchedChatRoomId = nullptr,
                                                              QString *outEffectiveUrl = nullptr) const;
    void flushPendingPreferencesWrite();
    void flushPendingAccountPrivacyWrite();
    void fetchSharedContentPage(bool loadMore);
    void dispatchIncomingRoomAlerts(const QVector<RoomSummaryDto> &rooms);
    void updateAppBadge();
    void showToastInternal(const QString &message, const QString &details = QString());
    void showCallErrorToast(const QString &phase, const BackendError &error);
    static QVariantMap profileToVariantMap(const ActorProfileDto &p);

    void syncLiveCallSnapshot();

    // WP-M7 internal helpers (RoomInterest slots delegated directly to Rust `set_room_interest_slot`)
    void loadCachedSpaces();
    void rebuildPinnedSpaces();
    void rebuildSpaceNeedsYouAndWorkingList();
    void hydrateOpenedActivityItemIds();
    void hydrateRoomWatchedState(const QString &roomId);
    void refreshWatchedSpaceRooms(const QString &spaceId);
    void syncSpaceLiveContext();
    void handleSpaceLiveEvent(const QString &eventJson, bool refreshAll);
    void applyUpdatedPostLocally(const QVariantMap &updatedPost);
    void flashSpaceLiveUpdatedBanner();
    void syncSpaceNameLookupToNotifications();
    void refreshContinueWorking();
    void fetchActiveSpaceDetail(const QString &spaceId);
    void fetchActiveSpacePosts(bool loadMore = false);
    void fetchActiveSpaceMembers(const QString &terms = QString(), bool loadMore = false);
    void fetchPostResponses(const QString &postId, bool loadMore = false);
    void refreshActivityOpenPolls();
    void fetchActiveSpaceActivity();
    void loadSpaceLensState(const QString &spaceId);
    void persistSpaceLensState(std::optional<qint64> welcomedAtMs = std::nullopt);
    void rebindDiscussionForActiveResponse();
    void recordRecentWork(const QString &objectId,
                          const QString &kind,
                          const QString &title,
                          const QString &spaceId,
                          const QString &spaceTitle);
    void setNamedRoomInterestSlot(const QString &slot, const QString &roomId, RoomKind kind);
    void syncSpaceUpdatesInterest();
    void releaseAllRoomInterests();
    void resetSpacesState();
    static bool isOfficeDocKind(const QString &docKind);
    void reconcileScreenShareLayout(const QVector<CallParticipantDto> &participants,
                                    bool localIsScreenSharing);
    void refreshCallTimeline(bool fetchHistoryIfEmpty);
    void pumpLiveCallVideoFrames();
    void startLocalCameraForCall();
    void stopLocalCameraForCall();
    void startLiveScreenCapture(const QString &sourceId, int targetFps);
    QString localCallParticipantId() const;
    QString localCallParticipantIdThreadSafe() const;
    void setLocalCallParticipantId(const QString &participantId);

    std::unique_ptr<AlkemioBackend> m_backend;
    std::unique_ptr<alkemio::platform::PlatformShim> m_platform;

    RoomListModel m_rooms;
    FolderListModel m_folders;
    QuickSwitcherModel m_quickSwitcher;
    NotificationFeedModel m_notifications;
    SharedContentModel m_sharedContent;
    TimelineModel m_timeline;
    TimelineModel m_threadReplies;
    TimelineModel m_callTimeline;
    MemberListModel m_members;
    SoundPlayer m_soundPlayer;
    alkemio::calls::CallVideoHub m_callVideoHub;
    alkemio::calls::LocalCameraCapture m_localCamera;
    alkemio::platform::MediaDeviceManager m_mediaDevices;
    alkemio::platform::ScreenCaptureShim m_screenCapture;

    QString m_activeThreadMessageId;
    QVariantMap m_activeThreadRoot;
    CallSessionDto m_callSession;
    IncomingCallDto m_incomingCall;
    QVector<ScreenShareSourceDto> m_screenShareSources;
    QTimer m_callElapsedTimer;
    QTimer m_videoPollTimer;
    std::uint64_t m_callGen = 0;
    QString m_activeCallJoinToken;
    bool m_callMediaConnected = false;
    bool m_joiningFromIncomingCall = false;
    bool m_incomingCallEnded = false;
    QString m_pendingIncomingCallId;
    int m_pendingMicCommands = 0;
    int m_pendingCameraCommands = 0;
    bool m_activeCallUndocked = false;
    bool m_callChatVisible = false;
    int m_callChatUnreadCount = 0;
    QString m_lastSeenCallChatMessageId;
    QString m_activeScreenSharePresenterId;
    bool m_hasPreShareCallLayout = false;
    CallLayoutMode m_preShareCallLayout = CallLayoutMode::Grid;
    std::atomic<bool> m_videoPollInFlight{false};
    mutable QMutex m_localParticipantIdMutex;
    QString m_localParticipantId;

    QString m_activeNavSection = QStringLiteral("chats");
    bool m_windowActive = false;
    bool m_timelineAtBottom = true;
    QHash<QString, QString> m_markReadInFlightByRoom;
    QHash<QString, QString> m_lastMarkedReadEventByRoom;
    QHash<QString, QString> m_lastMarkedThreadReadByKey;
    QSet<QString> m_threadReadInFlightByKey;
    std::uint64_t m_threadOpenGen = 0;
    QHash<QString, PresenceState> m_actorPresenceById;
    QString m_selectedNotificationId;
    QStringList m_activityQueueSnapshotIds;
    QString m_dwellNotificationId;
    QTimer m_activityDwellTimer;
    AppPreferencesDto m_preferences;
    bool m_prefsWriteInFlight = false;
    bool m_prefsWritePending = false;
    std::uint64_t m_prefsWriteSeq = 0;
    std::uint64_t m_feedRequestGen = 0;
    std::uint64_t m_sessionGen = 0;
    std::uint64_t m_avatarUploadGen = 0;
    std::uint64_t m_sharedCountsGen = 0;
    std::uint64_t m_sharedContentGen = 0;
    QVariantMap m_myProfile;
    bool m_myProfileLoading = false;
    bool m_myProfileSaving = false;
    bool m_myAvatarUploading = false;
    AccountPrivacySettingsDto m_accountPrivacy;
    bool m_accountPrivacyLoading = false;
    bool m_accountPrivacyWriteInFlight = false;
    bool m_accountPrivacyWritePending = false;
    SharedContentCountsDto m_sharedCounts;
    QString m_sharedContentTab;
    int m_cachedEffectiveBadgeCount = 0;
    bool m_hasSeenLiveSync = false;
    bool m_liveSyncBaselineReady = false;
    QStringList m_topReactionEmojis;
    QHash<QString, QString> m_lastSeenMessageByRoom;
    QHash<QString, std::uint32_t> m_lastSeenUnreadByRoom;
    QHash<QString, std::uint32_t> m_lastSeenHighlightByRoom;
    bool m_cliThemeOverride = false;
    QVariantMap m_selectedContactProfile;
    bool m_selectedContactProfileLoading = false;
    QString m_selectedContactProfileActorId;

    QString m_selectedFolderId = QStringLiteral("all");
    QString m_pendingRestoredFolderId;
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
    int m_sidebarWidth = kSidebarDefaultWidth;
    bool m_persistLayout = true;
    QString m_layoutSettingsIniPath;

    QString m_toastMessage;
    QString m_toastDetails;
    QTimer m_toastTimer;
    QThreadPool m_ioPool;
    QHash<QString, MemoDocumentController *> m_documentControllers;
    QHash<QString, WhiteboardDocumentController *> m_whiteboardControllers;
    QHash<QString, WopiDocumentController *> m_wopiControllers;
    QHash<QString, PdfDocumentController *> m_pdfControllers;
    QHash<QString, QString> m_documentDiscussionRoomIds;
    QHash<QString, DocumentDiscussionController *> m_documentDiscussionControllers;

    // WP-M7 state
    QVariantList m_mySpaces;
    QVariantList m_pinnedSpaces;
    QVariantList m_otherSpaces;
    QVariantList m_continueWorkingItems;
    bool m_spacesSwitcherOpen = true;
    QString m_activeSpaceLensId;
    QVariantMap m_activeSpaceDetail;
    QVariantMap m_activeSpaceLensState;
    bool m_lensStateLoaded = false;
    bool m_lensStateLoadFailed = false;
    std::uint64_t m_lensStateGen = 0;
    QString m_spaceScope = QStringLiteral("all");
    QString m_activeSpaceStageId;
    QVariantList m_spaceVisibleStages;
    QVariantList m_spacePosts;
    QVariantList m_spaceNeedsYouItems;
    QVariantList m_spaceWorkingListPosts;
    QSet<QString> m_expandedReviewCalloutIds;
    QHash<QString, QVariantMap> m_activityPollCacheById;
    QString m_spacePostsEndCursor;
    bool m_spacePostsHasNextPage = false;
    QVariantList m_spaceMembers;
    std::uint64_t m_spaceMembersGen = 0;
    QString m_spaceMembersTerms;
    QString m_spaceMembersEndCursor;
    bool m_spaceMembersHasNextPage = false;
    QVariantList m_spaceActivity;
    QString m_activePostId;
    QVariantMap m_activePostDetail;
    bool m_spaceOutlineVisible = false;
    bool m_spaceWelcomeVisible = false;
    bool m_spaceReviewMode = false;
    QVariantList m_activePostResponses;
    QString m_postResponsesEndCursor;
    bool m_postResponsesHasNextPage = false;
    QVariantList m_activityOpenPolls;
    QString m_activeResponseId;
    QVariantMap m_activeResponseDetail;
    bool m_spacesLoading = false;
    std::uint64_t m_spaceDetailGen = 0;
    std::uint64_t m_spacePostsGen = 0;
    std::uint64_t m_spacePostDetailGen = 0;
    std::uint64_t m_spaceResponsesGen = 0;
    std::uint64_t m_spaceContextGen = 0;

    TimelineModel m_spaceUpdatesTimeline;
    QString m_spaceUpdatesRoomId;
    bool m_spaceUpdatesSlotActive = false;

    TimelineModel m_spaceDiscussionTimeline;
    QString m_spaceDiscussionRoomId;
    QString m_spaceDiscussionTitle;
    bool m_spaceDiscussionVisible = false;
    QString m_spaceDiscussionHighlightedMessageId;
    QString m_spaceDiscussionContextStartToken;
    QString m_spaceDiscussionContextEndToken;
    QString m_spaceDiscussionDraftPrefill;
    bool m_spaceDiscussionShowingContextSlice = false;
    bool m_spaceDiscussionSlotActive = false;

    QVariantMap m_returnTarget;
    QSet<QString> m_knownSpaceIds;

    QString m_dockedMemoId;
    QString m_dockedMemoTitle;
    QString m_dockedMemoWebUrl;
    QString m_dockedMemoDiscussionRoomId;
    QString m_dockedMemoOwnerTitle;
    int m_dockedMemoDiscussionCount = 0;
    MemoDocumentController *m_dockedMemoController = nullptr;

    // WP-M7-2 state
    QVariantList m_spaceDrafts;
    bool m_postComposerOpen = false;
    QVariantMap m_postComposerDraft;
    bool m_postComposerIsEdit = false;
    QString m_postComposerEditPostId;
    bool m_postComposerPublishing = false;
    QString m_postComposerError;
    bool m_postComposerDraftSaved = false;

    QSet<QString> m_watchedRoomIds;

    bool m_spaceSearchOpen = false;
    QString m_spaceSearchQuery;
    QString m_spaceSearchScope = QStringLiteral("space");
    QString m_spaceSearchCategory;
    QVariantList m_spaceSearchBuckets;
    QVariantMap m_spaceSearchCursors;
    bool m_spaceSearchLoading = false;
    bool m_spaceSearchHasMore = false;
    bool m_spaceSearchHasSearched = false;
    QString m_spaceSearchError;
    QStringList m_spaceSearchSnapTerms;
    QString m_spaceSearchSnapScopeId;
    QString m_spaceSearchSnapStageId;
    QString m_spaceSearchSnapCategory;
    std::uint64_t m_spaceSearchGen = 0;

    bool m_spaceApplyDialogOpen = false;
    QString m_spaceApplySpaceId;
    QString m_spaceApplySpaceName;
    QVariantMap m_spaceApplyForm;
    bool m_spaceApplySubmitting = false;
    QString m_spaceApplyError;

    bool m_forumAvailable = false;
    bool m_forumActive = false;
    QString m_forumId;
    QVariantList m_forumCategories;
    QString m_activeForumCategoryId;
    QString m_savedSpacePostIdBeforeForum;
    QVariantMap m_savedSpacePostDetailBeforeForum;
    bool m_savedSpaceReviewModeBeforeForum = false;
    QString m_savedSpaceResponseIdBeforeForum;
    QVariantMap m_savedSpaceResponseDetailBeforeForum;
    QVariantList m_savedSpacePostResponsesBeforeForum;

    bool m_spaceLiveUpdatedVisible = false;
    QTimer m_spaceLiveUpdatedTimer;
    QString m_lastLiveSpaceId;
    QString m_lastLivePostId;
    QString m_lastLiveForumId;
};

} // namespace alkemio::bridge
