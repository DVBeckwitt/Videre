#include "core/modules.h"
#include "core/portable.h"
#include "files.h"
#include "panel.h"
#include "portable.h"
#include "profiledialog.h"
#include "sharing.h"
#include "takeout.h"

#include <QApplication>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFileDialog>
#include <QFutureWatcher>
#include <QGroupBox>
#include <QJsonArray>
#include <QLabel>
#include <QLineEdit>
#include <QMessageBox>
#include <QPushButton>
#include <QVBoxLayout>
#include <QtConcurrentRun>

namespace videre {
namespace {
using namespace transfer;

QString formatLabel(Format format) {
    switch (format) {
    case Format::Native:
        return QObject::tr("Videre for Linux");
    case Format::Android:
        return QObject::tr("Videre for Android");
    case Format::NewPipe:
        return QObject::tr("NewPipe subscriptions");
    case Format::MusicHistory:
        return QObject::tr("Music listening history");
    case Format::PlayCounts:
        return QObject::tr("Music play counts (CSV)");
    }
    return {};
}

QString previewText(const Import &incoming, bool wifiOnly) {
    QStringList lines{QObject::tr("%1 · %2 records").arg(formatLabel(incoming.format)).arg(incoming.count)};
    const auto collections = incoming.profile.value("collections").toObject();
    qsizetype playlists = 0;
    for (auto it = collections.begin(); it != collections.end(); ++it) {
        if (it.key().startsWith("playlist:"))
            playlists += it.value().toArray().size();
    }
    const auto labels = QMap<QString, QString>{{"subscriptions", QObject::tr("Subscriptions")},
                                               {"history", QObject::tr("History")},
                                               {"watchLater", QObject::tr("Watch later")},
                                               {"favorites", QObject::tr("Favorites")},
                                               {"playlists", QObject::tr("Playlists")}};
    for (auto it = labels.begin(); it != labels.end(); ++it) {
        const auto count = collections.value(it.key()).toArray().size();
        if (count)
            lines.append(QObject::tr("%1 · %2").arg(it.value()).arg(count));
    }
    if (playlists)
        lines.append(QObject::tr("Playlist entries · %1").arg(playlists));
    const auto settings = incoming.profile.value("settings").toObject();
    if (wifiOnly && !settings.value("downloadWifiOnly").toBool() &&
        (incoming.format == Format::Native || settings.contains("downloadWifiOnly")))
        lines.append(QObject::tr("Wi-Fi only stays on. You can change this in Download options."));
    const auto exceptions = settings.value("community-exceptions-aislist").toArray().size() +
                            settings.value("community-exceptions-aimusic").toArray().size();
    if (exceptions)
        lines.append(QObject::tr("AI content filter exceptions · %1").arg(exceptions));
    if (settings.value("sponsorBlock").toBool())
        lines.append(QObject::tr("This backup enables SponsorBlock requests during video playback."));
    if (settings.value("feedNotifications").toBool() || settings.value("podcastNotifications").toBool())
        lines.append(QObject::tr("This backup enables feed or podcast notifications."));
    lines.append(QObject::tr(
        "Merge keeps existing entries and preferences. Accounts and downloaded files are unchanged."));
    lines.append(incoming.skipped);
    return lines.join('\n');
}

class TakeoutPreview : public QDialog {
public:
    TakeoutPreview(const Takeout &input, const QStringList &playlists, QWidget *parent)
        : QDialog(parent), collections(input.collections), playlists(playlists) {
        setAttribute(Qt::WA_DeleteOnClose);
        setWindowTitle(tr("Review Google Takeout"));
        fitDialog(*this, QSize(480, 470));
        auto *frame = new QVBoxLayout(this);
        auto *panel = new DialogPanel(frame);
        auto *layout = panel->content();
        auto text = [this, layout](const QString &value) {
            auto *label = new QLabel(value, this);
            label->setTextFormat(Qt::PlainText);
            label->setWordWrap(true);
            layout->addWidget(label);
            return label;
        };
        text(tr("Choose a collection"));
        source = new QComboBox(this);
        source->setAccessibleName(tr("Takeout collection"));
        source->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
        int first = -1;
        int liked = -1;
        for (const auto &item : std::as_const(collections)) {
            if (!item.songs.isEmpty()) {
                if (first < 0)
                    first = source->count();
                if (liked < 0 && item.kind == CollectionKind::LikedMusic)
                    liked = source->count();
            }
            source->addItem(item.name);
        }
        source->setCurrentIndex(liked < 0 ? qMax(0, first) : liked);
        layout->addWidget(source);
        summary = text({});
        text(tr("Import into"));
        destination = new QComboBox(this);
        destination->setAccessibleName(tr("Import into"));
        destination->addItem(tr("Favorites"));
        destination->addItem(tr("Local playlist"));
        layout->addWidget(destination);
        name = new QLineEdit(this);
        name->setAccessibleName(tr("Playlist name"));
        name->setPlaceholderText(tr("Playlist name"));
        name->setMaxLength(256);
        layout->addWidget(name);
        notice = text({});
        text(tr("Existing entries are kept. Only song IDs, titles, artists and albums are saved. "
                "This does not download audio or contact Google."));
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Cancel, this);
        save = buttons->addButton(tr("Import songs"), QDialogButtonBox::AcceptRole);
        buttons->button(QDialogButtonBox::Cancel)->setDefault(true);
        frame->addWidget(buttons);
        connect(buttons, &QDialogButtonBox::accepted, this, &QDialog::accept);
        connect(buttons, &QDialogButtonBox::rejected, this, &QDialog::reject);
        connect(destination, &QComboBox::currentIndexChanged, this, &TakeoutPreview::updateDestination);
        connect(name, &QLineEdit::textChanged, this, &TakeoutPreview::updateDestination);
        connect(source, &QComboBox::currentIndexChanged, this, &TakeoutPreview::showCollection);
        showCollection();
    }

    QString importSongs(Store &store) const {
        const auto playlist = playlistName();
        const auto bucket = playlist.isEmpty() ? QStringLiteral("favorites") : "playlist:" + playlist;
        int before;
        try {
            before = store.count(bucket);
        } catch (const std::exception &) {
            return tr("Could not read the profile database.");
        }
        QString error;
        if (!store.importProfile(takeoutProfile(selected(), playlist), false, &error))
            return error;
        try {
            const auto added = store.count(bucket) - before;
            return tr("Songs added · %1. Already saved · %2.")
                .arg(added)
                .arg(selected().songs.size() - added);
        } catch (const std::exception &) {
            return tr("Import complete. Could not read updated totals.");
        }
    }

private:
    QList<TakeoutCollection> collections;
    QStringList playlists;
    QComboBox *source;
    QComboBox *destination;
    QLineEdit *name;
    QLabel *summary;
    QLabel *notice;
    QPushButton *save;

    const TakeoutCollection &selected() const { return collections.at(source->currentIndex()); }

    QString playlistName() const {
        if (destination->currentIndex() == 0)
            return {};
        const auto value = name->text().trimmed();
        for (const auto &existing : playlists)
            if (existing.compare(value, Qt::CaseInsensitive) == 0)
                return existing;
        return value;
    }

    void updateDestination() {
        const bool list = destination->currentIndex() != 0;
        name->setVisible(list);
        const auto value = playlistName();
        save->setEnabled(!selected().songs.isEmpty() && (!list || !value.isEmpty()));
        if (selected().songs.isEmpty())
            notice->setText(tr("No valid songs were found in this collection."));
        else if (list && value.isEmpty())
            notice->setText(tr("Enter a playlist name."));
        else if (list && playlists.contains(value))
            notice->setText(tr("Merge into existing playlist “%1”.").arg(value));
        else
            notice->clear();
    }

    void showCollection() {
        const auto &collection = selected();
        const auto &songs = collection.songs;
        QStringList lines{tr("%1 songs · %2 skipped · %3 duplicates")
                              .arg(songs.size())
                              .arg(collection.skipped)
                              .arg(collection.duplicates)};
        for (int i = 0; i < qMin<qsizetype>(3, songs.size()); ++i) {
            const auto &song = songs.at(i);
            const auto line = song.artist.isEmpty() ? song.title : song.title + " — " + song.artist;
            lines.append(fontMetrics().elidedText(line, Qt::ElideRight, 340));
        }
        if (collection.kind == CollectionKind::MusicLibrary)
            lines.append(tr("Your Music library can include songs you haven’t liked."));
        if (collection.kind == CollectionKind::LikedVideos)
            lines.append(tr("Liked Videos can include non-music videos."));
        if (collection.missingLabels)
            lines.append(tr("Some titles or artists are missing. Song IDs stand in for missing titles."));
        summary->setText(lines.join('\n'));
        name->setText(collection.name);
        destination->setCurrentIndex(1);
        updateDestination();
    }
};

class TransferDialog : public QDialog {
public:
    explicit TransferDialog(App &app, QWidget *parent)
        : QDialog(parent), app(app), store(app.store()), profile(store.profileId()) {
        setAttribute(Qt::WA_DeleteOnClose);
        setWindowTitle(tr("Manage library data"));
        fitDialog(*this, QSize(490, 620));
        connect(&store, &Store::profileAboutToChange, this, &QDialog::reject);
        auto *frame = new QVBoxLayout(this);
        panel = new DialogPanel(frame);
        auto *layout = panel->content();
        const auto name = store.profiles().value(profile);
        layout->addWidget(label(tr("Active profile · %1").arg(name)));
        auto *exportGroup = new QGroupBox(tr("Back up this profile"), this);
        auto *exportLayout = new QVBoxLayout(exportGroup);
        format = new QComboBox(exportGroup);
        format->setAccessibleName(tr("Backup format"));
        for (auto type :
             {Format::Native, Format::Android, Format::NewPipe, Format::MusicHistory, Format::PlayCounts})
            format->addItem(formatLabel(type), static_cast<int>(type));
        exportLayout->addWidget(format);
        auto *description = label({});
        exportButton = new QPushButton(exportGroup);
        auto updateDescription = [this, description] {
            exportButton->setText(selected() == Format::PlayCounts ? tr("Export CSV…") : tr("Export JSON…"));
            switch (selected()) {
            case Format::Native:
                description->setText(tr("Keep your catalog library, preferences, search history, notes and "
                                        "playback positions for another Linux profile."));
                break;
            case Format::Android:
                description->setText(tr("Move supported subscriptions, history, playlists, Music bookmarks, "
                                        "playback and download settings, and filter exceptions to Android."));
                break;
            case Format::NewPipe:
                description->setText(
                    tr("Export channel subscriptions only. This file can also be imported in NewPipe."));
                break;
            case Format::MusicHistory:
                description->setText(tr("Save dated Music plays in Videre JSON. Songs with only a recent "
                                        "history entry contribute their last play."));
                break;
            case Format::PlayCounts:
                description->setText(tr("Create a spreadsheet of recorded plays by song. A recent history "
                                        "entry alone counts as one play. CSV files cannot be restored."));
                break;
            }
        };
        connect(format, &QComboBox::currentIndexChanged, this, updateDescription);
        updateDescription();
        exportLayout->addWidget(description);
        exportLayout->addWidget(exportButton);
        connect(exportButton, &QPushButton::clicked, this, &TransferDialog::exportBackup);
        layout->addWidget(exportGroup);

        auto *importGroup = new QGroupBox(tr("Restore or merge"), this);
        auto *importLayout = new QVBoxLayout(importGroup);
        importLayout->addWidget(
            label(tr("Review a Videre library backup, Music history or NewPipe subscriptions before merging. "
                     "Linux backups can also replace your portable data.")));
        importButton = new QPushButton(tr("Choose JSON file…"), importGroup);
        connect(importButton, &QPushButton::clicked, this, &TransferDialog::chooseImport);
        importLayout->addWidget(importButton);
        takeoutButton = new QPushButton(tr("Import Google Takeout…"), importGroup);
        connect(takeoutButton, &QPushButton::clicked, this, &TransferDialog::chooseTakeout);
        importLayout->addWidget(takeoutButton);
        layout->addWidget(importGroup);
        encrypted = new QGroupBox(tr("Encrypted profiles"), this);
        auto *profiles = new QVBoxLayout(encrypted);
        profiles->addWidget(
            label(tr("Password-protected library and settings for every profile. Accounts and "
                     "sessions are excluded. Restores add new profiles.")));
        auto *all = new QPushButton(tr("Back up all profiles…"), encrypted);
        auto *restoreAll = new QPushButton(tr("Restore encrypted profiles…"), encrypted);
        connect(all, &QPushButton::clicked, this,
                [this] { chooseProfiles(store, this, ProfileAction::Save); });
        connect(restoreAll, &QPushButton::clicked, this,
                [this] { chooseProfiles(store, this, ProfileAction::Restore); });
        profiles->addWidget(all);
        profiles->addWidget(restoreAll);
        layout->addWidget(encrypted);
        auto *help = label(tr(
            "Keep unencrypted exports private. They may contain viewing history and personal notes. Logins, "
            "instances, local files and downloads stay on this device. JSON and CSV files can be up to 10 "
            "MiB, Takeout ZIPs up to 64 MiB."));
        help->hide();
        auto *helpButton = new QPushButton(tr("What is in a backup?"), this);
        helpButton->setCheckable(true);
        connect(helpButton, &QPushButton::toggled, help, &QLabel::setVisible);
        connect(
            helpButton, &QPushButton::toggled, this,
            [this, help](bool visible) {
                if (visible)
                    panel->ensureWidgetVisible(help);
            },
            Qt::QueuedConnection);
        layout->addWidget(helpButton);
        layout->addWidget(help);
        status = label({});
        status->setTextInteractionFlags(Qt::TextSelectableByMouse);
        layout->addWidget(status);
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close, this);
        connect(buttons, &QDialogButtonBox::rejected, this, &QDialog::reject);
        frame->addWidget(buttons);
    }

private:
    App &app;
    Store &store;
    const QString profile;
    QComboBox *format;
    QPushButton *exportButton;
    QPushButton *importButton;
    QPushButton *takeoutButton;
    QGroupBox *encrypted;
    QLabel *status;
    DialogPanel *panel;

    void setStatus(const QString &text) {
        status->setText(text);
        QMetaObject::invokeMethod(this, [this] { panel->ensureWidgetVisible(status); }, Qt::QueuedConnection);
    }

    QLabel *label(const QString &text) {
        auto *widget = new QLabel(this);
        widget->setTextFormat(Qt::PlainText);
        widget->setWordWrap(true);
        widget->setText(text);
        return widget;
    }

    bool current() const { return isVisible() && profile == store.profileId(); }

    Format selected() const { return static_cast<Format>(format->currentData().toInt()); }

    void busy(bool value) {
        exportButton->setEnabled(!value);
        importButton->setEnabled(!value);
        takeoutButton->setEnabled(!value);
        encrypted->setEnabled(!value);
        format->setEnabled(!value);
    }

    QJsonObject snapshot(Format type) const {
        if (type == Format::Native || type == Format::Android)
            return store.exportProfile();
        const QStringList names = type == Format::NewPipe ? QStringList{"subscriptions"}
                                                          : QStringList{"history", "musicListeningEvents"};
        QJsonObject groups;
        for (const auto &name : names) {
            QJsonArray items;
            auto source = store.items(name);
            for (auto &item : source) {
                if (name == "history") {
                    if (item.kind != Kind::Song || !profile::portableMedia(item, name))
                        continue;
                } else if (!profile::portableOrigin(item)) {
                    continue;
                }
                QJsonObject record{{"id", item.id}, {"kind", static_cast<int>(item.kind)}};
                if (name == "musicListeningEvents") {
                    record.insert("extra", QJsonObject{{"text", item.extra.value("text")}});
                } else {
                    record.insert("title", item.title);
                    if (name == "history") {
                        record.insert("author", item.author);
                        record.insert("authorId", item.authorId);
                        record.insert("album", item.album);
                        record.insert("durationMs", item.durationMs);
                        record.insert("extra", QJsonObject{{"watchedAt", item.extra.value("watchedAt")},
                                                           {"playedMs", item.extra.value("playedMs")},
                                                           {"musicPlays", item.extra.value("musicPlays")}});
                    }
                }
                items.append(record);
            }
            groups.insert(name, items);
        }
        return {{"version", 1},
                {"collections", groups},
                {"settings", QJsonObject{}},
                {"progress", QJsonObject{}}};
    }

    void exportBackup() {
        const auto type = selected();
        const QMap<Format, QString> names{{Format::Native, "videre-linux.json"},
                                          {Format::Android, "videre-library.json"},
                                          {Format::NewPipe, "newpipe-subscriptions.json"},
                                          {Format::MusicHistory, "videre-music-history.json"},
                                          {Format::PlayCounts, "videre-play-counts.csv"}};
        const auto filter = type == Format::PlayCounts ? tr("CSV files (*.csv)") : tr("JSON files (*.json)");
        chooseDestination(this, names.value(type), filter, [this, type](const QString &path) {
            if (!current())
                return;
            setStatus(tr("Preparing backup…"));
            QJsonObject profileData;
            try {
                profileData = snapshot(type);
            } catch (const std::exception &) {
                setStatus(tr("Could not read the profile database."));
                return;
            }
            struct Export {
                QByteArray bytes;
                QString error;
                QStringList skipped;
            };
            busy(true);
            auto *watcher = new QFutureWatcher<Export>(this);
            connect(watcher, &QFutureWatcher<Export>::finished, this, [this, watcher, path] {
                watcher->deleteLater();
                busy(false);
                if (!current())
                    return;
                auto result = watcher->result();
                if (result.error.isEmpty() &&
                    saveDocument(path, result.bytes, [this] { return current(); }, result.error)) {
                    result.skipped.prepend(tr("Backup saved."));
                    setStatus(result.skipped.join('\n'));
                } else {
                    setStatus(result.error);
                }
            });
            watcher->setFuture(QtConcurrent::run([profileData, type] {
                Export result;
                result.bytes = encode(profileData, type, result.error, result.skipped);
                return result;
            }));
        });
    }

    void chooseTakeout() {
        auto *chooser = new QFileDialog(this, tr("Import Google Takeout"), {},
                                        tr("Takeout ZIP or playlist CSV (*.zip *.ZIP *.csv *.CSV)"));
        chooser->setFileMode(QFileDialog::ExistingFile);
        chooser->setAttribute(Qt::WA_DeleteOnClose);
        connect(chooser, &QFileDialog::fileSelected, this, [this](const QString &path) {
            if (!current())
                return;
            busy(true);
            setStatus(tr("Reading playlists on this device…"));
            auto *watcher = new QFutureWatcher<Takeout>(this);
            connect(watcher, &QFutureWatcher<Takeout>::finished, this, [this, watcher] {
                watcher->deleteLater();
                busy(false);
                if (!current())
                    return;
                const auto result = watcher->result();
                setStatus(result.error);
                if (!result.error.isEmpty())
                    return;
                QStringList names;
                try {
                    for (const auto &key : store.collections())
                        if (key.startsWith("playlist:"))
                            names.append(key.mid(9));
                    for (const auto &entry : store.items("playlists"))
                        if (entry.id.startsWith("playlist:"))
                            names.append(entry.id.mid(9));
                } catch (const std::exception &) {
                    setStatus(tr("Could not read the profile database."));
                    return;
                }
                names.removeDuplicates();
                auto *preview = new TakeoutPreview(result, names, this);
                connect(preview, &QDialog::accepted, this, [this, preview] {
                    if (current())
                        setStatus(preview->importSongs(store));
                });
                preview->open();
            });
            watcher->setFuture(QtConcurrent::run([path] { return readTakeout(path); }));
        });
        chooser->open();
    }

    void chooseImport() {
        auto *chooser = new QFileDialog(this, tr("Import library data"), {}, tr("JSON files (*.json)"));
        chooser->setFileMode(QFileDialog::ExistingFile);
        chooser->setAttribute(Qt::WA_DeleteOnClose);
        connect(chooser, &QFileDialog::fileSelected, this, [this](const QString &path) {
            if (!current())
                return;
            busy(true);
            setStatus(tr("Checking the selected file…"));
            auto *watcher = new QFutureWatcher<Import>(this);
            connect(watcher, &QFutureWatcher<Import>::finished, this, [this, watcher] {
                watcher->deleteLater();
                busy(false);
                if (!current())
                    return;
                const auto result = watcher->result();
                setStatus(result.error);
                if (result.error.isEmpty())
                    review(result);
            });
            watcher->setFuture(QtConcurrent::run([path] {
                Import result;
                const auto bytes = readDocument(path, result.error);
                return result.error.isEmpty() ? decode(bytes) : result;
            }));
        });
        chooser->open();
    }

    void review(const Import &incoming) {
        auto *box =
            new QMessageBox(QMessageBox::Question, tr("Import library data"), {}, QMessageBox::Cancel, this);
        box->setAttribute(Qt::WA_DeleteOnClose);
        box->setTextFormat(Qt::PlainText);
        box->setText(previewText(incoming, store.setting("downloadWifiOnly", false).toBool()));
        box->setDefaultButton(QMessageBox::Cancel);
        auto *merge = box->addButton(tr("Merge"), QMessageBox::AcceptRole);
        QPushButton *replace = nullptr;
        if (incoming.format == Format::Native)
            replace = box->addButton(tr("Replace…"), QMessageBox::DestructiveRole);
        connect(box, &QMessageBox::buttonClicked, this,
                [this, incoming, merge, replace](QAbstractButton *button) {
                    if (button == merge)
                        restore(incoming.profile, false);
                    else if (replace && button == replace)
                        confirmReplace(incoming.profile);
                });
        box->open();
    }

    void confirmReplace(const QJsonObject &data) {
        auto *box = new QMessageBox(
            QMessageBox::Warning, tr("Replace this profile’s library?"),
            tr("All portable collections, preferences and playback positions in the active profile will be "
               "removed before restoring this backup. This cannot be undone."),
            QMessageBox::Cancel, this);
        box->setAttribute(Qt::WA_DeleteOnClose);
        box->setDefaultButton(QMessageBox::Cancel);
        auto *replace = box->addButton(tr("Replace library"), QMessageBox::DestructiveRole);
        connect(box, &QMessageBox::buttonClicked, this, [this, data, replace](QAbstractButton *button) {
            if (button == replace)
                restore(data, true);
        });
        box->open();
    }

    void restore(const QJsonObject &data, bool replace) {
        if (!current())
            return;
        if (replace && app.state().status != PlaybackStatus::Stopped &&
            app.state().status != PlaybackStatus::Error) {
            setStatus(tr("Stop playback before replacing the library."));
            return;
        }
        QString error;
        if (store.importProfile(data, replace, &error))
            setStatus(replace ? tr("Library restored.") : tr("Library data merged."));
        else
            setStatus(error);
    }
};
}

void installTransfer(App &app) {
    QObject::connect(&app, &App::transferRequested, &app, [&app] {
        auto *dialog = new TransferDialog(app, QApplication::activeWindow());
        dialog->open();
    });
    QObject::connect(&app, &App::shareRequested, &app, [&app](const MediaItem &item) {
        transfer::showSharing(app, item, QApplication::activeWindow());
    });
}
}
