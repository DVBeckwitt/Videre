#include "LibraryWidget.h"

#include "LibraryDialogs.h"
#include "MusicMetadata.h"

#include <QAbstractTableModel>
#include <QApplication>
#include <QCache>
#include <QClipboard>
#include <QComboBox>
#include <QDateTime>
#include <QDesktopServices>
#include <QFileDialog>
#include <QFileInfo>
#include <QFutureWatcher>
#include <QHeaderView>
#include <QLabel>
#include <QLineEdit>
#include <QListView>
#include <QMenu>
#include <QMessageBox>
#include <QMimeData>
#include <QPainter>
#include <QPainterPath>
#include <QPushButton>
#include <QRandomGenerator>
#include <QScopedValueRollback>
#include <QShortcut>
#include <QStackedWidget>
#include <QStyledItemDelegate>
#include <QTableView>
#include <QToolButton>
#include <QUrl>
#include <QVBoxLayout>
#include <QtConcurrentRun>
#include <algorithm>

namespace videre::library {
namespace {

enum Column { Title, Artist, Album, Number, Genre, Year, Format, Length, Size, Modified, ColumnCount };

enum Browse { Songs, Albums, Artists, Genres, Folders, AlbumArtists };

struct Group {
    QString label;
    QString location;
    QSet<int> songs;
    int count = 0;
};

QString timeText(qint64 milliseconds) {
    const qint64 seconds = milliseconds / 1000;
    if (seconds <= 0) return QStringLiteral("—");
    const QString tail = QStringLiteral("%1:%2").arg(seconds / 60 % 60, seconds >= 3600 ? 2 : 1, 10, QLatin1Char('0'))
                             .arg(seconds % 60, 2, 10, QLatin1Char('0'));
    return seconds < 3600 ? tail : QString::number(seconds / 3600) + ':' + tail;
}

const QString &preferred(const QString &sort, const QString &label) {
    return sort.isEmpty() ? label : sort;
}

int discPosition(const Track &track) {
    if (track.discNumber > 0) return track.discNumber;
    return track.trackNumber > 0 ? 1 : 0;
}

int compare(const Track &a, const Track &b, int column, bool descending) {
    auto text = [descending](const QString &left, const QString &right) {
        if (left.isEmpty() != right.isEmpty()) return left.isEmpty() ? 1 : -1;
        return descending ? right.compare(left, Qt::CaseInsensitive) : left.compare(right, Qt::CaseInsensitive);
    };
    auto number = [descending](qint64 left, qint64 right) {
        if (descending) std::swap(left, right);
        return (left > right) - (left < right);
    };
    auto positive = [&](qint64 left, qint64 right) {
        if (left <= 0 || right <= 0) return (left <= 0) - (right <= 0);
        return number(left, right);
    };
    switch (column) {
    case Artist:
        if (int order = text(preferred(a.artistSort, a.artist), preferred(b.artistSort, b.artist))) return order;
        [[fallthrough]];
    case Album:
        if (int order = text(preferred(a.albumSort, a.album), preferred(b.albumSort, b.album))) return order;
        if (int order = text(preferred(a.albumArtistSort, a.albumArtist), preferred(b.albumArtistSort, b.albumArtist))) return order;
        [[fallthrough]];
    case Number:
        if (int order = positive(discPosition(a), discPosition(b))) return order;
        return positive(a.trackNumber, b.trackNumber);
    case Year: return text(a.date, b.date);
    case Genre: return text(a.genre, b.genre);
    case Format: return text(a.codec, b.codec);
    case Length: return positive(a.durationMs, b.durationMs);
    case Size:
        if (a.isCue() || b.isCue()) return a.isCue() - b.isCue();
        return number(a.revision.bytes, b.revision.bytes);
    case Modified: return number(a.revision.modifiedNs, b.revision.modifiedNs);
    default: return text(preferred(a.titleSort, a.title), preferred(b.titleSort, b.title));
    }
}

QStringList tagValues(const QString &text, const QString &separators) {
    if (text.isEmpty()) return {};
    if (separators.isEmpty()) return {text};
    QStringList values;
    QString part;
    auto append = [&] {
        const auto value = part.trimmed();
        if (!value.isEmpty() && value.compare("<unknown>", Qt::CaseInsensitive) != 0 &&
            !values.contains(value, Qt::CaseInsensitive)) values.append(value);
        part.clear();
    };
    for (qsizetype i = 0; i < text.size(); ++i) {
        const auto c = text.at(i);
        if (c == '\\' && i + 1 < text.size() &&
            (text.at(i + 1) == '\\' || separators.contains(text.at(i + 1)))) {
            part += text.at(++i);
        } else if (separators.contains(c)) {
            append();
        } else {
            part += c;
        }
    }
    append();
    return values;
}

QString searchKey(const QString &text) {
    const auto lower = text.toCaseFolded();
    if (std::all_of(lower.cbegin(), lower.cend(), [](QChar c) { return c.unicode() < 128; }))
        return lower;
    const auto decomposed = lower.normalized(QString::NormalizationForm_D);
    QString folded;
    folded.reserve(decomposed.size());
    bool latin = false;
    for (const auto c : decomposed) {
        if (latin && c.combiningClass() != 0) continue;
        latin = c.script() == QChar::Script_Latin;
        folded += c;
    }
    return folded.normalized(QString::NormalizationForm_C);
}

QString songSearchKey(const Track &song, const QString &separators) {
    QStringList fields{song.title, song.artist, song.album, song.albumArtist, song.genre,
                       song.date, song.codec, song.path};
    if (!separators.isEmpty()) {
        for (const auto *tag : {&song.artist, &song.albumArtist, &song.genre})
            if (tag->contains('\\')) fields.append(tagValues(*tag, separators));
    }
    return searchKey(fields.join(QChar::Null));
}

}

class TrackTable final : public QAbstractTableModel {
public:
    explicit TrackTable(QObject *parent) : QAbstractTableModel(parent) {}

    int rowCount(const QModelIndex &parent = {}) const override {
        return parent.isValid() ? 0 : order.size();
    }

    int columnCount(const QModelIndex &parent = {}) const override {
        return parent.isValid() ? 0 : ColumnCount;
    }

    QVariant headerData(int section, Qt::Orientation orientation, int role) const override {
        if (orientation != Qt::Horizontal || role != Qt::DisplayRole) return {};
        switch (section) {
        case Title: return tr("Title");
        case Artist: return tr("Artist");
        case Album: return tr("Album");
        case Number: return tr("Track");
        case Genre: return tr("Genre");
        case Year: return tr("Year");
        case Format: return tr("Format");
        case Length: return tr("Time");
        case Size: return tr("Size");
        case Modified: return tr("Modified");
        default: return {};
        }
    }

    QVariant data(const QModelIndex &index, int role) const override {
        if (!index.isValid()) return {};
        const Track &song = at(index.row());
        if (role == Qt::ToolTipRole) return song.path;
        if (role == Qt::TextAlignmentRole && index.column() == Length)
            return int(Qt::AlignRight | Qt::AlignVCenter);
        if (role != Qt::DisplayRole) return {};
        switch (index.column()) {
        case Title: return song.title;
        case Artist: return song.artist;
        case Album: return song.album;
        case Number:
            if (song.trackNumber < 1) return {};
            if (song.discNumber > 1) return QStringLiteral("%1.%2").arg(song.discNumber).arg(song.trackNumber);
            return song.trackNumber;
        case Genre: return song.genre;
        case Year: return song.date.left(4);
        case Format: return song.codec.toUpper();
        case Length: return timeText(song.durationMs);
        case Size: return song.isCue() ? QStringLiteral("—") : QLocale().formattedDataSize(song.revision.bytes);
        case Modified:
            return QDateTime::fromMSecsSinceEpoch(song.revision.modifiedNs / 1'000'000).date().toString(Qt::ISODate);
        default: return {};
        }
    }

    const Track &at(int row) const { return songs.at(order.at(row)); }

    void setSongs(const Tracks &tracks) {
        refresh(true, &tracks);
    }

    void browseBy(int mode) {
        if (mode == category) return;
        beginResetModel();
        category = mode;
        groupKey.clear();
        buildGroups();
        filterRows();
        endResetModel();
    }

    const QHash<QString, Group> &groups() const { return grouped; }
    QString activeGroup() const { return groupKey; }

    const QString &tagSeparators() const { return separators; }

    void setTagSeparators(const QString &value) {
        if (separators == value) return;
        beginResetModel();
        separators = value;
        searchCache.clear();
        buildGroups();
        filterRows();
        endResetModel();
    }

    void selectGroup(const QString &key) {
        if (key == groupKey) return;
        beginResetModel();
        groupKey = key;
        filterRows();
        endResetModel();
    }

    void setQuery(const QString &text) {
        const auto query = searchKey(text.simplified());
        const auto next = query.split(' ', Qt::SkipEmptyParts);
        if (next == terms) return;
        const bool narrowing = !terms.isEmpty() && query.startsWith(terms.join(' '));
        beginResetModel();
        terms = next;
        if (narrowing) {
            order.removeIf([this](int index) { return !matches(index); });
            total = 0;
            for (int index : std::as_const(order)) total += songs.at(index).durationMs;
        } else {
            if (terms.isEmpty()) searchCache.clear();
            filterRows();
        }
        endResetModel();
    }

    void filter(const QString &root, const QStringList &members, bool playlist) {
        if (folder == root && ordered == playlist && entries == members) return;
        folder = root;
        entries = members;
        ordered = playlist;
        refresh(true);
    }

    void sort(int section, Qt::SortOrder direction) override {
        if (column == section && descending == (direction == Qt::DescendingOrder)) return;
        column = section;
        descending = direction == Qt::DescendingOrder;
        refresh();
    }

    bool hasSongs() const { return !songs.isEmpty(); }
    qint64 duration() const { return total; }

private:
    void buildGroups() {
        grouped.clear();
        if (category == Songs) return;
        auto add = [this](int index, const QString &key, const QString &label) -> Group & {
            auto &group = grouped[key];
            group.label = label;
            group.songs.insert(index);
            ++group.count;
            return group;
        };
        for (int index : std::as_const(sorted)) {
            const auto &song = songs.at(index);
            if (category == Folders) {
                QString path = QFileInfo(song.path).absolutePath();
                while (true) {
                    add(index, path, path);
                    if (path == song.root || !path.startsWith(song.root) || song.root.isEmpty() || path == "/") break;
                    path = QFileInfo(path).absolutePath();
                }
            } else if (category == Albums) {
                const auto &artist = song.isCue() ? song.albumArtist : preferred(song.albumArtist, song.artist);
                const auto location = song.isCue() ? song.cuePath : QFileInfo(song.path).absolutePath();
                auto label = song.album.isEmpty() ? tr("Unknown album") : song.album;
                if (!artist.isEmpty()) label += " — " + artist;
                auto key = song.album.toCaseFolded() + QChar::Null;
                if (!song.isCue()) key += artist.toCaseFolded();
                key += QChar::Null + location;
                add(index, key, label).location = location;
            } else {
                const auto &tag = category == Genres ? song.genre
                    : category == AlbumArtists ? preferred(song.albumArtist, song.artist) : song.artist;
                auto values = tagValues(tag, separators);
                if (values.isEmpty()) values.append(category == Genres ? tr("Unknown genre") : tr("Unknown artist"));
                for (const auto &value : std::as_const(values)) add(index, value.toCaseFolded(), value);
            }
        }
        if (!grouped.contains(groupKey)) groupKey.clear();
    }

    void refresh(bool regroup = false, const Tracks *replacement = nullptr) {
        beginResetModel();
        if (replacement) {
            songs = *replacement;
            paths.clear();
            searchCache.clear();
        }
        sorted.clear();
        if (ordered) {
            if (paths.isEmpty()) {
                for (int i = 0; i < songs.size(); ++i)
                    if (!songs.at(i).isCue()) paths.insert(songs.at(i).path, i);
            }
            for (const auto &path : std::as_const(entries)) {
                const int i = paths.value(path, -1);
                if (i >= 0) sorted.append(i);
            }
        } else {
            const auto prefix = folder.endsWith('/') ? folder : folder + '/';
            for (int i = 0; i < songs.size(); ++i) {
                const auto &song = songs.at(i);
                if (folder.isEmpty() || song.root == folder || song.path.startsWith(prefix)) sorted.append(i);
            }
        }
        if (regroup) buildGroups();
        if (column >= 0) {
            std::stable_sort(sorted.begin(), sorted.end(), [this](int left, int right) {
                const auto &a = songs.at(left);
                const auto &b = songs.at(right);
                int result = compare(a, b, column, descending);
                if (!result && column != Title && column != Number)
                    result = compare(a, b, Title, descending);
                return result < 0;
            });
        }
        filterRows();
        endResetModel();
    }

    bool matches(int index) {
        QString fresh;
        const auto *key = searchCache.object(index);
        if (!key) {
            fresh = songSearchKey(songs.at(index), separators);
            const qsizetype cost = sizeof(QString) + fresh.capacity() * sizeof(QChar);
            if (cost <= searchCache.maxCost() - searchCache.totalCost())
                searchCache.insert(index, new QString(fresh), cost);
            key = &fresh;
        }
        return std::all_of(terms.cbegin(), terms.cend(), [key](const QString &term) {
            return key->contains(term);
        });
    }

    void filterRows() {
        total = 0;
        order.clear();
        const auto active = grouped.constFind(groupKey);
        for (int i : std::as_const(sorted)) {
            if (active != grouped.cend() && !active->songs.contains(i)) continue;
            const auto &song = songs.at(i);
            if (!terms.isEmpty() && !matches(i)) continue;
            order.append(i);
            total += song.durationMs;
        }
    }

    Tracks songs;
    int category = Songs;
    QHash<QString, Group> grouped;
    QString groupKey;
    QList<int> sorted;
    QList<int> order;
    QHash<QString, int> paths;
    QCache<int, QString> searchCache{16 * 1024 * 1024};
    QStringList terms;
    QString separators;
    QString folder;
    QStringList entries;
    qint64 total = 0;
    bool ordered = false;
    int column = Title;
    bool descending = false;
};

namespace {

QList<int> selectedSongRows(const QItemSelectionModel *selection) {
    QList<int> rows;
    const auto ranges = selection->selection();
    for (const auto &range : ranges) {
        if (range.left() != Title) continue;
        for (int row = range.top(); row <= range.bottom(); ++row) rows.append(row);
    }
    std::sort(rows.begin(), rows.end());
    return rows;
}

class SelectionKeeper final : public QObject {
public:
    SelectionKeeper(TrackTable *model, QItemSelectionModel *selection) : QObject(selection) {
        connect(model, &QAbstractItemModel::modelAboutToBeReset, this, [=, this] {
            if (!selection->hasSelection()) return;
            const auto rows = selectedSongRows(selection);
            if (rows.isEmpty()) return;
            for (int row : rows) occurrences.insert(identity(model->at(row)), 0);
            auto next = rows.cbegin();
            const auto current = selection->currentIndex().row();
            for (int row = 0; row < model->rowCount() && next != rows.cend(); ++row) {
                const auto &song = model->at(row);
                auto entry = occurrences.find(identity(song));
                if (entry == occurrences.end()) continue;
                const int occurrence = entry.value()++;
                if (*next != row) continue;
                saved.insert({entry.key(), occurrence}, {song.revision, song.cueRevision, row == current});
                ++next;
            }
        });
        connect(model, &QAbstractItemModel::modelReset, this, [=, this] {
            if (saved.isEmpty()) return;
            QItemSelection restored;
            QModelIndex current;
            for (auto &seen : occurrences) seen = 0;
            int start = -1;
            int row = 0;
            auto remaining = saved.size();
            for (; row < model->rowCount() && remaining > 0; ++row) {
                const auto &song = model->at(row);
                auto entry = occurrences.find(identity(song));
                if (entry != occurrences.end()) {
                    const auto match = saved.constFind({entry.key(), entry.value()++});
                    if (match != saved.cend() && match->revision == song.revision &&
                        match->cueRevision == song.cueRevision) {
                        --remaining;
                        if (start < 0) start = row;
                        if (!current.isValid() || match->current) current = model->index(row, Title);
                        continue;
                    }
                }
                if (start >= 0) restored.select(model->index(start, Title), model->index(row - 1, ColumnCount - 1));
                start = -1;
            }
            if (start >= 0) restored.select(model->index(start, Title), model->index(row - 1, ColumnCount - 1));
            saved.clear();
            occurrences.clear();
            selection->select(restored, QItemSelectionModel::ClearAndSelect);
            if (current.isValid()) selection->setCurrentIndex(current, QItemSelectionModel::NoUpdate);
        });
    }

private:
    static QString identity(const Track &song) {
        if (!song.isCue()) return song.path;
        return song.path + QChar::Null + song.cuePath + QChar::Null + QString::number(song.cueStartUs)
               + QChar::Null + QString::number(song.cueEndUs);
    }
    struct SavedRow {
        FileRevision revision;
        std::optional<FileRevision> cueRevision;
        bool current;
    };
    QHash<QString, int> occurrences;
    QHash<QPair<QString, int>, SavedRow> saved;
};

}

constexpr int tileArt = 146;

class Covers final : public QObject {
public:
    explicit Covers(QWidget *parent) : QObject(parent) {
        connect(&decoder, &QFutureWatcher<QImage>::finished, this, [this] {
            if (!waiting.isEmpty()) {
                const auto image = decoder.result();
                images.insert(key, new QImage(image), std::max<qsizetype>(image.sizeInBytes(), 1024));
                for (const auto &index : std::as_const(waiting)) {
                    if (!index.isValid()) continue;
                    for (auto *view : std::as_const(views)) {
                        if (view->isVisible())
                            view->viewport()->update(view->visualRect(index));
                    }
                }
                waiting.clear();
            }
            key.clear();
            next();
        });
    }

    void clear() {
        discarded = true;
        images.clear();
        pending.clear();
        waiting.clear();
        for (auto view : views) view->viewport()->update();
    }

    QImage image(const Track &track, const QModelIndex &index) {
        if (!enabled || (track.coverPath.isEmpty() && !track.embeddedArt)) return {};
        const QString &source = track.embeddedArt ? track.path : track.coverPath;
        if (const auto *image = images.object(source)) return *image;
        if (source == key && !discarded) {
            waiting.insert(index);
        } else {
            pending[source].insert(index);
            next();
        }
        return {};
    }

    bool enabled = true;
    QList<QAbstractItemView *> views;

private:
    void next() {
        if (!key.isEmpty()) return;
        while (!pending.isEmpty()) {
            auto it = pending.begin();
            auto requests = it.value();
            const auto source = it.key();
            pending.erase(it);
            requests.removeIf([this](const QPersistentModelIndex &index) {
                if (!index.isValid()) return true;
                for (auto *view : std::as_const(views)) {
                    if (view->isVisible() && view->viewport()->rect().intersects(view->visualRect(index)))
                        return false;
                }
                return true;
            });
            if (requests.isEmpty()) continue;
            waiting = requests;
            const auto loading = *waiting.constBegin();
            discarded = false;
            key = source;
            const auto *model = static_cast<const TrackTable *>(loading.model());
            decoder.setFuture(QtConcurrent::run([track = model->at(loading.row())] {
                return readArtwork(track, tileArt * 2);
            }));
            break;
        }
    }

    QCache<QString, QImage> images{16 * 1024 * 1024};
    QHash<QString, QSet<QPersistentModelIndex>> pending;
    QSet<QPersistentModelIndex> waiting;
    QString key;
    bool discarded = false;
    QFutureWatcher<QImage> decoder;
};

namespace {
constexpr int minimumTileWidth = tileArt + 24;

class SongGrid final : public QListView {
protected:
    void resizeEvent(QResizeEvent *event) override {
        QListView::resizeEvent(event);
        const int columns = std::max(1, viewport()->width() / minimumTileWidth);
        const int cellWidth = std::max(1, viewport()->rect().right() / columns);
        if (cellWidth != gridSize().width())
            setGridSize({cellWidth, gridSize().height()});
    }
};

class SongDelegate final : public QStyledItemDelegate {
public:
    SongDelegate(QAbstractItemView *view, Covers *covers, bool tile)
        : QStyledItemDelegate(view), view(view), covers(covers), tile(tile) {}

    QSize sizeHint(const QStyleOptionViewItem &option, const QModelIndex &index) const override {
        if (tile) return static_cast<QListView *>(view)->gridSize();
        return QStyledItemDelegate::sizeHint(option, index);
    }

    void paint(QPainter *painter, const QStyleOptionViewItem &option, const QModelIndex &index) const override {
        const auto &song = static_cast<const TrackTable *>(index.model())->at(index.row());
        auto style = option;
        initStyleOption(&style, index);
        style.text.clear();
        view->style()->drawControl(QStyle::CE_ItemViewItem, &style, painter, view);
        painter->save();
        painter->setClipRect(style.rect, Qt::IntersectClip);
        const bool selected = style.state.testFlag(QStyle::State_Selected);
        const auto color = style.palette.color(selected ? QPalette::HighlightedText : QPalette::Text);
        const auto area = style.rect.adjusted(8, 6, -8, -6);
        const auto side = tile ? tileArt : area.height();
        const QRect cover(tile ? area.center().x() - side / 2 : area.left(), area.top(), side, side);
        painter->setRenderHint(QPainter::Antialiasing);
        painter->save();
        QPainterPath clip;
        clip.addRoundedRect(cover, tile ? 10 : 5, tile ? 10 : 5);
        painter->setClipPath(clip, Qt::IntersectClip);
        const auto image = covers->image(song, index);
        if (!image.isNull()) {
            const auto edge = std::min(image.width(), image.height());
            painter->setRenderHint(QPainter::SmoothPixmapTransform);
            painter->drawImage(cover, image, QRect((image.width() - edge) / 2, (image.height() - edge) / 2, edge, edge));
        } else {
            const auto &label = song.album.isEmpty() ? song.title : song.album;
            const auto hue = int(qHash(label, 0) % 360);
            QLinearGradient colors(cover.topLeft(), cover.bottomRight());
            colors.setColorAt(0, QColor::fromHsl(hue, 110, 110));
            colors.setColorAt(1, QColor::fromHsl((hue + 32) % 360, 96, 56));
            painter->fillRect(cover, colors);
            QFont initial = option.font;
            initial.setPixelSize(side / 2);
            initial.setWeight(QFont::DemiBold);
            painter->setFont(initial);
            painter->setPen(Qt::white);
            painter->drawText(cover, Qt::AlignCenter, label.left(1).toUpper());
        }
        painter->restore();
        const bool showArtist = tile || static_cast<QTableView *>(view)->isColumnHidden(Artist);
        QRect title = tile ? QRect(area.left(), cover.bottom() + 6, area.width(), area.height() - side - 6)
                           : area.adjusted(side + 12, 0, 0, 0);
        QFont text = option.font;
        text.setWeight(QFont::DemiBold);
        painter->setFont(text);
        painter->setPen(color);
        if (showArtist) title.setHeight(title.height() / 2);
        const auto alignment = tile ? Qt::AlignCenter : Qt::AlignVCenter | Qt::AlignLeft;
        painter->drawText(title, alignment,
                          painter->fontMetrics().elidedText(song.title, Qt::ElideRight, title.width()));
        if (showArtist) {
            auto muted = color;
            muted.setAlphaF(0.75);
            painter->setFont(option.font);
            painter->setPen(muted);
            painter->drawText(title.translated(0, title.height()), alignment,
                              option.fontMetrics.elidedText(song.artist, Qt::ElideRight, title.width()));
        }
        painter->restore();
    }

private:
    QAbstractItemView *view;
    Covers *covers;
    bool tile;
};

}
LibraryWidget::LibraryWidget(QWidget *parent) : QWidget(parent) {
    setObjectName("localLibrary");
    setStyleSheet(R"(
        QToolButton { background: palette(button); border: 1px solid transparent;
                      border-radius: 13px; padding: 4px 7px; }
        QToolButton:hover { background: palette(light); }
        QToolButton:focus, QToolButton:checked { border-color: palette(highlight); }
        QToolButton#playMusic:enabled { background: palette(highlight); color: palette(highlighted-text);
                                         padding: 4px 9px; font-weight: 600; }
        QToolButton#playMusic:hover, QToolButton#playMusic:focus { border-color: palette(text); }
        QHeaderView::section { background: palette(window); border: none;
                               padding: 6px 3px; font-weight: 600; }
        QTableView#musicTable, QListView#musicGrid { background: palette(window); }
    )");
    auto *layout = new QVBoxLayout(this);
    layout->setContentsMargins(12, 8, 12, 8);
    layout->setSpacing(8);
    auto *header = new QVBoxLayout;
    header->setSpacing(2);
    auto *heading = new QHBoxLayout;
    auto *title = new QLabel(tr("Local music"));
    title->setObjectName("title");
    heading->addWidget(title);
    heading->addStretch();

    auto button = [this](const QString &name, const QString &label, const QString &icon, QStyle::StandardPixmap fallback) {
        auto *tool = new QToolButton(this);
        tool->setObjectName(name);
        tool->setText(label);
        tool->setToolTip(label);
        tool->setAccessibleName(label);
        tool->setToolButtonStyle(Qt::ToolButtonTextBesideIcon);
        tool->setIcon(QIcon::fromTheme(icon, style()->standardIcon(fallback)));
        tool->setMinimumSize(32, 32);
        return tool;
    };
    refresh = button("refreshLibrary", tr("Refresh"), "view-refresh", QStyle::SP_BrowserReload);
    foldersButton = button("musicFolders", tr("Folders"), "folder-music", QStyle::SP_DirIcon);
    foldersMenu = new QMenu(foldersButton);
    removeFoldersMenu = new QMenu(tr("Remove folder"), foldersMenu);
    foldersButton->setMenu(foldersMenu);
    foldersButton->setPopupMode(QToolButton::InstantPopup);
    watch = new QAction(tr("Monitor folders for changes"), this);
    watch->setCheckable(true);
    artwork = new QAction(tr("Show cover art"), this);
    artwork->setObjectName("showMusicArtwork");
    artwork->setCheckable(true);
    artwork->setChecked(true);
    hideExplicit = new QAction(tr("Hide explicit songs in this profile"), this);
    hideExplicit->setObjectName("hideExplicit");
    hideExplicit->setCheckable(true);
    connect(hideExplicit, &QAction::triggered, this, &LibraryWidget::hideExplicitRequested);
    connect(watch, &QAction::triggered, this, &LibraryWidget::automaticScanRequested);
    connect(artwork, &QAction::triggered, this, &LibraryWidget::setArtworkEnabledRequested);
    connect(QApplication::clipboard(), &QClipboard::dataChanged, this, [this] { ++copyEpoch; });
    connect(foldersMenu, &QMenu::aboutToShow, this, &LibraryWidget::folderMenu);
    connect(refresh, &QToolButton::clicked, this, [this] {
        if (scanning) emit cancelRequested();
        else emit refreshRequested(false);
    });
    reportButton = button("scanIssues", tr("Scan issues"), "dialog-warning", QStyle::SP_MessageBoxWarning);
    reportButton->hide();
    connect(reportButton, &QToolButton::clicked, this, [this] { showScanReport(this, report); });
    heading->addWidget(reportButton);
    heading->addWidget(refresh);
    heading->addWidget(foldersButton);
    header->addLayout(heading);
    summary = new QLabel;
    summary->setObjectName("muted");
    summary->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
    header->addWidget(summary);
    layout->addLayout(header);
    notice = new QLabel;
    notice->setObjectName("libraryNotice");
    notice->setWordWrap(true);
    notice->setTextFormat(Qt::PlainText);
    notice->setTextInteractionFlags(Qt::TextSelectableByMouse);
    notice->hide();
    layout->addWidget(notice);

    controls = new QWidget;
    controls->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
    auto *actions = new QVBoxLayout(controls);
    actions->setContentsMargins(0, 0, 0, 0);
    auto *find = new QHBoxLayout;
    search = new QLineEdit;
    search->setObjectName("localMusicSearch");
    search->setAccessibleName(tr("Search local music"));
    search->setToolTip(tr("Press Down to browse results or Enter to play the first match."));
    search->setAccessibleDescription(search->toolTip());
    search->setClearButtonEnabled(true);
    browse = new QComboBox;
    browse->setObjectName("browseMusic");
    browse->setAccessibleName(tr("Browse music by"));
    browse->addItems({tr("Songs"), tr("Albums"), tr("Artists"), tr("Genres"), tr("Subfolders"), tr("Album artists")});
    browse->setMinimumHeight(32);
    browse->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
    browse->setMinimumContentsLength(6);
    scope = new QComboBox;
    scope->setObjectName("musicScope");
    scope->setAccessibleName(tr("Folder or playlist"));
    scope->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
    scope->setMinimumContentsLength(7);
    scope->setMinimumHeight(32);
    scope->addItem(tr("All songs"));
    switchView = button("toggleGrid", tr("Grid view"), "view-grid", QStyle::SP_FileDialogListView);
    switchView->setCheckable(true);
    switchView->setToolButtonStyle(Qt::ToolButtonIconOnly);
    find->addWidget(search, 3);
    find->addWidget(scope, 2);
    find->addWidget(browse, 1);
    find->addWidget(switchView);
    actions->addLayout(find);
    group = new QComboBox;
    group->setObjectName("musicGroup");
    group->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
    group->setAccessibleName(tr("Choose a collection"));
    group->setMinimumHeight(32);
    group->hide();
    actions->addWidget(group);

    auto *toolbar = new QHBoxLayout;
    playButton = button("playMusic", tr("Play all"), "media-playback-start", QStyle::SP_MediaPlay);
    shuffleButton = button("shuffleMusic", tr("Shuffle"), "media-playlist-shuffle", QStyle::SP_MediaSkipForward);
    queueButton = button("queueMusic", tr("Add to queue"), "list-add", QStyle::SP_FileDialogNewFolder);
    toolbar->addWidget(playButton);
    toolbar->addWidget(shuffleButton);
    toolbar->addWidget(queueButton);
    toolbar->addStretch();
    sort = new QComboBox;
    sort->setObjectName("musicSort");
    sort->setAccessibleName(tr("Sort songs by"));
    sort->setMinimumHeight(32);
    sort->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
    sort->setMinimumContentsLength(9);
    sort->addItem(tr("Original order"), -1);
    model = new TrackTable(this);
    for (int i = 0; i < ColumnCount; ++i)
        sort->addItem(model->headerData(i, Qt::Horizontal, Qt::DisplayRole).toString(), i);
    sort->setCurrentIndex(1);
    toolbar->addWidget(sort);
    reverseSort = button("reverseMusicSort", tr("Reverse order"), "view-sort-ascending", QStyle::SP_ArrowUp);
    reverseSort->setToolButtonStyle(Qt::ToolButtonIconOnly);
    toolbar->addWidget(reverseSort);
    auto *more = button("musicActions", tr("More actions"), "application-menu", QStyle::SP_FileDialogDetailedView);
    more->setToolButtonStyle(Qt::ToolButtonIconOnly);
    toolbar->addWidget(more);
    actions->addLayout(toolbar);
    layout->addWidget(controls);

    pages = new QStackedWidget;
    empty = new QWidget;
    auto *welcome = new QVBoxLayout(empty);
    welcome->addStretch();
    emptyTitle = new QLabel;
    emptyTitle->setObjectName("title");
    emptyTitle->setAlignment(Qt::AlignCenter);
    emptyTitle->setWordWrap(true);
    welcome->addWidget(emptyTitle);
    emptyDescription = new QLabel;
    emptyDescription->setObjectName("muted");
    emptyDescription->setAlignment(Qt::AlignCenter);
    emptyDescription->setWordWrap(true);
    welcome->addWidget(emptyDescription);
    auto *add = new QPushButton(tr("Add music folder"));
    add->setObjectName("primary");
    connect(add, &QPushButton::clicked, this, [this] {
        if (model->hasSongs()) {
            search->clear();
            scope->setCurrentIndex(0);
            browse->setCurrentIndex(Songs);
        } else if (hidden > 0) {
            emit restoreRequested();
        } else {
            chooseFolder();
        }
    });
    welcome->addSpacing(8);
    welcome->addWidget(add, 0, Qt::AlignHCenter);
    welcome->addStretch();
    pages->addWidget(empty);

    table = new QTableView;
    table->setObjectName("musicTable");
    table->setModel(model);
    table->setSelectionBehavior(QAbstractItemView::SelectRows);
    table->setShowGrid(false);
    table->setWordWrap(false);
    table->verticalHeader()->hide();
    const int rowHeight = std::max(56, fontMetrics().height() * 2 + 14);
    table->verticalHeader()->setDefaultSectionSize(rowHeight);
    table->horizontalHeader()->setDefaultAlignment(Qt::AlignLeft | Qt::AlignVCenter);
    table->horizontalHeader()->setSectionResizeMode(Title, QHeaderView::Stretch);
    table->horizontalHeader()->setSortIndicator(Title, Qt::AscendingOrder);
    table->setSortingEnabled(true);
    table->setColumnWidth(Length, 82);
    table->setColumnWidth(Size, 106);
    table->setColumnWidth(Modified, 130);
    table->setColumnWidth(Number, 80);
    table->setColumnWidth(Year, 78);
    table->setColumnWidth(Format, 100);
    table->setColumnWidth(Genre, 130);
    pages->addWidget(table);

    grid = new SongGrid;
    grid->setObjectName("musicGrid");
    grid->setSpacing(0);
    grid->setViewMode(QListView::IconMode);
    grid->setMovement(QListView::Static);
    grid->setResizeMode(QListView::Adjust);
    grid->setUniformItemSizes(true);
    grid->setGridSize({minimumTileWidth, tileArt + fontMetrics().height() * 2 + 24});
    grid->setModel(model);
    grid->setSelectionModel(table->selectionModel());
    new SelectionKeeper(model, table->selectionModel());
    pages->addWidget(grid);
    layout->addWidget(pages, 1);
    covers = new Covers(this);
    covers->views = {table, grid};
    table->setItemDelegateForColumn(Title, new SongDelegate(table, covers, false));
    grid->setItemDelegate(new SongDelegate(grid, covers, true));
    connect(artwork, &QAction::toggled, this, [this](bool enabled) {
        covers->enabled = enabled;
        covers->clear();
    });
    connect(model, &QAbstractItemModel::modelReset, this, [this] { updateSummary(); });
    connect(table->selectionModel(), &QItemSelectionModel::selectionChanged, this, [this] { updateSummary(); });
    connect(search, &QLineEdit::textChanged, model, &TrackTable::setQuery);
    connect(search, &QLineEdit::returnPressed, this, [this] { play(0); });
    auto *focusResults = new QShortcut(QKeySequence(Qt::Key_Down), search);
    focusResults->setContext(Qt::WidgetShortcut);
    connect(focusResults, &QShortcut::activated, this, [this] {
        auto *view = qobject_cast<QAbstractItemView *>(pages->currentWidget());
        if (!view || !model->rowCount()) return;
        const auto first = model->index(0, Title);
        const auto flags = QItemSelectionModel::ClearAndSelect | QItemSelectionModel::Rows;
        view->selectionModel()->setCurrentIndex(first, flags);
        view->setFocus(Qt::ShortcutFocusReason);
        view->scrollTo(first);
    });
    connect(scope, &QComboBox::currentIndexChanged, this, &LibraryWidget::applyScope);
    connect(browse, &QComboBox::currentIndexChanged, this, [this](int category) {
        model->browseBy(category);
        rebuildGroups();
    });
    connect(group, &QComboBox::currentIndexChanged, this, [this] {
        model->selectGroup(group->currentData().toString());
        applySortScope();
        group->setToolTip(group->currentText());
    });
    connect(reverseSort, &QToolButton::clicked, this, [this] {
        const auto direction = table->horizontalHeader()->sortIndicatorOrder();
        table->sortByColumn(sort->currentData().toInt(),
                            direction == Qt::AscendingOrder ? Qt::DescendingOrder : Qt::AscendingOrder);
    });
    connect(sort, &QComboBox::currentIndexChanged, this, [this] {
        table->sortByColumn(sort->currentData().toInt(), Qt::AscendingOrder);
    });
    connect(table->horizontalHeader(), &QHeaderView::sortIndicatorChanged, this, [this](int column, Qt::SortOrder order) {
        QSignalBlocker blocker(sort);
        sort->setCurrentIndex(column + 1);
        reverseSort->setEnabled(column >= 0);
        reverseSort->setIcon(style()->standardIcon(order == Qt::AscendingOrder ? QStyle::SP_ArrowUp : QStyle::SP_ArrowDown));
        if (changingSort || sortScope != SortScope::Library) return;
        sortColumn = column;
        sortDirection = order;
        emit sortingChanged(column, order);
    });
    connect(switchView, &QToolButton::toggled, this, [this](bool tiles) {
        const auto label = tiles ? tr("List view") : tr("Grid view");
        switchView->setToolTip(label);
        switchView->setAccessibleName(label);
        switchView->setIcon(tiles ? QIcon::fromTheme("view-list-details", style()->standardIcon(QStyle::SP_FileDialogDetailedView))
                                  : QIcon::fromTheme("view-grid", style()->standardIcon(QStyle::SP_FileDialogListView)));
        if (tiles) {
            auto *selection = grid->selectionModel();
            const auto current = selection->currentIndex();
            if (current.column() != Title && selection->isSelected(current))
                selection->setCurrentIndex(current.siblingAtColumn(Title), QItemSelectionModel::NoUpdate);
        }
        updateSummary();
        updateLayout();
    });
    for (auto *view : covers->views) {
        view->setSelectionMode(QAbstractItemView::ExtendedSelection);
        view->setVerticalScrollMode(QAbstractItemView::ScrollPerPixel);
        view->setFrameShape(QFrame::NoFrame);
        view->setContextMenuPolicy(Qt::CustomContextMenu);
        view->setAccessibleName(tr("Local songs"));
        connect(view, &QAbstractItemView::activated, this, [this](const QModelIndex &index) { play(index.row()); });
        connect(view, &QAbstractItemView::customContextMenuRequested, this, [this, view](const QPoint &point) {
            const auto index = view->indexAt(point);
            if (index.isValid()) showActions(index.row(), view->viewport()->mapToGlobal(point));
        });
        auto *details = new QShortcut(QKeySequence("Ctrl+I"), view);
        details->setContext(Qt::WidgetShortcut);
        connect(details, &QShortcut::activated, this, [this, view] {
            if (view->currentIndex().isValid()) emit infoRequested(model->at(view->currentIndex().row()));
        });
        auto *copy = new QShortcut(QKeySequence::Copy, view);
        copy->setContext(Qt::WidgetShortcut);
        connect(copy, &QShortcut::activated, this, &LibraryWidget::copyFiles);
    }
    connect(playButton, &QToolButton::clicked, this, [this] { play(-1); });
    connect(shuffleButton, &QToolButton::clicked, this, [this] { play(-1, true); });
    connect(queueButton, &QToolButton::clicked, this, [this] { emit queueRequested(selectedOrAll()); });
    connect(more, &QToolButton::clicked, this, [this, more] {
        int row = table->currentIndex().row();
        if (!table->selectionModel()->isSelected(model->index(row, Title)))
            row = selectedSongRows(table->selectionModel()).value(0, -1);
        showActions(row, more->mapToGlobal(more->rect().bottomLeft()));
    });
    auto *focusSearch = new QShortcut(QKeySequence::Find, this);
    connect(focusSearch, &QShortcut::activated, this, [this] {
        search->setFocus();
        search->selectAll();
    });
    auto *rescan = new QShortcut(QKeySequence("Ctrl+R"), this);
    rescan->setContext(Qt::WidgetWithChildrenShortcut);
    connect(rescan, &QShortcut::activated, this, &LibraryWidget::refreshLibrary);
    updateSummary();
}

void LibraryWidget::refreshLibrary() {
    if (!scanning && !folders.isEmpty()) emit refreshRequested(false);
}

void LibraryWidget::resetProfileView() {
    foldersMenu->close();
    for (auto *box : {scope, browse, group, sort}) box->hidePopup();
    for (auto *menu : findChildren<QMenu *>(QString(), Qt::FindDirectChildrenOnly)) menu->close();
    for (auto *dialog : findChildren<QDialog *>(QString(), Qt::FindDirectChildrenOnly)) dialog->reject();
    table->selectionModel()->clear();
    hidden = repairs = 0;
    hideExplicit->setChecked(false);
    showError({});
    setTracks({});
    setTagSeparators({});
    search->setText({});
    browse->setCurrentIndex(Songs);
    scope->setCurrentIndex(0);
    setPlaylists({});
    setSorting(Title, Qt::AscendingOrder);
    updateSummary();
}

void LibraryWidget::setTracks(const Tracks &tracks) {
    ++copyEpoch;
    covers->clear();
    model->setSongs(tracks);
    rebuildGroups();
}

void LibraryWidget::setTagSeparators(const QString &separators) {
    QString selected;
    for (const auto c : tagSeparatorOptions) {
        if (separators.contains(c)) selected += c;
    }
    if (selected == model->tagSeparators()) return;
    model->setTagSeparators(selected);
    rebuildGroups();
}

void LibraryWidget::setFolders(const QStringList &roots) {
    if (folders == roots) return;
    ++copyEpoch;
    folders = roots;
    rebuildScopes();
}

void LibraryWidget::setPlaylists(const QList<Playlist> &lists) {
    if (lists.isEmpty() && playlists.isEmpty()) return;
    playlists = lists;
    rebuildScopes();
}

void LibraryWidget::rebuildScopes() {
    const auto current = scope->currentData();
    QSignalBlocker block(scope);
    scope->clear();
    scope->addItem(tr("All songs"));
    for (const auto &folder : std::as_const(folders)) {
        auto label = QFileInfo(folder).fileName();
        if (label.isEmpty()) label = folder;
        scope->addItem(style()->standardIcon(QStyle::SP_DirIcon), label, folder);
        scope->setItemData(scope->count() - 1, folder, Qt::ToolTipRole);
    }
    for (const auto &list : std::as_const(playlists)) {
        scope->addItem(style()->standardIcon(QStyle::SP_FileIcon), list.name, list.path);
        scope->setItemData(scope->count() - 1, list.path, Qt::ToolTipRole);
    }
    scope->setCurrentIndex(current.isValid() ? std::max(0, scope->findData(current)) : 0);
    applyScope();
}

void LibraryWidget::applyScope() {
    const auto index = scope->currentIndex();
    const bool playlist = index > folders.size();
    if (playlist) model->filter({}, playlists.at(index - folders.size() - 1).members, true);
    else model->filter(scope->currentData().toString(), {}, false);
    rebuildGroups();
}

void LibraryWidget::applySortScope() {
    auto next = SortScope::Library;
    if (scope->currentIndex() > folders.size()) next = SortScope::Playlist;
    else if (browse->currentIndex() == Albums && !model->activeGroup().isEmpty()) next = SortScope::Album;
    if (next == sortScope) return;
    sortScope = next;
    QScopedValueRollback guard(changingSort, true);
    switch (sortScope) {
    case SortScope::Library: table->sortByColumn(sortColumn, sortDirection); break;
    case SortScope::Album: table->sortByColumn(Number, Qt::AscendingOrder); break;
    case SortScope::Playlist: table->sortByColumn(-1, Qt::AscendingOrder); break;
    }
}

void LibraryWidget::rebuildGroups() {
    applySortScope();
    QSignalBlocker block(group);
    group->clear();
    group->setVisible(browse->currentIndex() != Songs);
    if (browse->currentIndex() == Songs) return;
    const auto &groups = model->groups();
    auto keys = groups.keys();
    keys.sort(Qt::CaseInsensitive);
    group->addItem(tr("All %1 (%2)").arg(browse->currentText().toLower()).arg(groups.size()));
    const auto active = model->activeGroup();
    QHash<QString, int> albumLabels;
    if (browse->currentIndex() == Albums) {
        for (const auto &entry : groups) ++albumLabels[entry.label.toCaseFolded()];
    }
    for (const auto &key : std::as_const(keys)) {
        const auto &entry = *groups.constFind(key);
        auto label = entry.label;
        if (!entry.location.isEmpty() && albumLabels.value(label.toCaseFolded()) > 1)
            label += " · " + entry.location;
        group->addItem(tr("%1 · %2").arg(label).arg(entry.count), key);
        if (key == active) group->setCurrentIndex(group->count() - 1);
    }
    group->setToolTip(group->currentText());
}

QPair<int, Qt::SortOrder> LibraryWidget::sorting() const {
    return {sortColumn, sortDirection};
}

void LibraryWidget::setSorting(int column, Qt::SortOrder direction) {
    if (column < -1 || column >= ColumnCount ||
        (direction != Qt::AscendingOrder && direction != Qt::DescendingOrder)) return;
    QScopedValueRollback guard(changingSort, true);
    sortColumn = column;
    sortDirection = direction;
    if (sortScope == SortScope::Library) table->sortByColumn(column, direction);
}

void LibraryWidget::setScanReport(const ScanReport &value) {
    report = value;
    reportButton->setVisible(report.invalid > 0 || !report.unavailableFolders.isEmpty());
}

void LibraryWidget::setHiddenCount(int count) {
    hidden = count;
    updateSummary();
}

void LibraryWidget::setHideExplicit(bool hide) {
    hideExplicit->setChecked(hide);
    updateSummary();
}

void LibraryWidget::setScanning(bool value) {
    scanning = value;
    scanned = 0;
    if (scanning) showError({});
    refresh->setIcon(style()->standardIcon(scanning ? QStyle::SP_BrowserStop : QStyle::SP_BrowserReload));
    refresh->setText(scanning ? tr("Cancel scan") : tr("Refresh"));
    refresh->setAccessibleName(refresh->text());
    refresh->setToolTip(refresh->text());
    updateSummary();
}

void LibraryWidget::setProgress(int count) {
    scanned = count;
    updateSummary();
}

void LibraryWidget::setRepairCount(int count) {
    repairs = count;
    updateSummary();
}

void LibraryWidget::setAutomaticScan(bool enabled) { watch->setChecked(enabled); }
void LibraryWidget::setArtworkEnabled(bool enabled) { artwork->setChecked(enabled); }

void LibraryWidget::showError(const QString &message) {
    notice->setText(message);
    notice->setVisible(!message.isEmpty());
}

void LibraryWidget::updateSummary() {
    const int count = model->rowCount();
    int selected = 0;
    const auto selection = table->selectionModel()->selection();
    for (const auto &range : selection)
        if (range.left() == Title) selected += range.height();
    QStringList labels;
    labels << (count == 1 ? tr("1 song") : tr("%1 songs").arg(locale().toString(count)));
    const auto minutes = model->duration() / 60000;
    if (minutes >= 60) labels << tr("%1 h %2 min").arg(minutes / 60).arg(minutes % 60);
    else if (minutes > 0) labels << tr("%1 min").arg(minutes);
    if (selected) labels << tr("%1 selected").arg(selected);
    if (hidden > 0) labels << tr("%1 hidden").arg(hidden);
    if (scanning) labels << tr("Scanning %1 files…").arg(locale().toString(scanned));
    else if (repairs > 0) labels << tr("%1 moved files").arg(repairs);
    summary->setText(labels.join(QStringLiteral("   ·   ")));
    summary->setToolTip(summary->text());
    refresh->setEnabled(scanning || !folders.isEmpty());
    playButton->setText(selected ? tr("Play selection") : tr("Play all"));
    playButton->setToolTip(playButton->text());
    playButton->setAccessibleName(playButton->text());
    for (auto *button : {playButton, shuffleButton, queueButton}) button->setEnabled(count > 0);
    controls->setVisible(model->hasSongs() || !playlists.isEmpty() || !search->text().isEmpty());
    if (count > 0) {
        if (switchView->isChecked()) pages->setCurrentWidget(grid);
        else pages->setCurrentWidget(table);
        return;
    }
    pages->setCurrentWidget(empty);
    auto *action = empty->findChild<QPushButton *>();
    action->setVisible(!scanning);
    action->setText(model->hasSongs() ? tr("Clear filters") :
                    hidden > 0 ? tr("Review hidden music…") : tr("Add music folder"));
    if (scanning) {
        emptyTitle->setText(tr("Finding your music…"));
        emptyDescription->setText(tr("You can keep using Videre while it scans."));
    } else if (model->hasSongs()) {
        emptyTitle->setText(tr("No matching songs"));
        emptyDescription->setText(tr("Try another search or choose a different folder or playlist."));
    } else if (hidden > 0 || (!folders.isEmpty() && hideExplicit->isChecked())) {
        emptyTitle->setText(tr("No visible music"));
        emptyDescription->setText(hideExplicit->isChecked() ? tr("Explicit songs are hidden. You can change this in the Folders menu.")
                                                           : tr("Review hidden songs and folders in this profile."));
    } else if (folders.isEmpty()) {
        emptyTitle->setText(tr("Your music, on this computer"));
        emptyDescription->setText(tr("Choose a folder to listen offline. Added folders are available to all profiles on this device."));
    } else {
        emptyTitle->setText(tr("No music found"));
        emptyDescription->setText(tr("Check the selected folders or add another one."));
    }
}

void LibraryWidget::resizeEvent(QResizeEvent *event) {
    QWidget::resizeEvent(event);
    updateLayout();
}

void LibraryWidget::updateLayout() {
    const int space = contentsRect().marginsRemoved(layout()->contentsMargins()).width();
    search->setPlaceholderText(space < 530 ? tr("Search songs") : tr("Search songs, artists or albums"));
    for (auto *button : {playButton, shuffleButton, queueButton, refresh, foldersButton, reportButton})
        button->setToolButtonStyle(space < 680 ? Qt::ToolButtonIconOnly : Qt::ToolButtonTextBesideIcon);
    scope->setMinimumContentsLength(space < 520 ? 4 : 7);
    browse->setMinimumContentsLength(space < 520 ? 4 : 8);
    sort->setMinimumContentsLength(space < 440 ? 5 : 9);
    table->setColumnHidden(Artist, space < 545);
    table->setColumnHidden(Album, space < 740);
    table->setColumnHidden(Number, space < 840);
    table->setColumnHidden(Year, space < 930);
    table->setColumnHidden(Genre, space < 1100);
    table->setColumnHidden(Format, space < 1230);
    table->setColumnHidden(Size, space < 1370);
    table->setColumnHidden(Modified, space < 1550);
    table->setColumnWidth(Album, std::clamp(space / 5, 170, 320));
    table->setColumnWidth(Artist, std::clamp(space / 5, 150, 280));
    const bool needSort = switchView->isChecked() || space < 1550;
    sort->setVisible(needSort);
    reverseSort->setVisible(needSort);
}

void LibraryWidget::chooseFolder() {
    const auto root = QFileDialog::getExistingDirectory(this, tr("Add music folder for all profiles on this device"));
    if (!root.isEmpty()) emit addFolderRequested(root);
}

void LibraryWidget::folderMenu() {
    foldersMenu->clear();
    removeFoldersMenu->clear();
    foldersMenu->addAction(tr("Add music folder…"), this, &LibraryWidget::chooseFolder);
    if (!folders.isEmpty()) {
        foldersMenu->addMenu(removeFoldersMenu);
        for (const auto &folder : std::as_const(folders)) {
            removeFoldersMenu->addAction(QString(folder).replace('&', "&&"), this, [this, folder] {
                QMessageBox confirm(QMessageBox::Question, tr("Remove music folder"),
                    tr("Stop indexing this folder? Your files will stay on disk."),
                    QMessageBox::Cancel, this);
                confirm.setInformativeText(folder);
                confirm.setTextFormat(Qt::PlainText);
                auto *accept = confirm.addButton(tr("Remove folder"), QMessageBox::DestructiveRole);
                confirm.setDefaultButton(QMessageBox::Cancel);
                confirm.exec();
                if (confirm.clickedButton() == accept && folders.contains(folder)) emit removeFolderRequested(folder);
            });
        }
    }
    foldersMenu->addAction(watch);
    foldersMenu->addAction(artwork);
    foldersMenu->addAction(hideExplicit);
    foldersMenu->addAction(tr("Tag separators…"), this, [this] {
        const auto selected = chooseTagSeparators(this, model->tagSeparators());
        if (!selected || *selected == model->tagSeparators()) return;
        setTagSeparators(*selected);
        emit tagSeparatorsChanged(*selected);
    })->setObjectName("tagSeparators");
    foldersMenu->addAction(tr("Review hidden songs and folders (%1)…").arg(hidden),
                           this, &LibraryWidget::restoreRequested)->setObjectName("reviewHidden");
    const auto folder = browse->currentIndex() == Folders && group->currentIndex() > 0
        ? group->currentData().toString()
        : folders.contains(scope->currentData().toString()) ? scope->currentData().toString() : QString();
    if (!folder.isEmpty()) {
        foldersMenu->addAction(tr("Exclude this folder…"), this, [this, folder] { emit excludeRequested(folder); });
    }
    foldersMenu->addSeparator();
    foldersMenu->addAction(tr("Scan report…"), this, [this] { showScanReport(this, report); });
    foldersMenu->addAction(tr("Rescan all metadata"), this, [this] { emit refreshRequested(true); })
        ->setEnabled(!scanning && !folders.isEmpty());
    if (repairs > 0) {
        foldersMenu->addAction(tr("Repair moved files (%1)…").arg(repairs), this, &LibraryWidget::repairRequested);
    }
    foldersMenu->addSeparator();
    foldersMenu->addAction(tr("Import playlist…"), this, &LibraryWidget::importRequested);
}

Tracks LibraryWidget::selectedOrAll() const {
    Tracks result;
    const auto rows = selectedSongRows(table->selectionModel());
    if (!rows.isEmpty()) {
        result.reserve(rows.size());
        for (int row : rows) result.append(model->at(row));
    } else {
        result.reserve(model->rowCount());
        for (int i = 0; i < model->rowCount(); ++i) result.append(model->at(i));
    }
    return result;
}

void LibraryWidget::play(int row, bool shuffle) {
    if (row >= model->rowCount()) return;
    Tracks tracks;
    if (row < 0) {
        tracks = selectedOrAll();
        row = 0;
    } else {
        tracks.reserve(model->rowCount());
        for (int i = 0; i < model->rowCount(); ++i) tracks.append(model->at(i));
    }
    if (tracks.isEmpty()) return;
    if (shuffle) std::shuffle(tracks.begin(), tracks.end(), *QRandomGenerator::global());
    emit playRequested(tracks, row);
}

void LibraryWidget::copyFiles() {
    const auto rows = selectedSongRows(table->selectionModel());
    if (rows.isEmpty()) return;
    Tracks tracks;
    tracks.reserve(rows.size());
    for (int row : rows) {
        const auto &song = model->at(row);
        if (song.isCue()) {
            showError(tr("Select full songs to copy files. CUE tracks are sections of a file."));
            return;
        }
        tracks.append(song);
    }
    const auto epoch = ++copyEpoch;
    auto *worker = new QFutureWatcher<QList<QUrl>>(this);
    connect(worker, &QFutureWatcherBase::finished, this, [this, worker, epoch] {
        worker->deleteLater();
        if (epoch != copyEpoch) return;
        const auto urls = worker->result();
        if (urls.isEmpty()) {
            showError(tr("A selected file changed or is unavailable. Refresh the folder and try again."));
            return;
        }
        auto *data = new QMimeData;
        data->setUrls(urls);
        QApplication::clipboard()->setMimeData(data);
    });
    worker->setFuture(QtConcurrent::run([tracks = std::move(tracks), roots = folders] {
        QList<QUrl> urls;
        QSet<QString> copied;
        for (const auto &track : tracks) {
            if (copied.contains(track.path)) continue;
            const auto prefix = track.root.endsWith('/') ? track.root : track.root + '/';
            if (!roots.contains(track.root) || !track.path.startsWith(prefix) || fileRevision(track.path) != track.revision)
                return QList<QUrl>{};
            urls.append(QUrl::fromLocalFile(track.path));
            copied.insert(track.path);
        }
        return urls;
    }));
}

void LibraryWidget::showActions(int row, const QPoint &point) {
    const auto index = model->index(row, Title);
    auto *selection = table->selectionModel();
    if (index.isValid() && !selection->isSelected(index))
        selection->setCurrentIndex(index, QItemSelectionModel::ClearAndSelect | QItemSelectionModel::Rows);
    auto *menu = new QMenu(this);
    menu->setAttribute(Qt::WA_DeleteOnClose);
    connect(model, &QAbstractItemModel::modelAboutToBeReset, menu, &QMenu::close);
    if (row >= 0 && row < model->rowCount()) {
        const auto song = model->at(row);
        menu->addAction(tr("Play from here"), this, [this, row] { play(row); });
        menu->addAction(tr("Song details"), this, [this, song] { emit infoRequested(song); });
        menu->addAction(tr("Lyrics"), this, [this, song] { emit lyricsRequested(song); });
        menu->addAction(tr("Pair a music video…"), this, [this, song] { emit pairVideoRequested(song); })
            ->setObjectName("pairMusicVideo");
        const auto rows = selectedSongRows(table->selectionModel());
        if (rows.size() > 1) {
            auto *editor = menu->addAction(tr("Edit selected MP3 tags…"), this, [this] {
                if (table->selectionModel()->hasSelection()) emit editAlbumRequested(selectedOrAll());
            });
            editor->setObjectName("editAlbumTags");
            editor->setEnabled(std::any_of(rows.cbegin(), rows.cend(), [this](int selected) {
                const auto &track = model->at(selected);
                return !track.isCue() && track.path.endsWith(".mp3", Qt::CaseInsensitive);
            }));
        } else {
            menu->addAction(tr("Edit tags…"), this, [this, song] { emit editRequested(song); })
                ->setEnabled(!song.isCue() && song.path.endsWith(".mp3", Qt::CaseInsensitive));
        }
        menu->addAction(tr("Rename file…"), this, [this, song] { emit renameRequested(song); })
            ->setEnabled(!song.isCue());
        if (!song.isCue())
            menu->addAction(tr("Repair saved links…"), this, [this, song] { emit repairSavedRequested(song); })
                ->setObjectName("repairSavedLinksAction");
        menu->addAction(tr("Show containing folder"), this, [this, song] {
            if (!QDesktopServices::openUrl(QUrl::fromLocalFile(QFileInfo(song.path).absolutePath())))
                showError(tr("Could not open the containing folder."));
        });
        menu->addAction(tr("Hide selection in this profile"), this, [this] {
            if (table->selectionModel()->hasSelection()) emit hideRequested(selectedOrAll());
        })->setObjectName("hideSelection");
        menu->addAction(tr("Exclude containing folder…"), this, [this, song] {
            emit excludeRequested(QFileInfo(song.path).absolutePath());
        })->setObjectName("excludeFolder");
        auto *copy = menu->addAction(tr("Copy files"), this, &LibraryWidget::copyFiles);
        copy->setObjectName("copyMusicFiles");
        copy->setEnabled(!rows.isEmpty() && std::none_of(rows.cbegin(), rows.cend(),
            [this](int selected) { return model->at(selected).isCue(); }));
        menu->addAction(tr("Copy file path"), this, [song] { QApplication::clipboard()->setText(song.path); });
        menu->addSeparator();
    }
    if (model->rowCount() > 0) {
        menu->addAction(tr("Play next"), this, [this] { emit playNextRequested(selectedOrAll()); })
            ->setObjectName("playNextMusic");
        menu->addAction(tr("Add to queue"), this, [this] { emit queueRequested(selectedOrAll()); });
        menu->addAction(tr("Save as playlist…"), this, [this] { emit savePlaylistRequested(selectedOrAll()); });
        menu->addAction(tr("Export playlist…"), this, [this] { emit exportRequested(selectedOrAll()); });
    }
    menu->addAction(tr("Import playlist…"), this, &LibraryWidget::importRequested);
    menu->popup(point);
}

}
