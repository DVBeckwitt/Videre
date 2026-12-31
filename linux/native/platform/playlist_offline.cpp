#include "playlist_offline.h"
#include "downloads.h"
#include "download_segments.h"
#include "core/sources.h"
#include "recommendations/preferences.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFormLayout>
#include <QLabel>
#include <QPushButton>
#include <QSignalBlocker>
#include <QTimer>
#include <QVBoxLayout>
#include <algorithm>
#include <stdexcept>

namespace videre {
namespace {

constexpr auto policy = "offlinePlaylists";
const QString prefix = QStringLiteral("playlist:");
const QStringList formats{"original", "m4a", "opus", "mp3"};

bool local(const QString &id) {
    return id.startsWith(prefix) && !id.mid(prefix.size()).trimmed().isEmpty();
}

bool unrelatedRememberedAccount(const Store &store, const QString &id) {
    if (store.setting("accountSessionBindings").toMap().value(id).toString().isEmpty())
        return false;
    const auto instances = store.instances();
    const auto account = std::find_if(instances.cbegin(), instances.cend(),
                                      [&](const Instance &instance) { return instance.id == id; });
    if (account == instances.cend() || account == instances.cbegin() ||
        account->options.contains("downloadPrimary") || account->options.contains("downloadBackup"))
        return false;
    const auto queue = store.items("downloadQueue");
    return std::none_of(queue.cbegin(), queue.cend(), [&](const MediaItem &item) {
        return item.instanceId == id && item.extra.value("automaticOwner").toString() == "playlist";
    });
}

QMap<QString, MediaItem> localPlaylists(const Store &store) {
    QMap<QString, MediaItem> result;
    for (const auto &item : store.items("playlists"))
        if (item.kind == Kind::Playlist && local(item.id))
            result.insert(item.id, item);
    for (const auto &id : store.collections()) {
        if (!local(id) || result.contains(id))
            continue;
        MediaItem item;
        item.id = id;
        item.title = id.mid(prefix.size());
        item.kind = Kind::Playlist;
        result.insert(id, item);
    }
    return result;
}

Items songs(const Store &store, const QString &id) {
    Items result;
    QSet<QString> seen;
    for (const auto &item : store.items(id)) {
        const auto &extra = item.extra;
        if (item.kind != Kind::Song || !eligiblePublicDownload(item) || item.title.trimmed().isEmpty() ||
            extra["filtered"].toBool() || extra["filterHide"].toBool() || seen.contains(item.id))
            continue;
        seen.insert(item.id);
        result.append(item);
    }
    return result;
}

}

PlaylistOffline::PlaylistOffline(App &app, Downloads &downloads)
    : QObject(&downloads), app_(app), downloads_(downloads) {
    auto &store = app_.store();
    connect(&store, &Store::profileAboutToChange, this, [this] {
        ++generation_;
        scheduled_ = false;
        profile_.clear();
        pins_.clear();
        protected_.clear();
    });
    connect(&store, &Store::profileChanged, this, &PlaylistOffline::load);
    connect(&app_, &App::accountSessionChanged, this, [this](const QString &id, bool signedIn) {
        if (signedIn && !protected_.isEmpty() && unrelatedRememberedAccount(app_.store(), id))
            return;
        suspend();
    });
    connect(&store, &Store::settingChanged, this, [this](const QString &key) {
        if (key == "incognito") {
            if (app_.store().setting(key).toBool())
                suspend();
            else
                schedule();
            emit changed();
        }
    });
    connect(&store, &Store::collectionChanged, this, [this](const QString &name) {
        if (name == "playlists" || local(name)) {
            if (name == "playlists" && !pins_.isEmpty() && !save(activePins()))
                return;
            if (name == "playlists" ||
                std::any_of(pins_.cbegin(), pins_.cend(), [&](const Pin &pin) { return pin.id == name; }))
                schedule();
            emit changed();
        } else if (name == "downloads" || name == "downloadQueue") {
            emit changed();
        }
    });
    load();
}

void PlaylistOffline::load() {
    profile_ = app_.store().profileId();
    const auto list = app_.store().setting(policy).toList();
    QSet<QString> seen;
    for (const auto &entry : list) {
        const auto map = entry.toMap();
        Pin pin{map.value("id").toString(), map.value("identity").toString(), map.value("format").toString(),
                map.value("songs").toStringList(), map.value("wifiOnly").toBool()};
        if (!local(pin.id) || !pin.identity.startsWith("local:") || !formats.contains(pin.format) ||
            seen.contains(pin.id))
            continue;
        seen.insert(pin.id);
        pins_.append(pin);
    }
    updateMembership();
    reconcile();
    emit changed();
}

void PlaylistOffline::updateMembership() {
    QSet<QString> held;
    QSet<QString> wifiOnly;
    for (const auto &pin : pins_) {
        for (const auto &key : pin.songs) {
            held.insert(key);
            if (pin.wifiOnly)
                wifiOnly.insert(key);
        }
    }
    const auto released = protected_ - held;
    protected_ = std::move(held);
    downloads_.updatePlaylistPolicy(std::move(wifiOnly), released);
}

bool PlaylistOffline::protects(const QString &key) const {
    return profile_ == app_.store().profileId() && protected_.contains(key);
}

void PlaylistOffline::schedule() {
    if (scheduled_ || pins_.isEmpty() || app_.store().setting("incognito", false).toBool())
        return;
    scheduled_ = true;
    QMetaObject::invokeMethod(
        this,
        [this, generation = generation_] {
            if (generation != generation_)
                return;
            scheduled_ = false;
            reconcile();
        },
        Qt::QueuedConnection);
}

void PlaylistOffline::suspend() {
    ++generation_;
    scheduled_ = false;
    const auto keys = protected_;
    if (!keys.isEmpty())
        downloads_.pausePlaylist(keys);
}

bool PlaylistOffline::save(const QList<Pin> &pins) {
    if (pins == pins_)
        return true;
    QVariantList records;
    for (const auto &pin : pins)
        records.append(QVariantMap{{"id", pin.id},
                                   {"identity", pin.identity},
                                   {"format", pin.format},
                                   {"songs", pin.songs},
                                   {"wifiOnly", pin.wifiOnly}});
    const auto generation = ++generation_;
    scheduled_ = false;
    try {
        app_.store().setSetting(policy, pins.isEmpty() ? QVariant{} : QVariant(records));
    } catch (const std::runtime_error &) {
        app_.notice(tr("Could not save offline playlists. Check available storage."));
        return false;
    }
    if (generation != generation_ || profile_ != app_.store().profileId())
        return false;
    pins_ = pins;
    updateMembership();
    emit changed();
    return generation == generation_;
}

bool PlaylistOffline::setEnabled(const QString &profileId, const QString &id, bool enabled,
                                 const QString &format, bool wifiOnly) {
    auto &store = app_.store();
    if (profileId != profile_ || profileId != store.profileId() || !local(id))
        return false;
    auto updated = pins_;
    auto found = std::find_if(updated.begin(), updated.end(), [&](const Pin &pin) { return pin.id == id; });
    if (enabled) {
        if (!formats.contains(format) || store.setting("incognito", false).toBool())
            return false;
        const auto item = localPlaylists(store).value(id);
        if (item.id.isEmpty())
            return false;
        if (found != updated.end())
            return true;
        updated.append({id, recommendationPlaylistId(item), format, {}, wifiOnly});
    } else {
        if (found == updated.end())
            return false;
        updated.erase(found);
    }
    if (!save(updated))
        return false;
    schedule();
    return true;
}

void PlaylistOffline::sync(const QString &profileId, const QString &id) {
    if (profileId != profile_ || !local(id) ||
        std::none_of(pins_.cbegin(), pins_.cend(), [&](const Pin &pin) { return pin.id == id; }))
        return;
    reconcile(id);
}

QList<PlaylistOffline::Pin> PlaylistOffline::activePins() const {
    const auto lists = localPlaylists(app_.store());
    QSet<QString> claimed;
    for (const auto &pin : pins_) {
        if (lists.contains(pin.id) && recommendationPlaylistId(lists.value(pin.id)) == pin.identity)
            claimed.insert(pin.id);
    }
    const auto matched = claimed;
    QList<Pin> result;
    for (auto pin : pins_) {
        if (!matched.contains(pin.id)) {
            const auto it = std::find_if(lists.cbegin(), lists.cend(), [&](const MediaItem &entry) {
                return entry.extra.value("portablePlaylistId").toString() == pin.identity &&
                       !claimed.contains(entry.id);
            });
            if (it == lists.cend())
                continue;
            pin.id = it.key();
            claimed.insert(pin.id);
        }
        result.append(pin);
    }
    return result;
}

void PlaylistOffline::reconcile(const QString &requested) {
    auto &store = app_.store();
    if (pins_.isEmpty() || profile_ != store.profileId() || store.setting("incognito", false).toBool())
        return;
    auto current = activePins();
    Items unique;
    QHash<QString, QString> byFormat;
    QSet<QString> manual;
    for (auto &pin : current) {
        pin.songs.clear();
        for (const auto &song : songs(store, pin.id)) {
            const auto key = song.key();
            pin.songs.append(key);
            if (pin.id == requested)
                manual.insert(key);
            if (!byFormat.contains(key)) {
                byFormat.insert(key, pin.format);
                unique.append(song);
            }
        }
        pin.songs.sort();
    }
    const auto previous = protected_;
    if (!save(current))
        return;
    const auto generation = generation_;
    QStringList pending;
    for (const auto &song : std::as_const(unique))
        if (!previous.contains(song.key()) || manual.contains(song.key()))
            pending.append(song.key());
    if (pending.isEmpty())
        return;
    QSet<QString> missing(pending.cbegin(), pending.cend());
    for (const auto *collection : {"downloads", "downloadQueue"})
        for (const auto &item : store.itemsByKeys(collection, pending))
            missing.remove(item.key());
    QMap<QString, Items> batches;
    for (const auto &song : std::as_const(unique))
        if (missing.contains(song.key()))
            batches[byFormat.value(song.key())].append(song);
    if (!requested.isEmpty() && batches.isEmpty())
        app_.notice(tr("All songs are already in Downloads."));
    const auto profile = profile_;
    for (auto it = batches.cbegin(); it != batches.cend(); ++it) {
        if (generation != generation_)
            return;
        if (!downloads_.enqueuePlaylist(profile, it.value(), it.key())) {
            if (generation == generation_) {
                for (auto &pin : current)
                    pin.songs.removeIf(
                        [&](const QString &key) { return missing.contains(key) && !previous.contains(key); });
                save(current);
            }
            return;
        }
        for (const auto &song : it.value())
            missing.remove(song.key());
    }
}

QList<OfflinePlaylist> PlaylistOffline::playlists() const {
    auto &store = app_.store();
    if (profile_ != store.profileId())
        return {};
    const auto lists = localPlaylists(store);
    QList<OfflinePlaylist> rows;
    QHash<QString, QStringList> members;
    QSet<QString> unique;
    for (const auto &list : lists) {
        OfflinePlaylist row;
        row.id = list.id;
        row.title = list.title.isEmpty() ? list.id.mid(prefix.size()) : list.title;
        for (const auto &pin : pins_) {
            if (pin.id == list.id && pin.identity == recommendationPlaylistId(list)) {
                row.enabled = true;
                row.format = pin.format;
                row.wifiOnly = pin.wifiOnly;
                break;
            }
        }
        auto &keys = members[list.id];
        for (const auto &song : songs(store, list.id)) {
            keys.append(song.key());
            unique.insert(song.key());
        }
        row.total = int(keys.size());
        rows.append(row);
    }
    const auto keys = unique.values();
    QSet<QString> waiting;
    for (const auto &item : store.itemsByKeys("downloadQueue", keys))
        waiting.insert(item.key());
    QSet<QString> available;
    QSet<QString> edited;
    const auto &lookup = PlaybackSources::forApp(app_).download;
    for (const auto &item : store.itemsByKeys("downloads", keys)) {
        const auto copy = lookup ? lookup(item) : std::nullopt;
        if (!copy)
            waiting.insert(item.key());
        else if (copy->extra.value("sponsorSegmentsRemoved").toBool())
            edited.insert(item.key());
        else
            available.insert(item.key());
    }
    for (auto &row : rows) {
        for (const auto &key : members.value(row.id)) {
            if (available.contains(key))
                ++row.available;
            else if (edited.contains(key))
                ++row.edited;
            else if (waiting.contains(key))
                ++row.queued;
        }
    }
    return rows;
}

void PlaylistOffline::manage(QWidget *parent) {
    const auto profile = profile_;
    auto &store = app_.store();
    QDialog dialog(parent);
    dialog.setWindowTitle(tr("Offline playlists"));
    auto *layout = new QVBoxLayout(&dialog);
    auto *description = new QLabel(tr("Keep public songs from a local playlist offline. New songs download "
                                      "automatically while Videre is open. Shared songs use one copy."));
    description->setWordWrap(true);
    layout->addWidget(description);
    auto *form = new QFormLayout;
    auto *playlist = new QComboBox;
    playlist->setObjectName("offlinePlaylist");
    playlist->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
    form->addRow(tr("Playlist"), playlist);
    auto *format = new QComboBox;
    format->setObjectName("offlinePlaylistFormat");
    format->addItem(tr("Original audio"), "original");
    format->addItem("M4A (AAC)", "m4a");
    format->addItem("Opus (Ogg)", "opus");
    format->addItem("MP3", "mp3");
    format->setCurrentIndex(qMax(0, format->findData(store.setting("downloadMusicFormat"))));
    form->addRow(tr("Audio format"), format);
    auto *wifi = new QCheckBox;
    wifi->setObjectName("offlinePlaylistWifiOnly");
    form->addRow(wifi);
    layout->addLayout(form);
    auto *status = new QLabel;
    status->setObjectName("offlinePlaylistStatus");
    status->setWordWrap(true);
    layout->addWidget(status);
    auto *help =
        new QLabel(tr("Sync missing adds songs that are absent from Downloads. Resume paused or failed "
                      "songs in Downloads. Stopping pauses unwanted transfers and keeps saved files."));
    help->setWordWrap(true);
    layout->addWidget(help);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close);
    auto *toggle = buttons->addButton(tr("Keep offline"), QDialogButtonBox::ActionRole);
    toggle->setObjectName("keepPlaylistOffline");
    auto *syncMissing = buttons->addButton(tr("Sync missing"), QDialogButtonBox::ActionRole);
    syncMissing->setObjectName("syncMissingSongs");
    layout->addWidget(buttons);
    connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
    connect(&store, &Store::profileAboutToChange, &dialog, &QDialog::reject);
    QList<OfflinePlaylist> rows;
    const auto update = [&] {
        const auto row = rows.value(playlist->currentIndex());
        const bool incognito = store.setting("incognito", false).toBool();
        const bool present = !row.id.isEmpty();
        playlist->setEnabled(present);
        if (row.enabled)
            format->setCurrentIndex(format->findData(row.format));
        format->setEnabled(present && !row.enabled && !incognito);
        const bool profileWifi = store.setting("downloadWifiOnly", false).toBool();
        wifi->setText(profileWifi ? tr("Wi-Fi only (required by this profile)") : tr("Download on Wi-Fi only"));
        if (profileWifi || row.enabled)
            wifi->setChecked(profileWifi || row.wifiOnly);
        wifi->setEnabled(format->isEnabled() && !profileWifi);
        toggle->setText(row.enabled ? tr("Stop keeping offline") : tr("Keep offline"));
        toggle->setEnabled(present && (row.enabled || !incognito));
        syncMissing->setEnabled(row.enabled && !incognito &&
                                row.total > row.available + row.edited + row.queued);
        if (!present)
            status->setText(tr("Create a local playlist to keep its songs offline."));
        else if (incognito)
            status->setText(tr("Automatic downloads are paused in incognito mode."));
        else {
            auto summary = tr("%1 of %2 songs available offline · %3 unfinished")
                               .arg(row.available)
                               .arg(row.total)
                               .arg(row.queued);
            if (row.edited)
                summary += tr("\nEdited copies (%1) play only from Downloads.").arg(row.edited);
            status->setText(summary);
        }
    };
    const auto refresh = [&] {
        const auto selected = playlist->currentData();
        rows = playlists();
        const QSignalBlocker blocker(playlist);
        playlist->clear();
        for (const auto &row : std::as_const(rows))
            playlist->addItem(row.enabled ? tr("%1 (offline)").arg(row.title) : row.title, row.id);
        playlist->setCurrentIndex(qMax(0, playlist->findData(selected)));
        update();
    };
    QTimer refreshTimer;
    refreshTimer.setSingleShot(true);
    connect(&refreshTimer, &QTimer::timeout, &dialog, refresh);
    connect(this, &PlaylistOffline::changed, &dialog, [&] { refreshTimer.start(); });
    connect(&store, &Store::settingChanged, &dialog, [&](const QString &key) {
        if (key == "downloadWifiOnly") {
            wifi->setChecked(false);
            update();
        }
    });
    connect(playlist, &QComboBox::currentIndexChanged, &dialog, [&] {
        wifi->setChecked(false);
        format->setCurrentIndex(qMax(0, format->findData(store.setting("downloadMusicFormat"))));
        update();
    });
    connect(toggle, &QPushButton::clicked, &dialog, [&] {
        const auto row = rows.value(playlist->currentIndex());
        if (setEnabled(profile, row.id, !row.enabled, format->currentData().toString(),
                       wifi->isEnabled() && wifi->isChecked()))
            refresh();
    });
    connect(syncMissing, &QPushButton::clicked, &dialog,
            [&] { sync(profile, playlist->currentData().toString()); });
    refresh();
    dialog.exec();
}

}
