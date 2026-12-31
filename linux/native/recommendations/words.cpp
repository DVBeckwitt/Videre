// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2025-2026 Flow | A-EDev
// Adapted from Flow Android Client (https://github.com/Flow-Tube/Flow).

#include "words.h"

#include "lexicon.h"
#include "ranking_p.h"

#include <QDir>
#include <QFile>
#include <QLocale>
#include <QRegularExpression>
#include <algorithm>
#include <libstemmer.h>
#include <unicode/ubrk.h>

static void registerWordResources() {
    Q_INIT_RESOURCE(videre_ranking_words);
}

namespace videre::ranking {
namespace {

QSet<QString> wordSet(QStringView text) {
    QSet<QString> result;
    for (const auto &key : text.split(u'|'))
        result.insert(key.toString());
    return result;
}

QHash<QString, QString> pairs(QStringView text) {
    QHash<QString, QString> result;
    for (const auto &row : text.split(u'|')) {
        const auto split = row.indexOf(u'=');
        result.insert(row.left(split).toString(), row.mid(split + 1).toString());
    }
    return result;
}

QSet<QString> resourceWords(const QString &name) {
    QFile data(":/videre/neuro/" + name);
    if (!data.open(QIODevice::ReadOnly))
        qFatal("Missing bundled recommendation word list: %s", qPrintable(name));
    QSet<QString> words;
    const auto rows = QString::fromUtf8(data.readAll()).split('\n', Qt::SkipEmptyParts);
    for (const auto &row : rows) {
        if (!row.startsWith('#'))
            words.insert(row.trimmed());
    }
    return words;
}

struct Lexicon {
    const QHash<QString, QString> lemma = pairs(lexicon::lemmas);
    const QHash<QString, QString> expression = pairs(lexicon::expressions);
    const QHash<QString, QString> format = pairs(lexicon::formats);
    const QSet<QString> baseStops = wordSet(lexicon::stopWords);
    const QSet<QString> compounds = wordSet(lexicon::compoundTerms);
    const QSet<QString> shortTopics = wordSet(u"ai|ml|2d|3d|4k|8k|f1|pc|tv|vr|ar|dj|ui|ux|ev|rc|uk|c#|f#");
    const QStringList elisions = QString::fromUtf16(lexicon::elisions).split('|');
    QSet<QString> unstemmed;
    QSet<QString> starts;
    QHash<QString, QSet<QString>> stops;
    QHash<QString, QStringList> languages;
    QHash<QChar, QChar> han;

    Lexicon() {
        registerWordResources();
        unstemmed = resourceWords("keys/unstemmed.txt");
        const auto table = resourceWords("fold/hant-hans.txt");
        for (const auto &row : table) {
            if (row.size() == 2)
                han.insert(row[0], row[1]);
        }
        const auto files = QDir(":/videre/neuro/stop").entryList({"*.txt"}, QDir::Files);
        for (const auto &file : files)
            stops.insert(file.section('.', 0, 0), resourceWords("stop/" + file) - unstemmed);
        const auto functions = pairs(lexicon::functionWords);
        for (auto it = functions.cbegin(); it != functions.cend(); ++it) {
            for (const auto &word : it.value().split(' '))
                languages[word].append(it.key());
        }
        for (auto it = expression.cbegin(); it != expression.cend(); ++it) {
            if (it.key().contains(' '))
                starts.insert(it.key().section(' ', 0, 0));
        }
    }

    QString detect(const QStringList &words) const {
        QHash<QString, int> votes;
        for (const auto &word : words) {
            if (word.isEmpty())
                continue;
            switch (word.front().script()) {
            case QChar::Script_Hiragana:
            case QChar::Script_Katakana: return "ja";
            case QChar::Script_Hangul: return "ko";
            case QChar::Script_Arabic: votes["ar"] += word.size(); break;
            case QChar::Script_Cyrillic: votes["ru"] += word.size(); break;
            case QChar::Script_Han: votes["zh"] += word.size(); break;
            default: break;
            }
            const auto match = languages.constFind(word);
            if (match != languages.cend()) {
                for (const auto &name : *match)
                    votes[name] += match->size() == 1 ? 2 : 1;
            }
        }
        QString best;
        int top = 0, second = 0;
        for (auto it = votes.cbegin(); it != votes.cend(); ++it) {
            if (it.value() > top) {
                best = it.key();
                second = top;
                top = it.value();
            } else {
                second = std::max(second, it.value());
            }
        }
        return top - second >= 2 ? best : QString{};
    }
};

const Lexicon &dictionary() {
    static const Lexicon words;
    return words;
}

QString normalize(QString text, bool simplify) {
    if (text.isEmpty())
        return text;
    if (std::all_of(text.cbegin(), text.cend(), [](QChar c) { return c.unicode() < 128; }))
        return text.toLower().replace('`', '\'');
    for (const auto mark : {u'’', u'‘', u'ʼ', u'`', u'´'})
        text.replace(mark, u'\'');
    text.replace(u'İ', u'i').remove(u'\ufe0f').remove(u'\u200d').replace(u'‐', u'-').replace(u'‑', u'-');
    text = text.normalized(QString::NormalizationForm_KC).toLower();
    text.replace(QStringLiteral("\u0e4d\u0e32"), QStringLiteral("\u0e33"));
    text.replace(QStringLiteral("\u0ecd\u0eb2"), QStringLiteral("\u0eb3"));
    if (simplify) {
        simplify = std::none_of(text.cbegin(), text.cend(), [](QChar c) {
            return c.script() == QChar::Script_Hiragana || c.script() == QChar::Script_Katakana;
        });
    }
    constexpr QStringView caps = u"ᴀʙᴄᴅᴇꜰɢʜɪᴊᴋʟᴍɴᴏᴘꞯʀꜱᴛᴜᴠᴡʏᴢ";
    constexpr QStringView plain = u"abcdefghijklmnopqrstuvwyz";
    for (auto &c : text) {
        if (c.unicode() < 128)
            continue;
        const auto index = caps.indexOf(c);
        if (index >= 0)
            c = plain[index];
        else if (simplify && c.script() == QChar::Script_Han)
            c = dictionary().han.value(c, c);
    }
    return text;
}

bool unspaced(QChar c) {
    if (c.unicode() < 0x0e00)
        return false;
    switch (c.script()) {
    case QChar::Script_Han:
    case QChar::Script_Hiragana:
    case QChar::Script_Katakana:
    case QChar::Script_Thai:
    case QChar::Script_Lao:
    case QChar::Script_Khmer:
    case QChar::Script_Myanmar: return true;
    default: return false;
    }
}

QStringList pieces(const QString &text) {
    QStringList result;
    if (std::any_of(text.cbegin(), text.cend(), unspaced)) {
        UErrorCode status = U_ZERO_ERROR;
        const auto data = reinterpret_cast<const UChar *>(text.utf16());
        std::unique_ptr<UBreakIterator, decltype(&ubrk_close)> iterator(
            ubrk_open(UBRK_WORD, "root", data, int(text.size()), &status), &ubrk_close);
        if (U_SUCCESS(status)) {
            int start = ubrk_first(iterator.get());
            for (int end = ubrk_next(iterator.get()); end != UBRK_DONE; end = ubrk_next(iterator.get())) {
                if (ubrk_getRuleStatus(iterator.get()) >= UBRK_WORD_NONE_LIMIT)
                    result.append(text.sliced(start, end - start));
                start = end;
            }
            return result;
        }
        qWarning("ICU word splitting failed: %s", u_errorName(status));
    }
    const auto specialized = [](QChar c) {
        return c == '-' || c == '.' || c == '\'' || c == '+' || c == '#' || c == '&' || c.isSurrogate();
    };
    if (std::none_of(text.cbegin(), text.cend(), specialized)) {
        qsizetype start = -1;
        for (qsizetype pos = 0; pos < text.size(); ++pos) {
            if (text[pos].isLetterOrNumber() || (start >= 0 && text[pos].isMark())) {
                if (start < 0)
                    start = pos;
            } else if (start >= 0) {
                result.append(text.sliced(start, pos - start));
                start = -1;
            }
        }
        if (start >= 0)
            result.append(text.sliced(start));
        return result;
    }
    static const QRegularExpression token(QStringLiteral(
        R"((?:node|vue|next|three)\.js|asp\.net|[cg]\+\+|[cf]#|[\p{L}\p{N}][\p{L}\p{M}\p{N}'-]*|&)"
    ));
    auto matches = token.globalMatch(text);
    while (matches.hasNext()) {
        const auto word = matches.next().captured();
        if (word.contains('-') && !dictionary().expression.contains(word)) {
            const auto parts = word.split('-', Qt::SkipEmptyParts);
            if (std::any_of(parts.begin(), parts.end(), [](const auto &part) { return part.size() <= 2; }))
                result.append(parts.join(""));
            else
                result.append(parts);
        } else {
            result.append(word);
        }
    }
    return result;
}

QString stem(sb_stemmer *stemmer, const QString &word) {
    const QByteArray bytes = word.toUtf8();
    const auto *raw = sb_stemmer_stem(stemmer, reinterpret_cast<const sb_symbol *>(bytes.constData()), int(bytes.size()));
    if (!raw)
        throw std::bad_alloc();
    return QString::fromUtf8(reinterpret_cast<const char *>(raw), sb_stemmer_length(stemmer));
}

}

struct Words::Stemmers {
    using Handle = std::unique_ptr<sb_stemmer, decltype(&sb_stemmer_delete)>;
    Handle latin{nullptr, &sb_stemmer_delete};
    Handle russian{nullptr, &sb_stemmer_delete};

    sb_stemmer *forWord(const QString &word, const QString &profile) {
        const bool cyrillic = word.front().script() == QChar::Script_Cyrillic;
        if (!cyrillic && word.front().script() != QChar::Script_Latin)
            return nullptr;
        auto &engine = cyrillic ? russian : latin;
        if (engine)
            return engine.get();
        static const auto latinLanguages = wordSet(u"en|es|pt|fr|de|it");
        static const auto otherCyrillic = wordSet(u"uk|be|bg|sr|mk|kk|ky|mn|tg");
        if (cyrillic && otherCyrillic.contains(profile))
            return nullptr;
        QString language = cyrillic ? "ru" : profile;
        if (!cyrillic && !latinLanguages.contains(language)) {
            if (QLocale(language).script() == QLocale::LatinScript)
                return nullptr;
            language = "en";
        }
        engine.reset(sb_stemmer_new(language.toLatin1().constData(), "UTF_8"));
        if (!engine)
            qFatal("Missing Snowball stemmer: %s", qPrintable(language));
        return engine.get();
    }
};

Words::Words(const QString &language)
    : profile_(language.isEmpty() ? QLocale().name() : language), stemmers_(std::make_unique<Stemmers>()) {
    profile_ = profile_.replace('_', '-').section('-', 0, 0).toLower();
    if (profile_ == "c")
        profile_ = "en";
}

Words::~Words() = default;

QString Words::key(const QString &word) {
    if (word.isEmpty())
        return {};
    const auto cached = keys_.constFind(word);
    if (cached != keys_.cend())
        return *cached;
    const auto &data = dictionary();
    auto result = data.lemma.value(word, word);
    if (!data.unstemmed.contains(result)
        && std::all_of(result.cbegin(), result.cend(), [](QChar c) { return c.isLetter(); })) {
        if (auto *engine = stemmers_->forWord(result, profile_)) {
            const auto shortForm = stem(engine, result);
            if (shortForm.size() >= 3 && !data.lemma.contains(shortForm) && stem(engine, shortForm) == shortForm)
                result = shortForm;
        }
    }
    keys_.insert(word, result);
    if (!forms_.contains(result))
        forms_.insert(result, word);
    return result;
}

Phrasing Words::parse(const QString &text) {
    Phrasing parsed;
    if (text.isEmpty())
        return parsed;
    const auto &data = dictionary();
    const auto tokens = pieces(normalize(text, profile_ != "ja"));
    const auto profileStops = data.stops.value(profile_);
    const auto localStops = data.stops.value(data.detect(tokens));
    QStringList chunk;
    const auto stop = [&] {
        if (!chunk.isEmpty()) {
            parsed.chunks.append(std::move(chunk));
            chunk.clear();
        }
    };
    for (qsizetype i = 0; i < tokens.size(); ++i) {
        auto word = tokens[i];
        if (data.starts.contains(word)) {
            for (qsizetype length = std::min<qsizetype>(3, tokens.size() - i); length > 1; --length) {
                const auto phrase = tokens.mid(i, length).join(' ');
                if (data.expression.contains(phrase)) {
                    word = phrase;
                    i += length - 1;
                    break;
                }
            }
        }
        const auto format = data.format.value(word);
        if (!format.isEmpty()) {
            parsed.formats.insert(format);
            stop();
            continue;
        }
        const auto expression = data.expression.value(word);
        if (expression.isEmpty()) {
            if (data.baseStops.contains(word) || profileStops.contains(word) || localStops.contains(word)) {
                stop();
                continue;
            }
            if (word.endsWith("'s"))
                word.chop(2);
            if (word.contains('\'')) {
                for (const auto &start : data.elisions) {
                    if (word.startsWith(start)) {
                        word.remove(0, start.size());
                        break;
                    }
                }
                word.remove('\'');
            }
            if (word.isEmpty() || word.size() > 40
                || (word.size() < 3 && !data.shortTopics.contains(word) && !unspaced(word.front()))
                || std::all_of(word.cbegin(), word.cend(), [](QChar c) { return c.isNumber(); })) {
                stop();
                continue;
            }
            word = key(word);
        } else {
            word = expression;
        }
        parsed.words.append(word);
        chunk.append(word);
    }
    stop();
    return parsed;
}

QStringList Phrasing::phrases() const {
    QStringList result;
    for (const auto &chunk : chunks) {
        for (qsizetype index = 0; index + 1 < chunk.size(); ++index) {
            auto phrase = chunk[index] + ' ' + chunk[index + 1];
            if (phrase.size() <= 40)
                result.append(phrase);
            if (index + 2 < chunk.size()) {
                phrase += ' ' + chunk[index + 2];
                if (phrase.size() <= 40)
                    result.append(phrase);
            }
        }
    }
    return result;
}

QString Words::display(const QString &key) const {
    auto words = key.split(' ');
    for (auto &word : words)
        word = forms_.value(word, word);
    return words.join(' ');
}

bool Words::compound(const QString &phrase) {
    return dictionary().compounds.contains(phrase);
}

double Words::pacing(const QString &title, bool isShort) {
    static const auto fast = QStringView(lexicon::highPacingWords).split(u'|');
    static const auto slow = QStringView(lexicon::lowPacingWords).split(u'|');
    const auto contains = [&](QStringView word) { return title.contains(word); };
    const auto high = std::count_if(fast.begin(), fast.end(), contains);
    const auto low = std::count_if(slow.begin(), slow.end(), contains);
    if (high > low)
        return std::min(0.95, 0.6 + high * 0.1);
    if (low > high)
        return std::max(0.05, 0.4 - low * 0.1);
    return isShort ? 0.85 : 0.5;
}

}
