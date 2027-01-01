#include "queue.h"
#include "core/app.h"
#include "core/sources.h"
#include "transport_button.h"

#include <QAbstractListModel>
#include <QContextMenuEvent>
#include <QInputDialog>
#include <QKeyEvent>
#include <QLabel>
#include <QListView>
#include <QMenu>
#include <QMessageBox>
#include <QMimeData>
#include <QPainter>
#include <QPointer>
#include <QScopedValueRollback>
#include <QStyledItemDelegate>
#include <QTimer>
#include <QVBoxLayout>
#include <algorithm>
#include <utility>

namespace videre {
namespace {

enum Role { Current = Qt::UserRole, Subtitle, Duration };
constexpr auto lockSetting = "queueLocked";
constexpr auto queueRow = "application/x-videre-queue-row";
constexpr int undoWindowMs = 10'000;

class QueueDrag final : public QMimeData {
public:
    explicit QueueDrag(const QModelIndex &index) : origin(index) {
        setData(queueRow, {});
    }
    QPersistentModelIndex origin;
};

class QueueModel final : public QAbstractListModel {
public:
    QueueModel(App &app, QObject *parent) : QAbstractListModel(parent), app(app) {
        connect(&app, &App::playRequested, this, [this] {
            if (playing < 0 || playing >= items.size()) return;
            items = this->app.queue();
            emit dataChanged(index(playing), index(playing));
        });
    }

    int rowCount(const QModelIndex &parent = {}) const override {
        return parent.isValid() ? 0 : items.size();
    }

    QVariant data(const QModelIndex &index, int role) const override {
        if (!index.isValid() || index.row() >= items.size()) return {};
        const auto &item = items.at(index.row());
        const bool active = index.row() == playing;
        if (role == Current) return active;
        if (role == Qt::DisplayRole) return item.title;
        if (role == Duration) return duration(item);
        if (role == Subtitle) return subtitle(item);
        if (role == Qt::ToolTipRole || role == Qt::AccessibleTextRole) {
            QStringList lines;
            if (active) lines.append(tr("Now playing"));
            lines << item.title << subtitle(item) << duration(item);
            lines.removeAll({});
            if (role == Qt::ToolTipRole)
                return QStringLiteral("<qt>%1</qt>").arg(lines.join('\n').toHtmlEscaped().replace('\n', "<br>"));
            return lines.join(", ");
        }
        return {};
    }

    void refresh() {
        const auto &queue = app.queue();
        const int previous = playing;
        if (items.constData() != queue.constData() || items.size() != queue.size()) {
            beginResetModel();
            items = queue;
            playing = app.currentIndex();
            endResetModel();
        } else if (previous != app.currentIndex()) {
            playing = app.currentIndex();
            for (const int row : {previous, playing}) {
                if (row >= 0 && row < items.size()) emit dataChanged(index(row), index(row));
            }
        }
    }

    Qt::ItemFlags flags(const QModelIndex &index) const override {
        return index.isValid() ? QAbstractListModel::flags(index) | Qt::ItemIsDragEnabled
                               : Qt::ItemIsDropEnabled;
    }

    QStringList mimeTypes() const override { return {queueRow}; }
    Qt::DropActions supportedDropActions() const override { return Qt::MoveAction; }

    QMimeData *mimeData(const QModelIndexList &indexes) const override {
        return indexes.size() == 1 ? new QueueDrag(indexes.front()) : nullptr;
    }

    bool dropMimeData(const QMimeData *data, Qt::DropAction action, int row, int column,
                      const QModelIndex &parent) override {
        const auto *drag = dynamic_cast<const QueueDrag *>(data);
        if (!drag || drag->origin.model() != this || !drag->origin.isValid() ||
            action != Qt::MoveAction || column > 0 || parent.isValid()) return false;
        const auto from = drag->origin.row();
        if (row == -1) row = rowCount();
        if (row > from) --row;
        return move(from, row);
    }

    bool move(int from, int to) {
        if (locked || from < 0 || from >= items.size() || to < 0 || to >= items.size() || from == to)
            return false;
        QScopedValueRollback<int> destination(moveTarget, to);
        app.move(from, to);
        return true;
    }

    bool locked = false;
    int moveDestination() const { return moveTarget; }

    bool replacedSelection(int row) const {
        const auto &queue = app.queue();
        if (row == playing || items.constData() == queue.constData() || app.state().status != PlaybackStatus::Loading)
            return false;
        const auto sameTrack = [](const MediaItem &a, const MediaItem &b) {
            return a.kind == b.kind && a.id == b.id && a.instanceId == b.instanceId && a.url == b.url;
        };
        if (sameTrack(items.at(playing), queue.at(playing)))
            return false;
        if (row >= queue.size())
            return true;
        const auto &before = items.at(row);
        const auto &after = queue.at(row);
        const bool duplicate = sameTrack(before, items.at(playing)) && sameTrack(after, queue.at(playing));
        return !sameTrack(before, after) && !duplicate;
    }

private:
    static QString duration(const MediaItem &item) {
        if (item.live) return tr("Live");
        return item.durationMs > 0 ? playbackTime(item.durationMs) : QString();
    }

    static QString subtitle(const MediaItem &item) {
        if (item.author.isEmpty()) return item.album;
        if (item.album.isEmpty() || item.album == item.author) return item.author;
        return item.author + QStringLiteral(" · ") + item.album;
    }

    App &app;
    Items items;
    int playing = -1;
    int moveTarget = -1;
};

class QueueDelegate final : public QStyledItemDelegate {
public:
    using QStyledItemDelegate::QStyledItemDelegate;

    QSize sizeHint(const QStyleOptionViewItem &option, const QModelIndex &) const override {
        return {0, 2 * option.fontMetrics.height() + 20};
    }

    void paint(QPainter *painter, const QStyleOptionViewItem &option,
               const QModelIndex &index) const override {
        painter->save();
        const bool selected = option.state & QStyle::State_Selected;
        const bool playing = index.data(Current).toBool();
        const auto &palette = option.palette;
        const auto accent = palette.highlight().color();
        const auto ink = selected ? palette.highlightedText().color() : palette.text().color();
        const auto row = option.rect.adjusted(2, 1, -2, -1);
        painter->setClipRect(row);
        painter->setRenderHint(QPainter::Antialiasing);
        if (selected || playing || (option.state & QStyle::State_MouseOver)) {
            auto fill = accent;
            if (!selected) fill.setAlpha(playing ? 42 : 24);
            painter->setBrush(fill);
            painter->setPen(Qt::NoPen);
            painter->drawRoundedRect(row, 7, 7);
        }
        const auto body = row.adjusted(8, 0, -8, 0);
        const auto &metrics = option.fontMetrics;
        const int numberWidth = qMax(18, metrics.horizontalAdvance(QString::number(index.row() + 1)));
        const auto duration = index.data(Duration).toString();
        const int timeWidth = metrics.horizontalAdvance(duration);
        const auto text = body.adjusted(numberWidth + 9, 0, -timeWidth - 6, 0);
        const auto marker = QRect(body.left(), body.top(), numberWidth, body.height());
        if (playing) {
            painter->setPen(QPen(selected ? ink : accent, 2.5, Qt::SolidLine, Qt::RoundCap));
            for (int bar = 0; bar < 3; ++bar) {
                const auto x = marker.center().x() + (bar - 1) * 5;
                const int half = bar == 1 ? 7 : bar == 0 ? 4 : 3;
                painter->drawLine(x, marker.center().y() - half, x, marker.center().y() + half);
            }
        } else {
            painter->setPen(ink);
            painter->setOpacity(.72);
            painter->drawText(marker, Qt::AlignCenter, QString::number(index.row() + 1));
        }
        painter->setPen(ink);
        painter->setOpacity(.8);
        painter->drawText(body, Qt::AlignRight | Qt::AlignVCenter, duration);
        const auto subtitle = index.data(Subtitle).toString();
        if (!subtitle.isEmpty()) {
            const auto second = text.adjusted(0, text.height() / 2, 0, 0);
            painter->drawText(second, Qt::AlignLeft | Qt::AlignTop,
                              metrics.elidedText(subtitle, Qt::ElideRight, text.width()));
        }
        painter->setOpacity(1);
        auto font = option.font;
        font.setBold(playing);
        painter->setFont(font);
        const auto title = QFontMetrics(font).elidedText(index.data().toString(), Qt::ElideRight,
                                                        text.width());
        if (subtitle.isEmpty())
            painter->drawText(text, Qt::AlignLeft | Qt::AlignVCenter, title);
        else
            painter->drawText(text.adjusted(0, 0, 0, -text.height() / 2),
                              Qt::AlignLeft | Qt::AlignBottom, title);
        painter->restore();
    }
};

class QueueList final : public QListView {
public:
    QueueList(App &app, QWidget *parent) : QListView(parent), app(app), entries(app, this) {
        setObjectName("queueList");
        setAccessibleName(tr("Play queue"));
        setModel(&entries);
        setItemDelegate(new QueueDelegate(this));
        setMouseTracking(true);
        setUniformItemSizes(true);
        setFrameShape(QFrame::NoFrame);
        setSelectionMode(ExtendedSelection);
        setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        setVerticalScrollMode(ScrollPerPixel);
        setDragDropMode(InternalMove);
        setDefaultDropAction(Qt::MoveAction);
        setDropIndicatorShown(true);
        undo = new QAction(tr("Undo removal"), this);
        undo->setObjectName("queueUndo");
        undo->setShortcut(QKeySequence::Undo);
        undo->setShortcutContext(Qt::WidgetWithChildrenShortcut);
        undo->setEnabled(false);
        parent->addAction(undo);
        expiry.setSingleShot(true);
        expiry.setTimerType(Qt::PreciseTimer);
        connect(&expiry, &QTimer::timeout, this, &QueueList::clearUndo);
        connect(undo, &QAction::triggered, this, &QueueList::restore);
        connect(&entries, &QAbstractItemModel::modelAboutToBeReset, this, &QueueList::forgetRemoval);
        connect(&app.store(), &Store::profileAboutToChange, this, &QueueList::forgetRemoval);
        connect(&app.store(), &Store::historyErased, this, &QueueList::forgetRemoval);
        connect(&app.store(), &Store::musicHistoryErased, this, &QueueList::forgetRemoval);
        connect(&app.store(), &Store::settingChanged, this, [this](const QString &key) {
            if (key == "incognito" || key == "rememberHistory" || key == "rememberQueue" ||
                key == "musicHistoryRecordingPaused")
                forgetRemoval();
        });
        connect(this, &QListView::activated, this, &QueueList::play);
        connect(&app, &App::queueChanged, this, &QueueList::refresh);
        refresh();
    }

    QAction *undo;

    int selectedCount() const {
        int count = 0;
        const auto ranges = selectionModel()->selection();
        for (const auto &range : ranges) count += range.height();
        return count;
    }

    bool canRemove() const {
        const int count = selectedCount();
        return !entries.locked && (count == 1 || (count > 1 && !inactiveSongs().isEmpty()));
    }

    bool isCurrent() const {
        return currentIndex().isValid() && currentIndex().row() == app.currentIndex();
    }

    void play() {
        if (!selectionModel()->isSelected(currentIndex())) return;
        if (isCurrent()) {
            const auto status = app.state().status;
            if (status == PlaybackStatus::Loading) return;
            if (status == PlaybackStatus::Playing || status == PlaybackStatus::Paused)
                return app.toggle();
        }
        app.playIndex(currentIndex().row());
    }

    void setLocked(bool locked) {
        if (entries.locked != locked) forgetRemoval();
        entries.locked = locked;
        setDragDropMode(locked ? NoDragDrop : InternalMove);
    }

    void reveal(int row) {
        const auto index = entries.index(row);
        if (!index.isValid()) return;
        selectionModel()->setCurrentIndex(index, QItemSelectionModel::ClearAndSelect);
        scrollTo(index, PositionAtCenter);
        setFocus();
    }

    void find() {
        auto *dialog = new QInputDialog(this);
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        dialog->setWindowTitle(tr("Find in queue"));
        dialog->setLabelText(tr("Title, artist or album"));
        dialog->setOkButtonText(tr("Find next"));
        connect(&app.store(), &Store::profileAboutToChange, dialog, &QDialog::reject);
        connect(dialog, &QInputDialog::textValueSelected, this, [this](const QString &query) {
            const auto terms = query.simplified().split(' ', Qt::SkipEmptyParts);
            if (terms.isEmpty()) return;
            const int size = entries.rowCount();
            for (int i = 1; i <= size; ++i) {
                const int row = (currentIndex().row() + i) % size;
                const auto index = entries.index(row);
                const auto text = index.data().toString() + ' ' + index.data(Subtitle).toString();
                if (std::all_of(terms.cbegin(), terms.cend(), [&](const auto &term) {
                        return text.contains(term, Qt::CaseInsensitive);
                    }))
                    return reveal(row);
            }
            app.notice(tr("No matching items in the queue."));
        });
        dialog->open();
    }

    void remove() {
        if (entries.locked || confirmation || !selectionModel()->hasSelection()) return;
        const auto rows = inactiveSongs();
        if (selectedCount() == 1) {
            if (rows.isEmpty()) return app.removeAt(selectionModel()->selection().first().top());
            return removeSongs(rows);
        }
        if (rows.isEmpty()) return;
        const auto prompt = rows.size() == 1 ? tr("Remove 1 song from the queue?")
                                             : tr("Remove %1 songs from the queue?").arg(rows.size());
        auto *dialog = new QMessageBox(QMessageBox::Question, tr("Remove from queue"), prompt,
                                       QMessageBox::Yes | QMessageBox::Cancel, this);
        confirmation = dialog;
        dialog->setObjectName("queueRemoveConfirm");
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        dialog->setDefaultButton(QMessageBox::Cancel);
        dialog->button(QMessageBox::Yes)->setText(tr("Remove"));
        const auto cancel = [this, dialog] {
            if (confirmation == dialog) dialog->reject();
        };
        connect(&app, &App::queueChanged, dialog, cancel);
        connect(selectionModel(), &QItemSelectionModel::selectionChanged, dialog, cancel);
        connect(dialog, &QDialog::finished, this, [this, rows, dialog](int result) {
            if (confirmation != dialog) return;
            confirmation.clear();
            if (result == QMessageBox::Yes && !entries.locked && inactiveSongs() == rows)
                removeSongs(rows);
        });
        dialog->open();
    }

    void moveBy(int delta) {
        if (selectedCount() != 1 || !selectionModel()->isSelected(currentIndex())) return;
        const int row = currentIndex().row();
        entries.move(row, row + delta);
    }

protected:
    void keyPressEvent(QKeyEvent *event) override {
        const int key = event->key();
        if (event->modifiers() == Qt::AltModifier && (key == Qt::Key_Up || key == Qt::Key_Down))
            moveBy(key == Qt::Key_Up ? -1 : 1);
        else if (key == Qt::Key_Delete)
            remove();
        else if (event->matches(QKeySequence::Undo))
            undo->trigger();
        else if (key == Qt::Key_Escape)
            emit app.windowRequested("queue");
        else
            QListView::keyPressEvent(event);
    }

    void contextMenuEvent(QContextMenuEvent *event) override {
        const bool keyboard = event->reason() == QContextMenuEvent::Keyboard;
        const auto row = keyboard ? currentIndex() : indexAt(event->pos());
        if (!row.isValid()) return;
        selectionModel()->setCurrentIndex(row, selectionModel()->isSelected(row)
                                                   ? QItemSelectionModel::NoUpdate
                                                   : QItemSelectionModel::ClearAndSelect);
        const bool single = selectedCount() == 1;
        auto *menu = new QMenu(this);
        menu->setAttribute(Qt::WA_DeleteOnClose);
        const auto status = app.state().status;
        menu->addAction(isCurrent() && status == PlaybackStatus::Playing ? tr("Pause") : tr("Play"),
                        this, &QueueList::play)->setEnabled(!isCurrent() || status != PlaybackStatus::Loading);
        const auto &item = app.queue().at(row.row());
        if (item.kind == Kind::Song) {
            auto *lyrics = menu->addAction(tr("Lyrics…"), this, [this, item] {
                emit PlaybackSources::forApp(app).lyricsRequested(item);
            });
            lyrics->setObjectName("queueLyrics");
        }
        menu->addSeparator();
        menu->addAction(tr("Move up"), this, [this] { moveBy(-1); })
            ->setEnabled(single && !entries.locked && row.row() > 0);
        menu->addAction(tr("Move down"), this, [this] { moveBy(1); })
            ->setEnabled(single && !entries.locked && row.row() + 1 < entries.rowCount());
        menu->addSeparator();
        menu->addAction(tr("Remove from queue"), this, &QueueList::remove)->setEnabled(canRemove());
        connect(&app, &App::queueChanged, menu, &QMenu::close);
        menu->popup(keyboard ? viewport()->mapToGlobal(visualRect(row).center()) : event->globalPos());
    }

private:
    struct RemovedSong {
        int row;
        MediaItem item;
    };

    QList<int> inactiveSongs() const {
        QList<int> rows;
        const auto ranges = selectionModel()->selection();
        for (const auto &range : ranges) {
            for (int row = range.top(); row <= range.bottom(); ++row) {
                if (row == app.currentIndex() || row >= app.queue().size()) continue;
                const auto kind = app.queue().at(row).kind;
                if (kind == Kind::Song || kind == Kind::LocalAudio) rows.append(row);
            }
        }
        std::sort(rows.begin(), rows.end());
        return rows;
    }

    void forgetRemoval() {
        if (confirmation) confirmation->reject();
        clearUndo();
    }

    void clearUndo() {
        expiry.stop();
        removed = {};
        undo->setEnabled(false);
    }

    void removeSongs(const QList<int> &rows) {
        const auto &queue = app.queue();
        int current = app.currentIndex();
        Items kept;
        kept.reserve(queue.size() - rows.size());
        QList<RemovedSong> pending;
        pending.reserve(rows.size());
        for (int row = 0; row < queue.size(); ++row) {
            if (pending.size() < rows.size() && rows.at(pending.size()) == row) {
                pending.append({row, queue.at(row)});
                if (row < app.currentIndex()) --current;
            } else {
                kept.append(queue.at(row));
            }
        }
        if (!app.editQueue(kept, current) || entries.locked || app.queue().constData() != kept.constData())
            return;
        removed = std::move(pending);
        expiry.start(undoWindowMs);
        undo->setEnabled(true);
    }

    void restore() {
        if (entries.locked || expiry.remainingTime() <= 0 || removed.isEmpty())
            return clearUndo();
        const auto &queue = app.queue();
        int current = app.currentIndex();
        Items restored;
        restored.reserve(queue.size() + removed.size());
        int kept = 0;
        for (const auto &song : std::as_const(removed)) {
            while (restored.size() < song.row) restored.append(queue.at(kept++));
            if (song.row <= current) ++current;
            restored.append(song.item);
        }
        while (kept < queue.size()) restored.append(queue.at(kept++));
        if (!app.editQueue(restored, current)) forgetRemoval();
    }

    QList<RemovedSong> removed;
    QTimer expiry;
    QPointer<QMessageBox> confirmation;

    void refresh() {
        int row = currentIndex().row();
        if (entries.moveDestination() >= 0)
            row = entries.moveDestination();
        else if (playing != app.currentIndex() || row < 0 || entries.replacedSelection(row))
            row = app.currentIndex();
        playing = app.currentIndex();
        entries.refresh();
        if (entries.rowCount() && selectedCount() < 2) {
            const auto selection = entries.index(qBound(0, row, entries.rowCount() - 1));
            if (selection != currentIndex())
                selectionModel()->setCurrentIndex(selection, QItemSelectionModel::ClearAndSelect);
        }
    }

    App &app;
    QueueModel entries;
    int playing = -1;
};

bool hasUpcomingSongs(const App &app) {
    const auto &queue = app.queue();
    const int first = app.currentIndex() + 1;
    if (first <= 0 || first >= queue.size() || !app.canSaveQueue()) return false;
    return std::any_of(queue.cbegin() + first, queue.cend(), [](const MediaItem &item) {
        return item.kind == Kind::Song && item.isPublic && !item.live;
    });
}

class QueuePanel final : public QWidget {
public:
    explicit QueuePanel(App &app) {
        setMinimumWidth(232);
        auto *layout = new QVBoxLayout(this);
        layout->setContentsMargins(10, 10, 10, 10);
        layout->setSpacing(6);
        auto *header = new QHBoxLayout;
        auto *heading = new QLabel(tr("Queue"), this);
        auto font = heading->font();
        font.setBold(true);
        heading->setFont(font);
        header->addWidget(heading);
        auto *count = new QLabel(this);
        count->setMinimumWidth(0);
        header->addWidget(count, 1);
        auto *options = new TransportButton(TransportButton::Options, tr("Queue options"), this, 32);
        options->setObjectName("queueOptions");
        auto *menu = new QMenu(options);
        menu->setObjectName("queueMenu");
        auto *list = new QueueList(app, this);
        list->setToolTip(tr("Use Ctrl or Shift to select songs, then Delete to remove them."));
        auto *find = menu->addAction(tr("Find in queue…"), list, &QueueList::find);
        find->setObjectName("queueFind");
        auto *jump = menu->addAction(tr("Jump to current"), list, [list, &app] { list->reveal(app.currentIndex()); });
        jump->setObjectName("queueJump");
        menu->addSeparator();
        auto setting = [menu, &app](const QString &label, const QString &key, bool fallback) {
            auto *action = menu->addAction(label);
            action->setObjectName(key);
            action->setCheckable(true);
            const auto read = [action, &app, key, fallback] {
                action->setChecked(app.store().setting(key, fallback).toBool());
            };
            connect(&app.store(), &Store::profileChanged, action, read);
            connect(&app.store(), &Store::settingChanged, action, [read, key](const QString &changed) {
                if (changed == key) read();
            });
            connect(action, &QAction::triggered, action, [&app, key](bool enabled) {
                app.store().setSetting(key, enabled);
            });
            read();
            return action;
        };
        auto *autoplay = setting(tr("Play the next item automatically"), "autoplayNext", true);
        auto *recommendations = setting(tr("Autoplay recommendations after the queue"),
                                        "autoplayRecommendations", false);
        recommendations->setEnabled(autoplay->isChecked());
        connect(autoplay, &QAction::toggled, recommendations, &QAction::setEnabled);
        auto *lock = setting(tr("Lock queue edits"), lockSetting, false);
        list->setLocked(lock->isChecked());
        connect(lock, &QAction::toggled, list, &QueueList::setLocked);
        menu->addSeparator();
        auto *download = menu->addAction(tr("Download upcoming songs…"), &app, [&app] {
            if (hasUpcomingSongs(app)) emit app.windowRequested("download-upcoming");
        });
        download->setObjectName("queueDownloadUpcoming");
        download->setEnabled(false);
        connect(menu, &QMenu::aboutToShow, download, [&app, download] {
            download->setEnabled(hasUpcomingSongs(app));
        });
        connect(&app, &App::queueChanged, download, [&app, menu, download] {
            if (menu->isVisible()) download->setEnabled(hasUpcomingSongs(app));
        });
        connect(&app.store(), &Store::profileAboutToChange, menu, &QMenu::close);
        connect(&app.store(), &Store::settingChanged, menu, [menu](const QString &key) {
            if (key == "incognito" || key == "rememberHistory") menu->close();
        });
        auto *saved = menu->addAction(tr("Saved queues…"), &app, [&app] {
            emit app.windowRequested("saved-queues");
        });
        saved->setObjectName("savedQueues");
        auto *shared = menu->addAction(tr("Share queue…"), &app, [&app] {
            emit app.windowRequested("shared-queue");
        });
        shared->setObjectName("shareQueue");
        connect(options, &QToolButton::clicked, menu, [menu, options] {
            menu->popup(options->mapToGlobal(QPoint(0, options->height())));
        });
        header->addWidget(options);
        auto *clear = new QToolButton(this);
        clear->setObjectName("queueClear");
        clear->setText(tr("Clear"));
        clear->setToolTip(tr("Clear queue"));
        clear->setAutoRaise(true);
        header->addWidget(clear);
        auto *close = new TransportButton(TransportButton::Close, tr("Close queue"), this, 32);
        close->setObjectName("queueClose");
        header->addWidget(close);
        layout->addLayout(header);

        auto *empty = new QLabel(tr("Your queue is empty"), this);
        empty->setAlignment(Qt::AlignCenter);
        layout->addWidget(empty, 1);
        layout->addWidget(list, 1);
        auto *undo = new QToolButton(this);
        undo->setDefaultAction(list->undo);
        undo->setToolButtonStyle(Qt::ToolButtonTextOnly);
        undo->hide();
        connect(list->undo, &QAction::changed, undo, [undo] {
            undo->setVisible(undo->defaultAction()->isEnabled());
        });
        layout->addWidget(undo, 0, Qt::AlignHCenter);
        auto *actions = new QHBoxLayout;
        auto *play = new TransportButton(TransportButton::Play, tr("Play selected"), this, 32);
        play->setObjectName("queuePlay");
        actions->addWidget(play);
        auto arrow = [this, actions](Qt::ArrowType icon, const QString &name, const QString &label) {
            auto *button = new QToolButton(this);
            button->setObjectName(name);
            button->setFixedSize(32, 32);
            button->setArrowType(icon);
            button->setAccessibleName(label);
            button->setToolTip(label);
            button->setAutoRaise(true);
            actions->addWidget(button);
            return button;
        };
        auto *up = arrow(Qt::UpArrow, "queueUp", tr("Move up (Alt+Up)"));
        auto *down = arrow(Qt::DownArrow, "queueDown", tr("Move down (Alt+Down)"));
        actions->addStretch();
        auto *remove = new QToolButton(this);
        remove->setObjectName("queueRemove");
        remove->setText(tr("Remove"));
        remove->setToolTip(tr("Remove from queue (Delete)"));
        remove->setAutoRaise(true);
        actions->addWidget(remove);
        layout->addLayout(actions);

        const auto updatePlay = [play, list, &app] {
            const bool active = list->isCurrent();
            const auto status = app.state().status;
            const bool pause = active && status == PlaybackStatus::Playing;
            play->setActionIcon(pause ? TransportButton::Pause : TransportButton::Play,
                                pause ? tr("Pause") : tr("Play selected"));
            play->setEnabled(list->selectionModel()->isSelected(list->currentIndex()) &&
                             !(active && status == PlaybackStatus::Loading));
        };
        connect(&app, &App::stateChanged, this,
                [updatePlay, last = app.state().status](const PlayerState &state) mutable {
            if (state.status == last) return;
            last = state.status;
            updatePlay();
        });
        const auto refresh = [=, this] {
            const int size = list->model()->rowCount();
            const int selected = list->currentIndex().row();
            const int selectedCount = list->selectedCount();
            count->setText(selectedCount > 1 ? tr("%1 of %2").arg(selectedCount).arg(size)
                                             : QString::number(size));
            empty->setVisible(size == 0);
            list->setVisible(size > 0);
            setFocusProxy(size > 0 ? static_cast<QWidget *>(list) : close);
            const bool editable = !lock->isChecked();
            find->setEnabled(size > 0);
            jump->setEnabled(size > 0);
            clear->setEnabled(editable && size > 0);
            updatePlay();
            remove->setEnabled(list->canRemove());
            const bool movable = editable && selectedCount == 1 &&
                                 list->selectionModel()->isSelected(list->currentIndex());
            up->setEnabled(movable && selected > 0);
            down->setEnabled(movable && selected + 1 < size);
        };
        connect(lock, &QAction::toggled, this, refresh);
        connect(&app, &App::queueChanged, this, refresh);
        connect(list->selectionModel(), &QItemSelectionModel::currentChanged, this, refresh);
        connect(list->selectionModel(), &QItemSelectionModel::selectionChanged, this, refresh);
        connect(play, &QToolButton::clicked, list, &QueueList::play);
        connect(remove, &QToolButton::clicked, list, &QueueList::remove);
        connect(up, &QToolButton::clicked, list, [list] { list->moveBy(-1); });
        connect(down, &QToolButton::clicked, list, [list] { list->moveBy(1); });
        connect(clear, &QToolButton::clicked, &app, &App::clearQueue);
        connect(close, &QToolButton::clicked, &app, [&app] { emit app.windowRequested("queue"); });
        refresh();
    }

    QSize sizeHint() const override { return {320, 480}; }
};

}

QWidget *createQueue(App &app) {
    return new QueuePanel(app);
}

}
