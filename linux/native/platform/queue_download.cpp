#include "queue_download.h"

#include "core/community.h"
#include "core/sources.h"
#include "download_segments.h"
#include "downloads.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFormLayout>
#include <QLabel>
#include <QListWidget>
#include <QPushButton>
#include <QSet>
#include <QVBoxLayout>

namespace videre {
namespace {

struct UpcomingSongs {
    Items songs;
    int total = 0;
    int available = 0;
    bool hasEditedCopies = false;
};

UpcomingSongs upcomingSongs(App &app, const Items &queue, int first) {
    auto &store = app.store();
    QSet<QString> instances;
    for (const auto &instance : store.instances())
        instances.insert(instance.id);
    QStringList keys;
    for (int i = first; i < queue.size(); ++i)
        if (queue.at(i).kind == Kind::Song)
            keys.append(queue.at(i).key());

    QSet<QString> reserved;
    QSet<QString> offline;
    QSet<QString> edited;
    const auto &sources = PlaybackSources::forApp(app);
    for (const auto &saved : store.itemsByKeys("downloads", keys)) {
        reserved.insert(saved.key());
        if (sources.download && sources.download(saved)) {
            if (saved.extra.value("sponsorSegmentsRemoved").toBool())
                edited.insert(saved.key());
            else
                offline.insert(saved.key());
        }
    }
    for (const auto &waiting : store.itemsByKeys("downloadQueue", keys))
        reserved.insert(waiting.key());

    const auto &community = CommunityServices::forApp(app);
    UpcomingSongs result;
    for (int i = first; i < queue.size(); ++i) {
        const auto &item = queue.at(i);
        if (item.kind != Kind::Song)
            continue;
        ++result.total;
        const auto key = item.key();
        if (offline.contains(key))
            ++result.available;
        if (edited.contains(key)) {
            if (sources.download && sources.download(item))
                ++result.available;
            else
                result.hasEditedCopies = true;
            continue;
        }
        const auto &extra = item.extra;
        if (reserved.contains(key) || !eligiblePublicDownload(item) || item.title.trimmed().isEmpty() ||
            extra.value("filtered").toBool() || extra.value("filterHide").toBool() ||
            (!item.instanceId.isEmpty() && !instances.contains(item.instanceId)) ||
            community.view(item, true).hidden)
            continue;
        reserved.insert(key);
        if (sources.localSong && sources.localSong(item)) {
            offline.insert(key);
            ++result.available;
            continue;
        }
        result.songs.append(item);
    }
    return result;
}

}

void downloadUpcoming(App &app, Downloads &downloads, QWidget *parent) {
    const auto queue = app.queue();
    const int first = app.currentIndex() + 1;
    if (first <= 0 || first >= queue.size())
        return app.notice(Downloads::tr("There are no upcoming songs in the queue."));
    if (!app.canSaveQueue())
        return app.notice(Downloads::tr("This queue is private or contains temporary files."));

    auto &store = app.store();
    const auto profile = store.profileId();
    QDialog dialog(parent);
    dialog.setWindowTitle(Downloads::tr("Download upcoming songs"));
    bool current = true;
    const auto invalidate = [&] {
        current = false;
        dialog.reject();
    };
    QObject::connect(&app, &App::queueChanged, &dialog, invalidate);
    QObject::connect(&app, &App::accountSessionChanged, &dialog, invalidate);
    QObject::connect(&store, &Store::profileAboutToChange, &dialog, invalidate);
    QObject::connect(&store, &Store::instancesChanged, &dialog, invalidate);
    QObject::connect(&CommunityServices::forApp(app), &CommunityServices::changed, &dialog, invalidate);
    QObject::connect(&store, &Store::settingChanged, &dialog, [&](const QString &key) {
        if (key == "incognito" || key == "rememberHistory" || key == "downloadWifiOnly" ||
            key == "sponsorBlock" || key == "sponsorBlockPolicies" || key == "downloadRemoveSponsors")
            invalidate();
    });
    const auto upcoming = upcomingSongs(app, queue, first);
    if (!current)
        return;
    auto status = Downloads::tr("%1 of %2 upcoming catalog songs available offline.")
                      .arg(upcoming.available)
                      .arg(upcoming.total);
    if (upcoming.hasEditedCopies)
        status += Downloads::tr(" Edited copies play only from Downloads.");
    if (upcoming.songs.isEmpty())
        return app.notice(Downloads::tr("%1 No new public songs to download.").arg(status));

    auto *layout = new QVBoxLayout(&dialog);
    auto *summary = new QLabel(status);
    summary->setObjectName("upcomingAvailability");
    summary->setWordWrap(true);
    layout->addWidget(summary);
    if (app.shuffled()) {
        auto *order = new QLabel(Downloads::tr("Shuffle is on. Downloads follow the displayed queue order."));
        order->setWordWrap(true);
        layout->addWidget(order);
    }
    auto *songs = new QListWidget;
    songs->setObjectName("upcomingSongs");
    songs->setAccessibleName(Downloads::tr("Songs to download"));
    songs->setUniformItemSizes(true);
    for (const auto &song : upcoming.songs) {
        const auto name =
            song.author.isEmpty() ? song.title : Downloads::tr("%1 — %2").arg(song.title, song.author);
        auto *row = new QListWidgetItem(name, songs);
        row->setCheckState(Qt::Checked);
    }
    layout->addWidget(songs);
    auto *form = new QFormLayout;
    auto *format = new QComboBox;
    format->setObjectName("upcomingFormat");
    format->addItem(Downloads::tr("Original audio"), "original");
    format->addItem("MP3", "mp3");
    format->addItem("Opus (Ogg)", "opus");
    format->addItem("M4A (AAC)", "m4a");
    format->setCurrentIndex(qMax(0, format->findData(store.setting("downloadMusicFormat"))));
    form->addRow(Downloads::tr("Audio format"), format);
    auto *quality = new QComboBox;
    quality->setObjectName("upcomingQuality");
    quality->addItem(Downloads::tr("Highest available"), int(MusicQuality::Highest));
    quality->addItem(Downloads::tr("Balanced (128 kb/s)"), int(MusicQuality::Balanced));
    quality->addItem(Downloads::tr("Data saver (64 kb/s)"), int(MusicQuality::DataSaver));
    quality->setCurrentIndex(qMax(0, quality->findData(store.setting("downloadMusicQuality"))));
    form->addRow(Downloads::tr("Audio quality"), quality);
    layout->addLayout(form);
    const auto updateQuality = [=] { quality->setEnabled(format->currentData().toString() != "original"); };
    QObject::connect(format, &QComboBox::currentIndexChanged, &dialog, updateQuality);
    updateQuality();
    const auto profileWifi = store.setting("downloadWifiOnly", false).toBool();
    auto *wifi = new QCheckBox(profileWifi ? Downloads::tr("Wi-Fi only (required by this profile)")
                                           : Downloads::tr("Download on Wi-Fi only"));
    wifi->setObjectName("upcomingWifiOnly");
    wifi->setChecked(profileWifi);
    wifi->setEnabled(!profileWifi);
    layout->addWidget(wifi);
    QCheckBox *sponsors = nullptr;
    if (!downloadSkipCategories(store).isEmpty()) {
        sponsors = new QCheckBox(Downloads::tr("Remove SponsorBlock segments in categories set to Skip"));
        sponsors->setObjectName("upcomingRemoveSponsors");
        sponsors->setChecked(QJsonValue::fromVariant(store.setting("downloadRemoveSponsors")).toBool());
        layout->addWidget(sponsors);
        auto *privacy = new QLabel(Downloads::tr(
            "This shares each song’s public video ID with SponsorBlock and re-encodes edited audio."));
        privacy->setWordWrap(true);
        layout->addWidget(privacy);
    }
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Cancel);
    auto *download = buttons->addButton(Downloads::tr("Download"), QDialogButtonBox::AcceptRole);
    download->setObjectName("confirmUpcoming");
    layout->addWidget(buttons);
    QObject::connect(buttons, &QDialogButtonBox::accepted, &dialog, &QDialog::accept);
    QObject::connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
    QObject::connect(songs, &QListWidget::itemChanged, &dialog, [=] {
        for (int i = 0; i < songs->count(); ++i) {
            if (songs->item(i)->checkState() == Qt::Checked)
                return download->setEnabled(true);
        }
        download->setEnabled(false);
    });
    if (dialog.exec() != QDialog::Accepted || !current || profile != store.profileId() || !app.canSaveQueue())
        return;
    Items selected;
    for (int i = 0; i < songs->count(); ++i)
        if (songs->item(i)->checkState() == Qt::Checked)
            selected.append(upcoming.songs.at(i));
    if (selected.isEmpty())
        return;
    const auto rate =
        quality->isEnabled() ? MusicQuality(quality->currentData().toInt()) : MusicQuality::Highest;
    downloads.enqueueUpcoming(profile, selected, format->currentData().toString(), rate,
                              !profileWifi && wifi->isChecked(), sponsors && sponsors->isChecked());
}

}
