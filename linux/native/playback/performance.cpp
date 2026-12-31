#include "performance.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFormLayout>
#include <QLabel>
#include <QPushButton>
#include <QScrollArea>
#include <QSpinBox>
#include <QVBoxLayout>
#include <algorithm>
#include <array>

namespace videre {
namespace {

constexpr std::array prefetchChoices{0, 1, 3, 5};

int bounded(const QVariantMap &values, const QString &key, int current, int low, int high) {
    const auto value = QJsonValue::fromVariant(values.value(key)).toInt(current);
    return value >= low && value <= high ? value : current;
}

bool flag(const QVariantMap &values, const QString &key, bool current) {
    const auto value = values.value(key);
    return value.metaType().id() == QMetaType::Bool ? value.toBool() : current;
}

}

PlaybackPreferences PlaybackPreferences::read(const Store &store) {
    const auto values = store.setting("playbackPerformance").toMap();
    PlaybackPreferences options;
    auto &r = options.resources;
    r.cacheSeconds = bounded(values, "cacheSeconds", r.cacheSeconds, 5, 120);
    r.cacheMiB = bounded(values, "cacheMiB", r.cacheMiB, 4, 128);
    r.decoderThreads = bounded(values, "decoderThreads", r.decoderThreads, 0, 16);
    r.hardwareDecoding = flag(values, "hardwareDecoding", r.hardwareDecoding);
    const auto count = QJsonValue::fromVariant(values.value("localPrefetch")).toInt();
    if (std::find(prefetchChoices.begin(), prefetchChoices.end(), count) != prefetchChoices.end())
        options.localPrefetch = count;
    options.resumeAfterReconnect = flag(values, "resumeAfterReconnect", false);
    return options;
}

void PlaybackPreferences::save(Store &store) const {
    store.setSetting("playbackPerformance",
                     QVariantMap{{"cacheSeconds", resources.cacheSeconds},
                                 {"cacheMiB", resources.cacheMiB},
                                 {"decoderThreads", resources.decoderThreads},
                                 {"hardwareDecoding", resources.hardwareDecoding},
                                 {"localPrefetch", localPrefetch},
                                 {"resumeAfterReconnect", resumeAfterReconnect}});
}

void openPerformanceSettings(QWidget *host, Store &store) {
    auto *previous = host->findChild<QDialog *>("playbackPerformance", Qt::FindDirectChildrenOnly);
    if (previous && previous->isVisible()) {
        previous->raise();
        previous->activateWindow();
        return;
    }
    auto *dialog = new QDialog(host);
    dialog->setObjectName("playbackPerformance");
    dialog->setWindowTitle(QObject::tr("Playback performance"));
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    auto *layout = new QVBoxLayout(dialog);
    auto *scroll = new QScrollArea(dialog);
    scroll->setFrameShape(QFrame::NoFrame);
    scroll->setWidgetResizable(true);
    scroll->setSizeAdjustPolicy(QAbstractScrollArea::AdjustToContents);
    auto *content = new QWidget;
    auto *form = new QFormLayout(content);
    form->setRowWrapPolicy(QFormLayout::WrapLongRows);
    form->setFieldGrowthPolicy(QFormLayout::AllNonFixedFieldsGrow);
    auto note = [form, content](const QString &text) {
        auto *label = new QLabel(text, content);
        label->setWordWrap(true);
        form->addRow(label);
        return label;
    };
    auto spin = [form, content](const QString &key, const QString &label, int low, int high) {
        auto *field = new QSpinBox(content);
        field->setObjectName(key);
        field->setRange(low, high);
        form->addRow(label, field);
        return field;
    };
    auto *seconds = spin("cacheSeconds", QObject::tr("Buffer ahead"), 5, 120);
    seconds->setSuffix(QObject::tr(" s"));
    auto *memory = spin("cacheMiB", QObject::tr("Forward buffer"), 4, 128);
    memory->setSuffix(QObject::tr(" MiB"));
    auto *usage = note({});
    const auto updateUsage = [memory, usage] {
        usage->setText(QObject::tr("Each stream can use up to %1 MiB ahead and %2 MiB for seeking back. "
                                   "The playback buffer stays in memory.").arg(memory->value())
                           .arg(memory->value() / 4.));
    };
    QObject::connect(memory, &QSpinBox::valueChanged, dialog, updateUsage);
    auto *hardware = new QCheckBox(QObject::tr("Use hardware video decoding when supported"), content);
    hardware->setObjectName("hardwareDecoding");
    form->addRow(hardware);
    auto *threads = spin("decoderThreads", QObject::tr("Software decoder threads"), 0, 16);
    threads->setSpecialValueText(QObject::tr("Automatic"));
    note(QObject::tr("Buffer and decoder changes apply to the next file. Fewer threads can reduce "
                     "memory use but may drop frames on demanding videos."));
    auto *prefetch = new QComboBox(content);
    prefetch->setObjectName("localPrefetch");
    for (const int count : prefetchChoices)
        prefetch->addItem(count == 0 ? QObject::tr("Off") : QString::number(count), count);
    form->addRow(QObject::tr("Local songs to prepare"), prefetch);
    note(QObject::tr("While music plays, ask Linux to read the first 256 KiB of each upcoming "
                     "local song into memory. Skips shuffled and private queues."));
    auto *reconnect = new QCheckBox(QObject::tr("Resume music when the selected output reconnects"), content);
    reconnect->setObjectName("resumeAfterReconnect");
    form->addRow(reconnect);
    note(QObject::tr("Only resumes if the selected output disconnected during playback. "
                     "Choose a specific audio output in Sound and speed."));
    scroll->setWidget(content);
    layout->addWidget(scroll, 1);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Save | QDialogButtonBox::RestoreDefaults |
                                            QDialogButtonBox::Cancel,
                                        dialog);
    layout->addWidget(buttons);
    const auto fill = [=](const PlaybackPreferences &options) {
        seconds->setValue(options.resources.cacheSeconds);
        memory->setValue(options.resources.cacheMiB);
        threads->setValue(options.resources.decoderThreads);
        hardware->setChecked(options.resources.hardwareDecoding);
        prefetch->setCurrentIndex(prefetch->findData(options.localPrefetch));
        reconnect->setChecked(options.resumeAfterReconnect);
        updateUsage();
    };
    fill(PlaybackPreferences::read(store));
    QObject::connect(buttons->button(QDialogButtonBox::RestoreDefaults), &QPushButton::clicked, dialog,
                     [fill] { fill({}); });
    QObject::connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    QObject::connect(buttons, &QDialogButtonBox::accepted, dialog, [=, &store, profile = store.profileId()] {
        if (store.profileId() == profile) {
            PlaybackPreferences options;
            options.resources.cacheSeconds = seconds->value();
            options.resources.cacheMiB = memory->value();
            options.resources.decoderThreads = threads->value();
            options.resources.hardwareDecoding = hardware->isChecked();
            options.localPrefetch = prefetch->currentData().toInt();
            options.resumeAfterReconnect = reconnect->isChecked();
            options.save(store);
        }
        dialog->accept();
    });
    QObject::connect(&store, &Store::profileAboutToChange, dialog, &QDialog::reject);
    QObject::connect(&store, &QObject::destroyed, dialog, &QDialog::reject);
    dialog->resize(520, 480);
    dialog->show();
}

}
