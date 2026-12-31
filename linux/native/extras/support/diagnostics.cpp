#include "diagnostics.h"
#include "core/app.h"
#include "core/durable.h"
#include "internal.h"

#include <QApplication>
#include <QCheckBox>
#include <QClipboard>
#include <QDateTime>
#include <QDialog>
#include <QDialogButtonBox>
#include <QLabel>
#include <QLineEdit>
#include <QListView>
#include <QMainWindow>
#include <QPointer>
#include <QPushButton>
#include <QScrollBar>
#include <QSortFilterProxyModel>
#include <QTabWidget>
#include <QVBoxLayout>
#include <algorithm>
#include <numeric>

namespace videre::support {
namespace {

constexpr int eventLimit = 1000;
constexpr int startupLimit = 120;

bool allowed(const Store &store) {
    try {
        return !store.setting("incognito", false).toBool() &&
               store.setting("rememberHistory", true).toBool() &&
               !store.setting("musicHistoryRecordingPaused", false).toBool();
    } catch (const std::exception &) {
        return false;
    }
}

QString latency(QList<qint64> values) {
    std::sort(values.begin(), values.end());
    const auto count = values.size();
    const auto total = std::accumulate(values.cbegin(), values.cend(), qint64{0});
    const auto median = (values[(count - 1) / 2] + values[count / 2]) / 2;
    const auto p95 = values[(count * 95 + 99) / 100 - 1];
    return Diagnostics::tr("%1 ms average · %2 ms median · %3 ms at the 95th percentile")
        .arg((total + count / 2) / count)
        .arg(median)
        .arg(p95);
}

}

QString Diagnostics::label(Event event) {
    switch (event) {
    case Event::Catalog:
        return Diagnostics::tr("Catalog request failed");
    case Event::Media:
        return Diagnostics::tr("Media source unavailable");
    case Event::Playback:
        return Diagnostics::tr("Playback failed");
    case Event::Update:
        return Diagnostics::tr("Update check unsuccessful");
    }
    Q_UNREACHABLE();
}

Diagnostics::Diagnostics(App &app) : permitted(allowed(app.store())) {
    connect(&app.store(), &Store::profileAboutToChange, this, [this] { setPermitted(false); });
    connect(&app.store(), &Store::profileChanged, this, [this, &app] { setPermitted(allowed(app.store())); });
    connect(&app.store(), &Store::settingChanged, this, [this, &app](const QString &key) {
        if (key == "incognito" || key == "rememberHistory" || key == "musicHistoryRecordingPaused")
            setPermitted(allowed(app.store()));
    });
    connect(&app, &App::queryFinished, this, [this](quint64, const Result &result) {
        if (!result.error.isEmpty())
            record(Event::Catalog);
    });
    connect(&app, &App::resolved, this, [this](quint64, const Source &source) {
        if (!source.error.isEmpty() && !restrictedPlaybackOrigin(source.item))
            record(Event::Media);
    });
    connect(&app, &App::stateChanged, this,
            [this, &app](const PlayerState &state) { observe(state, app.source().url.isEmpty()); });
    connect(&app, &App::stopRequested, this, [this] {
        if (clock.isValid())
            finish(readyMs < 0 ? Outcome::Cancelled : Outcome::Ended);
    });
}

int Diagnostics::rowCount(const QModelIndex &parent) const {
    return parent.isValid() ? 0 : int(entries.size());
}

QVariant Diagnostics::data(const QModelIndex &index, int role) const {
    if (role != Qt::DisplayRole ||
        !checkIndex(index, QAbstractItemModel::CheckIndexOption::IndexIsValid |
                               QAbstractItemModel::CheckIndexOption::ParentIsInvalid))
        return {};
    const auto &entry = entries.at(index.row());
    const auto time = QDateTime::fromMSecsSinceEpoch(entry.timestamp).toString("yyyy-MM-dd hh:mm:ss");
    return tr("%1  ·  %2").arg(time, label(entry.event));
}

void Diagnostics::record(Event event) {
    if (!permitted)
        return;
    if (rowCount() == eventLimit) {
        beginRemoveRows({}, eventLimit - 1, eventLimit - 1);
        entries.pop_back();
        endRemoveRows();
    }
    beginInsertRows({}, 0, 0);
    entries.push_front({event, QDateTime::currentMSecsSinceEpoch()});
    endInsertRows();
}

void Diagnostics::clear() {
    beginResetModel();
    entries.clear();
    endResetModel();
}

void Diagnostics::updateFailed() {
    record(Event::Update);
}

void Diagnostics::setPermitted(bool allowed) {
    permitted = allowed;
    playbackError = false;
    if (!permitted)
        clear();
    setRecording(false);
}

void Diagnostics::setRecording(bool enabled) {
    recording = permitted && enabled;
    clock.invalidate();
    samples.clear();
    emit measurementsChanged();
}

void Diagnostics::observe(const PlayerState &state, bool resolving) {
    if (!permitted)
        return;
    const auto status = state.status;
    if (status == PlaybackStatus::Error && !playbackError && !restrictedPlaybackOrigin(state.item))
        record(Event::Playback);
    playbackError = status == PlaybackStatus::Error;
    if (!recording)
        return;
    if ((state.item.kind != Kind::Song && state.item.kind != Kind::LocalAudio) ||
        restrictedPlaybackOrigin(state.item)) {
        clock.invalidate();
        return;
    }
    if (status == PlaybackStatus::Loading && resolving && !clock.isValid()) {
        clock.start();
        readyMs = -1;
    }
    if (!clock.isValid())
        return;
    if (status == PlaybackStatus::Error)
        finish(Outcome::Failed);
    else if (status == PlaybackStatus::Stopped)
        finish(Outcome::Ended);
    else if (status == PlaybackStatus::Playing) {
        if (readyMs < 0) {
            readyMs = clock.elapsed();
            initialPosition = state.positionMs;
        } else if (state.positionMs > initialPosition) {
            finish(Outcome::Started);
        }
    }
}

void Diagnostics::finish(Outcome outcome) {
    if (samples.size() == startupLimit)
        samples.pop_front();
    samples.push_back({outcome, readyMs, clock.elapsed()});
    clock.invalidate();
    emit measurementsChanged();
}

QString Diagnostics::summary() const {
    if (!recording)
        return {};
    int failed = 0, cancelled = 0, ended = 0;
    QList<qint64> progress, ready;
    for (const auto &sample : samples) {
        switch (sample.outcome) {
        case Outcome::Failed:
            ++failed;
            break;
        case Outcome::Cancelled:
            ++cancelled;
            break;
        case Outcome::Ended:
            ++ended;
            break;
        case Outcome::Started:
            progress.append(sample.progressMs);
            ready.append(sample.readyMs);
            break;
        }
    }
    QString text = tr("%1 started · %2 failed · %3 cancelled · %4 ended before progress")
                       .arg(progress.size())
                       .arg(failed)
                       .arg(cancelled)
                       .arg(ended);
    if (!progress.isEmpty()) {
        text += tr("\n\nReady to play\n%1").arg(latency(ready));
        text += tr("\n\nFirst observed progress\n%1").arg(latency(progress));
    }
    return text;
}

QWidget *Diagnostics::eventsTab() {
    auto *panel = new QWidget;
    auto *box = new QVBoxLayout(panel);
    auto *search = new QLineEdit;
    search->setPlaceholderText(tr("Search local events"));
    search->setAccessibleName(search->placeholderText());
    search->setObjectName("diagnosticSearch");
    search->setClearButtonEnabled(true);
    box->addWidget(search);

    auto *view = new QListView;
    view->setObjectName("diagnosticEvents");
    view->setAccessibleName(tr("Recent diagnostics"));
    view->setSelectionMode(QAbstractItemView::ExtendedSelection);
    view->setUniformItemSizes(true);
    view->setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Ignored);
    view->setMinimumHeight(view->fontMetrics().height() + view->horizontalScrollBar()->sizeHint().height() +
                           2 * view->frameWidth());
    view->setHorizontalScrollMode(QAbstractItemView::ScrollPerPixel);
    auto *proxy = new QSortFilterProxyModel(view);
    proxy->setSourceModel(this);
    proxy->setFilterCaseSensitivity(Qt::CaseInsensitive);
    view->setModel(proxy);
    box->addWidget(view, 1);
    auto *info = paragraph();
    info->setObjectName("diagnosticPrivacy");
    box->addWidget(info);
    auto *buttons = new QHBoxLayout;
    auto *select = new QPushButton(tr("Select all"));
    select->setObjectName("selectEvents");
    auto *copy = new QPushButton(tr("Copy"));
    copy->setObjectName("copyEvents");
    auto *clearButton = new QPushButton(tr("Clear"));
    clearButton->setObjectName("clearEvents");
    for (auto *button : {select, copy, clearButton}) {
        button->setAutoDefault(false);
        button->setMinimumWidth(0);
        button->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Fixed);
        buttons->addWidget(button);
    }
    box->addLayout(buttons);
    auto *selection = view->selectionModel();
    auto refresh = [log = QPointer<Diagnostics>(this), proxy, selection, select, copy, clearButton, info] {
        if (!log)
            return;
        const bool selected = selection->hasSelection();
        select->setText(selected ? tr("Deselect") : tr("Select all"));
        select->setEnabled(proxy->rowCount() > 0);
        copy->setEnabled(selected);
        clearButton->setEnabled(log->rowCount() > 0);
        info->setText(!log->permitted ? tr("Paused by privacy settings.")
                                      : tr("%1 of %2 events · Session only · Never attached to feedback")
                                            .arg(proxy->rowCount())
                                            .arg(log->rowCount()));
    };
    connect(this, &Diagnostics::measurementsChanged, panel, refresh);
    connect(this, &QAbstractItemModel::rowsInserted, panel, refresh);
    connect(this, &QAbstractItemModel::rowsRemoved, panel, refresh);
    connect(this, &QAbstractItemModel::modelReset, panel, refresh);
    connect(selection, &QItemSelectionModel::selectionChanged, panel, refresh);
    connect(search, &QLineEdit::textChanged, panel, [view, proxy, refresh](const QString &text) {
        view->clearSelection();
        proxy->setFilterFixedString(text);
        refresh();
    });
    connect(select, &QPushButton::clicked, panel, [view, selection] {
        if (selection->hasSelection())
            view->clearSelection();
        else
            view->selectAll();
    });
    connect(copy, &QPushButton::clicked, panel, [view, selection] {
        auto rows = selection->selectedRows();
        if (rows.isEmpty())
            return;
        std::sort(rows.begin(), rows.end(), [](const auto &a, const auto &b) { return a.row() > b.row(); });
        QStringList lines;
        for (const auto &row : std::as_const(rows))
            lines.append(row.data().toString());
        QApplication::clipboard()->setText(lines.join('\n'));
        view->clearSelection();
    });
    connect(clearButton, &QPushButton::clicked, this, &Diagnostics::clear);
    refresh();
    return panel;
}

QWidget *Diagnostics::measurementsTab() {
    auto *panel = new QWidget;
    auto *box = scrollPanel(new QVBoxLayout(panel));
    auto *enable = new QCheckBox(tr("Measure Music startup"));
    enable->setObjectName("measureStartup");
    box->addWidget(enable);
    auto *explanation = paragraph();
    box->addWidget(explanation);
    auto *stats = paragraph();
    stats->setObjectName("startupSummary");
    box->addWidget(stats);
    auto refresh = [this, enable, explanation, stats] {
        enable->setChecked(recording);
        enable->setEnabled(permitted);
        explanation->setText(
            permitted
                ? tr("Measure the last %1 Music starts in this session. Turning this off, pausing history or "
                     "changing profiles clears the results. No song names or links are kept.")
                      .arg(startupLimit)
                : tr("Measurements are unavailable in private mode or while history is paused."));
        stats->setText(summary());
        stats->setVisible(recording);
    };
    connect(enable, &QCheckBox::clicked, this, &Diagnostics::setRecording);
    connect(this, &Diagnostics::measurementsChanged, panel, refresh);
    refresh();
    return panel;
}

QDialog *Diagnostics::dialog(QMainWindow &window) {
    auto *dialog = new QDialog(&window);
    dialog->setWindowTitle(tr("App diagnostics"));
    dialog->setObjectName("diagnosticsDialog");
    fitDialog(*dialog, {640, 440});
    auto *outer = new QVBoxLayout(dialog);
    auto *tabs = new QTabWidget;
    tabs->addTab(eventsTab(), tr("Events"));
    tabs->addTab(measurementsTab(), tr("Music startup"));
    outer->setContentsMargins(0, 0, 0, 0);
    outer->addWidget(tabs, 1);
    auto *close = new QDialogButtonBox(QDialogButtonBox::Close);
    connect(close, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    tabs->setCornerWidget(close);
    return dialog;
}

}
