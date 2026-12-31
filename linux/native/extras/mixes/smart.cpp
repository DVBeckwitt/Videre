#include "windows.h"
#include "list.h"
#include "recommendations/ratings.h"

#include <QCheckBox>
#include <QComboBox>
#include <QCoreApplication>
#include <QFormLayout>
#include <QGridLayout>
#include <QLabel>
#include <QLineEdit>
#include <QMessageBox>
#include <QPushButton>
#include <QScrollArea>
#include <QScopedValueRollback>
#include <QSignalBlocker>
#include <QSpinBox>
#include <QUuid>

namespace videre::mixes {
namespace {

constexpr auto rulesCollection = "musicRules";

class SmartPlaylists final : public QWidget {
    Q_DECLARE_TR_FUNCTIONS(SmartPlaylists)

    App &app;
    Store &store;
    QString profile;
    QComboBox *saved = new QComboBox;
    bool writing = false;
    QLineEdit *name = field("smartName");
    QLineEdit *title = field("smartTitle");
    QLineEdit *artist = field("smartArtist");
    QLineEdit *album = field("smartAlbum");
    QSpinBox *minimum = number(-1, maxRuleSeconds);
    QSpinBox *maximum = number(-1, maxRuleSeconds);
    QSpinBox *rating = number(0, 5);
    QSpinBox *limit = number(0, maxSongs);
    QComboBox *order = new QComboBox;
    QCheckBox *descending = new QCheckBox(tr("Descending"));
    TrackList *list = new TrackList;
    QLabel *status = new QLabel;
    QPushButton *remove = new QPushButton(tr("Delete…"));
    QPushButton *play = new QPushButton(tr("Play"));
    QPushButton *queue = new QPushButton(tr("Add to queue"));
    QPushButton *materialize = new QPushButton(tr("Copy to playlist…"));

    static QLineEdit *field(const QString &id) {
        auto *edit = new QLineEdit;
        edit->setObjectName(id);
        edit->setMaxLength(120);
        return edit;
    }

    static QSpinBox *number(int start, int end) {
        auto *box = new QSpinBox;
        box->setRange(start, end);
        box->setValue(start);
        box->setSpecialValueText(tr("Any"));
        return box;
    }

    bool current() const {
        return store.profileId() == profile && !store.setting("incognito", false).toBool();
    }

    Rule recipe() const {
        return {name->text().trimmed(), title->text().trimmed(), artist->text().trimmed(), album->text().trimmed(),
                minimum->value(), maximum->value(), rating->value(), limit->value(),
                Rule::Order(order->currentIndex()), descending->isChecked()};
    }

    void refresh(const QString &id) {
        const QSignalBlocker blocker(saved);
        saved->clear();
        saved->addItem(tr("New smart playlist"), QString());
        for (const auto &row : store.items(rulesCollection))
            if (Rule::fromRow(row))
                saved->addItem(row.title, row.id);
        saved->setCurrentIndex(qMax(0, saved->findData(id)));
        load();
    }

    void load() {
        Rule selected;
        const auto id = saved->currentData().toString();
        if (!id.isEmpty()) {
            for (const auto &row : store.items(rulesCollection)) {
                if (row.id == id) {
                    selected = Rule::fromRow(row).value_or(Rule());
                    break;
                }
            }
        }
        name->setText(selected.name);
        title->setText(selected.title);
        artist->setText(selected.artist);
        album->setText(selected.album);
        minimum->setValue(selected.minimum);
        maximum->setValue(selected.maximum);
        rating->setValue(selected.rating);
        limit->setValue(selected.limit);
        order->setCurrentIndex(int(selected.order));
        descending->setChecked(selected.descending);
        remove->setEnabled(!id.isEmpty());
        invalidate();
        if (!id.isEmpty())
            preview();
    }

    void invalidate() {
        if (!list->items().isEmpty())
            list->reset({});
        for (auto *button : {play, queue, materialize})
            button->setEnabled(false);
        status->setText(tr("Preview the songs that match your bookmarked music."));
    }

    bool preview() {
        if (!current())
            return false;
        auto rule = recipe();
        if (rule.name.isEmpty())
            rule.name = tr("Preview");
        if (!rule.valid()) {
            status->setText(tr("Check the filters and the range of durations."));
            return false;
        }
        const auto ratings = rule.rating ? recordingRatings(store) : QMap<QString, int>{};
        auto rows = rule.resolve(store.items("favorites"), ratings);
        const auto size = rows.size();
        list->reset(std::move(rows));
        status->setText(size ? tr("Matching songs   %1").arg(size)
                             : tr("No matches. Bookmark songs or change the filters."));
        for (auto *button : {play, queue, materialize})
            button->setEnabled(size > 0);
        return true;
    }

    void save() {
        const auto rule = recipe();
        if (!current() || !rule.valid()) {
            status->setText(tr("Enter a name and check the duration range."));
            return;
        }
        auto id = saved->currentData().toString();
        for (const auto &row : store.items(rulesCollection)) {
            if (row.id != id && folded(row.title) == folded(rule.name)) {
                status->setText(tr("Choose a different smart playlist name."));
                return;
            }
        }
        if (id.isEmpty())
            id = QUuid::createUuid().toString(QUuid::WithoutBraces);
        const QScopedValueRollback guard(writing, true);
        store.save(rulesCollection, rule.toRow(id));
        if (!current())
            return;
        refresh(id);
        status->setText(tr("Saved. Matching songs   %1").arg(list->items().size()));
    }

    void erase() {
        const auto id = saved->currentData().toString();
        if (id.isEmpty() || QMessageBox::question(this, tr("Delete smart playlist"),
            tr("Remove these filters? Your music and bookmarks will be kept."),
            QMessageBox::Yes | QMessageBox::Cancel, QMessageBox::Cancel) != QMessageBox::Yes || !current())
            return;
        store.remove(rulesCollection, recipe().toRow(id));
    }

    void copy() {
        if (!current() || list->items().isEmpty())
            return;
        const auto newName = playlistName(store, this, name->text().trimmed());
        if (newName.isEmpty() || !current() || list->items().isEmpty())
            return;
        auto row = playlist(newName);
        auto playlists = store.items("playlists");
        playlists.prepend(row);
        QString error;
        if (!store.replaceCollections(profile, {{row.id, list->items()}, {"playlists", playlists}}, &error)) {
            status->setText(error);
            return;
        }
        status->setText(tr("Created “%1” with %2 songs.").arg(newName).arg(list->items().size()));
    }

public:
    SmartPlaylists(App &app, QWidget *parent)
        : QWidget(parent), app(app), store(app.store()), profile(store.profileId()) {
        auto *layout = new QVBoxLayout(this);
        saved->setAccessibleName(tr("Saved smart playlists"));
        saved->setObjectName("smartPlaylists");
        layout->addWidget(saved);
        auto *content = new QHBoxLayout;
        auto *fields = new QWidget;
        auto *filters = new QFormLayout(fields);
        filters->setContentsMargins(0, 0, 8, 0);
        filters->setRowWrapPolicy(QFormLayout::WrapLongRows);
        filters->addRow(tr("Name"), name);
        filters->addRow(tr("Title contains"), title);
        filters->addRow(tr("Artist contains"), artist);
        filters->addRow(tr("Album contains"), album);
        minimum->setSuffix(tr(" s"));
        maximum->setSuffix(tr(" s"));
        rating->setSuffix(tr(" stars"));
        limit->setSpecialValueText(tr("No limit"));
        filters->addRow(tr("Minimum length"), minimum);
        filters->addRow(tr("Maximum length"), maximum);
        filters->addRow(tr("Minimum rating"), rating);
        order->addItems({tr("Saved order"), tr("Title"), tr("Artist"), tr("Album"), tr("Duration")});
        filters->addRow(tr("Sort by"), order);
        filters->addRow(QString(), descending);
        filters->addRow(tr("Songs"), limit);
        auto *scroll = new QScrollArea;
        scroll->setWidgetResizable(true);
        scroll->setWidget(fields);
        scroll->setFrameShape(QFrame::NoFrame);
        content->addWidget(scroll, 5);
        list->setObjectName("smartResults");
        content->addWidget(list, 6);
        layout->addLayout(content, 1);
        status->setTextFormat(Qt::PlainText);
        status->setWordWrap(true);
        layout->addWidget(status);
        auto *buttons = new QGridLayout;
        auto *previewButton = new QPushButton(tr("Preview"));
        previewButton->setObjectName("previewSmart");
        auto *saveButton = new QPushButton(tr("Save filters"));
        saveButton->setObjectName("saveSmart");
        buttons->addWidget(previewButton, 0, 0);
        buttons->addWidget(saveButton, 0, 1);
        buttons->addWidget(remove, 0, 2);
        buttons->addWidget(play, 1, 0);
        buttons->addWidget(queue, 1, 1);
        buttons->addWidget(materialize, 1, 2);
        layout->addLayout(buttons);
        connect(saved, &QComboBox::currentIndexChanged, this, &SmartPlaylists::load);
        for (auto *field : {title, artist, album})
            connect(field, &QLineEdit::textChanged, this, &SmartPlaylists::invalidate);
        for (auto *field : {minimum, maximum, rating, limit})
            connect(field, &QSpinBox::valueChanged, this, &SmartPlaylists::invalidate);
        connect(order, &QComboBox::currentIndexChanged, this, &SmartPlaylists::invalidate);
        connect(descending, &QCheckBox::toggled, this, &SmartPlaylists::invalidate);
        connect(previewButton, &QPushButton::clicked, this, &SmartPlaylists::preview);
        connect(saveButton, &QPushButton::clicked, this, &SmartPlaylists::save);
        connect(remove, &QPushButton::clicked, this, &SmartPlaylists::erase);
        connect(materialize, &QPushButton::clicked, this, &SmartPlaylists::copy);
        connect(play, &QPushButton::clicked, this, [this] {
            if (current())
                this->app.playQueue(list->selectionOrAll());
        });
        connect(queue, &QPushButton::clicked, this, [this] {
            if (current())
                this->app.enqueue(list->selectionOrAll());
        });
        connect(&store, &Store::settingChanged, this, [this](const QString &key) {
            if (key == recordingRatingsKey || key == privateRecordingRatingsKey)
                invalidate();
        });
        connect(&store, &Store::collectionChanged, this, [this](const QString &bucket) {
            if (bucket == "favorites")
                invalidate();
            else if (bucket == rulesCollection && current() && !writing)
                refresh(saved->currentData().toString());
        });
        refresh({});
    }
};

}

QWidget *smartPlaylists(App &app, QWidget *parent) {
    return new SmartPlaylists(app, parent);
}

}
