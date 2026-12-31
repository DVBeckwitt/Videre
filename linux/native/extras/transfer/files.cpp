#include "files.h"

#include <QDateTime>
#include <QFile>
#include <QFileDialog>
#include <QFileInfo>
#include <QImage>
#include <QObject>
#include <QSaveFile>

namespace videre::transfer {

void chooseDestination(QWidget *parent, const QString &suggestion, const QString &filter,
                       std::function<void(const QString &)> selected) {
    auto *chooser = new QFileDialog(parent, QObject::tr("Save as"), suggestion, filter);
    chooser->setAttribute(Qt::WA_DeleteOnClose);
    chooser->setAcceptMode(QFileDialog::AcceptSave);
    chooser->setDefaultSuffix(QFileInfo(suggestion).suffix());
    QObject::connect(chooser, &QFileDialog::fileSelected, parent, std::move(selected));
    chooser->open();
}

QByteArray readDocument(const QString &path, QString &error) {
    error.clear();
    QFile file(path);
    if (!QFileInfo(file).isFile() || !file.open(QIODevice::ReadOnly)) {
        error = QObject::tr("Choose a readable file.");
        return {};
    }
    if (file.size() <= documentLimit) {
        auto data = file.read(documentLimit + 1);
        if (file.error() != QFileDevice::NoError) {
            error = QObject::tr("Could not read the selected file.");
            return {};
        }
        if (data.isEmpty()) {
            error = QObject::tr("The selected file is empty.");
            return {};
        }
        if (data.size() <= documentLimit && file.atEnd())
            return data;
    }
    error = QObject::tr("This file exceeds the 10 MiB limit.");
    return {};
}

namespace {
template <class Writer>
bool save(const QString &path, const IsCurrent &current, QString &error, Writer write) {
    error.clear();
    const QFileInfo target(path);
    if (target.isSymLink() || (target.exists() && !target.isFile())) {
        error = QObject::tr("Choose a regular file as the destination.");
        return false;
    }
    const auto existed = target.exists();
    const auto original = target.permissions();
    constexpr auto ownerOnly = QFileDevice::ReadOwner | QFileDevice::WriteOwner;
    const auto permissions = existed ? (original & ownerOnly) : ownerOnly;
    if (!permissions.testFlag(QFileDevice::WriteOwner)) {
        error = QObject::tr("The selected file is read-only.");
        return false;
    }
    const auto modified = target.lastModified();
    const auto size = target.size();
    if (!current()) {
        error = QObject::tr("The selection changed. Please start again.");
        return false;
    }
    QSaveFile file(path);
    if (!file.open(QIODevice::WriteOnly) || !file.setPermissions(permissions) || !write(file)) {
        error = QObject::tr("Could not write the file. Check permissions and free space.");
        return false;
    }
    if (!current()) {
        error = QObject::tr("The selection changed. Please start again.");
        return false;
    }
    const QFileInfo destination(path);
    if (destination.isSymLink() || destination.exists() != existed ||
        (existed && destination.permissions() != original) || destination.lastModified() != modified ||
        destination.size() != size) {
        error = QObject::tr("The selected file changed. Choose a destination again.");
        return false;
    }
    if (!file.commit()) {
        error = QObject::tr("Could not finish saving the file.");
        return false;
    }
    return true;
}
}

bool saveDocument(const QString &path, const QByteArray &data, const IsCurrent &current, QString &error) {
    if (data.isEmpty() || data.size() > documentLimit) {
        error = QObject::tr("The export is empty or exceeds the 10 MiB limit.");
        return false;
    }
    return save(path, current, error, [&data](QSaveFile &file) { return file.write(data) == data.size(); });
}

bool savePng(const QString &path, const QImage &image, const IsCurrent &current, QString &error) {
    return save(path, current, error, [&image](QSaveFile &file) { return image.save(&file, "PNG"); });
}

}
