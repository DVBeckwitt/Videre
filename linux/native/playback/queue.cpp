#include "queue.h"
#include "core/app.h"
#include "core/sources.h"
#include "transport_button.h"

#include <QAbstractListModel>
#include <QContextMenuEvent>
#include <QKeyEvent>
#include <QLabel>
#include <QListView>
#include <QMenu>
#include <QMimeData>
#include <QPainter>
#include <QScopedValueRollback>
#include <QStyledItemDelegate>
#include <QVBoxLayout>

namespace videre {
namespace {

enum Role { Current = Qt::UserRole, Subtitle, Duration };
constexpr auto queueRow = "application/x-videre-queue-row";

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
        if (from < 0 || from >= items.size() || to < 0 || to >= items.size() || from == to)
            return false;
        QScopedValueRollback<int> destination(moveTarget, to);
        app.move(from, to);
        return true;
    }

    int moveDestination() const { return moveTarget; }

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
        setSelectionMode(SingleSelection);
        setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        setVerticalScrollMode(ScrollPerPixel);
        setDragDropMode(InternalMove);
        setDefaultDropAction(Qt::MoveAction);
        setDropIndicatorShown(true);
        connect(this, &QListView::activated, this, [this](const QModelIndex &index) {
            this->app.playIndex(index.row());
        });
        connect(&app, &App::queueChanged, this, &QueueList::refresh);
        refresh();
    }

    void play() {
        if (currentIndex().isValid()) app.playIndex(currentIndex().row());
    }

    void remove() {
        if (currentIndex().isValid()) app.removeAt(currentIndex().row());
    }

    void moveBy(int delta) {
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
        else if (key == Qt::Key_Escape)
            emit app.windowRequested("queue");
        else
            QListView::keyPressEvent(event);
    }

    void contextMenuEvent(QContextMenuEvent *event) override {
        const bool keyboard = event->reason() == QContextMenuEvent::Keyboard;
        const auto row = keyboard ? currentIndex() : indexAt(event->pos());
        if (!row.isValid()) return;
        setCurrentIndex(row);
        auto *menu = new QMenu(this);
        menu->setAttribute(Qt::WA_DeleteOnClose);
        menu->addAction(tr("Play"), this, &QueueList::play);
        const auto &item = app.queue().at(row.row());
        if (item.kind == Kind::Song) {
            auto *lyrics = menu->addAction(tr("Lyrics…"), this, [this, item] {
                emit PlaybackSources::forApp(app).lyricsRequested(item);
            });
            lyrics->setObjectName("queueLyrics");
        }
        menu->addSeparator();
        menu->addAction(tr("Move up"), this, [this] { moveBy(-1); })
            ->setEnabled(row.row() > 0);
        menu->addAction(tr("Move down"), this, [this] { moveBy(1); })
            ->setEnabled(row.row() + 1 < entries.rowCount());
        menu->addSeparator();
        menu->addAction(tr("Remove from queue"), this, &QueueList::remove);
        connect(&app, &App::queueChanged, menu, &QMenu::close);
        menu->popup(keyboard ? viewport()->mapToGlobal(visualRect(row).center()) : event->globalPos());
    }

private:
    void refresh() {
        int row = currentIndex().row();
        if (entries.moveDestination() >= 0)
            row = entries.moveDestination();
        else if (playing != app.currentIndex() || row < 0)
            row = app.currentIndex();
        playing = app.currentIndex();
        entries.refresh();
        if (entries.rowCount()) {
            const auto selection = entries.index(qBound(0, row, entries.rowCount() - 1));
            if (selection != currentIndex()) setCurrentIndex(selection);
        }
    }

    App &app;
    QueueModel entries;
    int playing = -1;
};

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

        auto *list = new QueueList(app, this);
        auto *empty = new QLabel(tr("Your queue is empty"), this);
        empty->setAlignment(Qt::AlignCenter);
        layout->addWidget(empty, 1);
        layout->addWidget(list, 1);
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
        setFocusProxy(list);

        const auto refresh = [=] {
            const int size = list->model()->rowCount();
            const int selected = list->currentIndex().row();
            count->setText(QString::number(size));
            empty->setVisible(size == 0);
            list->setVisible(size > 0);
            clear->setEnabled(size > 0);
            play->setEnabled(selected >= 0);
            remove->setEnabled(selected >= 0);
            up->setEnabled(selected > 0);
            down->setEnabled(selected >= 0 && selected + 1 < size);
        };
        connect(&app, &App::queueChanged, this, refresh);
        connect(list->selectionModel(), &QItemSelectionModel::currentChanged, this, refresh);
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
