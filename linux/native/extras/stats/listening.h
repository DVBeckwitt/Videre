// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#pragma once

#include "core/models.h"

#include <QDate>
#include <QHash>
#include <QSet>
#include <optional>

namespace videre {

class Store;

namespace listening {

inline constexpr qint64 dayMs = 86'400'000;
inline const QString pausedKey = QStringLiteral("musicHistoryRecordingPaused");
inline const QString eventsBucket = QStringLiteral("musicListeningEvents");

enum class Origin { All, Catalog, Download, Device };

struct Credit {
    QString name;
    QString id;
};

struct Event {
    QString recordId;
    QString trackId;
    QString title;
    QString artist;
    QString artistId;
    QString album;
    QString albumId;
    QString playlist;
    QString playlistId;
    QList<Credit> credits;
    Origin origin;
    qint64 startedMs;
    qint64 heardUs;
    QDate date;
    bool legacy;
    bool authenticated = false;
    bool unlisted = false;
    bool restrictedMetadata = false;
    mutable QString searchText;
    bool restricted() const { return authenticated || unlisted || restrictedMetadata; }
};

struct Filter {
    QDate first;
    QDate last;
    int days = 0;
    int minimumRating = -1;
    Origin origin = Origin::All;
    QString search;
    bool portableOnly = false;
};

struct Entry {
    QString key;
    QString title;
    QString subtitle;
    QList<int> indices;
    qint64 heardUs = -1;
};

struct Summary {
    QList<int> timeline;
    QList<Entry> songs;
    QList<Entry> artists;
    QList<Entry> albums;
    QList<Entry> playlists;
    QMap<QDate, int> calendar;
    qint64 heardUs = -1;
    int measured = 0;
    int plays = 0;
    int restrictedPlays = 0;
    bool advanceNewest(qint64 additionalUs);
};

struct History {
    QList<Event> events;
    QHash<QString, MediaItem> playable;
    void addRecent(const MediaItem &item);
    void addStored(const MediaItem &record);
    void finish();
    std::optional<qint64> updateCheckpoint(const MediaItem &item);
    MediaItem itemFor(int index) const;

private:
    QHash<QPair<QString, qint64>, int> positions;
    QHash<QPair<QString, qint64>, MediaItem> priorSources;
    QSet<QString> archived;
};

bool record(Store &store, const MediaItem &item);
Summary summarize(const History &history, const Filter &filter, const QMap<QString, int> &ratings,
                  qint64 nowMs);
QJsonObject recap(const Summary &summary, int year, int month = 0);

}
}
