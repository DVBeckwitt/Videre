#include "FileRevision.h"
#include "LocalDocuments.h"
#include "MusicMetadata.h"

#include <QBuffer>
#include <QCoreApplication>
#include <QDataStream>
#include <QTemporaryDir>
#include <QtEndian>
#include <stdexcept>
#include <sys/file.h>
#include <sys/xattr.h>
#include <unistd.h>
#include <utility>

using namespace videre::library;

namespace {

void check(bool ok, const char *message, const QString &error = {}) {
    if (!ok) throw std::runtime_error(QString("%1: %2").arg(message, error).toStdString());
}

QByteArray encodedSize(int value, bool safe) {
    QByteArray bytes(4, '\0');
    for (int i = 3; i >= 0; --i) {
        bytes[i] = char(value & (safe ? 127 : 255));
        value >>= safe ? 7 : 8;
    }
    return bytes;
}

QByteArray frame(const QByteArray &name, const QByteArray &payload, int version = 4) {
    return name + encodedSize(payload.size(), version == 4) + QByteArray(2, '\0') + payload;
}

QByteArray text(const QByteArray &name, const QByteArray &value, int version = 4) {
    return frame(name, QByteArray(1, version == 4 ? '\3' : '\0') + value, version);
}

QByteArray tag(const QByteArray &frames, int version = 4) {
    return "ID3" + QByteArray(1, char(version)) + QByteArray(2, '\0') + encodedSize(frames.size(), true) + frames;
}

QByteArray payload() {
    const auto silentFrame = QByteArray::fromHex("fffb9000") + QByteArray(413, '\0');
    return silentFrame.repeated(40);
}

QByteArray picture(QRgb color) {
    QImage image(32, 16, QImage::Format_RGB32);
    image.fill(color);
    QByteArray data;
    QBuffer device(&data);
    check(device.open(QIODevice::WriteOnly) && image.save(&device, "PNG"), "generate PNG");
    return data;
}

QByteArray bytes(const QString &path) {
    QFile input(path);
    check(input.open(QIODevice::ReadOnly), "open fixture");
    return input.readAll();
}

void save(const QString &path, const QByteArray &data) {
    QFile output(path);
    check(output.open(QIODevice::WriteOnly) && output.write(data) == data.size(), "write fixture");
}

Track read(const QString &path) {
    QString error;
    auto track = readMetadata(path, &error);
    check(track.has_value(), "read metadata", error);
    return *track;
}

void metadata(const QTemporaryDir &dir) {
    const auto path = dir.filePath("music #1.MP3");
    const auto cover = picture(Qt::red);
    const auto fields = text("TIT2", "Title") + text("TPE1", "Artist") + text("TPE2", "Album Artist") +
                        text("TALB", "Album") + text("TCON", "Folk") + text("TRCK", "03/17") + text("TPOS", "1/2") +
                        text("TDRC", "2024-02-29") + text("TSOP", "Sort Artist") + text("TSOA", "Sort Album") +
                        text("TSOT", "Sort Title") + text("TSO2", "Sort Group") +
                        text("TXXX", QByteArray("REPLAYGAIN_TRACK_GAIN\0-2.75 dB", 30)) +
                        text("TXXX", QByteArray("REPLAYGAIN_ALBUM_PEAK\0"
                                                "0.95",
                                                26)) +
                        frame("USLT", QByteArray("\3eng\0", 5) + "Line one\nLine two") +
                        frame("APIC", QByteArray("\0image/png\0\3Front\0", 18) + cover);
    save(path, tag(fields) + payload());
    check(bytes(path).endsWith(payload()), "MPEG fixture audio");
    auto track = read(path);
    check(track.title == "Title" && track.artist == "Artist" && track.album == "Album" &&
              track.albumArtist == "Album Artist" && track.genre == "Folk",
          "embedded labels");
    check(track.trackNumber == 3 && track.trackTotal == 17 && track.discNumber == 1 && track.discTotal == 2 &&
              track.date == "2024-02-29",
          "positions, totals and date");
    check(track.artistSort == "Sort Artist" && track.albumSort == "Sort Album" && track.titleSort == "Sort Title" &&
              track.albumArtistSort == "Sort Group",
          "sort metadata");
    check(track.trackGainDb == -2.75 && track.albumPeak == 0.95, "ReplayGain units");
    check(track.sampleRateHz == 44100 && track.durationMs > 1000 && track.codec == "mp3" && track.channels == 2 &&
              track.bitrateBps == 128000,
          "audio format");
    check(track.embeddedArt && readArtwork(track, 12).size() == QSize(12, 6), "scaled embedded cover");
    check(readEmbeddedLyrics(track) == "Line one\nLine two", "embedded lyrics");
    save(path, "corrupt");
    check(!readMetadata(path) && readArtwork(track, 12).isNull() && readEmbeddedLyrics(track).isEmpty(),
          "reject stale and damaged audio");
}

void adjacent(const QTemporaryDir &dir) {
    const auto path = dir.filePath("untagged.wav");
    QByteArray data;
    QDataStream wave(&data, QIODevice::WriteOnly);
    wave.setByteOrder(QDataStream::LittleEndian);
    wave.writeRawData("RIFF", 4);
    wave << quint32(16036);
    wave.writeRawData("WAVEfmt ", 8);
    wave << quint32(16) << quint16(1) << quint16(1) << quint32(8000) << quint32(16000) << quint16(2) << quint16(16);
    wave.writeRawData("data", 4);
    wave << quint32(16000);
    save(path, data + QByteArray(16000, '\0'));
    auto track = read(path);
    check(track.durationMs == 1000 && track.channels == 1 && track.sampleRateHz == 8000 &&
              track.title == "untagged" && !track.embeddedArt,
          "WAV fallback");
    track.coverPath = dir.filePath("cover.png");
    save(track.coverPath, picture(Qt::green));
    check(readArtwork(track, 16).size() == QSize(16, 8), "adjacent artwork");
    const auto linked = dir.filePath("linked.png");
    check(QFile::link(track.coverPath, linked), "create link");
    track.coverPath = linked;
    check(readArtwork(track, 16).isNull(), "ignore linked artwork");
    check(!isAudioFile("track.pdf") && isAudioFile("Track.FLAC"), "audio suffixes");
}

void edits(const QTemporaryDir &dir, int version) {
    const auto path = dir.filePath(QString("tests %1.mp3").arg(version));
    const auto unknown = frame("PRIV", QByteArray("owner\0", 6) + QByteArray(230, 'p'), version);
    const auto original =
        tag(text("TIT2", "Original", version) + text("TRCK", "5/9", version) + unknown, version) + payload();
    save(path, original);
    const auto name = QFile::encodeName(path);
    check(::chmod(name.constData(), 0600) == 0, "set source mode");
    const auto attribute = ::setxattr(name.constData(), "user.videre", "test", 4, 0);
    check(!attribute || errno == ENOTSUP, "set source extended attribute");
    const auto before = read(path);
    auto edited = before;
    edited.title = QString::fromUtf8("Nuit étoilée 北");
    edited.artist = "Fixture";
    edited.album = "Test album";
    edited.date = "2024-02-29";
    edited.trackNumber = 8;
    QString error;
    check(writeTags(before, edited, &error), "edit text", error);
    const auto raw = bytes(path);
    check(raw.endsWith(payload()) && raw.contains(unknown), "untouched audio and private frames");
    struct stat info{};
    check(::stat(name.constData(), &info) == 0 && (info.st_mode & 0777) == 0600, "preserve file mode");
    if (!attribute) {
        QByteArray data(4, '\0');
        check(::getxattr(name.constData(), "user.videre", data.data(), data.size()) == 4 && data == "test",
              "preserve extended attribute");
    }
    check(!writeTags(before, edited, &error) && !error.isEmpty() && bytes(path) == raw, "stale edit refused",
          error);
    auto current = read(path);
    check(current.title == edited.title && current.artist == edited.artist && current.album == edited.album &&
              current.trackNumber == 8 && current.trackTotal == 9 && current.date == edited.date,
          "refresh edited metadata", current.title + " " + current.date);
    auto invalid = current;
    invalid.trackNumber = 10;
    check(!writeTags(current, invalid) && bytes(path) == raw,
          "reject new track number greater than preserved total");
    check(!writeArtwork(current, "unreadable") && bytes(path) == raw, "reject invalid image");
    QFile lock(path);
    check(lock.open(QIODevice::ReadOnly) && !::flock(lock.handle(), LOCK_EX | LOCK_NB), "hold file");
    check(!writeEmbeddedLyrics(current, "concurrent") && bytes(path) == raw, "reject conflicting writer");
    lock.close();

    check(writeEmbeddedLyrics(current, "Line one\nLigne deuxième", &error), "embed lyrics", error);
    if (version == 3) {
        const auto data = bytes(path);
        const auto offset = data.indexOf("USLT");
        check(offset >= 0 && data.mid(offset + 10, 10) == QByteArray::fromHex("01656e67feff0000feff"),
              "UTF-16 lyric descriptor and text each start with a byte-order mark");
    }
    current = read(path);
    check(readEmbeddedLyrics(current) == "Line one\nLigne deuxième", "lyric round trip",
          readEmbeddedLyrics(current));
    check(writeEmbeddedLyrics(current, "Replacement", &error), "replace lyrics", error);
    current = read(path);
    check(readEmbeddedLyrics(current) == "Replacement" && bytes(path).count("USLT") == 1, "replace a single USLT");
    check(writeArtwork(current, picture(qRgb(15, 30, 45)), &error), "embed cover", error);
    current = read(path);
    auto cover = readArtwork(current, 16, &error);
    check(!cover.isNull() && cover.pixelColor(0, 0) == QColor(15, 30, 45), "read new cover", error);
    check(writeArtwork(current, picture(qRgb(55, 60, 70)), &error), "replace cover", error);
    current = read(path);
    check(bytes(path).count("APIC") == 1, "single front cover");
    check(writeArtwork(current, {}, &error), "remove cover", error);
    current = read(path);
    check(!current.embeddedArt && readEmbeddedLyrics(current) == "Replacement" && bytes(path).endsWith(payload()) &&
              bytes(path).contains(unknown),
          "other streams survived");
    const auto linked = dir.filePath(QString("alias%1.mp3").arg(version));
    check(::link(name.constData(), QFile::encodeName(linked).constData()) == 0, "create hardlink");
    check(!writeEmbeddedLyrics(read(path), "alias") && bytes(path) == bytes(linked), "hardlink refusal");
    check(QFile::remove(linked), "remove fixture link");
    current = read(path);
    const auto sidecar = path + ".lrc";
    save(sidecar, "independent");
    save(linked, "occupied");
    check(!renameTrack(current, QFileInfo(linked).fileName(), &error) && !error.isEmpty() &&
              bytes(linked) == "occupied",
          "never replace an occupied name");
    check(!renameTrack(current, "../escape.mp3") && !renameTrack(current, "changed.wav") &&
              !renameTrack(current, ".hidden.mp3"),
          "reject invalid moves");
    const auto newName = QString("renamed-%1.mp3").arg(version);
    check(renameTrack(current, newName, &error), "rename file", error);
    check(!QFile::exists(path) && bytes(sidecar) == "independent" &&
              bytes(dir.filePath(newName)).endsWith(payload()),
          "rename preserves audio and adjacent files");
    check(QFile::link(dir.filePath(newName), path), "create audio symlink");
    check(!readMetadata(path) && !renameTrack(current, "other.mp3") && !writeTags(current, edited),
          "reject linked substitutions");
}

void flac(const QTemporaryDir &dir) {
    const auto path = dir.filePath("stereo.flac");
    // One synthetic 400-sample silent stereo frame at 8 kHz.
    const auto header =
        QByteArray::fromHex("664c6143800000220190019000001000001001f402f0000001906ad00f47d8ad4f12005b22b2caa48f78");
    const auto frame = QByteArray::fromHex("fff8741800018f43000000000000f154");
    save(path, header + frame);
    const auto item = read(path);
    check(item.codec == "flac" && item.sampleRateHz == 8000 && item.channels == 2 && item.durationMs == 50 &&
              item.bitrateBps > 0,
          "FLAC STREAMINFO properties");
    const auto comments = [&](const QList<QByteArray> &fields) {
        QByteArray data;
        QDataStream out(&data, QIODevice::WriteOnly);
        out.setByteOrder(QDataStream::LittleEndian);
        out << QByteArray("fixture") << quint32(fields.size());
        for (const auto &field : fields) out << field;
        auto stream = header;
        stream[4] = 0;
        save(path, stream + char(0x84) + encodedSize(data.size(), false).right(3) + data + frame);
        return read(path);
    };
    auto positions = comments({"TRACKNUMBER=04", "TRACKTOTAL=18", "DISCNUMBER=2", "DISCTOTAL=5"});
    check(positions.trackNumber == 4 && positions.trackTotal == 18 && positions.discNumber == 2 &&
              positions.discTotal == 5,
          "Vorbis track and disc totals");
    positions = comments({"TRACKNUMBER=6", "TOTALTRACKS=24", "DISCNUMBER=1", "TOTALDISCS=2"});
    check(positions.trackTotal == 24 && positions.discTotal == 2, "alternate Vorbis total fields");
    positions = comments({"TRACKNUMBER=6", "TRACKTOTAL=2", "DISCTOTAL=4"});
    check(positions.trackNumber == 6 && !positions.trackTotal && !positions.discNumber && !positions.discTotal,
          "ignore inconsistent totals");
    auto decorated = header;
    decorated[4] = 0;
    const auto image = picture(qRgb(15, 30, 45));
    QByteArray pictureBlock;
    QDataStream field(&pictureBlock, QIODevice::WriteOnly);
    field << quint32(3) << quint32(9);
    field.writeRawData("image/png", 9);
    field << quint32(0) << quint32(32) << quint32(16) << quint32(24) << quint32(0) << quint32(image.size());
    pictureBlock.append(image);
    save(path, decorated + char(0x86) + encodedSize(pictureBlock.size(), false).right(3) + pictureBlock + frame);
    const auto withImage = read(path);
    check(withImage.embeddedArt && readArtwork(withImage, 20).size() == QSize(20, 10), "FLAC embedded cover");
    auto unknown = header;
    unknown.replace(22, 4, QByteArray(4, '\0'));
    save(path, unknown + frame);
    check(read(path).durationMs == 50, "count packet durations without STREAMINFO sample total");
    save(path, header);
    check(!readMetadata(path), "reject a FLAC header without audio");
    save(path, header + QByteArray(frame.size(), 'X'));
    check(!readMetadata(path), "reject missing FLAC frame sync");
}

void positionEdits(const QTemporaryDir &dir, int version) {
    const auto path = dir.filePath(QString("positions-%1.mp3").arg(version));
    const auto title = text("TIT2", "Positions", version);
    const auto original = tag(title + text("TRCK", " 03 / 017 ", version) + text("TPOS", "01 / 02", version),
                              version) + payload();
    save(path, original);
    auto before = read(path);
    QString error;
    constexpr std::pair<int, int> invalidPairs[] = {{0, 1}, {2, 1}, {-1, 2}, {3, -1}, {3, 65536}, {65536, 0}};
    for (const auto &[number, total] : invalidPairs) {
        auto invalid = before;
        invalid.trackNumber = number;
        invalid.trackTotal = total;
        check(!writeTags(before, invalid, &error) && !error.isEmpty() && fileRevision(path) == before.revision,
              "refuse impossible positions");
    }
    auto after = before;
    after.trackTotal = 21;
    after.discNumber = 2;
    check(writeTags(before, after, &error), "edit one side of each position", error);
    before = read(path);
    const auto raw = bytes(path);
    check(before.trackNumber == 3 && before.trackTotal == 21 && before.discNumber == 2 &&
              before.discTotal == 2 &&
              raw.contains(version == 4 ? QByteArray("03/21") : QByteArray::fromHex("00300033002f00320031")) &&
              raw.contains(version == 4 ? QByteArray("2/02") : QByteArray::fromHex("0032002f00300032")),
          "preserve unchanged values and leading zeros");

    after = before;
    after.trackNumber = after.trackTotal = maxPosition;
    after.discTotal = 0;
    check(writeTags(before, after, &error), "set maximum position and clear only the disc total", error);
    before = read(path);
    check(before.trackNumber == maxPosition && before.trackTotal == maxPosition && before.discNumber == 2 &&
              before.discTotal == 0,
          "position bounds and partial clear");
    after = before;
    after.trackNumber = after.trackTotal = after.discNumber = 0;
    check(writeTags(before, after, &error), "clear both pairs", error);
    check(bytes(path).contains(title) && !bytes(path).contains("TRCK") && !bytes(path).contains("TPOS") &&
              bytes(path).endsWith(payload()),
          "clearing positions preserves other frames and audio");

    const auto custom = text("TXXX", QByteArray("TOTALTRACKS\0", 12) + "9", version) +
                        text("TXXX", QByteArray("DISCTOTAL\0", 10) + "6", version);
    save(path, tag(text("TRCK", "1/3", version) + text("TPOS", "2/4", version) + custom, version) + payload());
    before = read(path);
    check(before.trackTotal == 3 && before.discTotal == 4, "prefer ID3 position frames");
    after = before;
    after.trackTotal = after.discTotal = 0;
    check(writeTags(before, after, &error), "clear totals alongside unrelated custom tags", error);
    before = read(path);
    check(before.trackNumber == 1 && !before.trackTotal && before.discNumber == 2 && !before.discTotal &&
              bytes(path).contains(custom),
          "custom fields survive without restoring cleared totals");

    for (const auto &bad : {text("TPOS", "1/2/3", version),
                           text("TPOS", "1/2", version) + text("TPOS", "2/3", version)}) {
        const auto content = tag(title + bad, version) + payload();
        save(path, content);
        before = read(path);
        after = before;
        after.title = "Changed";
        after.discNumber = 3;
        after.discTotal = 4;
        check(!writeTags(before, after, &error) && !error.isEmpty() && bytes(path) == content,
              "retain malformed and duplicate positions without partial edits");
    }
}

void albumEdits(const QTemporaryDir &dir, int version) {
    const auto path = dir.filePath(QString("album-%1.mp3").arg(version));
    const auto oldImage = picture(qRgb(1, 2, 3));
    const auto newImage = picture(qRgb(4, 5, 6));
    const auto originalCover = frame("APIC", QByteArray("\0image/png\0\3Front\0", 18) + oldImage, version);
    const auto extra = frame("PRIV", QByteArray("owner\0private", 13), version);
    save(path, tag(text("TALB", "Original", version) + originalCover + extra, version) + payload());
    const auto original = read(path);
    auto changed = original;
    changed.album = "New album";
    changed.albumArtist = "New artist";
    QString error;
    const auto reject = [&](const Track &before, const Track &after, const QByteArray &image, const char *why) {
        const auto revision = fileRevision(path);
        const auto content = bytes(path);
        error.clear();
        check(!writeTagsAndArtwork(before, after, image, &error) && !error.isEmpty() &&
                  fileRevision(path) == revision && bytes(path) == content,
              why, error);
    };
    reject(original, changed, "invalid", "bad cover leaves album tags untouched");
    auto invalid = changed;
    invalid.date = "2023-02-29";
    reject(original, invalid, newImage, "bad tag leaves cover and other tags untouched");

    check(writeTagsAndArtwork(original, changed, newImage, &error), "update album and cover", error);
    const auto updated = read(path);
    const auto content = bytes(path);
    check(updated.album == changed.album && updated.albumArtist == changed.albumArtist && updated.embeddedArt &&
              content.contains(newImage) && !content.contains(oldImage) && content.count("APIC") == 1 &&
              content.contains(extra) && content.endsWith(payload()),
          "replace cover and labels together, preserving other frames and audio");

    auto labels = updated;
    labels.album = "Renamed";
    check(writeTagsAndArtwork(updated, labels, std::nullopt, &error), "leave existing cover", error);
    const auto renamed = read(path);
    check(renamed.album == labels.album && bytes(path).contains(newImage), "cover survived album edit");
    reject(updated, labels, oldImage, "stale tags cannot overwrite newer album edits");
    check(writeArtwork(renamed, oldImage, &error), "change cover independently", error);
    reject(renamed, renamed, QByteArray(), "stale cover cannot remove a newer image");

    const auto current = read(path);
    auto cleared = current;
    cleared.albumArtist.clear();
    check(writeTagsAndArtwork(current, cleared, QByteArray(), &error), "remove cover and album artist", error);
    const auto result = read(path);
    check(!result.embeddedArt && result.albumArtist.isEmpty() && result.album == labels.album &&
              bytes(path).contains(extra) && bytes(path).endsWith(payload()),
          "remove only the chosen album fields");
}

void releaseDates(const QTemporaryDir &dir) {
    const auto path = dir.filePath("release.mp3");
    const auto preserved = text("TIT2", "Title") + text("TDRC", "2020-03-25") + text("TDOR", "1982");
    save(path, tag(preserved) + payload());
    const auto original = read(path);
    auto changed = original;
    changed.date = "2024-02";
    QString error;
    check(writeTags(original, changed, &error), "add partial release date", error);
    const auto written = bytes(path);
    check(written.contains(preserved) && written.contains(text("TDRL", "2024-02")) && written.endsWith(payload()),
          "release date preserves recording and original dates");
    const auto updated = read(path);
    check(updated.date == changed.date, "display release date before recording date", updated.date);
    auto cleared = updated;
    cleared.date.clear();
    check(writeTags(updated, cleared, &error), "clear release date", error);
    const auto removed = bytes(path);
    check(removed.contains(preserved) && !removed.contains("TDRL") && read(path).date == original.date,
          "clearing a release date leaves the original recording date");
}

void cancelledEdits(const QTemporaryDir &dir) {
    const auto path = dir.filePath("cancel.mp3");
    const auto original = tag(text("TALB", "Original")) + payload();
    save(path, original);
    const auto track = read(path);
    auto edited = track;
    edited.album = "Cancelled";
    QString error;
    std::stop_source stop;
    const auto token = stop.get_token();
    const auto staged = [&](QFile &, QFile &output, QString *) {
        const auto updated = tag(text("TALB", "Cancelled")) + payload();
        check(output.write(updated) == updated.size(), "write staged file");
        stop.request_stop();
        return true;
    };
    check(!saveFile(path, track.revision, staged, &error, token) && token.stop_requested() &&
              !error.isEmpty() && fileRevision(path) == track.revision && bytes(path) == original,
          "cancelling a staged replacement leaves the original unchanged", error);
    error.clear();
    check(!writeTagsAndArtwork(track, edited, picture(qRgb(10, 20, 30)), &error, token) && !error.isEmpty() &&
              fileRevision(path) == track.revision && bytes(path) == original,
          "a cancelled album edit cannot start", error);
    error.clear();
    check(!writeEmbeddedLyrics(track, "Cancelled", &error, token) && !error.isEmpty() &&
              fileRevision(path) == track.revision && bytes(path) == original,
          "cancelled embedding preserves the source", error);
    error.clear();
    check(!renameTrack(track, "cancelled.mp3", &error, token) && !error.isEmpty() &&
              fileRevision(path) == track.revision && !QFile::exists(dir.filePath("cancelled.mp3")),
          "cancelled rename leaves the old name", error);
    check(QDir(dir.path()).entryList({".videre-*"}, QDir::Files | QDir::Hidden).isEmpty(),
          "cancelled writes leave no temporary files");
}

void coverOnly(const QTemporaryDir &dir) {
    const auto path = dir.filePath("cover-only.mp3");
    save(path, payload());
    QString error;
    check(writeArtwork(read(path), picture(qRgb(2, 3, 4)), &error), "add the only ID3 frame", error);
    const auto covered = read(path);
    check(covered.embeddedArt, "read the only cover");
    check(writeArtwork(covered, {}, &error), "remove the last ID3 frame", error);
    check(bytes(path) == payload() && !read(path).embeddedArt, "restore the bare MPEG stream");
}

void otherFrames(const QTemporaryDir &dir) {
    const auto path = dir.filePath("Pictures.mp3");
    const auto photo = frame("APIC", QByteArray("\0image/png\0\4Back\0", 17) + picture(qRgb(3, 2, 1)));
    const auto translated = frame("USLT", QByteArray("\3fra\0", 5) + "Autre");
    save(path, tag(text("TIT2", "Images") + photo + translated) + payload());
    QString error;
    const auto original = read(path);
    auto updated = original;
    updated.album = "New album";
    check(!writeTagsAndArtwork(original, updated, QByteArray(), &error) && !error.isEmpty() &&
              fileRevision(path) == original.revision,
          "unavailable front cover removal leaves tags and back cover untouched");
    check(writeArtwork(original, picture(qRgb(1, 2, 3)), &error), "add front beside back cover", error);
    const auto cover = readArtwork(read(path), 20);
    check(!cover.isNull() && cover.pixelColor(0, 0) == QColor(1, 2, 3), "read front first");
    check(writeArtwork(read(path), {}, &error), "remove front only", error);
    check(writeEmbeddedLyrics(read(path), "Added", &error), "add separate default language", error);
    check(readEmbeddedLyrics(read(path)) == "Added", "return updated lyrics alongside retained alternatives");
    const auto raw = bytes(path);
    check(raw.contains(photo) && raw.contains(translated) && raw.count("APIC") == 1 && raw.count("USLT") == 2 &&
              raw.endsWith(payload()),
          "retain non-target art and lyrics");
}

QByteArray integers(std::initializer_list<quint32> values) {
    QByteArray result;
    QDataStream output(&result, QIODevice::WriteOnly);
    for (auto value : values)
        output << value;
    return result;
}

QByteArray atom(const QByteArray &type, const QByteArray &body) {
    return integers({quint32(body.size() + 8)}) + type + body;
}

QByteArray ratedMp4(char rating) {
    constexpr quint32 rate = 8000;
    constexpr quint32 samples = 400;
    const auto type = atom("ftyp", "M4A " + integers({0}) + "isom");
    const auto pcm = atom("mdat", QByteArray(samples * 2, '\0'));
    const auto header = atom("mdhd", integers({0, 0, 0, rate, samples, 0}));
    const auto audio = atom("hdlr", integers({0, 0}) + "soun" + QByteArray(12, '\0'));
    const auto mono = atom("sowt", integers({0, 1, 0, 0, (1u << 16) | 16, 0, rate << 16}));
    const auto table =
        atom("stbl", atom("stsd", integers({0, 1}) + mono) + atom("stts", integers({0, 1, samples, 1})) +
                         atom("stsc", integers({0, 1, 1, samples, 1})) + atom("stsz", integers({0, 2, samples})) +
                         atom("stco", integers({0, 1, quint32(type.size() + 8)})));
    const auto track = atom("trak", atom("mdia", header + audio + atom("minf", table)));
    const auto handler = atom("hdlr", integers({0, 0}) + "mdirappl" + QByteArray(9, '\0'));
    const auto advisory = atom("rtng", atom("data", integers({21, 0}) + rating));
    const auto tags = atom("udta", atom("meta", integers({0}) + handler + atom("ilst", advisory)));
    return type + pcm + atom("moov", track + tags);
}

void explicitContent(const QTemporaryDir &dir) {
    const auto mp4 = dir.filePath("rating.m4a");
    for (int rating : {0, 1, 2, 3, 4}) {
        save(mp4, ratedMp4(char(rating)));
        check(read(mp4).isExplicit == (rating == 1 || rating == 4), "iTunes MP4 content advisory");
    }
    const auto mp3 = dir.filePath("rating.mp3");
    save(mp3, tag(text("TXXX", QByteArray("ITUNESADVISORY\0", 15) + "1")) + payload());
    check(read(mp3).isExplicit, "MP3 content advisory");
    save(mp3, tag(text("TXXX", QByteArray("RATING\0", 7) + "4")) + payload());
    check(!read(mp3).isExplicit, "do not infer content advisory from stars");
    int checks = 0;
    check(!readMetadata(mp3, nullptr, [&] { return ++checks > 1; }) && checks > 1,
          "cancel an active metadata read");
}

void unsupported(const QTemporaryDir &dir) {
    const auto path = dir.filePath("unsupported.mp3");
    const auto original = tag(text("TIT2", "First") + text("TIT2", "Second")) + payload();
    save(path, original);
    auto before = read(path);
    auto changed = before;
    changed.title = "New";
    check(!writeTags(before, changed) && bytes(path) == original, "ambiguous frames preserved");
    save(path, tag(text("TXXX", QByteArray("REPLAYGAIN_TRACK_GAIN\0", 22) + "3e4")) + payload());
    check(!read(path).trackGainDb, "reject invalid ReplayGain syntax");
    const auto emptyDescriptor = QByteArray::fromHex("01656e67fffe0000fffe4100");
    save(path, tag(frame("USLT", emptyDescriptor, 3), 3) + payload());
    check(writeEmbeddedLyrics(read(path), "Updated") && bytes(path).count("USLT") == 1 &&
              readEmbeddedLyrics(read(path)) == "Updated",
          "replace a blank UTF-16 descriptor with a byte-order mark");
    save(path, payload());
    before = read(path);
    changed = before;
    changed.title = "First embedded label";
    check(writeTags(before, changed) && read(path).title == changed.title && bytes(path).endsWith(payload()),
          "new tag on bare MPEG stream");
    check(QDir(dir.path()).entryList({".videre-*"}, QDir::Files | QDir::Hidden).isEmpty(),
          "temporary files cleaned up");
}

}

int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);
    QTemporaryDir dir;
    try {
        check(dir.isValid(), "temporary media directory");
        metadata(dir);
        adjacent(dir);
        flac(dir);
        edits(dir, 3);
        edits(dir, 4);
        releaseDates(dir);
        cancelledEdits(dir);
        coverOnly(dir);
        positionEdits(dir, 3);
        positionEdits(dir, 4);
        albumEdits(dir, 3);
        albumEdits(dir, 4);
        otherFrames(dir);
        explicitContent(dir);
        unsupported(dir);
    } catch (const std::exception &failure) {
        fprintf(stderr, "Local metadata: %s\n", failure.what());
        return 1;
    }
    return 0;
}
