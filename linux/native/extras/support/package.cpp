#include "package.h"

#include <archive.h>
#include <archive_entry.h>
#include <QCryptographicHash>
#include <QFile>
#include <QScopeGuard>
#include <memory>

namespace videre::support {
namespace {

constexpr int entryLimit = 256;
constexpr qint64 expandedLimit = 128 * 1024 * 1024;
constexpr auto privateFile = QFile::ReadOwner | QFile::WriteOwner;

QByteArray installerPath(const QString &asset) {
    if (asset == "videre-linux-arch-x64.tar.gz")
        return "Videre-Linux-Arch-x64/bin/videre";
    if (asset == "videre-linux-x64.tar.gz")
        return "Videre-Linux-x64/bin/videre";
    return {};
}

bool copyInstaller(archive *reader, QFile &file, qint64 size) {
    const void *block = nullptr;
    size_t length = 0;
    la_int64_t offset = 0;
    qint64 written = 0;
    int status;
    while ((status = archive_read_data_block(reader, &block, &length, &offset)) == ARCHIVE_OK) {
        if (offset != written || length > size_t(size - written) ||
            file.write(static_cast<const char *>(block), qint64(length)) != qint64(length))
            return false;
        written += qint64(length);
    }
    return status == ARCHIVE_EOF && written == size;
}

}

bool stageInstaller(const QByteArray &bytes, const QByteArray &sha256, const QString &asset,
                    const QString &destination) {
    const auto expected = installerPath(asset);
    if (expected.isEmpty() || bytes.isEmpty() || bytes.size() > archiveLimit ||
        QCryptographicHash::hash(bytes, QCryptographicHash::Sha256) != sha256)
        return false;

    std::unique_ptr<archive, decltype(&archive_read_free)> reader(archive_read_new(), archive_read_free);
    if (!reader || archive_read_support_filter_gzip(reader.get()) != ARCHIVE_OK ||
        archive_read_support_format_tar(reader.get()) != ARCHIVE_OK ||
        archive_read_open_memory(reader.get(), bytes.constData(), bytes.size()) != ARCHIVE_OK ||
        archive_filter_code(reader.get(), 0) != ARCHIVE_FILTER_GZIP ||
        archive_filter_code(reader.get(), 1) != ARCHIVE_FILTER_NONE)
        return false;

    QFile file(destination);
    auto cleanup = qScopeGuard([&] {
        if (file.isOpen())
            file.remove();
    });
    auto remaining = expandedLimit;
    int entries = 0;
    archive_entry *entry = nullptr;
    int status;
    while ((status = archive_read_next_header(reader.get(), &entry)) == ARCHIVE_OK) {
        const auto size = archive_entry_size(entry);
        if (++entries > entryLimit || !archive_entry_size_is_set(entry) || size < 0 || size > remaining)
            return false;
        remaining -= size;
        if (expected != archive_entry_pathname(entry)) {
            if (archive_read_data_skip(reader.get()) != ARCHIVE_OK)
                return false;
            continue;
        }
        if (file.isOpen() || !size || archive_entry_filetype(entry) != AE_IFREG ||
            archive_entry_symlink(entry) || archive_entry_hardlink(entry) || archive_entry_sparse_count(entry) ||
            !file.open(QIODevice::WriteOnly | QIODevice::NewOnly, privateFile) ||
            !copyInstaller(reader.get(), file, size))
            return false;
    }
    if (status != ARCHIVE_EOF || !file.isOpen() || !file.flush() ||
        !file.setPermissions(privateFile | QFile::ExeOwner))
        return false;
    cleanup.dismiss();
    return true;
}

}
