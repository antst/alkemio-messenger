#pragma once

#include <QColor>
#include <QMutex>
#include <QObject>
#include <QPointer>
#include <QQuickTextDocument>
#include <QSet>
#include <QString>
#include <QStringList>
#include <QSyntaxHighlighter>
#include <QVariantMap>
#include <QVector>

#include <memory>

namespace alkemio::bridge {

/// Single prose word token extracted from a `QTextBlock`, with exact UTF-16
/// offsets (`start`, `length`) relative to the block start.
struct SpellWordToken {
    int start = 0;
    int length = 0;
    QString word;
};

/// Tokenizes one line/block of chat or markdown prose for spellchecking.
/// Skips:
/// - Markdown fenced code blocks (```` ``` ```` / `~~~`) via `inFencedCodeBlock` state
/// - Inline code spans (`` `...` ``)
/// - URLs (`http://`, `https://`, `ftp://`, `mailto:`, `www.`)
/// - Email addresses and Matrix IDs (`@user:server`, `!room:server`, `#alias:server`)
/// - `@mentions` and `:shortcodes:`
/// - Single-character, digit-containing, and underscore-joined identifier tokens
QVector<SpellWordToken> tokenizeProseBlock(const QString &blockText,
                                           bool inFencedCodeBlock,
                                           bool *outInFencedCodeBlock = nullptr);

/// Lightweight, zero-hard-dependency native OS spellcheck engine.
/// - Linux: dynamically resolves `libenchant-2.so.2` via `QLibrary`, falling back
///   to `libhunspell-1.7.so.0` + `/usr/share/hunspell` & `/usr/share/myspell/dicts`.
/// - Windows: uses built-in Windows 10/11 `ISpellCheckerFactory` / `ISpellChecker` COM API.
/// - When no OS dictionary or library is available, degrades silently to a safe no-op.
class SpellCheckEngine final : public QObject {
    Q_OBJECT
public:
    enum class BackendMode {
        Auto,
        Disabled,
        EnchantOnly,
        HunspellOnly,
    };

    explicit SpellCheckEngine(BackendMode mode = BackendMode::Auto,
                              QObject *parent = nullptr);
    ~SpellCheckEngine() override;

    SpellCheckEngine(const SpellCheckEngine &) = delete;
    SpellCheckEngine &operator=(const SpellCheckEngine &) = delete;

    /// Process-wide shared OS spellcheck engine.
    static SpellCheckEngine *shared();

    /// Explicitly release native handles / libraries (called automatically on destroy
    /// and on `QCoreApplication::aboutToQuit` for the shared instance).
    void shutdown();

    bool isAvailable() const;
    QString backendName() const;
    QString language() const;

    /// Returns `true` when the word is spelled correctly OR when no dictionary is available.
    bool isWordCorrect(const QString &word) const;

    /// Returns up to `maxCount` OS spelling suggestions for `word` (empty when unavailable).
    QStringList suggestions(const QString &word, int maxCount = 5) const;

    /// Adds `word` to the user dictionary. Pass `persist = false` in unit tests so
    /// host personal wordlists (`~/.config/enchant/`) are never mutated.
    bool addToDictionary(const QString &word, bool persist = true);

signals:
    void dictionaryChanged();

private:
    struct Impl;
    mutable QMutex m_mutex;
    std::unique_ptr<Impl> m_impl;
    QSet<QString> m_sessionWords;
};

/// Non-mutating `QSyntaxHighlighter` that underlines misspelled prose words using
/// `QTextCharFormat::SpellCheckUnderline`. Never modifies document text or Yjs state.
class SpellCheckHighlighter final : public QSyntaxHighlighter {
    Q_OBJECT
public:
    explicit SpellCheckHighlighter(QTextDocument *document,
                                   SpellCheckEngine *engine = nullptr,
                                   const QColor &underlineColor = QColor(QStringLiteral("#D92D20")));
    ~SpellCheckHighlighter() override = default;

    bool enabled() const { return m_enabled; }
    void setEnabled(bool enabled);

    QColor underlineColor() const { return m_underlineColor; }
    void setUnderlineColor(const QColor &color);

    SpellCheckEngine *engine() const { return m_engine; }

protected:
    void highlightBlock(const QString &text) override;

private:
    bool isMonospaceAt(int column) const;

    SpellCheckEngine *m_engine = nullptr;
    bool m_enabled = true;
    QColor m_underlineColor;
};

/// QML-attachable spellcheck helper bound to a `TextArea` / `TextEdit`'s `textDocument`.
/// Exposes highlighting control, right-click misspelled word hit-testing, suggestions,
/// atomic single-undo-step replacement, and `"Add to dictionary"`.
class SpellCheckAttachment : public QObject {
    Q_OBJECT
    Q_PROPERTY(QQuickTextDocument *textDocument READ textDocument WRITE setTextDocument NOTIFY textDocumentChanged)
    Q_PROPERTY(bool enabled READ enabled WRITE setEnabled NOTIFY enabledChanged)
    Q_PROPERTY(QColor underlineColor READ underlineColor WRITE setUnderlineColor NOTIFY underlineColorChanged)
    Q_PROPERTY(bool available READ available CONSTANT)
    Q_PROPERTY(QString backendName READ backendName CONSTANT)
    Q_PROPERTY(QString language READ language CONSTANT)

public:
    explicit SpellCheckAttachment(QObject *parent = nullptr);
    ~SpellCheckAttachment() override;

    QQuickTextDocument *textDocument() const { return m_quickDoc.data(); }
    void setTextDocument(QQuickTextDocument *doc);

    bool enabled() const { return m_enabled; }
    void setEnabled(bool enabled);

    QColor underlineColor() const { return m_underlineColor; }
    void setUnderlineColor(const QColor &color);

    bool available() const;
    QString backendName() const;
    QString language() const;

    /// Hit-tests character offset `position` inside `textDocument`.
    /// Returns `{ valid: true, word, start, end, suggestions }` when pointing at a
    /// misspelled prose word, or `{ valid: false }` otherwise.
    Q_INVOKABLE QVariantMap misspelledWordAt(int position) const;

    /// Returns up to `maxCount` OS spelling suggestions for `word`.
    Q_INVOKABLE QStringList suggestionsForWord(const QString &word, int maxCount = 5) const;

    /// Adds `word` to the user dictionary and rehighlights active documents.
    Q_INVOKABLE bool addToDictionary(const QString &word, bool persist = true);

    /// Replaces `[start, end)` in `textDocument` as a single atomic `QTextCursor` undo step.
    Q_INVOKABLE bool replaceRange(int start, int end, const QString &replacement);

    /// Triggers an immediate rehighlight of the attached document.
    Q_INVOKABLE void rehighlight();

signals:
    void textDocumentChanged();
    void enabledChanged();
    void underlineColorChanged();

private:
    void detachHighlighter();
    void attachHighlighter();

    QPointer<QQuickTextDocument> m_quickDoc;
    QPointer<SpellCheckHighlighter> m_highlighter;
    bool m_enabled = true;
    QColor m_underlineColor = QColor(QStringLiteral("#D92D20"));
};

/// Registers `SpellCheckAttachment` under QML module `Alkemio.SpellCheck` 1.0.
void registerSpellCheckQmlTypes();

} // namespace alkemio::bridge
