#pragma once

#include "Track.h"
#include "core/models.h"

namespace videre::library {

MediaItem localItem(const Track &track);
bool matchesFile(const MediaItem &item, const QStringList &folders);
QString localId(const Track &track);

}
