#pragma once

#include "core/app.h"
#include "feeds.h"
#include <QSet>
#include <optional>

namespace videre::charts {

struct Seed {
    QString title;
    QString artist;
    QSet<QString> blockedArtists;
    QSet<QString> excludedRecordings;
};

std::optional<Seed> seedFor(App &app, const MediaItem &item);
QUrl lookupUrl(const Seed &seed);
QByteArray recommendationBody(const QString &recording);
QString exactRecording(const Seed &seed, const QByteArray &body);
Snapshot suggestions(const Seed &seed, const QString &recording, const QByteArray &body);
QList<Entry> outsideQueue(const QList<Entry> &songs, const Items &queue);
}
