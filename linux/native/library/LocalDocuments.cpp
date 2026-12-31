#include "LocalDocuments.h"

#include "FileRevision.h"
#include <QDir>
#include <QFileInfo>
#include <QScopeGuard>
#include <QStringDecoder>
#include <QUuid>
#include <cerrno>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

namespace videre::library {

std::optional<QByteArray> readDocument(const QString &path, qint64 maxBytes) {
    const auto revision = fileRevision(path);
    if (!revision || revision->bytes > maxBytes)
        return {};
    const int fd = ::open(QFile::encodeName(path), O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0)
        return {};
    QFile file;
    if (!file.open(fd, QIODevice::ReadOnly, QFileDevice::AutoCloseHandle)) {
        ::close(fd);
        return {};
    }
    struct stat status{};
    if (::fstat(fd, &status) || !S_ISREG(status.st_mode) || status.st_dev != revision->device ||
        status.st_ino != revision->inode || status.st_size != revision->bytes)
        return {};
    const auto bytes = file.read(revision->bytes + 1);
    if (bytes.size() != revision->bytes || file.error() != QFile::NoError || fileRevision(path) != revision)
        return {};
    return bytes;
}

std::optional<QString> decodeDocument(const QByteArray &data, bool legacy) {
    auto encoding = QStringConverter::encodingForData(data).value_or(QStringConverter::Utf8);
    if (((encoding == QStringConverter::Utf16LE || encoding == QStringConverter::Utf16BE ||
          encoding == QStringConverter::Utf16) &&
         data.size() % 2) ||
        ((encoding == QStringConverter::Utf32LE || encoding == QStringConverter::Utf32BE ||
          encoding == QStringConverter::Utf32) &&
         data.size() % 4))
        return {};
    QStringDecoder decoder(encoding, QStringConverter::Flag::Stateless);
    QString text = decoder.decode(data);
    if (decoder.hasError()) {
        if (!legacy || encoding != QStringConverter::Utf8 || data.startsWith("\xef\xbb\xbf"))
            return {};
        constexpr char16_t cp1252[] = u"€\u0081‚ƒ„…†‡ˆ‰Š‹Œ\u008dŽ\u008f\u0090‘’“”•–—˜™š›œ\u009džŸ";
        text = QString::fromLatin1(data);
        for (QChar &ch : text) {
            if (ch.unicode() >= 0x80 && ch.unicode() <= 0x9f)
                ch = cp1252[ch.unicode() - 0x80];
        }
    }
    if (text.contains(QChar::Null))
        return {};
    return text.replace("\r\n", "\n").replace('\r', '\n');
}

bool sameRevision(int directory, const QByteArray &name, const FileRevision &revision) {
    struct stat status{};
    qint64 modifiedNs = 0;
    return ::fstatat(directory, name.constData(), &status, AT_SYMLINK_NOFOLLOW) == 0 &&
           S_ISREG(status.st_mode) && status.st_ino == revision.inode && status.st_dev == revision.device &&
           status.st_size == revision.bytes &&
           !__builtin_mul_overflow(status.st_mtim.tv_sec, 1'000'000'000, &modifiedNs) &&
           !__builtin_add_overflow(modifiedNs, status.st_mtim.tv_nsec, &modifiedNs) &&
           modifiedNs == revision.modifiedNs;
}

namespace {

bool pointsTo(int directory, const QByteArray &name, int fd) {
    struct stat status{};
    struct stat opened{};
    return ::fstat(fd, &opened) == 0 &&
           ::fstatat(directory, name.constData(), &status, AT_SYMLINK_NOFOLLOW) == 0 &&
           status.st_dev == opened.st_dev && status.st_ino == opened.st_ino;
}

bool preserveAttributes(int source, int output, const struct stat &original) {
    if (::fremovexattr(output, "system.posix_acl_access") && errno != ENODATA && errno != ENOTSUP)
        return false;
    struct stat staged{};
    if (::fstat(output, &staged) ||
        (staged.st_gid != original.st_gid && ::fchown(output, -1, original.st_gid)) ||
        ::fchmod(output, original.st_mode & 0777))
        return false;
    const auto length = ::flistxattr(source, nullptr, 0);
    if (length < 0)
        return errno == ENOTSUP;
    if (length == 0)
        return true;
    QByteArray names(length, Qt::Uninitialized);
    if (::flistxattr(source, names.data(), length) != length)
        return false;
    for (const auto &name : names.split('\0')) {
        if (name.isEmpty())
            continue;
        const auto size = ::fgetxattr(source, name.constData(), nullptr, 0);
        if (size < 0)
            return false;
        QByteArray data(size, Qt::Uninitialized);
        if (::fgetxattr(source, name.constData(), data.data(), size) != size)
            return false;
        if (::fsetxattr(output, name.constData(), data.constData(), size, 0) == 0)
            continue;
        QByteArray existing(size, Qt::Uninitialized);
        if (::fgetxattr(output, name.constData(), existing.data(), size) != size || data != existing)
            return false;
    }
    return true;
}

}

bool saveFile(const QString &path, const std::optional<FileRevision> &approved, const FileWriter &writer,
              QString *error, std::stop_token stop) {
    if (error)
        error->clear();
    const QFileInfo info(path);
    const auto fail = [error](const QString &message) {
        if (error)
            *error = message;
        return false;
    };
    if (stop.stop_requested())
        return fail(QObject::tr("Save cancelled."));
    if (!info.isAbsolute() || !path.isValidUtf16() || path.contains(QChar::Null) || path.contains('\n') ||
        path.contains('\r') || QDir::cleanPath(path) != path || info.isSymLink() ||
        (!approved && info.exists()) || info.dir().canonicalPath() != info.absolutePath() ||
        fileRevision(path, true) != approved)
        return fail(QObject::tr("The selected destination changed or is unavailable."));
    const auto parent = QFile::encodeName(info.absolutePath());
    const auto name = QFile::encodeName(info.fileName());
    const int directory = ::open(parent.constData(), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (directory < 0)
        return fail(QObject::tr("Cannot access the selected folder."));
    const auto closeDirectory = qScopeGuard([&] { ::close(directory); });
    const int fd =
        approved ? ::openat(directory, name.constData(), O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC) : -1;
    const auto closeFile = qScopeGuard([&] {
        if (fd >= 0)
            ::close(fd);
    });
    struct stat original{};
    QFile source;
    if (approved && (fd < 0 || ::fstat(fd, &original) || !S_ISREG(original.st_mode) ||
                     original.st_nlink != 1 || original.st_uid != ::geteuid() ||
                     (original.st_mode & (S_ISUID | S_ISGID)) || original.st_dev != approved->device ||
                     original.st_ino != approved->inode || ::flock(fd, LOCK_EX | LOCK_NB) ||
                     fileRevision(path, true) != approved || !source.open(fd, QIODevice::ReadOnly)))
        return fail(QObject::tr("The file changed, is shared or cannot be opened for editing."));

    const auto temporary = ".videre-" + QUuid::createUuid().toByteArray(QUuid::Id128);
    const int output =
        ::openat(directory, temporary.constData(), O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (output < 0)
        return fail(QObject::tr("Could not create a temporary file in the selected folder."));
    bool removeStage = true;
    const auto cleanup = qScopeGuard([&] {
        if (removeStage && pointsTo(directory, temporary, output))
            ::unlinkat(directory, temporary.constData(), 0);
        ::close(output);
    });
    QFile stage;
    if (!stage.open(output, QIODevice::ReadWrite))
        return fail(stage.errorString());
    const bool written = !stop.stop_requested() && writer(source, stage, error);
    if (stop.stop_requested())
        return fail(QObject::tr("Save cancelled."));
    if (!written)
        return false;
    if (!stage.flush() || (approved && !preserveAttributes(fd, output, original)) || ::fsync(output))
        return fail(QObject::tr("Cannot save the file while preserving the original permissions."));
    struct stat staged{};
    if (::fstat(output, &staged) || staged.st_nlink != 1 || !pointsTo(directory, temporary, output) ||
        !pointsTo(AT_FDCWD, parent, directory) || fileRevision(path, true) != approved ||
        (approved && !sameRevision(directory, name, *approved)))
        return fail(QObject::tr("The destination changed while saving."));

    if (stop.stop_requested())
        return fail(QObject::tr("Save cancelled."));
    // Keep the displaced inode until its identity has been checked after the atomic exchange.
    if (::renameat2(directory, temporary.constData(), directory, name.constData(),
                    approved ? RENAME_EXCHANGE : RENAME_NOREPLACE))
        return fail(QObject::tr("Could not save the file atomically at this location."));
    removeStage = false;
    if (approved) {
        const auto backup = info.absolutePath() + '/' + QString::fromLatin1(temporary);
        if (!sameRevision(directory, temporary, *approved) || !pointsTo(directory, name, output)) {
            if (pointsTo(directory, name, output) && ::renameat2(directory, temporary.constData(), directory,
                                                                 name.constData(), RENAME_EXCHANGE) == 0) {
                removeStage = true;
                return fail(QObject::tr("The file changed during replacement. Refresh the folder."));
            }
            return fail(QObject::tr("The file changed during replacement. Check the preserved copy in %1.")
                            .arg(backup));
        }
        if (!pointsTo(directory, temporary, fd) || ::unlinkat(directory, temporary.constData(), 0))
            return fail(QObject::tr("Saved the file. The original is still in %1.").arg(backup));
    }
    if (::fsync(directory))
        return fail(QObject::tr("The file was saved but the directory could not be synchronized."));
    return true;
}

bool writeDocument(const QString &path, const QByteArray &data, const std::optional<FileRevision> &approved,
                   QString *error) {
    return saveFile(
        path, approved,
        [&](QFile &, QFile &stage, QString *error) {
            if (stage.write(data) == data.size())
                return true;
            if (error)
                *error = stage.errorString();
            return false;
        },
        error);
}

}
