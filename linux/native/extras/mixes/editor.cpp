#include "windows.h"
#include "list.h"
#include "core/cover.h"
#include "core/durable.h"
#include "recommendations/preferences.h"

#include <QComboBox>
#include <QCoreApplication>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFileDialog>
#include <QLabel>
#include <QLineEdit>
#include <QMenu>
#include <QMessageBox>
#include <QPushButton>
#include <QRandomGenerator>
#include <QScopedValueRollback>
#include <QSignalBlocker>
#include <QTabWidget>
#include <QVBoxLayout>
#include <algorithm>

namespace videre::mixes {
namespace {

constexpr auto folderKey = "folder";
constexpr auto coverKey = "cover";

Items candidates(App &app, bool queue) {
    if (queue && !app.canSaveQueue())
        return {};
    const auto source = queue ? app.queue() : app.store().items("favorites");
    Items items;
    items.reserve(source.size());
    for (const auto &entry : source) {
        if (!entry.isPlayable() || entry.extra.value("openedFile").toBool())
            continue;
        auto row = storedPlaybackItem(entry);
        for (const auto key : {"watchedAt", "playedMs", "positionMs", "musicPlays", "skipped",
                               "playlistId", "playlistTitle", "playlistPosition", "source", "savedAt"})
            row.extra.remove(key);
        items.append(std::move(row));
    }
    return items;
}

Items choose(App &app, QWidget *parent, bool replace, bool queue) {
    QDialog dialog(parent);
    dialog.setWindowTitle(replace ? QObject::tr("Replace entry") : QObject::tr("Add entries"));
    dialog.resize(560, 430);
    auto *layout = new QVBoxLayout(&dialog);
    auto *search = new QLineEdit;
    search->setPlaceholderText(QObject::tr("Filter by title, artist or album"));
    layout->addWidget(search);
    auto *tracks = new TrackList(&dialog);
    if (replace)
        tracks->setSelectionMode(QAbstractItemView::SingleSelection);
    tracks->reset(candidates(app, queue));
    if (tracks->items().isEmpty()) {
        app.notice(queue ? QObject::tr("There is no queue available to save.")
                         : QObject::tr("Bookmark a song or video first."));
        return {};
    }
    layout->addWidget(tracks);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Cancel | QDialogButtonBox::Ok);
    auto *ok = buttons->button(QDialogButtonBox::Ok);
    ok->setText(replace ? QObject::tr("Replace") : QObject::tr("Add selected"));
    ok->setEnabled(false);
    layout->addWidget(buttons);
    QObject::connect(search, &QLineEdit::textChanged, tracks, &TrackList::filter);
    QObject::connect(tracks->selectionModel(), &QItemSelectionModel::selectionChanged, &dialog,
                     [ok, tracks] { ok->setEnabled(tracks->selectionModel()->hasSelection()); });
    QObject::connect(buttons, &QDialogButtonBox::accepted, &dialog, &QDialog::accept);
    QObject::connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
    QObject::connect(tracks, &QListView::activated, &dialog, &QDialog::accept);
    QObject::connect(&app.store(), &Store::profileAboutToChange, &dialog, &QDialog::reject);
    if (dialog.exec() != QDialog::Accepted || tracks->selected().isEmpty())
        return {};
    return tracks->selectionOrAll();
}

class Editor final : public QDialog {
    Q_DECLARE_TR_FUNCTIONS(Editor)
    App &app;
    Store &store;
    const QString profile;
    QTabWidget *tabs = new QTabWidget;
    QComboBox *playlists = new QComboBox;
    QPushButton *create = new QPushButton(tr("New…"));
    QPushButton *cover = new QPushButton(tr("Cover…"));
    QLineEdit *folder = new QLineEdit;
    QLineEdit *search = new QLineEdit;
    QLabel *status = new QLabel;
    TrackList *list = new TrackList;
    QPushButton *up = new QPushButton(tr("Move up"));
    QPushButton *down = new QPushButton(tr("Move down"));
    QPushButton *actions = new QPushButton(tr("Actions"));
    QPushButton *undo = new QPushButton(tr("Undo"));
    QPushButton *save = new QPushButton(tr("Save"));
    QPushButton *discard = new QPushButton(tr("Revert"));
    QPushButton *play = new QPushButton(tr("Play"));
    QPushButton *queue = new QPushButton(tr("Add to queue"));
    MediaItem entry;
    std::optional<Draft> previous;
    bool writing = false;
    bool dirty = false;
    bool conflict = false;

    bool current() const {
        return profile == store.profileId() && !store.setting("incognito", false).toBool();
    }

    bool editable() const { return current() && !entry.id.isEmpty() && !conflict; }

    void updateButtons() {
        const bool loaded = !entry.id.isEmpty();
        const bool hasSongs = !list->items().isEmpty();
        const bool editing = loaded && !conflict;
        const bool movable = editing && search->text().isEmpty() && list->selectionModel()->hasSelection();
        playlists->setEnabled(!dirty && playlists->count());
        create->setEnabled(!dirty);
        cover->setEnabled(editing);
        folder->setEnabled(editing);
        search->setEnabled(loaded);
        actions->setEnabled(editing);
        up->setEnabled(movable);
        down->setEnabled(movable);
        undo->setEnabled(editing && previous.has_value());
        play->setEnabled(editing && hasSongs);
        queue->setEnabled(editing && hasSongs);
        save->setEnabled(editing && dirty);
        discard->setEnabled(dirty || conflict);
        if (conflict)
            status->setText(tr("The playlist changed elsewhere. Revert to reload it before editing."));
        else if (!loaded)
            status->setText(tr("Create a playlist or choose Smart playlists to filter bookmarked music."));
        else
            status->setText(tr("%1 items   ·   %2 selected%3").arg(list->items().size())
                            .arg(list->selectionModel()->selectedRows().size())
                            .arg(dirty ? tr("   ·   Unsaved changes") : QString()));
    }

    void updateCover() {
        const auto image = playlistCover(entry);
        cover->setIcon(image.isNull() ? QIcon() : QIcon(QPixmap::fromImage(image)));
        cover->setIconSize(QSize(36, 36));
    }

    void load() {
        entry = playlists->currentData().value<MediaItem>();
        search->clear();
        previous.reset();
        dirty = false;
        conflict = false;
        list->reset(entry.id.isEmpty() ? Items{} : store.items(entry.id));
        folder->setText(entry.extra.value(folderKey).toString());
        updateCover();
        updateButtons();
    }

    void reload(const QString &preferred) {
        const QSignalBlocker blocked(playlists);
        playlists->clear();
        QMap<QString, MediaItem> available;
        for (const auto &row : store.items("playlists")) {
            if (row.id.startsWith("playlist:"))
                available.insert(row.id, row);
        }
        for (const auto &id : store.collections()) {
            if (id.startsWith("playlist:") && !available.contains(id)) {
                auto row = playlist(id.mid(9));
                row.extra.remove("portablePlaylistId");
                available.insert(id, row);
            }
        }
        int selected = 0;
        auto rows = available.values();
        auto path = [](const MediaItem &row) {
            const auto directory = row.extra.value(folderKey).toString();
            return directory.isEmpty() ? row.title : directory + " / " + row.title;
        };
        std::sort(rows.begin(), rows.end(), [&](const MediaItem &a, const MediaItem &b) {
            return path(a).compare(path(b), Qt::CaseInsensitive) < 0;
        });
        for (const auto &row : std::as_const(rows)) {
            if (row.id == preferred)
                selected = playlists->count();
            playlists->addItem(path(row), QVariant::fromValue(row));
        }
        playlists->setCurrentIndex(selected);
        load();
    }

    void createPlaylist() {
        const auto title = playlistName(store, this, {});
        if (title.isEmpty() || !current() || dirty)
            return;
        auto row = playlist(title);
        store.save("playlists", row);
        reload(row.id);
    }

    void openTarget(const QString &target) {
        if (!current() || !isVisible())
            return;
        tabs->setCurrentIndex(target == "smart-playlists" ? 1 : 0);
        if (!target.startsWith("playlist:") || target == entry.id)
            return;
        if (dirty) {
            status->setText(tr("Save or revert your changes before opening another playlist."));
            return;
        }
        for (int index = 0; index < playlists->count(); ++index) {
            if (playlists->itemData(index).value<MediaItem>().id == target) {
                playlists->setCurrentIndex(index);
                return;
            }
        }
        status->setText(tr("That playlist is no longer available."));
    }

    void savePlaylist() {
        if (!editable() || !dirty)
            return;
        const auto path = folder->text().trimmed();
        if (!validFolder(path)) {
            status->setText(tr("Use folder names separated by a slash, such as Jazz/Live."));
            return;
        }
        auto metadata = store.items("playlists");
        auto row = entry;
        if (path.isEmpty())
            row.extra.remove(folderKey);
        else
            row.extra.insert(folderKey, path);
        auto found = std::find_if(metadata.begin(), metadata.end(), [&](const MediaItem &item) { return item.id == entry.id; });
        if (found == metadata.end())
            metadata.prepend(row);
        else
            *found = row;
        QScopedValueRollback saving(writing, true);
        QString error;
        if (!store.replaceCollections(profile, {{"playlists", metadata}, {row.id, list->items()}}, &error)) {
            status->setText(error);
            return;
        }
        if (current()) {
            reload(row.id);
            status->setText(tr("Saved %1 items.").arg(list->items().size()));
        }
    }

    void editCover() {
        const auto id = entry.id;
        const auto file = QFileDialog::getOpenFileName(this, tr("Choose playlist cover"), {},
                                                       tr("Images (*.jpg *.jpeg *.png *.webp)"));
        if (file.isEmpty() || !editable() || id != entry.id)
            return;
        const auto encoded = makeCover(file);
        if (encoded.isEmpty()) {
            status->setText(tr("Use a readable JPEG, PNG or WebP up to 32 megapixels and 32 MiB."));
            return;
        }
        entry.extra.insert(coverKey, encoded);
        dirty = true;
        updateCover();
        updateButtons();
    }

    void apply(Draft draft) {
        if (!editable() || draft.items.size() > maxSongs) {
            status->setText(tr("Playlists can hold up to %1 items.").arg(maxSongs));
            return;
        }
        previous = Draft{list->items(), list->selected()};
        dirty = true;
        search->clear();
        list->reset(std::move(draft.items), draft.selected);
        updateButtons();
    }

    void shift(bool upwards) {
        if (!editable() || !search->text().isEmpty())
            return;
        Draft draft{list->items(), list->selected()};
        const auto before = draft.selected;
        draft.shift(upwards);
        if (draft.selected != before)
            apply(std::move(draft));
    }

    void pick(bool replacing, bool fromQueue) {
        const auto id = entry.id;
        const auto selection = list->selected();
        if (!editable() || (replacing && selection.size() != 1))
            return;
        auto picked = choose(app, this, replacing, fromQueue);
        if (picked.isEmpty() || !editable() || id != entry.id)
            return;
        Draft draft{list->items(), {}};
        if (replacing) {
            const auto row = selection.first();
            if (row >= draft.items.size() || picked.size() != 1)
                return;
            draft.items[row] = picked.first();
            draft.selected = selection;
        } else {
            for (int i = 0; i < picked.size(); ++i)
                draft.selected << int(draft.items.size() + i);
            draft.items.append(picked);
        }
        apply(std::move(draft));
    }

    void copySelection() {
        const auto rows = list->selectionOrAll();
        if (rows.isEmpty())
            return;
        const auto title = playlistName(store, this, {});
        if (title.isEmpty() || !current())
            return;
        auto metadata = store.items("playlists");
        const auto row = playlist(title);
        metadata.prepend(row);
        QScopedValueRollback saving(writing, true);
        QString error;
        if (!store.replaceCollections(profile, {{"playlists", metadata}, {row.id, rows}}, &error))
            status->setText(error);
        else {
            if (!dirty)
                reload(entry.id);
            status->setText(tr("Copied %1 items to “%2”.").arg(rows.size()).arg(title));
        }
    }

    void menu() {
        QMenu commands(this);
        const bool selected = list->selectionModel()->hasSelection();
        const bool single = list->selected().size() == 1;
        const bool populated = !list->items().isEmpty();
        commands.addAction(tr("Add bookmarks…"), this, [this] { pick(false, false); });
        commands.addAction(tr("Add from queue…"), this, [this] { pick(false, true); })->setEnabled(app.canSaveQueue());
        commands.addAction(tr("Replace with bookmark…"), this, [this] { pick(true, false); })->setEnabled(single);
        commands.addAction(tr("Replace from queue…"), this, [this] { pick(true, true); })->setEnabled(single && app.canSaveQueue());
        commands.addSeparator();
        commands.addAction(tr("Select duplicate occurrences"), this, [this] {
            const auto duplicates = Draft{list->items(), {}}.duplicates();
            search->clear();
            list->selectRows(duplicates);
            status->setText(duplicates.isEmpty() ? tr("No duplicates found.")
                : tr("%1 extra copies selected. Review the selection before removing.").arg(duplicates.size()));
        })->setEnabled(populated);
        commands.addAction(tr("Remove selected"), this, [this] {
            Draft draft{list->items(), list->selected()};
            draft.remove();
            apply(std::move(draft));
        })->setEnabled(selected);
        commands.addAction(tr("Copy to new playlist…"), this, &Editor::copySelection)->setEnabled(populated);
        commands.addAction(tr("Download…"), this, [this] {
            if (editable())
                emit app.downloadBatchRequested(profile, list->selectionOrAll());
        })->setEnabled(populated);
        commands.addSeparator();
        commands.addAction(tr("Shuffle order"), this, [this] {
            Draft draft{list->items(), {}};
            std::shuffle(draft.items.begin(), draft.items.end(), *QRandomGenerator::global());
            apply(std::move(draft));
        })->setEnabled(populated);
        commands.addAction(tr("Sort by title"), this, [this] {
            Draft draft{list->items(), {}};
            std::stable_sort(draft.items.begin(), draft.items.end(), [](const auto &a, const auto &b) {
                return a.title.compare(b.title, Qt::CaseInsensitive) < 0;
            });
            apply(std::move(draft));
        })->setEnabled(populated);
        commands.addAction(tr("Remove cover"), this, [this] {
            entry.extra.remove(coverKey);
            dirty = true;
            updateCover();
            updateButtons();
        })->setEnabled(entry.extra.contains(coverKey));
        commands.exec(actions->mapToGlobal(QPoint(0, actions->height())));
    }

    void listen(bool append) {
        if (!editable())
            return;
        auto rows = list->selectionOrAll();
        rows.removeIf([](const auto &item) { return !item.isPlayable(); });
        const auto key = recommendationPlaylistId(entry);
        for (auto &item : rows) {
            if (item.kind == Kind::Song || item.kind == Kind::LocalAudio) {
                item.extra["playlistId"] = key;
                item.extra["playlistTitle"] = entry.title;
            }
        }
        if (append)
            app.enqueue(rows);
        else
            app.playQueue(rows);
    }

    QWidget *ordinary() {
        auto *page = new QWidget;
        auto *layout = new QVBoxLayout(page);
        auto *select = new QHBoxLayout;
        playlists->setAccessibleName(tr("Playlist"));
        playlists->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
        select->addWidget(playlists, 1);
        select->addWidget(create);
        layout->addLayout(select);
        auto *artwork = new QHBoxLayout;
        folder->setPlaceholderText(tr("Folder path, such as Jazz/Live"));
        folder->setAccessibleName(tr("Playlist folder"));
        folder->setObjectName("playlistFolder");
        folder->setMaxLength(512);
        artwork->addWidget(cover);
        artwork->addWidget(folder, 1);
        layout->addLayout(artwork);
        search->setPlaceholderText(tr("Filter this playlist"));
        search->setClearButtonEnabled(true);
        layout->addWidget(search);
        list->setObjectName("editorTracks");
        layout->addWidget(list, 1);
        auto *moves = new QHBoxLayout;
        up->setObjectName("moveSelectionUp");
        moves->addWidget(up);
        moves->addWidget(down);
        moves->addWidget(actions);
        undo->setObjectName("undoPlaylistEdit");
        moves->addWidget(undo);
        layout->addLayout(moves);
        status->setWordWrap(true);
        status->setTextFormat(Qt::PlainText);
        layout->addWidget(status);
        auto *end = new QHBoxLayout;
        end->addWidget(play);
        end->addWidget(queue);
        end->addStretch();
        end->addWidget(discard);
        end->addWidget(save);
        save->setObjectName("savePlaylist");
        layout->addLayout(end);
        return page;
    }

public:
    Editor(App &app, const QString &target, QWidget *parent)
        : QDialog(parent), app(app), store(app.store()), profile(store.profileId()) {
        setWindowTitle(tr("Playlist tools"));
        resize(780, 560);
        auto *layout = new QVBoxLayout(this);
        tabs->addTab(ordinary(), tr("Playlists"));
        tabs->addTab(smartPlaylists(app, this), tr("Smart playlists"));
        if (target == "smart-playlists")
            tabs->setCurrentIndex(1);
        layout->addWidget(tabs);
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close);
        connect(buttons, &QDialogButtonBox::rejected, this, &QDialog::reject);
        layout->addWidget(buttons);
        connect(playlists, &QComboBox::currentIndexChanged, this, &Editor::load);
        connect(&app, &App::playlistToolsRequested, this, &Editor::openTarget);
        connect(&app, &App::windowRequested, this, [this](const QString &action) {
            if (action == "smart-playlists")
                openTarget(action);
        });
        connect(create, &QPushButton::clicked, this, &Editor::createPlaylist);
        connect(cover, &QPushButton::clicked, this, &Editor::editCover);
        connect(search, &QLineEdit::textChanged, list, &TrackList::filter);
        connect(search, &QLineEdit::textChanged, this, &Editor::updateButtons);
        connect(list->selectionModel(), &QItemSelectionModel::selectionChanged, this, &Editor::updateButtons);
        connect(folder, &QLineEdit::textEdited, this, [this] {
            dirty = true;
            updateButtons();
        });
        connect(up, &QPushButton::clicked, this, [this] { shift(true); });
        connect(down, &QPushButton::clicked, this, [this] { shift(false); });
        connect(actions, &QPushButton::clicked, this, &Editor::menu);
        connect(undo, &QPushButton::clicked, this, [this] {
            if (!previous || !editable())
                return;
            search->clear();
            list->reset(previous->items, previous->selected);
            previous.reset();
            updateButtons();
        });
        connect(save, &QPushButton::clicked, this, &Editor::savePlaylist);
        connect(discard, &QPushButton::clicked, this, [this] { reload(entry.id); });
        connect(play, &QPushButton::clicked, this, [this] { listen(false); });
        connect(queue, &QPushButton::clicked, this, [this] { listen(true); });
        connect(&store, &Store::collectionChanged, this, [this](const QString &bucket) {
            if (writing || !current() || (bucket != entry.id && bucket != "playlists"))
                return;
            if (dirty) {
                conflict = true;
                updateButtons();
            } else {
                reload(entry.id);
            }
        });
        reload(target);
    }

    void reject() override {
        if (dirty && current() && isVisible() && QMessageBox::question(this, tr("Discard changes?"),
            tr("Close without saving the changes to this playlist?"),
            QMessageBox::Discard | QMessageBox::Cancel, QMessageBox::Cancel) != QMessageBox::Discard)
            return;
        QDialog::reject();
    }
};

}

QDialog *playlistEditor(App &app, const QString &target, QWidget *parent) {
    return new Editor(app, target, parent);
}

}
