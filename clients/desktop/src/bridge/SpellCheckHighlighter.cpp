#include "bridge/SpellCheckHighlighter.h"

#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QLibrary>
#include <QLocale>
#include <QMutexLocker>
#include <QQmlEngine>
#include <QStandardPaths>
#include <QTextBlock>
#include <QTextCharFormat>
#include <QTextCursor>
#include <QTextDocument>
#include <QTextStream>

#if defined(Q_OS_WIN)
#include <objbase.h>
#include <spellcheck.h>
#endif

#include <cstddef>
#include <cstdint>
#include <string>

namespace alkemio::bridge {

namespace {

constexpr int kFenceBlockState = 1;

bool isApostrophe(QChar ch) {
    return ch == QLatin1Char('\'') || ch == QChar(0x2019);
}

bool isBoundaryBefore(const QString &text, int index) {
    if (index <= 0) {
        return true;
    }
    const QChar prev = text.at(index - 1);
    return prev.isSpace() ||
           prev == QLatin1Char('(') ||
           prev == QLatin1Char('[') ||
           prev == QLatin1Char('{') ||
           prev == QLatin1Char('<') ||
           prev == QLatin1Char('"') ||
           prev == QLatin1Char('\'');
}

bool isUrlEndChar(QChar ch) {
    return ch.isSpace() ||
           ch == QLatin1Char(')') ||
           ch == QLatin1Char(']') ||
           ch == QLatin1Char('>') ||
           ch == QLatin1Char('"') ||
           ch == QLatin1Char('\'');
}

bool startsWithCaseInsensitive(const QString &text, int index, QLatin1StringView prefix) {
    const int n = static_cast<int>(prefix.size());
    if (index + n > text.size()) {
        return false;
    }
    return QStringView(text).mid(index, n).compare(prefix, Qt::CaseInsensitive) == 0;
}

bool isShortcodeChar(QChar ch) {
    return ch.isLetterOrNumber() ||
           ch == QLatin1Char('_') ||
           ch == QLatin1Char('+') ||
           ch == QLatin1Char('-');
}

bool isMentionChar(QChar ch) {
    return ch.isLetterOrNumber() ||
           ch == QLatin1Char('.') ||
           ch == QLatin1Char('_') ||
           ch == QLatin1Char('-') ||
           ch == QLatin1Char(':') ||
           ch == QLatin1Char('/');
}

bool isEmailLocalChar(QChar ch) {
    return ch.isLetterOrNumber() ||
           ch == QLatin1Char('.') ||
           ch == QLatin1Char('_') ||
           ch == QLatin1Char('%') ||
           ch == QLatin1Char('+') ||
           ch == QLatin1Char('-');
}

bool isEmailDomainChar(QChar ch) {
    return ch.isLetterOrNumber() ||
           ch == QLatin1Char('.') ||
           ch == QLatin1Char('-');
}

int matchEmailEnd(const QString &text, int start) {
    const int n = text.size();
    int i = start;
    while (i < n && isEmailLocalChar(text.at(i))) {
        ++i;
    }
    if (i == start || i >= n || text.at(i) != QLatin1Char('@')) {
        return -1;
    }
    const int atPos = i;
    ++i;
    bool hasDot = false;
    int domainStart = i;
    while (i < n && isEmailDomainChar(text.at(i))) {
        if (text.at(i) == QLatin1Char('.')) {
            hasDot = true;
        }
        ++i;
    }
    while (i > domainStart && text.at(i - 1) == QLatin1Char('.')) {
        --i;
    }
    if (i <= atPos + 1 || !hasDot) {
        return -1;
    }
    return i;
}

QString normalizeWordForLookup(const QString &word) {
    QString out = word.trimmed();
    // Normalize typographic right single quotation mark (`’`) to ASCII apostrophe (`'`)
    // so contractions like `don’t` and `it’s` match OS dictionaries cleanly.
    out.replace(QChar(0x2019), QLatin1Char('\''));
    return out;
}

bool isMonospaceFormat(const QTextCharFormat &fmt) {
    if (fmt.fontFixedPitch()) {
        return true;
    }
    const QStringList families = fmt.fontFamilies().toStringList();
    for (const QString &fam : families) {
        if (fam.compare(QLatin1String("monospace"), Qt::CaseInsensitive) == 0) {
            return true;
        }
    }
    return false;
}

bool isBlockPositionMonospace(const QTextBlock &block, int column) {
    if (!block.isValid()) {
        return false;
    }
    for (auto it = block.begin(); !it.atEnd(); ++it) {
        const QTextFragment frag = it.fragment();
        if (!frag.isValid()) {
            continue;
        }
        const int fragStart = frag.position() - block.position();
        const int fragEnd = fragStart + frag.length();
        if (column >= fragStart && column < fragEnd) {
            return isMonospaceFormat(frag.charFormat());
        }
    }
    return isMonospaceFormat(block.charFormat());
}

#if defined(Q_OS_UNIX) && !defined(Q_OS_MACOS)
// Dynamic Enchant 2 C ABI function pointer signatures (zero link-time dependency).
struct EnchantBrokerOpaque;
struct EnchantDictOpaque;
using EnchantDictDescribeFn = void (*)(const char *langTag,
                                       const char *providerName,
                                       const char *providerDesc,
                                       const char *providerFile,
                                       void *userData);
using EnchantBrokerInitFn = EnchantBrokerOpaque *(*)();
using EnchantBrokerFreeFn = void (*)(EnchantBrokerOpaque *);
using EnchantBrokerDictExistsFn = int (*)(EnchantBrokerOpaque *, const char *);
using EnchantBrokerRequestDictFn = EnchantDictOpaque *(*)(EnchantBrokerOpaque *, const char *);
using EnchantBrokerFreeDictFn = void (*)(EnchantBrokerOpaque *, EnchantDictOpaque *);
using EnchantBrokerListDictsFn = void (*)(EnchantBrokerOpaque *, EnchantDictDescribeFn, void *);
using EnchantDictCheckFn = int (*)(EnchantDictOpaque *, const char *, std::ptrdiff_t);
using EnchantDictSuggestFn = char **(*)(EnchantDictOpaque *, const char *, std::ptrdiff_t, std::size_t *);
using EnchantDictFreeStringListFn = void (*)(EnchantDictOpaque *, char **);
using EnchantDictAddFn = void (*)(EnchantDictOpaque *, const char *, std::ptrdiff_t);
using EnchantDictAddToSessionFn = void (*)(EnchantDictOpaque *, const char *, std::ptrdiff_t);

// Dynamic Hunspell 1.7 C ABI function pointer signatures (zero link-time dependency).
struct HunhandleOpaque;
using HunspellCreateFn = HunhandleOpaque *(*)(const char *, const char *);
using HunspellDestroyFn = void (*)(HunhandleOpaque *);
using HunspellSpellFn = int (*)(HunhandleOpaque *, const char *);
using HunspellSuggestFn = int (*)(HunhandleOpaque *, char ***, const char *);
using HunspellFreeListFn = void (*)(HunhandleOpaque *, char ***, int);
using HunspellAddFn = int (*)(HunhandleOpaque *, const char *);
using HunspellGetDicEncodingFn = char *(*)(HunhandleOpaque *);

void collectFirstEnchantDict(const char *langTag,
                             const char * /*providerName*/,
                             const char * /*providerDesc*/,
                             const char * /*providerFile*/,
                             void *userData) {
    auto *out = static_cast<QString *>(userData);
    if (out && out->isEmpty() && langTag && langTag[0] != '\0') {
        *out = QString::fromUtf8(langTag);
    }
}

QStringList candidateLocaleTags() {
    QStringList tags;
    auto pushUnique = [&tags](const QString &t) {
        if (!t.isEmpty() && t != QLatin1String("C") && t != QLatin1String("POSIX") && !tags.contains(t)) {
            tags.append(t);
        }
    };
    const QLocale sys = QLocale::system();
    const QString sysName = sys.name(); // e.g. "en_US"
    pushUnique(sysName);
    const int sep = sysName.indexOf(QLatin1Char('_'));
    if (sep > 0) {
        pushUnique(sysName.left(sep));
    }
    pushUnique(QStringLiteral("en_US"));
    pushUnique(QStringLiteral("en_GB"));
    pushUnique(QStringLiteral("en"));
    return tags;
}

bool findHunspellDictPair(const QStringList &tags, QString &affOut, QString &dicOut, QString &langOut) {
    const QStringList searchDirs = {
        QStringLiteral("/usr/share/hunspell"),
        QStringLiteral("/usr/share/myspell/dicts"),
        QStringLiteral("/usr/share/myspell"),
        QStringLiteral("/app/share/hunspell"),
        QStringLiteral("/app/share/myspell/dicts"),
    };

    for (const QString &tag : tags) {
        for (const QString &dirPath : searchDirs) {
            const QString aff = dirPath + QLatin1Char('/') + tag + QStringLiteral(".aff");
            const QString dic = dirPath + QLatin1Char('/') + tag + QStringLiteral(".dic");
            if (QFileInfo::exists(aff) && QFileInfo::exists(dic)) {
                affOut = aff;
                dicOut = dic;
                langOut = tag;
                return true;
            }
        }
    }

    // Fallback: pick the first valid .aff/.dic pair in any search directory.
    for (const QString &dirPath : searchDirs) {
        QDir dir(dirPath);
        if (!dir.exists()) {
            continue;
        }
        const QStringList dics = dir.entryList({QStringLiteral("*.dic")}, QDir::Files, QDir::Name);
        for (const QString &dicName : dics) {
            const QString base = dicName.chopped(4);
            const QString aff = dir.filePath(base + QStringLiteral(".aff"));
            const QString dic = dir.filePath(dicName);
            if (QFileInfo::exists(aff) && QFileInfo::exists(dic)) {
                affOut = aff;
                dicOut = dic;
                langOut = base;
                return true;
            }
        }
    }
    return false;
}

QString hunspellUserDictPath() {
    const QString base = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
    if (base.isEmpty()) {
        return {};
    }
    return base + QStringLiteral("/spellcheck-user-words.txt");
}
#endif

} // namespace

QVector<SpellWordToken> tokenizeProseBlock(const QString &blockText,
                                           bool inFencedCodeBlock,
                                           bool *outInFencedCodeBlock) {
    QVector<SpellWordToken> tokens;
    const QString trimmed = blockText.trimmed();
    if (trimmed.startsWith(QLatin1String("```")) || trimmed.startsWith(QLatin1String("~~~"))) {
        if (outInFencedCodeBlock) {
            *outInFencedCodeBlock = !inFencedCodeBlock;
        }
        return tokens;
    }
    if (outInFencedCodeBlock) {
        *outInFencedCodeBlock = inFencedCodeBlock;
    }
    if (inFencedCodeBlock || blockText.isEmpty()) {
        return tokens;
    }

    const int n = blockText.size();
    int i = 0;
    while (i < n) {
        const QChar ch = blockText.at(i);

        // 1. Inline code spans (`...` or ``...``)
        if (ch == QLatin1Char('`')) {
            int ticks = 0;
            while (i + ticks < n && blockText.at(i + ticks) == QLatin1Char('`')) {
                ++ticks;
            }
            const QString delim(ticks, QLatin1Char('`'));
            const int closePos = blockText.indexOf(delim, i + ticks);
            if (closePos >= 0) {
                i = closePos + ticks;
            } else {
                i += ticks;
            }
            continue;
        }

        // 2. URLs (http://, https://, ftp://, mailto:, www.)
        if (isBoundaryBefore(blockText, i) &&
            (startsWithCaseInsensitive(blockText, i, QLatin1StringView("https://")) ||
             startsWithCaseInsensitive(blockText, i, QLatin1StringView("http://")) ||
             startsWithCaseInsensitive(blockText, i, QLatin1StringView("ftp://")) ||
             startsWithCaseInsensitive(blockText, i, QLatin1StringView("mailto:")) ||
             startsWithCaseInsensitive(blockText, i, QLatin1StringView("www.")))) {
            while (i < n && !isUrlEndChar(blockText.at(i))) {
                ++i;
            }
            continue;
        }

        // 3. @mentions and Matrix room/alias IDs (!room:server, #alias:server)
        if ((ch == QLatin1Char('@') || ch == QLatin1Char('!') || ch == QLatin1Char('#')) &&
            isBoundaryBefore(blockText, i) &&
            i + 1 < n && (blockText.at(i + 1).isLetterOrNumber() || blockText.at(i + 1) == QLatin1Char('_'))) {
            int j = i + 1;
            bool hasColon = false;
            while (j < n && isMentionChar(blockText.at(j))) {
                if (blockText.at(j) == QLatin1Char(':')) {
                    hasColon = true;
                }
                ++j;
            }
            if (ch == QLatin1Char('@') || hasColon) {
                i = j;
                continue;
            }
        }

        // 4. Emoji :shortcodes:
        if (ch == QLatin1Char(':') && i + 2 < n && isShortcodeChar(blockText.at(i + 1))) {
            int j = i + 1;
            while (j < n && isShortcodeChar(blockText.at(j))) {
                ++j;
            }
            if (j < n && blockText.at(j) == QLatin1Char(':') && j > i + 1) {
                i = j + 1;
                continue;
            }
        }

        // 5. Email addresses
        if (isBoundaryBefore(blockText, i) && isEmailLocalChar(ch)) {
            const int emailEnd = matchEmailEnd(blockText, i);
            if (emailEnd > i) {
                i = emailEnd;
                continue;
            }
        }

        // 6. Prose words (Unicode letters + internal apostrophes; skip digits/underscores/single-char)
        if (ch.isLetterOrNumber() || ch == QLatin1Char('_')) {
            const int start = i;
            bool hasDigit = ch.isDigit();
            bool hasUnderscore = (ch == QLatin1Char('_'));
            ++i;
            while (i < n) {
                const QChar cur = blockText.at(i);
                if (cur.isLetter()) {
                    ++i;
                } else if (cur.isDigit()) {
                    hasDigit = true;
                    ++i;
                } else if (cur == QLatin1Char('_')) {
                    hasUnderscore = true;
                    ++i;
                } else if (isApostrophe(cur) && i + 1 < n && blockText.at(i + 1).isLetter()) {
                    ++i;
                } else {
                    break;
                }
            }

            if (!hasDigit && !hasUnderscore) {
                int tokStart = start;
                int tokEnd = i;
                while (tokStart < tokEnd && isApostrophe(blockText.at(tokStart))) {
                    ++tokStart;
                }
                while (tokEnd > tokStart && isApostrophe(blockText.at(tokEnd - 1))) {
                    --tokEnd;
                }
                const int tokLen = tokEnd - tokStart;
                if (tokLen >= 2) {
                    tokens.append(SpellWordToken{
                        tokStart,
                        tokLen,
                        blockText.mid(tokStart, tokLen),
                    });
                }
            }
            continue;
        }

        ++i;
    }

    return tokens;
}

struct SpellCheckEngine::Impl {
    enum class ActiveKind {
        None,
        Enchant,
        Hunspell,
        Windows,
    };

    ActiveKind kind = ActiveKind::None;
    QString language;

#if defined(Q_OS_UNIX) && !defined(Q_OS_MACOS)
    QLibrary enchantLibrary;
    QLibrary hunspellLibrary;

    // Enchant 2 handles & symbols
    EnchantBrokerOpaque *enchantBroker = nullptr;
    EnchantDictOpaque *enchantDict = nullptr;
    EnchantBrokerInitFn enchantBrokerInit = nullptr;
    EnchantBrokerFreeFn enchantBrokerFree = nullptr;
    EnchantBrokerDictExistsFn enchantBrokerDictExists = nullptr;
    EnchantBrokerRequestDictFn enchantBrokerRequestDict = nullptr;
    EnchantBrokerFreeDictFn enchantBrokerFreeDict = nullptr;
    EnchantBrokerListDictsFn enchantBrokerListDicts = nullptr;
    EnchantDictCheckFn enchantDictCheck = nullptr;
    EnchantDictSuggestFn enchantDictSuggest = nullptr;
    EnchantDictFreeStringListFn enchantDictFreeStringList = nullptr;
    EnchantDictAddFn enchantDictAdd = nullptr;
    EnchantDictAddToSessionFn enchantDictAddToSession = nullptr;

    // Hunspell 1.7 handles & symbols
    HunhandleOpaque *hunspellHandle = nullptr;
    bool hunspellUtf8 = true;
    HunspellCreateFn hunspellCreate = nullptr;
    HunspellDestroyFn hunspellDestroy = nullptr;
    HunspellSpellFn hunspellSpell = nullptr;
    HunspellSuggestFn hunspellSuggest = nullptr;
    HunspellFreeListFn hunspellFreeList = nullptr;
    HunspellAddFn hunspellAdd = nullptr;
    HunspellGetDicEncodingFn hunspellGetDicEncoding = nullptr;

    bool initEnchant() {
        const QStringList libNames = {
            QStringLiteral("enchant-2"),
            QStringLiteral("libenchant-2.so.2"),
            QStringLiteral("libenchant-2.so"),
        };
        bool loaded = false;
        for (const QString &name : libNames) {
            enchantLibrary.setFileName(name);
            if (enchantLibrary.load()) {
                loaded = true;
                break;
            }
        }
        if (!loaded) {
            return false;
        }

        enchantBrokerInit = reinterpret_cast<EnchantBrokerInitFn>(enchantLibrary.resolve("enchant_broker_init"));
        enchantBrokerFree = reinterpret_cast<EnchantBrokerFreeFn>(enchantLibrary.resolve("enchant_broker_free"));
        enchantBrokerDictExists = reinterpret_cast<EnchantBrokerDictExistsFn>(enchantLibrary.resolve("enchant_broker_dict_exists"));
        enchantBrokerRequestDict = reinterpret_cast<EnchantBrokerRequestDictFn>(enchantLibrary.resolve("enchant_broker_request_dict"));
        enchantBrokerFreeDict = reinterpret_cast<EnchantBrokerFreeDictFn>(enchantLibrary.resolve("enchant_broker_free_dict"));
        enchantBrokerListDicts = reinterpret_cast<EnchantBrokerListDictsFn>(enchantLibrary.resolve("enchant_broker_list_dicts"));
        enchantDictCheck = reinterpret_cast<EnchantDictCheckFn>(enchantLibrary.resolve("enchant_dict_check"));
        enchantDictSuggest = reinterpret_cast<EnchantDictSuggestFn>(enchantLibrary.resolve("enchant_dict_suggest"));
        enchantDictFreeStringList = reinterpret_cast<EnchantDictFreeStringListFn>(enchantLibrary.resolve("enchant_dict_free_string_list"));
        enchantDictAdd = reinterpret_cast<EnchantDictAddFn>(enchantLibrary.resolve("enchant_dict_add"));
        enchantDictAddToSession = reinterpret_cast<EnchantDictAddToSessionFn>(enchantLibrary.resolve("enchant_dict_add_to_session"));

        if (!enchantBrokerInit || !enchantBrokerFree || !enchantBrokerDictExists ||
            !enchantBrokerRequestDict || !enchantBrokerFreeDict ||
            !enchantDictCheck || !enchantDictSuggest || !enchantDictFreeStringList) {
            return false;
        }

        enchantBroker = enchantBrokerInit();
        if (!enchantBroker) {
            return false;
        }

        QString selectedTag;
        for (const QString &tag : candidateLocaleTags()) {
            const QByteArray tagUtf8 = tag.toUtf8();
            if (enchantBrokerDictExists(enchantBroker, tagUtf8.constData()) != 0) {
                enchantDict = enchantBrokerRequestDict(enchantBroker, tagUtf8.constData());
                if (enchantDict) {
                    selectedTag = tag;
                    break;
                }
            }
        }
        if (!enchantDict && enchantBrokerListDicts) {
            QString firstAvailable;
            enchantBrokerListDicts(enchantBroker, &collectFirstEnchantDict, &firstAvailable);
            if (!firstAvailable.isEmpty()) {
                const QByteArray tagUtf8 = firstAvailable.toUtf8();
                enchantDict = enchantBrokerRequestDict(enchantBroker, tagUtf8.constData());
                if (enchantDict) {
                    selectedTag = firstAvailable;
                }
            }
        }

        if (!enchantDict) {
            enchantBrokerFree(enchantBroker);
            enchantBroker = nullptr;
            return false;
        }

        language = selectedTag;
        kind = ActiveKind::Enchant;
        return true;
    }

    bool initHunspell() {
        QString affPath;
        QString dicPath;
        QString langTag;
        if (!findHunspellDictPair(candidateLocaleTags(), affPath, dicPath, langTag)) {
            return false;
        }

        const QStringList libNames = {
            QStringLiteral("hunspell-1.7"),
            QStringLiteral("libhunspell-1.7.so.0"),
            QStringLiteral("libhunspell-1.7.so"),
            QStringLiteral("hunspell"),
        };
        bool loaded = false;
        for (const QString &name : libNames) {
            hunspellLibrary.setFileName(name);
            if (hunspellLibrary.load()) {
                loaded = true;
                break;
            }
        }
        if (!loaded) {
            return false;
        }

        hunspellCreate = reinterpret_cast<HunspellCreateFn>(hunspellLibrary.resolve("Hunspell_create"));
        hunspellDestroy = reinterpret_cast<HunspellDestroyFn>(hunspellLibrary.resolve("Hunspell_destroy"));
        hunspellSpell = reinterpret_cast<HunspellSpellFn>(hunspellLibrary.resolve("Hunspell_spell"));
        hunspellSuggest = reinterpret_cast<HunspellSuggestFn>(hunspellLibrary.resolve("Hunspell_suggest"));
        hunspellFreeList = reinterpret_cast<HunspellFreeListFn>(hunspellLibrary.resolve("Hunspell_free_list"));
        hunspellAdd = reinterpret_cast<HunspellAddFn>(hunspellLibrary.resolve("Hunspell_add"));
        hunspellGetDicEncoding = reinterpret_cast<HunspellGetDicEncodingFn>(hunspellLibrary.resolve("Hunspell_get_dic_encoding"));

        if (!hunspellCreate || !hunspellDestroy || !hunspellSpell ||
            !hunspellSuggest || !hunspellFreeList) {
            return false;
        }

        const QByteArray affBytes = QFile::encodeName(affPath);
        const QByteArray dicBytes = QFile::encodeName(dicPath);
        hunspellHandle = hunspellCreate(affBytes.constData(), dicBytes.constData());
        if (!hunspellHandle) {
            return false;
        }

        if (hunspellGetDicEncoding) {
            const char *enc = hunspellGetDicEncoding(hunspellHandle);
            if (enc) {
                const QString encStr = QString::fromLatin1(enc).trimmed().toUpper();
                hunspellUtf8 = encStr.contains(QLatin1String("UTF-8")) || encStr.contains(QLatin1String("UTF8"));
            }
        }

        // Hydrate any previously saved personal Hunspell words.
        const QString userPath = hunspellUserDictPath();
        if (!userPath.isEmpty() && hunspellAdd) {
            QFile f(userPath);
            if (f.open(QIODevice::ReadOnly | QIODevice::Text)) {
                QTextStream in(&f);
                while (!in.atEnd()) {
                    const QString w = in.readLine().trimmed();
                    if (!w.isEmpty()) {
                        const QByteArray encoded = hunspellUtf8 ? w.toUtf8() : w.toLatin1();
                        hunspellAdd(hunspellHandle, encoded.constData());
                    }
                }
            }
        }

        language = langTag;
        kind = ActiveKind::Hunspell;
        return true;
    }
#elif defined(Q_OS_WIN)
    bool comInitialized = false;
    ISpellCheckerFactory *factory = nullptr;
    ISpellChecker *checker = nullptr;

    bool initWindows() {
        const HRESULT comHr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
        if (SUCCEEDED(comHr)) {
            comInitialized = true;
        } else if (comHr != RPC_E_CHANGED_MODE) {
            return false;
        }

        HRESULT hr = CoCreateInstance(__uuidof(SpellCheckerFactory),
                                      nullptr,
                                      CLSCTX_INPROC_SERVER,
                                      IID_PPV_ARGS(&factory));
        if (FAILED(hr) || !factory) {
            release();
            return false;
        }

        QStringList tags;
        const QString sysBcp47 = QLocale::system().bcp47Name();
        if (!sysBcp47.isEmpty()) {
            tags.append(sysBcp47);
        }
        if (!tags.contains(QStringLiteral("en-US"))) {
            tags.append(QStringLiteral("en-US"));
        }
        if (!tags.contains(QStringLiteral("en-GB"))) {
            tags.append(QStringLiteral("en-GB"));
        }

        for (const QString &tag : tags) {
            const std::wstring wtag = tag.toStdWString();
            BOOL supported = FALSE;
            if (SUCCEEDED(factory->IsSupported(wtag.c_str(), &supported)) && supported) {
                if (SUCCEEDED(factory->CreateSpellChecker(wtag.c_str(), &checker)) && checker) {
                    language = tag;
                    kind = ActiveKind::Windows;
                    return true;
                }
            }
        }

        // Fallback: first supported Windows language pack.
        IEnumString *langs = nullptr;
        if (SUCCEEDED(factory->get_SupportedLanguages(&langs)) && langs) {
            LPWSTR langName = nullptr;
            if (langs->Next(1, &langName, nullptr) == S_OK && langName) {
                if (SUCCEEDED(factory->CreateSpellChecker(langName, &checker)) && checker) {
                    language = QString::fromWCharArray(langName);
                    kind = ActiveKind::Windows;
                }
                CoTaskMemFree(langName);
            }
            langs->Release();
        }

        if (!checker) {
            release();
            return false;
        }
        return true;
    }
#endif

    void release() {
#if defined(Q_OS_UNIX) && !defined(Q_OS_MACOS)
        if (enchantDict && enchantBroker && enchantBrokerFreeDict) {
            enchantBrokerFreeDict(enchantBroker, enchantDict);
        }
        enchantDict = nullptr;
        if (enchantBroker && enchantBrokerFree) {
            enchantBrokerFree(enchantBroker);
        }
        enchantBroker = nullptr;

        if (hunspellHandle && hunspellDestroy) {
            hunspellDestroy(hunspellHandle);
        }
        hunspellHandle = nullptr;
        // Intentionally skip QLibrary::unload() (dlclose) on teardown so process exit
        // never races GLib / provider exit handlers registered by libenchant-2.
#elif defined(Q_OS_WIN)
        if (checker) {
            checker->Release();
            checker = nullptr;
        }
        if (factory) {
            factory->Release();
            factory = nullptr;
        }
        if (comInitialized) {
            CoUninitialize();
            comInitialized = false;
        }
#endif
        kind = ActiveKind::None;
        language.clear();
    }

    ~Impl() {
        release();
    }
};

SpellCheckEngine::SpellCheckEngine(BackendMode mode, QObject *parent)
    : QObject(parent), m_impl(std::make_unique<Impl>()) {
    if (mode == BackendMode::Disabled) {
        return;
    }

#if defined(Q_OS_UNIX) && !defined(Q_OS_MACOS)
    if (mode == BackendMode::EnchantOnly) {
        m_impl->initEnchant();
    } else if (mode == BackendMode::HunspellOnly) {
        m_impl->initHunspell();
    } else {
        if (!m_impl->initEnchant()) {
            m_impl->initHunspell();
        }
    }
#elif defined(Q_OS_WIN)
    if (mode == BackendMode::Auto) {
        m_impl->initWindows();
    }
#endif
}

SpellCheckEngine::~SpellCheckEngine() {
    shutdown();
}

SpellCheckEngine *SpellCheckEngine::shared() {
    static SpellCheckEngine instance(BackendMode::Auto);
    static bool hookInstalled = false;
    if (!hookInstalled) {
        if (QCoreApplication *app = QCoreApplication::instance()) {
            hookInstalled = true;
            QObject::connect(app, &QCoreApplication::aboutToQuit,
                             &instance, &SpellCheckEngine::shutdown);
        }
    }
    return &instance;
}

void SpellCheckEngine::shutdown() {
    QMutexLocker locker(&m_mutex);
    if (m_impl) {
        m_impl->release();
    }
    m_sessionWords.clear();
}

bool SpellCheckEngine::isAvailable() const {
    QMutexLocker locker(&m_mutex);
    return m_impl && m_impl->kind != Impl::ActiveKind::None;
}

QString SpellCheckEngine::backendName() const {
    QMutexLocker locker(&m_mutex);
    if (!m_impl) {
        return QStringLiteral("none");
    }
    switch (m_impl->kind) {
    case Impl::ActiveKind::Enchant:
        return QStringLiteral("enchant");
    case Impl::ActiveKind::Hunspell:
        return QStringLiteral("hunspell");
    case Impl::ActiveKind::Windows:
        return QStringLiteral("windows");
    case Impl::ActiveKind::None:
        return QStringLiteral("none");
    }
    return QStringLiteral("none");
}

QString SpellCheckEngine::language() const {
    QMutexLocker locker(&m_mutex);
    return m_impl ? m_impl->language : QString();
}

bool SpellCheckEngine::isWordCorrect(const QString &word) const {
    const QString normalized = normalizeWordForLookup(word);
    if (normalized.size() < 2) {
        return true;
    }

    QMutexLocker locker(&m_mutex);
    if (!m_impl || m_impl->kind == Impl::ActiveKind::None) {
        return true;
    }
    if (m_sessionWords.contains(normalized.toLower())) {
        return true;
    }

#if defined(Q_OS_UNIX) && !defined(Q_OS_MACOS)
    if (m_impl->kind == Impl::ActiveKind::Enchant && m_impl->enchantDict && m_impl->enchantDictCheck) {
        const QByteArray utf8 = normalized.toUtf8();
        const int rc = m_impl->enchantDictCheck(m_impl->enchantDict,
                                                utf8.constData(),
                                                static_cast<std::ptrdiff_t>(utf8.size()));
        // Enchant: 0 == correct, > 0 == misspelled, < 0 == error (fail-open as correct).
        return rc <= 0;
    }
    if (m_impl->kind == Impl::ActiveKind::Hunspell && m_impl->hunspellHandle && m_impl->hunspellSpell) {
        const QByteArray encoded = m_impl->hunspellUtf8 ? normalized.toUtf8() : normalized.toLatin1();
        return m_impl->hunspellSpell(m_impl->hunspellHandle, encoded.constData()) != 0;
    }
#elif defined(Q_OS_WIN)
    if (m_impl->kind == Impl::ActiveKind::Windows && m_impl->checker) {
        const std::wstring wide = normalized.toStdWString();
        IEnumSpellingError *errors = nullptr;
        if (FAILED(m_impl->checker->Check(wide.c_str(), &errors)) || !errors) {
            return true;
        }
        ISpellingError *err = nullptr;
        const bool misspelled = (errors->Next(&err) == S_OK && err != nullptr);
        if (err) {
            err->Release();
        }
        errors->Release();
        return !misspelled;
    }
#endif
    return true;
}

QStringList SpellCheckEngine::suggestions(const QString &word, int maxCount) const {
    QStringList out;
    const QString normalized = normalizeWordForLookup(word);
    if (normalized.size() < 2 || maxCount <= 0) {
        return out;
    }

    QMutexLocker locker(&m_mutex);
    if (!m_impl || m_impl->kind == Impl::ActiveKind::None) {
        return out;
    }

#if defined(Q_OS_UNIX) && !defined(Q_OS_MACOS)
    if (m_impl->kind == Impl::ActiveKind::Enchant &&
        m_impl->enchantDict && m_impl->enchantDictSuggest && m_impl->enchantDictFreeStringList) {
        const QByteArray utf8 = normalized.toUtf8();
        std::size_t count = 0;
        char **list = m_impl->enchantDictSuggest(m_impl->enchantDict,
                                                 utf8.constData(),
                                                 static_cast<std::ptrdiff_t>(utf8.size()),
                                                 &count);
        if (list) {
            const int take = qMin(maxCount, static_cast<int>(count));
            out.reserve(take);
            for (int idx = 0; idx < take; ++idx) {
                if (list[idx]) {
                    const QString item = QString::fromUtf8(list[idx]);
                    if (!item.isEmpty() && !out.contains(item)) {
                        out.append(item);
                    }
                }
            }
            m_impl->enchantDictFreeStringList(m_impl->enchantDict, list);
        }
    } else if (m_impl->kind == Impl::ActiveKind::Hunspell &&
               m_impl->hunspellHandle && m_impl->hunspellSuggest && m_impl->hunspellFreeList) {
        const QByteArray encoded = m_impl->hunspellUtf8 ? normalized.toUtf8() : normalized.toLatin1();
        char **list = nullptr;
        const int count = m_impl->hunspellSuggest(m_impl->hunspellHandle, &list, encoded.constData());
        if (list && count > 0) {
            const int take = qMin(maxCount, count);
            out.reserve(take);
            for (int idx = 0; idx < take; ++idx) {
                if (list[idx]) {
                    const QString item = m_impl->hunspellUtf8
                        ? QString::fromUtf8(list[idx])
                        : QString::fromLatin1(list[idx]);
                    if (!item.isEmpty() && !out.contains(item)) {
                        out.append(item);
                    }
                }
            }
            m_impl->hunspellFreeList(m_impl->hunspellHandle, &list, count);
        }
    }
#elif defined(Q_OS_WIN)
    if (m_impl->kind == Impl::ActiveKind::Windows && m_impl->checker) {
        const std::wstring wide = normalized.toStdWString();
        IEnumString *suggs = nullptr;
        if (SUCCEEDED(m_impl->checker->Suggest(wide.c_str(), &suggs)) && suggs) {
            LPWSTR item = nullptr;
            while (out.size() < maxCount && suggs->Next(1, &item, nullptr) == S_OK && item) {
                const QString text = QString::fromWCharArray(item);
                CoTaskMemFree(item);
                item = nullptr;
                if (!text.isEmpty() && !out.contains(text)) {
                    out.append(text);
                }
            }
            suggs->Release();
        }
    }
#endif
    return out;
}

bool SpellCheckEngine::addToDictionary(const QString &word, bool persist) {
    const QString normalized = normalizeWordForLookup(word);
    if (normalized.size() < 2) {
        return false;
    }

    bool changed = false;
    {
        QMutexLocker locker(&m_mutex);
        if (!m_impl || m_impl->kind == Impl::ActiveKind::None) {
            return false;
        }
        m_sessionWords.insert(normalized.toLower());
        changed = true;

#if defined(Q_OS_UNIX) && !defined(Q_OS_MACOS)
        if (m_impl->kind == Impl::ActiveKind::Enchant && m_impl->enchantDict) {
            const QByteArray utf8 = normalized.toUtf8();
            if (persist && m_impl->enchantDictAdd) {
                m_impl->enchantDictAdd(m_impl->enchantDict,
                                       utf8.constData(),
                                       static_cast<std::ptrdiff_t>(utf8.size()));
            } else if (m_impl->enchantDictAddToSession) {
                m_impl->enchantDictAddToSession(m_impl->enchantDict,
                                                utf8.constData(),
                                                static_cast<std::ptrdiff_t>(utf8.size()));
            }
        } else if (m_impl->kind == Impl::ActiveKind::Hunspell && m_impl->hunspellHandle) {
            if (m_impl->hunspellAdd) {
                const QByteArray encoded = m_impl->hunspellUtf8 ? normalized.toUtf8() : normalized.toLatin1();
                m_impl->hunspellAdd(m_impl->hunspellHandle, encoded.constData());
            }
            if (persist) {
                const QString userPath = hunspellUserDictPath();
                if (!userPath.isEmpty()) {
                    QDir().mkpath(QFileInfo(userPath).absolutePath());
                    QFile f(userPath);
                    if (f.open(QIODevice::Append | QIODevice::Text)) {
                        QTextStream out(&f);
                        out << normalized << '\n';
                    }
                }
            }
        }
#elif defined(Q_OS_WIN)
        if (m_impl->kind == Impl::ActiveKind::Windows && m_impl->checker) {
            const std::wstring wide = normalized.toStdWString();
            if (persist) {
                m_impl->checker->Add(wide.c_str());
            } else {
                m_impl->checker->Ignore(wide.c_str());
            }
        }
#else
        Q_UNUSED(persist);
#endif
    }

    if (changed) {
        emit dictionaryChanged();
    }
    return changed;
}

SpellCheckHighlighter::SpellCheckHighlighter(QTextDocument *document,
                                             SpellCheckEngine *engine,
                                             const QColor &underlineColor)
    : QSyntaxHighlighter(document),
      m_engine(engine ? engine : SpellCheckEngine::shared()),
      m_underlineColor(underlineColor) {}

void SpellCheckHighlighter::setEnabled(bool enabled) {
    if (m_enabled == enabled) {
        return;
    }
    m_enabled = enabled;
    rehighlight();
}

void SpellCheckHighlighter::setUnderlineColor(const QColor &color) {
    if (m_underlineColor == color) {
        return;
    }
    m_underlineColor = color;
    if (m_enabled) {
        rehighlight();
    }
}

bool SpellCheckHighlighter::isMonospaceAt(int column) const {
    return isBlockPositionMonospace(currentBlock(), column);
}

void SpellCheckHighlighter::highlightBlock(const QString &text) {
    const bool prevInFence = (previousBlockState() == kFenceBlockState);
    bool nextInFence = prevInFence;
    const QVector<SpellWordToken> tokens = tokenizeProseBlock(text, prevInFence, &nextInFence);
    setCurrentBlockState(nextInFence ? kFenceBlockState : 0);

    if (!m_enabled || !m_engine || !m_engine->isAvailable() || tokens.isEmpty()) {
        return;
    }

    QTextCharFormat errFmt;
    errFmt.setUnderlineStyle(QTextCharFormat::SpellCheckUnderline);
    errFmt.setUnderlineColor(m_underlineColor);

    for (const SpellWordToken &tok : tokens) {
        if (isMonospaceAt(tok.start)) {
            continue;
        }
        if (!m_engine->isWordCorrect(tok.word)) {
            setFormat(tok.start, tok.length, errFmt);
        }
    }
}

SpellCheckAttachment::SpellCheckAttachment(QObject *parent)
    : QObject(parent) {
    connect(SpellCheckEngine::shared(), &SpellCheckEngine::dictionaryChanged,
            this, &SpellCheckAttachment::rehighlight);
}

SpellCheckAttachment::~SpellCheckAttachment() {
    detachHighlighter();
}

void SpellCheckAttachment::setTextDocument(QQuickTextDocument *doc) {
    if (m_quickDoc.data() == doc) {
        return;
    }
    detachHighlighter();
    m_quickDoc = doc;
    attachHighlighter();
    emit textDocumentChanged();
}

void SpellCheckAttachment::setEnabled(bool enabled) {
    if (m_enabled == enabled) {
        return;
    }
    m_enabled = enabled;
    if (m_highlighter) {
        m_highlighter->setEnabled(enabled);
    }
    emit enabledChanged();
}

void SpellCheckAttachment::setUnderlineColor(const QColor &color) {
    if (m_underlineColor == color) {
        return;
    }
    m_underlineColor = color;
    if (m_highlighter) {
        m_highlighter->setUnderlineColor(color);
    }
    emit underlineColorChanged();
}

bool SpellCheckAttachment::available() const {
    return SpellCheckEngine::shared()->isAvailable();
}

QString SpellCheckAttachment::backendName() const {
    return SpellCheckEngine::shared()->backendName();
}

QString SpellCheckAttachment::language() const {
    return SpellCheckEngine::shared()->language();
}

void SpellCheckAttachment::detachHighlighter() {
    if (m_highlighter) {
        m_highlighter->setDocument(nullptr);
        delete m_highlighter.data();
        m_highlighter.clear();
    }
}

void SpellCheckAttachment::attachHighlighter() {
    if (!m_quickDoc) {
        return;
    }
    QTextDocument *doc = m_quickDoc->textDocument();
    if (!doc) {
        return;
    }
    auto *hl = new SpellCheckHighlighter(doc, SpellCheckEngine::shared(), m_underlineColor);
    hl->setEnabled(m_enabled);
    m_highlighter = hl;
}

QVariantMap SpellCheckAttachment::misspelledWordAt(int position) const {
    QVariantMap result;
    result.insert(QStringLiteral("valid"), false);

    SpellCheckEngine *eng = SpellCheckEngine::shared();
    if (!m_enabled || !eng->isAvailable() || !m_quickDoc || position < 0) {
        return result;
    }
    QTextDocument *doc = m_quickDoc->textDocument();
    if (!doc) {
        return result;
    }
    const QTextBlock block = doc->findBlock(position);
    if (!block.isValid()) {
        return result;
    }

    const bool prevInFence = block.previous().isValid() && (block.previous().userState() == kFenceBlockState);
    const QVector<SpellWordToken> tokens = tokenizeProseBlock(block.text(), prevInFence);
    const int column = position - block.position();

    for (const SpellWordToken &tok : tokens) {
        if (column >= tok.start && column <= tok.start + tok.length) {
            if (isBlockPositionMonospace(block, tok.start)) {
                return result;
            }
            if (!eng->isWordCorrect(tok.word)) {
                result.insert(QStringLiteral("valid"), true);
                result.insert(QStringLiteral("word"), tok.word);
                result.insert(QStringLiteral("start"), block.position() + tok.start);
                result.insert(QStringLiteral("end"), block.position() + tok.start + tok.length);
                result.insert(QStringLiteral("suggestions"), eng->suggestions(tok.word, 5));
            }
            return result;
        }
    }
    return result;
}

QStringList SpellCheckAttachment::suggestionsForWord(const QString &word, int maxCount) const {
    return SpellCheckEngine::shared()->suggestions(word, maxCount);
}

bool SpellCheckAttachment::addToDictionary(const QString &word, bool persist) {
    return SpellCheckEngine::shared()->addToDictionary(word, persist);
}

bool SpellCheckAttachment::replaceRange(int start, int end, const QString &replacement) {
    if (!m_quickDoc || start < 0 || end < start) {
        return false;
    }
    QTextDocument *doc = m_quickDoc->textDocument();
    if (!doc) {
        return false;
    }
    const int maxPos = qMax(0, doc->characterCount() - 1);
    const int clampedStart = qBound(0, start, maxPos);
    const int clampedEnd = qBound(clampedStart, end, maxPos);

    QTextCursor cursor(doc);
    cursor.beginEditBlock();
    cursor.setPosition(clampedStart);
    cursor.setPosition(clampedEnd, QTextCursor::KeepAnchor);
    cursor.insertText(replacement);
    cursor.endEditBlock();
    return true;
}

void SpellCheckAttachment::rehighlight() {
    if (m_highlighter) {
        m_highlighter->rehighlight();
    }
}

void registerSpellCheckQmlTypes() {
    qmlRegisterType<SpellCheckAttachment>("Alkemio.SpellCheck", 1, 0, "SpellCheckAttachment");
}

} // namespace alkemio::bridge
