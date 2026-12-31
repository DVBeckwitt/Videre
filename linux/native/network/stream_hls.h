#pragma once

#include <QByteArray>
#include <functional>

namespace videre::hls {

enum class Part { None, Root, VideoVariant, AudioVariant, MuxedVariant, Segment, Fragment, Initialization };

constexpr qsizetype maximumPlaylistBytes = 512 * 1024;

inline bool playlist(Part part) {
    return part == Part::Root || part == Part::VideoVariant || part == Part::AudioVariant ||
           part == Part::MuxedVariant;
}

using LocalUrl = std::function<QByteArray(const QByteArray &, Part)>;
QByteArray rewrite(const QByteArray &body, Part type, const LocalUrl &localUrl);

}
