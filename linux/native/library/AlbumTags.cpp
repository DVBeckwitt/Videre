#include "AlbumTags.h"

#include <QAbstractTableModel>
#include <QApplication>
#include <QCheckBox>
#include <QDate>
#include <QDialog>
#include <QFileDialog>
#include <QFileInfo>
#include <QFormLayout>
#include <QFutureWatcher>
#include <QHeaderView>
#include <QLabel>
#include <QLineEdit>
#include <QPushButton>
#include <QSet>
#include <QSpinBox>
#include <QStyle>
#include <QStyledItemDelegate>
#include <QTableView>
#include <QVBoxLayout>
#include <QtConcurrentRun>
#include <algorithm>
#include <array>

namespace videre::library {
namespace {

constexpr int firstNumberColumn = 2;
constexpr std::array positionFields{&Track::trackNumber, &Track::discNumber, &Track::trackTotal, &Track::discTotal};

struct Field {
    QString Track::*member;
    QCheckBox *apply;
    QLineEdit *value;
};

bool validDate(const QString &value) {
    if (value.isEmpty()) return true;
    QString full = value;
    if (value.size() == 4) full += "-01-01";
    if (value.size() == 7) full += "-01";
    const auto date = QDate::fromString(full, Qt::ISODate);
    return date.isValid() && date.toString(Qt::ISODate) == full;
}

QString number(int value) {
    return value ? QString::number(value) : QString{};
}

struct Position {
    std::array<int, positionFields.size()> values;
    bool included = true;

    bool validFor(const Track &song) const {
        if (!included) return true;
        const auto &[track, disc, trackTotal, discTotal] = values;
        const bool sameTrack = track == song.trackNumber && trackTotal == song.trackTotal;
        const bool sameDisc = disc == song.discNumber && discTotal == song.discTotal;
        return (sameTrack || validPosition(track, trackTotal)) && (sameDisc || validPosition(disc, discTotal));
    }
};

QString positionLabel(int column) {
    switch (column) {
    case 2: return QObject::tr("Track");
    case 3: return QObject::tr("Disc");
    case 4: return QObject::tr("Track total");
    case 5: return QObject::tr("Disc total");
    default: return {};
    }
}

struct Difference {
    QString path;
    QString field;
    QString before;
    QString after;
};

class AlbumRows final : public QAbstractTableModel {
public:
    explicit AlbumRows(const Tracks &tracks) : tracks(tracks) {
        positions.reserve(tracks.size());
        for (const auto &song : tracks)
            positions.append(Position{{song.trackNumber, song.discNumber, song.trackTotal, song.discTotal}});
    }

    int rowCount(const QModelIndex &parent = {}) const override {
        if (parent.isValid()) return 0;
        return reviewing() ? differences.size() : positions.size();
    }

    int columnCount(const QModelIndex &parent = {}) const override {
        if (parent.isValid()) return 0;
        return reviewing() ? 4 : firstNumberColumn + int(positionFields.size());
    }

    QVariant headerData(int column, Qt::Orientation orientation, int role) const override {
        if (orientation != Qt::Horizontal || role != Qt::DisplayRole) return {};
        if (!reviewing() && column >= firstNumberColumn) return positionLabel(column);
        switch (column) {
        case 0: return tr("File");
        case 1: return reviewing() ? tr("Tag") : tr("Title");
        case 2: return tr("Before");
        case 3: return tr("After");
        default: return {};
        }
    }

    QVariant data(const QModelIndex &index, int role) const override {
        if (!index.isValid()) return {};
        const int row = index.row();
        const int column = index.column();
        if (reviewing()) {
            if (role != Qt::DisplayRole && role != Qt::ToolTipRole) return {};
            const auto &diff = differences.at(row);
            switch (column) {
            case 0: return diff.path;
            case 1: return diff.field;
            case 2: return diff.before.isEmpty() ? tr("None") : diff.before;
            case 3: return diff.after.isEmpty() ? tr("Remove") : diff.after;
            default: return {};
            }
        }
        const auto &song = tracks.at(row);
        const auto &position = positions.at(row);
        if (column == 0 && role == Qt::DecorationRole && !position.validFor(song))
            return QApplication::style()->standardIcon(QStyle::SP_MessageBoxWarning);
        if (role == Qt::ToolTipRole) return song.path;
        if (column == 0 && role == Qt::CheckStateRole) return position.included ? Qt::Checked : Qt::Unchecked;
        if (column >= firstNumberColumn) {
            const auto n = position.values.at(column - firstNumberColumn);
            if (role == Qt::EditRole) return n;
            if (role == Qt::DisplayRole) return number(n);
            return {};
        }
        if (role != Qt::DisplayRole) return {};
        switch (column) {
        case 0: return QFileInfo(song.path).fileName();
        case 1: return song.title;
        default: return {};
        }
    }

    Qt::ItemFlags flags(const QModelIndex &index) const override {
        auto flags = QAbstractTableModel::flags(index);
        if (!index.isValid() || reviewing()) return flags;
        if (index.column() == 0) return flags | Qt::ItemIsUserCheckable;
        if (!positions.at(index.row()).included) return Qt::NoItemFlags;
        return index.column() >= firstNumberColumn ? flags | Qt::ItemIsEditable : flags;
    }

    bool setData(const QModelIndex &cell, const QVariant &value, int role) override {
        if (!cell.isValid() || reviewing()) return false;
        auto &position = positions[cell.row()];
        const auto &song = tracks.at(cell.row());
        const bool wasValid = position.validFor(song);
        if (cell.column() == 0 && role == Qt::CheckStateRole) {
            position.included = value.toInt() == Qt::Checked;
        } else if (position.included && cell.column() >= firstNumberColumn && role == Qt::EditRole) {
            bool valid = false;
            const int n = value.toInt(&valid);
            if (!valid || n < 0 || n > maxPosition) return false;
            position.values.at(cell.column() - firstNumberColumn) = n;
        } else {
            return false;
        }
        if (wasValid != position.validFor(song)) invalidRows += wasValid ? 1 : -1;
        emit dataChanged(index(cell.row(), 0), index(cell.row(), columnCount() - 1));
        return true;
    }

    bool reviewing() const { return !differences.isEmpty(); }
    bool positionsValid() const { return invalidRows == 0; }

    void back() {
        beginResetModel();
        differences.clear();
        changes.clear();
        endResetModel();
    }

    void review(const QList<Field> &fields, const std::optional<QByteArray> &artwork) {
        if (reviewing() || !positionsValid()) return;
        beginResetModel();
        for (int i = 0; i < tracks.size(); ++i) {
            const auto &position = positions.at(i);
            if (!position.included) continue;
            const auto &song = tracks.at(i);
            auto edited = song;
            const auto start = differences.size();
            for (const auto &field : fields) {
                if (!field.apply->isChecked()) continue;
                auto &value = edited.*field.member;
                const auto next = field.value->text();
                if (next == value) continue;
                differences.append({song.path, field.apply->text(), value, next});
                value = next;
            }
            for (int field = 0; field < int(positionFields.size()); ++field) {
                auto &value = edited.*positionFields.at(field);
                const int next = position.values.at(field);
                if (value == next) continue;
                differences.append({song.path, positionLabel(firstNumberColumn + field), number(value), number(next)});
                value = next;
            }
            std::optional<QByteArray> image;
            if (artwork && (!artwork->isEmpty() || song.embeddedArt)) {
                image = artwork;
                differences.append({song.path, tr("Front cover"), song.embeddedArt ? tr("Embedded") : QString{},
                                    artwork->isEmpty() ? QString{} : tr("New image")});
            }
            if (differences.size() != start) changes.append({song, {std::move(edited), image}});
        }
        endResetModel();
    }

    AlbumChanges changes;

private:
    const Tracks &tracks;
    QList<Position> positions;
    QList<Difference> differences;
    int invalidRows = 0;
};

class PositionEditor final : public QStyledItemDelegate {
public:
    using QStyledItemDelegate::QStyledItemDelegate;

    QWidget *createEditor(QWidget *parent, const QStyleOptionViewItem &, const QModelIndex &) const override {
        auto *editor = new QSpinBox(parent);
        editor->setRange(0, maxPosition);
        editor->setSpecialValueText(tr("None"));
        return editor;
    }
};

}

std::optional<AlbumChanges> editAlbumDialog(QWidget *parent, const Tracks &tracks) {
    if (tracks.isEmpty()) return {};
    QSet<QString> paths;
    bool embeddedArt = false;
    for (const auto &track : tracks) {
        if (track.isCue() || !track.path.endsWith(".mp3", Qt::CaseInsensitive) || paths.contains(track.path)) return {};
        paths.insert(track.path);
        embeddedArt |= track.embeddedArt;
    }

    QDialog dialog(parent);
    dialog.setObjectName("albumTagsDialog");
    dialog.setWindowTitle(QObject::tr("Edit album tags"));
    auto *layout = new QVBoxLayout(&dialog);
    layout->setContentsMargins(20, 20, 20, 20);
    layout->setSpacing(12);
    auto *heading = new QLabel;
    heading->setObjectName("title");
    layout->addWidget(heading);
    auto *instructions = new QLabel;
    instructions->setWordWrap(true);
    layout->addWidget(instructions);

    auto *panel = new QWidget;
    auto *shared = new QHBoxLayout(panel);
    shared->setContentsMargins(0, 0, 0, 0);
    auto *form = new QFormLayout;
    shared->addLayout(form, 1);
    QList<Field> fields;
    auto addField = [&](const QString &label, const QString &name, QString Track::*member) {
        auto *check = new QCheckBox(label);
        check->setObjectName(name + "Apply");
        auto *entry = new QLineEdit;
        entry->setObjectName(name);
        entry->setAccessibleName(label);
        const auto &first = tracks.first().*member;
        const bool mixed = std::any_of(tracks.cbegin(), tracks.cend(), [&](const Track &song) {
            return song.*member != first;
        });
        if (mixed) entry->setPlaceholderText(QObject::tr("Multiple values"));
        else entry->setText(first);
        form->addRow(check, entry);
        fields.append({member, check, entry});
        QObject::connect(entry, &QLineEdit::textChanged, check, [check] { check->setChecked(true); });
    };
    addField(QObject::tr("Artist"), "albumArtist", &Track::artist);
    addField(QObject::tr("Album artist"), "albumAlbumArtist", &Track::albumArtist);
    addField(QObject::tr("Album"), "albumTitle", &Track::album);
    addField(QObject::tr("Genre"), "albumGenre", &Track::genre);
    addField(QObject::tr("Release date"), "albumDate", &Track::date);

    auto *cover = new QVBoxLayout;
    auto *preview = new QLabel(QObject::tr("Keep existing covers"));
    preview->setWordWrap(true);
    preview->setAlignment(Qt::AlignCenter);
    auto *choose = new QPushButton(QObject::tr("Choose front cover…"));
    choose->setObjectName("albumChooseCover");
    auto *remove = new QPushButton(QObject::tr("Remove front covers"));
    remove->setObjectName("albumRemoveCover");
    remove->setEnabled(embeddedArt);
    auto *reset = new QPushButton(QObject::tr("Keep existing covers"));
    reset->setObjectName("albumResetCover");
    reset->setEnabled(false);
    cover->addWidget(preview, 1);
    cover->addWidget(choose);
    cover->addWidget(remove);
    cover->addWidget(reset);
    shared->addLayout(cover);
    layout->addWidget(panel);
    AlbumRows rows(tracks);
    auto *table = new QTableView;
    table->setObjectName("albumRows");
    table->setModel(&rows);
    table->setItemDelegate(new PositionEditor(table));
    table->setTextElideMode(Qt::ElideMiddle);
    table->verticalHeader()->hide();
    table->setShowGrid(false);
    table->setAlternatingRowColors(true);
    table->horizontalHeader()->setSectionResizeMode(0, QHeaderView::Stretch);
    table->horizontalHeader()->setSectionResizeMode(1, QHeaderView::Stretch);
    layout->addWidget(table, 1);
    auto *status = new QLabel;
    status->setWordWrap(true);
    layout->addWidget(status);
    auto *actions = new QHBoxLayout;
    auto *cancel = new QPushButton(QObject::tr("Cancel"));
    auto *back = new QPushButton(QObject::tr("Back"));
    auto *review = new QPushButton(QObject::tr("Review changes"));
    auto *apply = new QPushButton;
    back->setObjectName("albumBack");
    review->setObjectName("albumReview");
    apply->setObjectName("albumApply");
    actions->addWidget(cancel);
    actions->addStretch();
    actions->addWidget(back);
    actions->addWidget(review);
    actions->addWidget(apply);
    layout->addLayout(actions);

    std::optional<QByteArray> artwork;
    QFutureWatcher<Cover> worker;
    bool approved = false;
    auto update = [&] {
        const bool inspecting = rows.reviewing();
        panel->setVisible(!inspecting);
        review->setVisible(!inspecting);
        review->setEnabled(!inspecting);
        review->setDefault(!inspecting);
        back->setVisible(inspecting);
        back->setEnabled(inspecting);
        back->setDefault(inspecting);
        apply->setVisible(inspecting);
        apply->setEnabled(inspecting);
        for (int column : {2, 3})
            table->horizontalHeader()->setSectionResizeMode(column, inspecting ? QHeaderView::Stretch : QHeaderView::Interactive);
        if (inspecting) {
            heading->setText(rows.changes.size() == 1 ? QObject::tr("Review changes to one file")
                                                       : QObject::tr("Review changes to %1 files").arg(rows.changes.size()));
            instructions->setText(QObject::tr("Saving writes these changes to the original MP3 files."));
            apply->setText(QObject::tr("Save changes"));
        } else {
            heading->setText(tracks.size() == 1 ? QObject::tr("Edit one MP3 file")
                                                 : QObject::tr("Edit %1 MP3 files").arg(tracks.size()));
            instructions->setText(QObject::tr("Typing checks a tag. Check an empty field to remove that tag. "
                                               "Uncheck files to skip them, or edit numbers and totals below."));
            table->setColumnWidth(2, 92);
            table->setColumnWidth(3, 92);
            table->setColumnWidth(4, 105);
            table->setColumnWidth(5, 105);
        }
        status->clear();
    };
    auto validate = [&] {
        status->clear();
        review->setEnabled(false);
        if (rows.reviewing() || !panel->isEnabled()) return;
        if (!rows.positionsValid()) {
            status->setText(QObject::tr("Each total needs a track or disc number and must be at least that number."));
            return;
        }
        for (const auto &field : std::as_const(fields)) {
            if (!field.apply->isChecked()) continue;
            const auto value = field.value->text();
            if (value.size() > 1024) {
                status->setText(QObject::tr("Limit each checked tag to 1,024 characters."));
                return;
            }
            if (!value.isValidUtf16() || std::any_of(value.cbegin(), value.cend(),
                    [](QChar c) { return c.category() == QChar::Other_Control; })) {
                status->setText(QObject::tr("Remove control characters from the checked fields."));
                return;
            }
            if (field.member == &Track::date && !validDate(value)) {
                status->setText(QObject::tr("Enter a valid date as YYYY or YYYY-MM-DD. YYYY-MM requires ID3v2.4."));
                return;
            }
        }
        review->setEnabled(true);
    };
    for (const auto &field : std::as_const(fields)) {
        QObject::connect(field.value, &QLineEdit::textChanged, &dialog, validate);
        QObject::connect(field.apply, &QCheckBox::toggled, &dialog, validate);
    }
    QObject::connect(&rows, &QAbstractItemModel::dataChanged, &dialog, validate);
    QObject::connect(choose, &QPushButton::clicked, &dialog, [&] {
        QFileDialog picker(&dialog, QObject::tr("Choose a front cover"), {},
                           QObject::tr("Images (*.jpg *.jpeg *.png *.JPG *.JPEG *.PNG)"));
        picker.setFileMode(QFileDialog::ExistingFile);
        picker.setSupportedSchemes({"file"});
        QObject::connect(&dialog, &QDialog::rejected, &picker, &QDialog::reject);
        if (picker.exec() != QDialog::Accepted) return;
        const auto selected = picker.selectedFiles();
        if (selected.size() != 1) return;
        artwork.reset();
        preview->setText(QObject::tr("Reading image…"));
        panel->setEnabled(false);
        review->setEnabled(false);
        worker.setFuture(QtConcurrent::run(loadCover, selected.first()));
    });
    QObject::connect(&worker, &QFutureWatcher<Cover>::finished, &dialog, [&] {
        panel->setEnabled(true);
        auto image = worker.result();
        validate();
        if (image.preview.isNull()) {
            preview->setText(QObject::tr("Keep existing covers"));
            if (review->isEnabled())
                status->setText(QObject::tr("Choose a readable JPEG or PNG up to 4 MiB and 4096 × 4096 pixels."));
        } else {
            artwork = std::move(image.bytes);
            preview->setPixmap(QPixmap::fromImage(image.preview).scaled(96, 96, Qt::KeepAspectRatio, Qt::SmoothTransformation));
        }
        reset->setEnabled(artwork.has_value());
    });
    QObject::connect(remove, &QPushButton::clicked, &dialog, [&] {
        artwork = QByteArray{};
        preview->setText(QObject::tr("Remove front covers"));
        reset->setEnabled(true);
        validate();
    });
    QObject::connect(reset, &QPushButton::clicked, &dialog, [&] {
        artwork.reset();
        preview->setText(QObject::tr("Keep existing covers"));
        reset->setEnabled(false);
        validate();
    });
    QObject::connect(review, &QPushButton::clicked, &dialog, [&] {
        rows.review(fields, artwork);
        if (!rows.reviewing()) {
            status->setText(QObject::tr("No changes to the selected files."));
            return;
        }
        update();
        back->setFocus();
    });
    QObject::connect(back, &QPushButton::clicked, &dialog, [&] {
        rows.back();
        update();
        validate();
    });
    QObject::connect(cancel, &QPushButton::clicked, &dialog, &QDialog::reject);
    QObject::connect(apply, &QPushButton::clicked, &dialog, [&] {
        if (!rows.reviewing()) return;
        approved = true;
        dialog.accept();
    });
    update();
    dialog.resize(760, 570);
    if (dialog.exec() != QDialog::Accepted || !approved) return {};
    return std::move(rows.changes);
}

}
