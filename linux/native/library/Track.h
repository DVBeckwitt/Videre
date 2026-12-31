#pragma once

#include <QList>
#include <QString>
#include <QStringList>
#include <optional>

namespace videre::library {

struct FileRevision {
    quint64 device = 0;
    quint64 inode = 0;
    qint64 bytes = 0;
    qint64 modifiedNs = 0;
    qint64 changedNs = 0;
    bool operator==(const FileRevision &) const = default;
};

inline constexpr int maxPosition = 65535;

constexpr bool validPosition(int number, int total) {
    return number >= 0 && number <= maxPosition &&
           (total == 0 || (number > 0 && total >= number && total <= maxPosition));
}

struct Track {
    QString path;
    QString root;
    FileRevision revision;
    QString title;
    QString artist;
    QString album;
    QString albumArtist;
    QString genre;
    QString date;
    QString titleSort;
    QString artistSort;
    QString albumSort;
    QString albumArtistSort;
    QString releaseType;
    QString codec;
    int trackNumber = 0;
    int discNumber = 0;
    int trackTotal = 0;
    int discTotal = 0;
    int sampleRateHz = 0;
    int bitrateBps = 0;
    int channels = 0;
    qint64 durationMs = 0;
    std::optional<double> trackGainDb;
    std::optional<double> albumGainDb;
    std::optional<double> trackPeak;
    std::optional<double> albumPeak;
    bool embeddedArt = false;
    bool isExplicit = false;
    QString coverPath;
    qint64 cueStartUs = -1;
    qint64 cueEndUs = -1;
    QString cuePath;
    std::optional<FileRevision> cueRevision;
    bool isCue() const { return cueStartUs >= 0; }
    bool operator==(const Track &) const = default;
};

using Tracks = QList<Track>;

struct Playlist {
    QString name;
    QString path;
    QStringList members;
};

}
