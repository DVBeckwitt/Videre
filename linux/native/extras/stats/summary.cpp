// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#include "listening.h"

#include <QJsonArray>
#include <QSet>
#include <algorithm>
#include <limits>

namespace videre::listening {
namespace {

QString fold(const QString &label) {
    auto text = label.toCaseFolded().normalized(QString::NormalizationForm_D);
    return text.removeIf([](QChar c) { return c.category() == QChar::Mark_NonSpacing; });
}

void accumulate(qint64 &total, qint64 elapsed) {
    if (elapsed < 0)
        return;
    total = std::max<qint64>(0, total);
    total += std::min(elapsed, std::numeric_limits<qint64>::max() - total);
}

struct Chart {
    QHash<QString, Entry> groups;

    void add(const QString &key, const QString &title, const QString &subtitle, int index, qint64 elapsed) {
        auto &group = groups[key];
        if (!group.indices.isEmpty() && group.indices.last() == index)
            return;
        if (group.indices.isEmpty())
            group.key = key;
        if (group.title.isEmpty())
            group.title = title;
        if (group.subtitle.isEmpty())
            group.subtitle = subtitle;
        group.indices.append(index);
        accumulate(group.heardUs, elapsed);
    }

    QList<Entry> ranked() const {
        auto result = groups.values();
        std::sort(result.begin(), result.end(), [](const Entry &left, const Entry &right) {
            if (left.indices.size() != right.indices.size())
                return left.indices.size() > right.indices.size();
            const int title = left.title.compare(right.title, Qt::CaseInsensitive);
            if (title)
                return title < 0;
            const int artist = left.subtitle.compare(right.subtitle, Qt::CaseInsensitive);
            return artist ? artist < 0 : left.key < right.key;
        });
        return result;
    }
};

template<typename Add>
void creditArtists(const Event &event, Add add) {
    if (event.credits.isEmpty()) {
        if (!event.artist.isEmpty())
            add(event.artist, event.artistId);
    } else {
        for (const auto &credit : event.credits)
            add(credit.name, credit.id);
    }
}

bool matches(const Event &event, const QStringList &terms) {
    if (terms.isEmpty())
        return true;
    if (event.searchText.isNull()) {
        QString text = event.title + " " + event.artist + " " + event.album + " " + event.playlist;
        for (const auto &credit : event.credits)
            text += " " + credit.name;
        event.searchText = fold(text);
    }
    return std::all_of(terms.cbegin(), terms.cend(), [&](const auto &term) {
        return event.searchText.contains(term);
    });
}

QJsonArray highlights(const QList<Entry> &ranked) {
    QJsonArray rows;
    for (const auto &entry : ranked) {
        QJsonObject row{{"title", entry.title}, {"recordedPlays", entry.indices.size()}};
        if (!entry.subtitle.isEmpty())
            row.insert("subtitle", entry.subtitle);
        rows.append(row);
        if (rows.size() == 3)
            break;
    }
    return rows;
}

}

bool Summary::advanceNewest(qint64 additionalUs) {
    if (additionalUs <= 0 || timeline.isEmpty() || timeline.first() != 0)
        return false;
    accumulate(heardUs, additionalUs);
    for (auto *chart : {&songs, &artists, &albums, &playlists}) {
        for (auto &group : *chart) {
            if (group.indices.contains(0))
                accumulate(group.heardUs, additionalUs);
        }
    }
    return true;
}

Summary summarize(const History &history, const Filter &filter, const QMap<QString, int> &ratings,
                  qint64 nowMs) {
    Summary result;
    Chart songs, artists, albums, playlists;
    QHash<QString, QString> channelByName;
    QList<int> deviceArtists;
    const auto terms = fold(filter.search.simplified()).split(' ', Qt::SkipEmptyParts);
    const qint64 earliest = filter.days > 0 ? nowMs - dayMs * filter.days : 0;
    for (int i = 0; i < history.events.size(); ++i) {
        const auto &event = history.events.at(i);
        if ((filter.portableOnly && event.restricted()) ||
            event.startedMs > nowMs || event.startedMs < earliest ||
            (filter.first.isValid() && event.date < filter.first) ||
            (filter.last.isValid() && event.date > filter.last) ||
            (filter.origin != Origin::All && filter.origin != event.origin))
            continue;
        const int rating = ratings.value(event.trackId);
        if ((filter.minimumRating == 0 && rating) || rating < filter.minimumRating || !matches(event, terms))
            continue;
        result.timeline.append(i);
        if (event.legacy)
            continue;
        ++result.plays;
        if (event.restricted())
            ++result.restrictedPlays;
        ++result.calendar[event.date];
        if (event.heardUs >= 0) {
            ++result.measured;
            accumulate(result.heardUs, event.heardUs);
        }
        songs.add(event.trackId, event.title, event.artist, i, event.heardUs);
        if (event.origin == Origin::Device) {
            deviceArtists.append(i);
        } else {
            creditArtists(event, [&](const QString &name, const QString &id) {
                const auto normalized = fold(name);
                if (!id.isEmpty()) {
                    const auto found = channelByName.find(normalized);
                    if (found == channelByName.end())
                        channelByName.insert(normalized, id);
                    else if (*found != id)
                        found->clear();
                }
                artists.add(id.isEmpty() ? "name:" + normalized : id, name, {}, i, event.heardUs);
            });
        }
        if (!event.album.isEmpty() || !event.albumId.isEmpty()) {
            const auto key = event.albumId.isEmpty()
                ? "album:" + event.album.toCaseFolded() + QChar::Null + event.artist.toCaseFolded()
                : event.albumId;
            albums.add(key, event.album, event.artist, i, event.heardUs);
        }
        if (!event.playlistId.isEmpty())
            playlists.add(event.playlistId, event.playlist, {}, i, event.heardUs);
    }

    for (int i : std::as_const(deviceArtists)) {
        const auto &event = history.events.at(i);
        creditArtists(event, [&](const QString &name, const QString &id) {
            if (!name.compare("<unknown>", Qt::CaseInsensitive))
                return;
            const auto normalized = fold(name);
            const auto channel = id.isEmpty() ? channelByName.value(normalized) : id;
            artists.add(channel.isEmpty() ? "name:" + normalized : channel, name, {}, i, event.heardUs);
        });
    }
    result.songs = songs.ranked();
    result.artists = artists.ranked();
    result.albums = albums.ranked();
    result.playlists = playlists.ranked();
    return result;
}

QJsonObject recap(const Summary &summary, int year, int month) {
    if (summary.restrictedPlays || summary.calendar.isEmpty() || !QDate::isValid(year, month ? month : 1, 1))
        return {};
    const auto first = summary.calendar.firstKey();
    const auto last = summary.calendar.lastKey();
    if (first.year() != year || last.year() != year ||
        (month && (first.month() != month || last.month() != month)))
        return {};
    const QJsonObject coverage{{"basis", "recorded-events-only"},
                               {"firstRecordedDate", first.toString(Qt::ISODate)},
                               {"lastRecordedDate", last.toString(Qt::ISODate)}};
    QJsonObject report{{"format", "videre-music-recap"}, {"version", 1}, {"year", year},
                       {"coverage", coverage}, {"recordedPlays", summary.plays},
                       {"distinctSongs", summary.songs.size()}, {"topSongs", highlights(summary.songs)},
                       {"topArtists", highlights(summary.artists)}};
    if (month)
        report.insert("month", month);
    return report;
}

}
