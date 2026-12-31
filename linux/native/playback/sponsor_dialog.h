#pragma once

#include "segments.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFormLayout>
#include <QLabel>
#include <QMap>
#include <QPushButton>
#include <QScrollArea>
#include <QSignalBlocker>
#include <QVBoxLayout>

namespace videre {

inline void openSponsorDialog(QWidget *host, App &app) {
    if (!host)
        return;
    auto *existing = host->findChild<QDialog *>("sponsorDialog", Qt::FindDirectChildrenOnly);
    if (existing && existing->isVisible()) {
        existing->raise();
        existing->activateWindow();
        return;
    }

    auto &store = app.store();
    const auto profile = store.profileId();
    auto *dialog = new QDialog(host);
    dialog->setObjectName("sponsorDialog");
    dialog->setWindowTitle(QObject::tr("SponsorBlock"));
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    auto *layout = new QVBoxLayout(dialog);
    auto *enabled = new QCheckBox(QObject::tr("Use SponsorBlock"), dialog);
    enabled->setObjectName("sponsorEnabled");
    layout->addWidget(enabled);
    auto *disclosure = new QLabel(
        QObject::tr("Videre sends the video ID and selected categories to SponsorBlock "
                    "to find community-marked segments in videos and songs."), dialog);
    disclosure->setWordWrap(true);
    layout->addWidget(disclosure);
    auto *privacy = new QLabel(QObject::tr("Lookups are paused in incognito mode."), dialog);
    privacy->setObjectName("sponsorPrivacy");
    privacy->setWordWrap(true);
    layout->addWidget(privacy);

    auto *scroll = new QScrollArea(dialog);
    scroll->setFrameShape(QFrame::NoFrame);
    scroll->setWidgetResizable(true);
    scroll->setSizeAdjustPolicy(QAbstractScrollArea::AdjustToContents);
    auto *rows = new QWidget;
    auto *form = new QFormLayout(rows);
    form->setContentsMargins(0, 0, 0, 0);
    form->setRowWrapPolicy(QFormLayout::WrapLongRows);
    form->setFieldGrowthPolicy(QFormLayout::AllNonFixedFieldsGrow);
    form->setLabelAlignment(Qt::AlignLeft | Qt::AlignVCenter);
    QMap<QString, QComboBox *> controls;
    for (const auto &category : sponsorCategories()) {
        auto *choice = new QComboBox(rows);
        choice->setObjectName("sponsorPolicy_" + category.id);
        choice->setAccessibleName(category.title);
        choice->setAccessibleDescription(category.description);
        choice->setToolTip(category.description);
        choice->addItem(QObject::tr("Never skip"), int(SponsorPolicy::Off));
        choice->addItem(QObject::tr("Ask to skip"), int(SponsorPolicy::Prompt));
        choice->addItem(QObject::tr("Skip automatically"), int(SponsorPolicy::Skip));
        auto *label = new QLabel(category.title, rows);
        label->setWordWrap(true);
        label->setToolTip(category.description);
        label->setBuddy(choice);
        form->addRow(label, choice);
        controls.insert(category.id, choice);
        QObject::connect(choice, &QComboBox::currentIndexChanged, &store,
                         [choice, &store, profile, id = category.id](int index) {
            if (index >= 0 && store.profileId() == profile)
                setSponsorPolicy(store, id, SponsorPolicy(choice->currentData().toInt()));
        });
    }
    scroll->setWidget(rows);
    layout->addWidget(scroll, 1);

    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close, dialog);
    auto *reset = buttons->addButton(QObject::tr("Reset categories"), QDialogButtonBox::ResetRole);
    reset->setObjectName("sponsorDefaults");
    layout->addWidget(buttons);
    const auto refresh = [=, &store] {
        const QSignalBlocker blocker(enabled);
        const bool active = store.setting("sponsorBlock", false).toBool();
        enabled->setChecked(active);
        rows->setEnabled(active);
        privacy->setVisible(store.setting("incognito", false).toBool());
        const auto policies = sponsorPolicies(store);
        bool customized = false;
        for (auto it = controls.cbegin(); it != controls.cend(); ++it) {
            const auto policy = policies.value(it.key());
            const QSignalBlocker blockChoice(it.value());
            it.value()->setCurrentIndex(it.value()->findData(int(policy)));
            customized |= policy != defaultSponsorPolicy(it.key());
        }
        reset->setEnabled(active && customized);
    };
    QObject::connect(enabled, &QCheckBox::toggled, &store, [&store, profile](bool checked) {
        if (store.profileId() == profile)
            store.setSetting("sponsorBlock", checked);
    });
    QObject::connect(reset, &QPushButton::clicked, &store, [&store, profile] {
        if (store.profileId() == profile)
            setSponsorPolicies(store, {});
    });
    QObject::connect(&store, &Store::settingChanged, dialog, [refresh](const QString &key) {
        if (key == "sponsorBlock" || key == "sponsorBlockPolicies" || key == "incognito")
            refresh();
    });
    QObject::connect(&store, &Store::profileAboutToChange, dialog, &QDialog::reject);
    QObject::connect(&store, &QObject::destroyed, dialog, &QDialog::reject);
    QObject::connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::close);
    refresh();
    dialog->show();
}

}
