#pragma once

#include "core/models.h"
#include <QPair>
#include <atomic>

namespace videre {

inline constexpr int maxDownloadCuts = 128;

enum class MusicQuality : int { Highest = 0, Balanced = 128000, DataSaver = 64000 };

enum class DownloadFormat { Original, Matroska, Mp4, WebM, M4a, Opus, Mp3 };

DownloadFormat downloadFormat(const QString &extension);
QString downloadExtension(DownloadFormat format);
bool matchesDownloadFormat(DownloadFormat format, const QString &mime);
QString muxDownload(const QString &videoPath, const QString &audioPath, const QString &outputPath,
                    const std::atomic_bool &cancelled, bool *retryLocal = nullptr,
                    DownloadFormat format = DownloadFormat::Matroska, const MediaItem &item = {},
                    MusicQuality quality = MusicQuality::Highest,
                    const QList<QPair<qint64, qint64>> &cuts = {}, qint64 *editedDurationMs = nullptr);

}
