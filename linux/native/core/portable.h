#pragma once

#include "core/models.h"

namespace videre::profile {

constexpr int searchMaximum = 30;
inline bool editedTimeline(const QJsonObject &metadata) {
    return metadata.value("sponsorSegmentsRemoved").toBool();
}
bool portableBucket(const QString &name);
bool playlistContext(const QJsonValue &id);
void copyPlaylistContext(const QJsonObject &source, QJsonObject &target);
bool portableSetting(const QString &key, const QJsonValue &value);
bool portableOrigin(const MediaItem &item);
bool portableMedia(MediaItem &item, const QString &bucket);
QJsonObject archiveItem(const MediaItem &item);

}
