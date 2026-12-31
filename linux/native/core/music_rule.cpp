#include "core/music_rule.h"

#include <QJsonArray>
#include <QRegularExpression>
#include <algorithm>
#include <utility>

namespace videre::mixes {
namespace {

const QStringList orders{"saved", "title", "artist", "album", "duration"};

bool cleanText(const QString &text, int maxLength) {
    return text.size() <= maxLength && text == text.trimmed() &&
           std::none_of(text.cbegin(), text.cend(), [](QChar ch) {
               return ch.category() == QChar::Other_Control;
           });
}

struct Match {
    qsizetype index;
    QString key;
    qint64 duration;
};

}

bool validName(const QString &name, int maxLength) {
    return !name.isEmpty() && cleanText(name, maxLength);
}

bool validFolder(const QString &folder) {
    if (folder.isEmpty())
        return true;
    if (folder.size() > 512)
        return false;
    const auto parts = folder.split('/');
    return std::all_of(parts.cbegin(), parts.cend(), [](const QString &part) {
        return validName(part) && part != "." && part != "..";
    });
}

QString folded(const QString &text) {
    const auto normalized = text.trimmed().toCaseFolded().normalized(QString::NormalizationForm_D);
    QString result;
    result.reserve(normalized.size());
    for (const auto ch : normalized) {
        if (ch.category() == QChar::Mark_NonSpacing)
            continue;
        switch (ch.unicode()) {
        case u'æ': result += "ae"; break;
        case u'œ': result += "oe"; break;
        case u'ß': result += "ss"; break;
        case u'ø': result += 'o'; break;
        case u'ł': result += 'l'; break;
        default: result += ch;
        }
    }
    return result;
}

bool Rule::valid() const {
    return validName(name) && cleanText(title, 120) && cleanText(artist, 120) && cleanText(album, 120) &&
           minimum >= -1 && maximum >= -1 && minimum <= maxRuleSeconds && maximum <= maxRuleSeconds &&
           (maximum < 0 || minimum <= maximum) && rating >= 0 && rating <= 5 && limit >= 0 &&
           limit <= maxSongs && order >= Order::Saved && order <= Order::Duration;
}

MediaItem Rule::toRow(const QString &id) const {
    MediaItem row;
    row.id = id;
    row.title = name;
    row.kind = Kind::Playlist;
    row.extra = {{"titleContains", title}, {"artistContains", artist}, {"albumContains", album},
                 {"sort", orders.value(int(order))}, {"descending", descending}};
    if (minimum >= 0)
        row.extra["minimumDurationSeconds"] = minimum;
    if (maximum >= 0)
        row.extra["maximumDurationSeconds"] = maximum;
    if (rating)
        row.extra["minimumRating"] = rating;
    if (limit)
        row.extra["limit"] = limit;
    return row;
}

std::optional<Rule> Rule::fromRow(const MediaItem &row) {
    static const QRegularExpression identifier(R"(\A[A-Za-z0-9_-]{1,128}\z)");
    if (row.kind != Kind::Playlist || !identifier.match(row.id).hasMatch())
        return std::nullopt;
    const auto &json = row.extra;
    Rule rule;
    rule.name = row.title;
    for (const auto key : {"titleContains", "artistContains", "albumContains", "sort"})
        if (json.contains(key) && !json.value(key).isString())
            return std::nullopt;
    for (const auto key : {"minimumDurationSeconds", "maximumDurationSeconds", "minimumRating", "limit"})
        if (json.contains(key) && json.value(key).toInt(-1) < 0)
            return std::nullopt;
    if ((json.contains("descending") && !json.value("descending").isBool()) ||
        !json.value("minimumRating").toInt(1) || !json.value("limit").toInt(1))
        return std::nullopt;
    rule.title = json.value("titleContains").toString();
    rule.artist = json.value("artistContains").toString();
    rule.album = json.value("albumContains").toString();
    rule.minimum = json.value("minimumDurationSeconds").toInt(-1);
    rule.maximum = json.value("maximumDurationSeconds").toInt(-1);
    rule.rating = json.value("minimumRating").toInt();
    rule.limit = json.value("limit").toInt();
    rule.order = Order(orders.indexOf(json.value("sort").toString("saved")));
    rule.descending = json.value("descending").toBool();
    return rule.valid() ? std::optional<Rule>(rule) : std::nullopt;
}

Items Rule::resolve(const Items &bookmarks, const QMap<QString, int> &ratings) const {
    if (!valid())
        return {};
    const auto titleFilter = folded(title);
    const auto artistFilter = folded(artist);
    const auto albumFilter = folded(album);
    QList<Match> matches;
    matches.reserve(bookmarks.size());
    for (qsizetype i = 0; i < bookmarks.size(); ++i) {
        const auto &item = bookmarks.at(i);
        if ((item.kind != Kind::Song && item.kind != Kind::LocalAudio) ||
            (rating && ratings.value(item.id) < rating))
            continue;
        const qint64 length = item.durationMs > 0 ? item.durationMs / 1000 : -1;
        if ((minimum >= 0 && length < minimum) ||
            (maximum >= 0 && (length < 0 || length > maximum)))
            continue;
        const auto text = titleFilter.isEmpty() && order != Order::Title ? QString()
            : item.title.trimmed() == item.id ? QString() : folded(item.title);
        if (!titleFilter.isEmpty() && !text.contains(titleFilter))
            continue;
        QString credit;
        if (!artistFilter.isEmpty() || order == Order::Artist) {
            QStringList artists;
            for (const auto &entry : item.extra.value("artistCredits").toArray()) {
                const auto artist = folded(entry.toObject().value("name").toString());
                if (!artist.isEmpty())
                    artists.append(artist);
            }
            if (artists.isEmpty())
                artists.append(folded(item.author));
            if (!artistFilter.isEmpty() && !artists.join(", ").contains(artistFilter))
                continue;
            credit = artists.first();
        }
        const auto record = albumFilter.isEmpty() && order != Order::Album ? QString() : folded(item.album);
        if (!albumFilter.isEmpty() && !record.contains(albumFilter))
            continue;
        const auto key = order == Order::Title ? text : order == Order::Artist ? credit : record;
        matches.append({i, key, length});
    }
    if (order == Order::Saved) {
        if (descending)
            std::reverse(matches.begin(), matches.end());
    } else {
        std::stable_sort(matches.begin(), matches.end(), [&](const Match &a, const Match &b) {
            const bool missingA = order == Order::Duration ? a.duration < 0 : a.key.isEmpty();
            const bool missingB = order == Order::Duration ? b.duration < 0 : b.key.isEmpty();
            if (missingA != missingB)
                return missingB;
            if (order == Order::Duration)
                return descending ? a.duration > b.duration : a.duration < b.duration;
            return descending ? a.key > b.key : a.key < b.key;
        });
    }
    Items result;
    const qsizetype count = limit ? qMin<qsizetype>(limit, matches.size()) : matches.size();
    result.reserve(count);
    for (qsizetype i = 0; i < count; ++i)
        result.append(bookmarks.at(matches.at(i).index));
    return result;
}

}
