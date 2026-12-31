#include "takeoutfiles.h"
#include "files.h"

#include <archive.h>
#include <archive_entry.h>
#include <QFile>
#include <QFileInfo>
#include <QSet>
#include <QtEndian>
#include <memory>

namespace videre::transfer {
namespace {

constexpr qsizetype archiveLimit = 64 * 1024 * 1024;
constexpr qsizetype directoryLimit = 4 * 1024 * 1024;
constexpr qsizetype csvLimit = 16 * 1024 * 1024;
constexpr int entryLimit = 4096;
constexpr int fileLimit = 256;
constexpr int nameLimit = 1024;

void require(bool valid) {
    if (!valid)
        throw TakeoutError{QObject::tr("Choose an intact, unencrypted Takeout ZIP or a playlist CSV.")};
}

void checkSize(bool valid) {
    if (!valid)
        throw TakeoutError{
            QObject::tr("Choose a ZIP up to 64 MiB with at most 4,096 entries and 256 music CSVs. "
                        "Each CSV can be up to 10 MiB and all selected CSVs up to 16 MiB.")};
}

quint16 word(QByteArrayView data, qsizetype offset) {
    return qFromLittleEndian<quint16>(data.data() + offset);
}

quint32 dword(QByteArrayView data, qsizetype offset) {
    return qFromLittleEndian<quint32>(data.data() + offset);
}

QByteArray readAt(QFile &file, qint64 offset, qsizetype length) {
    require(file.seek(offset));
    const auto data = file.read(length);
    require(data.size() == length);
    return data;
}

bool youtubeFolder(const QString &path) {
    return path.section('/', 0, -2).contains("youtube", Qt::CaseInsensitive) && path.contains('/');
}

bool musicFile(const QString &path) {
    if (!youtubeFolder(path))
        return false;
    const auto parts = path.toLower().split('/');
    const auto &name = parts.last();
    return parts.contains("playlist") || parts.contains("playlists") || name.contains("liked") ||
           (name.contains("music") && name.contains("library") && name.contains("song"));
}

struct Entry {
    QString path;
    qint64 size;
    quint16 method;
};

QHash<QString, qint64> directory(QFile &file) {
    constexpr qsizetype endRecord = 22;
    constexpr qsizetype zip64Locator = 20;
    constexpr qsizetype directoryHeader = 46;
    constexpr qsizetype localHeader = 30;
    constexpr quint16 encrypted = 1;
    constexpr quint16 stored = 0;
    constexpr quint16 deflated = 8;
    const auto length = file.size();
    const auto start = qMax<qint64>(0, length - endRecord - 0xffff - zip64Locator);
    const auto tail = readAt(file, start, length - start);
    auto end = tail.lastIndexOf("PK\x05\x06");
    require(end >= 0 && end + endRecord <= tail.size() &&
            end + endRecord + word(tail, end + 20) == tail.size() && dword(tail, end + 4) == 0 &&
            word(tail, end + 8) == word(tail, end + 10) &&
            (end < zip64Locator || dword(tail, end - zip64Locator) != 0x07064b50));
    const auto count = word(tail, end + 10);
    const auto size = dword(tail, end + 12);
    const qint64 offset = dword(tail, end + 16);
    checkSize(count <= entryLimit && size <= directoryLimit);
    require(offset + size == start + end);
    const auto bytes = readAt(file, offset, size);
    QByteArrayView records(bytes);
    QSet<QString> names;
    QList<Entry> candidates;
    bool scoped = false;
    for (int n = 0; n < count; ++n) {
        require(records.size() >= directoryHeader && dword(records, 0) == 0x02014b50);
        const auto flags = word(records, 8);
        const auto method = word(records, 10);
        const auto compressed = dword(records, 20);
        const auto expanded = dword(records, 24);
        const auto nameSize = word(records, 28);
        const auto recordSize = directoryHeader + nameSize + word(records, 30) + word(records, 32);
        const qint64 localOffset = dword(records, 42);
        require(recordSize <= records.size() && nameSize > 0 && nameSize <= 4 * nameLimit &&
                !(flags & encrypted) && word(records, 34) == 0 &&
                localOffset + localHeader + nameSize + compressed <= offset);
        const auto name = records.sliced(directoryHeader, nameSize);
        require(name.isValidUtf8());
        const auto path = QString::fromUtf8(name);
        require(path.size() <= nameLimit && !names.contains(path) && !path.startsWith('/') &&
                !path.contains(':') && !path.contains('\\'));
        for (const auto c : path)
            require(c.unicode() >= 32 && c.unicode() != 127);
        for (const auto &part : path.split('/'))
            require(part != "." && part != "..");
        const auto local = readAt(file, localOffset, localHeader + nameSize);
        require(dword(local, 0) == 0x04034b50 && word(local, 6) == flags && word(local, 8) == method &&
                word(local, 26) == nameSize && QByteArrayView(local).sliced(localHeader) == name &&
                localOffset + local.size() + word(local, 28) + compressed <= offset);
        names.insert(path);
        scoped |= youtubeFolder(path);
        if (path.endsWith(".csv", Qt::CaseInsensitive))
            candidates.append({path, expanded, method});
        records = records.sliced(recordSize);
    }
    require(records.isEmpty());
    QHash<QString, qint64> selected;
    auto remaining = csvLimit;
    for (const auto &candidate : std::as_const(candidates)) {
        if (scoped && !musicFile(candidate.path))
            continue;
        checkSize(candidate.size <= documentLimit && candidate.size <= remaining &&
                  selected.size() < fileLimit);
        require(candidate.method == stored || candidate.method == deflated);
        selected.insert(candidate.path, candidate.size);
        remaining -= candidate.size;
    }
    return selected;
}

void readZip(QFile &file, const ReadCsv &read) {
    auto selected = directory(file);
    if (selected.isEmpty())
        return;
    using Reader = std::unique_ptr<archive, decltype(&archive_read_free)>;
    Reader reader(archive_read_new(), archive_read_free);
    constexpr auto blockSize = 64 * 1024;
    require(reader && file.seek(0) && archive_read_support_filter_none(reader.get()) == ARCHIVE_OK &&
            archive_read_support_format_zip_seekable(reader.get()) == ARCHIVE_OK &&
            archive_read_set_format_option(reader.get(), "zip", "hdrcharset", "UTF-8") == ARCHIVE_OK &&
            archive_read_open_fd(reader.get(), file.handle(), blockSize) == ARCHIVE_OK);
    archive_entry *entry = nullptr;
    while (!selected.isEmpty()) {
        require(archive_read_next_header(reader.get(), &entry) == ARCHIVE_OK);
        const auto *name = archive_entry_pathname_utf8(entry);
        require(name && !archive_entry_is_encrypted(entry));
        const auto path = QString::fromUtf8(name);
        if (!selected.contains(path)) {
            require(archive_read_data_skip(reader.get()) == ARCHIVE_OK);
            continue;
        }
        const auto size = selected.take(path);
        require(archive_entry_filetype(entry) == AE_IFREG && archive_entry_size(entry) == size);
        QByteArray data(size + 1, Qt::Uninitialized);
        qsizetype used = 0;
        while (true) {
            const auto count = archive_read_data(reader.get(), data.data() + used, data.size() - used);
            require(count >= 0 && used + count <= size);
            if (!count)
                break;
            used += count;
        }
        require(used == size);
        data.truncate(used);
        read(path, data);
    }
}

}

void readTakeoutFiles(const QString &path, const ReadCsv &read) {
    QFile file(path);
    const QFileInfo info(file);
    if (!info.isFile() || !file.open(QIODevice::ReadOnly | QIODevice::Unbuffered))
        throw TakeoutError{QObject::tr("Choose a readable Takeout ZIP or playlist CSV.")};
    checkSize(file.size() <= archiveLimit);
    if (info.suffix().compare("zip", Qt::CaseInsensitive) == 0 || file.peek(4) == "PK\x03\x04") {
        readZip(file, read);
        return;
    }
    require(info.suffix().compare("csv", Qt::CaseInsensitive) == 0);
    checkSize(file.size() <= documentLimit);
    const auto data = file.read(documentLimit + 1);
    checkSize(data.size() <= documentLimit);
    require(file.error() == QFileDevice::NoError && file.atEnd());
    read(info.fileName(), data);
}
}
