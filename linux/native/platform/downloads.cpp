#include "downloads.h"
#include "core/durable.h"
#include "core/sources.h"
#include "desktop_services.h"
#include "download_storage.h"
#include "download_policy.h"
#include "download_segments.h"
#include "playlist_offline.h"
#include "podcast_request.h"
#include "podcast_feed.h"

#include <QCryptographicHash>
#include <QEvent>
#include <QFutureWatcher>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLockFile>
#include <QMimeDatabase>
#include <QNetworkAccessManager>
#include <QNetworkProxy>
#include <QPointer>
#include <QProgressDialog>
#include <QRegularExpression>
#include <QSaveFile>
#include <QSignalBlocker>
#include <QTemporaryDir>
#include <QTimer>
#include <QUuid>
#include <QtConcurrentRun>
#include <algorithm>
#include <limits>

namespace videre {

Downloads::VideoMode Downloads::videoMode(int value) {
    switch (value) {
    case int(VideoMode::Smaller):
        return VideoMode::Smaller;
    case int(VideoMode::AudioOnly):
        return VideoMode::AudioOnly;
    default:
        return VideoMode::Best;
    }
}

namespace {

using VideoMode = Downloads::VideoMode;
constexpr auto queueName = "downloadQueue";

MusicQuality selectedQuality(DownloadFormat format, int bitrate) {
    if (format == DownloadFormat::M4a || format == DownloadFormat::Mp3 || format == DownloadFormat::Opus) {
        if (bitrate == int(MusicQuality::Balanced))
            return MusicQuality::Balanced;
        if (bitrate == int(MusicQuality::DataSaver))
            return MusicQuality::DataSaver;
    }
    return MusicQuality::Highest;
}

DownloadFormat selectedFormat(Kind kind, const QString &value) {
    const auto format = downloadFormat(value);
    if (kind == Kind::Video)
        return format == DownloadFormat::Mp4 || format == DownloadFormat::WebM ? format
                                                                               : DownloadFormat::Matroska;
    if (kind == Kind::Song &&
        (format == DownloadFormat::M4a || format == DownloadFormat::Mp3 || format == DownloadFormat::Opus))
        return format;
    return DownloadFormat::Original;
}

const Stream *findStream(const Source &source, const QUrl &url) {
    for (const auto &stream : source.formats)
        if (stream.url == url)
            return &stream;
    return nullptr;
}

QUrl selectedUrl(const Source &source, VideoMode mode, DownloadFormat format) {
    const bool music =
        format == DownloadFormat::Mp3 || format == DownloadFormat::M4a || format == DownloadFormat::Opus;
    if (mode == VideoMode::AudioOnly) {
        const auto *stream = findStream(source, source.url);
        return stream && stream->audioOnly && !stream->videoOnly && stream->headers.isEmpty() &&
                       stream->mime.startsWith("audio/")
                   ? source.url
                   : QUrl{};
    }
    if (music)
        return source.url;
    if (mode == VideoMode::Best) {
        if (format == DownloadFormat::Mp4 || format == DownloadFormat::WebM) {
            for (const auto &stream : source.formats) {
                if (stream.url == source.url && !stream.videoOnly)
                    return stream.url;
                if (stream.videoOnly && matchesDownloadFormat(format, stream.mime))
                    return stream.url;
            }
        }
        return source.url;
    }
    static const QRegularExpression resolution(R"(^(\d+)[pP])");
    const Stream *lowest = nullptr;
    int lowestHeight = 0;
    for (const auto &stream : source.formats) {
        if (stream.audioOnly || !stream.headers.isEmpty() ||
            (stream.videoOnly && !matchesDownloadFormat(format, stream.mime)))
            continue;
        const int height = resolution.match(stream.label).captured(1).toInt();
        if (height <= 0)
            continue;
        if (!lowest || height < lowestHeight ||
            (height == lowestHeight && stream.size > 0 && stream.size < lowest->size)) {
            lowest = &stream;
            lowestHeight = height;
        }
    }
    return lowest ? lowest->url : source.url;
}

bool leasedUrl(const Source &source, const QUrl &url) {
    return source.lease && url.isValid() && url.scheme() == "http" && url.host() == "127.0.0.1" &&
           url.port() > 0 && !url.authority().contains('@') && url.authority() == source.url.authority() &&
           !url.path().isEmpty() && !url.hasQuery() && !url.hasFragment();
}

const Stream *companion(const Source &source, const Stream &video, DownloadFormat format) {
    const auto *preferred = findStream(source, source.audioUrl);
    for (const auto &stream : source.formats) {
        if (!preferred && stream.audioOnly)
            preferred = &stream;
        if (!stream.audioOnly || stream.language != preferred->language ||
            !matchesDownloadFormat(format, stream.mime) ||
            (format == DownloadFormat::Matroska && source.url == video.url && !source.audioUrl.isEmpty() &&
             source.audioUrl != stream.url))
            continue;
        if (stream.videoOnly || !stream.headers.isEmpty() || !stream.mime.startsWith("audio/") ||
            stream.url == video.url || !leasedUrl(source, stream.url))
            return nullptr;
        return &stream;
    }
    return nullptr;
}

QByteArray pairIdentity(const Source &source, const Stream &video, const Stream &audio) {
    const auto metadata = [](const Stream &stream) {
        return QJsonArray{stream.mime, stream.label, stream.language, stream.size};
    };
    const QJsonArray identity{source.instanceId, source.item.key(), metadata(video), metadata(audio)};
    return QCryptographicHash::hash(QJsonDocument(identity).toJson(QJsonDocument::Compact),
                                    QCryptographicHash::Sha256)
        .toHex();
}

bool completeFile(const QString &path, qint64 bytes) {
    const QFileInfo file(path);
    return bytes > 0 && file.isFile() && file.isReadable() && !file.isSymLink() && file.size() == bytes &&
           file.canonicalFilePath() == file.absoluteFilePath();
}

struct MuxResult {
    QString error;
    bool retryLocal = false;
    qint64 editedDurationMs = 0;
};

struct MuxOutput {
    explicit MuxOutput(const QDir &directory)
        : folder(directory.filePath(".mux-XXXXXX")), lock(folder.path() + "/.videre-mux.lock") {}

    QTemporaryDir folder;
    QLockFile lock;
    QString file() const { return folder.filePath("combined.mkv"); }
};

bool cleanAbandonedMuxes(const QDir &directory) {
    const auto staging =
        directory.entryInfoList({".mux-??????"}, QDir::Dirs | QDir::Hidden | QDir::NoSymLinks);
    bool cleaned = true;
    for (const auto &entry : staging) {
        const QDir folder(entry.absoluteFilePath());
        const QFileInfo marker(folder.filePath(".videre-mux.lock"));
        if (!marker.isFile() || marker.isSymLink())
            continue;
        QLockFile lock(marker.filePath());
        lock.setStaleLockTime(0);
        if (!lock.tryLock(0))
            continue;
        QFile output(folder.filePath("combined.mkv"));
        if (output.exists() && !output.remove())
            cleaned = false;
        lock.unlock();
        if (!directory.rmdir(entry.fileName()))
            cleaned = false;
    }
    return cleaned;
}

bool downloadable(const MediaItem &item) {
    return !item.id.isEmpty() && !item.live &&
           (item.kind == Kind::Video || item.kind == Kind::Song || item.kind == Kind::Episode);
}

bool validExtension(const QString &suffix) {
    static const QSet<QString> media{"aac",  "aif", "aiff", "alac", "ape", "flac", "m4a", "m4b",  "mp3",
                                     "oga",  "ogg", "opus", "wav",  "wma", "wv",   "mp4", "webm", "mkv",
                                     "mpeg", "mpg", "mov",  "ogv",  "m4v", "avi",  "3gp", "3g2"};
    return media.contains(suffix);
}

QString downloadPath(const QDir &directory, const MediaItem &item, const QString &suffix) {
    const auto key = item.key().toUtf8();
    const auto hash = QCryptographicHash::hash(key, QCryptographicHash::Sha256).toHex();
    return directory.absoluteFilePath(QString::fromLatin1(hash) + "." + suffix);
}

MediaItem verifiedDownload(const QDir &directory, const MediaItem &item, qint64 bytes) {
    const auto &url = item.url;
    if (!item.extra.value("downloaded").toBool() || !url.isLocalFile() || !url.authority().isEmpty() ||
        url.hasQuery() || url.hasFragment() || bytes <= 0)
        return {};
    const QFileInfo file(url.toLocalFile());
    if (!file.isAbsolute() || !validExtension(file.suffix()) ||
        file.absoluteFilePath() != downloadPath(directory, item, file.suffix()) ||
        !file.isFile() || !file.isReadable() || file.isSymLink() || file.size() != bytes ||
        file.canonicalFilePath() != file.absoluteFilePath())
        return {};
    return item;
}

QString sizeText(qint64 bytes) {
    return QLocale().formattedDataSize(bytes);
}

MediaItem persistentItem(MediaItem item) {
    item.url.clear();
    item.thumbnail.clear();
    QJsonObject extra;
    if (item.kind == Kind::Video && item.extra.value("chapters").isArray())
        extra.insert("chapters", item.extra.value("chapters"));
    if (item.kind == Kind::Episode) {
        for (const auto key : {"mime", "published", "syncTimelineId"})
            extra.insert(key, item.extra.value(key));
    }
    item.extra.swap(extra);
    preserveOrigin(item, extra);
    return item;
}

}

Downloads::Downloads(App &app, QObject *parent, DownloadPolicy *policy)
    : QAbstractTableModel(parent), app_(app), policy_(policy ? policy : new DownloadPolicy(this)) {
    connect(policy_, &DownloadPolicy::changed, this, [this] { applyPolicy(false); });
    connect(&app.store(), &Store::profileChanged, this, &Downloads::configurePolicy);
    configurePolicy();
    PlaybackSources::forApp(app).download =
        [model = QPointer<Downloads>(this)](const MediaItem &request) -> std::optional<MediaItem> {
        const bool explicitCopy = request.extra.value("downloaded").toBool();
        const bool imported = explicitCopy && !request.id.isEmpty() &&
                              (request.kind == Kind::LocalAudio || request.kind == Kind::LocalVideo);
        if (!model || (!downloadable(request) && !imported))
            return {};
        const auto &store = model->app_.store();
        MediaItem saved;
        if (model->loaded_) {
            const int row = model->rows_.value(request.key(), -1);
            if (row < 0 || !store.contains("downloads", request))
                return {};
            saved = model->media(row);
        } else {
            if (!explicitCopy && !store.contains("downloads", request))
                return {};
            const auto key = request.key();
            const auto matches = store.itemsByKeys("downloads", {key});
            if (matches.isEmpty() || matches.first().key() != key)
                return {};
            const auto &item = matches.first();
            saved = verifiedDownload(QDir(store.profileDir() + "/downloads"), item,
                                     item.extra.value("downloadBytes").toInteger());
        }
        if (saved.url.isEmpty() || saved.isAudio() != request.isAudio() ||
            (explicitCopy && saved.url != request.url))
            return {};
        const auto edited = saved.extra.value("sponsorSegmentsRemoved");
        if ((!edited.isUndefined() && !edited.isBool()) ||
            edited.toBool() != request.extra.value("sponsorSegmentsRemoved").toBool())
            return {};
        if (edited.toBool()) {
            const auto editId = saved.extra.value("sponsorEditId").toString();
            if (!explicitCopy || editId.isEmpty() || request.extra.value("sponsorEditId") != editId ||
                saved.durationMs <= 0 || saved.durationMs != request.durationMs)
                return {};
        }
        if (explicitCopy && saved.kind == Kind::Episode) {
            const auto timeline = request.extra.value("syncTimelineId").toString();
            const auto savedTimeline = saved.extra.value("syncTimelineId").toString();
            if (!timeline.isEmpty() && !savedTimeline.isEmpty() && timeline != savedTimeline)
                return {};
        }
        if (saved.kind == Kind::Episode && !request.description.isEmpty())
            saved.description = request.description;
        return saved;
    };
    connect(&app, &App::downloadRequested, this, &Downloads::enqueue);
    connect(&app, &App::downloadBatchRequested, this, &Downloads::enqueueBatch);
    connect(&app, &App::resolved, this, &Downloads::resolved);
    connect(&app.store(), &Store::profileAboutToChange, this, &Downloads::resetProfile);
    auto *page = qobject_cast<QWidget *>(parent);
    if (page)
        page->installEventFilter(this);
    const auto loadVisible = [this, page] {
        if (!page || page->isVisible())
            loadProfile();
    };
    connect(&app.store(), &Store::profileChanged, this, loadVisible);
    connect(&app.store(), &Store::settingChanged, this, [this](const QString &key) {
        if (key == "downloadWifiOnly" || key == "downloadChargingOnly" || key == "downloadQuotaMiB" ||
            key == "downloadTransferNotifications" || key == "incognito")
            configurePolicy();
        if (key == "incognito" && app_.store().setting(key).toBool())
            pauseMatching([](const Job &job) { return job.removeSponsors || !job.automaticOwner.isEmpty(); });
        if (key == "sponsorBlockPolicies" ||
            (key == "sponsorBlock" && !QJsonValue::fromVariant(app_.store().setting(key)).toBool()))
            pauseMatching([](const Job &job) { return job.removeSponsors; });
        if (key == "downloadRemoveSponsors" && !QJsonValue::fromVariant(app_.store().setting(key)).toBool())
            pauseMatching([](const Job &job) { return job.removeSponsors && !job.explicitEdit; });
        if (key.startsWith("network/proxy")) {
            pauseAll();
            if (network_)
                network_->clearConnectionCache();
        }
    });
    loadVisible();
    if (app.store().count(queueName) > 0)
        QMetaObject::invokeMethod(
            this,
            [this, profile = app.store().profileId()] {
                if (profile == app_.store().profileId())
                    resumeInterrupted();
            },
            Qt::QueuedConnection);
}

bool Downloads::eventFilter(QObject *watched, QEvent *event) {
    if (watched == parent() && event->type() == QEvent::Show)
        loadProfile();
    return QAbstractTableModel::eventFilter(watched, event);
}

Downloads::~Downloads() {
    stopActive();
    if (failedAlert_.isValid())
        clearFailure(failedAlert_.row());
}

int Downloads::rowCount(const QModelIndex &parent) const {
    return parent.isValid() ? 0 : jobs_.size();
}

int Downloads::columnCount(const QModelIndex &parent) const {
    return parent.isValid() ? 0 : ColumnCount;
}

QVariant Downloads::headerData(int section, Qt::Orientation orientation, int role) const {
    if (orientation != Qt::Horizontal || role != Qt::DisplayRole)
        return {};
    switch (section) {
    case Title:
        return tr("Title");
    case Status:
        return tr("Status");
    case Size:
        return tr("Size");
    case Speed:
        return tr("Speed");
    default:
        return {};
    }
}

QVariant Downloads::data(const QModelIndex &index, int role) const {
    if (!index.isValid() || index.row() >= rowCount())
        return {};
    const auto &job = jobs_.at(index.row());
    const auto &progress = job.progress;
    if (role == Qt::ToolTipRole && !job.error.isEmpty())
        return job.error;
    if (role != Qt::DisplayRole && role != Qt::ToolTipRole)
        return {};
    switch (index.column()) {
    case Title: {
        const auto type = job.item.kind == Kind::Episode ? tr("Podcast")
                          : job.item.isAudio()           ? tr("Audio")
                                                         : tr("Video");
        const auto detail = job.item.author.isEmpty() ? type : job.item.author + " · " + type;
        return job.item.title + "\n" + detail;
    }
    case Status:
        switch (job.state) {
        case State::Ready:
            return tr("Available offline");
        case State::Failed:
            return tr("Failed");
        case State::Queued:
            if (requiresWifi(job) && waitingReason_.isEmpty() && !wifiWaitingReason_.isEmpty())
                return wifiWaitingReason_;
            return waitingReason_.isEmpty() ? tr("Queued") : waitingReason_;
        case State::Resolving:
            return tr("Connecting…");
        case State::Paused:
            return tr("Paused");
        case State::Muxing:
            return tr("Combining tracks…");
        case State::Downloading:
            if (!job.trackPair.isEmpty()) {
                const auto track = job.videoBytes ? tr("Audio") : tr("Video");
                return progress.total > 0
                           ? tr("%1 · %2%").arg(track).arg(int(100.0 * progress.bytes / progress.total))
                           : track;
            }
            if (progress.total > 0)
                return tr("%1%").arg(int(100.0 * progress.bytes / progress.total));
            return tr("Downloading…");
        }
        return {};
    case Size:
        if (progress.total > 0 && progress.total != progress.bytes)
            return tr("%1 / %2").arg(sizeText(progress.bytes), sizeText(progress.total));
        return sizeText(progress.bytes);
    case Speed:
        if (progress.bytesPerSecond)
            return tr("%1/s").arg(sizeText(progress.bytesPerSecond));
    }
    return {};
}

Downloads::State Downloads::state(int row) const {
    return jobs_.at(row).state;
}

bool Downloads::canToggle(int row) const {
    if (row < 0 || row >= rowCount())
        return false;
    const auto &job = jobs_.at(row);
    if (job.state == State::Ready || !downloadable(job.item))
        return false;
    if (!job.item.url.isLocalFile())
        return true;
    const QFileInfo file(job.item.url.toLocalFile());
    return !file.isSymLink() && (!file.exists() || !verifiedCopy(job).url.isEmpty());
}

MediaItem Downloads::media(int row) const {
    if (row < 0 || row >= rowCount() || state(row) != State::Ready)
        return {};
    return verifiedCopy(jobs_.at(row));
}

MediaItem Downloads::verifiedCopy(const Job &job) const {
    if (directory_.absolutePath() != app_.store().profileDir() + "/downloads")
        return {};
    return verifiedDownload(directory_, job.item, job.progress.bytes);
}

QString Downloads::pathFor(const MediaItem &item, const QString &suffix) const {
    return downloadPath(directory_, item, suffix);
}

void Downloads::pauseAll() {
    stopActive();
    queue_.clear();
    for (auto &job : jobs_) {
        if (job.state != State::Ready && job.state != State::Failed)
            job.state = State::Paused;
    }
    persistPauses();
    if (rowCount())
        emit dataChanged(index(0, Title), index(rowCount() - 1, Speed));
}

void Downloads::persistPauses(const QSet<QString> &keys) {
    auto records = app_.store().items(queueName);
    bool changed = false;
    for (auto &record : records) {
        if (record.extra.value("resume").toBool() && (keys.isEmpty() || keys.contains(record.key()))) {
            record.extra["resume"] = false;
            changed = true;
        }
    }
    if (changed) {
        try {
            app_.store().replace(queueName, records);
        } catch (const std::runtime_error &) {
            bool saved = true;
            for (const auto &job : std::as_const(jobs_))
                if (job.state == State::Paused && (keys.isEmpty() || keys.contains(job.item.key())) &&
                    !savePending(job))
                    saved = false;
            app_.notice(saved && loaded_
                            ? tr("The download queue could not be updated. Pauses were saved locally.")
                            : tr("Could not save all paused downloads. Check available storage."));
        }
    }
}

void Downloads::resetProfile() {
    pauseAll();
    if (network_) {
        network_->deleteLater();
        network_ = nullptr;
    }
    beginResetModel();
    jobs_.clear();
    rows_.clear();
    playlistWifiOnly_.clear();
    loaded_ = false;
    endResetModel();
    updateReason();
}

MediaItem Downloads::validateSavedFile(int row) {
    const auto item = media(row);
    auto &job = jobs_[row];
    if (job.state != State::Ready || !item.url.isEmpty())
        return item;
    job.state = State::Failed;
    job.error = canToggle(row)
                    ? tr("The saved file is missing. Retry to download it again.")
                    : tr("The saved file is missing or incomplete. Remove this entry before replacing it.");
    return {};
}

MediaItem Downloads::mediaForAction(int row) {
    if (row < 0 || row >= rowCount() || state(row) != State::Ready) {
        app_.notice(tr("The saved file is unavailable."));
        return {};
    }
    const auto item = validateSavedFile(row);
    if (item.url.isEmpty()) {
        const auto reason = jobs_.at(row).error;
        updateRow(row);
        app_.notice(reason);
    }
    return item;
}

void Downloads::appendJob(const Job &job) {
    rows_.insert(job.item.key(), rowCount());
    jobs_.append(job);
}

void Downloads::loadProfile() {
    if (loaded_)
        return;
    loaded_ = true;
    directory_ = QDir(app_.store().profileDir() + "/downloads");
    if (QFileInfo(directory_.absolutePath()).isSymLink())
        return;
    if (!cleanAbandonedMuxes(directory_))
        app_.notice(tr("Could not remove temporary download files."));
    beginResetModel();
    const auto items = app_.store().items("downloads");
    for (const auto &item : items) {
        const QFileInfo file(item.url.toLocalFile());
        if (!item.url.isLocalFile() || !validExtension(file.suffix()) ||
            file.absoluteFilePath() != pathFor(item, file.suffix()))
            continue;
        Job job;
        job.item = item;
        job.mode = videoMode(item.extra.value("downloadVideoMode").toInt());
        job.format = selectedFormat(item.kind, item.extra.value("downloadFormat").toString());
        job.quality = selectedQuality(job.format, item.extra.value("downloadMusicQuality").toInt());
        job.wifiOnly = item.extra.value("downloadWifiOnly").toBool();
        job.removeSponsors = item.kind == Kind::Song && item.extra.value("downloadRemoveSponsors").toBool();
        job.explicitEdit = job.removeSponsors && item.extra.value("explicitEdit").toBool();
        job.progress.extension = file.suffix();
        job.progress.bytes = job.progress.total = item.extra.value("downloadBytes").toInteger();
        job.state = State::Ready;
        appendJob(job);
        validateSavedFile(rowCount() - 1);
    }
    QList<Job> publications;
    const auto pending = directory_.entryInfoList({"*.pending"}, QDir::Files | QDir::NoSymLinks);
    for (const auto &info : pending) {
        QFile file(info.absoluteFilePath());
        if (!file.open(QFile::ReadOnly))
            continue;
        const auto record = QJsonDocument::fromJson(file.readAll()).object();
        Job job;
        job.item = persistentItem(MediaItem::fromJson(record.value("item").toObject()));
        if (!downloadable(job.item) || file.fileName() != pathFor(job.item, "pending"))
            continue;
        file.close();
        job.mode = videoMode(record.value("videoMode").toInt());
        job.resumeBlocked = record.value("paused").toBool();
        job.format = selectedFormat(job.item.kind, record.value("format").toString());
        job.quality = selectedQuality(job.format, record.value("musicQuality").toInt());
        job.wifiOnly = record.value("wifiOnly").toBool();
        job.removeSponsors = job.item.kind == Kind::Song && record.value("removeSponsors").toBool();
        job.explicitEdit = job.removeSponsors && record.value("explicitEdit").toBool();
        job.edited = job.removeSponsors && record.value("edited").toBool();
        job.progress.total = record.value("total").toInteger(-1);
        job.progress.etag = QByteArray::fromBase64(record.value("etag").toString().toLatin1());
        job.progress.extension = record.value("extension").toString();
        if (!job.progress.extension.isEmpty() && !validExtension(job.progress.extension))
            continue;
        job.resourceKey = record.value("resource").toString().toLatin1();
        if (job.item.kind == Kind::Video || job.item.kind == Kind::Song) {
            job.trackPair = record.value("trackPair").toString().toLatin1();
            job.videoBytes = record.value("videoBytes").toInteger();
            job.audioBytes = record.value("audioBytes").toInteger();
        }
        const bool finalizing = record.value("finalizing").toBool() && validExtension(job.progress.extension);
        const bool saved = app_.store().contains("downloads", job.item);
        const QFileInfo part(pathFor(job.item, job.part()));
        if (finalizing && (job.hasInputs() || !part.exists()) &&
            completeFile(pathFor(job.item, job.progress.extension), job.progress.total)) {
            job.progress.bytes = job.progress.total;
            job.resumeBlocked = true;
            job.state = saved ? State::Ready : State::Paused;
            publications.append(job);
        } else {
            if (finalizing && job.edited) {
                job.edited = false;
                job.progress.extension = record.value("sourceExtension").toString();
                job.item.durationMs = record.value("sourceDurationMs").toInteger();
                if (validExtension(job.progress.extension) && job.item.durationMs > 0) {
                    job.progress.total = job.audioBytes;
                } else {
                    job.progress = {};
                    job.audioBytes = 0;
                    job.resourceKey.clear();
                }
            }
            job.directComplete = record.value("directComplete").toBool() && !job.hasInputs() &&
                                 validExtension(job.progress.extension);
            job.progress.bytes = part.size();
            job.state = State::Paused;
        }
        if (saved)
            continue;
        appendJob(job);
    }
    const auto waiting = app_.store().items(queueName);
    for (auto it = waiting.crbegin(); it != waiting.crend(); ++it) {
        const int row = rows_.value(it->key(), -1);
        if (!downloadable(*it))
            continue;
        const auto owner = it->extra.value("automaticOwner").toString();
        if (row >= 0) {
            if (state(row) == State::Paused) {
                auto &job = jobs_[row];
                job.automaticOwner = owner;
                job.wifiOnly = job.wifiOnly || it->extra.value("downloadWifiOnly").toBool();
            }
            continue;
        }
        Job job;
        job.automaticOwner = owner;
        job.item = persistentItem(*it);
        job.mode = videoMode(it->extra.value("downloadVideoMode").toInt());
        job.format = selectedFormat(it->kind, it->extra.value("downloadFormat").toString());
        job.quality = selectedQuality(job.format, it->extra.value("downloadMusicQuality").toInt());
        job.wifiOnly = it->extra.value("downloadWifiOnly").toBool();
        job.removeSponsors =
            job.item.kind == Kind::Song && it->extra.value("downloadRemoveSponsors").toBool();
        job.explicitEdit = job.removeSponsors && it->extra.value("explicitEdit").toBool();
        job.state = State::Paused;
        appendJob(job);
    }
    const auto profile = app_.store().profileId();
    endResetModel();
    updateReason();
    for (auto &job : publications) {
        if (profile != app_.store().profileId())
            return;
        const QPersistentModelIndex target(index(rows_.value(job.item.key(), -1), Title));
        if (!target.isValid() || state(target.row()) != job.state)
            continue;
        const auto path = pathFor(job.item, job.progress.extension);
        if (!completeFile(path, job.progress.total))
            continue;
        if (job.state == State::Paused) {
            if (!saveReady(job)) {
                job.state = State::Failed;
                job.item.url = QUrl::fromLocalFile(path);
                job.error = tr("Could not save the recovered download. Check storage and restart the app.");
            }
            if (!target.isValid() || profile != app_.store().profileId())
                return;
            jobs_[target.row()] = job;
            validateSavedFile(target.row());
            updateRow(target.row());
            if (job.state == State::Failed) {
                if (target.isValid())
                    app_.notice(job.error);
                continue;
            }
        }
        if (target.isValid() && profile == app_.store().profileId() &&
            media(target.row()).url.toLocalFile() == path &&
            jobs_.at(target.row()).progress.bytes == job.progress.total)
            cleanCompleted(job);
    }
    try {
        for (const auto &record : waiting) {
            if (profile != app_.store().profileId())
                return;
            const int row = rows_.value(record.key(), -1);
            if (row < 0 || state(row) != State::Ready)
                continue;
            app_.store().remove(queueName, record);
        }
    } catch (const std::runtime_error &) {
        app_.notice(tr("Could not remove completed items from the download queue."));
    }
}

bool Downloads::savePending(const Job &job, const Job *publicationSource) {
    const auto &progress = job.progress;
    QJsonObject record{{"item", persistentItem(job.item).toJson()},
                       {"total", progress.total},
                       {"videoMode", int(job.mode)},
                       {"format", downloadExtension(job.format)},
                       {"resource", QString::fromLatin1(job.resourceKey)},
                       {"finalizing", publicationSource != nullptr},
                       {"paused", job.state == State::Paused || job.state == State::Failed},
                       {"etag", QString::fromLatin1(progress.etag.toBase64())},
                       {"extension", progress.extension}};
    if (job.directComplete)
        record.insert("directComplete", true);
    if (publicationSource && job.edited) {
        record.insert("sourceExtension", publicationSource->progress.extension);
        record.insert("sourceDurationMs", publicationSource->item.durationMs);
    }
    if (job.wifiOnly)
        record.insert("wifiOnly", true);
    if (job.removeSponsors) {
        record.insert("removeSponsors", true);
        record.insert("explicitEdit", job.explicitEdit);
        record.insert("edited", job.edited);
    }
    if (job.quality != MusicQuality::Highest)
        record.insert("musicQuality", int(job.quality));
    if (!job.trackPair.isEmpty() || job.hasInputs()) {
        record.insert("trackPair", QString::fromLatin1(job.trackPair));
        record.insert("videoBytes", job.videoBytes);
        record.insert("audioBytes", job.audioBytes);
    }
    const auto bytes = QJsonDocument(record).toJson(QJsonDocument::Compact);
    QSaveFile file(pathFor(job.item, "pending"));
    return file.open(QFile::WriteOnly) && file.write(bytes) == bytes.size() && file.commit();
}

bool Downloads::saveReady(Job &job) {
    auto item = persistentItem(job.item);
    item.url = QUrl::fromLocalFile(pathFor(item, job.progress.extension));
    item.extra.insert("downloadBytes", job.progress.bytes);
    item.extra.insert("downloadVideoMode", int(job.mode));
    item.extra.insert("downloadFormat", downloadExtension(job.format));
    if (job.quality != MusicQuality::Highest)
        item.extra.insert("downloadMusicQuality", int(job.quality));
    item.extra.insert("downloaded", true);
    if (job.wifiOnly)
        item.extra.insert("downloadWifiOnly", true);
    if (job.removeSponsors) {
        item.extra.insert("downloadRemoveSponsors", true);
        item.extra.insert("explicitEdit", job.explicitEdit);
    }
    if (job.edited) {
        item.extra.insert("sponsorSegmentsRemoved", true);
        item.extra.insert("sponsorEditId", QUuid::createUuid().toString(QUuid::WithoutBraces));
    }
    try {
        app_.store().save("downloads", item);
    } catch (const std::runtime_error &) {
        return false;
    }
    job.item = item;
    job.state = State::Ready;
    return true;
}

MediaItem Downloads::queueRecord(const Job &job, bool resume) const {
    auto record = persistentItem(job.item);
    record.extra.insert("downloadVideoMode", int(job.mode));
    record.extra.insert("downloadFormat", downloadExtension(job.format));
    if (job.quality != MusicQuality::Highest)
        record.extra.insert("downloadMusicQuality", int(job.quality));
    record.extra.insert("resume", resume && record.isPublic);
    if (job.wifiOnly)
        record.extra.insert("downloadWifiOnly", true);
    if (job.removeSponsors) {
        record.extra.insert("downloadRemoveSponsors", true);
        record.extra.insert("explicitEdit", job.explicitEdit);
    }
    if (!job.automaticOwner.isEmpty())
        record.extra.insert("automaticOwner", job.automaticOwner);
    return record;
}

void Downloads::resumeInterrupted() {
    if (!app_.store().setting("resumeDownloads", true).toBool() ||
        app_.store().setting("incognito", false).toBool())
        return;
    const auto profile = app_.store().profileId();
    const auto items = app_.store().items(queueName);
    for (auto it = items.crbegin(); it != items.crend(); ++it) {
        if (!it->isPublic || !it->extra.value("resume").toBool())
            continue;
        loadProfile();
        if (profile != app_.store().profileId())
            return;
        const int row = rows_.value(it->key(), -1);
        if (row < 0 || state(row) != State::Paused || jobs_.at(row).resumeBlocked ||
            !jobs_.at(row).item.isPublic)
            continue;
        const auto &job = jobs_.at(row);
        if (job.automaticOwner == "playlist") {
            const auto *offline = findChild<PlaylistOffline *>();
            if (!offline || !offline->protects(it->key()))
                continue;
        }
        if (queue_.isEmpty() &&
            (QFileInfo(directory_.absolutePath()).isSymLink() || !directory_.mkpath(".")))
            return app_.notice(tr("Cannot write to the downloads folder."));
        jobs_[row].state = State::Queued;
        queue_.enqueue(it->key());
    }
    if (!queue_.isEmpty()) {
        emit dataChanged(index(0, Status), index(rowCount() - 1, Status));
        resolveNext();
    }
}

void Downloads::enqueue(const MediaItem &item) {
    addRequests(app_.store().profileId(), {item}, false);
}

void Downloads::enqueueBatch(const QString &profileId, const Items &items) {
    addRequests(profileId, items, true);
}

bool Downloads::enqueuePlaylist(const QString &profileId, const Items &songs, const QString &format) {
    if ((format != "original" && format != "mp3" && format != "opus" && format != "m4a") ||
        app_.store().setting("incognito", false).toBool() ||
        std::any_of(songs.cbegin(), songs.cend(), [](const MediaItem &item) {
            return item.kind != Kind::Song || !eligiblePublicDownload(item);
        }))
        return false;
    return addRequests(profileId, songs, true, format);
}

void Downloads::pauseMatching(const std::function<bool(const Job &)> &matches) {
    if (!loaded_ && !app_.store().count(queueName))
        return;
    const auto profile = app_.store().profileId();
    loadProfile();
    if (profile != app_.store().profileId())
        return;
    if (active_.isValid() && matches(jobs_.at(active_.row())))
        stopActive();
    if (profile != app_.store().profileId())
        return;
    QSet<QString> paused;
    for (auto &job : jobs_) {
        if (job.state == State::Ready || job.state == State::Failed || job.resumeBlocked || !matches(job))
            continue;
        job.resumeBlocked = true;
        job.state = State::Paused;
        paused.insert(job.item.key());
    }
    if (paused.isEmpty())
        return;
    queue_.removeIf([&paused](const QString &key) { return paused.contains(key); });
    persistPauses(paused);
    if (profile != app_.store().profileId())
        return;
    if (rowCount())
        emit dataChanged(index(0, Status), index(rowCount() - 1, Speed));
    resolveNext();
}

void Downloads::pausePlaylist(const QSet<QString> &keys) {
    if (!keys.isEmpty())
        pauseMatching([&keys](const Job &job) {
            return job.automaticOwner == "playlist" && keys.contains(job.item.key());
        });
}

void Downloads::updatePlaylistPolicy(QSet<QString> wifiOnly, const QSet<QString> &released) {
    const bool changed = playlistWifiOnly_ != wifiOnly;
    playlistWifiOnly_ = std::move(wifiOnly);
    pausePlaylist(released);
    if (!changed || (!active_.isValid() && queue_.isEmpty()))
        return;
    refreshNetworkRequirements();
    applyPolicy(false);
    if (rowCount())
        emit dataChanged(index(0, Status), index(rowCount() - 1, Status));
}

void Downloads::pauseAutomaticEpisodes(const QString &showId) {
    pauseMatching([&showId](const Job &job) {
        return job.item.kind == Kind::Episode && !job.automaticOwner.isEmpty() &&
               (showId.isEmpty() || job.automaticOwner == "podcast:" + showId);
    });
}

bool Downloads::enqueueUpcoming(const QString &profileId, const Items &songs, const QString &format,
                                MusicQuality quality, bool wifiOnly, bool removeSponsors) {
    auto &store = app_.store();
    if (profileId != store.profileId() || !app_.canSaveQueue() ||
        store.setting("incognito", false).toBool() ||
        (format != "original" && format != "mp3" && format != "m4a" && format != "opus") ||
        (removeSponsors && downloadSkipCategories(store).isEmpty()) ||
        std::any_of(songs.cbegin(), songs.cend(), [](const MediaItem &item) {
            return item.kind != Kind::Song || !eligiblePublicDownload(item);
        }))
        return false;
    return addRequests(profileId, songs, true, format, UpcomingOptions{quality, wifiOnly, removeSponsors});
}

bool Downloads::addRequests(QString profileId, const Items &items, bool batch, const QString &musicOverride,
                            std::optional<UpcomingOptions> upcoming) {
    auto &store = app_.store();
    if (profileId != store.profileId() || items.isEmpty())
        return false;
    loadProfile();
    if (profileId != store.profileId())
        return false;
    const auto mode = videoMode(store.setting("downloadVideoMode").toInt());
    const auto videoFormat = selectedFormat(Kind::Video, store.setting("downloadVideoContainer").toString());
    const auto musicFormat =
        selectedFormat(Kind::Song, musicOverride.isEmpty() ? store.setting("downloadMusicFormat").toString()
                                                           : musicOverride);
    const auto quality = musicFormat == DownloadFormat::Original
                             ? MusicQuality::Highest
                             : selectedQuality(musicFormat, store.setting("downloadMusicQuality").toInt());
    const bool removeSponsors =
        upcoming ? upcoming->removeSponsors
                 : (QJsonValue::fromVariant(store.setting("downloadRemoveSponsors")).toBool() &&
                    !downloadSkipCategories(store).isEmpty());
    static const QRegularExpression videoId(R"(\A[A-Za-z0-9_-]{11}\z)");
    QSet<QString> seen;
    QList<Job> added;
    for (const auto &item : items) {
        if (!downloadable(item) || item.extra.value("isUpcoming").toBool())
            continue;
        if (batch && (item.kind == Kind::Episode || item.url.isLocalFile() ||
                      item.extra.value("downloaded").toBool() || item.extra.value("libraryPath").toBool() ||
                      !videoId.match(item.id).hasMatch()))
            continue;
        Job job;
        job.item = item.kind == Kind::Episode && !item.url.isLocalFile() ? item : persistentItem(item);
        job.item.extra.remove("chapters");
        if (!musicOverride.isEmpty() && !upcoming)
            job.automaticOwner = "playlist";
        if (item.kind == Kind::Episode && item.extra.value("automaticEpisode").toBool()) {
            const auto showId = item.extra.value("podcastShowId").toString();
            if (showId.isEmpty() || store.setting("incognito", false).toBool())
                return false;
            job.automaticOwner = "podcast:" + showId;
            job.item.extra.remove("automaticEpisode");
        }
        if (item.kind == Kind::Video) {
            job.mode = mode;
            if (job.mode == VideoMode::AudioOnly)
                job.item.kind = Kind::Song;
        }
        if (job.item.kind == Kind::Video)
            job.format = videoFormat;
        else if (job.item.kind == Kind::Song) {
            job.format = musicFormat;
            job.quality = upcoming ? selectedQuality(musicFormat, int(upcoming->quality)) : quality;
            job.wifiOnly = upcoming && upcoming->wifiOnly;
            job.removeSponsors = removeSponsors && eligiblePublicDownload(item);
            job.explicitEdit = job.removeSponsors && upcoming.has_value();
        }
        const auto key = job.item.key();
        if (seen.contains(key))
            continue;
        seen.insert(key);
        const int row = rows_.value(key, -1);
        if (row < 0) {
            constexpr int maxEpisodes = 1000;
            if (job.item.kind == Kind::Episode &&
                std::count_if(jobs_.cbegin(), jobs_.cend(), [](const Job &entry) {
                    return entry.item.kind == Kind::Episode;
                }) >= maxEpisodes) {
                app_.notice(
                    tr("Up to %1 episodes can be saved. Remove an episode and try again.").arg(maxEpisodes));
                return false;
            }
            added.append(job);
            continue;
        }
        if (batch || !job.automaticOwner.isEmpty())
            continue;
        validateSavedFile(row);
        const auto &existing = jobs_.at(row);
        if ((existing.state == State::Paused || existing.state == State::Failed) && canToggle(row)) {
            togglePaused(row);
        } else if (existing.state == State::Failed) {
            const auto error = existing.error;
            updateRow(row);
            app_.notice(error);
        } else if (existing.state == State::Ready && existing.item.isAudio() != job.item.isAudio()) {
            app_.notice(
                tr("This episode changed format. Remove the saved version in Downloads to replace it."));
        } else {
            app_.notice(tr("Already in Downloads."));
        }
        return false;
    }
    if (added.isEmpty()) {
        if (!musicOverride.isEmpty() || items.first().extra.value("automaticEpisode").toBool())
            return true;
        app_.notice(batch ? tr("No new downloadable items in this selection.")
                          : tr("Select a video, song or episode to download."));
        return false;
    }
    if (QFileInfo(directory_.absolutePath()).isSymLink() || !directory_.mkpath(".")) {
        app_.notice(tr("Cannot write to the downloads folder."));
        return false;
    }
    try {
        const bool resume = !store.setting("incognito", false).toBool();
        if (added.size() == 1) {
            store.save(queueName, queueRecord(added.first(), resume));
        } else {
            Items records;
            records.reserve(added.size());
            for (auto it = added.crbegin(); it != added.crend(); ++it)
                records.append(queueRecord(*it, resume));
            records.append(store.items(queueName));
            store.replace(queueName, records);
        }
    } catch (const std::runtime_error &) {
        app_.notice(tr("Could not save the download queue."));
        return false;
    }
    if (profileId != store.profileId() || !loaded_)
        return false;
    beginInsertRows({}, rowCount(), rowCount() + int(added.size()) - 1);
    for (const auto &job : std::as_const(added)) {
        appendJob(job);
        queue_.enqueue(job.item.key());
    }
    endInsertRows();
    if (upcoming && (!app_.canSaveQueue() || store.setting("incognito", false).toBool())) {
        QSet<QString> inserted;
        for (const auto &job : std::as_const(added))
            inserted.insert(job.item.key());
        pauseMatching([&inserted](const Job &job) { return inserted.contains(job.item.key()); });
        app_.notice(tr("The queue changed. Review the paused downloads."));
        return false;
    }
    if (!added.first().automaticOwner.isEmpty() && store.setting("incognito", false).toBool()) {
        pauseMatching([](const Job &job) { return !job.automaticOwner.isEmpty(); });
        return false;
    }
    app_.notice(
        batch ? tr("Queued %1 downloads. Skipped %2.").arg(added.size()).arg(items.size() - added.size())
              : tr("Queued %1").arg(items.first().title));
    resolveNext();
    return true;
}

void Downloads::configurePolicy() {
    const auto &store = app_.store();
    transferAlerts_ = QJsonValue::fromVariant(store.setting("downloadTransferNotifications")).toBool() &&
                      !store.setting("incognito", false).toBool();
    if (!transferAlerts_) {
        progressMilestone_ = -1;
        failedAlert_ = QModelIndex{};
    }
    const auto previous = quotaBytes_;
    constexpr qint64 mib = 1024 * 1024;
    quotaBytes_ = qMax(0, store.setting("downloadQuotaMiB", 0).toInt()) * mib;
    wifiOnly_ = store.setting("downloadWifiOnly", false).toBool();
    chargingOnly_ = store.setting("downloadChargingOnly", false).toBool();
    refreshNetworkRequirements();
    applyPolicy(previous != quotaBytes_);
}

bool Downloads::requiresWifi(const Job &job) const {
    return job.wifiOnly || (job.automaticOwner == "playlist" && playlistWifiOnly_.contains(job.item.key()));
}

bool Downloads::queuedWifiOnly(const QString &key) const {
    const int row = rows_.value(key, -1);
    return row >= 0 && requiresWifi(jobs_.at(row));
}

void Downloads::refreshNetworkRequirements() {
    while (!queue_.isEmpty()) {
        const int row = rows_.value(queue_.head(), -1);
        if (row >= 0 && state(row) == State::Queued)
            break;
        queue_.dequeue();
    }
    const bool checkWifi = wifiOnly_ || (active_.isValid() && requiresWifi(jobs_.at(active_.row()))) ||
                           (!queue_.isEmpty() && queuedWifiOnly(queue_.head()));
    const QSignalBlocker guard(policy_);
    policy_->setRequirements(checkWifi, chargingOnly_);
}

void Downloads::applyPolicy(bool sizeChanged) {
    const bool wifiRequired = wifiOnly_ || (active_.isValid() && requiresWifi(jobs_.at(active_.row())));
    const bool blocked = wifiRequired ? !policy_->allowed() : !policy_->powerReason().isEmpty();
    if (active_.isValid() && (blocked || sizeChanged) && state(active_.row()) != State::Muxing) {
        const auto interrupted = active_;
        stopActive();
        if (!interrupted.isValid())
            return;
        auto &job = jobs_[interrupted.row()];
        job.state = State::Queued;
        queue_.prepend(job.item.key());
        updateRow(interrupted.row());
    }
    resolveNext();
}

qint64 Downloads::remainingBytes(const Job *exclude) const {
    if (!quotaBytes_)
        return std::numeric_limits<qint64>::max();
    qint64 remaining = quotaBytes_;
    const auto count = [&remaining](qint64 size) { remaining -= qBound<qint64>(0, size, remaining); };
    for (const auto &job : jobs_) {
        if (&job == exclude || job.item.kind == Kind::LocalAudio || job.item.kind == Kind::LocalVideo)
            continue;
        if (job.item.url.isLocalFile()) {
            count(job.state == State::Ready ? job.progress.bytes
                                            : QFileInfo(job.item.url.toLocalFile()).size());
        } else if (job.hasInputs()) {
            count(job.videoBytes);
            count(job.audioBytes);
        } else {
            if (!job.trackPair.isEmpty())
                count(job.videoBytes);
            count(job.progress.bytes);
        }
        if (!remaining)
            break;
    }
    return remaining;
}

void Downloads::updateReason() {
    auto reason = wifiOnly_ ? policy_->reason() : policy_->powerReason();
    if (reason.isEmpty() && !remainingBytes())
        reason = tr("Download storage limit reached. Free space or raise the limit in Download options.");
    const auto wifi = policy_->wifiReason();
    if (reason.isEmpty() && !wifi.isEmpty() && !active_.isValid() && !queue_.isEmpty() &&
        std::all_of(queue_.cbegin(), queue_.cend(),
                    [this](const QString &key) { return queuedWifiOnly(key); }))
        reason = wifi;
    if (reason == waitingReason_ && wifi == wifiWaitingReason_)
        return;
    waitingReason_ = reason;
    wifiWaitingReason_ = wifi;
    if (rowCount())
        emit dataChanged(index(0, Status), index(rowCount() - 1, Status));
    emit waitingReasonChanged();
}

void Downloads::resolveNext() {
    refreshNetworkRequirements();
    updateReason();
    if (active_.isValid() || muxCancellation_)
        return;
    for (qsizetype offset = 0; offset < queue_.size();) {
        const int row = rows_.value(queue_.at(offset), -1);
        if (row < 0 || state(row) != State::Queued) {
            queue_.removeAt(offset);
            continue;
        }
        auto &job = jobs_[row];
        if (job.directComplete) {
            if (completeFile(pathFor(job.item, "part"), job.progress.total)) {
                queue_.removeAt(offset);
                active_ = index(row, Title);
                job.progress.bytes = job.progress.total;
                return finish({});
            }
            job.directComplete = false;
        }
        const bool local = !job.removeSponsors && job.hasInputs() &&
                           (!job.videoBytes || completeFile(pathFor(job.item, "part"), job.videoBytes)) &&
                           (!job.audioBytes || completeFile(pathFor(job.item, job.part()), job.audioBytes));
        if (!local && (!waitingReason_.isEmpty() || (requiresWifi(job) && !wifiWaitingReason_.isEmpty()))) {
            ++offset;
            continue;
        }
        queue_.removeAt(offset);
        active_ = index(row, Title);
        if (local && job.item.kind == Kind::Song && job.format == DownloadFormat::Original &&
            job.audioBytes > 0 && !job.videoBytes && job.trackPair.isEmpty()) {
            job.progress.bytes = job.progress.total = job.audioBytes;
            job.audioBytes = 0;
            job.directComplete = true;
            return finish({});
        }
        if (local)
            return startMux();
        job.state = State::Resolving;
        auto request = job.item;
        job.item.extra.remove("failedInstances");
        if (job.mode == VideoMode::AudioOnly)
            request.kind = Kind::Video;
        if (job.removeSponsors) {
            const auto query = downloadSegmentQuery(
                app_.store(), request,
                job.explicitEdit ||
                    QJsonValue::fromVariant(app_.store().setting("downloadRemoveSponsors")).toBool());
            if (!query)
                return finish(tr("SponsorBlock removal is unavailable. Check the download option, privacy "
                                 "mode and Skip categories."));
            job.edited = false;
            segmentQuery_ = *query;
            if (job.explicitEdit)
                request.extra.insert("downloadSponsorExplicit", true);
            request.extra.insert("downloadSponsorCategories", segmentQuery_.options.value("categories"));
        }
        if (job.quality != MusicQuality::Highest)
            request.extra.insert("downloadAudioKbps", int(job.quality) / 1000);
        resolveId_ = app_.resolve(request, job.item.isAudio(), true);
        updateRow(row);
        return;
    }
}

void Downloads::resolved(quint64 id, const Source &source) {
    if (!resolveId_ || id != resolveId_ || !active_.isValid())
        return;
    resolveId_ = 0;
    if (!source.error.isEmpty())
        return finish(source.error);
    const auto target = active_;
    auto &requested = jobs_[target.row()];
    if (requested.item.kind != Kind::Episode && source.item.id == requested.item.id &&
        (!source.item.isPublic || restrictedPlaybackOrigin(source.item))) {
        requested.item.isPublic = false;
        preserveOrigin(requested.item, source.item);
        if (!source.instanceId.isEmpty() && source.instanceId == source.item.instanceId)
            requested.item.instanceId = source.instanceId;
        if (!savePending(requested))
            return finish(tr("Could not save download progress."));
        try {
            app_.store().save(queueName, queueRecord(requested, false));
        } catch (const std::runtime_error &) {
            return finish(tr("Could not update the download queue."));
        }
        if (!target.isValid() || active_ != target || resolveId_)
            return;
    }
    auto &job = jobs_[target.row()];
    const bool podcast = job.item.kind == Kind::Episode;
    const auto url = selectedUrl(source, job.mode, job.format);
    if (job.mode == VideoMode::AudioOnly && url.isEmpty())
        return finish(tr("No standalone audio track is available."));
    if (!url.isValid() || url.authority().contains('@') || !source.headers.isEmpty())
        return finish(tr("The download address is unavailable."));
    const Stream *audio = nullptr;
    QByteArray pair;
    if (podcast) {
        if (source.item.key() != job.item.key() || podcasts::publisherUrl(source.url).isEmpty() ||
            podcasts::publisherUrl(source.url) != podcasts::publisherUrl(source.item.url) ||
            !source.audioUrl.isEmpty() || url != source.url)
            return finish(tr("The episode address is unavailable."));
    } else {
        const auto *stream = findStream(source, url);
        const auto *primary = findStream(source, source.url);
        const auto *soundtrack = findStream(source, source.audioUrl);
        if (!leasedUrl(source, source.url) || !leasedUrl(source, url) ||
            (stream && !stream->headers.isEmpty()) || (!source.formats.isEmpty() && !stream) ||
            (!source.audioUrl.isEmpty() &&
             (!primary || !primary->videoOnly || !soundtrack || !soundtrack->audioOnly ||
              soundtrack->videoOnly || !soundtrack->headers.isEmpty() ||
              !leasedUrl(source, source.audioUrl))))
            return finish(tr("No authorized download is available."));
        if (job.removeSponsors) {
            if (!job.item.isPublic || job.item.id != source.item.id || source.instanceId.isEmpty() ||
                source.instanceId != source.item.instanceId)
                return finish(tr("Could not verify the recording for SponsorBlock removal."));
            Result result;
            result.instanceId = source.instanceId;
            result.extra.insert("segments", source.extra.value("downloadSponsorSegments"));
            const auto edits = downloadEdits(app_.store(), source.item, segmentQuery_, result);
            if (!edits.error.isEmpty())
                return finish(edits.error);
            cuts_ = edits.cuts;
        }
        if (stream && stream->videoOnly) {
            if (job.item.kind != Kind::Video || source.item.key() != job.item.key() || stream->audioOnly ||
                !stream->mime.startsWith("video/") || !matchesDownloadFormat(job.format, stream->mime))
                return finish(tr("The selected video track is unavailable."));
            audio = companion(source, *stream, job.format);
            if (!audio)
                return finish(tr("No matching audio track is available."));
            pair = pairIdentity(source, *stream, *audio);
        }
        job.item.extra.remove("chapters");
        if (source.item.id == job.item.id) {
            if (job.item.title.trimmed().isEmpty())
                job.item.title = source.item.title;
            if (job.item.author.trimmed().isEmpty() && !source.item.author.trimmed().isEmpty()) {
                job.item.author = source.item.author;
                job.item.authorId = source.item.authorId;
            } else if (job.item.authorId.isEmpty() && job.item.author == source.item.author) {
                job.item.authorId = source.item.authorId;
            }
            if (job.item.album.trimmed().isEmpty())
                job.item.album = source.item.album;
            if (source.item.durationMs > 0)
                job.item.durationMs = source.item.durationMs;
            if (job.item.kind == Kind::Video && source.item.extra.value("chapters").isArray())
                job.item.extra.insert("chapters", source.item.extra.value("chapters"));
        }
    }
    if (pair != job.trackPair ||
        (job.videoBytes && !completeFile(pathFor(job.item, "part"), job.videoBytes)) ||
        (job.audioBytes && !completeFile(pathFor(job.item, job.part()), job.audioBytes))) {
        if (!removeParts(job.item))
            return finish(tr("Could not replace the previous download tracks."));
        job.trackPair = pair;
        job.videoBytes = job.audioBytes = 0;
        job.progress = {};
        job.resourceKey.clear();
        if (!savePending(job))
            return finish(tr("Could not save download progress."));
    }

    if (!network_)
        network_ = new QNetworkAccessManager(this);
    if (podcast) {
        const auto proxy = podcasts::podcastProxy(app_.store());
        if (!proxy)
            return finish(tr("Check the proxy settings before contacting publishers."));
        network_->setProxy(*proxy);
        job.item = source.item;
    } else {
        network_->setProxy(QNetworkProxy::NoProxy);
    }
    source_ = source;
    source_.url = url;
    source_.audioUrl = audio ? audio->url : QUrl{};
    job.state = State::Downloading;
    startRequest(job.videoBytes ? source_.audioUrl : source_.url);
}

void Downloads::startRequest(const QUrl &url, QSet<QUrl> visited) {
    auto &job = jobs_[active_.row()];
    const bool podcast = job.item.kind == Kind::Episode;
    constexpr int maxRedirects = 5;
    if (podcast && (visited.contains(url) || visited.size() > maxRedirects ||
                    (podcasts::publisherUrl(url).host().endsWith(".onion") &&
                     network_->proxy().type() != QNetworkProxy::Socks5Proxy)))
        return finish(tr("The publisher address or redirect is blocked."));
    visited.insert(url);

    auto previous = job.progress;
    previous.maximumBytes = remainingBytes(&job);
    if (!job.trackPair.isEmpty() && job.videoBytes > 0)
        previous.maximumBytes = qMax<qint64>(0, previous.maximumBytes - job.videoBytes);
    if (!previous.maximumBytes)
        return finish(tr("This download exceeds the profile storage limit."));
    using Content = DownloadProgress::Content;
    if (podcast)
        previous.content = job.item.isAudio() ? Content::AudioEpisode : Content::VideoEpisode;
    else if (!job.trackPair.isEmpty())
        previous.content = job.videoBytes ? Content::AudioTrack : Content::VideoTrack;
    else
        previous.content = job.mode == VideoMode::AudioOnly ? Content::AudioTrack : Content::Media;
    auto mime = job.item.extra.value("mime").toString();
    bool sizeChanged = false;
    QByteArray identity = podcast ? url.toEncoded() : source_.instanceId.toUtf8();
    for (const auto &format : source_.formats) {
        if (format.url == url) {
            mime = format.mime;
            identity += '\n' + mime.toUtf8() + '\n' + format.label.toUtf8() + '\n' + format.language.toUtf8();
            const auto priorSize = job.audioBytes > 0 ? job.audioBytes : previous.total;
            sizeChanged = format.size > 0 && priorSize > 0 && format.size != priorSize;
            break;
        }
    }
    const auto resourceKey = QCryptographicHash::hash(identity, QCryptographicHash::Sha256).toHex();
    const bool sameTrack = !sizeChanged && job.resourceKey == resourceKey;
    if (!sameTrack)
        previous.etag.clear();
    const auto extension = mediaExtension(mime.toLatin1());
    if (!extension.isEmpty())
        previous.extension = extension;
    if (job.removeSponsors && job.audioBytes > 0) {
        if (sameTrack && completeFile(pathFor(job.item, "part"), job.audioBytes)) {
            job.progress.extension = previous.extension;
            job.progress.bytes = job.progress.total = job.audioBytes;
            if (job.format == DownloadFormat::Original && cuts_.isEmpty()) {
                job.audioBytes = 0;
                job.directComplete = true;
                return finish({});
            }
            return startMux();
        }
        job.audioBytes = 0;
    }
    transfer_ = new DownloadTransfer(pathFor(job.item, job.part()), previous, this);
    connect(transfer_, &DownloadTransfer::redirected, this,
            [this, podcast, url, visited](const QUrl &target) {
                const auto next = podcasts::publisherUrl(target);
                if (!podcast || next.isEmpty() || (url.scheme() == "https" && next.scheme() != "https"))
                    return finish(tr("The publisher redirected to an invalid address."));
                transfer_->deleteLater();
                transfer_ = nullptr;
                startRequest(next, visited);
            });
    connect(transfer_, &DownloadTransfer::opened, this, [this, resourceKey] {
        auto &job = jobs_[active_.row()];
        job.resourceKey = resourceKey;
        job.progress = transfer_->progress();
        if (!savePending(job))
            return finish(tr("Could not save download progress."));
        progressMilestone_ = -1;
        reportProgress();
        updateRow(active_.row());
    });
    connect(transfer_, &DownloadTransfer::advanced, this, [this] {
        jobs_[active_.row()].progress = transfer_->progress();
        reportProgress();
        updateRow(active_.row());
    });
    connect(transfer_, &DownloadTransfer::finished, this, &Downloads::transferFinished);

    QNetworkRequest request(url);
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
    request.setAttribute(QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::CookieSaveControlAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::AuthenticationReuseAttribute, QNetworkRequest::Manual);
    request.setTransferTimeout();
    transfer_->configureRequest(request);
    const QPointer<DownloadTransfer> transfer(transfer_);
    updateRow(active_.row());
    if (transfer && transfer == transfer_)
        transfer->start(network_->get(request));
}

void Downloads::reportProgress() {
    if (!transferAlerts_)
        return;
    const auto &job = jobs_.at(active_.row());
    const auto &progress = job.progress;
    constexpr int milestones = 10;
    constexpr qint64 mib = 1024 * 1024;
    const int step = progress.total > 0
                         ? int(double(progress.bytes) * milestones / progress.total)
                         : int(qMin<qint64>(progress.bytes / mib, std::numeric_limits<int>::max()));
    if (step == progressMilestone_)
        return;
    progressMilestone_ = step;
    const auto status = progress.total > 0 ? data(index(active_.row(), Status), Qt::DisplayRole).toString()
                                           : sizeText(progress.bytes);
    DesktopServices::notifyTransfer(app_, tr("Downloading"), job.item.title + " · " + status);
}

void Downloads::clearProgress() {
    if (std::exchange(progressMilestone_, -1) >= 0)
        DesktopServices::dismissTransfer(app_, DesktopServices::TransferAlert::Progress);
}

void Downloads::clearFailure(int row) {
    if (failedAlert_.isValid() && failedAlert_.row() == row) {
        failedAlert_ = QModelIndex{};
        DesktopServices::dismissTransfer(app_, DesktopServices::TransferAlert::Failure);
    }
}

void Downloads::stopTransfer() {
    if (!transfer_)
        return;
    transfer_->cancel();
    jobs_[active_.row()].progress = transfer_->progress();
    transfer_->deleteLater();
    transfer_ = nullptr;
}

void Downloads::stopActive() {
    clearProgress();
    if (resolveId_)
        app_.cancel(std::exchange(resolveId_, 0));
    if (muxCancellation_)
        muxCancellation_->store(true);
    stopTransfer();
    source_ = {};
    cuts_.clear();
    segmentQuery_ = {};
    active_ = QModelIndex{};
}

void Downloads::transferFinished(const QString &error) {
    auto &job = jobs_[active_.row()];
    if (transfer_->interrupted() && job.item.kind != Kind::Episode && job.item.isPublic && source_.lease &&
        source_.item.isPublic && source_.item.id == job.item.id && !source_.instanceId.isEmpty() &&
        source_.item.instanceId == source_.instanceId && !source_.extra.value("noRetry").toBool() &&
        source_.retryable && source_.retryable()) {
        auto failed = source_.extra.value("failedInstances").toArray();
        if (!failed.contains(source_.instanceId))
            failed.append(source_.instanceId);
        job.item.extra.insert("failedInstances", failed);
    }
    if (!error.isEmpty())
        return finish(error);
    stopTransfer();
    if (job.trackPair.isEmpty()) {
        if (job.item.kind == Kind::Song && (job.format != DownloadFormat::Original || !cuts_.isEmpty())) {
            job.audioBytes = job.progress.bytes;
        } else if (job.item.kind == Kind::Video && !job.item.extra.value("chapters").toArray().isEmpty() &&
                   (job.progress.extension == "mp4" || job.progress.extension == "webm")) {
            job.format = downloadFormat(job.progress.extension);
            job.videoBytes = job.progress.bytes;
        } else {
            job.directComplete = true;
            return finish({});
        }
    } else if (!job.videoBytes) {
        job.videoBytes = job.progress.bytes;
        job.progress = {};
        job.resourceKey.clear();
        if (!savePending(job))
            return finish(tr("Could not save download progress."));
        return startRequest(source_.audioUrl);
    } else {
        job.audioBytes = job.progress.bytes;
    }
    if (!savePending(job))
        return finish(tr("Could not save download progress."));
    startMux();
}

bool Downloads::removeParts(const MediaItem &item) {
    if (QFileInfo(directory_.absolutePath()).isSymLink())
        return false;
    for (const auto *suffix : {"part", "audio.part"}) {
        QFile file(pathFor(item, suffix));
        if (file.exists() && !file.remove())
            return false;
    }
    return true;
}

void Downloads::cleanCompleted(const Job &job) {
    if ((job.hasInputs() && !removeParts(job.item)) || !QFile::remove(pathFor(job.item, "pending")))
        app_.notice(tr("Could not remove temporary download files."));
}

void Downloads::startMux() {
    clearProgress();
    auto &job = jobs_[active_.row()];
    const auto video = job.videoBytes ? pathFor(job.item, "part") : QString{};
    const auto audio = job.audioBytes ? pathFor(job.item, job.part()) : QString{};
    if (!job.hasInputs() || (job.videoBytes && !completeFile(video, job.videoBytes)) ||
        (job.audioBytes && !completeFile(audio, job.audioBytes)))
        return finish(tr("The downloaded tracks are incomplete."));
    if (job.videoBytes > std::numeric_limits<qint64>::max() - job.audioBytes ||
        !downloadSpaceAvailable(directory_.absolutePath(), job.videoBytes + job.audioBytes))
        return finish(tr("Not enough space to combine the downloaded tracks."));
    auto format = job.format;
    if (format == DownloadFormat::Original && !cuts_.isEmpty()) {
        const auto &ext = job.progress.extension;
        if (ext == "mp4" || ext == "m4a" || ext == "aac")
            format = DownloadFormat::M4a;
        else if (ext == "webm" || ext == "ogg" || ext == "opus")
            format = DownloadFormat::Opus;
        else if (ext == "mp3")
            format = DownloadFormat::Mp3;
        else
            return finish(
                tr("This audio format cannot be edited. Choose MP3, M4A or Opus for a new download."));
    }
    auto temporary = std::make_shared<MuxOutput>(directory_);
    if (!temporary->folder.isValid() || !temporary->lock.tryLock(0))
        return finish(tr("Could not create a temporary download folder."));
    auto *watcher = new QFutureWatcher<MuxResult>(this);
    auto cancelled = std::make_shared<std::atomic_bool>(false);
    muxCancellation_ = cancelled;
    job.state = State::Muxing;
    source_ = {};
    connect(watcher, &QFutureWatcher<MuxResult>::finished, this,
            [this, watcher, temporary, cancelled, format] {
                watcher->deleteLater();
                muxCancellation_.reset();
                if (cancelled->load())
                    return resolveNext();
                auto &job = jobs_[active_.row()];
                auto result = watcher->result();
                if (!result.error.isEmpty()) {
                    if (!result.retryLocal) {
                        job.videoBytes = job.audioBytes = 0;
                        job.progress = {};
                        job.resourceKey.clear();
                        if (!removeParts(job.item))
                            result.error += tr(" Could not remove temporary download files.");
                    }
                    return finish(result.error);
                }
                finish({}, temporary->file(), downloadExtension(format), result.editedDurationMs);
            });
    watcher->setFuture(QtConcurrent::run(
        [video, audio, temporary, cancelled, format, item = job.item, quality = job.quality, cuts = cuts_] {
            MuxResult result;
            result.error = muxDownload(video, audio, temporary->file(), *cancelled, &result.retryLocal,
                                       format, item, quality, cuts, &result.editedDurationMs);
            return result;
        }));
    updateRow(active_.row());
}

void Downloads::finish(QString error, const QString &output, const QString &extension,
                       qint64 editedDurationMs) {
    const auto target = active_;
    stopActive();
    if (!target.isValid())
        return;
    auto job = jobs_.at(target.row());
    if (!output.isEmpty()) {
        const auto bytes = QFileInfo(output).size();
        if (!completeFile(output, bytes))
            error = tr("Could not save the combined download.");
        if (editedDurationMs > 0) {
            job.item.durationMs = editedDurationMs;
            job.edited = true;
        }
        job.progress = {};
        job.progress.bytes = job.progress.total = bytes;
        job.progress.extension = extension;
    }
    if (error.isEmpty() && job.progress.bytes > remainingBytes(&jobs_.at(target.row())))
        error =
            tr("This download exceeds the profile storage limit. Free space or raise the limit and retry.");
    if (error.isEmpty()) {
        const auto input = output.isEmpty() ? pathFor(job.item, "part") : output;
        QFile file(input);
        const QString finalPath = pathFor(job.item, job.progress.extension);
        const QFileInfo destination(finalPath);
        if (destination.exists() || destination.isSymLink())
            error = tr("A file already exists at the download location.");
        else if (!validExtension(job.progress.extension) || !savePending(job, &jobs_.at(target.row())))
            error = tr("Could not save download progress.");
        else if (!file.rename(finalPath))
            error = file.errorString();
        else if (!saveReady(job)) {
            error = tr("Could not save the download to your library.");
            file.rename(input);
        }
    }
    if (!target.isValid())
        return;
    if (error.isEmpty()) {
        cleanCompleted(job);
    } else {
        job = jobs_.at(target.row());
        job.state = State::Failed;
        job.error = error;
        if (!savePending(job))
            job.error += tr(" Could not save download progress.");
    }
    if (!target.isValid())
        return;
    try {
        if (error.isEmpty())
            app_.store().remove(queueName, job.item);
        else
            app_.store().save(queueName, queueRecord(job, false));
    } catch (const std::runtime_error &) {
        if (error.isEmpty())
            app_.notice(tr("Could not remove the completed item from the download queue."));
        else
            job.error += tr(" Could not save the download queue.");
    }
    if (!target.isValid())
        return;
    jobs_[target.row()] = job;
    QMetaObject::invokeMethod(this, &Downloads::resolveNext, Qt::QueuedConnection);
    updateRow(target.row());
    if (!target.isValid())
        return;
    if (error.isEmpty() && app_.store().setting("downloadNotifications", true).toBool())
        DesktopServices::notify(app_, Page::Downloads, tr("Download complete"), job.item.title);
    if (!error.isEmpty() && transferAlerts_ && state(target.row()) == State::Failed) {
        failedAlert_ = target;
        DesktopServices::notifyTransfer(app_, tr("Download failed"), job.item.title,
                                        [model = QPointer<Downloads>(this), target] {
                                            if (model && target.isValid() && model->failedAlert_ == target &&
                                                model->state(target.row()) == State::Failed)
                                                model->togglePaused(target.row());
                                        });
    }
    app_.notice(error.isEmpty() ? tr("Downloaded %1").arg(job.item.title) : job.error);
}

void Downloads::updateRow(int row) {
    emit dataChanged(index(row, Title), index(row, Speed));
}

void Downloads::togglePaused(int row) {
    changePauseState(row, false);
}

bool Downloads::canRetryWithoutSponsorBlock(int row) const {
    if (!canToggle(row))
        return false;
    const auto &job = jobs_.at(row);
    return job.item.kind == Kind::Song && job.removeSponsors &&
           (job.state == State::Paused || job.state == State::Failed);
}

void Downloads::retryWithoutSponsorBlock(int row) {
    changePauseState(row, true);
}

void Downloads::changePauseState(int row, bool withoutSponsorBlock) {
    if (withoutSponsorBlock ? !canRetryWithoutSponsorBlock(row) : !canToggle(row))
        return;
    clearFailure(row);
    const QPersistentModelIndex target(index(row, Title));
    if (active_.row() == row)
        stopActive();
    if (!target.isValid())
        return;
    auto job = jobs_.at(target.row());
    const bool resume = job.state == State::Paused || job.state == State::Failed;
    if (resume && job.item.url.isLocalFile() && !verifiedCopy(job).url.isEmpty()) {
        job.state = State::Ready;
        job.error.clear();
        jobs_[target.row()] = job;
        return updateRow(target.row());
    }
    const bool missing = resume && job.item.url.isLocalFile();
    if (resume && (QFileInfo(directory_.absolutePath()).isSymLink() || !directory_.mkpath(".")))
        return app_.notice(tr("Cannot write to the downloads folder."));
    job.wifiOnly = requiresWifi(job);
    job.automaticOwner.clear();
    if (withoutSponsorBlock) {
        job.removeSponsors = false;
        job.explicitEdit = false;
        job.edited = false;
    }
    if (missing) {
        Job retry;
        retry.item = persistentItem(job.item);
        retry.mode = job.mode;
        retry.format = job.format;
        retry.quality = job.quality;
        retry.wifiOnly = job.wifiOnly;
        retry.removeSponsors = job.removeSponsors;
        retry.explicitEdit = job.explicitEdit;
        if (!savePending(retry))
            return app_.notice(tr("Cannot write to the downloads folder."));
        try {
            app_.store().remove("downloads", job.item);
        } catch (const std::runtime_error &) {
            return app_.notice(tr("Could not update the download library."));
        }
        if (!target.isValid())
            return;
        job = retry;
    }
    job.state = resume ? State::Queued : State::Paused;
    job.resumeBlocked = !resume;
    job.error.clear();
    if (withoutSponsorBlock && !missing && !savePending(job))
        return app_.notice(tr("Could not save download progress."));
    try {
        app_.store().save(queueName,
                          queueRecord(job, resume && !app_.store().setting("incognito", false).toBool()));
    } catch (const std::runtime_error &) {
        if (withoutSponsorBlock && !missing && target.isValid() && !savePending(jobs_.at(target.row())))
            return app_.notice(tr("Could not save the download queue or restore download progress."));
        if (resume)
            return app_.notice(tr("Could not save the download queue."));
        job.error = tr("Could not save the download queue.");
    }
    if (!target.isValid())
        return;
    if (!missing && !withoutSponsorBlock && !savePending(job))
        job.error = tr("Could not save download progress.");
    if (resume)
        queue_.enqueue(job.item.key());
    else
        queue_.removeAll(job.item.key());
    jobs_[target.row()] = job;
    updateRow(target.row());
    if (!job.error.isEmpty())
        app_.notice(job.error);
    resolveNext();
}

void Downloads::remove(int row) {
    if (row < 0 || row >= rowCount())
        return;
    if (QFileInfo(directory_.absolutePath()).isSymLink())
        return app_.notice(tr("The downloads folder moved."));
    clearFailure(row);
    const QPersistentModelIndex target(index(row, Title));
    if (active_.row() == row)
        stopActive();
    if (!target.isValid())
        return;
    const auto job = jobs_.at(target.row());
    queue_.removeAll(job.item.key());
    const auto failed = [&](const QString &message) {
        if (!target.isValid())
            return;
        auto &existing = jobs_[target.row()];
        existing.state = State::Failed;
        existing.error = message;
        if (!existing.item.url.isLocalFile() && !savePending(existing))
            existing.error += tr(" Could not save download progress.");
        const auto notice = existing.error;
        updateRow(target.row());
        app_.notice(notice);
        resolveNext();
    };
    try {
        app_.store().remove(queueName, job.item);
        if (!target.isValid())
            return;
        QStringList files = {"part", "audio.part", "pending"};
        if (job.item.url.isLocalFile())
            files.prepend(job.progress.extension);
        for (const auto &extension : files) {
            QFile file(pathFor(job.item, extension));
            if (file.exists() && !file.remove())
                return failed(file.errorString());
        }
        app_.store().remove("downloads", job.item);
    } catch (const std::runtime_error &) {
        return failed(tr("Could not update the download library."));
    }
    if (!target.isValid())
        return;
    row = target.row();
    beginRemoveRows({}, row, row);
    jobs_.removeAt(row);
    rows_.remove(job.item.key());
    for (int i = row; i < rowCount(); ++i)
        rows_[jobs_.at(i).item.key()] = i;
    endRemoveRows();
    resolveNext();
}

void Downloads::importMedia(const QString &path) {
    loadProfile();
    QFileInfo file(path);
    if (!file.isFile() || !file.size() || !validExtension(file.suffix().toLower())) {
        app_.notice(tr("Choose a non-empty audio or video file."));
        return;
    }
    const auto mime = QMimeDatabase().mimeTypeForFile(path, QMimeDatabase::MatchContent).name();
    if (!mime.startsWith("audio/") && !mime.startsWith("video/") && mime != "application/ogg") {
        app_.notice(tr("Unrecognized audio or video file."));
        return;
    }
    if (QFileInfo(directory_.absolutePath()).isSymLink() || !directory_.mkpath(".")) {
        app_.notice(tr("Cannot write to the downloads folder."));
        return;
    }
    MediaItem item;
    item.id = QUuid::createUuid().toString(QUuid::WithoutBraces);
    item.kind = mime.startsWith("video/") ? Kind::LocalVideo : Kind::LocalAudio;
    item.title = file.completeBaseName();
    copyMedia(path, pathFor(item, file.suffix().toLower()), item);
}

void Downloads::exportMedia(int row, const QString &path) {
    const auto item = mediaForAction(row);
    if (item.url.isEmpty())
        return;
    const auto directory = QFileInfo(path).dir().canonicalPath();
    const auto root = QDir(app_.store().root()).canonicalPath();
    if (directory.isEmpty() || directory == root || directory.startsWith(root + '/')) {
        app_.notice(tr("Choose a folder outside the download library."));
        return;
    }
    const QFileInfo destination(path);
    const auto suffix = destination.suffix().toLower();
    const auto original = QFileInfo(item.url.toLocalFile()).suffix().toLower();
    if (destination.isSymLink())
        return app_.notice(tr("Choose a destination that is not a symbolic link."));
    if (suffix == original || suffix.isEmpty())
        return copyMedia(item.url.toLocalFile(), path, item);
    const auto format = selectedFormat(item.kind, suffix);
    if (item.kind != Kind::Song || format == DownloadFormat::Original)
        return app_.notice(tr("Use the saved file’s extension or select a supported music format."));
    if (destination.exists())
        return app_.notice(tr("Choose a new file name for the converted recording."));
    auto temporary = std::make_shared<QTemporaryDir>(QDir(directory).filePath(".videre-export-XXXXXX"));
    if (!temporary->isValid())
        return app_.notice(tr("Could not create a temporary export folder."));
    const QPersistentModelIndex target(index(row, Title));
    const auto quality = selectedQuality(format, app_.store().setting("downloadMusicQuality").toInt());
    const auto staged = [temporary, format] {
        return temporary->filePath("audio." + downloadExtension(format));
    };
    const auto cancelled = std::make_shared<std::atomic_bool>(false);
    const auto cancel = [cancelled] { cancelled->store(true); };
    auto *watcher = new QFutureWatcher<QString>(this);
    auto *progress =
        new QProgressDialog(tr("Converting audio…"), tr("Cancel"), 0, 0, qobject_cast<QWidget *>(parent()));
    connect(progress, &QProgressDialog::canceled, watcher, cancel);
    connect(this, &QAbstractItemModel::modelAboutToBeReset, watcher, cancel);
    connect(this, &QAbstractItemModel::rowsRemoved, watcher, [target, cancel] {
        if (!target.isValid())
            cancel();
    });
    connect(watcher, &QObject::destroyed, cancel);
    connect(watcher, &QObject::destroyed, progress, &QObject::deleteLater);
    connect(watcher, &QFutureWatcher<QString>::finished, this, [=, this] {
        watcher->deleteLater();
        if (cancelled->load() || !target.isValid())
            return;
        const auto error = watcher->result();
        if (!error.isEmpty())
            return app_.notice(error);
        if (media(target.row()).url != item.url || destination.dir().canonicalPath() != directory ||
            !QFile::rename(staged(), QDir(directory).filePath(destination.fileName())))
            return app_.notice(
                tr("Could not publish the converted export. Check the source and destination."));
        app_.notice(tr("Export complete."));
    });
    watcher->setFuture(QtConcurrent::run([item, staged, cancelled, format, quality] {
        return muxDownload({}, item.url.toLocalFile(), staged(), *cancelled, nullptr, format, item, quality);
    }));
    progress->show();
}

void Downloads::copyMedia(const QString &from, const QString &to, const MediaItem &item) {
    const bool exporting = item.url.isLocalFile();
    const QPersistentModelIndex source(index(rows_.value(item.key(), -1), Title));
    if (!exporting && !downloadSpaceAvailable(directory_.absolutePath(), QFileInfo(from).size()))
        return app_.notice(tr("Not enough space to import this file."));
    auto *copy = new QTimer(this);
    auto *input = new QFile(from, copy);
    auto *output = new QSaveFile(to, copy);
    if (!input->open(QFile::ReadOnly) || !output->open(QFile::WriteOnly)) {
        app_.notice(input->isOpen() ? output->errorString() : input->errorString());
        copy->deleteLater();
        return;
    }
    auto *progress = new QProgressDialog(exporting ? tr("Exporting…") : tr("Importing…"), tr("Cancel"), 0,
                                         100, qobject_cast<QWidget *>(parent()));
    const auto cancel = [copy, progress] {
        copy->stop();
        copy->deleteLater();
        progress->deleteLater();
    };
    connect(progress, &QProgressDialog::canceled, copy, cancel);
    connect(this, &QAbstractItemModel::modelAboutToBeReset, copy, cancel);
    if (exporting)
        connect(this, &QAbstractItemModel::rowsRemoved, copy, [source, cancel] {
            if (!source.isValid())
                cancel();
        });
    connect(copy, &QObject::destroyed, progress, &QObject::deleteLater);
    connect(copy, &QTimer::timeout, this, [=, this, length = input->size()] {
        constexpr qint64 chunkSize = 512 * 1024;
        const auto block = input->read(chunkSize);
        if (block.isEmpty() || output->write(block) != block.size() || input->pos() > length) {
            cancel();
            return app_.notice(tr("The file could not be copied."));
        }
        if (input->pos() < length) {
            progress->setValue(int(input->pos() * 100.0 / length));
            return;
        }
        cancel();
        if (exporting && (!source.isValid() || media(source.row()).url != item.url))
            return app_.notice(tr("The saved file changed during export."));
        if (!output->commit())
            return app_.notice(output->errorString());
        if (exporting)
            return app_.notice(tr("Export complete."));
        Job job;
        job.item = item;
        job.progress.extension = QFileInfo(to).suffix();
        job.progress.bytes = job.progress.total = length;
        const auto profile = app_.store().profileId();
        if (!saveReady(job)) {
            QFile::remove(to);
            return app_.notice(tr("Could not add the imported file to the library."));
        }
        if (profile != app_.store().profileId() || !loaded_ || rows_.contains(job.item.key()))
            return;
        beginInsertRows({}, rowCount(), rowCount());
        appendJob(job);
        endInsertRows();
        app_.notice(tr("Import complete."));
    });
    copy->start();
}

}
