#pragma once

#include "Track.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <cerrno>
#include <fcntl.h>
#if __has_include(<linux/openat2.h>)
#include <linux/openat2.h>
#endif
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

namespace videre::library {

namespace detail {

inline bool fileStatus(const QString &absolutePath, struct stat &status)
{
    const auto bytes = QFile::encodeName(absolutePath);
#if defined(SYS_openat2) && defined(RESOLVE_NO_SYMLINKS) && defined(O_PATH)
    struct open_how how {};
    how.flags = O_PATH | O_CLOEXEC;
    how.resolve = RESOLVE_NO_SYMLINKS;
    const int descriptor = ::syscall(SYS_openat2, AT_FDCWD, bytes.constData(), &how, sizeof(how));
    if (descriptor >= 0) {
        const bool ok = ::fstat(descriptor, &status) == 0;
        ::close(descriptor);
        return ok;
    }
    if (errno != ENOSYS && errno != EPERM)
        return false;
#endif
    return QFileInfo(absolutePath).canonicalFilePath() == absolutePath && ::lstat(bytes.constData(), &status) == 0;
}

}

inline std::optional<FileRevision> fileRevision(const QString &absolutePath, bool allowEmpty = false)
{
    if (!absolutePath.startsWith(u'/') || !absolutePath.isValidUtf16() || absolutePath.contains(QChar::Null)
        || absolutePath.contains(u'\n') || absolutePath.contains(u'\r')
        || QDir::cleanPath(absolutePath) != absolutePath)
        return std::nullopt;

    struct stat status {};
    if (!detail::fileStatus(absolutePath, status)
        || !S_ISREG(status.st_mode) || (!allowEmpty && status.st_size == 0))
        return std::nullopt;

    const auto nanoseconds = [](const timespec &time, qint64 &result) {
        return !__builtin_mul_overflow(time.tv_sec, 1'000'000'000, &result)
            && !__builtin_add_overflow(result, time.tv_nsec, &result);
    };
    FileRevision revision{status.st_dev, status.st_ino, status.st_size};
    if (!nanoseconds(status.st_mtim, revision.modifiedNs) || !nanoseconds(status.st_ctim, revision.changedNs))
        return std::nullopt;
    return revision;
}

}
