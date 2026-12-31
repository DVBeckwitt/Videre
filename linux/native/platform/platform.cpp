#include "core/modules.h"
#include "background_window.h"
#include "platform/downloads.h"
#include "platform/desktop_services.h"
#include "platform/feed_notifications.h"
#include "platform/launch_request.h"
#include "platform/podcasts.h"

#include <QFileInfo>
#include <QPointer>
#include <QWidget>

namespace videre {

void dispatchLaunch(App &app, const QStringList &args) {
    using Action = LaunchRequest::Kind;
    const auto instances = app.store().instances();
    const auto active = instances.isEmpty() ? QUrl{} : instances.first().url;
    const auto requests = parseLaunchRequests(args, active);
    if (requests.isEmpty()) {
        app.notice(QObject::tr("This file or link cannot be opened."));
        return;
    }

    const auto &request = requests.first();
    MediaItem item;
    item.id = request.value;
    item.extra.insert("music", request.music);
    switch (request.kind) {
    case Action::Activate:
        return;
    case Action::MusicHome:
        app.navigate(Page::Music);
        return;
    case Action::MusicSearch:
        item.extra.insert("music", true);
        app.navigate(Page::Search, item);
        return;
    case Action::MusicLibrary:
        app.navigate(Page::LocalMusic);
        return;
    case Action::ShuffleLocal:
        emit app.windowRequested("shuffle-local-music");
        return;
    case Action::LocalFile:
        item.kind = request.music ? Kind::LocalAudio : Kind::LocalVideo;
        item.url = QUrl::fromLocalFile(request.value);
        item.title = QFileInfo(request.value).completeBaseName();
        item.extra.insert("openedFile", true);
        app.play(item);
        return;
    case Action::Video:
        item.kind = request.music ? Kind::Song : Kind::Video;
        app.play(item, request.startSeconds < 0 ? -1 : request.startSeconds * 1000);
        return;
    case Action::Channel:
        item.kind = request.music ? Kind::Artist : Kind::Channel;
        app.navigate(Page::Details, item);
        return;
    case Action::Playlist:
        item.kind = Kind::Playlist;
        app.navigate(Page::Details, item);
        return;
    case Action::Search:
        item.extra.insert("searchQuery", true);
        item.title = request.value;
        app.navigate(Page::Search, item);
        return;
    }
}

void installPlatform(App &app, Views &views) {
    app.setEpisodeResolver([&app](const QString &id) { return podcastEpisode(app.store(), id); });
    views.downloads = createDownloadsPage(app);
    installBackgroundWindow(app, *views.downloads);
    const QPointer<Downloads> downloads(views.downloads->findChild<Downloads *>());
    views.podcasts = createPodcastsPage(app, nullptr, [downloads](const QString &showId) {
        if (downloads)
            downloads->pauseAutomaticEpisodes(showId);
    });
    auto *feed = new FeedNotifications(app);
    QObject::connect(feed, &FeedNotifications::newUploads, &app, [&app](int count) {
        const auto message =
            count == 1 ? QObject::tr("One new upload") : QObject::tr("%1 new uploads").arg(count);
        DesktopServices::notify(app, Page::Subscriptions, QObject::tr("Subscriptions"), message);
    });
    auto *targets = new TargetNotifications(app);
    QObject::connect(targets, &TargetNotifications::newUploads, &app,
                     [&app](const MediaItem &target, qint64 count) {
                         const auto message = count == 1 ? QObject::tr("One new video")
                                                         : QObject::tr("%1 new videos").arg(count);
                         DesktopServices::notifyTarget(app, target, message);
                     });
    QObject::connect(&app, &App::openRequested, &app, [&app](const QUrl &url) {
        if (!url.isValid() || url.isRelative()) {
            app.notice(QObject::tr("This link cannot be opened."));
            return;
        }
        dispatchLaunch(app, {url.toString(QUrl::FullyEncoded)});
    });
}

}
