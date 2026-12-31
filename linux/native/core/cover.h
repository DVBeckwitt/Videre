#pragma once

#include "core/models.h"
#include <QBuffer>
#include <QImageReader>

namespace videre {

inline constexpr int playlistCoverSide = 320;
inline constexpr int playlistCoverBytes = 128 * 1024;

inline QImage playlistCover(const MediaItem &item) {
    if (item.kind != Kind::Playlist || !item.id.startsWith("playlist:"))
        return {};
    const auto encoded = item.extra.value("cover").toString();
    if (encoded.isEmpty() || encoded.size() > ((playlistCoverBytes + 2) / 3) * 4)
        return {};
    auto bytes = QByteArray::fromBase64(encoded.toLatin1(), QByteArray::AbortOnBase64DecodingErrors);
    if (!bytes.startsWith("\xff\xd8") || bytes.size() > playlistCoverBytes)
        return {};
    QBuffer stream(&bytes);
    if (!stream.open(QIODevice::ReadOnly))
        return {};
    QImageReader reader(&stream, "jpeg");
    reader.setAutoDetectImageFormat(false);
    const auto size = reader.size();
    if (size.isEmpty() || size.width() > playlistCoverSide || size.height() > playlistCoverSide)
        return {};
    return reader.read();
}

}
