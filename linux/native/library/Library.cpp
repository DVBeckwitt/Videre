#include "core/modules.h"
#include "core/sources.h"

#include "AlbumTags.h"
#include "Collections.h"
#include "CompactLyrics.h"
#include "FileRevision.h"
#include "LibraryDialogs.h"
#include "LibraryIndex.h"
#include "LibraryMedia.h"
#include "LibraryWidget.h"
#include "LocalCatalog.h"
#include "LocalDocuments.h"
#include "LyricsDialog.h"
#include "MusicMetadata.h"
#include "PlaylistReview.h"
#include "RecoveryDialog.h"
#include "VideoDialog.h"
#include "VideoFile.h"
#include "recovery.h"

#include <QCoreApplication>
#include <QFileDialog>
#include <QFutureWatcher>
#include <QInputDialog>
#include <QLineEdit>
#include <QMessageBox>
#include <QPointer>
#include <QProgressDialog>
#include <QQueue>
#include <QRandomGenerator>
#include <QScopedValueRollback>
#include <QtConcurrentRun>
#include <algorithm>
#include <atomic>
#include <memory>
#include <stop_token>
#include <utility>

namespace videre::library {
namespace {

constexpr auto artworkKey = "localMusicArtwork";
constexpr auto moveKey = "localMusicMoves";
constexpr auto separatorsKey = "localMusicTagSeparators";

bool holdsLocalSongs(const QString &bucket, bool includeQueue) {
    return bucket == "history" || bucket == "favorites" || bucket == "watchLater" ||
           bucket.startsWith("playlist:") || bucket.startsWith("namedQueue:") ||
           bucket.startsWith(recovery::deletedPrefix) || (includeQueue && bucket == "playbackQueue");
}

struct SavedLinks {
    QString revision;
    QString previous;
    QMap<QString, int> saved;
    int queued = 0;
    bool operator==(const SavedLinks &) const = default;
};

QString songSummary(const MediaItem &item) {
    const auto duration = QStringLiteral("%1:%2")
                              .arg(item.durationMs / 60000)
                              .arg(item.durationMs / 1000 % 60, 2, 10, QLatin1Char('0'));
    return QStringList{item.title, item.author, duration}.join(QStringLiteral(" · "));
}

enum class QueueMode { Play, Append, Next };

struct QueueAction {
    Tracks tracks;
    QueueMode mode;
    int playIndex = 0;
};

struct VideoProbe {
    std::optional<VideoPairing> pairing;
    QString error;
};

struct Update {
    QString error;
    std::optional<Track> replacement;
};

struct ReferenceUpdate {
    MediaItem replacement;
    QString originalId;
    QString originalRevision;

    bool matches(const MediaItem &row) const {
        return row.kind == Kind::LocalAudio && row.id == originalId &&
               (originalRevision.isEmpty() || row.extra.value("revision") == originalRevision);
    }
};

ReferenceUpdate editedSong(const Track &original, const MediaItem &replacement) {
    const auto before = localItem(original);
    return {replacement, before.id, before.extra.value("revision").toString()};
}

struct SingleEdit {
    Track original;
    quint64 owner = 0;
    std::stop_source stop;
    QFuture<Update> pending;
    std::shared_ptr<std::atomic_bool> started = std::make_shared<std::atomic_bool>(false);
};

struct AlbumBatch {
    AlbumChanges changes;
    quint64 owner = 0;
    QPointer<QProgressDialog> progress;
    std::stop_source stop;
    QFuture<Update> pending;
    std::shared_ptr<std::atomic_bool> started;
    qsizetype next = 0;
    QHash<QUrl, ReferenceUpdate> saved;
    QStringList errors;
};

template <class Operation> Update updateFile(const QString &path, const QString &root, Operation operation) {
    Update result;
    if (operation(&result.error)) {
        result.replacement = readMetadata(path, &result.error);
        if (result.replacement)
            result.replacement->root = root;
        else
            result.error = QObject::tr("The file was saved but could not be reloaded. %1").arg(result.error);
    }
    return result;
}

template <class Job, class Done> auto background(QObject *context, Job job, Done done) {
    using Value = std::invoke_result_t<Job>;
    auto *watcher = new QFutureWatcher<Value>(context);
    QObject::connect(watcher, &QFutureWatcher<Value>::finished, context, [watcher, done = std::move(done)] {
        watcher->deleteLater();
        if (!watcher->isCanceled())
            done(watcher->future().takeResult());
    });
    watcher->setFuture(QtConcurrent::run(std::move(job)));
    return watcher->future();
}

Items media(const Tracks &tracks) {
    Items items;
    items.reserve(tracks.size());
    for (const auto &track : tracks)
        items.append(localItem(track));
    return items;
}

class Library final : public QObject {
  public:
    explicit Library(App &application, LibraryWidget *widget)
        : QObject(&application), app(application), store(application.store()), view(widget),
          index(QDir(store.root()).filePath("library")), catalog(store) {
        index.setPrivateDirectory(store.root());
        app.setLocalValidator([guard = QPointer<Library>(this)](const MediaItem &item) {
            return guard && guard->authorized(item);
        });
        PlaybackSources::forApp(app).localVideo =
            [guard = QPointer<Library>(this)](const MediaItem &item) -> std::optional<Source> {
            return guard ? guard->pairedVideo(item) : std::nullopt;
        };
        PlaybackSources::forApp(app).localSong =
            [guard = QPointer<Library>(this)](const MediaItem &item) -> std::optional<MediaItem> {
            if (!guard || guard->index.scanning())
                return {};
            const auto *track = guard->catalog.match(item);
            if (!track || !guard->current(*track))
                return {};
            return localItem(*track);
        };
        connect(view, &QObject::destroyed, this, [this] {
            view.clear();
            interruptEdits();
            index.cancel();
        });
        connect(QCoreApplication::instance(), &QCoreApplication::aboutToQuit, this, &Library::interruptEdits);
        connect(&store, &Store::profileAboutToChange, this, [this] {
            interruptEdits();
            ++profileEpoch;
            cancelQueueActions();
        });
        connect(&app, &App::queueChanged, this, [this] {
            if (!changingQueue)
                cancelQueueActions();
        });
        connect(&store, &Store::profileChanged, this, [this] {
            if (view)
                view->resetProfileView();
            loadProfile();
            emit PlaybackSources::forApp(app).localVideoChanged();
        });
        connect(&app, &App::localImageRequested, this, &Library::cover);
        connect(&app, &App::windowRequested, this, &Library::windowCommand);
        connect(&index, &LibraryIndex::scanningChanged, view, &LibraryWidget::setScanning);
        connect(&index, &LibraryIndex::scanningChanged, this, [this](bool active) {
            if (!active)
                shufflePending = false;
        });
        connect(&index, &LibraryIndex::progress, view, &LibraryWidget::setProgress);
        connect(&index, &LibraryIndex::error, view, &LibraryWidget::showError);
        connect(&index, &LibraryIndex::changed, this, [this] { publish(true); });
        connect(&index, &LibraryIndex::foldersChanged, this, &Library::folders);
        connect(view, &LibraryWidget::addFolderRequested, &index, &LibraryIndex::addFolder);
        connect(view, &LibraryWidget::removeFolderRequested, this, [this](const QString &path) {
            cancelQueueActions();
            index.removeFolder(path);
        });
        connect(view, &LibraryWidget::refreshRequested, &index, &LibraryIndex::refresh);
        connect(view, &LibraryWidget::cancelRequested, &index, &LibraryIndex::cancel);
        connect(view, &LibraryWidget::automaticScanRequested, &index, &LibraryIndex::setAutomaticScan);
        connect(view, &LibraryWidget::setArtworkEnabledRequested, this,
                [this](bool enabled) { store.setSetting(artworkKey, enabled); });
        connect(&store, &Store::settingChanged, this, [this](const QString &key) {
            if (view && key == artworkKey)
                loadArtworkPreference();
        });
        connect(view, &LibraryWidget::hideRequested, this, [this](const Tracks &rows) {
            catalog.hide(rows);
            visibilityChanged();
        });
        connect(view, &LibraryWidget::excludeRequested, this, [this](const QString &folder) {
            catalog.exclude(folder);
            visibilityChanged();
        });
        connect(view, &LibraryWidget::hideExplicitRequested, this, [this](bool hide) {
            catalog.hideExplicit(hide);
            visibilityChanged();
        });
        connect(view, &LibraryWidget::restoreRequested, this, [this] {
            if (catalog.restore(view))
                visibilityChanged();
        });
        connect(view, &LibraryWidget::tagSeparatorsChanged, this,
                [this](const QString &value) { store.setSetting(separatorsKey, value); });
        connect(view, &LibraryWidget::sortingChanged, this, [this](int column, Qt::SortOrder order) {
            store.setSetting("localMusicSort",
                             QVariantMap{{"column", column}, {"descending", order == Qt::DescendingOrder}});
        });
        connect(view, &LibraryWidget::playRequested, this, &Library::play);
        connect(view, &LibraryWidget::queueRequested, this,
                [this](const Tracks &tracks) { queue({tracks, QueueMode::Append}); });
        connect(view, &LibraryWidget::playNextRequested, this,
                [this](const Tracks &tracks) { queue({tracks, QueueMode::Next}); });
        connect(view, &LibraryWidget::importRequested, this, &Library::importList);
        connect(view, &LibraryWidget::exportRequested, this, &Library::exportList);
        connect(view, &LibraryWidget::savePlaylistRequested, this,
                [this](const Tracks &rows) { savePlaylist(rows, {}); });
        connect(view, &LibraryWidget::infoRequested, this, [this](const Track &track) {
            if (current(track))
                showTrackInfo(view, track, showArtwork);
        });
        connect(view, &LibraryWidget::lyricsRequested, this, &Library::lyrics);
        connect(view, &LibraryWidget::pairVideoRequested, this, [this](const Track &track) {
            if (current(track))
                choosePairing(localItem(track));
            else
                app.notice(tr("This song changed. Refresh the library before pairing a video."));
        });
        connect(view, &LibraryWidget::editRequested, this, &Library::edit);
        connect(view, &LibraryWidget::editAlbumRequested, this, &Library::editAlbum);
        connect(view, &LibraryWidget::renameRequested, this, &Library::rename);
        connect(view, &LibraryWidget::repairRequested, this, &Library::repair);
        connect(view, &LibraryWidget::repairSavedRequested, this, &Library::repairSaved);
        folders();
        loadProfile();
    }

    std::optional<Track> lyricTrack() const {
        const auto item = activeTrack();
        if (!view || item.kind != Kind::LocalAudio || !authorized(item))
            return {};
        const auto *track = find(item.url.toLocalFile());
        if (item.extra.contains("cuePath")) {
            const auto clip = std::find_if(clips.cbegin(), clips.cend(), [&](const auto &row) {
                return row.path == item.url.toLocalFile() && localId(row) == item.id;
            });
            track = clip == clips.cend() ? nullptr : &*clip;
        }
        if (!track || localId(*track) != item.id || !current(*track))
            return {};
        return *track;
    }

    ~Library() override {
        if (single)
            single->stop.request_stop();
        if (album)
            album->stop.request_stop();
    }

  private:
    App &app;
    Store &store;
    QPointer<LibraryWidget> view;
    LibraryIndex index;
    LocalCatalog catalog;
    Tracks clips;
    QHash<QString, QString> updatedPaths;
    quint64 generation = 0;
    quint64 playEpoch = 0;
    quint64 lyricsEpoch = 0;
    QQueue<QueueAction> requests;
    bool changingQueue = false;
    quint64 profileEpoch = 0;
    bool showArtwork = true;
    quint64 artworkEpoch = 0;
    bool updating = false;
    std::optional<SingleEdit> single;
    std::optional<AlbumBatch> album;
    bool shufflePending = false;
    QVariantMap moves;

    void folders() {
        if (!view)
            return;
        view->setFolders(index.folders());
        view->setAutomaticScan(index.automaticScan());
    }

    void loadArtworkPreference() {
        ++artworkEpoch;
        showArtwork = store.setting(artworkKey, true).toBool();
        view->setArtworkEnabled(showArtwork);
    }

    void loadProfile() {
        if (!view)
            return;
        QString error;
        if (!purgePlaylists(store, &error))
            app.notice(error);
        loadArtworkPreference();
        view->setTagSeparators(store.setting(separatorsKey).toString());
        moves = store.setting(moveKey).toMap();
        updatedPaths.clear();
        catalog.loadProfile();
        const auto sort = store.setting("localMusicSort").toMap();
        view->setSorting(sort.value("column", 0).toInt(),
                         sort.value("descending").toBool() ? Qt::DescendingOrder : Qt::AscendingOrder);
        publish(false);
    }

    void visibilityChanged() {
        cancelQueueActions();
        publish(false);
    }

    const Track *find(const QString &path) const {
        return catalog.find(path);
    }

    bool authorized(const MediaItem &item) const {
        return catalog.allows(item) && !index.isPrivatePath(item.url.toLocalFile()) &&
               !index.isPrivatePath(item.extra.value("cuePath").toString()) &&
               matchesFile(item, index.folders());
    }

    bool current(const Track &track) const {
        const auto *saved = find(track.path);
        return view && saved && saved->revision == track.revision &&
               (!track.isCue() || catalog.allowsClip(track)) &&
               matchesFile(localItem(track), index.folders());
    }

    void publish(bool scanned) {
        if (!view)
            return;
        const auto revision = ++generation;
        catalog.reset(index.tracks());
        const auto active = activeTrack();
        if (active.extra.value("libraryPath").toBool()) {
            if (!authorized(active))
                emit PlaybackSources::forApp(app).localVideoChanged();
            else if (!active.extra.contains("cuePath"))
                refreshLocalLyricDisplays(app);
        }
        const auto &tracks = catalog.tracks();
        auto paths = index.collectionFiles();
        paths.removeIf([this](const QString &path) { return !catalog.allowsCollection(path); });
        const bool hasCollections = !paths.isEmpty() && !tracks.isEmpty();
        if (!hasCollections || !scanned) {
            clips.clear();
            view->setTracks(tracks);
        }
        view->setHideExplicit(catalog.hidesExplicit());
        view->setHiddenCount(catalog.hiddenCount());
        auto pending = moves;
        if (scanned) {
            for (const auto &move : index.moves()) {
                if (updatedPaths.value(move.previousPath) == move.currentPath)
                    continue;
                if (const auto *track = find(move.currentPath))
                    pending.insert(move.previousPath, localItem(*track).toJson().toVariantMap());
            }
            updatedPaths.clear();
        }
        const auto report = index.report();
        view->setScanReport(report);
        for (auto it = pending.begin(); it != pending.end();) {
            const auto offered = MediaItem::fromJson(QJsonObject::fromVariantMap(it.value().toMap()));
            const auto *destination = find(offered.url.toLocalFile());
            const bool replaced = destination && localItem(*destination).extra.value("revision") !=
                                                     offered.extra.value("revision");
            if (find(it.key()) || replaced ||
                (!destination && scanned && report.unavailableFolders.isEmpty()))
                it = pending.erase(it);
            else
                ++it;
        }
        if (pending != moves) {
            moves = pending;
            store.setSetting(moveKey, moves);
        }
        view->setRepairCount(int(moves.size()));
        if (shufflePending && scanned)
            shuffle();
        if (!report.unavailableFolders.isEmpty())
            view->showError(tr("Some folders are unavailable. Reconnect them and refresh."));
        else if (report.invalid)
            view->showError(tr("Skipped %n unreadable audio file(s).", nullptr, report.invalid));
        if (!hasCollections) {
            view->setPlaylists({});
            return;
        }
        background(
            this, [paths, tracks] { return readCollections(paths, tracks); },
            [this, revision](CollectionResult result) {
                if (!view || generation != revision)
                    return;
                clips = std::move(result.cues);
                clips.removeIf([this](const Track &clip) { return !catalog.allowsClip(clip); });
                if (!clips.isEmpty()) {
                    auto all = catalog.tracks();
                    all.append(clips);
                    view->setTracks(all);
                } else {
                    view->setTracks(catalog.tracks());
                }
                view->setPlaylists(result.playlists);
                if (activeTrack().extra.contains("cuePath"))
                    refreshLocalLyricDisplays(app);
                if (result.unreadable)
                    view->showError(tr("Skipped %n unreadable playlist or CUE file(s).", nullptr,
                                       int(result.unreadable)));
            });
    }

    void play(const Tracks &tracks, int selected) {
        if (selected < 0 || selected >= tracks.size())
            return;
        if (!current(tracks.at(selected))) {
            view->showError(tr("This track has changed. Refresh the folder."));
            return;
        }
        cancelQueueActions();
        queue({tracks, QueueMode::Play, selected});
    }

    void queue(QueueAction action) {
        if (action.tracks.isEmpty())
            return;
        requests.enqueue(std::move(action));
        if (requests.size() == 1)
            prepareQueue();
    }

    void cancelQueueActions() {
        ++playEpoch;
        requests.clear();
        shufflePending = false;
    }

    void prepareQueue() {
        const auto token = playEpoch;
        background(
            this,
            [action = requests.head()] {
                if (action.mode != QueueMode::Play) {
                    for (const auto &track : action.tracks) {
                        if (fileRevision(track.path) != track.revision ||
                            (track.isCue() &&
                             (!track.cueRevision || fileRevision(track.cuePath) != track.cueRevision)))
                            return Items{};
                    }
                }
                return media(action.tracks);
            },
            [this, token](const Items &items) {
                if (!view || token != playEpoch)
                    return;
                const auto action = requests.dequeue();
                const bool next = action.mode == QueueMode::Next;
                const bool start = action.mode == QueueMode::Play || (next && app.queue().isEmpty());
                if (items.isEmpty() || (start && !current(action.tracks.at(action.playIndex)))) {
                    view->showError(tr("A selected track has changed. Refresh the folder."));
                } else {
                    QScopedValueRollback guard(changingQueue, true);
                    if (start)
                        app.playQueue(items, action.playIndex);
                    else {
                        app.enqueue(items, next);
                        if (token != playEpoch)
                            return;
                        app.notice(next ? tr("Playing %n track(s) next.", nullptr, int(items.size()))
                                        : tr("Added %n track(s) to the queue.", nullptr, int(items.size())));
                    }
                }
                if (!requests.isEmpty() && token == playEpoch)
                    prepareQueue();
            });
    }

    void shuffle() {
        shufflePending = false;
        auto tracks = catalog.tracks();
        if (tracks.isEmpty()) {
            if (!index.folders().isEmpty() && index.scanning())
                shufflePending = true;
            else
                app.notice(tr("Add a music folder to shuffle local tracks."));
            return;
        }
        std::shuffle(tracks.begin(), tracks.end(), *QRandomGenerator::global());
        play(tracks, 0);
    }

    MediaItem activeTrack() const {
        const auto &source = app.source();
        const auto &active = app.state().item;
        if (active.kind == Kind::Song && active.isPublic && source.item.key() == active.key() &&
            source.extra.contains("localTrack"))
            return MediaItem::fromJson(source.extra.value("localTrack").toObject());
        return active;
    }

    std::optional<Source> pairedVideo(const MediaItem &track) {
        if (!view || !authorized(track)) {
            app.notice(tr("The song is unavailable in this profile. Check your local music folders."));
            return {};
        }
        QString error;
        const auto saved = VideoPairings(store.profileDir()).get(track.id, &error);
        if (!saved) {
            app.notice(error.isEmpty()
                           ? tr("Choose “Pair or edit local video…” to add a video for this song.")
                           : error);
            return {};
        }
        if (index.isPrivatePath(saved->path)) {
            app.notice(tr("Choose a video outside Videre’s private storage."));
            return {};
        }
        auto source = openVideo(*saved, &error);
        if (!source)
            app.notice(error);
        return source;
    }

    void savePairing(const MediaItem &track, const std::optional<VideoPairing> &previous,
                     const std::optional<VideoPairing> &updated) {
        if (!authorized(track)) {
            app.notice(tr("This song changed or is no longer available in this profile."));
            return;
        }
        QString error;
        if (!VideoPairings(store.profileDir()).replace(track.id, previous, updated, &error)) {
            app.notice(error);
            return;
        }
        if (track.id == activeTrack().id)
            emit PlaybackSources::forApp(app).localVideoChanged();
        app.notice(updated ? tr("Saved the video pairing for %1.").arg(track.title)
                           : tr("Removed the video pairing for %1.").arg(track.title));
    }

    void choosePairing(const MediaItem &track) {
        if (!authorized(track)) {
            app.notice(tr("Choose an available local song to pair a music video."));
            return;
        }
        QString error;
        const auto previous = VideoPairings(store.profileDir()).get(track.id, &error);
        if (!error.isEmpty()) {
            app.notice(error);
            return;
        }
        const auto owner = profileEpoch;
        const auto choice = chooseVideo(view, track.title, previous);
        if (!choice || !view || owner != profileEpoch)
            return;
        if (choice->path.isEmpty()) {
            savePairing(track, previous, {});
            return;
        }
        if (index.isPrivatePath(choice->path)) {
            app.notice(tr("Choose a video outside Videre’s private storage."));
            return;
        }
        if (previous && !choice->selectedFile && previous->path == choice->path) {
            auto updated = *previous;
            updated.offsetMs = choice->offsetMs;
            savePairing(track, previous, updated);
            return;
        }
        background(
            this,
            [selection = *choice] {
                VideoProbe result;
                qint64 duration = 0;
                const auto revision = inspectVideo(selection.path, &result.error, &duration);
                if (revision)
                    result.pairing = VideoPairing{selection.path, *revision, selection.offsetMs, duration};
                return result;
            },
            [this, owner, track, previous](const VideoProbe &result) {
                if (!view || owner != profileEpoch)
                    return;
                if (!result.pairing)
                    app.notice(result.error);
                else
                    savePairing(track, previous, result.pairing);
            });
    }

    void windowCommand(const QString &command) {
        if (!view)
            return;
        if (command == "deleted-playlists") {
            QString error;
            if (!purgePlaylists(store, &error))
                app.notice(error);
            else
                showDeletedPlaylists(app, view);
        } else if (command == "shuffle-local-music") {
            shuffle();
        } else if (command == "local-video-pair") {
            choosePairing(activeTrack());
        } else if (command == "local-lyrics") {
            if (const auto track = lyricTrack())
                lyrics(*track);
            else
                app.notice(tr("Choose an indexed song to open local lyrics."));
        }
    }

    void cover(quint64 id, const MediaItem &item, const QSize &size) {
        const auto *track = find(item.url.toLocalFile());
        if (!view || !showArtwork || !track || (!track->embeddedArt && track->coverPath.isEmpty()) ||
            !matchesFile(item, index.folders())) {
            emit app.imageReady(id, {});
            return;
        }
        const auto revision = generation;
        const auto epoch = artworkEpoch;
        background(
            this,
            [track = *track, side = std::clamp(std::max(size.width(), size.height()), 1, 1024)] {
                return readArtwork(track, side);
            },
            [this, id, revision, epoch](const QImage &image) {
                emit app.imageReady(id, view && showArtwork && revision == generation && epoch == artworkEpoch
                                            ? image
                                            : QImage{});
            });
    }

    void lyrics(Track track) {
        if (!current(track)) {
            app.notice(tr("Refresh the folder to open lyrics for this song."));
            return;
        }
        const auto owner = profileEpoch;
        const auto token = ++lyricsEpoch;
        background(
            this, [track] { return localLyrics(track); },
            [this, track, owner, token](const LocalLyrics &result) {
                if (profileEpoch != owner || token != lyricsEpoch || !current(track))
                    return;
                showLyrics(
                    view, app, track, result,
                    [this, owner, track] { return owner == profileEpoch && current(track); },
                    [this, track](const QString &text, std::function<void(bool)> done) {
                        update(
                            track,
                            [track, text](QString *error, std::stop_token stop) {
                                return writeEmbeddedLyrics(track, text, error, stop);
                            },
                            {}, std::move(done));
                    });
            });
    }

    void savePlaylist(const Tracks &rows, const QString &suggested) {
        if (rows.isEmpty())
            return;
        const auto owner = profileEpoch;
        const auto revision = generation;
        const auto name = QInputDialog::getText(view, tr("Save playlist"), tr("Playlist name"),
                                                QLineEdit::Normal, suggested)
                              .trimmed();
        if (name.isEmpty() || profileEpoch != owner || generation != revision)
            return;
        if (!recovery::validName(name)) {
            app.notice(tr("Choose a single-line playlist name of up to 256 characters."));
            return;
        }
        const auto profile = store.profileId();
        auto playlists = store.items("playlists");
        const auto requested = recovery::activePrefix + name;
        QString collection;
        bool needsHeader = true;
        const auto ambiguous = tr("More than one playlist matches this name. Choose a different name.");
        for (const auto &header : std::as_const(playlists)) {
            if (header.id.compare(requested, Qt::CaseInsensitive) != 0)
                continue;
            if (!needsHeader) {
                app.notice(ambiguous);
                return;
            }
            collection = header.id;
            needsHeader = false;
        }
        for (const auto &key : store.collections()) {
            if (!key.startsWith(recovery::activePrefix) || key.compare(requested, Qt::CaseInsensitive) != 0)
                continue;
            if (!collection.isEmpty() && collection != key) {
                app.notice(ambiguous);
                return;
            }
            collection = key;
        }
        const bool exists = !collection.isEmpty();
        if (!exists)
            collection = requested;
        const auto title = collection.mid(recovery::activePrefix.size());
        if (exists) {
            QMessageBox confirm(QMessageBox::Question, tr("Replace playlist"),
                                tr("Replace the songs in “%1”?").arg(title),
                                QMessageBox::Yes | QMessageBox::Cancel, view);
            confirm.setTextFormat(Qt::PlainText);
            confirm.setDefaultButton(QMessageBox::Cancel);
            connect(&store, &Store::profileAboutToChange, &confirm, &QMessageBox::reject);
            connect(&store, &Store::collectionChanged, &confirm, [&](const QString &changed) {
                if (changed == "playlists" || changed.compare(collection, Qt::CaseInsensitive) == 0)
                    confirm.reject();
            });
            if (confirm.exec() != QMessageBox::Yes || owner != profileEpoch || revision != generation)
                return;
        }
        const auto stale =
            tr("A selected file changed or is unavailable. Refresh the library and try again.");
        for (const auto &track : rows) {
            const auto *song = find(track.path);
            if (!song || song->revision != track.revision || (track.isCue() && !catalog.allowsClip(track))) {
                app.notice(stale);
                return;
            }
        }
        if (needsHeader) {
            MediaItem playlist;
            playlist.kind = Kind::Playlist;
            playlist.title = title;
            playlist.id = collection;
            playlists.prepend(playlist);
        }
        const auto changed = std::make_shared<bool>(false);
        const auto guard =
            connect(&store, &Store::collectionChanged, this, [collection, changed](const QString &key) {
                if (key == "playlists" || key.compare(collection, Qt::CaseInsensitive) == 0)
                    *changed = true;
            });
        background(
            this,
            [rows, folders = index.folders()] {
                Items items;
                items.reserve(rows.size());
                for (const auto &track : rows) {
                    auto item = localItem(track);
                    if (!matchesFile(item, folders))
                        return Items{};
                    items.append(std::move(item));
                }
                return items;
            },
            [this, owner, revision, profile, collection, title, needsHeader, playlists, changed, guard, stale,
             rows](const Items &items) {
                disconnect(guard);
                if (!view || owner != profileEpoch)
                    return;
                if (revision != generation || *changed) {
                    app.notice(tr("The library or playlist changed. Save the playlist again."));
                    return;
                }
                const auto outdated = [](const Track &track) {
                    return fileRevision(track.path) != track.revision ||
                           (track.isCue() && fileRevision(track.cuePath) != track.cueRevision);
                };
                if (items.isEmpty() || std::any_of(rows.cbegin(), rows.cend(), outdated)) {
                    app.notice(stale);
                    return;
                }
                QMap<QString, Items> changes{{collection, items}};
                if (needsHeader)
                    changes.insert("playlists", playlists);
                QString error;
                const auto saved = store.replaceCollections(profile, changes, &error);
                if (owner == profileEpoch)
                    app.notice(saved ? tr("Saved %n track(s) to %1.", nullptr, int(items.size())).arg(title)
                                     : error);
            });
    }

    void importList() {
        const auto owner = profileEpoch;
        const auto path = QFileDialog::getOpenFileName(view, tr("Import local playlist"), {},
                                                       tr("Playlists (*.m3u *.m3u8 *.pls)"));
        if (path.isEmpty() || !view || owner != profileEpoch)
            return;
        if (catalog.tracks().isEmpty()) {
            view->showError(tr("Add a music folder before importing a playlist."));
            return;
        }
        const auto revision = generation;
        background(
            this, [path, tracks = catalog.tracks()] { return readCollections({path}, tracks, true); },
            [this, path, owner, revision](const CollectionResult &result) {
                if (!view || profileEpoch != owner || generation != revision)
                    return;
                if (result.preview.isEmpty()) {
                    view->showError(tr("Choose a readable local M3U, M3U8 or PLS playlist."));
                    return;
                }
                PlaylistReview review(view, result.preview, catalog.tracks());
                connect(&store, &Store::profileAboutToChange, &review, &QDialog::reject);
                connect(&index, &LibraryIndex::changed, &review, &QDialog::reject);
                if (review.exec() != QDialog::Accepted || !view || owner != profileEpoch ||
                    revision != generation)
                    return;
                Tracks rows;
                for (const auto &member : review.selectedPaths()) {
                    const auto *track = find(member);
                    if (!track) {
                        view->showError(tr("The music library changed. Import the playlist again."));
                        return;
                    }
                    rows.append(*track);
                }
                savePlaylist(rows, QFileInfo(path).completeBaseName());
            });
    }

    void exportList(Tracks rows) {
        const auto owner = profileEpoch;
        const auto revision = generation;
        const auto skipped = rows.removeIf([](const Track &track) { return track.isCue(); });
        if (rows.isEmpty()) {
            view->showError(tr("Virtual CUE tracks cannot be represented by a file playlist."));
            return;
        }
        if (skipped && QMessageBox::question(
                           view, tr("Export playlist"),
                           tr("Skip %n virtual CUE track(s) and export full songs?", nullptr, int(skipped)),
                           QMessageBox::Yes | QMessageBox::Cancel, QMessageBox::Cancel) != QMessageBox::Yes)
            return;
        const auto relative = tr("Relative paths (*.m3u8)");
        const auto portable = tr("Music folder paths (*.m3u8)");
        const auto absolute = tr("Absolute Linux paths (*.m3u8)");
        const auto windows = tr("Windows relative paths (*.m3u8)");
        const auto filters = QStringList{relative, portable, absolute, windows}.join(";;");
        QString filter = relative;
        auto path = QFileDialog::getSaveFileName(view, tr("Export playlist"), "Playlist.m3u8", filters,
                                                 &filter, QFileDialog::DontConfirmOverwrite);
        if (path.isEmpty() || owner != profileEpoch || revision != generation)
            return;
        if (!path.endsWith(".m3u8", Qt::CaseInsensitive))
            path += ".m3u8";
        const auto approved = fileRevision(path, true);
        if (approved && QMessageBox::question(view, tr("Replace playlist"), tr("Replace %1?").arg(path),
                                              QMessageBox::Yes | QMessageBox::Cancel,
                                              QMessageBox::Cancel) != QMessageBox::Yes)
            return;
        if (owner != profileEpoch || revision != generation)
            return;
        auto style = PlaylistPathStyle::Relative;
        if (filter == portable)
            style = PlaylistPathStyle::MusicFolder;
        else if (filter == absolute)
            style = PlaylistPathStyle::Absolute;
        else if (filter == windows)
            style = PlaylistPathStyle::Windows;
        const auto data = exportPlaylist(rows, path, style);
        if (!data) {
            view->showError(tr("These tracks cannot be exported within the playlist format limits."));
            return;
        }
        QString error;
        if (!writeDocument(path, *data, approved, &error))
            view->showError(error);
        else
            app.notice(tr("Saved the playlist to %1.").arg(path));
    }

    void edit(Track track) {
        const auto owner = profileEpoch;
        if (updating || !current(track) || track.isCue())
            return;
        auto change = editTrackDialog(view, track);
        if (!change || owner != profileEpoch)
            return;
        update(track, [track, change = std::move(*change)](QString *error, std::stop_token stop) {
            return writeTagsAndArtwork(track, change.track, change.artwork, error, stop);
        });
    }

    void editAlbum(const Tracks &selection) {
        if (updating || !view)
            return;
        Tracks tracks;
        QSet<QString> paths;
        for (const auto &row : selection) {
            if (row.isCue() || !row.path.endsWith(".mp3", Qt::CaseInsensitive) || paths.contains(row.path))
                continue;
            const auto *saved = find(row.path);
            if (saved && saved->revision == row.revision) {
                paths.insert(row.path);
                tracks.append(*saved);
            }
        }
        if (tracks.isEmpty()) {
            app.notice(tr("Choose MP3 files from the current library."));
            return;
        }
        const auto owner = profileEpoch;
        auto changes = editAlbumDialog(view, tracks);
        if (!view || updating || owner != profileEpoch || !changes || changes->isEmpty())
            return;
        auto *progress =
            new QProgressDialog(tr("Saving MP3 tags…"), tr("Stop"), 0, int(changes->size()), view);
        progress->setObjectName("albumEditProgress");
        progress->setWindowTitle(tr("Edit selected MP3 tags"));
        progress->setAutoClose(false);
        progress->setAutoReset(false);
        progress->setValue(0);
        updating = true;
        auto &batch = album.emplace();
        batch.changes = std::move(*changes);
        batch.owner = owner;
        batch.progress = progress;
        connect(progress, &QProgressDialog::canceled, this, [stop = batch.stop] { stop.request_stop(); });
        progress->show();
        QMetaObject::invokeMethod(this, &Library::saveNextSong, Qt::QueuedConnection);
    }

    void interruptEdits() {
        if (single) {
            auto edit = std::move(*single);
            single.reset();
            edit.stop.request_stop();
            if (edit.owner == profileEpoch && edit.started->load()) {
                const auto result = edit.pending.result();
                if (result.replacement) {
                    const auto item = localItem(*result.replacement);
                    if (authorized(item))
                        reconcile(edit.original.path, editedSong(edit.original, item), true);
                }
            }
            updating = false;
        }
        if (!album)
            return;
        album->stop.request_stop();
        if (album->owner != profileEpoch)
            return;
        if (album->started && album->started->load()) {
            const auto result = album->pending.result();
            album->started.reset();
            if (result.replacement) {
                const auto item = localItem(*result.replacement);
                if (authorized(item)) {
                    const auto &track = album->changes.at(album->next - 1).original;
                    const auto change = editedSong(track, item);
                    album->saved.insert(item.url, change);
                    if (!view)
                        replaceLiveReferences(item.url, change);
                }
            }
        }
        if (album->owner == profileEpoch)
            replaceReferences(std::exchange(album->saved, {}), true);
    }

    void saveNextSong() {
        auto &batch = *album;
        if (view && batch.progress && batch.owner == profileEpoch && !batch.progress->wasCanceled() &&
            !batch.stop.stop_requested() && batch.next < batch.changes.size()) {
            batch.progress->setValue(int(batch.next));
            const auto &change = batch.changes.at(batch.next++);
            if (!current(change.original)) {
                batch.errors.append(tr("%1 — file changed or became unavailable.").arg(change.original.path));
                QMetaObject::invokeMethod(this, &Library::saveNextSong, Qt::QueuedConnection);
                return;
            }
            batch.started = std::make_shared<std::atomic_bool>(false);
            batch.pending = background(
                this,
                [change, token = batch.stop.get_token(), started = batch.started] {
                    started->store(true);
                    return updateFile(change.original.path, change.original.root, [&](QString *error) {
                        return writeTagsAndArtwork(change.original, change.edit.track, change.edit.artwork,
                                                   error, token);
                    });
                },
                [this](const Update &result) {
                    auto &batch = *album;
                    batch.started.reset();
                    if (view && batch.owner == profileEpoch) {
                        const auto &track = batch.changes.at(batch.next - 1).original;
                        const auto item = result.replacement ? localItem(*result.replacement) : MediaItem{};
                        if (result.replacement && authorized(item)) {
                            const auto change = editedSong(track, item);
                            batch.saved.insert(item.url, change);
                            replaceLiveReferences(item.url, change);
                        } else if (!batch.stop.stop_requested()) {
                            const auto error = result.error.isEmpty() ? tr("The updated song is unavailable.")
                                                                      : result.error;
                            batch.errors.append(tr("%1 — %2").arg(track.path, error));
                        }
                    }
                    QMetaObject::invokeMethod(this, &Library::saveNextSong, Qt::QueuedConnection);
                });
            return;
        }
        if (batch.progress) {
            batch.progress->hide();
            batch.progress->deleteLater();
        }
        auto finished = std::move(batch);
        album.reset();
        updating = false;
        if (view &&
            (!finished.saved.isEmpty() || !finished.errors.isEmpty() || finished.owner != profileEpoch))
            index.refresh();
        if (!view || finished.owner != profileEpoch)
            return;
        replaceReferences(finished.saved);
        if (!view || finished.owner != profileEpoch)
            return;
        const auto count = finished.saved.size();
        if (count == finished.changes.size()) {
            app.notice(tr("Updated %n MP3 file(s).", nullptr, int(count)));
            return;
        }
        const auto skipped = finished.changes.size() - count - finished.errors.size();
        const auto message = tr("Updated %1 of %2 files. Skipped %3. Failed %4.")
                                 .arg(count)
                                 .arg(finished.changes.size())
                                 .arg(skipped)
                                 .arg(finished.errors.size());
        auto *results =
            new QMessageBox(finished.errors.isEmpty() ? QMessageBox::Information : QMessageBox::Warning,
                            tr("Edit selected MP3 tags"), message, QMessageBox::Ok, view);
        results->setObjectName("albumEditResults");
        results->setAttribute(Qt::WA_DeleteOnClose);
        if (!finished.errors.isEmpty())
            results->setDetailedText(finished.errors.join('\n'));
        results->open();
    }

    void rename(Track track) {
        const auto owner = profileEpoch;
        if (updating || !current(track) || track.isCue())
            return;
        const auto name = renameTrackDialog(view, track);
        if (!name || owner != profileEpoch)
            return;
        const auto path = QFileInfo(track.path).dir().filePath(*name);
        update(
            track,
            [track, name = *name](QString *error, std::stop_token stop) {
                return renameTrack(track, name, error, stop);
            },
            path);
    }

    template <class Operation>
    void update(const Track &track, Operation operation, QString path = {},
                std::function<void(bool)> done = {}) {
        if (updating || !current(track) || track.isCue()) {
            app.notice(tr("This song is busy or has changed. Refresh and try again."));
            if (done)
                done(false);
            return;
        }
        if (path.isEmpty())
            path = track.path;
        const auto owner = profileEpoch;
        updating = true;
        auto &edit = single.emplace();
        edit.owner = owner;
        edit.original = track;
        const auto stop = edit.stop.get_token();
        edit.pending = background(
            this,
            [operation = std::move(operation), path, root = track.root, stop, started = edit.started] {
                started->store(true);
                if (stop.stop_requested())
                    return Update{};
                return updateFile(path, root, [&](QString *error) { return operation(error, stop); });
            },
            [this, owner, track, stop, done = std::move(done)](const Update &result) {
                if (stop.stop_requested()) {
                    if (view && result.replacement)
                        index.refresh();
                    return;
                }
                single.reset();
                updating = false;
                if (!view)
                    return;
                bool success = false;
                if (owner == profileEpoch) {
                    if (result.replacement && matchesFile(localItem(*result.replacement), index.folders())) {
                        if (track.path != result.replacement->path)
                            updatedPaths.insert(track.path, result.replacement->path);
                        const auto warning =
                            reconcile(track.path, editedSong(track, localItem(*result.replacement)));
                        success = owner == profileEpoch;
                        if (success) {
                            auto message =
                                tr("Updated %1.").arg(QFileInfo(result.replacement->path).fileName());
                            if (!warning.isEmpty())
                                message += ' ' + warning;
                            app.notice(message);
                        }
                    } else {
                        app.notice(result.error.isEmpty() ? tr("The updated song is unavailable.")
                                                          : result.error);
                    }
                }
                index.refresh();
                if (done)
                    done(success);
            });
    }

    bool activeFile(const QUrl &url) const {
        const auto status = app.state().status;
        return status != PlaybackStatus::Stopped && status != PlaybackStatus::Error &&
               (activeTrack().url == url || app.source().url == url);
    }

    std::optional<SavedLinks> savedLinks(const MediaItem &song) const {
        SavedLinks links;
        auto count = [&](const Items &rows, int &total) {
            for (const auto &item : rows) {
                if (item.url != song.url || !item.extra.value("libraryPath").toBool() ||
                    item.extra.contains("cuePath"))
                    continue;
                const auto revision = item.extra.value("revision").toString();
                if (item.kind != Kind::LocalAudio || item.id != song.id || revision.isEmpty())
                    return false;
                if (revision == song.extra.value("revision").toString())
                    continue;
                if (links.revision.isEmpty()) {
                    links.revision = revision;
                    links.previous = songSummary(item);
                } else if (revision != links.revision) {
                    return false;
                }
                ++total;
            }
            return true;
        };
        if (!count(app.queue(), links.queued))
            return {};
        if (links.queued && std::any_of(app.queue().cbegin(), app.queue().cend(), [&](const auto &row) {
                return row.url == song.url && row.extra.value("libraryPath").toBool() &&
                       !row.extra.contains("cuePath") && row.extra.value("revision") != links.revision;
            }))
            return {};
        const auto key = song.key();
        for (const auto &bucket : store.collections()) {
            if (!holdsLocalSongs(bucket, true))
                continue;
            int total = 0;
            if (!count(store.itemsByKeys(bucket, {key}), total))
                return {};
            if (total)
                links.saved.insert(bucket, total);
        }
        return links;
    }

    void repairSaved(const Track &track) {
        if (!view || track.isCue() || updating)
            return;
        if (!current(track)) {
            app.notice(tr("Refresh the music folder before repairing saved songs."));
            return;
        }
        const auto song = localItem(track);
        if (activeFile(song.url)) {
            app.notice(tr("Stop playing this song before repairing saved links."));
            return;
        }
        const auto links = savedLinks(song);
        if (!links) {
            app.notice(tr("Saved links refer to different versions of this song. Review them individually."));
            return;
        }
        if (links->revision.isEmpty()) {
            app.notice(tr("This song has no outdated links in the current profile."));
            return;
        }
        const auto owner = profileEpoch;
        const auto version = generation;
        const auto message =
            tr("This file has changed and may contain a different recording. Update saved links in this "
               "profile to use the current file?\n\nPrevious song\n%1\n\nCurrent song\n%2\n\n%3\n\n"
               "Saved lists  %4\nCurrent queue entries  %5")
                .arg(links->previous, songSummary(song), track.path, QString::number(links->saved.size()),
                     QString::number(links->queued));
        auto *prompt = new QMessageBox(QMessageBox::Question, tr("Repair saved links"), message,
                                       QMessageBox::Yes | QMessageBox::Cancel, view);
        prompt->setObjectName("repairSavedLinks");
        prompt->setAttribute(Qt::WA_DeleteOnClose);
        prompt->setTextFormat(Qt::PlainText);
        prompt->setDefaultButton(QMessageBox::Cancel);
        connect(&store, &Store::profileAboutToChange, prompt, &QDialog::reject);
        connect(&index, &LibraryIndex::changed, prompt, &QDialog::reject);
        const auto approved = std::make_shared<QMap<QString, int>>(links->saved);
        connect(&store, &Store::collectionChanged, prompt,
                [approved](const QString &bucket) { approved->remove(bucket); });
        connect(prompt, &QDialog::finished, this, [this, owner, version, song, links, approved](int answer) {
            if (answer != QMessageBox::Yes || !view || owner != profileEpoch)
                return;
            if (updating || generation != version || !authorized(song) || activeFile(song.url) ||
                *approved != links->saved || savedLinks(song) != links) {
                app.notice(tr("The song or its saved links changed. Review them again."));
                return;
            }
            const ReferenceUpdate change{song, song.id, links->revision};
            if (links->queued)
                replaceLiveReferences(song.url, change);
            if (owner != profileEpoch)
                return;
            replaceReferences({{song.url, change}}, true, approved.get());
            if (owner == profileEpoch)
                app.notice(tr("Repaired saved links for %1.").arg(song.title));
        });
        prompt->open();
    }

    void repair() {
        if (updating || moves.isEmpty())
            return;
        const auto owner = profileEpoch;
        const auto pending = moves;
        for (auto it = pending.cbegin(); it != pending.cend(); ++it) {
            if (!view || owner != profileEpoch || updating)
                return;
            const auto candidate = MediaItem::fromJson(QJsonObject::fromVariantMap(it.value().toMap()));
            const auto previous = it.key();
            auto available = [&] {
                const auto *next = find(candidate.url.toLocalFile());
                return moves.value(previous) == it.value() && !QFileInfo::exists(previous) && next &&
                       matchesFile(candidate, index.folders()) && current(*next);
            };
            if (!available())
                continue;
            const auto choice = QMessageBox::question(
                view, tr("Repair moved song"),
                tr("Update references in this profile?\n\nFrom %1\nTo %2")
                    .arg(previous, candidate.url.toLocalFile()),
                QMessageBox::Yes | QMessageBox::No | QMessageBox::Cancel, QMessageBox::Cancel);
            if (!view || owner != profileEpoch || choice == QMessageBox::Cancel)
                return;
            if (choice == QMessageBox::Yes && available()) {
                Track original;
                original.path = previous;
                const auto warning = reconcile(previous, {candidate, localId(original), {}});
                if (owner == profileEpoch && !warning.isEmpty())
                    app.notice(warning);
            } else if (choice == QMessageBox::No && moves.value(previous) == it.value()) {
                moves.remove(previous);
                store.setSetting(moveKey, moves);
                if (view && owner == profileEpoch)
                    view->setRepairCount(int(moves.size()));
            }
        }
    }

    void replaceLiveReferences(const QUrl &previous, const ReferenceUpdate &change) {
        app.replaceLocalFile(previous, change.replacement,
                             [&](const MediaItem &row) { return change.matches(row); });
    }

    QString reconcile(const QString &path, const ReferenceUpdate &change, bool interrupted = false) {
        const auto &replacement = change.replacement;
        const auto owner = profileEpoch;
        QString warning;
        const auto previous = QUrl::fromLocalFile(path);
        Track previousTrack;
        previousTrack.path = path;
        auto old = localItem(previousTrack);
        bool moveProfileData = replacement.id != old.id;
        if (moveProfileData && !change.originalRevision.isEmpty()) {
            old.extra["revision"] = change.originalRevision;
            const auto links = savedLinks(old);
            moveProfileData = links && links->revision.isEmpty();
            if (!moveProfileData)
                warning = tr("Links to a different recording and its data were left unchanged.");
        }
        if (moveProfileData) {
            const auto position = store.progress(old);
            if (position > 0) {
                store.setProgress(replacement, position);
                store.setProgress(old, 0);
            }
            QString error;
            if (!VideoPairings(store.profileDir()).move(old.id, replacement.id, &error))
                warning = tr("Could not move the video pairing. %1").arg(error);
            for (const auto prefix : {"localLyrics:", "music-lyrics-timing-"}) {
                const auto source = prefix + old.id;
                const auto target = prefix + replacement.id;
                const auto value = store.setting(source);
                if (!value.isValid() || store.setting(target).isValid())
                    continue;
                store.setSetting(target, value);
                if (owner != profileEpoch)
                    return {};
                store.setSetting(source, {});
                if (owner != profileEpoch)
                    return {};
            }
        }
        if (!interrupted || !view)
            replaceLiveReferences(previous, change);
        if (owner != profileEpoch)
            return {};
        replaceReferences({{previous, change}}, interrupted);
        if (owner == profileEpoch && moves.remove(path)) {
            store.setSetting(moveKey, moves);
            if (view && owner == profileEpoch)
                view->setRepairCount(int(moves.size()));
        }
        return warning;
    }

    void replaceReferences(const QHash<QUrl, ReferenceUpdate> &replacements, bool includeSavedQueue = false,
                           const QMap<QString, int> *approved = nullptr) {
        if (replacements.isEmpty())
            return;
        MediaItem old;
        if (replacements.size() == 1) {
            Track track;
            track.path = replacements.cbegin().key().toLocalFile();
            old = localItem(track);
        }
        const auto owner = profileEpoch;
        const auto buckets = store.collections();
        for (const auto &bucket : buckets) {
            if (owner != profileEpoch)
                return;
            if (!holdsLocalSongs(bucket, includeSavedQueue) || (approved && !approved->contains(bucket)))
                continue;
            if (replacements.size() == 1 && !store.contains(bucket, old))
                continue;
            auto rows = store.items(bucket);
            bool changed = false;
            for (auto &row : rows) {
                if (row.kind != Kind::LocalAudio || !row.extra.value("libraryPath").toBool() ||
                    row.extra.contains("cuePath"))
                    continue;
                const auto change = replacements.constFind(row.url);
                if (change == replacements.cend() || !change->matches(row))
                    continue;
                const auto previousExtra = row.extra;
                row = change->replacement;
                for (const auto field : {"watchedAt", "positionMs", "playedMs", "skipped", "musicPlays",
                                         "source", "playlistId", "playlistTitle", "playlistOccurrence",
                                         "savedAt"}) {
                    if (previousExtra.contains(field))
                        row.extra.insert(field, previousExtra.value(field));
                }
                changed = true;
            }
            if (changed)
                store.replace(bucket, rows);
        }
    }
};

}

std::optional<Track> activeLyricTrack(App &app) {
    for (const auto child : app.children())
        if (const auto *library = dynamic_cast<const Library *>(child))
            return library->lyricTrack();
    return {};
}

}

namespace videre {

void installLibrary(App &app, Views &views) {
    auto *widget = new library::LibraryWidget;
    views.localMusic = widget;
    new library::Library(app, widget);
}

}
