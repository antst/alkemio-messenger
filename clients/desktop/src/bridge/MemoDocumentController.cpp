#include "bridge/MemoDocumentController.h"
#include "bridge/UserFacingError.h"

#include <QClipboard>
#include <QColor>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QFont>
#include <QGuiApplication>
#include <QSaveFile>
#include <QTextBlockFormat>
#include <QTextCharFormat>
#include <QTextCursor>
#include <QTextDocument>
#include <QTextListFormat>
#include <QUrl>

namespace alkemio::bridge {

namespace {

QString localFilePathFromInput(const QString &raw) {
    const QString trimmed = raw.trimmed();
    if (trimmed.startsWith(QLatin1String("file://"))) {
        return QUrl(trimmed).toLocalFile();
    }
    return trimmed;
}

bool atomicWriteFile(const QString &path, const QByteArray &data) {
    const QString localPath = localFilePathFromInput(path);
    if (localPath.isEmpty()) {
        return false;
    }
    QDir().mkpath(QFileInfo(localPath).path());
    QSaveFile file(localPath);
    if (!file.open(QIODevice::WriteOnly)) {
        return false;
    }
    if (file.write(data) != data.size()) {
        file.cancelWriting();
        return false;
    }
    return file.commit();
}

} // namespace

MemoDocumentController::MemoDocumentController(AlkemioBackend *backend,
                                               QString documentId,
                                               QString initialTitle,
                                               QString initialBrowserUrl,
                                               QObject *parent)
    : QObject(parent),
      m_backend(backend),
      m_documentId(std::move(documentId)),
      m_title(initialTitle.trimmed().isEmpty() ? QStringLiteral("Memo") : initialTitle.trimmed()),
      m_contextLine(QStringLiteral("Memo")),
      m_browserUrl(std::move(initialBrowserUrl)) {
    m_can.read = true;
}

void MemoDocumentController::attachSession(std::shared_ptr<MemoSessionBridge> session) {
    m_session = std::move(session);
    m_loading = false;
    emit sessionChanged();
    refreshFromSession();
}

void MemoDocumentController::applyDocumentInfo(const DocumentInfoDto &info) {
    if (!info.found) {
        return;
    }
    if (!info.title.trimmed().isEmpty()) {
        m_title = info.title.trimmed();
    }
    if (!info.url.trimmed().isEmpty()) {
        m_browserUrl = info.url.trimmed();
    }
    if (!info.context.trimmed().isEmpty()) {
        m_contextLine = QStringLiteral("Memo · %1").arg(info.context.trimmed());
    }
    m_can = info.can;
    emit metadataChanged();
}

void MemoDocumentController::setOpenFailed(const BackendError &error) {
    m_loading = false;
    m_status.phase = QStringLiteral("ended");
    m_status.editable = false;
    m_status.banner = (error.kind == ErrorKind::Forbidden || error.kind == ErrorKind::NotFound)
        ? QStringLiteral("unavailable")
        : QStringLiteral("editsNotSaved");
    emit sessionChanged();
    emit statusChanged();
    showStatusToast(UserFacingError::message(error));
}

void MemoDocumentController::handleDocumentEvent(const QString &sid, bool refreshAll) {
    if (!m_session) {
        return;
    }
    if (!refreshAll && sid != m_session->sessionId()) {
        return;
    }
    if (m_composing) {
        m_pendingRemoteRefresh = true;
        return;
    }
    refreshFromSession();
}

bool MemoDocumentController::closingBlocked() const {
    return m_status.banner == QLatin1String("editsNotSaved") ||
           m_status.banner == QLatin1String("sizeLimit") ||
           m_status.banner == QLatin1String("contentRefused") ||
           m_status.banner == QLatin1String("accessChangedWithLocalEdits");
}

void MemoDocumentController::refreshFromSession() {
    if (!m_session) {
        return;
    }
    if (const auto st = m_session->status(); st.isOk()) {
        m_status = *st.value;
        emit statusChanged();
    }
    if (const auto snap = m_session->snapshotVariant(); snap.isOk()) {
        const QVariantMap &m = *snap.value;
        m_revision = m.value(QStringLiteral("revision")).toULongLong();
        m_segments = m.value(QStringLiteral("segments")).toList();
        m_collaborators = m.value(QStringLiteral("collaborators")).toList();
        m_canUndo = m.value(QStringLiteral("canUndo")).toBool();
        m_canRedo = m.value(QStringLiteral("canRedo")).toBool();
        recomputeFindMatches();
        emit snapshotChanged();
    }
}

void MemoDocumentController::applyFlowToTextDocument(QQuickTextDocument *quickDoc,
                                                     int segmentIndex,
                                                     bool darkMode) const {
    if (!quickDoc || segmentIndex < 0 || segmentIndex >= m_segments.size()) {
        return;
    }
    QTextDocument *doc = quickDoc->textDocument();
    if (!doc) {
        return;
    }
    const QVariantMap seg = m_segments.at(segmentIndex).toMap();
    if (seg.value(QStringLiteral("kind")).toString() != QLatin1String("flow")) {
        return;
    }
    const QVariantMap flow = seg.value(QStringLiteral("flow")).toMap();
    const QString fullText = flow.value(QStringLiteral("text")).toString();
    const QVariantList paragraphs = flow.value(QStringLiteral("paragraphs")).toList();

    const QColor textPrimary = darkMode ? QColor(QStringLiteral("#F2F4F6")) : QColor(QStringLiteral("#1A1D21"));
    const QColor textSecondary = darkMode ? QColor(QStringLiteral("#A3ACB5")) : QColor(QStringLiteral("#5C6670"));
    const QColor surfaceRaised = darkMode ? QColor(QStringLiteral("#25282D")) : QColor(QStringLiteral("#F1F3F6"));
    const QColor accent = darkMode ? QColor(QStringLiteral("#2EC4DA")) : QColor(QStringLiteral("#0B7285"));
    QColor highlightBg = darkMode ? QColor(QStringLiteral("#FFB020")) : QColor(QStringLiteral("#C77700"));
    highlightBg.setAlphaF(0.28);

    // Replace text only when needed, then style exact UTF-16 block & character ranges.
    QTextCursor cur(doc);
    cur.beginEditBlock();
    if (doc->toPlainText() != fullText) {
        doc->setPlainText(fullText);
    }

    QTextCharFormat baseFmt;
    baseFmt.setForeground(textPrimary);
    baseFmt.setFontPointSize(11.25); // 15 px desktop docBody
    cur.select(QTextCursor::Document);
    cur.setCharFormat(baseFmt);

    const int docLen = doc->characterCount() - 1; // QTextDocument includes trailing synthetic block separator
    for (const auto &pv : paragraphs) {
        const QVariantMap p = pv.toMap();
        const int pStart = qBound(0, p.value(QStringLiteral("start")).toInt(), qMax(0, docLen));
        const int pEnd = qBound(pStart, p.value(QStringLiteral("end")).toInt(), qMax(0, docLen));
        const QString kind = p.value(QStringLiteral("kind")).toString();
        const QVariantMap attrs = p.value(QStringLiteral("attributes")).toMap();
        const QVariantList listLevels = p.value(QStringLiteral("list")).toList();
        const int quoteDepth = p.value(QStringLiteral("quoteDepth")).toInt();

        QTextBlockFormat bfmt;
        bfmt.setBottomMargin(8);
        if (kind == QLatin1String("heading")) {
            bfmt.setTopMargin(18);
            bfmt.setBottomMargin(6);
        } else if (kind == QLatin1String("codeBlock")) {
            bfmt.setBackground(surfaceRaised);
            bfmt.setLeftMargin(12);
            bfmt.setRightMargin(12);
            bfmt.setTopMargin(8);
            bfmt.setBottomMargin(10);
        }
        if (!listLevels.isEmpty()) {
            bfmt.setLeftMargin(24.0 * static_cast<qreal>(listLevels.size()));
            bfmt.setBottomMargin(4);
        }
        if (quoteDepth > 0) {
            bfmt.setLeftMargin(bfmt.leftMargin() + 16.0 * static_cast<qreal>(quoteDepth));
        }

        cur.setPosition(pStart);
        cur.setBlockFormat(bfmt);
        if (!listLevels.isEmpty() && p.value(QStringLiteral("showMarker"), true).toBool()) {
            const QVariantMap topLvl = listLevels.last().toMap();
            QTextListFormat lfmt;
            lfmt.setIndent(qMax(1, static_cast<int>(listLevels.size())));
            const QString lk = topLvl.value(QStringLiteral("kind")).toString();
            if (lk == QLatin1String("orderedList")) {
                lfmt.setStyle(QTextListFormat::ListDecimal);
                lfmt.setStart(topLvl.value(QStringLiteral("start"), 1).toInt());
            } else {
                lfmt.setStyle(QTextListFormat::ListDisc);
            }
            cur.createList(lfmt);
        }

        // Paragraph-level default char style (headings / codeBlock / blockquote)
        QTextCharFormat pChar = baseFmt;
        if (kind == QLatin1String("heading")) {
            const int lvl = attrs.value(QStringLiteral("level"), 1).toInt();
            pChar.setFontWeight(QFont::DemiBold);
            if (lvl == 1) pChar.setFontPointSize(18.0);      // 24 px docH1
            else if (lvl == 2) pChar.setFontPointSize(14.25); // 19 px docH2
            else if (lvl == 3) pChar.setFontPointSize(12.0);  // 16 px docH3
            else pChar.setFontPointSize(11.25);               // 15 px docH4-H6
            if (lvl >= 6) {
                pChar.setForeground(textSecondary);
            }
        } else if (kind == QLatin1String("codeBlock")) {
            pChar.setFontFamilies({QStringLiteral("monospace")});
            pChar.setFontPointSize(9.75); // 13 px docCode
        } else if (quoteDepth > 0) {
            pChar.setForeground(textSecondary);
        }

        if (pEnd > pStart) {
            cur.setPosition(pStart);
            cur.setPosition(pEnd, QTextCursor::KeepAnchor);
            cur.setCharFormat(pChar);
        }

        // Inline runs with exact UTF-16 offsets
        int runPos = pStart;
        for (const auto &rv : p.value(QStringLiteral("runs")).toList()) {
            const QVariantMap run = rv.toMap();
            const QString runText = run.value(QStringLiteral("text")).toString();
            const int runLen = runText.size();
            const int runEnd = qBound(runPos, runPos + runLen, qMax(0, docLen));
            const QVariantList marks = run.value(QStringLiteral("marks")).toList();
            if (!marks.isEmpty() && runEnd > runPos) {
                QTextCharFormat rFmt = pChar;
                for (const auto &mv : marks) {
                    const QVariantMap mm = mv.toMap();
                    const QString mk = mm.value(QStringLiteral("kind")).toString();
                    if (mk == QLatin1String("bold")) {
                        rFmt.setFontWeight(QFont::Bold);
                    } else if (mk == QLatin1String("italic")) {
                        rFmt.setFontItalic(true);
                    } else if (mk == QLatin1String("underline")) {
                        rFmt.setFontUnderline(true);
                    } else if (mk == QLatin1String("strike")) {
                        rFmt.setFontStrikeOut(true);
                    } else if (mk == QLatin1String("code")) {
                        rFmt.setFontFamilies({QStringLiteral("monospace")});
                        rFmt.setFontPointSize(9.75);
                        rFmt.setBackground(surfaceRaised);
                    } else if (mk == QLatin1String("highlight")) {
                        rFmt.setBackground(highlightBg);
                    } else if (mk == QLatin1String("link")) {
                        rFmt.setForeground(accent);
                        rFmt.setFontUnderline(true);
                        rFmt.setAnchor(true);
                        rFmt.setAnchorHref(mm.value(QStringLiteral("href")).toString());
                    }
                }
                cur.setPosition(runPos);
                cur.setPosition(runEnd, QTextCursor::KeepAnchor);
                cur.setCharFormat(rFmt);
            }
            runPos = runEnd;
        }
    }
    cur.endEditBlock();
}

QString MemoDocumentController::flowTextForSegment(int segmentIndex, int cellIndex) const {
    if (segmentIndex < 0 || segmentIndex >= m_segments.size()) {
        return {};
    }
    const QVariantMap seg = m_segments.at(segmentIndex).toMap();
    const QString kind = seg.value(QStringLiteral("kind")).toString();
    if (kind == QLatin1String("flow") && cellIndex < 0) {
        return seg.value(QStringLiteral("flow")).toMap().value(QStringLiteral("text")).toString();
    }
    if (kind == QLatin1String("table") && cellIndex >= 0) {
        const QVariantList cells = seg.value(QStringLiteral("cells")).toList();
        if (cellIndex < cells.size()) {
            return cells.at(cellIndex).toMap().value(QStringLiteral("flow")).toMap().value(QStringLiteral("text")).toString();
        }
    }
    return {};
}

bool MemoDocumentController::replaceRange(int segment,
                                          int cell,
                                          int anchorOffset,
                                          int headOffset,
                                          const QString &text) {
    if (!m_session || !m_status.editable) {
        return false;
    }
    const auto res = m_session->replace(m_revision, segment, cell, anchorOffset, headOffset, text);
    if (!res.isOk()) {
        showStatusToast(UserFacingError::message(*res.error));
        refreshFromSession();
        return false;
    }
    refreshFromSession();
    return true;
}

bool MemoDocumentController::selectionHasMark(int segment,
                                              int cell,
                                              int anchorOffset,
                                              int headOffset,
                                              const QString &markKind) const {
    if (segment < 0 || segment >= m_segments.size()) {
        return false;
    }
    const QVariantMap seg = m_segments.at(segment).toMap();
    QVariantMap flow;
    if (seg.value(QStringLiteral("kind")).toString() == QLatin1String("flow")) {
        flow = seg.value(QStringLiteral("flow")).toMap();
    } else if (cell >= 0) {
        const QVariantList cells = seg.value(QStringLiteral("cells")).toList();
        if (cell < cells.size()) {
            flow = cells.at(cell).toMap().value(QStringLiteral("flow")).toMap();
        }
    }
    const int lo = qMin(anchorOffset, headOffset);
    for (const auto &pv : flow.value(QStringLiteral("paragraphs")).toList()) {
        const QVariantMap p = pv.toMap();
        int pos = p.value(QStringLiteral("start")).toInt();
        for (const auto &rv : p.value(QStringLiteral("runs")).toList()) {
            const QVariantMap run = rv.toMap();
            const int len = run.value(QStringLiteral("text")).toString().size();
            if (lo >= pos && lo < pos + len) {
                for (const auto &mv : run.value(QStringLiteral("marks")).toList()) {
                    if (mv.toMap().value(QStringLiteral("kind")).toString() == markKind) {
                        return true;
                    }
                }
                return false;
            }
            pos += len;
        }
    }
    return false;
}

bool MemoDocumentController::toggleMark(int segment,
                                        int cell,
                                        int anchorOffset,
                                        int headOffset,
                                        const QString &markKind,
                                        const QString &href) {
    if (!m_session || !m_status.editable) {
        return false;
    }
    const bool currentlyHas = selectionHasMark(segment, cell, anchorOffset, headOffset, markKind);
    const bool enable = (markKind == QLatin1String("link")) ? !href.trimmed().isEmpty() : !currentlyHas;
    const auto res = m_session->format(m_revision, segment, cell, anchorOffset, headOffset, markKind, href.trimmed(), enable);
    if (!res.isOk()) {
        showStatusToast(UserFacingError::message(*res.error));
        refreshFromSession();
        return false;
    }
    refreshFromSession();
    return true;
}

bool MemoDocumentController::splitAt(int segment, int cell, int offset) {
    if (!m_session || !m_status.editable) {
        return false;
    }
    const auto res = m_session->split(m_revision, segment, cell, offset);
    if (!res.isOk()) {
        showStatusToast(UserFacingError::message(*res.error));
        refreshFromSession();
        return false;
    }
    refreshFromSession();
    return true;
}

bool MemoDocumentController::applyBlockStyle(int segment,
                                             int offset,
                                             const QString &blockKind,
                                             int headingLevel) {
    if (!m_session || !m_status.editable || segment < 0 || segment >= m_segments.size()) {
        return false;
    }
    const QVariantMap seg = m_segments.at(segment).toMap();
    if (seg.value(QStringLiteral("kind")).toString() != QLatin1String("flow")) {
        return false;
    }
    const QVariantList paragraphs = seg.value(QStringLiteral("flow")).toMap().value(QStringLiteral("paragraphs")).toList();
    QVariantMap targetPara;
    for (const auto &pv : paragraphs) {
        const QVariantMap p = pv.toMap();
        const int start = p.value(QStringLiteral("start")).toInt();
        const int end = p.value(QStringLiteral("end")).toInt();
        if (offset >= start && offset <= end) {
            targetPara = p;
            break;
        }
    }
    if (targetPara.isEmpty() && !paragraphs.isEmpty()) {
        targetPara = paragraphs.first().toMap();
    }
    const QVariantList path = targetPara.value(QStringLiteral("path")).toList();
    if (path.isEmpty()) {
        return false;
    }
    QVector<quint32> parentPath;
    for (int i = 0; i + 1 < path.size(); ++i) {
        parentPath.append(static_cast<quint32>(path.at(i).toInt()));
    }
    const quint32 index = static_cast<quint32>(path.last().toInt());
    const QVariantList existingRuns = targetPara.value(QStringLiteral("runs")).toList();

    QVariantList nodes;
    if (blockKind == QLatin1String("bulletList") || blockKind == QLatin1String("orderedList")) {
        QVariantMap listAttrs;
        if (blockKind == QLatin1String("orderedList")) {
            listAttrs.insert(QStringLiteral("start"), 1);
        }
        nodes.append(QVariantMap{
            {QStringLiteral("depth"), 0},
            {QStringLiteral("kind"), blockKind},
            {QStringLiteral("attributes"), listAttrs},
            {QStringLiteral("runs"), QVariantList{}},
        });
        nodes.append(QVariantMap{
            {QStringLiteral("depth"), 1},
            {QStringLiteral("kind"), QStringLiteral("listItem")},
            {QStringLiteral("attributes"), QVariantMap{}},
            {QStringLiteral("runs"), QVariantList{}},
        });
        nodes.append(QVariantMap{
            {QStringLiteral("depth"), 2},
            {QStringLiteral("kind"), QStringLiteral("paragraph")},
            {QStringLiteral("attributes"), QVariantMap{}},
            {QStringLiteral("runs"), existingRuns},
        });
    } else if (blockKind == QLatin1String("blockquote")) {
        nodes.append(QVariantMap{
            {QStringLiteral("depth"), 0},
            {QStringLiteral("kind"), QStringLiteral("blockquote")},
            {QStringLiteral("attributes"), QVariantMap{}},
            {QStringLiteral("runs"), QVariantList{}},
        });
        nodes.append(QVariantMap{
            {QStringLiteral("depth"), 1},
            {QStringLiteral("kind"), QStringLiteral("paragraph")},
            {QStringLiteral("attributes"), QVariantMap{}},
            {QStringLiteral("runs"), existingRuns},
        });
    } else {
        QVariantMap attrs;
        if (blockKind == QLatin1String("heading")) {
            attrs.insert(QStringLiteral("level"), qBound(1, headingLevel, 6));
        }
        nodes.append(QVariantMap{
            {QStringLiteral("depth"), 0},
            {QStringLiteral("kind"), blockKind},
            {QStringLiteral("attributes"), attrs},
            {QStringLiteral("runs"), existingRuns},
        });
    }

    const auto res = m_session->splice(m_revision, parentPath, index, 1, nodes);
    if (!res.isOk()) {
        showStatusToast(UserFacingError::message(*res.error));
        refreshFromSession();
        return false;
    }
    refreshFromSession();
    return true;
}

bool MemoDocumentController::insertDivider(int segment, int /*offset*/) {
    if (!m_session || !m_status.editable) {
        return false;
    }
    const quint32 insertIdx = (segment >= 0 && segment < m_segments.size())
        ? static_cast<quint32>(m_segments.at(segment).toMap().value(QStringLiteral("flow")).toMap().value(QStringLiteral("paragraphs")).toList().size())
        : 0u;
    const QVariantList nodes = {
        QVariantMap{
            {QStringLiteral("depth"), 0},
            {QStringLiteral("kind"), QStringLiteral("divider")},
            {QStringLiteral("attributes"), QVariantMap{}},
            {QStringLiteral("runs"), QVariantList{}},
        }
    };
    const auto res = m_session->splice(m_revision, {}, insertIdx, 0, nodes);
    if (!res.isOk()) {
        showStatusToast(UserFacingError::message(*res.error));
        return false;
    }
    refreshFromSession();
    return true;
}

bool MemoDocumentController::insertTable(int rows, int cols) {
    if (!m_session || !m_status.editable) {
        return false;
    }
    const int rCount = qBound(1, rows, 8);
    const int cCount = qBound(1, cols, 8);
    QVariantList nodes;
    nodes.append(QVariantMap{
        {QStringLiteral("depth"), 0},
        {QStringLiteral("kind"), QStringLiteral("table")},
        {QStringLiteral("attributes"), QVariantMap{}},
        {QStringLiteral("runs"), QVariantList{}},
    });
    for (int r = 0; r < rCount; ++r) {
        nodes.append(QVariantMap{
            {QStringLiteral("depth"), 1},
            {QStringLiteral("kind"), QStringLiteral("tableRow")},
            {QStringLiteral("attributes"), QVariantMap{}},
            {QStringLiteral("runs"), QVariantList{}},
        });
        for (int c = 0; c < cCount; ++c) {
            nodes.append(QVariantMap{
                {QStringLiteral("depth"), 2},
                {QStringLiteral("kind"), r == 0 ? QStringLiteral("tableHeader") : QStringLiteral("tableCell")},
                {QStringLiteral("attributes"), QVariantMap{{QStringLiteral("colspan"), 1}, {QStringLiteral("rowspan"), 1}}},
                {QStringLiteral("runs"), QVariantList{}},
            });
            nodes.append(QVariantMap{
                {QStringLiteral("depth"), 3},
                {QStringLiteral("kind"), QStringLiteral("paragraph")},
                {QStringLiteral("attributes"), QVariantMap{}},
                {QStringLiteral("runs"), QVariantList{}},
            });
        }
    }
    const auto res = m_session->splice(m_revision, {}, 0, 0, nodes);
    if (!res.isOk()) {
        showStatusToast(UserFacingError::message(*res.error));
        return false;
    }
    refreshFromSession();
    return true;
}

bool MemoDocumentController::undo() {
    if (!m_session || !m_status.editable) {
        return false;
    }
    const auto res = m_session->undo(m_revision);
    if (!res.isOk()) {
        showStatusToast(UserFacingError::message(*res.error));
        return false;
    }
    refreshFromSession();
    return true;
}

bool MemoDocumentController::redo() {
    if (!m_session || !m_status.editable) {
        return false;
    }
    const auto res = m_session->redo(m_revision);
    if (!res.isOk()) {
        showStatusToast(UserFacingError::message(*res.error));
        return false;
    }
    refreshFromSession();
    return true;
}

void MemoDocumentController::updateSelection(bool hasSelection,
                                             int segment,
                                             int cell,
                                             int anchorOffset,
                                             int headOffset) {
    if (!m_session) {
        return;
    }
    (void)m_session->setSelection(m_revision, hasSelection, segment, cell, anchorOffset, headOffset);
}

void MemoDocumentController::setComposing(bool composing) {
    if (m_composing == composing) {
        return;
    }
    m_composing = composing;
    if (!m_composing && m_pendingRemoteRefresh) {
        m_pendingRemoteRefresh = false;
        refreshFromSession();
    }
}

void MemoDocumentController::renameTitle(const QString &newTitle) {
    const QString clean = newTitle.trimmed();
    if (clean.isEmpty() || clean == m_title || !m_can.rename || !m_backend) {
        return;
    }
    const QString prevTitle = m_title;
    m_title = clean;
    emit metadataChanged();
    QPointer<MemoDocumentController> self(this);
    m_backend->renameDocument(m_documentId, clean, [self, prevTitle](BackendResult<Unit> res) {
        if (!self) {
            return;
        }
        if (!res.isOk()) {
            self->m_title = prevTitle;
            emit self->metadataChanged();
            self->showStatusToast(UserFacingError::message(*res.error));
        }
    });
}

void MemoDocumentController::deleteDocument() {
    if (!m_can.canDelete || !m_backend) {
        return;
    }
    QPointer<MemoDocumentController> self(this);
    m_backend->deleteDocument(m_documentId, [self](BackendResult<Unit> res) {
        if (!self) {
            return;
        }
        if (!res.isOk()) {
            self->showStatusToast(UserFacingError::message(*res.error));
            return;
        }
        emit self->documentDeletedCloseRequested();
    });
}

void MemoDocumentController::retry() {
    if (!m_session) {
        return;
    }
    const auto res = m_session->retry();
    if (!res.isOk()) {
        showStatusToast(UserFacingError::message(*res.error));
    }
    refreshFromSession();
}

void MemoDocumentController::reloadSaved() {
    if (!m_session) {
        return;
    }
    const auto res = m_session->reloadSaved();
    if (!res.isOk()) {
        showStatusToast(UserFacingError::message(*res.error));
    }
    refreshFromSession();
}

void MemoDocumentController::refreshDocumentInfo() {
    if (!m_backend) {
        return;
    }
    QPointer<MemoDocumentController> self(this);
    m_backend->documentInfo(m_documentId, [self](BackendResult<DocumentInfoDto> res) {
        if (self && res.isOk()) {
            self->applyDocumentInfo(*res.value);
        }
    });
}

QString MemoDocumentController::exportMarkdownString() const {
    if (!m_session) {
        return {};
    }
    const auto res = m_session->exportMarkdown();
    return res.isOk() ? *res.value : QString();
}

bool MemoDocumentController::exportMarkdownToFile(const QString &filePath) {
    if (!m_session) {
        return false;
    }
    const auto res = m_session->exportMarkdown();
    if (!res.isOk()) {
        showStatusToast(UserFacingError::message(*res.error));
        return false;
    }
    if (!atomicWriteFile(filePath, res.value->toUtf8())) {
        showStatusToast(QStringLiteral("Exporting failed. Try again."));
        return false;
    }
    showStatusToast(QStringLiteral("Exported Markdown."));
    return true;
}

void MemoDocumentController::exportPdfToFile(const QString &filePath) {
    if (!m_session) {
        return;
    }
    QPointer<MemoDocumentController> self(this);
    m_session->exportPdf([self, filePath](BackendResult<QByteArray> res) {
        if (!self) {
            return;
        }
        if (!res.isOk()) {
            const QString msg = res.error->rawMessage;
            if (msg.contains(QLatin1String("422"))) {
                self->showStatusToast(QStringLiteral("This memo is too large to export as PDF."));
            } else if (msg.contains(QLatin1String("429")) || msg.contains(QLatin1String("503"))) {
                self->showStatusToast(QStringLiteral("The PDF service is busy. Try again in a moment."));
            } else {
                self->showStatusToast(QStringLiteral("Exporting failed. Try again."));
            }
            return;
        }
        if (!atomicWriteFile(filePath, *res.value)) {
            self->showStatusToast(QStringLiteral("Exporting failed. Try again."));
            return;
        }
        self->showStatusToast(QStringLiteral("Exported PDF."));
    });
}

void MemoDocumentController::copyLinkToClipboard() {
    if (m_browserUrl.isEmpty()) {
        return;
    }
    if (auto *clip = QGuiApplication::clipboard()) {
        clip->setText(m_browserUrl);
        showStatusToast(QStringLiteral("Link copied."));
    }
}

void MemoDocumentController::setFindQuery(const QString &query) {
    if (m_findQuery == query) {
        return;
    }
    m_findQuery = query;
    recomputeFindMatches();
    emit findChanged();
}

int MemoDocumentController::findNext() {
    if (m_findMatches.isEmpty()) {
        return -1;
    }
    m_findCurrentIndex = (m_findCurrentIndex + 1) % m_findMatches.size();
    emit findChanged();
    return m_findMatches.at(m_findCurrentIndex);
}

int MemoDocumentController::findPrev() {
    if (m_findMatches.isEmpty()) {
        return -1;
    }
    m_findCurrentIndex = (m_findCurrentIndex - 1 + m_findMatches.size()) % m_findMatches.size();
    emit findChanged();
    return m_findMatches.at(m_findCurrentIndex);
}

void MemoDocumentController::recomputeFindMatches() {
    m_findMatches.clear();
    m_findCurrentIndex = -1;
    if (m_findQuery.isEmpty() || m_segments.isEmpty()) {
        return;
    }
    const QString text = flowTextForSegment(0);
    int idx = 0;
    while ((idx = text.indexOf(m_findQuery, idx, Qt::CaseInsensitive)) >= 0) {
        m_findMatches.append(idx);
        idx += qMax(1, m_findQuery.size());
    }
    if (!m_findMatches.isEmpty()) {
        m_findCurrentIndex = 0;
    }
}

void MemoDocumentController::dismissStatusToast() {
    if (!m_statusToast.isEmpty()) {
        m_statusToast.clear();
        emit statusToastChanged();
    }
}

void MemoDocumentController::setSimulatedBannerForTest(const QString &banner) {
    if (m_session) {
        m_session->setSimulatedBannerForTest(banner);
        refreshFromSession();
    }
}

void MemoDocumentController::drainAndClose() {
    if (!m_session) {
        return;
    }
    auto session = m_session;
    m_session.reset();
    // Instant close: kick off background persist/drain then release window handle.
    session->persist([session](BackendResult<Unit>) {
        (void)session->closeWindow();
    });
}

void MemoDocumentController::showStatusToast(const QString &msg) {
    m_statusToast = msg;
    emit statusToastChanged();
}

} // namespace alkemio::bridge
