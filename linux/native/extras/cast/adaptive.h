#pragma once

#include "relay.h"

namespace videre::cast {

std::optional<Media> adaptiveMedia(const Source &source, qint64 durationMs);

}
