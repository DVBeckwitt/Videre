#include "downloads.h"
#include "download_storage.h"

#include <QCheckBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QComboBox>
#include <QFileDialog>
#include <QFileInfo>
#include <QFormLayout>
#include <QHeaderView>
#include <QLabel>
#include <QLineEdit>
#include <QMenu>
#include <QMessageBox>
#include <QPushButton>
#include <QRegularExpression>
#include <QSortFilterProxyModel>
#include <QTableView>
#include <QToolButton>
#include <QVBoxLayout>
#include <stdexcept>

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
    for (auto *choice : {container, music})
        choice->setCurrentIndex(qMax(0, choice->findData(store.setting(choice->objectName()))));
    auto *description = new QLabel(
        Downloads::tr("Format changes apply to new downloads. MP4 and WebM require compatible tracks. "
                      "Audio conversion needs FFmpeg and may reduce sound quality."));
    description->setWordWrap(true);
    layout->addRow(description);
    auto *resume = new QCheckBox(Downloads::tr("Resume interrupted public downloads on startup"));
    resume->setObjectName("resumeDownloads");
    resume->setChecked(store.setting("resumeDownloads", true).toBool());
    layout->addRow(resume);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Save | QDialogButtonBox::Cancel);
    layout->addRow(buttons);
    QObject::connect(buttons, &QDialogButtonBox::accepted, &dialog, &QDialog::accept);
    QObject::connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
    QObject::connect(&store, &Store::profileAboutToChange, &dialog, &QDialog::reject);
    if (dialog.exec() == QDialog::Accepted) {
        for (auto *choice : {container, music}) {
            if (store.profileId() != profile || !saveOption(app, choice->objectName(), choice->currentData()))
                return;
        }
        if (store.profileId() == profile)
            saveOption(app, "resumeDownloads", resume->isChecked());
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
    menu->addAction(Downloads::tr("Download options…"), page, [=, &app] { editOptions(app, page); })
        ->setObjectName("downloadOptions");
    menu->addAction(Downloads::tr("Manage storage…"), page, [=, &app] { manageDownloads(app, *model, page); })
        ->setObjectName("manageDownloads");
    more->setMenu(menu);
    header->addWidget(more);
    layout->addLayout(header);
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
    auto *exportFile = new QPushButton(Downloads::tr("Export…"));
    auto *remove = new QPushButton(Downloads::tr("Remove"));
    for (auto *button : {play, queue, pause, exportFile})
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
    QObject::connect(exportFile, &QPushButton::clicked, page, [=] {
        const QPersistentModelIndex index(selected());
        const auto item = model->media(index.row());
        auto name = item.title;
        name.replace(QRegularExpression("[^\\p{L}\\p{N} ._-]"), "_");
        name = name.trimmed().left(100) + "." + QFileInfo(item.url.toLocalFile()).suffix();
        const auto file = QFileDialog::getSaveFileName(page, Downloads::tr("Export download"), name);
        if (index.isValid() && !file.isEmpty())
            model->exportMedia(index.row(), file);
    });
    QObject::connect(pause, &QPushButton::clicked, page, [=] { model->togglePaused(selected().row()); });
    QObject::connect(remove, &QPushButton::clicked, page, [=] {
        const QPersistentModelIndex index(selected());
        if (QMessageBox::question(page, Downloads::tr("Remove download"),
                                  Downloads::tr("Delete this offline copy and any partial download?"),
                                  QMessageBox::Yes | QMessageBox::No, QMessageBox::No) == QMessageBox::Yes &&
            index.isValid())
            model->remove(index.row());
    });
    const auto playSelected = [=, &app](bool append) {
        const auto item = model->media(selected().row());
        if (item.url.isEmpty())
            app.notice(Downloads::tr("The saved file is unavailable."));
        else if (append)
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
