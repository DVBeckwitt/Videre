#include "LibraryMedia.h"
#include "FileRevision.h"

#include <QCryptographicHash>
#include <QDir>

namespace videre::library {
namespace {

QString digest(QByteArrayView data) {
    return QString::fromLatin1(QCryptographicHash::hash(data, QCryptographicHash::Sha256).toHex());
}

QString revisionKey(const FileRevision &revision) {
    return digest(QByteArray::number(revision.device) + ':' + QByteArray::number(revision.inode) + ':' +
                  QByteArray::number(revision.bytes) + ':' + QByteArray::number(revision.modifiedNs) + ':' +
                  QByteArray::number(revision.changedNs));
}

QString itemId(const QUrl &url, const QString &cuePath, qint64 start, qint64 end) {
    QByteArray bytes = url.toEncoded();
    if (start >= 0)
        bytes += '\0' + cuePath.toUtf8() + '\0' + QByteArray::number(start) + ':' + QByteArray::number(end);
    return "device:" + digest(bytes);
}

bool authorized(const QString &path, const QStringList &folders) {
    for (const auto &folder : folders) {
        if (path.startsWith(folder.endsWith('/') ? folder : folder + '/'))
            return true;
    }
    return false;
}

}

QString localId(const Track &track) {
    return itemId(QUrl::fromLocalFile(track.path), track.cuePath, track.cueStartUs, track.cueEndUs);
}

MediaItem localItem(const Track &track) {
    MediaItem item;
    item.kind = Kind::LocalAudio;
    item.url = QUrl::fromLocalFile(track.path);
    item.id = itemId(item.url, track.cuePath, track.cueStartUs, track.cueEndUs);
    item.title = track.title;
    item.author = track.artist;
    item.album = track.album;
    item.durationMs = track.durationMs;
    item.extra = {{"libraryPath", true}, {"revision", revisionKey(track.revision)}};
    item.extra.insert("explicit", track.isExplicit);
    if (!track.genre.isEmpty())
        item.extra.insert("genre", track.genre);
    if (!track.albumArtist.isEmpty())
        item.extra.insert("albumArtist", track.albumArtist);
    if (track.isCue()) {
        item.extra.insert("cuePath", track.cuePath);
        item.extra.insert("cueStartUs", track.cueStartUs);
        if (track.cueEndUs >= 0)
            item.extra.insert("cueEndUs", track.cueEndUs);
        if (track.cueRevision)
            item.extra.insert("cueRevision", revisionKey(*track.cueRevision));
    }
    auto add = [&item](const QString &key, const std::optional<double> &value) {
        if (value)
            item.extra.insert(key, *value);
    };
    add("trackGainDb", track.trackGainDb);
    add("albumGainDb", track.albumGainDb);
    add("trackPeak", track.trackPeak);
    add("albumPeak", track.albumPeak);
    return item;
}

bool matchesFile(const MediaItem &item, const QStringList &folders) {
    if (item.kind != Kind::LocalAudio || !item.extra.value("libraryPath").toBool() ||
        !item.url.isLocalFile() || !item.url.authority().isEmpty() || item.url.hasFragment() ||
        item.url.hasQuery())
        return false;
    const QString path = item.url.toLocalFile();
    if (!authorized(path, folders))
        return false;
    const auto revision = fileRevision(path);
    if (!revision || revisionKey(*revision) != item.extra.value("revision").toString())
        return false;
    const auto cue = item.extra.value("cuePath").toString();
    const auto start = item.extra.value("cueStartUs").toInteger(-1);
    const auto end = item.extra.value("cueEndUs").toInteger(-1);
    if (!cue.isEmpty() || start != -1 || end != -1) {
        if (start < 0 || (end != -1 && end <= start) || !authorized(cue, folders))
            return false;
        const auto sheet = fileRevision(cue);
        if (!sheet || revisionKey(*sheet) != item.extra.value("cueRevision").toString())
            return false;
    }
    return itemId(item.url, cue, start, end) == item.id;
}

}
