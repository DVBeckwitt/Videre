#include "download_storage.h"
#include "downloads.h"
#include "playlist_offline.h"

#include <QComboBox>
#include <QDateTime>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFileInfo>
#include <QFormLayout>
#include <QLabel>
#include <QListWidget>
#include <QMessageBox>
#include <QProgressDialog>
#include <QPushButton>
#include <QSpinBox>
#include <QStorageInfo>
#include <QTimer>
#include <QVBoxLayout>
#include <algorithm>
#include <limits>

namespace videre {

bool downloadSpaceAvailable(const QString &directory, qint64 growth) {
    if (growth <= 0)
        return true;
    const QStorageInfo storage(directory);
    const auto bytes = storage.bytesAvailable();
    return !storage.isReady() || bytes < 0 || growth <= bytes;
}

namespace {

constexpr qint64 mib = 1024 * 1024;

struct Copy {
    int row;
    Kind kind;
    QString key;
    QString title;
    QUrl url;
    qint64 bytes;
    QDateTime modified;
};

QList<Copy> eligibleCopies(const App &app, const Downloads &model) {
    QSet<QString> protectedItems{app.state().item.key()};
    QSet<QUrl> protectedFiles{app.source().url};
    for (const auto &item : app.queue()) {
        protectedItems.insert(item.key());
        if (item.url.isLocalFile())
            protectedFiles.insert(item.url);
    }
    const auto *offline = model.findChild<PlaylistOffline *>();
    QList<Copy> copies;
    for (int row = 0; row < model.rowCount(); ++row) {
        const auto item = model.media(row);
        if (item.url.isEmpty() || protectedItems.contains(item.key()) || protectedFiles.contains(item.url) ||
            (offline && offline->protects(item.key())) ||
            (item.kind != Kind::Video && item.kind != Kind::Song && item.kind != Kind::Episode))
            continue;
        const QFileInfo file(item.url.toLocalFile());
        copies.append({row, item.kind, item.key(), item.title, item.url, file.size(), file.lastModified()});
    }
    std::sort(copies.begin(), copies.end(), [](const auto &a, const auto &b) {
        return a.modified == b.modified ? a.key < b.key : a.modified < b.modified;
    });
    return copies;
}

void removeCopies(App &app, Downloads &model, QList<Copy> copies, QWidget *parent) {
    std::sort(copies.begin(), copies.end(), [](const auto &a, const auto &b) { return a.row < b.row; });
    auto *progress = new QProgressDialog(Downloads::tr("Removing downloads…"), Downloads::tr("Cancel"), 0,
                                         int(copies.size()), parent);
    auto *timer = new QTimer(progress);
    const auto stop = [timer, progress] {
        timer->stop();
        progress->deleteLater();
    };
    QObject::connect(&app, &App::queueChanged, progress, stop);
    QObject::connect(&model, &Downloads::modelAboutToBeReset, progress, stop);
    QObject::connect(progress, &QProgressDialog::canceled, progress, stop);
    QObject::connect(
        timer, &QTimer::timeout, &model,
        [&app, &model, copies = std::move(copies), timer, progress, stop]() mutable {
            const auto copy = copies.takeLast();
            const auto saved = model.media(copy.row);
            const QFileInfo file(copy.url.toLocalFile());
            const auto *offline = model.findChild<PlaylistOffline *>();
            if ((offline && offline->protects(copy.key)) || saved.url != copy.url ||
                saved.key() != copy.key || file.size() != copy.bytes ||
                file.lastModified() != copy.modified || !app.store().contains("downloads", saved)) {
                stop();
                return app.notice(Downloads::tr("The downloads changed. Review the remaining copies."));
            }
            const QPersistentModelIndex target(model.index(copy.row, 0));
            model.remove(copy.row);
            if (!timer->isActive())
                return;
            if (target.isValid())
                return stop();
            if (copies.isEmpty()) {
                stop();
                return app.notice(Downloads::tr("Removed %1 downloads.").arg(progress->maximum()));
            }
            progress->setValue(progress->maximum() - int(copies.size()));
        });
    timer->start();
}

}

void manageDownloads(App &app, Downloads &model, QWidget *parent) {
    const auto copies = eligibleCopies(app, model);
    QDialog dialog(parent);
    dialog.setWindowTitle(Downloads::tr("Manage storage"));
    auto *layout = new QVBoxLayout(&dialog);
    auto *description = new QLabel(Downloads::tr("Remove the oldest offline copies in this profile. Imported "
                                                 "files, offline playlists, unfinished downloads "
                                                 "and items in the playback queue are kept."));
    description->setWordWrap(true);
    layout->addWidget(description);
    auto *form = new QFormLayout;
    auto *scope = new QComboBox;
    scope->setObjectName("cleanupScope");
    scope->addItem(Downloads::tr("All downloads"), -1);
    scope->addItem(Downloads::tr("Videos"), int(Kind::Video));
    scope->addItem(Downloads::tr("Music"), int(Kind::Song));
    scope->addItem(Downloads::tr("Podcast episodes"), int(Kind::Episode));
    form->addRow(Downloads::tr("Include"), scope);
    auto *target = new QSpinBox;
    target->setObjectName("cleanupTarget");
    target->setSuffix(Downloads::tr(" MiB"));
    target->setSpecialValueText(Downloads::tr("Choose an amount"));
    form->addRow(Downloads::tr("Free up"), target);
    layout->addLayout(form);
    auto *summary = new QLabel;
    layout->addWidget(summary);
    auto *list = new QListWidget;
    list->setSelectionMode(QAbstractItemView::NoSelection);
    list->setAccessibleName(Downloads::tr("Downloads to remove"));
    layout->addWidget(list);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Cancel);
    auto *remove = buttons->addButton(Downloads::tr("Remove…"), QDialogButtonBox::DestructiveRole);
    remove->setObjectName("cleanupRemove");
    buttons->button(QDialogButtonBox::Cancel)->setDefault(true);
    layout->addWidget(buttons);

    QList<Copy> selected;
    const auto update = [&] {
        list->clear();
        selected.clear();
        const int filter = scope->currentData().toInt();
        qint64 available = 0, total = 0;
        const qint64 goal = target->value() * mib;
        for (const auto &copy : copies) {
            if (filter >= 0 && int(copy.kind) != filter)
                continue;
            available += copy.bytes;
            if (total >= goal)
                continue;
            selected.append(copy);
            total += copy.bytes;
            list->addItem(Downloads::tr("%1 · %2 · %3")
                              .arg(QLocale().toString(copy.modified.date(), QLocale::ShortFormat),
                                   QLocale().formattedDataSize(copy.bytes), copy.title));
        }
        target->setMaximum(int(qMin<qint64>((available + mib - 1) / mib, std::numeric_limits<int>::max())));
        summary->setText(Downloads::tr("%1 available to remove · %2 copies · %3 selected")
                             .arg(QLocale().formattedDataSize(available))
                             .arg(selected.size())
                             .arg(QLocale().formattedDataSize(total)));
        remove->setEnabled(!selected.isEmpty());
    };
    QObject::connect(scope, &QComboBox::currentIndexChanged, &dialog, [&] {
        target->setValue(0);
        update();
    });
    QObject::connect(target, &QSpinBox::valueChanged, &dialog, update);
    QObject::connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
    QObject::connect(remove, &QPushButton::clicked, &dialog, &QDialog::accept);
    QObject::connect(&model, &Downloads::modelAboutToBeReset, &dialog, &QDialog::reject);
    QObject::connect(&app, &App::queueChanged, &dialog, &QDialog::reject);
    update();
    if (dialog.exec() != QDialog::Accepted || selected.isEmpty())
        return;
    QMessageBox confirm(
        QMessageBox::Question, Downloads::tr("Remove downloads"),
        Downloads::tr("Permanently remove the %1 listed copies from this profile?").arg(selected.size()),
        QMessageBox::Yes | QMessageBox::No, parent);
    confirm.setDefaultButton(QMessageBox::No);
    QObject::connect(&model, &Downloads::modelAboutToBeReset, &confirm, &QDialog::reject);
    QObject::connect(&app, &App::queueChanged, &confirm, &QDialog::reject);
    if (confirm.exec() == QMessageBox::Yes)
        removeCopies(app, model, std::move(selected), parent);
}

}
