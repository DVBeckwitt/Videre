#pragma once

#include "Track.h"

#include <QImage>
#include <functional>
#include <stop_token>

namespace videre::library {

bool isAudioFile(const QString &path);
std::optional<Track> readMetadata(const QString &path, QString *error = nullptr,
                                  std::function<bool()> cancelled = {});
QImage readArtwork(const Track &track, int maxSide, QString *error = nullptr);
QString readEmbeddedLyrics(const Track &track, QString *error = nullptr);
bool writeTagsAndArtwork(const Track &before, const Track &after, const std::optional<QByteArray> &artwork,
                         QString *error = nullptr, std::stop_token stop = {});
bool writeTags(const Track &before, const Track &after, QString *error = nullptr);
bool writeEmbeddedLyrics(const Track &before, const QString &text, QString *error = nullptr,
                         std::stop_token stop = {});
bool writeArtwork(const Track &before, const QByteArray &image, QString *error = nullptr);
bool renameTrack(const Track &track, const QString &newName, QString *error = nullptr,
                 std::stop_token stop = {});

}
