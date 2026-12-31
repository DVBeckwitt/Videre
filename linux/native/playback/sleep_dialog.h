#pragma once

#include "core/app.h"
#include "sleep_timer.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFormLayout>
#include <QLabel>
#include <QPushButton>
#include <QSpinBox>
#include <QVBoxLayout>

namespace videre {

inline void openSleepDialog(QWidget *host, App &app, PlaybackSleepTimer &timer) {
    const auto unavailable = [](const PlayerState &current) {
        return current.casting || current.status == PlaybackStatus::Stopped ||
               current.status == PlaybackStatus::Error ||
               (!current.item.live && current.durationMs > 0 && current.positionMs >= current.durationMs);
    };
    const auto &state = app.state();
    if (!host || unavailable(state))
        return;
    auto *existing = host->findChild<QDialog *>("sleepDialog", Qt::FindDirectChildrenOnly);
    if (existing && existing->isVisible()) {
        existing->raise();
        existing->activateWindow();
        return;
    }

    const bool music = !state.item.live &&
                       (state.item.kind == Kind::LocalAudio || state.item.kind == Kind::Song);
    const bool finite = !state.item.live && state.durationMs > state.positionMs;
    auto *dialog = new QDialog(host);
    dialog->setObjectName("sleepDialog");
    dialog->setWindowTitle(QObject::tr("Sleep timer"));
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    auto *layout = new QVBoxLayout(dialog);
    auto *form = new QFormLayout;
    form->setRowWrapPolicy(QFormLayout::WrapLongRows);
    form->setFieldGrowthPolicy(QFormLayout::AllNonFixedFieldsGrow);
    layout->addLayout(form);

    enum Mode { Time, Tracks, End };
    auto *mode = new QComboBox(dialog);
    mode->setObjectName("sleepMode");
    mode->addItem(QObject::tr("After a set time"), Time);
    if (music)
        mode->addItem(QObject::tr("After a number of songs"), Tracks);
    if (finite)
        mode->addItem(music ? QObject::tr("At the end of this song")
                            : QObject::tr("At the end of this item"), End);
    form->addRow(QObject::tr("When"), mode);
    form->setRowVisible(mode, mode->count() > 1);

    auto *minutes = new QSpinBox(dialog);
    minutes->setObjectName("sleepMinutes");
    minutes->setRange(1, 360);
    minutes->setValue(music ? 30 : 5);
    form->addRow(QObject::tr("Minutes"), minutes);
    auto *tracks = new QSpinBox(dialog);
    tracks->setObjectName("sleepTracks");
    tracks->setRange(1, 30);
    tracks->setValue(3);
    form->addRow(QObject::tr("Songs"), tracks);

    auto *finish = new QCheckBox(QObject::tr("Finish the song"), dialog);
    finish->setObjectName("sleepFinishSong");
    layout->addWidget(finish);
    auto *fade = new QCheckBox(QObject::tr("Fade out over the last minute"), dialog);
    fade->setObjectName("sleepFade");
    fade->setVisible(music);
    layout->addWidget(fade);
    auto *stop = new QCheckBox(QObject::tr("Stop playback when time runs out"), dialog);
    stop->setObjectName("sleepStopPlayback");
    stop->setChecked(state.hasVideo);
    layout->addWidget(stop);
    auto *hint = new QLabel(dialog);
    hint->setWordWrap(true);
    layout->addWidget(hint);

    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Ok | QDialogButtonBox::Cancel, dialog);
    auto *set = buttons->button(QDialogButtonBox::Ok);
    set->setObjectName("sleepSet");
    set->setText(QObject::tr("Set timer"));
    set->setDefault(true);
    buttons->button(QDialogButtonBox::Cancel)->setObjectName("sleepDismiss");
    layout->addWidget(buttons);

    const auto refresh = [=] {
        const int selected = mode->currentData().toInt();
        form->setRowVisible(minutes, selected == Time);
        form->setRowVisible(tracks, selected == Tracks);
        finish->setVisible(music && selected == Time);
        stop->setVisible(!music && selected == Time);
        if (selected == Tracks)
            hint->setText(QObject::tr("Each completed play counts, including repeats. "
                                      "Skips keep the count unchanged."));
        else if (selected == Time && music && finish->isChecked())
            hint->setText(QObject::tr("The song playing when time runs out will finish "
                                      "before playback pauses."));
        else if (selected == Time && !music)
            hint->setText(QObject::tr("Leave unchecked to pause playback."));
        else
            hint->clear();
        hint->setVisible(!hint->text().isEmpty());
        dialog->adjustSize();
    };
    QObject::connect(mode, &QComboBox::currentIndexChanged, dialog, refresh);
    QObject::connect(finish, &QCheckBox::toggled, dialog, refresh);
    QObject::connect(buttons, &QDialogButtonBox::accepted, dialog, &QDialog::accept);
    QObject::connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    QObject::connect(dialog, &QDialog::accepted, &timer, [=, &timer] {
        const int selected = mode->currentData().toInt();
        const bool fadeOut = music && fade->isChecked();
        if (selected == Tracks)
            timer.startTracks(tracks->value(), fadeOut);
        else if (selected == End)
            timer.atEnd(fadeOut);
        else
            timer.startTime(minutes->value(), music && finish->isChecked(), fadeOut,
                            !music && stop->isChecked());
    });
    QObject::connect(&app, &App::playRequested, dialog, &QDialog::reject);
    QObject::connect(&app, &App::stopRequested, dialog, &QDialog::reject);
    QObject::connect(&app.store(), &Store::profileAboutToChange, dialog, &QDialog::reject);
    QObject::connect(&app, &QObject::destroyed, dialog, &QDialog::reject);
    QObject::connect(&timer, &QObject::destroyed, dialog, &QDialog::reject);
    QObject::connect(&app, &App::stateChanged, dialog, [dialog, unavailable](const PlayerState &current) {
        if (unavailable(current))
            dialog->reject();
    });
    refresh();
    dialog->open();
}

}
