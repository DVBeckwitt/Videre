#pragma once

#include "Track.h"

namespace videre::library {

inline constexpr qint64 maxVideoOffsetMs = 24 * 60 * 60 * 1000;

struct VideoPairing {
    QString path;
    FileRevision revision;
    qint64 offsetMs = 0;
    qint64 durationMs = 0;
    bool operator==(const VideoPairing &) const = default;
};

class VideoPairings {
public:
    explicit VideoPairings(const QString &profileDirectory);

    std::optional<VideoPairing> get(const QString &trackId, QString *error = nullptr) const;
    bool replace(const QString &trackId, const std::optional<VideoPairing> &expected,
                 const std::optional<VideoPairing> &updated, QString *error) const;
    bool move(const QString &previousId, const QString &newId, QString *error) const;

private:
    QString profileDirectory;
};

}
