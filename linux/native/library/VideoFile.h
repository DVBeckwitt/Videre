#pragma once

#include "VideoPairings.h"
#include "core/models.h"

namespace videre::library {

std::optional<FileRevision> inspectVideo(const QString &path, QString *error = nullptr,
                                         qint64 *durationMs = nullptr);
std::optional<Source> openVideo(const VideoPairing &pairing, QString *error = nullptr);

}
