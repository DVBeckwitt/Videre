#pragma once

#include "rules.h"

namespace videre::community {

inline constexpr int manifestLimit = 64 * 1024;
inline constexpr int snapshotLimit = 8 * 1024 * 1024;

struct Manifest {
    qint64 version = 0;
    QDateTime generatedAt;
    int size = 0;
    QByteArray hash;
    int blockIds = 0, blockHandles = 0, warnIds = 0, warnHandles = 0;
};

std::optional<Manifest> verifyManifest(const QByteArray &envelope, List list);
std::optional<Manifest> verifySignedManifest(const QByteArray &envelope, List list, const QString &keyId,
                                             const QByteArray &rawPublicKey);
std::optional<Snapshot> verifySnapshot(const QByteArray &bytes, List list, const Manifest &manifest,
                                       QDateTime checkedAt);

}
