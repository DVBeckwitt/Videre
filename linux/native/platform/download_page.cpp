#include "downloads.h"
#include "download_storage.h"
#include "playlist_offline.h"
#include "queue_download.h"
#include "download_segments.h"

#include <QCheckBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QComboBox>
#include <QFileDialog>
#include <QFileInfo>
#include <QFormLayout>
#include <QHeaderView>
#include <QInputDialog>
#include <QLabel>
#include <QLineEdit>
#include <QMenu>
#include <QMessageBox>
#include <QPushButton>
#include <QRegularExpression>
#include <QSortFilterProxyModel>
#include <QTableView>
#include <QSpinBox>
#include <limits>
#include <QToolButton>
#include <QVBoxLayout>
#include <stdexcept>
#include <utility>

namespace videre {
namespace {

bool saveOption(App &app, const QString &name, const QVariant &value) {
    try {
        app.store().setSetting(name, value);
        return true;
    } catch (const std::runtime_error &) {
        app.notice(Downloads::tr("Could not save download options. Check available storage."));
        return false;
    }
}

void editOptions(App &app, QWidget *parent) {
    auto &store = app.store();
    const auto profile = store.profileId();
    QDialog dialog(parent);
    dialog.setWindowTitle(Downloads::tr("Download options"));
    auto *layout = new QFormLayout(&dialog);
    auto *container = new QComboBox;
    container->setObjectName("downloadVideoContainer");
    container->addItem(Downloads::tr("Matroska (MKV)"), "mkv");
    container->addItem("MP4", "mp4");
    container->addItem("WebM", "webm");
    layout->addRow(Downloads::tr("Separate video and audio tracks"), container);
    auto *music = new QComboBox;
    music->setObjectName("downloadMusicFormat");
    music->addItem(Downloads::tr("Original audio"), "original");
    music->addItem("MP3", "mp3");
    music->addItem("Opus (Ogg)", "opus");
    music->addItem("M4A (AAC)", "m4a");
    layout->addRow(Downloads::tr("Music and audio-only downloads"), music);
    auto *quality = new QComboBox;
    quality->setObjectName("downloadMusicQuality");
    quality->addItem(Downloads::tr("Highest available"), int(MusicQuality::Highest));
    quality->addItem(Downloads::tr("Balanced (128 kb/s)"), int(MusicQuality::Balanced));
    quality->addItem(Downloads::tr("Data saver (64 kb/s)"), int(MusicQuality::DataSaver));
    layout->addRow(Downloads::tr("MP3, M4A and Opus quality"), quality);
    for (auto *choice : {container, music, quality})
        choice->setCurrentIndex(qMax(0, choice->findData(store.setting(choice->objectName()))));
    auto *description = new QLabel(
        Downloads::tr("Format changes apply to new downloads. MP4 and WebM require compatible tracks. "
                      "Audio conversion needs FFmpeg and may reduce sound quality."));
    description->setWordWrap(true);
    layout->addRow(description);
    QList<QCheckBox *> options;
    const auto option = [&](const QString &key, const QString &text, bool defaultValue = false) {
        auto *box = new QCheckBox(text);
        box->setObjectName(key);
        const auto value = store.setting(key, defaultValue);
        box->setChecked(key == "downloadRemoveSponsors" || key == "downloadTransferNotifications"
                            ? QJsonValue::fromVariant(value).toBool()
                            : value.toBool());
        layout->addRow(box);
        options.append(box);
    };
    option("downloadRemoveSponsors",
           Downloads::tr("Remove SponsorBlock segments from new public audio downloads"));
    auto *sponsors = options.last();
    auto *consent =
        new QLabel(Downloads::tr("Requires SponsorBlock and at least one category set to Skip. "
                                 "Sends the public video ID to SponsorBlock. Edited audio is re-encoded."));
    consent->setWordWrap(true);
    layout->addRow(consent);
    const auto enableSponsorRemoval = [&store, sponsors] {
        sponsors->setEnabled(!downloadSkipCategories(store).isEmpty() || sponsors->isChecked());
    };
    enableSponsorRemoval();
    QObject::connect(&store, &Store::settingChanged, &dialog, [enableSponsorRemoval](const QString &name) {
        if (name == "sponsorBlock" || name == "sponsorBlockPolicies" || name == "incognito")
            enableSponsorRemoval();
    });
    option("downloadWifiOnly", Downloads::tr("Download only on Wi-Fi"));
    option("downloadChargingOnly", Downloads::tr("Download only on external power"));
    option("resumeDownloads", Downloads::tr("Resume interrupted public downloads on startup"), true);
    option("downloadTransferNotifications",
           Downloads::tr("Show progress and failures in desktop notifications"));
    auto *quota = new QSpinBox;
    quota->setObjectName("downloadQuotaMiB");
    quota->setRange(0, std::numeric_limits<int>::max());
    quota->setSuffix(" MiB");
    quota->setSpecialValueText(Downloads::tr("Unlimited"));
    quota->setValue(store.setting("downloadQuotaMiB", 0).toInt());
    layout->addRow(Downloads::tr("Storage limit for this profile"), quota);
    auto *scope =
        new QLabel(Downloads::tr("Counts saved and partial downloads. Imports and temporary conversion files "
                                 "are excluded. No files are removed automatically."));
    scope->setWordWrap(true);
    layout->addRow(scope);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Save | QDialogButtonBox::Cancel);
    layout->addRow(buttons);
    QObject::connect(buttons, &QDialogButtonBox::accepted, &dialog, &QDialog::accept);
    QObject::connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
    QObject::connect(&store, &Store::profileAboutToChange, &dialog, &QDialog::reject);
    if (dialog.exec() == QDialog::Accepted) {
        for (auto *choice : {container, music, quality}) {
            if (store.profileId() != profile || !saveOption(app, choice->objectName(), choice->currentData()))
                return;
        }
        for (auto *box : std::as_const(options)) {
            if (store.profileId() != profile || !saveOption(app, box->objectName(), box->isChecked()))
                return;
        }
        if (store.profileId() == profile)
            saveOption(app, quota->objectName(), quota->value());
    }
}

void downloadQueue(App &app, Downloads &model, QWidget *parent) {
    const auto profile = app.store().profileId();
    const auto queue = app.queue();
    QMessageBox confirm(QMessageBox::Question, Downloads::tr("Download playback queue"),
                        Downloads::tr("Download videos and songs from this queue of %1? "
                                      "Existing downloads, local files and live streams will be skipped.")
                            .arg(queue.size()),
                        QMessageBox::Yes | QMessageBox::No, parent);
    confirm.setDefaultButton(QMessageBox::No);
    QObject::connect(&app.store(), &Store::profileAboutToChange, &confirm, &QDialog::reject);
    QObject::connect(&app, &App::queueChanged, &confirm, &QDialog::reject);
    if (confirm.exec() == QMessageBox::Yes)
        model.enqueueBatch(profile, queue);
}

}

QWidget *createDownloadsPage(App &app, QWidget *parent) {
    using State = Downloads::State;
    using VideoMode = Downloads::VideoMode;
    auto *page = new QWidget(parent);
    auto *model = new Downloads(app, page);
    auto *offline = new PlaylistOffline(app, *model);
    auto *filter = new QSortFilterProxyModel(page);
    filter->setSourceModel(model);
    filter->setFilterCaseSensitivity(Qt::CaseInsensitive);
    auto *layout = new QVBoxLayout(page);
    auto *header = new QHBoxLayout;
    auto *title = new QLabel(Downloads::tr("Downloads"));
    title->setObjectName("title");
    header->addWidget(title);
    auto *search = new QLineEdit;
    search->setClearButtonEnabled(true);
    search->setPlaceholderText(Downloads::tr("Find a download"));
    header->addWidget(search, 1);
    auto *mode = new QComboBox;
    mode->setObjectName("downloadVideoMode");
    mode->setAccessibleName(Downloads::tr("Format for new video downloads"));
    mode->setToolTip(Downloads::tr("For new videos, prefer the best or lowest available resolution. "
                                   "Audio only requires a separate audio track."));
    mode->addItem(Downloads::tr("Best video"), int(VideoMode::Best));
    mode->addItem(Downloads::tr("Smaller video"), int(VideoMode::Smaller));
    mode->addItem(Downloads::tr("Audio only"), int(VideoMode::AudioOnly));
    const auto updateMode = [mode, &app] {
        const auto selected = Downloads::videoMode(app.store().setting("downloadVideoMode").toInt());
        mode->setCurrentIndex(mode->findData(int(selected)));
    };
    QObject::connect(&app.store(), &Store::profileChanged, mode, updateMode);
    QObject::connect(mode, &QComboBox::activated, page, [mode, &app, updateMode] {
        if (!saveOption(app, "downloadVideoMode", mode->currentData()))
            updateMode();
    });
    updateMode();
    header->addWidget(mode);
    auto *add = new QPushButton(Downloads::tr("Import…"));
    header->addWidget(add);
    auto *more = new QToolButton;
    more->setText(Downloads::tr("More"));
    more->setAccessibleName(Downloads::tr("Download actions"));
    more->setPopupMode(QToolButton::InstantPopup);
    auto *menu = new QMenu(more);
    auto *batch = menu->addAction(Downloads::tr("Download playback queue…"), page,
                                  [=, &app] { downloadQueue(app, *model, page); });
    batch->setObjectName("downloadQueue");
    batch->setEnabled(!app.queue().isEmpty());
    QObject::connect(&app, &App::queueChanged, batch,
                     [=, &app] { batch->setEnabled(!app.queue().isEmpty()); });
    const auto upcoming = [=, &app] { downloadUpcoming(app, *model, page->window()); };
    menu->addAction(Downloads::tr("Download upcoming songs…"), page, upcoming)
        ->setObjectName("downloadUpcoming");
    QObject::connect(&app, &App::windowRequested, page, [upcoming](const QString &action) {
        if (action == "download-upcoming")
            upcoming();
    });
    menu->addAction(Downloads::tr("Offline playlists…"), page, [=] { offline->manage(page); })
        ->setObjectName("offlinePlaylists");
    menu->addAction(Downloads::tr("Download options…"), page, [=, &app] { editOptions(app, page); })
        ->setObjectName("downloadOptions");
    menu->addAction(Downloads::tr("Manage storage…"), page, [=, &app] { manageDownloads(app, *model, page); })
        ->setObjectName("manageDownloads");
    more->setMenu(menu);
    header->addWidget(more);
    layout->addLayout(header);
    auto *waiting = new QLabel;
    waiting->setWordWrap(true);
    waiting->setTextFormat(Qt::PlainText);
    const auto showReason = [waiting, model] {
        waiting->setText(model->waitingReason());
        waiting->setVisible(!waiting->text().isEmpty());
    };
    QObject::connect(model, &Downloads::waitingReasonChanged, waiting, showReason);
    showReason();
    layout->addWidget(waiting);
    auto *table = new QTableView;
    table->setObjectName("downloadsTable");
    table->setAccessibleName(Downloads::tr("Downloads"));
    table->setModel(filter);
    table->setSelectionBehavior(QAbstractItemView::SelectRows);
    table->setSelectionMode(QAbstractItemView::SingleSelection);
    table->setShowGrid(false);
    table->setAlternatingRowColors(true);
    table->setWordWrap(false);
    table->verticalHeader()->hide();
    table->verticalHeader()->setDefaultSectionSize(table->fontMetrics().lineSpacing() * 3);
    table->horizontalHeader()->setSectionResizeMode(Downloads::Title, QHeaderView::Stretch);
    table->horizontalHeader()->resizeSection(
        Downloads::Status, table->fontMetrics().horizontalAdvance(Downloads::tr("Available offline")) + 24);
    table->horizontalHeader()->resizeSection(
        Downloads::Size, table->fontMetrics().horizontalAdvance("999 MiB / 999 MiB") + 24);
    layout->addWidget(table, 1);
    auto *message = new QLabel;
    message->setTextFormat(Qt::PlainText);
    message->setWordWrap(true);
    layout->addWidget(message);
    auto *actions = new QHBoxLayout;
    auto *play = new QPushButton(Downloads::tr("Play"));
    play->setObjectName("primary");
    auto *queue = new QPushButton(Downloads::tr("Add to queue"));
    auto *pause = new QPushButton;
    auto *retryFull = new QPushButton(Downloads::tr("Retry without SponsorBlock"));
    retryFull->setObjectName("retryWithoutSponsorBlock");
    auto *exportFile = new QPushButton(Downloads::tr("Export…"));
    auto *remove = new QPushButton(Downloads::tr("Remove"));
    for (auto *button : {play, queue, pause, retryFull, exportFile})
        actions->addWidget(button);
    actions->addStretch();
    actions->addWidget(remove);
    layout->addLayout(actions);

    const auto selected = [=] { return filter->mapToSource(table->currentIndex()); };
    const auto update = [=] {
        const int row = selected().row();
        const auto state = row >= 0 ? model->state(row) : State::Queued;
        const bool ready = row >= 0 && state == State::Ready;
        play->setEnabled(ready);
        queue->setEnabled(ready);
        exportFile->setEnabled(ready);
        remove->setEnabled(row >= 0);
        pause->setEnabled(model->canToggle(row));
        retryFull->setVisible(model->canRetryWithoutSponsorBlock(row));
        pause->setText(state == State::Paused   ? Downloads::tr("Resume")
                       : state == State::Failed ? Downloads::tr("Retry")
                                                : Downloads::tr("Pause"));
        if (!model->rowCount())
            message->setText(Downloads::tr(
                "Download a video, song or podcast episode to play it offline, or import a media file."));
        else if (!filter->rowCount())
            message->setText(Downloads::tr("No matching downloads."));
        else if (state == State::Failed)
            message->setText(selected().data(Qt::ToolTipRole).toString());
        else
            message->clear();
        message->setVisible(!message->text().isEmpty());
    };
    QObject::connect(search, &QLineEdit::textChanged, filter, &QSortFilterProxyModel::setFilterFixedString);
    QObject::connect(table->selectionModel(), &QItemSelectionModel::currentChanged, page, update);
    QObject::connect(filter, &QAbstractItemModel::dataChanged, page, update);
    QObject::connect(filter, &QAbstractItemModel::modelReset, page, update);
    QObject::connect(filter, &QAbstractItemModel::rowsInserted, page, update);
    QObject::connect(filter, &QAbstractItemModel::rowsRemoved, page, update);
    QObject::connect(model, &QAbstractItemModel::modelReset, search, &QLineEdit::clear);
    QObject::connect(add, &QPushButton::clicked, page, [=, &app] {
        const auto profile = app.store().profileId();
        const auto file = QFileDialog::getOpenFileName(page, Downloads::tr("Import audio or video"));
        if (!file.isEmpty() && profile == app.store().profileId())
            model->importMedia(file);
    });
    QObject::connect(exportFile, &QPushButton::clicked, page, [=, &app] {
        const QPersistentModelIndex index(selected());
        const auto item = model->mediaForAction(index.row());
        if (item.url.isEmpty())
            return;
        auto name = item.title;
        name.replace(QRegularExpression("[^\\p{L}\\p{N} ._-]"), "_");
        const QString original = QFileInfo(item.url.toLocalFile()).suffix().toLower();
        QString extension = original;
        if (item.kind == Kind::Song) {
            QStringList options{Downloads::tr("Saved format (.%1)").arg(original)};
            QStringList suffixes{original};
            for (const auto &suffix : {QStringLiteral("mp3"), QStringLiteral("m4a"), QStringLiteral("ogg")}) {
                if (suffix == original)
                    continue;
                options.append(suffix == "ogg" ? Downloads::tr("Opus (.ogg)") : suffix.toUpper());
                suffixes.append(suffix);
            }
            bool ok;
            const auto choice = QInputDialog::getItem(page, Downloads::tr("Export audio"),
                                                      Downloads::tr("File format"), options, 0, false, &ok);
            if (!ok || !index.isValid() || !options.contains(choice))
                return;
            extension = suffixes.at(options.indexOf(choice));
        }
        name = name.trimmed().left(100) + "." + extension;
        const auto filter = Downloads::tr("Media (*.%1)").arg(extension);
        const auto options = extension == original ? QFileDialog::Options{}
                                                   : QFileDialog::Options(QFileDialog::DontConfirmOverwrite);
        const auto file = QFileDialog::getSaveFileName(page, Downloads::tr("Export download"), name, filter,
                                                       nullptr, options);
        if (index.isValid() && !file.isEmpty()) {
            const auto suffix = QFileInfo(file).suffix();
            if (suffix.compare(extension, Qt::CaseInsensitive) != 0) {
                app.notice(Downloads::tr("Choose a name ending in .%1.").arg(extension));
                return;
            }
            model->exportMedia(index.row(), file);
        }
    });
    QObject::connect(pause, &QPushButton::clicked, page, [=] { model->togglePaused(selected().row()); });
    QObject::connect(retryFull, &QPushButton::clicked, page,
                     [=] { model->retryWithoutSponsorBlock(selected().row()); });
    QObject::connect(remove, &QPushButton::clicked, page, [=] {
        const QPersistentModelIndex index(selected());
        if (QMessageBox::question(page, Downloads::tr("Remove download"),
                                  Downloads::tr("Delete this offline copy and any partial download?"),
                                  QMessageBox::Yes | QMessageBox::No, QMessageBox::No) == QMessageBox::Yes &&
            index.isValid())
            model->remove(index.row());
    });
    const auto playSelected = [=, &app](bool append) {
        const auto item = model->mediaForAction(selected().row());
        if (item.url.isEmpty())
            return;
        if (append)
            app.enqueue(item);
        else
            app.play(item);
    };
    QObject::connect(play, &QPushButton::clicked, page, [=] { playSelected(false); });
    QObject::connect(queue, &QPushButton::clicked, page, [=] { playSelected(true); });
    QObject::connect(table, &QTableView::activated, page, [=] {
        if (play->isEnabled())
            playSelected(false);
        else if (pause->isEnabled())
            pause->click();
    });
    update();
    return page;
}

}
