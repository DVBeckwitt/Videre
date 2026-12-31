#include "VideoDialog.h"

#include <QDialog>
#include <QDialogButtonBox>
#include <QDoubleSpinBox>
#include <QFileDialog>
#include <QHBoxLayout>
#include <QLabel>
#include <QLineEdit>
#include <QPushButton>
#include <QVBoxLayout>

namespace videre::library {

std::optional<VideoChoice> chooseVideo(QWidget *parent, const QString &title,
                                       const std::optional<VideoPairing> &current) {
    QDialog dialog(parent);
    dialog.setWindowTitle(QObject::tr("Pair a music video"));
    auto *layout = new QVBoxLayout(&dialog);
    layout->setContentsMargins(20, 20, 20, 20);
    layout->setSpacing(12);
    auto label = [&](const QString &text, const QString &style) {
        auto *field = new QLabel;
        field->setTextFormat(Qt::PlainText);
        field->setObjectName(style);
        field->setWordWrap(true);
        field->setText(text);
        layout->addWidget(field);
    };
    label(title, "title");
    label(QObject::tr("This pairing applies only to this profile. The song supplies the audio. "
                      "Removing the pairing keeps both files."), "muted");

    auto *file = new QLineEdit;
    file->setObjectName("videoFile");
    file->setAccessibleName(QObject::tr("Paired video"));
    file->setReadOnly(true);
    layout->addWidget(file);
    auto *actions = new QHBoxLayout;
    auto *choose = new QPushButton;
    choose->setObjectName("chooseVideo");
    auto *remove = new QPushButton;
    remove->setObjectName("removeVideo");
    actions->addWidget(choose);
    actions->addWidget(remove);
    actions->addStretch();
    layout->addLayout(actions);

    auto *timing = new QHBoxLayout;
    auto *offset = new QDoubleSpinBox;
    auto *caption = new QLabel(QObject::tr("Video offset"));
    caption->setBuddy(offset);
    offset->setDecimals(3);
    offset->setRange(-maxVideoOffsetMs / 1000.0, maxVideoOffsetMs / 1000.0);
    offset->setSingleStep(0.001);
    offset->setSuffix(QObject::tr(" s"));
    timing->addWidget(caption);
    timing->addWidget(offset);
    timing->addStretch();
    layout->addLayout(timing);
    label(QObject::tr("A positive offset skips ahead in the video. A negative offset delays the video."), "muted");

    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Save | QDialogButtonBox::Cancel);
    auto *save = buttons->button(QDialogButtonBox::Save);
    save->setObjectName("primary");
    layout->addWidget(buttons);
    const QString original = current ? current->path : QString{};
    const qint64 originalOffset = current ? current->offsetMs : 0;
    bool selectedFile = false;
    auto milliseconds = [&] { return qRound64(offset->value() * 1000.0); };
    auto updateSave = [&] {
        save->setEnabled(selectedFile || file->text() != original || milliseconds() != originalOffset);
    };
    auto selectFile = [&](const QString &path, bool picked) {
        selectedFile = picked;
        const bool selected = !path.isEmpty();
        const bool unlink = !selected && current.has_value();
        file->setText(path);
        file->setToolTip(path);
        file->setPlaceholderText(unlink ? QObject::tr("The pairing will be removed.")
                                        : QObject::tr("No video selected"));
        choose->setText(selected ? QObject::tr("Replace video…") : QObject::tr("Choose video…"));
        remove->setEnabled(selected || unlink);
        remove->setText(unlink ? QObject::tr("Undo removal") : current ? QObject::tr("Remove pairing")
                                                                     : QObject::tr("Clear selection"));
        offset->setEnabled(selected);
        offset->setValue(path == original ? originalOffset / 1000.0 : 0);
        save->setText(unlink ? QObject::tr("Remove pairing") : QObject::tr("Save"));
        updateSave();
    };
    QObject::connect(choose, &QPushButton::clicked, &dialog, [&] {
        QFileDialog picker(
            &dialog, QObject::tr("Choose a local video"), file->text(),
            QObject::tr("Video files (*.mp4 *.m4v *.mkv *.webm *.mov *.avi *.ogv *.ogg *.mpg *.mpeg *.ts *.m2ts "
                        "*.mts *.asf *.wmv *.flv *.3gp *.3g2 *.mj2 *.y4m);;All files (*)"));
        picker.setFileMode(QFileDialog::ExistingFile);
        picker.setSupportedSchemes({"file"});
        picker.setOption(QFileDialog::HideNameFilterDetails);
        QObject::connect(&dialog, &QDialog::rejected, &picker, &QDialog::reject);
        if (picker.exec() != QDialog::Accepted) return;
        const auto files = picker.selectedFiles();
        if (files.size() == 1 && !files.first().isEmpty()) selectFile(files.first(), true);
    });
    QObject::connect(remove, &QPushButton::clicked, &dialog, [&] {
        selectFile(file->text().isEmpty() ? original : QString{}, false);
    });
    QObject::connect(offset, &QDoubleSpinBox::valueChanged, &dialog, updateSave);
    QObject::connect(buttons, &QDialogButtonBox::accepted, &dialog, &QDialog::accept);
    QObject::connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
    selectFile(original, false);
    dialog.resize(460, dialog.sizeHint().height());
    if (dialog.exec() != QDialog::Accepted || !save->isEnabled()) return {};
    return VideoChoice{file->text(), milliseconds(), selectedFile};
}

}
