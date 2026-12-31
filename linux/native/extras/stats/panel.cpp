// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#include "panel.h"
#include "recommendations/preferences.h"
#include "recommendations/ratings.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDateEdit>
#include <QFileDialog>
#include <QHeaderView>
#include <QJsonDocument>
#include <QLabel>
#include <QLineEdit>
#include <QMenu>
#include <QMessageBox>
#include <QPushButton>
#include <QRandomGenerator>
#include <QRegularExpression>
#include <QSaveFile>
#include <QScreen>
#include <QScrollArea>
#include <QSet>
#include <QStackedWidget>
#include <QTabBar>
#include <QTableView>
#include <QVBoxLayout>
#include <algorithm>

namespace videre::listening {
namespace {

QLabel *textLabel(const QString &text = {}, bool bold = false) {
    auto *label = new QLabel(text);
    label->setTextFormat(Qt::PlainText);
    label->setTextInteractionFlags(Qt::TextSelectableByMouse | Qt::TextSelectableByKeyboard);
    label->setWordWrap(true);
    if (bold) {
        auto font = label->font();
        font.setBold(true);
        label->setFont(font);
    }
    return label;
}

QString highlights(const QList<Entry> &rows) {
    QStringList labels;
    for (const auto &entry : rows) {
        const auto subtitle = entry.subtitle.isEmpty() ? QString{} : " · " + entry.subtitle;
        labels.append(QStringLiteral("%1. %2%3  ×%4")
                          .arg(labels.size() + 1).arg(entry.title, subtitle).arg(entry.indices.size()));
        if (labels.size() == 3)
            break;
    }
    return labels.isEmpty() ? QStringLiteral("—") : labels.join('\n');
}

QHBoxLayout *row(QWidget *parent) {
    auto *layout = new QHBoxLayout(parent);
    layout->setContentsMargins(0, 0, 0, 0);
    return layout;
}

}

Panel::Panel(App &app, QWidget *parent)
    : QDialog(parent), app(app), store(app.store()), profile(store.profileId()), model(history, this) {
    setObjectName("musicStats");
    setWindowTitle(tr("Listening statistics"));
    setAttribute(Qt::WA_DeleteOnClose);
    auto *layout = new QVBoxLayout(this);
    auto *header = new QHBoxLayout;
    header->addWidget(textLabel(tr("Listening statistics"), true));
    header->addStretch();
    pause = new QCheckBox(tr("Pause Music history"));
    pause->setObjectName("pauseMusicHistory");
    pause->setChecked(store.setting(pausedKey, false).toBool());
    pause->setEnabled(store.setting("rememberHistory", true).toBool());
    header->addWidget(pause);
    layout->addLayout(header);
    connect(pause, &QCheckBox::clicked, this, [this](bool checked) {
        if (active())
            store.setSetting(pausedKey, checked);
    });

    tabs = new QTabBar;
    tabs->setObjectName("listeningTabs");
    tabs->setDocumentMode(true);
    for (const auto &title : {tr("History"), tr("Songs"), tr("Artists"), tr("Albums"),
                              tr("Playlists"), tr("Recap")})
        tabs->addTab(title);
    layout->addWidget(tabs);
    controls = new QStackedWidget;
    controls->addWidget(filters());
    controls->addWidget(recapFilters());
    controls->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Fixed);
    layout->addWidget(controls);
    totals = textLabel({}, true);
    totals->setObjectName("listeningTotals");
    layout->addWidget(totals);
    coverage = textLabel();
    layout->addWidget(coverage);

    pages = new QStackedWidget;
    table = new QTableView;
    table->setObjectName("listeningTable");
    table->setModel(&model);
    table->setSelectionBehavior(QAbstractItemView::SelectRows);
    table->setSelectionMode(QAbstractItemView::ExtendedSelection);
    table->setEditTriggers(QAbstractItemView::NoEditTriggers);
    table->setWordWrap(false);
    table->setShowGrid(false);
    table->verticalHeader()->hide();
    table->horizontalHeader()->setResizeContentsPrecision(40);
    table->horizontalHeader()->setMinimumSectionSize(fontMetrics().horizontalAdvance("0000000"));
    table->horizontalHeader()->setSectionResizeMode(QHeaderView::ResizeToContents);
    pages->addWidget(table);
    pages->addWidget(recapBody());
    layout->addWidget(pages, 1);
    layout->addWidget(actions());

    connect(tabs, &QTabBar::currentChanged, this, [this] {
        if (view() == View::Recap || controls->currentIndex() == 1 || period->currentData().toInt() > 0)
            refresh();
        else if (!loading)
            displayChart();
    });
    connect(table, &QTableView::doubleClicked, this, [this] {
        if (openGroup->isEnabled())
            openChart();
        else
            playSelection(Playback::Play);
    });
    connect(table->selectionModel(), &QItemSelectionModel::selectionChanged, this, &Panel::updateActions);
    reload.setSingleShot(true);
    connect(&reload, &QTimer::timeout, this, &Panel::beginLoading);
    connect(&store, &Store::collectionChanged, this, [this](const QString &name) {
        if (name == "history")
            ++historyChanges;
        else if (name == eventsBucket)
            ++ledgerChanges;
        else
            return;
        reload.start(0);
    });
    connect(&app, &App::musicListeningRecorded, this, [this](const MediaItem &item) {
        if (loading || historyChanges != 1 || ledgerChanges != 1 || !active())
            return;
        const auto delta = history.updateCheckpoint(item);
        if (!delta)
            return;
        reload.stop();
        historyChanges = ledgerChanges = 0;
        const int days = selectedFilter().days;
        if (days > 0 && !stats.timeline.isEmpty() &&
            history.events.at(stats.timeline.last()).startedMs < QDateTime::currentMSecsSinceEpoch() - days * dayMs) {
            refresh();
        } else if (stats.advanceNewest(*delta)) {
            model.updateElapsed(stats);
            showTotals();
        }
    });
    connect(&store, &Store::settingChanged, this, [this](const QString &name) {
        if (name == recordingRatingsKey || name == privateRecordingRatingsKey) {
            ratings = recordingRatings(store);
            refresh();
        } else if (name == pausedKey || name == "rememberHistory") {
            pause->setChecked(store.setting(pausedKey, false).toBool());
            pause->setEnabled(store.setting("rememberHistory", true).toBool());
            refresh();
        }
    });
    loader.setSingleShot(true);
    connect(&loader, &QTimer::timeout, this, &Panel::readNextPage);
    ratings = recordingRatings(store);
    resize(QSize(940, 650).boundedTo(screen()->availableGeometry().size() * 0.9));
    beginLoading();
}

QWidget *Panel::filters() {
    auto *panel = new QWidget;
    auto *layout = new QVBoxLayout(panel);
    layout->setContentsMargins(0, 0, 0, 0);
    auto *dates = new QHBoxLayout;
    period = new QComboBox;
    period->setObjectName("listeningPeriod");
    period->setAccessibleName(tr("Time period"));
    period->addItem(tr("All time"), 0);
    for (const int days : {7, 30, 90, 180, 365})
        period->addItem(tr("Last %1 days").arg(days), days);
    period->addItem(tr("Date range"), -1);
    dates->addWidget(period);
    firstDay = new QDateEdit(QDate::currentDate().addDays(-6));
    lastDay = new QDateEdit(QDate::currentDate());
    firstDay->setAccessibleName(tr("Start date"));
    lastDay->setAccessibleName(tr("End date"));
    for (auto *edit : {firstDay, lastDay}) {
        edit->setCalendarPopup(true);
        edit->setMaximumDate(QDate::currentDate());
        dates->addWidget(edit);
        edit->hide();
        connect(edit, &QDateEdit::dateChanged, this, &Panel::refresh);
    }
    search = new QLineEdit;
    search->setObjectName("listeningSearch");
    search->setPlaceholderText(tr("Search songs, artists and albums"));
    search->setClearButtonEnabled(true);
    dates->addWidget(search, 1);
    layout->addLayout(dates);
    auto *filters = new QHBoxLayout;
    origin = new QComboBox;
    origin->setObjectName("listeningSource");
    origin->setAccessibleName(tr("Playback source"));
    origin->addItems({tr("All sources"), tr("Catalog"), tr("Download"), tr("Device")});
    filters->addWidget(origin);
    rating = new QComboBox;
    rating->setObjectName("listeningRating");
    rating->setAccessibleName(tr("Recording rating"));
    rating->addItem(tr("All ratings"), -1);
    rating->addItem(tr("Unrated"), 0);
    for (int stars = 1; stars <= 5; ++stars)
        rating->addItem(tr("At least %1 ★").arg(stars), stars);
    filters->addWidget(rating);
    filters->addStretch();
    layout->addLayout(filters);
    connect(search, &QLineEdit::textChanged, this, &Panel::refresh);
    connect(period, &QComboBox::currentIndexChanged, this, [this] {
        const bool custom = period->currentData().toInt() < 0;
        firstDay->setVisible(custom);
        lastDay->setVisible(custom);
        refresh();
    });
    connect(rating, &QComboBox::currentIndexChanged, this, &Panel::refresh);
    connect(origin, &QComboBox::currentIndexChanged, this, &Panel::refresh);
    return panel;
}

QWidget *Panel::recapFilters() {
    auto *widget = new QWidget;
    auto *layout = row(widget);
    year = new QComboBox;
    year->setObjectName("recapYear");
    year->setAccessibleName(tr("Year"));
    month = new QComboBox;
    month->setObjectName("recapMonth");
    month->setAccessibleName(tr("Month"));
    month->addItem(tr("Whole year"));
    for (int i = 1; i <= 12; ++i)
        month->addItem(locale().standaloneMonthName(i));
    layout->addWidget(year);
    layout->addWidget(month);
    layout->addStretch();
    exportButton = new QPushButton(tr("Export recap…"));
    exportButton->setObjectName("exportRecap");
    layout->addWidget(exportButton);
    connect(year, &QComboBox::currentIndexChanged, this, &Panel::refresh);
    connect(month, &QComboBox::currentIndexChanged, this, &Panel::refresh);
    connect(exportButton, &QPushButton::clicked, this, &Panel::exportRecap);
    return widget;
}

QWidget *Panel::recapBody() {
    auto *scroll = new QScrollArea;
    scroll->setWidgetResizable(true);
    scroll->setFrameShape(QFrame::NoFrame);
    auto *body = new QWidget;
    auto *layout = new QVBoxLayout(body);
    activity = new Activity(body);
    activity->setObjectName("listeningActivity");
    layout->addWidget(activity, 1);
    auto *leaders = new QGridLayout;
    topSongs = textLabel();
    topArtists = textLabel();
    topSongs->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
    topArtists->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
    leaders->addWidget(textLabel(tr("Top songs"), true), 0, 0);
    leaders->addWidget(textLabel(tr("Top artists"), true), 0, 1);
    leaders->addWidget(topSongs, 1, 0, Qt::AlignTop);
    leaders->addWidget(topArtists, 1, 1, Qt::AlignTop);
    layout->addLayout(leaders);
    scroll->setWidget(body);
    return scroll;
}

QWidget *Panel::actions() {
    auto *widget = new QWidget;
    auto *layout = row(widget);
    play = new QPushButton(tr("Play"));
    play->setObjectName("playSelected");
    shuffle = new QPushButton(tr("Shuffle"));
    shuffle->setObjectName("shuffleSelected");
    openGroup = new QPushButton;
    openGroup->setObjectName("openChart");
    queue = new QPushButton(tr("Add to queue"));
    queue->setObjectName("queueSelected");
    rate = new QPushButton(tr("Rate recording…"));
    rate->setObjectName("rateSelected");
    auto *more = new QPushButton(tr("Manage"));
    auto *menu = new QMenu(more);
    removeEvent = menu->addAction(tr("Remove this play…"));
    removeEvent->setObjectName("removePlay");
    forgetTrack = menu->addAction(tr("Forget recording…"));
    forgetTrack->setObjectName("forgetRecording");
    clear = menu->addAction(tr("Clear Music history…"));
    clear->setObjectName("clearMusicHistory");
    menu->addSeparator();
    menu->addAction(tr("Import or export…"), this, [this] { emit app.transferRequested(); });
    more->setMenu(menu);
    auto *close = new QPushButton(tr("Close"));
    for (auto *button : {play, shuffle, openGroup, queue, rate, more}) {
        layout->addWidget(button);
        button->setAutoDefault(false);
    }
    layout->addStretch();
    layout->addWidget(close);
    close->setAutoDefault(false);
    connect(close, &QPushButton::clicked, this, &QDialog::reject);
    connect(play, &QPushButton::clicked, this, [this] { playSelection(Playback::Play); });
    connect(shuffle, &QPushButton::clicked, this, [this] { playSelection(Playback::Shuffle); });
    connect(openGroup, &QPushButton::clicked, this, &Panel::openChart);
    connect(queue, &QPushButton::clicked, this, [this] { playSelection(Playback::Queue); });
    connect(rate, &QPushButton::clicked, this, [this] {
        const auto chosen = selection();
        if (chosen.size() == 1 && ready())
            emit app.musicRatingRequested(history.itemFor(chosen.first()));
    });
    connect(removeEvent, &QAction::triggered, this, [this] { confirmRemoval(false, true); });
    connect(forgetTrack, &QAction::triggered, this, [this] { confirmRemoval(false, false); });
    connect(clear, &QAction::triggered, this, [this] { confirmRemoval(true, false); });
    return widget;
}

void Panel::beginLoading() {
    ++revision;
    historyChanges = ledgerChanges = 0;
    loading = true;
    loaded = 0;
    readingEvents = false;
    model.reset(view(), {}, {});
    history = {};
    stats = {};
    tabs->setEnabled(false);
    controls->setEnabled(false);
    pages->hide();
    totals->setText(tr("Reading Music history…"));
    coverage->clear();
    updateActions();
    loader.start(0);
}

void Panel::readNextPage() {
    if (!active())
        return;
    constexpr int pageSize = 256;
    const auto rows = store.items(readingEvents ? eventsBucket : QStringLiteral("history"), pageSize, loaded);
    for (const auto &item : rows) {
        if (readingEvents)
            history.addStored(item);
        else
            history.addRecent(item);
    }
    loaded += rows.size();
    if (rows.size() == pageSize) {
        loader.start(0);
    } else if (!readingEvents) {
        readingEvents = true;
        loaded = 0;
        loader.start(0);
    } else {
        history.finish();
        updatePeriods();
        loading = false;
        tabs->setEnabled(true);
        controls->setEnabled(true);
        pages->show();
        refresh();
    }
}

void Panel::updatePeriods() {
    const auto previous = year->currentData().toInt();
    const auto now = QDateTime::currentMSecsSinceEpoch();
    const QSignalBlocker block(year);
    year->clear();
    for (const auto &event : std::as_const(history.events)) {
        if (event.legacy || event.startedMs > now)
            continue;
        const auto value = event.date.year();
        if (year->count() == 0 || year->itemData(year->count() - 1).toInt() != value)
            year->addItem(QString::number(value), value);
    }
    if (!year->count()) {
        const int today = QDate::currentDate().year();
        year->addItem(QString::number(today), today);
    }
    year->setCurrentIndex(qMax(0, year->findData(previous)));
}

View Panel::view() const {
    return static_cast<View>(tabs->currentIndex());
}

Filter Panel::selectedFilter() const {
    Filter filter;
    if (view() == View::Recap) {
        const auto selectedYear = year->currentData().toInt();
        const auto selectedMonth = month->currentIndex();
        filter.first = QDate(selectedYear, qMax(1, selectedMonth), 1);
        filter.last = (selectedMonth ? filter.first.addMonths(1) : filter.first.addYears(1)).addDays(-1);
    } else {
        filter.days = period->currentData().toInt();
        if (filter.days < 0) {
            filter.first = firstDay->date();
            filter.last = lastDay->date();
        }
        filter.minimumRating = rating->currentData().toInt();
        filter.origin = static_cast<Origin>(origin->currentIndex());
        filter.search = search->text();
    }
    return filter;
}

void Panel::showTotals() {
    totals->setText(tr("%1 plays · %2 songs · %3 artists · %4 listened")
        .arg(stats.plays).arg(stats.songs.size()).arg(stats.artists.size()).arg(duration(stats.heardUs)));
}

void Panel::refresh() {
    if (loading || !active())
        return;
    const bool showingRecap = view() == View::Recap;
    controls->setCurrentIndex(showingRecap);
    pages->setCurrentIndex(showingRecap);
    const auto filter = selectedFilter();
    stats = summarize(history, filter, ratings, QDateTime::currentMSecsSinceEpoch());
    displayChart();
    if (showingRecap) {
        topSongs->setText(highlights(stats.songs));
        topArtists->setText(highlights(stats.artists));
        activity->updateCounts(stats.calendar, filter.first.year(), month->currentIndex());
    }
    if (filter.first.isValid() && filter.first > filter.last)
        totals->setText(tr("Choose an end date on or after the start date."));
    else if (!stats.plays)
        totals->setText(tr("No confirmed plays in this period."));
    else
        showTotals();

    QStringList notes;
    if (!pause->isEnabled())
        notes.append(tr("History recording is disabled in settings."));
    else if (pause->isChecked())
        notes.append(tr("Music history recording is paused."));
    if (!stats.calendar.isEmpty())
        notes.append(tr("Recorded %1 – %2").arg(locale().toString(stats.calendar.firstKey(), QLocale::ShortFormat),
                                                 locale().toString(stats.calendar.lastKey(), QLocale::ShortFormat)));
    if (stats.measured < stats.plays)
        notes.append(tr("Time measured for %1 of %2 plays").arg(stats.measured).arg(stats.plays));
    if (stats.timeline.size() > stats.plays)
        notes.append(tr("Older history without confirmed starts is excluded from charts."));
    if (showingRecap && stats.restrictedPlays)
        notes.append(tr("Exports exclude unlisted and account-only recordings."));
    coverage->setText(notes.join(" · "));
}

void Panel::displayChart() {
    model.reset(view(), stats, ratings);
    if (view() != View::Recap) {
        auto *header = table->horizontalHeader();
        header->setSectionResizeMode(0, QHeaderView::Stretch);
        if (view() == View::Songs || view() == View::Timeline || view() == View::Albums)
            header->setSectionResizeMode(1, QHeaderView::Stretch);
        else
            header->setSectionResizeMode(1, QHeaderView::ResizeToContents);
    }
    updateActions();
}

QList<int> Panel::selection() const {
    QList<int> result;
    if (loading)
        return result;
    if (view() == View::Recap) {
        for (const int index : stats.timeline)
            if (!history.events.at(index).legacy)
                result.append(index);
    } else {
        auto selected = table->selectionModel()->selection();
        std::sort(selected.begin(), selected.end(), [](const auto &a, const auto &b) {
            return a.top() < b.top();
        });
        for (const auto &range : std::as_const(selected)) {
            if (range.left() != 0)
                continue;
            for (int row = range.top(); row <= range.bottom(); ++row) {
                if (view() == View::Timeline) {
                    result.append(stats.timeline.at(row));
                } else {
                    const auto rows = model.indices(row);
                    if (view() == View::Songs && !rows.isEmpty())
                        result.append(rows.first());
                    else
                        result.append(rows);
                }
            }
        }
    }
    return result;
}

void Panel::updateActions() {
    const bool showingRecap = view() == View::Recap;
    const bool recordings = view() == View::Timeline || view() == View::Songs;
    const auto selected = table->selectionModel()->selection();
    const bool all = recordings && selected.isEmpty();
    const bool available = !loading && (showingRecap ? stats.plays > 0 :
                                       all ? model.rowCount() > 0 : !selected.isEmpty());
    const bool single = available && recordings && selected.size() == 1 && selected.first().height() == 1;
    play->setText(showingRecap ? tr("Replay this period") : all ? tr("Play all") : tr("Play"));
    play->setEnabled(available);
    shuffle->setText(all ? tr("Shuffle all") : tr("Shuffle"));
    shuffle->setVisible(recordings);
    shuffle->setEnabled(available && !single && model.rowCount() > 1);
    openGroup->setVisible(!recordings && !showingRecap);
    openGroup->setText(view() == View::Artists ? tr("Open artist") :
                       view() == View::Albums ? tr("Open album") : tr("Open playlist"));
    openGroup->setEnabled(!chartTarget().id.isEmpty());
    queue->setText(all ? tr("Add all to queue") : tr("Add to queue"));
    queue->setEnabled(available);
    rate->setVisible(recordings);
    rate->setEnabled(single);
    removeEvent->setEnabled(single && view() == View::Timeline);
    forgetTrack->setEnabled(single);
    clear->setEnabled(!loading && !history.events.isEmpty());
    exportButton->setEnabled(!loading && stats.plays > stats.restrictedPlays);
}

bool Panel::active() const {
    return store.profileId() == profile && !store.setting("incognito", false).toBool();
}

bool Panel::ready() const {
    return isVisible() && !loading && !reload.isActive() && active();
}

MediaItem Panel::chartTarget() const {
    const auto selected = table->selectionModel()->selection();
    if (loading || selected.size() != 1 || selected.first().height() != 1)
        return {};
    const auto *groups = view() == View::Artists ? &stats.artists :
                         view() == View::Albums ? &stats.albums :
                         view() == View::Playlists ? &stats.playlists : nullptr;
    const int row = selected.first().top();
    if (!groups || row < 0 || row >= groups->size())
        return {};
    const auto &entry = groups->at(row);
    const bool local = view() == View::Playlists && entry.key.startsWith("local:local:");
    const auto representative = std::find_if(entry.indices.cbegin(), entry.indices.cend(), [&](int index) {
        const auto &event = history.events.at(index);
        return !event.restricted() && (local || event.origin != Origin::Device);
    });
    if (representative == entry.indices.cend())
        return {};
    const auto &source = history.events.at(*representative);
    MediaItem target;
    target.id = entry.key;
    target.extra.insert("music", true);
    if (view() == View::Artists) {
        if (!preferences::validChannel(target.id))
            return {};
        target.kind = Kind::Artist;
        if (source.artistId == target.id)
            target.title = source.artist;
        for (const auto &credit : source.credits)
            if (credit.id == target.id) {
                target.title = credit.name;
                break;
            }
    } else if (view() == View::Albums) {
        static const QRegularExpression release(R"(\AOLAK5uy_[A-Za-z0-9_-]{1,120}\z)");
        if (!release.match(target.id).hasMatch())
            return {};
        target.kind = Kind::Album;
        target.title = source.album;
    } else {
        target.kind = Kind::Playlist;
        target.title = source.playlist;
        if (local) {
            target.id = entry.key.sliced(QStringLiteral("local:").size());
            target.extra.insert("profileId", profile);
            return target;
        }
        static const QRegularExpression playlist(R"(\Apublic:(?!IVP)([A-Za-z0-9_-]{1,128})\z)");
        const auto match = playlist.match(entry.key);
        if (!match.hasMatch())
            return {};
        target.id = match.captured(1);
    }
    if (target.title.isEmpty())
        target.title = target.id;
    target.isPublic = true;
    return target;
}

void Panel::openChart() {
    if (!ready())
        return;
    auto target = chartTarget();
    if (target.id.isEmpty())
        return;
    if (target.id.startsWith("local:")) {
        QString resolved;
        for (const auto &list : store.items("playlists")) {
            if (list.kind != Kind::Playlist || !list.id.startsWith("playlist:") ||
                recommendationPlaylistId(list) != target.id)
                continue;
            if (!resolved.isEmpty() && resolved != list.id) {
                app.notice(tr("More than one playlist matches this recording."));
                return;
            }
            resolved = list.id;
            target.title = list.title;
        }
        if (resolved.isEmpty()) {
            app.notice(tr("This playlist is no longer in this profile."));
            return;
        }
        target.id = resolved;
    }
    app.navigate(Page::Details, target);
    accept();
}

void Panel::playSelection(Playback action) {
    if (!ready())
        return;
    auto chosen = selection();
    if (chosen.isEmpty() && view() == View::Timeline)
        chosen = stats.timeline;
    if (chosen.isEmpty() && view() == View::Songs) {
        chosen.reserve(stats.songs.size());
        for (const auto &song : std::as_const(stats.songs))
            chosen.append(song.indices.first());
    }
    const bool grouped = view() != View::Timeline && view() != View::Songs;
    Items items;
    items.reserve(grouped ? std::min(chosen.size(), stats.songs.size()) : chosen.size());
    QSet<QString> seen;
    int unavailable = 0;
    for (const int index : std::as_const(chosen)) {
        const auto &id = history.events.at(index).trackId;
        if (grouped && seen.contains(id))
            continue;
        auto item = history.itemFor(index);
        if (item.kind == Kind::LocalAudio && !item.url.isLocalFile()) {
            ++unavailable;
            continue;
        }
        if (grouped)
            seen.insert(id);
        items.append(std::move(item));
    }
    if (unavailable)
        app.notice(tr("%1 device recordings are unavailable in this library.").arg(unavailable));
    if (items.isEmpty())
        return;
    if (action == Playback::Shuffle)
        std::shuffle(items.begin(), items.end(), *QRandomGenerator::global());
    if (action == Playback::Queue)
        app.enqueue(items);
    else
        app.playQueue(items);
}

void Panel::confirmRemoval(bool clearAll, bool oneEvent) {
    if (!ready())
        return;
    QString title;
    QString question;
    QString id;
    QString recordId;
    qint64 started = -1;
    if (clearAll) {
        title = tr("Clear Music history");
        question = tr("Remove all Music plays and listening times in this profile? Your ratings will stay.");
    } else {
        const auto chosen = selection();
        if (chosen.size() != 1)
            return;
        const auto &event = history.events.at(chosen.first());
        id = event.trackId;
        if (oneEvent) {
            title = tr("Remove play");
            question = tr("Remove this play of “%1” from Music history?").arg(event.title);
            started = event.startedMs;
            recordId = event.recordId;
        } else {
            title = tr("Forget recording");
            question = tr("Remove every play of “%1” from Music history?").arg(event.title);
        }
    }
    auto *confirm = new QMessageBox(QMessageBox::Question, title, question,
                                    QMessageBox::Yes | QMessageBox::Cancel, this);
    confirm->setTextFormat(Qt::PlainText);
    confirm->setDefaultButton(QMessageBox::Cancel);
    confirm->setAttribute(Qt::WA_DeleteOnClose);
    connect(confirm, &QMessageBox::finished, this, [this, id, started, recordId, displayed = revision](int answer) {
        if (answer == QMessageBox::Yes && displayed == revision && ready())
            store.removeMusicHistory(id, started, recordId);
    });
    confirm->open();
}

void Panel::exportRecap() {
    if (!ready() || view() != View::Recap || !stats.plays)
        return;
    const auto selectedYear = year->currentData().toInt();
    const auto selectedMonth = month->currentIndex();
    const auto date = QDate(selectedYear, selectedMonth ? selectedMonth : 1, 1);
    const auto suffix = date.toString(selectedMonth ? "yyyy-MM" : "yyyy");
    auto *dialog = new QFileDialog(this, tr("Export listening recap"));
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    dialog->setAcceptMode(QFileDialog::AcceptSave);
    dialog->setNameFilter(tr("JSON files (*.json)"));
    dialog->setDefaultSuffix("json");
    dialog->selectFile("videre-music-recap-" + suffix + ".json");
    connect(dialog, &QFileDialog::fileSelected, this,
            [this, selectedYear, selectedMonth, displayed = revision](const QString &path) {
        if (!ready() || displayed != revision || view() != View::Recap ||
            selectedYear != year->currentData().toInt() || selectedMonth != month->currentIndex())
            return;
        auto filter = selectedFilter();
        filter.portableOnly = true;
        const auto report = recap(summarize(history, filter, ratings, QDateTime::currentMSecsSinceEpoch()),
                                  selectedYear, selectedMonth);
        if (report.isEmpty())
            return;
        const auto bytes = QJsonDocument(report).toJson();
        QSaveFile file(path);
        if (!file.open(QIODevice::WriteOnly) || !file.setPermissions(QFile::ReadOwner | QFile::WriteOwner) ||
            file.write(bytes) != bytes.size() || !file.commit())
            app.notice(tr("Could not save the listening recap."));
        else
            app.notice(tr("Listening recap saved."));
    });
    dialog->open();
}

}
