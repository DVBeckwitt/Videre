#pragma once

#include "core/models.h"
#include <functional>
#include <optional>

class QWidget;

namespace videre {

class App;
class Store;

QWidget *createPodcastsPage(App &app, QWidget *parent = nullptr,
                            std::function<void(const QString &showId)> disableDownloads = {});
std::optional<MediaItem> podcastEpisode(const Store &store, const QString &id);

}
