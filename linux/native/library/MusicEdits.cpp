#include "FileRevision.h"
#include "LocalDocuments.h"
#include "MusicMetadata.h"

#include <QBuffer>
#include <QDate>
#include <QImageReader>
#include <QRegularExpression>
#include <QScopeGuard>
#include <QStringConverter>
#include <QtEndian>

#include <cerrno>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

namespace videre::library {
namespace {

constexpr int maxTagBytes = 8 * 1024 * 1024;

bool fail(QString *error, const QString &message) {
    if (error)
        *error = message;
    return false;
}

bool permitted(const Track &track) {
    if (track.isCue() || !isAudioFile(track.path) || fileRevision(track.path) != track.revision)
        return false;
    return track.root.isEmpty() || (QFileInfo(track.root).canonicalFilePath() == track.root &&
                                    track.path.startsWith(track.root == "/" ? "/" : track.root + '/'));
}

bool validMpeg(QFile &file, qint64 offset) {
    constexpr int rates[] = {44100, 48000, 32000};
    constexpr int mpeg1[] = {0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320};
    constexpr int mpeg2[] = {0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160};
    int lastRate = -1;
    for (int i = 0; i < 3; ++i) {
        if (!file.seek(offset))
            return false;
        uchar header[4];
        if (file.read(reinterpret_cast<char *>(header), 4) != 4 || header[0] != 0xff ||
            (header[1] & 0xe6) != 0xe2)
            return false;
        const int version = (header[1] >> 3) & 3;
        const int bitrate = header[2] >> 4;
        const int index = (header[2] >> 2) & 3;
        if (version == 1 || bitrate == 0 || bitrate == 15 || index == 3)
            return false;
        const int rate = rates[index] / (version == 3 ? 1 : version == 2 ? 2 : 4);
        if (i && rate != lastRate)
            return false;
        lastRate = rate;
        offset +=
            (version == 3 ? 144000 * mpeg1[bitrate] : 72000 * mpeg2[bitrate]) / rate + ((header[2] >> 1) & 1);
        if (offset > file.size())
            return false;
    }
    return true;
}

int decodeSize(const char *data, bool safe) {
    quint32 size = 0;
    for (int i = 0; i < 4; ++i) {
        const auto byte = uchar(data[i]);
        if (safe && byte > 127)
            return -1;
        size = (size << (safe ? 7 : 8)) | byte;
    }
    return size > maxTagBytes ? -1 : int(size);
}

QByteArray sizeBytes(int size, bool safe) {
    QByteArray bytes(4, Qt::Uninitialized);
    for (int i = 3; i >= 0; --i) {
        bytes[i] = char(size & (safe ? 127 : 255));
        size >>= safe ? 7 : 8;
    }
    return bytes;
}

bool ordinaryText(const QString &value) {
    return value.size() <= 1024 && value.isValidUtf16() &&
           std::none_of(value.begin(), value.end(),
                        [](QChar c) { return c.category() == QChar::Other_Control; });
}

QByteArray encoded(const QString &text, int version) {
    if (version == 4)
        return text.toUtf8();
    if (text.isEmpty())
        return {};
    QByteArray bytes(2 + text.size() * 2, Qt::Uninitialized);
    bytes[0] = char(0xfe);
    bytes[1] = char(0xff);
    qToBigEndian<quint16>(text.utf16(), text.size(), bytes.data() + 2);
    return bytes;
}

std::optional<QString> decoded(QByteArrayView frame) {
    if (frame.isEmpty())
        return {};
    auto bytes = frame.sliced(1);
    const auto encoding = uchar(frame[0]);
    if (encoding > 3 || ((encoding == 1 || encoding == 2) && bytes.size() % 2))
        return {};
    if (encoding == 1 && !bytes.startsWith("\xfe\xff") && !bytes.startsWith("\xff\xfe"))
        return {};
    const auto codec = encoding == 0   ? QStringConverter::Latin1
                       : encoding == 1 ? QStringConverter::Utf16
                       : encoding == 2 ? QStringConverter::Utf16BE
                                       : QStringConverter::Utf8;
    QStringDecoder decoder(codec, QStringConverter::Flag::Stateless);
    QString result = decoder(bytes);
    if (result.endsWith(QChar::Null))
        result.chop(1);
    if (decoder.hasError() || !ordinaryText(result))
        return {};
    return result;
}

class Id3Tag {
  public:
    bool read(QFile &file) {
        const auto header = file.read(10);
        if (!header.startsWith("ID3"))
            return validMpeg(file, 0);
        if (header.size() != 10 || (header[3] != 3 && header[3] != 4) || header[4] || header[5])
            return false;
        version = header[3];
        const int size = decodeSize(header.constData() + 6, true);
        if (size < 0 || size > maxTagBytes - 10)
            return false;
        const auto data = file.read(size);
        originalSize = size + 10;
        if (data.size() != size || !validMpeg(file, originalSize))
            return false;
        int pos = 0;
        while (pos < size && data[pos]) {
            if (pos + 10 > size || frames.size() >= 8192)
                return false;
            const auto id = data.mid(pos, 4);
            if (!std::all_of(id.begin(), id.end(),
                             [](char c) { return (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9'); }))
                return false;
            const auto length = decodeSize(data.constData() + pos + 4, version == 4);
            if (length <= 0 || pos + length + 10 > size)
                return false;
            if ((data[pos + 8] & (version == 3 ? 0x80 : 0x40)) || id == "LINK" || id == "SEEK" ||
                id == "RBUF" || id == "ASPI" || id == "CHAP" || id == "CTOC")
                return false;
            frames.append(data.mid(pos, length + 10));
            pos += length + 10;
        }
        return std::all_of(data.cbegin() + pos, data.cend(), [](char c) { return !c; });
    }

    bool update(const Track &before, const Track &after) {
        if (before.path != after.path)
            return false;
        if (!setText("TIT2", before.title, after.title) || !setText("TPE1", before.artist, after.artist) ||
            !setText("TALB", before.album, after.album) ||
            !setText("TPE2", before.albumArtist, after.albumArtist) ||
            !setText("TCON", before.genre, after.genre) ||
            !setText("TSOT", before.titleSort, after.titleSort) ||
            !setText("TSOP", before.artistSort, after.artistSort) ||
            !setText("TSOA", before.albumSort, after.albumSort) ||
            !setText("TSO2", before.albumArtistSort, after.albumArtistSort) ||
            !setPosition("TRCK", {before.trackNumber, before.trackTotal}, {after.trackNumber, after.trackTotal}) ||
            !setPosition("TPOS", {before.discNumber, before.discTotal}, {after.discNumber, after.discTotal}))
            return false;
        if (before.date == after.date)
            return true;
        const auto date = after.date;
        if (!date.isEmpty()) {
            const auto full = date.size() == 4                   ? date + "-01-01"
                              : date.size() == 7 && version == 4 ? date + "-01"
                                                                 : date;
            const auto parsed = QDate::fromString(full, Qt::ISODate);
            if (!parsed.isValid() || parsed.toString(Qt::ISODate) != full)
                return false;
        }
        if (version == 4)
            return setText("TDRL", date);
        if (find("TDRL") != -1 || find("TDRC") != -1)
            return false;
        return setText("TYER", date.left(4)) &&
               setText("TDAT", date.size() == 10 ? date.right(2) + date.mid(5, 2) : QString());
    }

    bool lyrics(const QString &text) {
        static const QRegularExpression control("[\\x00-\\x08\\x0b\\x0c\\x0e-\\x1f\\x7f-\\x9f]");
        if (text.trimmed().isEmpty() || text.size() > 128 * 1024 || !text.isValidUtf16() ||
            text.contains(control))
            return false;
        int previous = -1;
        for (int i = 0; i < frames.size(); ++i) {
            const auto &frame = frames.at(i);
            if (!frame.startsWith("USLT"))
                continue;
            if (frame[9] || frame.size() < 15)
                return false;
            if (frame.mid(11, 3) != "eng")
                continue;
            const auto encoding = uchar(frame[10]);
            if (encoding > (version == 4 ? 3 : 1))
                return false;
            const int width = encoding == 1 || encoding == 2 ? 2 : 1;
            constexpr int descriptorStart = 14;
            int end = descriptorStart;
            while (end + width <= frame.size() && (frame[end] || (width == 2 && frame[end + 1])))
                end += width;
            if (end + width > frame.size())
                return false;
            if (end != descriptorStart) {
                const auto description = decoded(QByteArray(1, char(encoding)) +
                                                 frame.mid(descriptorStart, end - descriptorStart));
                if (!description)
                    return false;
                if (!description->isEmpty())
                    continue;
            }
            if (previous >= 0 || frame[8])
                return false;
            previous = i;
        }
        const auto descriptor = version == 4 ? QByteArray(1, '\0') : QByteArray("\xfe\xff\0\0", 4);
        const auto data =
            QByteArray(1, version == 4 ? '\3' : '\1') + "eng" + descriptor + encoded(text, version);
        replace("USLT", previous, data);
        return true;
    }

    bool artwork(const QByteArray &image, const QByteArray &mime) {
        int previous = -1;
        QByteArray label = "Front cover";
        label.append('\0');
        char encoding = 0;
        for (int i = 0; i < frames.size(); ++i) {
            const auto &frame = frames.at(i);
            if (!frame.startsWith("APIC"))
                continue;
            if (frame[8] || frame[9])
                return false;
            const auto mimeEnd = frame.indexOf('\0', 11);
            if (mimeEnd <= 11 || mimeEnd + 2 >= frame.size())
                return false;
            if (frame[mimeEnd + 1] != 3)
                continue;
            if (previous >= 0 || frame.mid(11, mimeEnd - 11) == "-->")
                return false;
            previous = i;
            encoding = frame[10];
            if (encoding < 0 || encoding > (version == 4 ? 3 : 1))
                return false;
            const int width = encoding == 1 || encoding == 2 ? 2 : 1;
            auto end = mimeEnd + 2;
            while (end + width <= frame.size() && (frame[end] || (width == 2 && frame[end + 1])))
                end += width;
            if (end + width >= frame.size())
                return false;
            label = frame.mid(mimeEnd + 2, end + width - mimeEnd - 2);
        }
        if (image.isEmpty() && previous == -1)
            return false;
        if (previous >= 0)
            frames.removeAt(previous);
        if (!image.isEmpty()) {
            const auto data = QByteArray(1, encoding) + mime + QByteArray("\0\3", 2) + label + image;
            frames.prepend(packed("APIC", data));
        }
        changed = true;
        return true;
    }

    std::optional<QByteArray> serialize() const {
        if (!changed || frames.size() > 8192)
            return {};
        if (frames.isEmpty())
            return QByteArray();
        int size = 0;
        for (const auto &frame : frames) {
            if (size + frame.size() > maxTagBytes - 10)
                return {};
            size += int(frame.size());
        }
        size = std::max(size, originalSize - 10);
        QByteArray data = "ID3" + QByteArray(1, char(version)) + QByteArray(2, '\0') + sizeBytes(size, true);
        data.reserve(size + 10);
        for (const auto &frame : frames)
            data.append(frame);
        data.append(QByteArray(size + 10 - data.size(), '\0'));
        return data;
    }

    int originalSize = 0;

  private:
    int version = 4;
    bool changed = false;
    QList<QByteArray> frames;

    int find(const QByteArray &name) const {
        int index = -1;
        for (int i = 0; i < frames.size(); ++i) {
            const auto &frame = frames.at(i);
            if (!frame.startsWith(name))
                continue;
            if (frame[8] || frame[9] || index >= 0)
                return -2;
            index = i;
        }
        return index;
    }

    QByteArray packed(const QByteArray &name, const QByteArray &data) const {
        return name + sizeBytes(data.size(), version == 4) + QByteArray(2, '\0') + data;
    }

    void replace(const QByteArray &name, int index, const QByteArray &data) {
        if (index < 0 && data.isEmpty())
            return;
        if (index >= 0)
            frames.removeAt(index);
        if (!data.isEmpty())
            frames.append(packed(name, data));
        changed = true;
    }

    bool setText(const QByteArray &name, const QString &value) {
        const int index = find(name);
        if (index == -2 || !ordinaryText(value))
            return false;
        if (index >= 0 && !decoded(QByteArrayView(frames.at(index)).sliced(10)))
            return false;
        replace(name, index,
                value.isEmpty() ? QByteArray()
                                : QByteArray(1, version == 4 ? '\3' : '\1') + encoded(value, version));
        return true;
    }

    bool setText(const QByteArray &name, const QString &before, const QString &after) {
        return before == after || setText(name, after);
    }

    struct Position {
        int number;
        int total;
        bool operator==(const Position &) const = default;
    };

    bool setPosition(const QByteArray &name, Position before, Position after) {
        if (before == after)
            return true;
        if (!validPosition(after.number, after.total))
            return false;
        auto number = QString::number(after.number);
        auto total = QString::number(after.total);
        const int index = find(name);
        if (index == -2)
            return false;
        if (index >= 0) {
            const auto old = decoded(QByteArrayView(frames.at(index)).sliced(10));
            if (!old)
                return false;
            static const QRegularExpression position(R"(^\s*([0-9]+)\s*(?:/\s*([0-9]+)\s*)?$)");
            const auto parts = position.match(*old);
            if (!parts.hasMatch() || !before.number || parts.captured(1).toInt() != before.number ||
                (parts.capturedLength(2) > 0 && !before.total) || parts.captured(2).toInt() != before.total)
                return false;
            if (before.number == after.number)
                number = parts.captured(1);
            if (before.total == after.total)
                total = parts.captured(2);
        }
        if (!after.number)
            return setText(name, {});
        return setText(name, after.total ? number + '/' + total : number);
    }
};

bool writeFile(QFile &source, QFile &stage, const QByteArray &tag, int skip, const FileRevision &before,
               std::stop_token stop) {
    if (stop.stop_requested() || stage.write(tag) != tag.size() || !source.seek(skip))
        return false;
    qint64 remaining = before.bytes - skip;
    constexpr int copyBuffer = 256 * 1024;
    QByteArray buffer(copyBuffer, Qt::Uninitialized);
    while (remaining > 0) {
        if (stop.stop_requested())
            return false;
        const auto count = source.read(buffer.data(), std::min<qint64>(remaining, buffer.size()));
        if (count <= 0 || stage.write(buffer.constData(), count) != count)
            return false;
        remaining -= count;
    }
    return true;
}

template <typename Edit>
bool editTag(const Track &track, Edit edit, QString *error, std::stop_token stop = {}) {
    if (error)
        error->clear();
    const QFileInfo info(track.path);
    if (info.suffix().compare("mp3", Qt::CaseInsensitive) || !permitted(track))
        return fail(error, "Choose an unchanged MP3 file from this folder.");
    return saveFile(
        track.path, track.revision,
        [&](QFile &source, QFile &stage, QString *error) {
            Id3Tag tag;
            if (!tag.read(source))
                return fail(error, "Editing requires an MP3 with ordinary ID3v2.3 or ID3v2.4 tags.");
            if (!edit(tag))
                return fail(error, "Cannot safely replace these tags. Check the values or try another file.");
            const auto bytes = tag.serialize();
            if (!bytes)
                return fail(error, "No valid tag changes to save.");
            if (!writeFile(source, stage, *bytes, tag.originalSize, track.revision, stop))
                return fail(error, "Could not save the updated audio.");
            return true;
        },
        error, stop);
}

}

bool writeTagsAndArtwork(const Track &before, const Track &after, const std::optional<QByteArray> &artwork,
                         QString *error, std::stop_token stop) {
    if (stop.stop_requested())
        return fail(error, QObject::tr("Save cancelled."));
    QByteArray mime;
    if (artwork && !artwork->isEmpty()) {
        constexpr int maxArtBytes = 4 * 1024 * 1024;
        if (artwork->size() > maxArtBytes)
            return fail(error, "Choose a cover of at most 4 MiB.");
        QBuffer data;
        data.setData(*artwork);
        data.open(QIODevice::ReadOnly);
        QImageReader reader(&data);
        const auto format = reader.format();
        const auto size = reader.size();
        if ((format != "jpeg" && format != "png") || size.isEmpty() || size.width() > 4096 ||
            size.height() > 4096 || reader.read().isNull())
            return fail(error, "Choose a JPEG or PNG image up to 4096 by 4096 pixels.");
        mime = "image/" + format;
    }
    return editTag(
        before,
        [&](Id3Tag &tag) { return tag.update(before, after) && (!artwork || tag.artwork(*artwork, mime)); },
        error, stop);
}

bool writeTags(const Track &before, const Track &after, QString *error) {
    return writeTagsAndArtwork(before, after, std::nullopt, error);
}

bool writeEmbeddedLyrics(const Track &before, const QString &text, QString *error, std::stop_token stop) {
    return editTag(before, [&](Id3Tag &tag) { return tag.lyrics(text); }, error, stop);
}

bool writeArtwork(const Track &before, const QByteArray &image, QString *error) {
    return writeTagsAndArtwork(before, before, image, error);
}

bool renameTrack(const Track &track, const QString &newName, QString *error, std::stop_token stop) {
    if (stop.stop_requested())
        return fail(error, QObject::tr("Rename cancelled."));
    if (error)
        error->clear();
    const QFileInfo info(track.path);
    static const QRegularExpression invalid(R"([/\\:*?"<>|])");
    const auto name = QFile::encodeName(newName);
    if (!ordinaryText(newName) || newName.trimmed() != newName || newName.startsWith('.') ||
        newName.contains(invalid) || name.size() > 255 || !newName.endsWith('.' + info.suffix()) ||
        newName == info.fileName())
        return fail(error, "Use a new file name with the same extension and no folder separators.");
    if (!permitted(track))
        return fail(error, "This file changed. Refresh the music folder.");
    const int directory = ::open(QFile::encodeName(info.absolutePath()).constData(),
                                 O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (directory < 0)
        return fail(error, "Cannot open the music folder.");
    auto cleanup = qScopeGuard([&] { ::close(directory); });
    const auto old = QFile::encodeName(info.fileName());
    if (!sameRevision(directory, old, track.revision) || !permitted(track))
        return fail(error, "This file changed. Refresh the music folder.");
    if (stop.stop_requested())
        return fail(error, QObject::tr("Rename cancelled."));
    if (::renameat2(directory, old.constData(), directory, name.constData(), RENAME_NOREPLACE))
        return fail(error, errno == EEXIST ? "A file already has that name." : "Cannot rename the file.");
    if (!sameRevision(directory, name, track.revision)) {
        if (::renameat2(directory, name.constData(), directory, old.constData(), RENAME_NOREPLACE))
            return fail(error, "The file changed during rename. Check both names and refresh the folder.");
        return fail(error, "The file changed during rename. Refresh the folder.");
    }
    if (::fsync(directory))
        return fail(error, "The file was renamed, but the directory could not be synchronized.");
    return true;
}

}
