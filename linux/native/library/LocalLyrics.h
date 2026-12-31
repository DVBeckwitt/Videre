#pragma once

#include "Track.h"

namespace videre::library {

struct LyricWord {
    qint64 startMs;
    int offset;
    int length;
};

struct LyricLine {
    qint64 startMs = -1;
    qint64 endMs = -1;
    QString text;
    QString voice;
    QString language;
    QStringList translations;
    QList<LyricWord> words;
};

struct LocalLyrics {
    QString source;
    QString text;
    QList<LyricLine> lines;
    QString error;
};

constexpr qsizetype maxLyricLength = 128 * 1024;
constexpr qint64 maxLyricTimeMs = 7 * 24 * 60 * 60 * 1000LL;

QString lyricTimestamp(qint64 milliseconds);
QString timedText(const QList<LyricLine> &lines);

QList<LyricLine> parseTimedLyrics(const QString &text, const QString &extension);
LocalLyrics localLyrics(const Track &track);

}
