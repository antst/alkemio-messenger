#pragma once

#include "bridge/AlkemioBackend.h"
#include "bridge/BackendTypes.h"

#include <QObject>
#include <QPointer>
#include <QQuickTextDocument>
#include <QString>
#include <QVariantList>
#include <QVariantMap>
#include <memory>

namespace alkemio::bridge {

/// Controller for one pop-out collaborative Memo window (`WP-COLLAB-1b`).
/// Bridges a Rust `MemoSessionBridge` to QML `DocumentWindow.qml` and formats
/// the Flow Mirror `QTextDocument` with exact 1:1 UTF-16 offset preservation.
class MemoDocumentController final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString documentId READ documentId CONSTANT)
    Q_PROPERTY(QString sessionId READ sessionId NOTIFY sessionChanged)
    Q_PROPERTY(QString kind READ kind CONSTANT)
    Q_PROPERTY(QString title READ title NOTIFY metadataChanged)
    Q_PROPERTY(QString contextLine READ contextLine NOTIFY metadataChanged)
    Q_PROPERTY(QString browserUrl READ browserUrl NOTIFY metadataChanged)
    Q_PROPERTY(bool canRename READ canRename NOTIFY metadataChanged)
    Q_PROPERTY(bool canDelete READ canDelete NOTIFY metadataChanged)
    Q_PROPERTY(bool canEdit READ canEdit NOTIFY statusChanged)
    Q_PROPERTY(QString phase READ phase NOTIFY statusChanged)
    Q_PROPERTY(QString saveState READ saveState NOTIFY statusChanged)
    Q_PROPERTY(QString banner READ banner NOTIFY statusChanged)
    Q_PROPERTY(bool editable READ editable NOTIFY statusChanged)
    Q_PROPERTY(bool viewOnly READ viewOnly NOTIFY statusChanged)
    Q_PROPERTY(bool hasUnsavedEdits READ hasUnsavedEdits NOTIFY statusChanged)
    Q_PROPERTY(int userCount READ userCount NOTIFY statusChanged)
    Q_PROPERTY(bool closingBlocked READ closingBlocked NOTIFY statusChanged)
    Q_PROPERTY(bool loading READ loading NOTIFY sessionChanged)
    Q_PROPERTY(qulonglong revision READ revision NOTIFY snapshotChanged)
    Q_PROPERTY(QVariantList segments READ segments NOTIFY snapshotChanged)
    Q_PROPERTY(QVariantList segmentLayout READ segmentLayout NOTIFY segmentLayoutChanged)
    Q_PROPERTY(QVariantList collaborators READ collaborators NOTIFY snapshotChanged)
    Q_PROPERTY(bool canUndo READ canUndo NOTIFY snapshotChanged)
    Q_PROPERTY(bool canRedo READ canRedo NOTIFY snapshotChanged)
    Q_PROPERTY(QString findQuery READ findQuery WRITE setFindQuery NOTIFY findChanged)
    Q_PROPERTY(int findMatchCount READ findMatchCount NOTIFY findChanged)
    Q_PROPERTY(int findCurrentIndex READ findCurrentIndex NOTIFY findChanged)
    Q_PROPERTY(QString statusToast READ statusToast NOTIFY statusToastChanged)

public:
    MemoDocumentController(AlkemioBackend *backend,
                           QString documentId,
                           QString initialTitle,
                           QString initialBrowserUrl,
                           QObject *parent = nullptr);

    void attachSession(std::shared_ptr<MemoSessionBridge> session);
    void applyDocumentInfo(const DocumentInfoDto &info);
    void setOpenFailed(const BackendError &error);
    void handleDocumentEvent(const QString &sessionId, bool refreshAll);

    QString documentId() const { return m_documentId; }
    QString sessionId() const { return m_session ? m_session->sessionId() : QString(); }
    QString kind() const { return QStringLiteral("memo"); }
    QString title() const { return m_title; }
    QString contextLine() const { return m_contextLine; }
    QString browserUrl() const { return m_browserUrl; }
    bool canRename() const { return m_can.rename; }
    bool canDelete() const { return m_can.canDelete; }
    bool canEdit() const { return m_status.editable; }
    QString phase() const { return m_status.phase; }
    QString saveState() const { return m_status.save; }
    QString banner() const { return m_status.banner; }
    bool editable() const { return m_status.editable; }
    bool viewOnly() const { return m_status.viewOnly; }
    bool hasUnsavedEdits() const { return m_status.hasUnsavedEdits; }
    int userCount() const { return m_status.users; }
    bool closingBlocked() const;
    bool loading() const { return m_loading; }
    qulonglong revision() const { return m_revision; }
    QVariantList segments() const { return m_segments; }
    QVariantList segmentLayout() const { return m_segmentLayout; }
    QVariantList collaborators() const { return m_collaborators; }
    bool canUndo() const { return m_canUndo; }
    bool canRedo() const { return m_canRedo; }
    QString findQuery() const { return m_findQuery; }
    int findMatchCount() const { return m_findMatches.size(); }
    int findCurrentIndex() const { return m_findCurrentIndex; }
    QString statusToast() const { return m_statusToast; }

    /// Applies the styled Flow Mirror runs/blocks for `segmentIndex` directly into a QML
    /// `TextEdit`'s `QTextDocument` while preserving exact 1:1 UTF-16 character offsets.
    Q_INVOKABLE void applyFlowToTextDocument(QQuickTextDocument *quickDoc,
                                             int segmentIndex,
                                             bool darkMode) const;

    /// Reads the raw flow text from `quickDoc` (`toRawText()`, mapping `U+2029` -> `\n`)
    /// so `U+2028` hard breaks and `U+00A0` non-breaking spaces stay 1:1 with Rust.
    Q_INVOKABLE QString readRawFlowText(QQuickTextDocument *quickDoc) const;

    /// Returns `{kind: "blockquote"|"codeBlock", start, end}` entries for painting crisp block visuals.
    Q_INVOKABLE QVariantList decoratedBlocksForSegment(int segmentIndex) const;

    /// Returns the display UTF-16 flow text for `segmentIndex` (or cell `cellIndex` inside a table),
    /// with Rust's single trailing `\n` (`flow.rs:243`) stripped.
    Q_INVOKABLE QString flowTextForSegment(int segmentIndex, int cellIndex = -1) const;
    Q_INVOKABLE bool tableCellHeader(int segmentIndex, int cellIndex) const;

    /// Full structural Flow Mirror edit router: single-paragraph Replace (with stale-rev retry),
    /// Enter / multi-line paste (`Split`), and cross-paragraph merge (`Splice`).
    Q_INVOKABLE bool applyTextEdit(int segment,
                                   int cell,
                                   int anchorOffset,
                                   int headOffset,
                                   const QString &text);

    /// Inserts a soft line break (`Shift+Enter`): `\n` in code blocks or `HardBreak` via `Splice`.
    Q_INVOKABLE bool insertHardBreak(int segment, int cell, int offset);

    /// Reports a local typing/deletion inside a flow segment or table cell.
    Q_INVOKABLE bool replaceRange(int segment,
                                  int cell,
                                  int anchorOffset,
                                  int headOffset,
                                  const QString &text);
    Q_INVOKABLE bool toggleMark(int segment,
                                int cell,
                                int anchorOffset,
                                int headOffset,
                                const QString &markKind,
                                const QString &href = QString());
    Q_INVOKABLE bool splitAt(int segment, int cell, int offset);
    Q_INVOKABLE bool applyBlockStyle(int segment,
                                     int offset,
                                     const QString &blockKind,
                                     int headingLevel = 1);
    Q_INVOKABLE bool insertDivider(int segment, int offset);
    Q_INVOKABLE bool insertTable(int rows = 3, int cols = 3);
    Q_INVOKABLE bool undo();
    Q_INVOKABLE bool redo();
    Q_INVOKABLE void updateSelection(bool hasSelection,
                                     int segment,
                                     int cell,
                                     int anchorOffset,
                                     int headOffset);
    Q_INVOKABLE void setComposing(bool composing);

    Q_INVOKABLE void renameTitle(const QString &newTitle);
    Q_INVOKABLE void deleteDocument();
    Q_INVOKABLE void retry();
    Q_INVOKABLE void reloadSaved();
    Q_INVOKABLE void refreshDocumentInfo();
    Q_INVOKABLE bool exportMarkdownToFile(const QString &filePath);
    Q_INVOKABLE void exportPdfToFile(const QString &filePath);
    Q_INVOKABLE QString exportMarkdownString() const;
    Q_INVOKABLE void copyLinkToClipboard();
    Q_INVOKABLE void setFindQuery(const QString &query);
    Q_INVOKABLE int findNext();
    Q_INVOKABLE int findPrev();
    Q_INVOKABLE void dismissStatusToast();
    Q_INVOKABLE void setSimulatedBannerForTest(const QString &banner);
    void simulateRemotePrependForTest(const QString &prefix) {
        if (m_session) m_session->simulateRemotePrependForTest(prefix);
    }
    int sessionParkCountForTest() const { return m_session ? m_session->parkCountForTest() : 0; }

    /// Drains pending edits and closes the window handle cleanly.
    void drainAndClose();

signals:
    void sessionChanged();
    void metadataChanged();
    void statusChanged();
    void snapshotChanged();
    void segmentLayoutChanged();
    void findChanged();
    void statusToastChanged();
    void openInBrowserRequested(const QString &url);
    void documentDeletedCloseRequested();

private:
    void refreshFromSession();
    void rebuildSegmentLayoutIfNeeded();
    void recomputeFindMatches();
    void showStatusToast(const QString &msg);
    bool selectionHasMark(int segment, int cell, int anchorOffset, int headOffset, const QString &markKind) const;
    QVariantList paragraphsFor(int segment, int cell) const;
    quint32 rootInsertIndexAfter(int segment, int offset) const;
    bool replaceSingleParagraphWithRetry(int segment, int cell, int lo, int hi, const QString &text);
    bool mergeCrossParagraphRange(int segment,
                                  int cell,
                                  int lo,
                                  int hi,
                                  const QString &firstLineText);

    QPointer<AlkemioBackend> m_backend;
    QString m_documentId;
    QString m_title;
    QString m_contextLine;
    QString m_browserUrl;
    DocumentCanDto m_can;
    CollabStatusDto m_status;
    bool m_loading = true;
    bool m_composing = false;
    bool m_pendingRemoteRefresh = false;
    bool m_pendingEventBeforeAttach = false;

    std::shared_ptr<MemoSessionBridge> m_session;
    qulonglong m_revision = 0;
    QVariantList m_segments;
    QVariantList m_segmentLayout;
    QVariantList m_collaborators;
    bool m_canUndo = false;
    bool m_canRedo = false;

    QString m_findQuery;
    QVector<int> m_findMatches;
    int m_findCurrentIndex = -1;
    QString m_statusToast;
};

} // namespace alkemio::bridge
