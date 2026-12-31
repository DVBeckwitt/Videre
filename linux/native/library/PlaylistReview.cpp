#include "PlaylistReview.h"

#include <QAbstractTableModel>
#include <QDialogButtonBox>
#include <QHeaderView>
#include <QLabel>
#include <QLineEdit>
#include <QListView>
#include <QPushButton>
#include <QSet>
#include <QSortFilterProxyModel>
#include <QStringListModel>
#include <QTableView>
#include <QVBoxLayout>
#include <algorithm>

namespace videre::library {
namespace {

using Match = PlaylistEntry::Match;

QString chooseSong(QDialog *parent, const Tracks &tracks) {
    QStringList paths;
    paths.reserve(tracks.size());
    for (const auto &track : tracks) {
        if (!track.isCue())
            paths.append(track.path);
    }
    QDialog dialog(parent);
    dialog.setWindowTitle(QObject::tr("Choose a local song"));
    dialog.resize(720, 440);
    QObject::connect(parent, &QDialog::finished, &dialog, &QDialog::reject);
    auto *layout = new QVBoxLayout(&dialog);
    auto *query = new QLineEdit(&dialog);
    query->setObjectName("findPlaylistSong");
    query->setPlaceholderText(QObject::tr("Filter by filename or folder"));
    layout->addWidget(query);
    auto *list = new QListView(&dialog);
    list->setObjectName("playlistSongs");
    list->setUniformItemSizes(true);
    list->setEditTriggers(QAbstractItemView::NoEditTriggers);
    auto *filtered = new QSortFilterProxyModel(list);
    filtered->setSourceModel(new QStringListModel(paths, filtered));
    filtered->setFilterCaseSensitivity(Qt::CaseInsensitive);
    list->setModel(filtered);
    list->setTextElideMode(Qt::ElideMiddle);
    layout->addWidget(list);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Ok | QDialogButtonBox::Cancel, &dialog);
    layout->addWidget(buttons);
    auto *confirm = buttons->button(QDialogButtonBox::Ok);
    confirm->setEnabled(false);
    QObject::connect(query, &QLineEdit::textChanged, filtered, &QSortFilterProxyModel::setFilterFixedString);
    QObject::connect(list->selectionModel(), &QItemSelectionModel::selectionChanged, &dialog,
                     [list, confirm] { confirm->setEnabled(list->selectionModel()->hasSelection()); });
    QObject::connect(list, &QListView::activated, &dialog, &QDialog::accept);
    QObject::connect(buttons, &QDialogButtonBox::accepted, &dialog, &QDialog::accept);
    QObject::connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
    if (dialog.exec() != QDialog::Accepted)
        return {};
    return list->selectionModel()->selectedRows().value(0).data().toString();
}

}

class PlaylistReview::Model final : public QAbstractTableModel {
  public:
    Model(QObject *parent, const QList<PlaylistEntry> &entries)
        : QAbstractTableModel(parent), entries(entries) {
        for (const auto &entry : entries)
            if (entry.match == Match::Exact)
                included.insert(entry.reference);
    }

    int rowCount(const QModelIndex &parent = {}) const override {
        return parent.isValid() ? 0 : int(entries.size());
    }

    int columnCount(const QModelIndex &parent = {}) const override {
        return parent.isValid() ? 0 : 3;
    }

    QVariant headerData(int column, Qt::Orientation orientation, int role) const override {
        if (orientation != Qt::Horizontal || role != Qt::DisplayRole)
            return {};
        if (column == 0)
            return tr("Include");
        return column == 1 ? tr("Playlist entry") : tr("Local song");
    }

    QVariant data(const QModelIndex &index, int role) const override {
        if (!index.isValid())
            return {};
        const auto &entry = entries.at(index.row());
        if (role == Qt::CheckStateRole && index.column() == 0 && !path(entry).isEmpty())
            return included.contains(entry.reference) ? Qt::Checked : Qt::Unchecked;
        if (role != Qt::DisplayRole && role != Qt::ToolTipRole)
            return {};
        if (index.column() == 1)
            return entry.reference;
        if (index.column() == 2)
            return path(entry);
        if (assigned.contains(entry.reference))
            return tr("Chosen");
        switch (entry.match) {
        case Match::Exact:
            return tr("Exact");
        case Match::Suggested:
            return tr("Suggested");
        case Match::Missing:
            return tr("Missing");
        case Match::Unsupported:
            return tr("Unsupported");
        }
        return {};
    }

    Qt::ItemFlags flags(const QModelIndex &index) const override {
        auto flags = QAbstractTableModel::flags(index);
        if (index.isValid() && index.column() == 0 && !path(entries.at(index.row())).isEmpty())
            flags |= Qt::ItemIsUserCheckable;
        return flags;
    }

    bool setData(const QModelIndex &index, const QVariant &value, int role) override {
        if (role != Qt::CheckStateRole || !(flags(index) & Qt::ItemIsUserCheckable))
            return false;
        const auto &reference = entries.at(index.row()).reference;
        if (value.toInt() == Qt::Checked)
            included.insert(reference);
        else
            included.remove(reference);
        refresh();
        return true;
    }

    bool canChoose(int row) const {
        return row >= 0 && row < entries.size() && entries.at(row).match != Match::Unsupported;
    }

    void assign(int row, const QString &song) {
        const auto &reference = entries.at(row).reference;
        assigned.insert(reference, song);
        included.insert(reference);
        refresh();
    }

    void includeSuggestions() {
        for (const auto &entry : entries)
            if (entry.match == Match::Suggested && !assigned.contains(entry.reference))
                included.insert(entry.reference);
        refresh();
    }

    qsizetype selectedCount() const {
        return std::count_if(entries.cbegin(), entries.cend(),
                             [this](const auto &entry) { return included.contains(entry.reference); });
    }

    QStringList selectedPaths() const {
        QStringList paths;
        for (const auto &entry : entries)
            if (included.contains(entry.reference))
                paths.append(path(entry));
        return paths;
    }

  private:
    const QList<PlaylistEntry> entries;
    QSet<QString> included;
    QHash<QString, QString> assigned;

    QString path(const PlaylistEntry &entry) const {
        return assigned.value(entry.reference, entry.path);
    }

    void refresh() {
        emit dataChanged(index(0, 0), index(rowCount() - 1, columnCount() - 1));
    }
};

PlaylistReview::PlaylistReview(QWidget *parent, const QList<PlaylistEntry> &entries, const Tracks &library)
    : QDialog(parent), model(new Model(this, entries)) {
    setWindowTitle(tr("Review playlist"));
    setObjectName("playlistReview");
    resize(880, 480);
    auto *layout = new QVBoxLayout(this);
    auto *hint = new QLabel(tr("Check the songs to include. Repeated entries use the same choice."), this);
    hint->setWordWrap(true);
    layout->addWidget(hint);
    auto *table = new QTableView(this);
    table->setObjectName("playlistMatches");
    table->setModel(model);
    table->setSelectionBehavior(QAbstractItemView::SelectRows);
    table->setSelectionMode(QAbstractItemView::SingleSelection);
    table->setTextElideMode(Qt::ElideMiddle);
    table->horizontalHeader()->setSectionResizeMode(QHeaderView::Stretch);
    table->horizontalHeader()->setSectionResizeMode(0, QHeaderView::ResizeToContents);
    table->setAlternatingRowColors(true);
    layout->addWidget(table);
    auto *summary = new QLabel(this);
    summary->setObjectName("playlistCount");
    layout->addWidget(summary);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Save | QDialogButtonBox::Cancel, this);
    auto *choose = buttons->addButton(tr("Choose song…"), QDialogButtonBox::ActionRole);
    choose->setObjectName("choosePlaylistSong");
    choose->setEnabled(false);
    if (std::any_of(entries.cbegin(), entries.cend(),
                    [](const auto &entry) { return entry.match == Match::Suggested; })) {
        auto *include = buttons->addButton(tr("Include suggestions"), QDialogButtonBox::ActionRole);
        include->setObjectName("includeSuggestions");
        connect(include, &QPushButton::clicked, model, &Model::includeSuggestions);
    }
    layout->addWidget(buttons);
    const auto selectedRow = [table] { return table->selectionModel()->selectedRows().value(0).row(); };
    connect(table->selectionModel(), &QItemSelectionModel::selectionChanged, this,
            [this, choose, selectedRow] { choose->setEnabled(model->canChoose(selectedRow())); });
    connect(choose, &QPushButton::clicked, this, [this, selectedRow, library] {
        const auto row = selectedRow();
        if (!model->canChoose(row))
            return;
        const auto song = chooseSong(this, library);
        if (!song.isEmpty())
            model->assign(row, song);
    });
    const auto update = [this, summary, buttons] {
        const auto count = model->selectedCount();
        summary->setText(tr("%1 of %2 entries selected").arg(count).arg(model->rowCount()));
        buttons->button(QDialogButtonBox::Save)->setEnabled(count > 0);
    };
    connect(model, &Model::dataChanged, this, update);
    update();
    connect(buttons, &QDialogButtonBox::accepted, this, &QDialog::accept);
    connect(buttons, &QDialogButtonBox::rejected, this, &QDialog::reject);
}

QStringList PlaylistReview::selectedPaths() const {
    return model->selectedPaths();
}

}
