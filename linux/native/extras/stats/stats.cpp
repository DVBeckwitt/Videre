// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#include "stats.h"
#include "panel.h"
#include "core/durable.h"
#include "recommendations/ratings.h"

#include <QComboBox>
#include <QCoreApplication>
#include <QDialogButtonBox>
#include <QLabel>
#include <QMainWindow>
#include <QPointer>
#include <QPushButton>
#include <QVBoxLayout>

namespace videre {
namespace {

class ListeningController final : public QObject {
    Q_DECLARE_TR_FUNCTIONS(ListeningController)
public:
    ListeningController(App &application, QMainWindow &mainWindow)
        : QObject(&mainWindow), app(application), window(mainWindow), store(application.store()) {
        connect(&app, &App::windowRequested, this, [this](const QString &action) {
            if (action != "music-stats" || !available())
                return;
            if (!panel) {
                panel = new listening::Panel(app, &window);
                connect(panel, &QDialog::finished, this, [this] { panel.clear(); });
            }
            panel->show();
            panel->raise();
            panel->activateWindow();
        });
        connect(&app, &App::musicRatingRequested, this, &ListeningController::rate);
        connect(&app, &App::musicListeningRecorded, this, [this](const MediaItem &item) {
            listening::record(store, item);
        });
        connect(&store, &Store::profileAboutToChange, this, &ListeningController::close);
        connect(&store, &Store::settingChanged, this, [this](const QString &key) {
            if (key == "incognito" && store.setting(key, false).toBool())
                close();
        });
    }

private:
    bool available() const {
        if (!store.setting("incognito", false).toBool())
            return true;
        app.notice(tr("Leave private browsing to view Music history or change ratings."));
        return false;
    }

    void close() {
        if (rating)
            rating->reject();
        if (panel)
            panel->reject();
    }

    void rate(const MediaItem &item) {
        if ((item.kind != Kind::Song && item.kind != Kind::LocalAudio) || item.live ||
            !validRecordingId(item.id) || !available())
            return;
        if (rating)
            rating->reject();
        const auto profile = store.profileId();
        auto *dialog = new QDialog(panel ? static_cast<QWidget *>(panel.data()) : &window);
        dialog->setObjectName("recordingRating");
        dialog->setWindowTitle(tr("Rate recording"));
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        auto *layout = new QVBoxLayout(dialog);
        auto *title = new QLabel(item.title);
        title->setTextFormat(Qt::PlainText);
        title->setWordWrap(true);
        layout->addWidget(title);
        auto *stars = new QComboBox;
        stars->setObjectName("stars");
        stars->setAccessibleName(tr("Recording rating"));
        stars->addItem(tr("Unrated"));
        for (int i = 1; i <= 5; ++i)
            stars->addItem(QString::number(i) + "   " + QString(i, QChar(0x2605)));
        stars->setCurrentIndex(recordingRatings(store).value(item.id));
        layout->addWidget(stars);
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Save | QDialogButtonBox::Cancel);
        layout->addWidget(buttons);
        connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
        connect(buttons, &QDialogButtonBox::accepted, dialog,
                [this, dialog, profile, id = item.id, restricted = restrictedPlaybackOrigin(item), stars] {
            if (dialog != rating || store.profileId() != profile || !available())
                return;
            if (setRecordingRating(store, id, stars->currentIndex(), restricted))
                dialog->accept();
            else
                app.notice(tr("The recording rating limit has been reached."));
        });
        connect(dialog, &QDialog::finished, this, [this] { rating.clear(); });
        rating = dialog;
        dialog->open();
    }

    App &app;
    QMainWindow &window;
    Store &store;
    QPointer<listening::Panel> panel;
    QPointer<QDialog> rating;
};

}

void installStats(App &app, QMainWindow &window) {
    new ListeningController(app, window);
}

}
