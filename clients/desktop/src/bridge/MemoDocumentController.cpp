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
#include <QTextBlock>
#include <QTextBlockFormat>
#include <QTextCharFormat>
#include <QTextCursor>
#include <QTextDocument>
#include <QTextList>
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

/// Rust `alkemio-collab::memo::flow::append` emits a trailing `\n` after every paragraph,
/// including the final one. Strip that single synthetic trailing `\n` for UI display while
/// keeping every paragraph's `[start, end]` UTF-16 offset 1:1 with Rust.
QString stripTrailingNewline(QString text) {
    if (text.endsWith(QLatin1Char('\n'))) {
        text.chop(1);
    }
    return text;
}

/// Reads raw UTF-16 text from `QTextDocument`, mapping Qt's `U+2029` paragraph separator to `\n`
/// while preserving `U+2028` (soft break) and `U+00A0` (non-breaking space).
QString rawTextAsFlowText(const QTextDocument *doc) {
    if (!doc) {
        return {};
    }
    QString raw = doc->toRawText();
    raw.replace(QChar(0x2029), QLatin1Char('\n'));
    return raw;
}

/// Remaps a single UTF-16 offset from `oldText` to `newText` using prefix/suffix diff.
int remapOffset(const QString &oldText, const QString &newText, int oldPos) {
    int prefix = 0;
    const int minLen = qMin(oldText.size(), newText.size());
    while (prefix < minLen && oldText.at(prefix) == newText.at(prefix)) {
        ++prefix;
    }
    int oldSuffixEnd = oldText.size();
    int newSuffixEnd = newText.size();
    while (oldSuffixEnd > prefix && newSuffixEnd > prefix &&
           oldText.at(oldSuffixEnd - 1) == newText.at(newSuffixEnd - 1)) {
        --oldSuffixEnd;
        --newSuffixEnd;
    }
    if (oldPos <= prefix) {
        return oldPos;
    }
    if (oldPos >= oldSuffixEnd) {
        return qBound(0, oldPos + (newSuffixEnd - oldSuffixEnd), newText.size());
    }
    return qBound(0, newSuffixEnd, newText.size());
}

/// Slices a paragraph's `runs` to `[relStart, relEnd)` (UTF-16 offsets relative to paragraph start).
QVariantList sliceRuns(const QVariantList &runs, int relStart, int relEnd, bool stripMarks) {
    QVariantList out;
    if (relEnd <= relStart) {
        return out;
    }
    int pos = 0;
    for (const auto &rv : runs) {
        const QVariantMap run = rv.toMap();
        const QString txt = run.value(QStringLiteral("text")).toString();
        const int len = txt.size();
        const int segStart = qMax(relStart, pos);
        const int segEnd = qMin(relEnd, pos + len);
        if (segEnd > segStart) {
            QVariantMap sliced = run;
            sliced.insert(QStringLiteral("text"), txt.mid(segStart - pos, segEnd - segStart));
            if (stripMarks) {
                sliced.insert(QStringLiteral("marks"), QVariantList{});
            }
            out.append(sliced);
        }
        pos += len;
    }
    return out;
}

/// Appends schema-valid inline child nodes (`Text`, `HardBreak`, `Image`) at `childDepth`
/// under a `Paragraph`/`Heading`/`CodeBlock` node per `crates/alkemio-collab/src/memo/schema.rs`:
/// - Only `Text` nodes carry `runs` (and `runs` must be non-empty with non-empty text).
/// - Two adjacent `Text` nodes are forbidden, so consecutive non-attachment runs are coalesced.
void appendInlineChildren(QVariantList &nodes,
                          int childDepth,
                          const QVariantList &runs,
                          bool isCodeBlock) {
    QVariantList pendingTextRuns;
    auto flushPending = [&]() {
        if (pendingTextRuns.isEmpty()) {
            return;
        }
        nodes.append(QVariantMap{
            {QStringLiteral("depth"), childDepth},
            {QStringLiteral("kind"), QStringLiteral("text")},
            {QStringLiteral("attributes"), QVariantMap{}},
            {QStringLiteral("runs"), pendingTextRuns},
        });
        pendingTextRuns.clear();
    };

    for (const auto &rv : runs) {
        const QVariantMap run = rv.toMap();
        const QString attachment = run.value(QStringLiteral("attachment")).toString();
        if (!attachment.isEmpty()) {
            if (isCodeBlock) {
                continue;
            }
            if (attachment == QLatin1String("hardBreak") || attachment == QLatin1String("image")) {
                flushPending();
                nodes.append(QVariantMap{
                    {QStringLiteral("depth"), childDepth},
                    {QStringLiteral("kind"), attachment},
                    {QStringLiteral("attributes"), run.value(QStringLiteral("attributes")).toMap()},
                    {QStringLiteral("runs"), QVariantList{}},
                });
            }
            continue;
        }

        QString text = run.value(QStringLiteral("text")).toString();
        if (text.isEmpty()) {
            continue;
        }
        if (isCodeBlock) {
            text.replace(QChar(0x2028), QLatin1Char('\n'));
            text.remove(QChar(0xFFFC));
            if (text.isEmpty()) {
                continue;
            }
            pendingTextRuns.append(QVariantMap{
                {QStringLiteral("text"), text},
                {QStringLiteral("marks"), QVariantList{}},
            });
            continue;
        }

        // Split any embedded U+2028 inside plain runs into explicit HardBreak inline nodes.
        text.remove(QLatin1Char('\r'));
        text.remove(QChar(0xFFFC));
        const QStringList parts = text.split(QChar(0x2028), Qt::KeepEmptyParts);
        const QVariantList marks = run.value(QStringLiteral("marks")).toList();
        for (int i = 0; i < parts.size(); ++i) {
            if (i > 0) {
                flushPending();
                nodes.append(QVariantMap{
                    {QStringLiteral("depth"), childDepth},
                    {QStringLiteral("kind"), QStringLiteral("hardBreak")},
                    {QStringLiteral("attributes"), QVariantMap{}},
                    {QStringLiteral("runs"), QVariantList{}},
                });
            }
            QString piece = parts.at(i);
            piece.remove(QLatin1Char('\n'));
            if (!piece.isEmpty()) {
                pendingTextRuns.append(QVariantMap{
                    {QStringLiteral("text"), piece},
                    {QStringLiteral("marks"), marks},
                });
            }
        }
    }
    flushPending();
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
    rebuildSegmentLayoutIfNeeded();
}

void MemoDocumentController::attachSession(std::shared_ptr<MemoSessionBridge> session) {
    m_session = std::move(session);
    m_loading = false;
    m_pendingEventBeforeAttach = false;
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
        // Remember that a document event fired while openMemo was still in flight so
        // attachSession always pulls fresh state once attached.
        m_pendingEventBeforeAttach = true;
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

void MemoDocumentController::rebuildSegmentLayoutIfNeeded() {
    QVariantList nextLayout;
    if (m_segments.isEmpty()) {
        // Q6: Empty Memo ALWAYS renders an editable flow editor (segment 0).
        nextLayout.append(QVariantMap{
            {QStringLiteral("kind"), QStringLiteral("flow")},
        });
    } else {
        for (const auto &sv : m_segments) {
            const QVariantMap seg = sv.toMap();
            const QString kind = seg.value(QStringLiteral("kind")).toString();
            if (kind == QLatin1String("table")) {
                const QVariantList cells = seg.value(QStringLiteral("cells")).toList();
                int maxCol = 0;
                for (const auto &cv : cells) {
                    maxCol = qMax(maxCol, cv.toMap().value(QStringLiteral("column")).toInt());
                }
                nextLayout.append(QVariantMap{
                    {QStringLiteral("kind"), QStringLiteral("table")},
                    {QStringLiteral("colCount"), qMax(1, maxCol + 1)},
                    {QStringLiteral("cellCount"), cells.size()},
                });
            } else {
                nextLayout.append(QVariantMap{
                    {QStringLiteral("kind"), QStringLiteral("flow")},
                });
            }
        }
    }
    if (nextLayout != m_segmentLayout) {
        m_segmentLayout = nextLayout;
        emit segmentLayoutChanged();
    }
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
        rebuildSegmentLayoutIfNeeded();
        recomputeFindMatches();
        emit snapshotChanged();
    }
    // Q1: Re-arm the edge-triggered `signal_pending` latch in `alkemio-core` after every pull
    // (`status()` + `snapshot()`), so live sessions never stay stuck on `Connecting…` or `Saving`.
    m_session->park();
}

QString MemoDocumentController::readRawFlowText(QQuickTextDocument *quickDoc) const {
    if (!quickDoc) {
        return {};
    }
    return rawTextAsFlowText(quickDoc->textDocument());
}

QVariantList MemoDocumentController::decoratedBlocksForSegment(int segmentIndex) const {
    QVariantList out;
    if (segmentIndex < 0 || segmentIndex >= m_segments.size()) {
        return out;
    }
    const QVariantMap seg = m_segments.at(segmentIndex).toMap();
    if (seg.value(QStringLiteral("kind")).toString() != QLatin1String("flow")) {
        return out;
    }
    const QVariantList paragraphs = seg.value(QStringLiteral("flow")).toMap().value(QStringLiteral("paragraphs")).toList();
    for (const auto &pv : paragraphs) {
        const QVariantMap p = pv.toMap();
        const QString kind = p.value(QStringLiteral("kind")).toString();
        const int quoteDepth = p.value(QStringLiteral("quoteDepth")).toInt();
        const int start = p.value(QStringLiteral("start")).toInt();
        const int end = p.value(QStringLiteral("end")).toInt();
        if (kind == QLatin1String("codeBlock")) {
            out.append(QVariantMap{
                {QStringLiteral("kind"), QStringLiteral("codeBlock")},
                {QStringLiteral("start"), start},
                {QStringLiteral("end"), end},
            });
        } else if (quoteDepth > 0) {
            out.append(QVariantMap{
                {QStringLiteral("kind"), QStringLiteral("blockquote")},
                {QStringLiteral("start"), start},
                {QStringLiteral("end"), end},
                {QStringLiteral("depth"), quoteDepth},
            });
        }
    }
    return out;
}

void MemoDocumentController::applyFlowToTextDocument(QQuickTextDocument *quickDoc,
                                                     int segmentIndex,
                                                     bool darkMode) const {
    if (!quickDoc) {
        return;
    }
    QTextDocument *doc = quickDoc->textDocument();
    if (!doc) {
        return;
    }

    const QColor textPrimary = darkMode ? QColor(QStringLiteral("#F2F4F6")) : QColor(QStringLiteral("#1A1D21"));
    const QColor textSecondary = darkMode ? QColor(QStringLiteral("#A3ACB5")) : QColor(QStringLiteral("#5C6670"));
    const QColor surfaceRaised = darkMode ? QColor(QStringLiteral("#25282D")) : QColor(QStringLiteral("#F1F3F6"));
    const QColor accent = darkMode ? QColor(QStringLiteral("#2EC4DA")) : QColor(QStringLiteral("#0B7285"));
    QColor highlightBg = darkMode ? QColor(QStringLiteral("#FFB020")) : QColor(QStringLiteral("#C77700"));
    highlightBg.setAlphaF(0.28);

    // Q6: Empty Memo renders an editable empty flow document.
    QString displayText;
    QVariantList paragraphs;
    if (segmentIndex >= 0 && segmentIndex < m_segments.size()) {
        const QVariantMap seg = m_segments.at(segmentIndex).toMap();
        if (seg.value(QStringLiteral("kind")).toString() == QLatin1String("flow")) {
            const QVariantMap flow = seg.value(QStringLiteral("flow")).toMap();
            // Q5: Strip Rust's single synthetic trailing `\n` (`flow.rs:243`).
            displayText = stripTrailingNewline(flow.value(QStringLiteral("text")).toString());
            paragraphs = flow.value(QStringLiteral("paragraphs")).toList();
        }
    }

    // Replace text only when needed (using `toRawText()` so U+2028/U+00A0 stay exact), then apply formats.
    QTextCursor cur(doc);
    cur.beginEditBlock();
    if (rawTextAsFlowText(doc) != displayText) {
        doc->setPlainText(displayText);
    }

    QTextCharFormat baseFmt;
    baseFmt.setForeground(textPrimary);
    baseFmt.setFontPointSize(11.25); // 15 px desktop docBody
    cur.select(QTextCursor::Document);
    cur.setCharFormat(baseFmt);

    const int docLen = qMax(0, doc->characterCount() - 1);
    if (paragraphs.isEmpty()) {
        QTextBlockFormat bfmt;
        bfmt.setLineHeight(24.0, QTextBlockFormat::FixedHeight);
        cur.setPosition(0);
        cur.setBlockFormat(bfmt);
        cur.endEditBlock();
        return;
    }

    // Track active QTextList so consecutive ordered list items number 1., 2., 3. instead of 1., 1., 1.
    QTextList *activeList = nullptr;
    QString activeListKey;

    for (const auto &pv : paragraphs) {
        const QVariantMap p = pv.toMap();
        const int pStart = qBound(0, p.value(QStringLiteral("start")).toInt(), docLen);
        const int pEnd = qBound(pStart, p.value(QStringLiteral("end")).toInt(), docLen);
        const QString kind = p.value(QStringLiteral("kind")).toString();
        const QVariantMap attrs = p.value(QStringLiteral("attributes")).toMap();
        const QVariantList listLevels = p.value(QStringLiteral("list")).toList();
        const int quoteDepth = p.value(QStringLiteral("quoteDepth")).toInt();

        QTextBlockFormat bfmt;
        bfmt.setLineHeight(24.0, QTextBlockFormat::FixedHeight); // Clarity docBody 24 px line height
        bfmt.setTopMargin(0);
        bfmt.setBottomMargin(10);

        if (kind == QLatin1String("heading")) {
            const int lvl = attrs.value(QStringLiteral("level"), 1).toInt();
            if (lvl == 1) {
                bfmt.setLineHeight(32.0, QTextBlockFormat::FixedHeight);
                bfmt.setTopMargin(4);
                // Generous clearance below H1 so any collaborator caret pill on the next paragraph
                // never overlaps H1 text above it.
                bfmt.setBottomMargin(22);
            } else if (lvl == 2) {
                bfmt.setLineHeight(26.0, QTextBlockFormat::FixedHeight);
                bfmt.setTopMargin(20);
                bfmt.setBottomMargin(8);
            } else if (lvl == 3) {
                bfmt.setLineHeight(22.0, QTextBlockFormat::FixedHeight);
                bfmt.setTopMargin(16);
                bfmt.setBottomMargin(6);
            } else {
                bfmt.setLineHeight(20.0, QTextBlockFormat::FixedHeight);
                bfmt.setTopMargin(12);
                bfmt.setBottomMargin(4);
            }
        } else if (kind == QLatin1String("codeBlock")) {
            bfmt.setLineHeight(20.0, QTextBlockFormat::FixedHeight);
            bfmt.setLeftMargin(14);
            bfmt.setRightMargin(14);
            bfmt.setTopMargin(16);
            bfmt.setBottomMargin(16);
        }
        if (!listLevels.isEmpty()) {
            bfmt.setLeftMargin(20.0 * static_cast<qreal>(listLevels.size()));
            bfmt.setBottomMargin(4);
        }
        if (quoteDepth > 0) {
            bfmt.setLeftMargin(bfmt.leftMargin() + 18.0 * static_cast<qreal>(quoteDepth));
            bfmt.setTopMargin(10);
            bfmt.setBottomMargin(10);
        }

        cur.setPosition(pStart);
        cur.setBlockFormat(bfmt);

        if (!listLevels.isEmpty() && p.value(QStringLiteral("showMarker"), true).toBool()) {
            const QVariantMap topLvl = listLevels.last().toMap();
            const QString lk = topLvl.value(QStringLiteral("kind")).toString();
            const int listStart = topLvl.value(QStringLiteral("start"), 1).toInt();
            const QString key = QStringLiteral("%1:%2:%3").arg(listLevels.size()).arg(lk).arg(listStart);
            if (activeList && activeListKey == key) {
                activeList->add(cur.block());
            } else {
                QTextListFormat lfmt;
                lfmt.setIndent(qMax(1, static_cast<int>(listLevels.size())));
                if (lk == QLatin1String("orderedList")) {
                    lfmt.setStyle(QTextListFormat::ListDecimal);
                    lfmt.setStart(listStart);
                } else {
                    lfmt.setStyle(QTextListFormat::ListDisc);
                }
                activeList = cur.createList(lfmt);
                activeListKey = key;
            }
        } else {
            activeList = nullptr;
            activeListKey.clear();
            if (QTextList *existing = cur.block().textList()) {
                existing->remove(cur.block());
            }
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
            const int runEnd = qBound(runPos, runPos + runLen, docLen);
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
        return stripTrailingNewline(seg.value(QStringLiteral("flow")).toMap().value(QStringLiteral("text")).toString());
    }
    if (kind == QLatin1String("table") && cellIndex >= 0) {
        const QVariantList cells = seg.value(QStringLiteral("cells")).toList();
        if (cellIndex < cells.size()) {
            return stripTrailingNewline(
                cells.at(cellIndex).toMap().value(QStringLiteral("flow")).toMap().value(QStringLiteral("text")).toString());
        }
    }
    return {};
}

bool MemoDocumentController::tableCellHeader(int segmentIndex, int cellIndex) const {
    if (segmentIndex < 0 || segmentIndex >= m_segments.size() || cellIndex < 0) {
        return false;
    }
    const QVariantMap seg = m_segments.at(segmentIndex).toMap();
    if (seg.value(QStringLiteral("kind")).toString() != QLatin1String("table")) {
        return false;
    }
    const QVariantList cells = seg.value(QStringLiteral("cells")).toList();
    if (cellIndex >= cells.size()) {
        return false;
    }
    return cells.at(cellIndex).toMap().value(QStringLiteral("header")).toBool();
}

QVariantList MemoDocumentController::paragraphsFor(int segment, int cell) const {
    if (segment < 0 || segment >= m_segments.size()) {
        return {};
    }
    const QVariantMap seg = m_segments.at(segment).toMap();
    if (seg.value(QStringLiteral("kind")).toString() == QLatin1String("flow") && cell < 0) {
        return seg.value(QStringLiteral("flow")).toMap().value(QStringLiteral("paragraphs")).toList();
    }
    if (seg.value(QStringLiteral("kind")).toString() == QLatin1String("table") && cell >= 0) {
        const QVariantList cells = seg.value(QStringLiteral("cells")).toList();
        if (cell < cells.size()) {
            return cells.at(cell).toMap().value(QStringLiteral("flow")).toMap().value(QStringLiteral("paragraphs")).toList();
        }
    }
    return {};
}

quint32 MemoDocumentController::rootInsertIndexAfter(int segment, int offset) const {
    if (m_segments.isEmpty()) {
        return 0u;
    }
    // Find the root-level child index of the block at `(segment, offset)` and insert after it.
    const QVariantList paras = paragraphsFor(segment, -1);
    for (const auto &pv : paras) {
        const QVariantMap p = pv.toMap();
        const int start = p.value(QStringLiteral("start")).toInt();
        const int end = p.value(QStringLiteral("end")).toInt();
        if (offset >= start && offset <= end) {
            const QVariantList path = p.value(QStringLiteral("path")).toList();
            if (!path.isEmpty()) {
                return static_cast<quint32>(path.first().toInt()) + 1u;
            }
        }
    }
    // Fallback: append after the last root block across all segments.
    quint32 maxRoot = 0u;
    bool foundAny = false;
    for (const auto &sv : m_segments) {
        const QVariantMap seg = sv.toMap();
        if (seg.value(QStringLiteral("kind")).toString() == QLatin1String("table")) {
            const QVariantList path = seg.value(QStringLiteral("path")).toList();
            if (!path.isEmpty()) {
                maxRoot = qMax(maxRoot, static_cast<quint32>(path.first().toInt()));
                foundAny = true;
            }
        } else {
            for (const auto &pv : seg.value(QStringLiteral("flow")).toMap().value(QStringLiteral("paragraphs")).toList()) {
                const QVariantList path = pv.toMap().value(QStringLiteral("path")).toList();
                if (!path.isEmpty()) {
                    maxRoot = qMax(maxRoot, static_cast<quint32>(path.first().toInt()));
                    foundAny = true;
                }
            }
        }
    }
    return foundAny ? (maxRoot + 1u) : 0u;
}

bool MemoDocumentController::replaceSingleParagraphWithRetry(int segment,
                                                             int cell,
                                                             int lo,
                                                             int hi,
                                                             const QString &text) {
    if (!m_session || !m_status.editable) {
        return false;
    }
    const quint64 oldRev = m_revision;
    const QString oldText = flowTextForSegment(segment, cell);
    auto res = m_session->replace(m_revision, segment, cell, lo, hi, text);
    if (!res.isOk() && res.error->kind == ErrorKind::Unavailable) {
        // Q3: Refresh, remap UTF-16 offsets against the updated snapshot, and retry ONCE on stale revision.
        refreshFromSession();
        if (m_revision != oldRev && m_status.editable) {
            const QString newText = flowTextForSegment(segment, cell);
            const int mappedLo = remapOffset(oldText, newText, lo);
            const int mappedHi = qMax(mappedLo, remapOffset(oldText, newText, hi));
            res = m_session->replace(m_revision, segment, cell, mappedLo, mappedHi, text);
        }
    }
    if (!res.isOk()) {
        showStatusToast(UserFacingError::message(*res.error));
        refreshFromSession();
        return false;
    }
    refreshFromSession();
    return true;
}

bool MemoDocumentController::mergeCrossParagraphRange(int segment,
                                                      int cell,
                                                      int lo,
                                                      int hi,
                                                      const QString &firstLineText) {
    const QVariantList paras = paragraphsFor(segment, cell);
    if (paras.size() < 2) {
        return false;
    }
    int startIdx = -1;
    int endIdx = -1;
    for (int i = 0; i < paras.size(); ++i) {
        const QVariantMap p = paras.at(i).toMap();
        const int pStart = p.value(QStringLiteral("start")).toInt();
        const int pEnd = p.value(QStringLiteral("end")).toInt();
        if (startIdx < 0 && lo >= pStart && lo <= pEnd + 1) {
            startIdx = i;
        }
        if (hi >= pStart && hi <= pEnd + 1) {
            endIdx = i;
        }
    }
    if (startIdx < 0) startIdx = 0;
    if (endIdx < 0) endIdx = paras.size() - 1;
    if (startIdx >= endIdx) {
        return false;
    }

    const QVariantMap firstP = paras.at(startIdx).toMap();
    const QVariantMap lastP = paras.at(endIdx).toMap();
    const QVariantList firstPath = firstP.value(QStringLiteral("path")).toList();
    const QVariantList lastPath = lastP.value(QStringLiteral("path")).toList();
    if (firstPath.isEmpty() || lastPath.isEmpty()) {
        return false;
    }

    // Find lowest common parent path so Splice replaces the spanned siblings cleanly.
    int common = 0;
    const int minDepth = qMin(firstPath.size(), lastPath.size()) - 1;
    while (common < minDepth && firstPath.at(common).toInt() == lastPath.at(common).toInt()) {
        ++common;
    }
    QVector<quint32> parentPath;
    for (int i = 0; i < common; ++i) {
        parentPath.append(static_cast<quint32>(firstPath.at(i).toInt()));
    }
    const quint32 spliceIndex = static_cast<quint32>(firstPath.at(common).toInt());
    const quint32 lastSibling = static_cast<quint32>(lastPath.at(common).toInt());
    const quint32 deleteCount = (lastSibling >= spliceIndex) ? (lastSibling - spliceIndex + 1u) : 1u;

    const QString survivingKind = firstP.value(QStringLiteral("kind")).toString();
    const bool isCodeBlock = (survivingKind == QLatin1String("codeBlock"));
    const QVariantMap survivingAttrs = firstP.value(QStringLiteral("attributes")).toMap();

    const int firstRelEnd = qMax(0, lo - firstP.value(QStringLiteral("start")).toInt());
    const int lastRelStart = qMax(0, hi - lastP.value(QStringLiteral("start")).toInt());
    const int lastLen = lastP.value(QStringLiteral("end")).toInt() - lastP.value(QStringLiteral("start")).toInt();

    QVariantList mergedRuns = sliceRuns(firstP.value(QStringLiteral("runs")).toList(), 0, firstRelEnd, isCodeBlock);
    if (!firstLineText.isEmpty()) {
        mergedRuns.append(QVariantMap{
            {QStringLiteral("text"), firstLineText},
            {QStringLiteral("marks"), QVariantList{}},
        });
    }
    const QVariantList tailRuns = sliceRuns(lastP.value(QStringLiteral("runs")).toList(), lastRelStart, lastLen, isCodeBlock);
    for (const auto &tr : tailRuns) {
        mergedRuns.append(tr);
    }

    QVariantList nodes;
    const QString nodeKind = (survivingKind == QLatin1String("heading") || survivingKind == QLatin1String("codeBlock"))
        ? survivingKind
        : QStringLiteral("paragraph");
    QVariantMap nodeAttrs;
    if (nodeKind == QLatin1String("heading")) {
        nodeAttrs.insert(QStringLiteral("level"), qBound(1, survivingAttrs.value(QStringLiteral("level"), 1).toInt(), 6));
    } else if (nodeKind == QLatin1String("codeBlock") && survivingAttrs.contains(QStringLiteral("language"))) {
        nodeAttrs.insert(QStringLiteral("language"), survivingAttrs.value(QStringLiteral("language")));
    }

    nodes.append(QVariantMap{
        {QStringLiteral("depth"), 0},
        {QStringLiteral("kind"), nodeKind},
        {QStringLiteral("attributes"), nodeAttrs},
        {QStringLiteral("runs"), QVariantList{}},
    });
    appendInlineChildren(nodes, 1, mergedRuns, isCodeBlock);

    auto res = m_session->splice(m_revision, parentPath, spliceIndex, deleteCount, nodes);
    if (!res.isOk()) {
        showStatusToast(UserFacingError::message(*res.error));
        refreshFromSession();
        return false;
    }
    refreshFromSession();
    return true;
}

bool MemoDocumentController::applyTextEdit(int segment,
                                           int cell,
                                           int anchorOffset,
                                           int headOffset,
                                           const QString &text) {
    if (!m_session || !m_status.editable) {
        return false;
    }
    const int lo = qMax(0, qMin(anchorOffset, headOffset));
    const int hi = qMax(lo, qMax(anchorOffset, headOffset));

    QString normalized = text;
    normalized.replace(QLatin1String("\r\n"), QLatin1String("\n"));
    normalized.replace(QLatin1Char('\r'), QLatin1Char('\n'));
    normalized.remove(QChar(0xFFFC));

    // Q6: Empty Memo — handle single-line or multi-line input cleanly at segment 0.
    if (m_segments.isEmpty()) {
        const QStringList lines = normalized.split(QLatin1Char('\n'), Qt::KeepEmptyParts);
        if (!lines.first().isEmpty()) {
            if (!replaceSingleParagraphWithRetry(0, -1, 0, 0, lines.first())) {
                return false;
            }
        }
        int cursor = lines.first().size();
        for (int i = 1; i < lines.size(); ++i) {
            if (!splitAt(0, -1, cursor)) {
                return false;
            }
            cursor += 1;
            if (!lines.at(i).isEmpty()) {
                if (!replaceSingleParagraphWithRetry(0, -1, cursor, cursor, lines.at(i))) {
                    return false;
                }
                cursor += lines.at(i).size();
            }
        }
        return true;
    }

    const QVariantList paras = paragraphsFor(segment, cell);
    int startParaIdx = -1;
    int endParaIdx = -1;
    for (int i = 0; i < paras.size(); ++i) {
        const QVariantMap p = paras.at(i).toMap();
        const int pStart = p.value(QStringLiteral("start")).toInt();
        const int pEnd = p.value(QStringLiteral("end")).toInt();
        if (startParaIdx < 0 && lo >= pStart && lo <= pEnd) {
            startParaIdx = i;
        }
        if (hi >= pStart && hi <= pEnd) {
            endParaIdx = i;
        }
    }

    // Cross-paragraph selection delete / Backspace across newline / multi-paragraph replace (Q4).
    const bool spansMultipleParagraphs =
        (startParaIdx >= 0 && endParaIdx >= 0 && startParaIdx != endParaIdx) ||
        (startParaIdx < 0 || endParaIdx < 0);

    if (spansMultipleParagraphs && paras.size() >= 2) {
        const QStringList lines = normalized.split(QLatin1Char('\n'), Qt::KeepEmptyParts);
        if (!mergeCrossParagraphRange(segment, cell, lo, hi, lines.first())) {
            return false;
        }
        int cursor = lo + lines.first().size();
        for (int i = 1; i < lines.size(); ++i) {
            if (!splitAt(segment, cell, cursor)) {
                return false;
            }
            cursor += 1;
            if (!lines.at(i).isEmpty()) {
                if (!replaceSingleParagraphWithRetry(segment, cell, cursor, cursor, lines.at(i))) {
                    return false;
                }
                cursor += lines.at(i).size();
            }
        }
        return true;
    }

    // Single paragraph edit.
    const QString paraKind = (startParaIdx >= 0)
        ? paras.at(startParaIdx).toMap().value(QStringLiteral("kind")).toString()
        : QStringLiteral("paragraph");

    if (paraKind == QLatin1String("codeBlock")) {
        normalized.replace(QChar(0x2028), QLatin1Char('\n'));
        return replaceSingleParagraphWithRetry(segment, cell, lo, hi, normalized);
    }

    // Outside codeBlock, `\u2028` requires HardBreak and `\n` requires Split (Q4).
    if (!normalized.contains(QLatin1Char('\n')) && !normalized.contains(QChar(0x2028))) {
        return replaceSingleParagraphWithRetry(segment, cell, lo, hi, normalized);
    }

    if (normalized == QString(QChar(0x2028))) {
        if (hi > lo && !replaceSingleParagraphWithRetry(segment, cell, lo, hi, QString())) {
            return false;
        }
        return insertHardBreak(segment, cell, lo);
    }

    const QStringList lines = normalized.split(QLatin1Char('\n'), Qt::KeepEmptyParts);
    QString firstClean = lines.first();
    firstClean.remove(QChar(0x2028));
    if (hi > lo || !firstClean.isEmpty()) {
        if (!replaceSingleParagraphWithRetry(segment, cell, lo, hi, firstClean)) {
            return false;
        }
    }
    int cursor = lo + firstClean.size();
    for (int i = 1; i < lines.size(); ++i) {
        if (!splitAt(segment, cell, cursor)) {
            return false;
        }
        cursor += 1;
        QString nextClean = lines.at(i);
        nextClean.remove(QChar(0x2028));
        if (!nextClean.isEmpty()) {
            if (!replaceSingleParagraphWithRetry(segment, cell, cursor, cursor, nextClean)) {
                return false;
            }
            cursor += nextClean.size();
        }
    }
    return true;
}

bool MemoDocumentController::insertHardBreak(int segment, int cell, int offset) {
    if (!m_session || !m_status.editable) {
        return false;
    }
    const QVariantList paras = paragraphsFor(segment, cell);
    QVariantMap targetPara;
    for (const auto &pv : paras) {
        const QVariantMap p = pv.toMap();
        const int start = p.value(QStringLiteral("start")).toInt();
        const int end = p.value(QStringLiteral("end")).toInt();
        if (offset >= start && offset <= end) {
            targetPara = p;
            break;
        }
    }
    if (targetPara.isEmpty()) {
        return false;
    }
    const QString kind = targetPara.value(QStringLiteral("kind")).toString();
    if (kind == QLatin1String("codeBlock")) {
        return replaceSingleParagraphWithRetry(segment, cell, offset, offset, QStringLiteral("\n"));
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
    const int pStart = targetPara.value(QStringLiteral("start")).toInt();
    const int pLen = targetPara.value(QStringLiteral("end")).toInt() - pStart;
    const int rel = qBound(0, offset - pStart, pLen);
    const QVariantList runs = targetPara.value(QStringLiteral("runs")).toList();
    const QVariantList beforeRuns = sliceRuns(runs, 0, rel, false);
    const QVariantList afterRuns = sliceRuns(runs, rel, pLen, false);

    QVariantMap attrs;
    if (kind == QLatin1String("heading")) {
        attrs.insert(QStringLiteral("level"), qBound(1, targetPara.value(QStringLiteral("attributes")).toMap().value(QStringLiteral("level"), 1).toInt(), 6));
    }

    QVariantList nodes;
    nodes.append(QVariantMap{
        {QStringLiteral("depth"), 0},
        {QStringLiteral("kind"), kind == QLatin1String("heading") ? QStringLiteral("heading") : QStringLiteral("paragraph")},
        {QStringLiteral("attributes"), attrs},
        {QStringLiteral("runs"), QVariantList{}},
    });
    appendInlineChildren(nodes, 1, beforeRuns, false);
    nodes.append(QVariantMap{
        {QStringLiteral("depth"), 1},
        {QStringLiteral("kind"), QStringLiteral("hardBreak")},
        {QStringLiteral("attributes"), QVariantMap{}},
        {QStringLiteral("runs"), QVariantList{}},
    });
    appendInlineChildren(nodes, 1, afterRuns, false);

    const auto res = m_session->splice(m_revision, parentPath, index, 1, nodes);
    if (!res.isOk()) {
        showStatusToast(UserFacingError::message(*res.error));
        refreshFromSession();
        return false;
    }
    refreshFromSession();
    return true;
}

bool MemoDocumentController::replaceRange(int segment,
                                          int cell,
                                          int anchorOffset,
                                          int headOffset,
                                          const QString &text) {
    return applyTextEdit(segment, cell, anchorOffset, headOffset, text);
}

bool MemoDocumentController::selectionHasMark(int segment,
                                              int cell,
                                              int anchorOffset,
                                              int headOffset,
                                              const QString &markKind) const {
    const QVariantList paras = paragraphsFor(segment, cell);
    const int lo = qMin(anchorOffset, headOffset);
    for (const auto &pv : paras) {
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
    const quint64 oldRev = m_revision;
    const QString oldText = flowTextForSegment(segment, cell);
    auto res = m_session->format(m_revision, segment, cell, anchorOffset, headOffset, markKind, href.trimmed(), enable);
    if (!res.isOk() && res.error->kind == ErrorKind::Unavailable) {
        refreshFromSession();
        if (m_revision != oldRev && m_status.editable) {
            const QString newText = flowTextForSegment(segment, cell);
            const int mappedLo = remapOffset(oldText, newText, qMin(anchorOffset, headOffset));
            const int mappedHi = qMax(mappedLo, remapOffset(oldText, newText, qMax(anchorOffset, headOffset)));
            res = m_session->format(m_revision, segment, cell, mappedLo, mappedHi, markKind, href.trimmed(), enable);
        }
    }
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
    const quint64 oldRev = m_revision;
    const QString oldText = flowTextForSegment(segment, cell);
    auto res = m_session->split(m_revision, segment, cell, offset);
    if (!res.isOk() && res.error->kind == ErrorKind::Unavailable) {
        refreshFromSession();
        if (m_revision != oldRev && m_status.editable) {
            const QString newText = flowTextForSegment(segment, cell);
            const int mapped = remapOffset(oldText, newText, offset);
            res = m_session->split(m_revision, segment, cell, mapped);
        }
    }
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
    if (!m_session || !m_status.editable) {
        return false;
    }
    const QVariantList paragraphs = paragraphsFor(segment, -1);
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
            {QStringLiteral("runs"), QVariantList{}},
        });
        appendInlineChildren(nodes, 3, existingRuns, false);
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
            {QStringLiteral("runs"), QVariantList{}},
        });
        appendInlineChildren(nodes, 2, existingRuns, false);
    } else {
        QVariantMap attrs;
        if (blockKind == QLatin1String("heading")) {
            attrs.insert(QStringLiteral("level"), qBound(1, headingLevel, 6));
        }
        nodes.append(QVariantMap{
            {QStringLiteral("depth"), 0},
            {QStringLiteral("kind"), blockKind},
            {QStringLiteral("attributes"), attrs},
            {QStringLiteral("runs"), QVariantList{}},
        });
        appendInlineChildren(nodes, 1, existingRuns, blockKind == QLatin1String("codeBlock"));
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

bool MemoDocumentController::insertDivider(int segment, int offset) {
    if (!m_session || !m_status.editable) {
        return false;
    }
    const quint32 insertIdx = rootInsertIndexAfter(segment, offset);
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
        refreshFromSession();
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
    const quint32 insertIdx = rootInsertIndexAfter(0, 0);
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
    const auto res = m_session->splice(m_revision, {}, insertIdx, 0, nodes);
    if (!res.isOk()) {
        showStatusToast(UserFacingError::message(*res.error));
        refreshFromSession();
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
        refreshFromSession();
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
        refreshFromSession();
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
