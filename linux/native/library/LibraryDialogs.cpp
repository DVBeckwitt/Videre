#include "LibraryDialogs.h"

#include "LibraryIndex.h"
#include "LocalDocuments.h"
#include "MusicMetadata.h"

#include <QBuffer>
#include <QCheckBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFileDialog>
#include <QFileInfo>
#include <QFormLayout>
#include <QFutureWatcher>
#include <QImageReader>
#include <QLabel>
#include <QLineEdit>
#include <QLocale>
#include <QPlainTextEdit>
#include <QPushButton>
#include <QRegularExpression>
#include <QScrollArea>
#include <QSpinBox>
#include <QTabWidget>
#include <QVBoxLayout>
#include <QtConcurrentRun>

namespace videre::library {
namespace {

QLabel *label(const QString &text, const QString &style = {}) {
    auto *field = new QLabel;
    field->setTextFormat(Qt::PlainText);
    field->setWordWrap(true);
    field->setObjectName(style);
    field->setText(text);
    field->setTextInteractionFlags(Qt::TextSelectableByMouse | Qt::TextSelectableByKeyboard);
    return field;
}

QDialogButtonBox *buttons(QDialog *dialog, QDialogButtonBox::StandardButtons options) {
    auto *box = new QDialogButtonBox(options);
    if (auto *save = box->button(QDialogButtonBox::Save)) save->setObjectName("primary");
    QObject::connect(box, &QDialogButtonBox::accepted, dialog, &QDialog::accept);
    QObject::connect(box, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    return box;
}

QVBoxLayout *body(QDialog *dialog, const QString &title) {
    dialog->setWindowTitle(title);
    auto *layout = new QVBoxLayout(dialog);
    layout->setContentsMargins(20, 20, 20, 20);
    layout->setSpacing(12);
    return layout;
}

QString durationText(qint64 ms) {
    return QStringLiteral("%1:%2").arg(ms / 60000).arg(ms / 1000 % 60, 2, 10, QLatin1Char('0'));
}

constexpr int previewSize = 180;
constexpr int maxCoverSize = 4096;
constexpr qint64 maxCoverBytes = 4 * 1024 * 1024;

}

Cover loadCover(const QString &path) {
    auto bytes = readDocument(path, maxCoverBytes);
    if (!bytes) return {};
    QBuffer buffer(&*bytes);
    if (!buffer.open(QIODevice::ReadOnly)) return {};
    QImageReader reader(&buffer);
    const auto format = reader.format();
    const auto size = reader.size();
    if ((format != "jpeg" && format != "png") || size.isEmpty() ||
        size.width() > maxCoverSize || size.height() > maxCoverSize) return {};
    reader.setAutoTransform(true);
    reader.setScaledSize(size.scaled(previewSize, previewSize, Qt::KeepAspectRatio));
    auto preview = reader.read();
    return {std::move(*bytes), std::move(preview)};
}

std::optional<QString> chooseTagSeparators(QWidget *parent, const QString &current) {
    QDialog dialog(parent);
    auto *layout = body(&dialog, QObject::tr("Tag separators"));
    layout->addWidget(label(QObject::tr("Split artist, album artist and genre tags at the selected characters. "
                                         "Use a backslash to keep a separator in a name, as in AC\\/DC.")));
    const QStringList names{QObject::tr("Comma (,)"), QObject::tr("Semicolon (;)"), QObject::tr("Slash (/)"),
                            QObject::tr("Plus (+)"), QObject::tr("Ampersand (&&)")};
    QList<QCheckBox *> options;
    for (qsizetype i = 0; i < tagSeparatorOptions.size(); ++i) {
        auto *box = new QCheckBox(names.at(i));
        box->setChecked(current.contains(tagSeparatorOptions.at(i)));
        layout->addWidget(box);
        options.append(box);
    }
    layout->addWidget(buttons(&dialog, QDialogButtonBox::Cancel | QDialogButtonBox::Save));
    if (dialog.exec() != QDialog::Accepted) return {};
    QString selected;
    for (qsizetype i = 0; i < options.size(); ++i) {
        if (options.at(i)->isChecked()) selected += tagSeparatorOptions.at(i);
    }
    return selected;
}

void showScanReport(QWidget *parent, const ScanReport &report) {
    auto *dialog = new QDialog(parent);
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    auto *layout = body(dialog, QObject::tr("Scan report"));
    layout->addWidget(label(QObject::tr("%1 inspected · %2 reused · %3 skipped · %4 unreadable")
        .arg(report.inspected).arg(report.reused).arg(report.skipped).arg(report.invalid)));
    layout->addWidget(label(QObject::tr("Scan time: %1 ms").arg(report.elapsedMs), "muted"));
    QStringList details;
    if (!report.unavailableFolders.isEmpty()) {
        details.append(QObject::tr("Unavailable folders"));
        details.append(report.unavailableFolders);
    }
    if (!report.failures.isEmpty()) {
        if (!details.isEmpty()) details.append(QString());
        details.append(QObject::tr("Unreadable files"));
        details.append(report.failures);
    }
    if (report.invalid > report.failures.size())
        details.append(QObject::tr("%1 more unreadable files").arg(report.invalid - report.failures.size()));
    if (!details.isEmpty()) {
        auto *list = new QPlainTextEdit;
        list->setReadOnly(true);
        list->setAccessibleName(QObject::tr("Scan issues"));
        list->setPlainText(details.join('\n'));
        layout->addWidget(list);
        dialog->resize(560, 380);
    } else {
        layout->addWidget(label(QObject::tr("All selected folders were read successfully.")));
    }
    layout->addWidget(buttons(dialog, QDialogButtonBox::Close));
    dialog->open();
}

void showTrackInfo(QWidget *parent, const Track &track, bool showArtwork) {
    auto *dialog = new QDialog(parent);
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    auto *layout = body(dialog, QObject::tr("Song details"));
    auto *banner = new QHBoxLayout;
    if (showArtwork && (track.embeddedArt || !track.coverPath.isEmpty())) {
        auto *cover = new QLabel;
        cover->setFixedSize(104, 104);
        cover->setAlignment(Qt::AlignCenter);
        banner->addWidget(cover);
        auto *worker = new QFutureWatcher<QImage>(cover);
        QObject::connect(worker, &QFutureWatcher<QImage>::finished, cover, [cover, worker] {
            const auto image = worker->result();
            if (image.isNull()) cover->hide();
            else cover->setPixmap(QPixmap::fromImage(image));
        });
        worker->setFuture(QtConcurrent::run([track] { return readArtwork(track, 104); }));
    }
    auto *heading = new QVBoxLayout;
    heading->addWidget(label(track.title, "title"));
    if (!track.artist.isEmpty()) heading->addWidget(label(track.artist, "muted"));
    banner->addLayout(heading, 1);
    layout->addLayout(banner);
    auto *scroll = new QScrollArea;
    auto *panel = new QWidget;
    auto *form = new QFormLayout(panel);
    form->setFieldGrowthPolicy(QFormLayout::AllNonFixedFieldsGrow);
    auto row = [form](const QString &name, const QString &value) {
        if (!value.isEmpty()) form->addRow(label(name, "muted"), label(value));
    };
    row(QObject::tr("Album"), track.album);
    row(QObject::tr("Album artist"), track.albumArtist);
    auto position = [&](const QString &label, int number, int total) {
        if (number > 0)
            row(label, total > 0 ? QObject::tr("%1 of %2").arg(number).arg(total) : QString::number(number));
    };
    position(QObject::tr("Disc"), track.discNumber, track.discTotal);
    position(QObject::tr("Track"), track.trackNumber, track.trackTotal);
    row(QObject::tr("Genre"), track.genre);
    row(QObject::tr("Date"), track.date);
    row(QObject::tr("Release type"), track.releaseType);
    if (track.isExplicit) row(QObject::tr("Content"), QObject::tr("Explicit"));
    row(QObject::tr("Duration"), durationText(track.durationMs));
    QStringList format;
    if (!track.codec.isEmpty()) format << track.codec.toUpper();
    if (track.sampleRateHz) format << QObject::tr("%1 Hz").arg(track.sampleRateHz);
    if (track.channels) format << QObject::tr("%1 ch").arg(track.channels);
    if (track.bitrateBps) format << QObject::tr("%1 kbps").arg(track.bitrateBps / 1000);
    row(QObject::tr("Audio"), format.join(QStringLiteral(" · ")));
    if (track.trackGainDb) row(QObject::tr("Track gain"), QObject::tr("%1 dB").arg(*track.trackGainDb));
    if (track.albumGainDb) row(QObject::tr("Album gain"), QObject::tr("%1 dB").arg(*track.albumGainDb));
    if (track.isCue()) {
        row(QObject::tr("CUE sheet"), track.cuePath);
        row(QObject::tr("Start"), durationText(track.cueStartUs / 1000));
    }
    if (track.revision.bytes > 0) row(QObject::tr("File size"), QLocale().formattedDataSize(track.revision.bytes));
    row(QObject::tr("File"), track.path);
    scroll->setFrameShape(QFrame::NoFrame);
    scroll->setWidgetResizable(true);
    scroll->setWidget(panel);
    layout->addWidget(scroll, 1);
    layout->addWidget(buttons(dialog, QDialogButtonBox::Close));
    dialog->resize(480, 540);
    dialog->open();
}

std::optional<TrackEdit> editTrackDialog(QWidget *parent, const Track &track) {
    if (track.isCue() || !track.path.endsWith(".mp3", Qt::CaseInsensitive)) return {};
    TrackEdit edit{track, std::nullopt};
    QDialog dialog(parent);
    auto *layout = body(&dialog, QObject::tr("Edit MP3"));
    layout->addWidget(label(QFileInfo(track.path).fileName(), "muted"));
    auto *tabs = new QTabWidget;
    layout->addWidget(tabs);
    auto *tags = new QWidget;
    auto *order = new QWidget;
    auto *art = new QWidget;
    tabs->addTab(tags, QObject::tr("Song"));
    tabs->addTab(order, QObject::tr("Sort names"));
    tabs->addTab(art, QObject::tr("Artwork"));
    auto *fields = new QFormLayout(tags);
    auto *sorting = new QFormLayout(order);
    auto *actions = buttons(&dialog, QDialogButtonBox::Cancel | QDialogButtonBox::Save);
    auto *save = actions->button(QDialogButtonBox::Save);
    auto *warning = label(QObject::tr("A total requires a number and must be at least that number."));
    warning->setObjectName("numberWarning");
    auto update = [&] {
        const auto &item = edit.track;
        const bool tracksValid = (item.trackNumber == track.trackNumber && item.trackTotal == track.trackTotal)
            || validPosition(item.trackNumber, item.trackTotal);
        const bool discsValid = (item.discNumber == track.discNumber && item.discTotal == track.discTotal)
            || validPosition(item.discNumber, item.discTotal);
        const bool modified = item != track;
        warning->setVisible(!tracksValid || !discsValid);
        save->setEnabled(tracksValid && discsValid && (modified || edit.artwork.has_value()));
        save->setText(modified && edit.artwork ? QObject::tr("Save tags and artwork")
                                              : edit.artwork ? QObject::tr("Save artwork") : QObject::tr("Save tags"));
    };
    auto field = [&](QFormLayout *form, const QString &name, QString Track::*member) {
        auto *input = new QLineEdit(edit.track.*member);
        input->setMaxLength(1024);
        form->addRow(name, input);
        QObject::connect(input, &QLineEdit::textChanged, &dialog, [&, member](const QString &value) {
            edit.track.*member = value;
            update();
        });
        return input;
    };
    field(fields, QObject::tr("Title"), &Track::title)->setObjectName("songTitle");
    field(fields, QObject::tr("Artist"), &Track::artist);
    field(fields, QObject::tr("Album"), &Track::album);
    field(fields, QObject::tr("Album artist"), &Track::albumArtist);
    field(fields, QObject::tr("Genre"), &Track::genre);
    field(fields, QObject::tr("Date"), &Track::date)->setPlaceholderText(QObject::tr("YYYY or YYYY-MM-DD"));
    auto numberInput = [&](const QString &name, const QString &id, int Track::*member) {
        auto *input = new QSpinBox;
        input->setAccessibleName(name);
        input->setObjectName(id);
        input->setRange(0, maxPosition);
        input->setSpecialValueText(QObject::tr("None"));
        input->setValue(edit.track.*member);
        QObject::connect(input, &QSpinBox::valueChanged, &dialog, [&, member](int number) {
            edit.track.*member = number;
            update();
        });
        return input;
    };
    auto pair = [&](const QString &name, const QString &total, const QString &prefix, int Track::*number,
                    int Track::*count) {
        auto *row = new QHBoxLayout;
        row->addWidget(numberInput(name, prefix + "Number", number), 1);
        row->addWidget(label(QObject::tr("of")));
        row->addWidget(numberInput(total, prefix + "Total", count), 1);
        fields->addRow(name, row);
    };
    pair(QObject::tr("Disc"), QObject::tr("Disc total"), "disc", &Track::discNumber, &Track::discTotal);
    pair(QObject::tr("Track"), QObject::tr("Track total"), "track", &Track::trackNumber, &Track::trackTotal);
    field(sorting, QObject::tr("Title"), &Track::titleSort);
    field(sorting, QObject::tr("Artist"), &Track::artistSort);
    field(sorting, QObject::tr("Album"), &Track::albumSort);
    field(sorting, QObject::tr("Album artist"), &Track::albumArtistSort);
    auto *cover = new QVBoxLayout(art);
    auto *preview = label(QObject::tr("Choose a JPEG or PNG image up to 4 MiB and 4096 × 4096 pixels."));
    preview->setAlignment(Qt::AlignCenter);
    cover->addWidget(preview, 1);
    auto *choose = new QPushButton(QObject::tr("Choose front cover…"));
    auto *remove = new QPushButton(QObject::tr("Remove embedded front cover"));
    auto *reset = new QPushButton(QObject::tr("Discard artwork change"));
    remove->setObjectName("removeCover");
    remove->setEnabled(track.embeddedArt);
    reset->setEnabled(false);
    cover->addWidget(choose);
    cover->addWidget(remove);
    cover->addWidget(reset);
    QFutureWatcher<Cover> worker;
    QObject::connect(choose, &QPushButton::clicked, &dialog, [&] {
        QFileDialog picker(&dialog, QObject::tr("Choose front cover"), {},
                           QObject::tr("Images (*.png *.jpg *.jpeg *.PNG *.JPG *.JPEG)"));
        picker.setFileMode(QFileDialog::ExistingFile);
        picker.setSupportedSchemes({"file"});
        QObject::connect(&dialog, &QDialog::rejected, &picker, &QDialog::reject);
        if (picker.exec() != QDialog::Accepted || picker.selectedFiles().size() != 1) return;
        const auto path = picker.selectedFiles().first();
        edit.artwork.reset();
        save->setEnabled(false);
        tabs->setEnabled(false);
        preview->setText(QObject::tr("Reading image…"));
        worker.setFuture(QtConcurrent::run(loadCover, path));
    });
    QObject::connect(&worker, &QFutureWatcher<Cover>::finished, &dialog, [&] {
        tabs->setEnabled(true);
        auto result = worker.result();
        if (result.preview.isNull()) {
            preview->setText(QObject::tr("Choose a readable JPEG or PNG up to 4 MiB and 4096 × 4096 pixels."));
        } else {
            preview->setPixmap(QPixmap::fromImage(result.preview));
            edit.artwork = std::move(result.bytes);
        }
        reset->setEnabled(edit.artwork.has_value());
        update();
    });
    QObject::connect(remove, &QPushButton::clicked, &dialog, [&] {
        edit.artwork = QByteArray{};
        preview->setText(QObject::tr("The embedded front cover will be removed."));
        reset->setEnabled(true);
        update();
    });
    QObject::connect(reset, &QPushButton::clicked, &dialog, [&] {
        edit.artwork.reset();
        preview->setText(QObject::tr("No artwork changes."));
        reset->setEnabled(false);
        update();
    });
    layout->addWidget(warning);
    layout->addWidget(label(QObject::tr("Changes are written to the original MP3."), "muted"));
    layout->addWidget(actions);
    update();
    dialog.resize(440, dialog.sizeHint().height());
    if (dialog.exec() != QDialog::Accepted || !save->isEnabled()) return {};
    return edit;
}

std::optional<QString> renameTrackDialog(QWidget *parent, const Track &track) {
    if (track.isCue()) return {};
    const QFileInfo file(track.path);
    QDialog dialog(parent);
    auto *layout = body(&dialog, QObject::tr("Rename music file"));
    layout->addWidget(label(file.fileName(), "muted"));
    auto *row = new QHBoxLayout;
    auto *entry = new QLineEdit(file.completeBaseName());
    const auto suffix = '.' + file.suffix();
    row->addWidget(entry, 1);
    row->addWidget(label(suffix));
    layout->addLayout(row);
    layout->addWidget(label(QObject::tr("Adjacent lyrics files and playlist entries will keep the old name.")));
    auto *actions = buttons(&dialog, QDialogButtonBox::Cancel | QDialogButtonBox::Save);
    auto *save = actions->button(QDialogButtonBox::Save);
    save->setText(QObject::tr("Rename"));
    save->setEnabled(false);
    QObject::connect(entry, &QLineEdit::textChanged, &dialog, [&](const QString &name) {
        static const QRegularExpression invalid(R"([/\\:*?"<>|\x00-\x1F\x7F-\x9F])");
        save->setEnabled(!name.isEmpty() && !name.startsWith('.') && name.trimmed() == name &&
                         name != file.completeBaseName() && !name.contains(invalid) &&
                         QFile::encodeName(name + suffix).size() <= 255);
    });
    layout->addWidget(actions);
    entry->selectAll();
    dialog.resize(420, dialog.sizeHint().height());
    if (dialog.exec() != QDialog::Accepted || !save->isEnabled()) return {};
    return entry->text() + suffix;
}

}
