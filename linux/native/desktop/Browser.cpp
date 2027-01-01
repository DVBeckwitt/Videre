#include "Browser.h"
#include "AccountHistory.h"
#include "AccountPlaylists.h"
#include "Catalog.h"
#include "Subscriptions.h"
#include "core/discovery.h"
#include "core/durable.h"
#include "core/home.h"
#include "core/instance_presets.h"
#include "core/sources.h"
#include "library/recovery.h"
#include "recommendations/profile_signals.h"
#include "recommendations/ratings.h"

#include <QApplication>
#include <QClipboard>
#include <QDateTime>
#include <QLocale>
#include <QInputDialog>
#include <QMessageBox>
#include <QSet>
#include <QUrlQuery>

#include <algorithm>
#include <span>
#include <utility>

namespace videre {
namespace {

const QString playlistPrefix = QStringLiteral("playlist:");

struct MusicChoice {
    const char *label;
    const char *query = nullptr;
};

constexpr MusicChoice moodChoices[]{
    {QT_TR_NOOP("Sleep")}, {QT_TR_NOOP("Relax"), "relaxing music"}, {QT_TR_NOOP("Energize"), "energetic music"},
    {QT_TR_NOOP("Feel good")}, {QT_TR_NOOP("Sad")}, {QT_TR_NOOP("Workout")},
    {QT_TR_NOOP("Romance"), "romantic music"}, {QT_TR_NOOP("Party")},
    {QT_TR_NOOP("Commute"), "driving music"}, {QT_TR_NOOP("Focus")}
};

constexpr MusicChoice genreChoices[]{
    {QT_TR_NOOP("Pop")}, {QT_TR_NOOP("Jazz")}, {QT_TR_NOOP("Classical")}, {QT_TR_NOOP("Electronic")},
    {QT_TR_NOOP("African")}, {QT_TR_NOOP("Afrobeats")}, {QT_TR_NOOP("Alternative")},
    {QT_TR_NOOP("Amapiano")}, {QT_TR_NOOP("Ambient")}, {QT_TR_NOOP("Arabic")}, {QT_TR_NOOP("Baile funk")},
    {QT_TR_NOOP("Bluegrass")}, {QT_TR_NOOP("Blues")}, {QT_TR_NOOP("Bollywood")}, {QT_TR_NOOP("Bossa nova")},
    {QT_TR_NOOP("C-Pop")}, {QT_TR_NOOP("Caribbean")}, {QT_TR_NOOP("Celtic")},
    {QT_TR_NOOP("Children’s music"), "children's music"}, {QT_TR_NOOP("Christian")}, {QT_TR_NOOP("Country")},
    {QT_TR_NOOP("Dance")}, {QT_TR_NOOP("Dancehall")}, {QT_TR_NOOP("Disco")},
    {QT_TR_NOOP("Drum and bass"), "drum and bass official music video"},
    {QT_TR_NOOP("Dubstep"), "dubstep official music video"}, {QT_TR_NOOP("EDM")}, {QT_TR_NOOP("Flamenco")},
    {QT_TR_NOOP("Folk")}, {QT_TR_NOOP("Forró")}, {QT_TR_NOOP("Funk")}, {QT_TR_NOOP("Gospel")},
    {QT_TR_NOOP("Grunge")}, {QT_TR_NOOP("Hard rock")}, {QT_TR_NOOP("Hip-Hop/Rap"), "hip hop music"},
    {QT_TR_NOOP("Holiday")}, {QT_TR_NOOP("House")}, {QT_TR_NOOP("Indian classical")}, {QT_TR_NOOP("Indie")},
    {QT_TR_NOOP("Instrumental")}, {QT_TR_NOOP("J-Pop")}, {QT_TR_NOOP("K-Pop")}, {QT_TR_NOOP("Latin")},
    {QT_TR_NOOP("Latin pop")}, {QT_TR_NOOP("Lo-Fi")}, {QT_TR_NOOP("Metal")}, {QT_TR_NOOP("Musical theatre")},
    {QT_TR_NOOP("New age")}, {QT_TR_NOOP("Opera")}, {QT_TR_NOOP("Punk")},
    {QT_TR_NOOP("R&B/Soul"), "r&b soul music"}, {QT_TR_NOOP("Reggae")}, {QT_TR_NOOP("Reggaeton")},
    {QT_TR_NOOP("Rock")}, {QT_TR_NOOP("Salsa")}, {QT_TR_NOOP("Samba")}, {QT_TR_NOOP("Sertanejo")},
    {QT_TR_NOOP("Singer-songwriter")}, {QT_TR_NOOP("Ska"), "ska official music video"}, {QT_TR_NOOP("Soca")},
    {QT_TR_NOOP("Soundtrack")}, {QT_TR_NOOP("Techno"), "techno official music video"},
    {QT_TR_NOOP("Trance"), "trance official music video"}, {QT_TR_NOOP("Trap")}, {QT_TR_NOOP("World")}
};

MediaItem playlistEntry(const QString &name) {
    MediaItem entry;
    entry.kind = Kind::Playlist;
    entry.id = playlistPrefix + name;
    entry.title = name;
    return entry;
}

QStringList localPlaylistNames(const Store &store, const Items &saved) {
    QStringList names;
    for (const auto &entry : saved) {
        if (entry.id.startsWith(playlistPrefix))
            names << entry.id.mid(playlistPrefix.size());
    }
    for (const auto &key : store.collections()) {
        if (key.startsWith(playlistPrefix))
            names << key.mid(playlistPrefix.size());
    }
    names.removeDuplicates();
    names.sort(Qt::CaseInsensitive);
    return names;
}

bool confirm(QWidget *parent, Store &store, const QString &title, const QString &message,
             const QString &playlist = {}) {
    QMessageBox box(QMessageBox::Question, title, message, QMessageBox::Yes | QMessageBox::Cancel, parent);
    box.setDefaultButton(QMessageBox::Cancel);
    QObject::connect(&store, &Store::profileAboutToChange, &box, &QMessageBox::reject);
    if (!playlist.isEmpty()) {
        QObject::connect(&store, &Store::collectionChanged, &box, [&box, playlist](const QString &bucket) {
            if (bucket == playlist || bucket == "playlists")
                box.reject();
        });
    }
    return box.exec() == QMessageBox::Yes;
}

}

Browser::Browser(App &app, Catalog *view)
    : QObject(view), app_(app), store_(app.store()), view_(view),
      accountHistory_(new AccountHistory(app, view)), accountPlaylists_(new AccountPlaylists(app, view)),
      subscriptions_(new Subscriptions(app, view)), discovery_(new HomeDiscovery(app, this)) {
    connect(discovery_, &HomeDiscovery::pageReady, this, [this](const Items &items, bool hasMore, const QString &error) {
        pendingDiscoveryPage_ = false;
        if (!hasPage_ || (route_ != "home" && route_ != "music"))
            return;
        if (!items.isEmpty())
            view_->appendItems(items);
        if (hasMore && !error.isEmpty()) {
            view_->setMoreError(error);
        } else {
            view_->setHasMore(hasMore);
            if (!error.isEmpty())
                app_.notice(error);
        }
    });
    connect(accountHistory_, &AccountHistory::changed, this, [this](const QString &route, const QString &instanceId) {
        if (query_.instanceId == instanceId && (route_ == route || (route_ == "feed" && route == "account-subscriptions")))
            refreshAccountPage();
    });
    connect(accountPlaylists_, &AccountPlaylists::changed, this, [this](const QString &instanceId, const QString &id) {
        if (query_.instanceId == instanceId && query_.options.value("authenticated").toBool()
            && (route_ == "account-playlists" || (route_ == "playlist" && item_.id == id)))
            refreshAccountPage();
    });
    connect(view, &Catalog::activated, this, &Browser::activate);
    connect(view, &Catalog::actionRequested, this, &Browser::action);
    connect(view, &Catalog::pageActionRequested, this, &Browser::pageAction);
    connect(view, &Catalog::retryRequested, this, &Browser::reload);
    connect(view, &Catalog::moreRequested, this, &Browser::requestNext);
    connect(view, &Catalog::filterRequested, this, [this](const QString &key, const QString &value) {
        if (!isSearch() && route_ != "trending")
            return;
        if (value.isEmpty())
            query_.options.remove(key);
        else
            query_.options[key] = value;
        reload();
    });
    connect(&app, &App::queryFinished, this, &Browser::receive);
    connect(&app, &App::accountSessionChanged, this, [this](const QString &instanceId, bool signedIn) {
        if (signedIn && !blockedHomeAccount_.isEmpty() && blockedHomeAccount_ == instanceId && !view_->isHidden())
            return reload();
        if (item_.extra.value("authenticated").toBool() && item_.instanceId == instanceId) {
            clear();
            return;
        }
        if (instanceId != query_.instanceId || (route_ != "feed" && !route_.startsWith("account-")
            && !query_.options.value("authenticated").toBool()))
            return;
        cancel();
        hasPage_ = false;
        query_.continuation.clear();
        if (signedIn && !view_->isHidden())
            reload();
        else if (signedIn)
            view_->setPage({}, {}, {});
        else
            view_->setMessage(tr("Account"), tr("Sign in to view this account."), false, true);
    });
    connect(&store_, &Store::collectionChanged, this, [this](const QString &name) {
        if (route_ == "playlists" && (name == "playlists" || name.startsWith(playlistPrefix)))
            showPlaylists();
        else if (!collection_.isEmpty() && name == collection_)
            showCollection();
        else if (name == "hidden" || name == "blockedChannels" || name == "favorites")
            refreshOnRepeat();
    });
    connect(&store_, &Store::historyErased, this, [this](const QString &videoId) {
        if (videoId.isEmpty())
            refreshOnRepeat();
    });
    connect(&store_, &Store::musicHistoryErased, this, &Browser::refreshOnRepeat);
    connect(&CommunityServices::forApp(app_), &CommunityServices::changed, this, &Browser::refreshOnRepeat);
    connect(&store_, &Store::settingChanged, this, [this](const QString &key) {
        if (key == "musicSections")
            refreshOnRepeat();
    });
}

void Browser::refreshOnRepeat() {
    if (route_ != "music" || item_.extra.value("musicSection") != "onRepeat")
        return;
    const auto sections = store_.setting("musicSections", QStringList{"onRepeat"}).toStringList();
    const bool enabled = sections.contains("onRepeat") && profile_signals::enabled(store_, true);
    const auto tracks = enabled ? musicShelvesFor(app_).onRepeat : Items{};
    if (enabled && tracks.isEmpty())
        view_->setMessage(tr("On repeat"), tr("Songs you play often will appear here."));
    else
        view_->setPage(tr("On repeat"), {}, tracks, true);
}

void Browser::refreshAccountPage() {
    if (view_->isHidden())
        clear();
    else
        reload();
}

void Browser::cancel() {
    blockedHomeAccount_.clear();
    if (pendingDiscoveryPage_ || discovery_->hasMore())
        hasPage_ = false;
    pendingDiscoveryPage_ = false;
    discovery_->cancel();
    subscriptions_->cancel();
    view_->cancelCollection();
    if (preview_)
        app_.cancel(std::exchange(preview_, 0));
    if (pending_) {
        app_.cancel(std::exchange(pending_, 0));
        if (hasPage_)
            view_->setHasMore(!query_.continuation.isEmpty());
    }
}

bool Browser::canResume(const QString &route, const MediaItem &item) const {
    return canResumeRoute(route) && item.id == item_.id && item.title == item_.title
        && item.instanceId == item_.instanceId && item.extra == item_.extra;
}

void Browser::clear() {
    cancel();
    route_.clear();
    hasPage_ = false;
    collection_.clear();
    query_ = {};
    item_ = {};
    view_->setRoute({});
    view_->setPage({}, {}, {});
}

void Browser::showSearchDraft() {
    clear();
    view_->setMessage(tr("Search"), tr("Search settings changed. Press Enter in the search box to search again."));
}

QStringList Browser::musicGenres() {
    QStringList labels;
    for (const auto &genre : genreChoices)
        labels.append(tr(genre.label));
    return labels;
}

QStringList Browser::musicMoods() {
    QStringList labels;
    for (const auto &mood : moodChoices)
        labels.append(tr(mood.label));
    return labels;
}

MediaItem Browser::musicSection(const QString &section, const QString &choice) {
    MediaItem item;
    item.extra["musicSection"] = section;
    if (section == "genres")
        item.extra["genre"] = choice.isEmpty() ? tr(genreChoices[0].label) : choice;
    else if (section == "mood")
        item.extra["mood"] = choice;
    return item;
}

void Browser::open(const QString &route, const MediaItem &item) {
    cancel();
    route_ = route;
    hasPage_ = false;
    item_ = item;
    collection_.clear();
    query_ = {};
    music_ = route == "music" || route == "music-search" || route == "album" || route == "radio"
        || (route == "playlist" && item.extra.value("music").toBool());
    const bool accountPlaylist = item.extra.value("authenticated").toBool()
        && !item.extra.value("fromChannel").toBool();
    if (route.startsWith(playlistPrefix)) {
        title_ = route.mid(playlistPrefix.size());
        collection_ = route;
        const auto local = playlistEntry(title_);
        const auto saved = store_.itemsByKeys("playlists", {local.key()});
        view_->setRoute(route, saved.value(0, local));
        reload();
        return;
    }
    view_->setRoute(route == "playlist" && accountPlaylist ? QStringLiteral("account-playlist") : route, item);
    if (route == "playlists") {
        showPlaylists();
        return;
    } else if (route == "history") {
        title_ = tr("History");
        collection_ = "history";
    } else if (route == "later") {
        title_ = tr("Watch later");
        collection_ = "watchLater";
    } else if (route == "offline") {
        title_ = tr("Available offline");
        collection_ = "downloads";
    } else if (route == "local-feed") {
        title_ = tr("On-device feed");
    } else if (route == "subscriptions") {
        title_ = tr("Channels");
        collection_ = "subscriptions";
    } else if (route == "favorites") {
        title_ = tr("Favorites");
        collection_ = "favorites";
    } else if (route == "hidden" || route == "blockedChannels") {
        title_ = route == "hidden" ? tr("Hidden items") : tr("Blocked channels");
        collection_ = route;
    } else if (route == "search-history") {
        title_ = tr("Recent searches");
        collection_ = "searchHistory";
    } else if (route == "search" || route == "music-search") {
        title_ = music_ ? tr("Music results") : tr("Search results");
        query_.type = music_ ? QueryType::MusicSearch : QueryType::Search;
        query_.text = item.title.trimmed();
    } else if (route == "radio") {
        title_ = tr("Related songs · %1").arg(item.title);
        query_.type = QueryType::Video;
        query_.id = item.id;
        query_.options["music"] = true;
    } else if (route == "playlist" || route == "album") {
        title_ = item.title.isEmpty() ? tr("Playlist") : item.title;
        query_.type = route == "album" ? QueryType::Album : QueryType::Playlist;
        if (music_)
            query_.options["music"] = true;
        query_.id = item.id;
        query_.instanceId = item.instanceId;
        if (accountPlaylist)
            query_.options["authenticated"] = true;
        if (item.extra.value("mix").toBool())
            query_.options["mix"] = true;
    } else if (route == "account-playlists") {
        title_ = tr("Account playlists");
        query_.type = QueryType::Playlist;
        query_.options["authenticated"] = true;
    } else if (route == "account-history") {
        title_ = tr("Account history");
        query_.type = QueryType::Feed;
        query_.options["tab"] = "history";
    } else if (route == "account-subscriptions") {
        title_ = tr("Account subscriptions");
        query_.type = QueryType::Subscriptions;
    } else if (route == "music" && (item.extra.value("musicSection") == "genres"
                                   || item.extra.value("musicSection") == "mood")) {
        const bool mood = item.extra.value("musicSection") == "mood";
        title_ = mood ? tr("Music") : tr("Genres");
        query_.type = QueryType::MusicSearch;
        query_.options["type"] = "songs";
        const auto label = item.extra.value(mood ? "mood" : "genre").toString();
        const auto choices = mood ? std::span<const MusicChoice>(moodChoices) : std::span<const MusicChoice>(genreChoices);
        for (const auto &choice : choices) {
            if (label == tr(choice.label)) {
                query_.text = choice.query ? QString::fromUtf8(choice.query)
                                           : QString::fromUtf8(choice.label).toLower() + " music";
                break;
            }
        }
    } else if (route == "music") {
        title_ = tr("Music");
        query_.type = QueryType::MusicHome;
    } else if (route == "feed") {
        title_ = tr("Subscriptions");
        query_.type = QueryType::Feed;
    } else if (route == "trending") {
        title_ = tr("Trending");
        query_.type = QueryType::Trending;
    } else {
        title_ = tr("Home");
        query_.type = QueryType::Popular;
    }
    reload();
}

void Browser::reload() {
    cancel();
    if (route_.isEmpty())
        return;
    if (route_ == "music" && item_.extra.value("musicSection") == "onRepeat")
        return refreshOnRepeat();
    if (route_ == "music" && query_.type == QueryType::MusicSearch && query_.text.isEmpty()) {
        view_->setMessage(title_, item_.extra.value("musicSection") == "mood"
                                    ? tr("Choose a mood to see songs.") : tr("Choose a genre to see songs."));
        return;
    }
    if (route_ == "local-feed") {
        subscriptions_->open(item_.id);
        return;
    }
    if (route_ == "playlists") {
        showPlaylists();
        return;
    }
    if (!collection_.isEmpty()) {
        showCollection();
        return;
    }
    hasPage_ = false;
    query_.page = 1;
    query_.continuation.clear();
    const auto instances = store_.instances();
    if (instances.isEmpty()) {
        if (route_ == "home")
            view_->setMessage(tr("Welcome to Videre"),
                              tr("Choose an instance to discover videos and music, or start with audio on this computer."),
                              false, true);
        else
            view_->setMessage(title_, tr("Connect an instance to browse online."), false, true);
        return;
    }
    if (route_ == "playlist" || route_ == "album" || route_ == "radio") {
        const auto authenticated = item_.extra.value("authenticated");
        if (item_.id.startsWith(playlistPrefix) || (!authenticated.isUndefined() && !authenticated.isBool())
            || (restrictedPlaybackOrigin(item_) && item_.instanceId.isEmpty())) {
            view_->setMessage(title_, tr("This item needs its original instance."));
            return;
        }
    }
    query_.instanceId = item_.instanceId;
    if (route_ == "feed" || route_.startsWith("account-"))
        query_.instanceId = instances.first().id;
    if (query_.type == QueryType::Trending || route_ == "music")
        query_.options["region"] = store_.setting("country", "US").toString();
    if ((route_ == "home" || query_.type == QueryType::MusicHome || route_ == "trending")
        && store_.setting("discoveryCache", false).toBool() && !store_.setting("incognito", false).toBool())
        query_.options["discoveryCache"] = true;
    else
        query_.options.remove("discoveryCache");
    view_->setLoading(title_);
    if (query_.options.value("discoveryCache").toBool()) {
        auto cached = query_;
        cached.options["cacheOnly"] = true;
        preview_ = app_.query(cached);
    }
    pending_ = app_.query(query_);
}

void Browser::requestNext() {
    if (route_ == "local-feed") {
        subscriptions_->more();
        return;
    }
    if (pending_ || !hasPage_)
        return;
    if (discovery_->hasMore()) {
        pendingDiscoveryPage_ = true;
        discovery_->more();
        return;
    }
    if (query_.continuation.isEmpty())
        return;
    pending_ = app_.query(query_);
}

void Browser::receive(quint64 id, const Result &result) {
    if (!pending_ || !id || (id != pending_ && id != preview_))
        return;
    const bool preview = id == preview_;
    if (preview) {
        preview_ = 0;
        if (!result.error.isEmpty() || result.items.isEmpty() || result.extra.value("cachedAt").toInteger() <= 0
            || store_.setting("incognito", false).toBool() || !store_.setting("discoveryCache", false).toBool())
            return;
    } else {
        pending_ = 0;
        if (preview_)
            app_.cancel(std::exchange(preview_, 0));
    }
    const auto showError = [this](const QString &error) {
        if (hasPage_)
            view_->setMoreError(error);
        else
            view_->setMessage(title_, error, true, true);
    };
    if (!result.error.isEmpty()) {
        if (!hasPage_ && (route_ == "home" || query_.type == QueryType::MusicHome))
            blockedHomeAccount_ = result.extra.value("requiresSignIn").toString();
        showError(result.error);
        return;
    }
    const bool discover = !hasPage_ && !preview && (route_ == "home" || query_.type == QueryType::MusicHome)
        && result.continuation.isEmpty() && result.extra.value("cachedAt").toInteger() <= 0;
    Items items = result.items;
    if (route_ == "playlist" || route_ == "album") {
        const auto list = result.extra.value("playlist").toObject();
        auto detail = MediaItem::fromJson(list);
        const bool matched = !item_.id.isEmpty() && detail.id == item_.id;
        const bool pinned = !item_.isPublic && !item_.instanceId.isEmpty();
        const bool newlyRestricted = matched && restrictedPlaybackOrigin(detail) && !restrictedPlaybackOrigin(item_);
        if (newlyRestricted || pinned || restrictedPlaybackOrigin(item_)) {
            auto source = item_.instanceId.isEmpty() ? query_.instanceId : item_.instanceId;
            if (source.isEmpty())
                source = result.instanceId;
            if (!matchesPinnedInstance(source, result, detail)) {
                showError(tr("This response came from a different instance."));
                return;
            }
            item_.instanceId = source;
            if (matched)
                preserveOrigin(item_, detail);
            for (auto &item : items) {
                item.instanceId = source;
                preserveOrigin(item, item_);
            }
        }
        if (!hasPage_)
            title_ = list.value("title").toString(title_);
        if (matched && route_ == "playlist" && (!hasPage_ || newlyRestricted)
            && !query_.options.value("authenticated").toBool() && !query_.options.value("mix").toBool()) {
            preserveOrigin(detail, item_);
            if (pinned || restrictedPlaybackOrigin(detail))
                detail.isPublic = false;
            view_->setRoute(route_, detail);
        }
        if (newlyRestricted && hasPage_) {
            hasPage_ = false;
            query_.continuation.clear();
            view_->setMessage(title_, tr("Playlist visibility changed. Reload to view the current items."), true);
            return;
        }
    }
    if (!items.isEmpty() && (route_ == "home" || route_ == "music")) {
        Items playable = items;
        playable.removeIf([](const MediaItem &item) { return !item.isPlayable(); });
        const auto visible = profile_signals::enabled(store_, music_)
            ? catalogRecommendations(app_, playable, music_, playable.size())
            : filterRecommendations(playable, profileOptions(store_, music_));
        if (playable.size() == result.items.size()) {
            items = visible;
        } else {
            QSet<QString> retained;
            for (const auto &item : visible)
                retained.insert(item.key());
            items.clear();
            items.reserve(result.items.size());
            auto next = visible.cbegin();
            for (const auto &item : result.items) {
                if (!item.isPlayable())
                    items.append(item);
                else if (retained.remove(item.key()))
                    items.append(*next++);
            }
        }
    }
    if (hasPage_) {
        view_->appendItems(items);
    } else {
        if (route_ == "radio" && !items.isEmpty() && items.first().id == item_.id)
            items.removeFirst();
        auto subtitle = query_.text.isEmpty() ? item_.author : query_.text;
        if (route_ == "music" && query_.type == QueryType::MusicSearch)
            subtitle = item_.extra.value(item_.extra.value("musicSection") == "mood" ? "mood" : "genre").toString();
        const auto cachedAt = result.extra.value("cachedAt").toInteger();
        if (cachedAt > 0 && query_.options.value("discoveryCache").toBool()) {
            const auto saved = QLocale().toString(QDateTime::fromMSecsSinceEpoch(cachedAt), QLocale::ShortFormat);
            subtitle = preview ? tr("Saved %1 · Updating…").arg(saved)
                               : tr("Offline copy · Saved %1 · Refresh to try again").arg(saved);
            view_->setPreview(title_, subtitle, items, music_);
            if (preview)
                return;
        } else {
            view_->setPage(title_, subtitle, items, music_);
        }
        hasPage_ = true;
    }
    if (!result.instanceId.isEmpty())
        query_.instanceId = result.instanceId;
    query_.continuation = result.continuation == query_.continuation ? QString() : result.continuation;
    ++query_.page;
    query_.options.remove("discoveryCache");
    view_->setHasMore(!query_.continuation.isEmpty());
    if (discover)
        discovery_->start(music_, items, result.instanceId);
}

void Browser::showCollection() {
    view_->setCollection(title_, collection_);
}

QStringList Browser::playlists(const Store &store) {
    return localPlaylistNames(store, store.items("playlists"));
}

void Browser::showPlaylists() {
    const auto saved = store_.items("playlists");
    QHash<QString, MediaItem> local;
    for (const auto &entry : saved)
        if (entry.id.startsWith(playlistPrefix))
            local.insert(entry.id, entry);

    Items entries;
    for (const auto &name : localPlaylistNames(store_, saved)) {
        const auto id = playlistPrefix + name;
        entries << (local.contains(id) ? local.value(id) : playlistEntry(name));
    }
    for (const auto &item : saved) {
        if (!item.id.startsWith(playlistPrefix))
            entries << item;
    }
    view_->setPage(tr("Playlists"), {}, entries);
}

QString Browser::createPlaylist(const QString &previous) {
    const QString profile = store_.profileId();
    const auto origin = collection_;
    const QString name = QInputDialog::getText(view_, previous.isEmpty() ? tr("New playlist") : tr("Rename playlist"),
                                                tr("Playlist name"), QLineEdit::Normal, previous).trimmed();
    if (name.isEmpty() || store_.profileId() != profile || name == previous || collection_ != origin)
        return {};
    if (name.size() > 256) {
        app_.notice(tr("Playlist names can contain up to 256 characters."));
        return {};
    }
    auto existing = playlists(store_);
    existing.removeAll(previous);
    if (existing.contains(name, Qt::CaseInsensitive)) {
        app_.notice(tr("A playlist with that name already exists."));
        return {};
    }
    auto entry = playlistEntry(name);
    if (previous.isEmpty()) {
        store_.save("playlists", entry);
    } else {
        const auto old = playlistEntry(previous);
        auto metadata = store_.items("playlists");
        const auto found = std::find_if(metadata.begin(), metadata.end(),
                                        [&old](const auto &row) { return row.id == old.id; });
        if (found != metadata.end())
            entry.extra = found->extra;
        if (!entry.extra.contains("portablePlaylistId"))
            entry.extra["portablePlaylistId"] = recommendationPlaylistId(old);
        if (found == metadata.end())
            metadata.prepend(entry);
        else
            *found = entry;
        QString error;
        if (!store_.replaceCollections(profile, {{"playlists", metadata}}, &error, old.id, entry.id)) {
            app_.notice(error);
            return {};
        }
    }
    return entry.id;
}

void Browser::addToPlaylist(MediaItem item) {
    const auto profile = store_.profileId();
    const auto names = playlists(store_);
    QString target;
    if (names.isEmpty()) {
        target = createPlaylist();
    } else {
        QInputDialog selector(view_);
        selector.setWindowTitle(tr("Add to playlist"));
        selector.setLabelText(tr("Choose a playlist or type a new name"));
        selector.setComboBoxItems(names);
        selector.setComboBoxEditable(true);
        if (selector.exec() != QDialog::Accepted || store_.profileId() != profile)
            return;
        auto name = selector.textValue().trimmed();
        if (name.isEmpty())
            return;
        if (name.size() > 256) {
            app_.notice(tr("Playlist names can contain up to 256 characters."));
            return;
        }
        for (const auto &existing : names) {
            if (existing.compare(name, Qt::CaseInsensitive) == 0) {
                name = existing;
                break;
            }
        }
        const auto entry = playlistEntry(name);
        if (!names.contains(name))
            store_.save("playlists", entry);
        target = entry.id;
    }
    if (target.isEmpty())
        return;
    if (!store_.contains(target, item)) {
        store_.save(target, item);
        recordMusicPlaylistAdd(store_, item, target);
    }
    app_.notice(tr("Saved to %1").arg(target.mid(playlistPrefix.size())));
}

void Browser::pageAction(const QString &name) {
    if (accountHistory_->handle(name) || accountPlaylists_->handle(name))
        return;
    const auto profile = store_.profileId();
    const auto collection = collection_;
    if (name == "subscription-groups") {
        subscriptions_->manage();
    } else if (name.startsWith("local-feed:")) {
        MediaItem group;
        group.id = name.sliced(QStringLiteral("local-feed:").size());
        for (const auto &[id, label] : Subscriptions::groups(store_)) {
            if (id == group.id) {
                group.title = label;
                emit openRequested("local-feed", group);
                break;
            }
        }
    } else if (name == "account-feed") {
        emit openRequested("feed");
    } else if (name == "offline") {
        emit openRequested("offline");
    } else if (name == "playlist-tools" && (route_ == "playlists" || collection_.startsWith(playlistPrefix))) {
        emit app_.playlistToolsRequested(collection_);
    } else if ((route_ == "home" && name == "watch-interests") || (route_ == "music" && name == "music-interests")) {
        if (!store_.setting("incognito", false).toBool())
            emit app_.windowRequested(name);
    } else if (name == "saved-queues" || name == "shared-queue" || name == "music-stats" || name == "music-charts"
               || name == "starter-artists" || name == "smart-playlists" || name == "deleted-playlists") {
        emit app_.windowRequested(name);
    } else if (name == "account-playlists" || name == "account-subscriptions" || name == "account-history") {
        emit openRequested(name);
    } else if (name.startsWith("add-instance:")) {
        if (route_ != "home" || !store_.instances().isEmpty())
            return;
        for (const auto &preset : instancePresets()) {
            if (name == "add-instance:" + preset.key) {
                emit app_.windowRequested(name);
                break;
            }
        }
    } else if (name == "accounts") {
        emit app_.accountsRequested();
    } else if (name == "library") {
        emit openRequested("library");
    } else if (name == "refresh") {
        reload();
    } else if (name == "create-playlist") {
        const auto target = createPlaylist();
        if (!target.isEmpty())
            emit openRequested(target);
    } else if (name == "clear-history" && (collection_ == "history" || collection_ == "searchHistory")) {
        if (confirm(view_, store_, tr("Clear history"),
                    tr("Remove all entries in this history for the current profile?"))
            && profile == store_.profileId() && collection == collection_)
            store_.clear(collection);
    } else if (collection_.startsWith(playlistPrefix)) {
        if (name == "rename-playlist") {
            const auto target = createPlaylist(collection_.mid(playlistPrefix.size()));
            if (!target.isEmpty() && profile == store_.profileId() && collection == collection_)
                emit playlistReplaced(collection, target);
        } else if (name == "delete-playlist") {
            if (!confirm(view_, store_, tr("Delete playlist"),
                         tr("Move this playlist to Recently deleted for %1 days? Your media files will be kept.")
                             .arg(library::recovery::retentionDays), collection)
                || profile != store_.profileId() || collection != collection_)
                return;
            QString error;
            if (!library::deletePlaylist(store_, collection, &error)) {
                app_.notice(error);
                return;
            }
            if (profile == store_.profileId() && collection == collection_)
                emit playlistReplaced(collection, "playlists");
        }
    }
}

void Browser::activate(const MediaItem &item) {
    if (item.kind == Kind::Channel || item.kind == Kind::Artist || item.kind == Kind::Comment) {
        action("channel", item);
    } else if (route_ == "search-history" && (item.id.startsWith("music:") || item.id.startsWith("watch:"))) {
        emit openRequested(item.id.startsWith("music:") ? "music-search" : "search", item);
    } else if (item.kind == Kind::Playlist) {
        if (route_ == "playlists" && item.id.startsWith(playlistPrefix))
            emit openRequested(item.id);
        else
            emit openRequested("playlist", item);
    } else if (item.kind == Kind::Album) {
        emit openRequested("album", item);
    } else if (item.isAudio() || item.kind == Kind::LocalVideo || item.url.isLocalFile()
               || (item.kind == Kind::Video && !item.extra.value("isUpcoming").toBool()
                   && store_.setting("autoplayVideoOnLoad", true).toBool()
                   && (!item.instanceId.isEmpty() || !restrictedPlaybackOrigin(item)))) {
        app_.play(item);
    } else if (item.isPlayable()) {
        emit openRequested("details", item);
    }
}

void Browser::subscribe(const MediaItem &item, bool enabled) {
    if (enabled)
        store_.save("subscriptions", item);
    else
        store_.remove("subscriptions", item);
    app_.notice(enabled ? tr("Subscribed") : tr("Unsubscribed"));
}

void Browser::action(const QString &name, const MediaItem &item) {
    if (accountHistory_->handle(name, item) || accountPlaylists_->handle(name, item, item_))
        return;
    if (name == "lyrics" && item.kind == Kind::Song) {
        emit PlaybackSources::forApp(app_).lyricsRequested(item);
    } else if (name == "similar-songs") {
        if (canFindSimilarSongs(store_, item))
            emit PlaybackSources::forApp(app_).similarSongsRequested(item);
    } else if (name == "music-ignore" || name == "music-allow") {
        const bool ignore = name == "music-ignore";
        if (setMusicIgnored(store_, item, ignore))
            app_.notice(ignore ? tr("Ignored for recommendations") : tr("Allowed for recommendations"));
    } else if (name == "rate-recording") {
        if ((item.kind == Kind::Song || item.kind == Kind::LocalAudio) && !item.live
            && validRecordingId(item.id) && !store_.setting("incognito", false).toBool())
            emit app_.musicRatingRequested(item);
    } else if (name == "play")
        app_.play(item);
    else if (name == "play-next" || name == "queue")
        app_.enqueue(item, name == "play-next");
    else if (name == "mix" || name == "radio") {
        if (item.kind != Kind::Song || !item.isPublic || preferences::restrictedSuggestion(item)
            || item.live || item.id.isEmpty())
            return;
        if (name == "radio") {
            emit openRequested("radio", item);
        } else {
            MediaItem mix;
            mix.kind = Kind::Playlist;
            mix.id = "RD" + item.id;
            mix.title = tr("Mix · %1").arg(item.title);
            mix.instanceId = item.instanceId;
            mix.extra = {{"mix", true}, {"music", true}};
            emit openRequested("playlist", mix);
        }
    } else if (name == "playlist")
        addToPlaylist(item);
    else if (name == "download")
        emit app_.downloadRequested(item);
    else if (name == "share")
        emit app_.shareRequested(item);
    else if (name == "remove" && !collection_.isEmpty())
        store_.remove(collection_, item);
    else if (name == "move-up")
        store_.movePlaylistItem(collection_, item, Store::PlaylistMove::Up);
    else if (name == "move-down")
        store_.movePlaylistItem(collection_, item, Store::PlaylistMove::Down);
    else if (name == "hide" || name == "block-channel") {
        if (name == "hide") {
            recordRecommendationHide(store_, item);
            store_.save("hidden", item);
            app_.notice(tr("Hidden from recommendations"));
        } else {
            MediaItem channel = item;
            if (item.kind != Kind::Channel && item.kind != Kind::Artist) {
                channel = {};
                channel.kind = Kind::Channel;
                channel.id = item.authorId;
                channel.title = item.author;
                channel.instanceId = item.instanceId;
                preserveOrigin(channel, item);
            }
            if (channel.id.isEmpty())
                return;
            store_.save("blockedChannels", channel);
            app_.notice(tr("Channel blocked from recommendations"));
        }
        if (route_ == "home" || route_ == "music")
            reload();
    } else if (name == "later" || name == "favorite") {
        const QString key = name == "later" ? "watchLater" : "favorites";
        if (store_.contains(key, item)) {
            store_.remove(key, item);
            app_.notice(name == "later" ? tr("Removed from Watch later") : tr("Removed from favorites"));
        } else {
            store_.save(key, item);
            recordMusicSave(store_, item, false);
            app_.notice(name == "later" ? tr("Saved to Watch later") : tr("Added to favorites"));
        }
    } else if (name == "channel") {
        auto creator = item.kind == Kind::Channel || item.kind == Kind::Artist ? item : creatorFor(item);
        if (creator.id.trimmed().isEmpty())
            return;
        if (item.kind == Kind::Album || (item.kind == Kind::Playlist && item.extra.value("music").toBool()))
            creator.kind = Kind::Artist;
        if (item.kind == Kind::Comment && item.author.trimmed().isEmpty() && !item.title.trimmed().isEmpty())
            creator.title = item.title;
        emit openRequested("channel", creator);
    } else if (name == "copy-link") {
        const auto url = itemLink(item);
        if (url.isEmpty())
            return;
        QApplication::clipboard()->setText(url.toString(QUrl::FullyEncoded));
        app_.notice(tr("Link copied"));
    }
}

bool Browser::canFindSimilarSongs(const Store &store, const MediaItem &item) {
    return item.kind == Kind::Song && item.isPublic && !item.live && item.url.isEmpty() && remoteVideo(item)
        && !preferences::restrictedSuggestion(item) && !item.title.trimmed().isEmpty() && !item.author.trimmed().isEmpty()
        && !store.setting("incognito", false).toBool();
}

QUrl Browser::itemLink(const MediaItem &item) {
    if (item.kind == Kind::Episode) {
        const auto &url = item.url;
        if (!url.isValid() || url.host().isEmpty() || !url.userInfo().isEmpty() || url.hasQuery()
            || url.hasFragment() || (url.scheme() != "https" && url.scheme() != "http"))
            return {};
        return url;
    }
    if (item.id.isEmpty() || item.url.isLocalFile())
        return {};
    QUrl url("https://www.youtube.com");
    if (item.kind == Kind::Channel || item.kind == Kind::Artist) {
        url.setPath("/channel/" + item.id);
        return url;
    }
    const bool list = item.kind == Kind::Album || item.kind == Kind::Playlist;
    if (list && (item.id.startsWith("IVP") || item.id.startsWith(playlistPrefix)
                 || item.extra.value("authenticated").toBool()))
        return {};
    if (!list && !remoteVideo(item))
        return {};
    url.setPath(list ? "/playlist" : "/watch");
    QUrlQuery query;
    query.addQueryItem(list ? "list" : "v", item.id);
    url.setQuery(query);
    return url;
}

}
