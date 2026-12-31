#pragma once

#include "core/models.h"
#include <optional>

class QWidget;

namespace videre {

class App;
class Store;

QWidget *createPodcastsPage(App &app, QWidget *parent = nullptr);
std::optional<MediaItem> podcastEpisode(const Store &store, const QString &id);

}
