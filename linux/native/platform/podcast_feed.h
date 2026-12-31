#pragma once

#include "core/publisher.h"

#include <QByteArray>
#include <QDateTime>
#include <QList>
#include <QString>
#include <QUrl>
#include <algorithm>
#include <array>

namespace videre::podcasts {

constexpr int maxFeedBytes = 4 * 1024 * 1024;
constexpr int maxOpmlBytes = 1024 * 1024;
constexpr int maxEpisodes = 1000;
constexpr int maxSubscriptions = 1000;
constexpr std::array refreshIntervals{15, 30, 60, 180, 360, 720, 1440};
constexpr bool scheduled(int minutes) {
    return std::find(refreshIntervals.begin(), refreshIntervals.end(), minutes) != refreshIntervals.end();
}

struct Transcript {
    QUrl url;
    QString mime;
    QString language;
};

struct Episode {
    QString id;
    QString title;
    QString description;
    QUrl media;
    QString mime;
    QDateTime published;
    int seconds = 0;
    QList<Transcript> transcripts;
};

struct Subscription {
    QUrl url;
    QString title;
    QString author;
    QString description;
    QDateTime updated;
    int refreshMinutes = 60;
    QDateTime retryAfter;
    int refreshFailures = 0;
    bool downloadLatest = false;

    QDateTime nextRefreshAt() const {
        if (!scheduled(refreshMinutes) || !updated.isValid())
            return {};
        return retryAfter.isValid() ? retryAfter : updated.addSecs(refreshMinutes * 60);
    }

    bool due(const QDateTime &now) const {
        const auto next = nextRefreshAt();
        return next.isValid() && now >= next;
    }
};

struct Feed {
    Subscription show;
    QList<Episode> episodes;
    QString error;
};

struct Outlines {
    QList<Subscription> shows;
    int rejected = 0;
    QString error;
};

using videre::publisherUrl;
Feed parseFeed(const QByteArray &data, const QUrl &source, const QUrl &document);
Outlines parseOpml(const QByteArray &data);
QByteArray writeOpml(const QList<Subscription> &shows);
QString transcriptText(const QByteArray &data, const QString &mime);

}
