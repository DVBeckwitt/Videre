#include "list.h"
#include "core/cover.h"

#include <QFileInfo>
#include <QInputDialog>
#include <QMessageBox>
#include <QSet>
#include <QUuid>
#include <algorithm>

namespace videre::mixes {

QVariant Tracks::data(const QModelIndex &index, int role) const {
    if (index.row() < 0 || index.row() >= rows.size())
        return {};
    if (role == Qt::TextAlignmentRole)
        return int(Qt::AlignVCenter | Qt::AlignLeft);
    if (role != Qt::DisplayRole && role != Qt::AccessibleTextRole)
        return {};
    const auto &item = rows.at(index.row());
    auto label = QString::number(index.row() + 1) + ".   " +
                 (item.title.isEmpty() ? item.id : item.title);
    if (!item.author.isEmpty())
        label += "   ·   " + item.author;
    if (!item.album.isEmpty())
        label += "   ·   " + item.album;
    if (item.durationMs > 0) {
        auto seconds = item.durationMs / 1000;
        label += QString("   %1:%2").arg(seconds / 60).arg(seconds % 60, 2, 10, QChar('0'));
    }
    return label;
}

void Tracks::reset(Items items) {
    beginResetModel();
    rows = std::move(items);
    endResetModel();
}

TrackList::TrackList(QWidget *parent) : QListView(parent), model(this), filtered(this) {
    filtered.setSourceModel(&model);
    filtered.setFilterCaseSensitivity(Qt::CaseInsensitive);
    setModel(&filtered);
    setUniformItemSizes(true);
    setSelectionMode(QAbstractItemView::ExtendedSelection);
    setVerticalScrollMode(QAbstractItemView::ScrollPerPixel);
    setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    setTextElideMode(Qt::ElideRight);
    setAccessibleName(tr("Playlist entries"));
}

void TrackList::reset(Items items, const QList<int> &selected) {
    model.reset(std::move(items));
    selectRows(selected);
}

void TrackList::filter(const QString &text) {
    filtered.setFilterFixedString(text.trimmed());
}

QList<int> TrackList::selected() const {
    QList<int> rows;
    const auto selection = selectionModel()->selectedRows();
    rows.reserve(selection.size());
    for (const auto &index : selection)
        rows.append(filtered.mapToSource(index).row());
    std::sort(rows.begin(), rows.end());
    return rows;
}

void TrackList::selectRows(const QList<int> &selected) {
    QItemSelection selection;
    int start = -1, end = -1;
    for (auto row : selected) {
        const auto target = filtered.mapFromSource(model.index(row, 0));
        if (!target.isValid())
            continue;
        if (target.row() != end + 1 || start == -1) {
            if (start != -1)
                selection.select(filtered.index(start, 0), filtered.index(end, 0));
            start = target.row();
        }
        end = target.row();
    }
    if (start != -1)
        selection.select(filtered.index(start, 0), filtered.index(end, 0));
    selectionModel()->select(selection, QItemSelectionModel::ClearAndSelect);
    if (!selection.isEmpty())
        scrollTo(selection.first().topLeft());
}

Items TrackList::selectionOrAll() const {
    auto chosen = selected();
    if (chosen.isEmpty() && filtered.rowCount() == items().size())
        return items();
    if (chosen.isEmpty()) {
        for (int i = 0; i < filtered.rowCount(); ++i)
            chosen.append(filtered.mapToSource(filtered.index(i, 0)).row());
    }
    Items result;
    result.reserve(chosen.size());
    for (int i : chosen)
        result.append(items().at(i));
    return result;
}

void Draft::shift(bool upwards) {
    int edge = upwards ? -1 : items.size();
    const int delta = upwards ? -1 : 1;
    for (int i = 0; i < selected.size(); ++i) {
        auto &row = selected[upwards ? i : selected.size() - i - 1];
        if (row + delta != edge) {
            items.swapItemsAt(row, row + delta);
            row += delta;
        }
        edge = row;
    }
}

void Draft::remove() {
    int selectedAt = 0;
    Items kept;
    kept.reserve(items.size() - selected.size());
    for (int row = 0; row < items.size(); ++row) {
        if (selectedAt < selected.size() && selected.at(selectedAt) == row)
            ++selectedAt;
        else
            kept.append(items.at(row));
    }
    selected.clear();
    items = std::move(kept);
}

QList<int> Draft::duplicates() const {
    QList<int> result;
    QSet<QString> seen;
    for (int row = 0; row < items.size(); ++row) {
        const auto key = items.at(row).key();
        if (seen.contains(key))
            result.append(row);
        else
            seen.insert(key);
    }
    return result;
}

QString makeCover(const QString &file) {
    const QFileInfo info(file);
    if (!info.isFile() || info.size() > 32 * 1024 * 1024)
        return {};
    QImageReader reader(info.absoluteFilePath());
    reader.setDecideFormatFromContent(true);
    reader.setAutoTransform(true);
    const auto format = reader.format();
    if (format != "png" && format != "jpeg" && format != "webp")
        return {};
    const auto size = reader.size();
    if (size.isEmpty() || qint64(size.width()) * size.height() > 32000000)
        return {};
    if (size.width() > playlistCoverSide || size.height() > playlistCoverSide)
        reader.setScaledSize(size.scaled(playlistCoverSide, playlistCoverSide, Qt::KeepAspectRatio));
    const auto image = reader.read();
    QByteArray encoded;
    QBuffer target(&encoded);
    if (image.isNull() || !target.open(QIODevice::WriteOnly) || !image.save(&target, "JPEG", 85) ||
        encoded.size() > playlistCoverBytes)
        return {};
    return QString::fromLatin1(encoded.toBase64());
}

QString playlistName(Store &store, QWidget *parent, const QString &suggestion) {
    const auto profile = store.profileId();
    const auto name = QInputDialog::getText(parent, QObject::tr("New playlist"), QObject::tr("Playlist name"),
                                            QLineEdit::Normal, suggestion).trimmed();
    if (name.isEmpty() || store.profileId() != profile || store.setting("incognito", false).toBool())
        return {};
    if (!validName(name, 256)) {
        QMessageBox::warning(parent, QObject::tr("New playlist"), QObject::tr("Choose a name up to 256 characters."));
        return {};
    }
    const auto id = "playlist:" + name;
    bool exists = store.collections().contains(id, Qt::CaseInsensitive);
    for (const auto &entry : store.items("playlists"))
        exists = exists || !id.compare(entry.id, Qt::CaseInsensitive);
    if (exists) {
        QMessageBox::warning(parent, QObject::tr("New playlist"), QObject::tr("That name is already in use."));
        return {};
    }
    return name;
}

MediaItem playlist(const QString &name) {
    MediaItem row;
    row.kind = Kind::Playlist;
    row.id = "playlist:" + name;
    row.title = name;
    row.extra["portablePlaylistId"] = "local:" + QUuid::createUuid().toString(QUuid::WithoutBraces);
    return row;
}

}
