#include "streams.h"
#include "accounts.h"
#include "core/durable.h"
#include "core/publisher.h"
#include "network/companions.h"
#include "stream_audio.h"
#include "stream_hls.h"
#include <QJsonArray>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QPointer>
#include <QRegularExpression>
#include <QSet>
#include <QTcpServer>
#include <QTcpSocket>
#include <QThread>
#include <QTimer>
#include <QUrl>
#include <QUrlQuery>
#include <QUuid>
#include <algorithm>
#include <limits>
#include <utility>

namespace videre {
namespace {
int positiveNumber(const QJsonValue &value) {
    const qint64 number = value.isString() ? value.toString().toLongLong() : value.toInteger();
    return number > 0 && number <= std::numeric_limits<int>::max() ? int(number) : 0;
}

int videoHeight(const QJsonObject &format) {
    if (int height = positiveNumber(format.value(u"height")))
        return height;
    static const QRegularExpression quality(QStringLiteral("^(\\d+)[pP]"));
    for (const auto *key : {"qualityLabel", "resolution"}) {
        const auto label = format.value(QLatin1String(key)).toString();
        if (label.isEmpty())
            continue;
        const auto match = quality.match(label);
        if (match.hasMatch())
            return match.captured(1).toInt();
    }
    const auto size = format.value(u"size").toString();
    if (size.contains('x'))
        return size.section('x', 1, 1).toInt();
    return 0;
}

bool unsafePath(const QString &path) {
    static const QRegularExpression controls(QStringLiteral(R"([\x00-\x1F\x7F\\]|%(?:2e|2f|5c|25))"),
                                             QRegularExpression::CaseInsensitiveOption);
    static const QSet<QString> accountPaths = {".",
                                               "..",
                                               "login",
                                               "signin",
                                               "sign-in",
                                               "logout",
                                               "signout",
                                               "sign-out",
                                               "register",
                                               "token_manager",
                                               "switchbackend",
                                               "auth",
                                               "authorize",
                                               "oauth",
                                               "oauth2",
                                               "outpost.goauthentik.io",
                                               "openid-connect",
                                               ".well-known",
                                               "saml"};
    if (controls.match(path).hasMatch() || path.contains("/if/flow/", Qt::CaseInsensitive))
        return true;
    for (const auto &component : path.split('/')) {
        if (accountPaths.contains(component.toLower()))
            return true;
    }
    return false;
}

bool sameOrigin(const QUrl &instance, const QUrl &url) {
    const int defaultPort = instance.scheme() == "https" ? 443 : 80;
    return instance.scheme() == url.scheme() && instance.host() == url.host() &&
           instance.port(defaultPort) == url.port(defaultPort);
}

constexpr auto playlistMime = "application/vnd.apple.mpegurl";
// Bound initial streams, captions and both rolling live windows together.
constexpr qsizetype maximumMediaLinks = 4096;

bool authorized(const QUrl &instance, const QUrl &url, bool caption, hls::Part part = hls::Part::None) {
    if (!url.isValid() || url.authority().contains('@') || url.hasFragment() || !sameOrigin(instance, url))
        return false;
    const QString path = url.path(QUrl::FullyDecoded);
    const QString prefix = instance.adjusted(QUrl::StripTrailingSlash).path(QUrl::FullyDecoded);
    if (!path.startsWith(prefix + '/') || unsafePath(path))
        return false;
    const QString endpoint = path.mid(prefix.size());
    if (caption)
        return endpoint.startsWith("/api/v1/captions/") && !endpoint.endsWith('/');
    const QString pathLower = endpoint.toLower();
    if (hls::playlist(part)) {
        return pathLower.startsWith("/api/manifest/hls_variant/") ||
               pathLower.startsWith("/api/manifest/hls_playlist/") ||
               (!pathLower.startsWith("/api/") && pathLower.endsWith(".m3u8"));
    }
    if (pathLower.contains("/api/manifest/") || pathLower.endsWith(".m3u8") || pathLower.endsWith(".m3u") ||
        pathLower.endsWith(".mpd"))
        return false;
    if (endpoint == "/videoplayback" || endpoint.startsWith("/videoplayback/"))
        return true;
    if (part != hls::Part::None) {
        static const QRegularExpression segment(QStringLiteral(R"(\.(ts|m4s|mp4|m4a|aac)$)"));
        return !pathLower.startsWith("/api/") && segment.match(pathLower).hasMatch();
    }
    static const QRegularExpression extension(
        QStringLiteral(R"(\.(mp4|m4a|webm|opus|ogg|aac|mp3|flac|wav|mkv)$)"),
        QRegularExpression::CaseInsensitiveOption);
    return !endpoint.startsWith("/api/") && extension.match(endpoint).hasMatch();
}

bool companionMedia(const QList<QUrl> &origins, const QUrl &target) {
    if (origins.isEmpty())
        return false;
    const auto path = target.path(QUrl::FullyEncoded);
    if (path != "/videoplayback" && !path.startsWith("/videoplayback/"))
        return false;
    return std::any_of(origins.cbegin(), origins.cend(),
                       [&](const QUrl &origin) { return authorized(origin, target, false); });
}

QUrl mediaUrl(const QUrl &instance, const QString &raw, bool playlist, const QList<QUrl> &companions = {}) {
    if (raw.isEmpty() || raw.startsWith("//") || raw.contains('\\'))
        return {};
    QUrl url(raw, QUrl::StrictMode);
    if (!url.isValid() || url.hasFragment() || url.authority().contains('@') || url.path().isEmpty() ||
        unsafePath(url.path(QUrl::FullyDecoded)))
        return {};
    if (url.isRelative()) {
        auto base = instance;
        if (!raw.startsWith('/'))
            base.setPath(base.path() + '/');
        url = base.resolved(url);
    } else if (!playlist && (url.host().endsWith(".googlevideo.com") || url.host() == "googlevideo.com")) {
        if (url.path() != "/videoplayback" || !((url.scheme() == "https" && url.port(443) == 443) ||
                                                (url.scheme() == "http" && url.port(80) == 80)))
            return {};
        QUrlQuery query(url);
        query.removeAllQueryItems("host");
        query.addQueryItem("host", url.host());
        url = instance;
        url.setPath(instance.path() + "/videoplayback");
        url.setQuery(query);
    }
    if (!playlist && companionMedia(companions, url))
        return url;
    const auto part = playlist ? hls::Part::Root : hls::Part::None;
    return authorized(instance, url, false, part) ? url : QUrl{};
}

QUrl episodeMedia(const QUrl &target, const QNetworkAccessManager &manager) {
    const QUrl url = publisherUrl(target);
    if (url.isEmpty() ||
        (url.host().endsWith(".onion") && manager.proxy().type() != QNetworkProxy::Socks5Proxy))
        return {};
    static const QRegularExpression playlist(QStringLiteral(R"(\.(m3u8?|mpd|pls)$)"),
                                             QRegularExpression::CaseInsensitiveOption);
    return playlist.match(url.path()).hasMatch() ? QUrl{} : url;
}

QJsonObject castTrack(const QJsonObject &format) {
    static const QRegularExpression mime(
        R"mime(\A(?:video|audio)/[a-zA-Z0-9.+-]+(?:;[ ]*codecs="[a-zA-Z0-9., _-]+")?\z)mime");
    static const QRegularExpression dimensions(R"(\A[0-9]{1,6}x[0-9]{1,6}\z)");
    static const QRegularExpression range(R"(\A[0-9]{1,18}-[0-9]{1,18}\z)");
    static const QRegularExpression numeric(R"(\A[0-9]{1,10}\z)");
    QJsonObject result;
    const auto type = format.value(u"type").toString().trimmed();
    if (mime.match(type).hasMatch())
        result.insert("type", type);
    const auto size = format.value(u"size").toString();
    if (!size.isEmpty() && dimensions.match(size).hasMatch())
        result.insert("size", size);
    for (const auto *key : {"init", "index"}) {
        const auto text = format.value(QLatin1String(key)).toString();
        if (!text.isEmpty() && range.match(text).hasMatch())
            result.insert(key, text);
    }
    for (const auto *key : {"itag", "bitrate", "fps"}) {
        const auto field = format.value(QLatin1String(key));
        if ((field.isDouble() && field.toInteger(-1) >= 0) ||
            (field.isString() && numeric.match(field.toString()).hasMatch()))
            result.insert(key, field);
    }
    return result;
}

struct Candidate {
    Stream stream;
    int height;
    int bitrate;
    bool defaultAudio;
    QJsonObject format;
};

QList<Candidate> availableStreams(const QJsonObject &metadata, const QUrl &instance, bool audioOnly,
                                  const QList<QUrl> &companions, bool &blockedOrigin) {
    QList<Candidate> result;
    QSet<QUrl> seen;
    for (bool adaptive : {false, true}) {
        const auto formats = metadata.value(adaptive ? u"adaptiveFormats" : u"formatStreams").toArray();
        for (const auto value : formats) {
            const auto format = value.toObject();
            if (!adaptive && (positiveNumber(format.value(u"itag")) == 22 ||
                              format.value(u"quality").toString().compare("hd720", Qt::CaseInsensitive) == 0))
                continue;
            const auto mime = format.value(u"type").toString().section(';', 0, 0).trimmed().toLower();
            static const QSet<QString> supported = {"video/mp4",  "video/webm", "audio/mp4", "audio/webm",
                                                    "audio/mpeg", "audio/ogg",  "audio/aac", "audio/opus",
                                                    "audio/flac", "audio/x-m4a"};
            if (!supported.contains(mime))
                continue;
            const QString raw = format.value(u"url").toString().trimmed();
            const QUrl url = mediaUrl(instance, raw, false, companions);
            if (url.isEmpty()) {
                const QUrl candidate(raw, QUrl::StrictMode);
                if (candidate.isValid() &&
                    ((!candidate.isRelative() && !sameOrigin(instance, candidate)) || raw.startsWith("//") ||
                     unsafePath(candidate.path(QUrl::FullyDecoded))))
                    blockedOrigin = true;
                continue;
            }
            if (seen.contains(url))
                continue;
            seen.insert(url);
            const bool audio = mime.startsWith("audio/");
            const bool videoOnly = adaptive && !audio;
            if (audioOnly && videoOnly)
                continue;
            const auto track = format.value(u"audioTrack").toObject();
            Stream stream;
            stream.url = url;
            stream.mime = mime;
            stream.audioOnly = audio;
            stream.videoOnly = videoOnly;
            const auto length = format.value(u"clen");
            stream.size =
                std::max<qint64>(0, length.isString() ? length.toString().toLongLong() : length.toInteger());
            const int height = videoHeight(format);
            const int bitrate = positiveNumber(format.value(u"bitrate"));
            stream.language = track.value(u"id").toString().section('.', 0, 0);
            if (stream.audioOnly) {
                stream.label = track.value(u"displayName").toString();
                if (bitrate > 0) {
                    if (!stream.label.isEmpty())
                        stream.label += " · ";
                    stream.label += QStringLiteral("%1 kb/s").arg(bitrate / 1000);
                }
            } else {
                stream.label = format.value(u"qualityLabel").toString();
                if (stream.label.isEmpty() && height > 0)
                    stream.label = QStringLiteral("%1p").arg(height);
            }
            if (stream.label.isEmpty())
                stream.label = mime.section('/', 1).toUpper();
            result.append({stream, height, bitrate, track.value(u"audioIsDefault").toBool(), format});
        }
    }
    std::stable_sort(result.begin(), result.end(), [audioOnly](const Candidate &a, const Candidate &b) {
        if (a.stream.audioOnly != b.stream.audioOnly)
            return !a.stream.audioOnly;
        if (a.defaultAudio != b.defaultAudio)
            return a.defaultAudio;
        if (a.height != b.height)
            return audioOnly ? a.height < b.height : a.height > b.height;
        if (a.stream.videoOnly != b.stream.videoOnly)
            return !a.stream.videoOnly;
        return a.bitrate > b.bitrate;
    });
    return result;
}

QUrl requiredPlaybackHost(const QJsonObject &metadata, const QUrl &base, bool audioOnly,
                          const QList<QUrl> &approved) {
    const auto suggested = suggestedCompanions(base);
    if (suggested.isEmpty())
        return {};
    bool blocked = false;
    const auto candidates = availableStreams(metadata, base, audioOnly, approved + suggested, blocked);
    for (const auto &origin : suggested) {
        if (approved.contains(origin))
            continue;
        bool audio = false;
        bool video = false;
        for (const auto &candidate : candidates) {
            const auto &stream = candidate.stream;
            if (!sameOrigin(origin, stream.url) && !sameOrigin(base, stream.url) &&
                !companionMedia(approved, stream.url))
                continue;
            audio |= !stream.videoOnly;
            video |= !stream.audioOnly;
            if (audio && (audioOnly || video))
                return origin;
        }
    }
    return {};
}

bool sameSoundtrack(const Candidate &a, const Candidate &b) {
    if (a.defaultAudio != b.defaultAudio)
        return false;
    const auto track = a.format.value("audioTrack").toObject();
    const auto alternate = b.format.value("audioTrack").toObject();
    const auto id = track.value("id").toString();
    return id.isEmpty() ? alternate == track : alternate.value("id").toString() == id;
}

bool sameVideoSoundtrack(const Candidate &a, const Candidate &b) {
    return sameSoundtrack(a, b) || (a.defaultAudio && b.format.value("audioTrack").toObject().isEmpty()) ||
           (b.defaultAudio && a.format.value("audioTrack").toObject().isEmpty());
}

bool closerQuality(int candidate, int current, qint64 limit) {
    if (candidate <= 0 || (limit <= 0 && limit != PlaybackQuality::dataSaver))
        return false;
    if (current <= 0)
        return true;
    if (current > limit)
        return candidate < current;
    return candidate <= limit && candidate > current;
}

void preferDownloadAudio(QList<Candidate> &streams) {
    const auto video =
        std::find_if(streams.cbegin(), streams.cend(), [](const Candidate &c) { return c.stream.videoOnly; });
    if (video == streams.cend())
        return;
    const auto mime = video->stream.mime == "video/webm" ? "audio/webm" : "audio/mp4";
    const auto audio =
        std::find_if(streams.begin(), streams.end(), [](const Candidate &c) { return c.stream.audioOnly; });
    if (audio == streams.end())
        return;
    const auto match = std::find_if(audio, streams.end(), [&](const Candidate &candidate) {
        return candidate.stream.mime == mime && sameSoundtrack(*audio, candidate);
    });
    if (match != streams.end() && match != audio)
        std::rotate(audio, match, match + 1);
}

QList<Stream> captions(const QJsonObject &metadata, const QUrl &instance, const QString &id) {
    QList<Stream> result;
    QSet<QString> seen;
    const auto tracks = metadata.value("captions").toArray();
    for (const auto value : tracks) {
        const auto track = value.toObject();
        Stream stream;
        stream.label = track.value("label").toString().trimmed();
        if (stream.label.isEmpty() || seen.contains(stream.label))
            continue;
        seen.insert(stream.label);
        stream.language = track.value("languageCode").toString(track.value("language_code").toString());
        stream.mime = "text/vtt";
        stream.url = instance.adjusted(QUrl::StripTrailingSlash);
        stream.url.setPath(stream.url.path() + "/api/v1/captions/" + id);
        stream.url.setQuery("label=" + QString::fromLatin1(QUrl::toPercentEncoding(stream.label)));
        result.append(stream);
    }
    return result;
}

bool strongEtag(const QByteArray &tag) {
    return tag.size() >= 2 && tag.front() == '"' && tag.back() == '"' &&
           std::all_of(tag.cbegin() + 1, tag.cend() - 1,
                       [](unsigned char ch) { return ch >= 0x21 && ch != '"' && ch != 0x7f; });
}

enum class Role { Combined, Video, Audio };

struct Resource {
    QUrl target;
    bool caption = false;
    hls::Part part = hls::Part::None;
    Role role = Role::Combined;
    quint64 request = 0;
    qint64 size = 0;
};

struct Attempt {
    quint64 sequence = 0;
    bool interrupted = false;
};

using PlaylistLinks = QHash<QPair<QUrl, int>, QByteArray>;
struct PlaylistWindow {
    PlaylistLinks current;
    PlaylistLinks previous;
};

QByteArray privatePath(const QByteArray &suffix) {
    return "/" + QUuid::createUuid().toByteArray(QUuid::WithoutBraces) + suffix;
}

enum class Scope { Instance, Publisher };

struct Route {
    Scope scope = Scope::Instance;
    QList<QUrl> companions;
    QUrl base;
    QByteArray authority;
    Headers headers;
    QPointer<QNetworkAccessManager> manager;
    QPointer<StreamAudio> observer;
    std::weak_ptr<void> lease;
    bool suggestHosts = false;
    QUrl requestedHost;
    QHash<QByteArray, Resource> resources;
    QHash<QByteArray, PlaylistWindow> windows;
    bool refused = false;
    quint64 sequence = 0;
    Attempt video;
    Attempt audio;
    Attempt videoPlaylist;
    Attempt audioPlaylist;

    void refuse() {
        refused = true;
        if (observer)
            observer->retire(lease);
    }

    quint64 begin(Resource &resource) {
        if (resource.caption)
            return 0;
        resource.request = ++sequence;
        const Attempt latest{sequence};
        if (hls::playlist(resource.part)) {
            auto &playlist = resource.part == hls::Part::AudioVariant ? audioPlaylist : videoPlaylist;
            playlist = latest;
        } else {
            if (resource.part == hls::Part::None) {
                videoPlaylist = {};
                audioPlaylist = {};
            }
            if (resource.role == Role::Audio) {
                audio = latest;
            } else {
                video = latest;
                if (resource.role == Role::Combined) {
                    audio = {};
                    audioPlaylist = {};
                }
            }
        }
        return sequence;
    }

    void retire(const QByteArray &path) {
        resources.remove(path);
        const auto window = windows.take(path);
        for (const auto &child : window.current)
            resources.remove(child);
        for (const auto &child : window.previous)
            resources.remove(child);
    }

    QByteArray rewritePlaylist(const QByteArray &path, hls::Part part, const QUrl &baseUrl,
                               const QByteArray &body) {
        const auto window = windows.value(path);
        PlaylistLinks next;
        QHash<QByteArray, Resource> additions;
        auto rewrite = [&](const QByteArray &raw, hls::Part type) -> QByteArray {
            if (raw.isEmpty() || raw.startsWith("//") || raw.contains('\\'))
                return {};
            const auto reference = QUrl::fromEncoded(raw, QUrl::StrictMode);
            if (!reference.isValid() || reference.path().isEmpty() ||
                unsafePath(reference.path(QUrl::FullyDecoded)))
                return {};
            const auto target = baseUrl.resolved(reference);
            if (!authorized(base, target, false, type))
                return {};
            const auto key = qMakePair(target, int(type));
            auto name = next.value(key);
            if (name.isEmpty())
                name = window.current.value(key);
            if (name.isEmpty())
                name = window.previous.value(key);
            if (name.isEmpty()) {
                if (resources.size() + additions.size() >= maximumMediaLinks)
                    return {};
                QByteArray suffix;
                if (hls::playlist(type))
                    suffix = ".m3u8";
                else if (type == hls::Part::Initialization)
                    suffix = ".mp4";
                else if (type == hls::Part::Fragment)
                    suffix = ".m4s";
                else
                    suffix = target.path().endsWith(".aac", Qt::CaseInsensitive) ? ".aac" : ".ts";
                name = privatePath(suffix);
                Role role = Role::Combined;
                if (part == hls::Part::AudioVariant || type == hls::Part::AudioVariant)
                    role = Role::Audio;
                else if (part == hls::Part::VideoVariant || type == hls::Part::VideoVariant)
                    role = Role::Video;
                additions.insert(name, {target, false, type, role});
            }
            next.insert(key, name);
            return "http://" + authority + name;
        };

        const auto output = hls::rewrite(body, part, rewrite);
        if (output.isEmpty())
            return {};
        for (auto it = window.previous.cbegin(); it != window.previous.cend(); ++it) {
            if (!next.contains(it.key()) && !window.current.contains(it.key()))
                retire(it.value());
        }
        windows.insert(path, {std::move(next), window.current});
        resources.insert(additions);
        return output;
    }
};

constexpr int requestTimeoutMs = 15000;
constexpr qint64 maximumRequestBytes = 16 * 1024;
// One bounded read window in each direction. A paused player applies pressure
// to the network reply instead of accumulating the whole video in memory.
constexpr qint64 windowBytes = 256 * 1024;

qsizetype wholeMediaSize(const QNetworkReply &reply, int status) {
    const auto length = reply.rawHeader("Content-Length");
    const auto range = reply.rawHeader("Content-Range");
    const auto total = status == 200 ? length : range.mid(range.lastIndexOf('/') + 1);
    const int size = total.toInt();
    if (size <= 0 || size > StreamAudio::limit || total != QByteArray::number(size))
        return 0;
    if (reply.hasRawHeader("Content-Length") && (length != total || reply.hasRawHeader("Transfer-Encoding")))
        return 0;
    if (status == 200)
        return reply.hasRawHeader("Content-Range") ? 0 : size;
    return range == "bytes 0-" + QByteArray::number(size - 1) + '/' + total ? size : 0;
}

class Transfer final : public QObject {
  public:
    Transfer(QTcpSocket *socket, Route &route) : QObject(socket), socket(socket), route(route) {
        socket->setReadBufferSize(maximumRequestBytes + 1);
        timeout.setSingleShot(true);
        timeout.setTimerType(Qt::PreciseTimer);
        connect(&timeout, &QTimer::timeout, this, [this] { fail(504); });
        timeout.start(requestTimeoutMs);
        connect(socket, &QTcpSocket::disconnected, this, [this] {
            cancel();
            this->socket->deleteLater();
        });
        connect(socket, &QTcpSocket::readyRead, this, &Transfer::readRequest);
        connect(socket, &QTcpSocket::bytesWritten, this, &Transfer::pump);
        if (socket->bytesAvailable())
            readRequest();
    }

    ~Transfer() override { cancel(); }

  private:
    void cancel() {
        if (audioRequest && route.observer)
            route.observer->cancel(std::exchange(audioRequest, 0));
        timeout.stop();
        releaseReply();
    }

    void releaseReply() {
        if (!reply)
            return;
        auto *request = reply.data();
        reply = nullptr;
        request->disconnect(this);
        if (!request->isFinished())
            request->abort();
        request->deleteLater();
    }

    void interrupted() {
        if (!sequence || route.resources.value(path).request != sequence)
            return;
        for (auto *current : {&route.video, &route.audio, &route.videoPlaylist, &route.audioPlaylist}) {
            if (current->sequence == sequence)
                current->interrupted = true;
        }
    }

    void refuse() {
        if (caption)
            route.retire(path);
        else
            route.refuse();
    }

    void fail(int status) {
        if (status == 504)
            interrupted();
        cancel();
        if (sent) {
            socket->abort();
            return;
        }
        sent = true;
        socket->write("HTTP/1.1 " + QByteArray::number(status) +
                      " Error\r\nCache-Control: no-store\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        socket->disconnectFromHost();
    }

    void readRequest() {
        if (reply || sent || socket->bytesAvailable() > maximumRequestBytes)
            return fail(400);
        if (!socket->peek(socket->bytesAvailable()).contains("\r\n\r\n"))
            return;
        const auto lines = socket->readAll().split('\n');
        const auto first = lines.first().trimmed().split(' ');
        if (first.size() != 3 || (first[0] != "GET" && first[0] != "HEAD") ||
            (first[2] != "HTTP/1.1" && first[2] != "HTTP/1.0"))
            return fail(400);
        bool host = false;
        for (qsizetype i = 1; i < lines.size(); ++i) {
            const auto &line = lines[i];
            if (line == "\r")
                break;
            const auto colon = line.indexOf(':');
            if (colon < 1)
                return fail(400);
            const auto name = line.left(colon).trimmed().toLower();
            const auto value = line.mid(colon + 1).trimmed();
            if (name == "host") {
                if (host || value != route.authority)
                    return fail(404);
                host = true;
            } else if (name == "range") {
                static const QRegularExpression singleRange(
                    QStringLiteral(R"(^bytes=(?:[0-9]+-[0-9]*|-[0-9]+)$)"));
                if (!range.isEmpty() || !singleRange.match(QString::fromLatin1(value)).hasMatch())
                    return fail(400);
                range = value;
            } else if (name == "if-range") {
                if (!ifRange.isEmpty() || !strongEtag(value))
                    return fail(400);
                ifRange = value;
            } else if (name == "origin" || name == "transfer-encoding" || name == "sec-fetch-site") {
                return fail(403);
            }
        }
        if (!ifRange.isEmpty() && range.isEmpty())
            return fail(400);
        path = first[1];
        const auto resource = route.resources.find(path);
        if (!host || resource == route.resources.end() || route.refused)
            return fail(404);
        head = first[0] == "HEAD";
        caption = resource->caption;
        part = resource->part;
        if (hls::playlist(part)) {
            range.clear();
            ifRange.clear();
        }
        if (!head) {
            sequence = route.begin(*resource);
            if (route.observer && !caption && part == hls::Part::None && resource->role != Role::Video &&
                resource->size <= StreamAudio::limit)
                audioRequest = route.observer->begin(route.lease, route.authority, path);
        }
        fetch(resource->target);
    }

    void fetch(const QUrl &candidate) {
        if (!route.manager || route.refused || visited.size() >= 6)
            return fail(502);
        const bool publisher = route.scope == Scope::Publisher;
        const QUrl target = publisher ? episodeMedia(candidate, *route.manager) : candidate;
        const bool companion =
            !caption && part == hls::Part::None && companionMedia(route.companions, target);
        if (target.isEmpty() ||
            (!publisher && !companion && !authorized(route.base, target, caption, part)) ||
            (!companionOrigin.isEmpty() && (!companion || !sameOrigin(companionOrigin, target)))) {
            if (route.suggestHosts && !caption && part == hls::Part::None && !visited.isEmpty() &&
                companionOrigin.isEmpty() && !companion &&
                companionMedia(suggestedCompanions(route.base), target))
                route.requestedHost = QUrl("https://" + target.host());
            refuse();
            return fail(502);
        }
        if (visited.contains(target))
            return fail(502);
        visited.insert(target);
        QNetworkRequest request(target);
        if (hls::playlist(part) && target.path().contains("/api/manifest/hls_")) {
            QUrl local = target;
            QUrlQuery query(target);
            query.removeAllQueryItems("local");
            query.addQueryItem("local", "true");
            local.setQuery(query);
            request.setUrl(local);
        }
        request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
        request.setAttribute(QNetworkRequest::AutoDeleteReplyOnFinishAttribute, false);
        request.setAttribute(QNetworkRequest::CacheLoadControlAttribute, QNetworkRequest::AlwaysNetwork);
        request.setAttribute(QNetworkRequest::CacheSaveControlAttribute, false);
        request.setAttribute(QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::Manual);
        request.setAttribute(QNetworkRequest::CookieSaveControlAttribute, QNetworkRequest::Manual);
        request.setAttribute(QNetworkRequest::AuthenticationReuseAttribute, QNetworkRequest::Manual);
        if (companion) {
            companionOrigin = target;
        } else {
            request.setHeader(QNetworkRequest::UserAgentHeader,
                              publisher ? "Videre-Podcasts" : "Videre/" VIDERE_VERSION);
            for (auto i = route.headers.cbegin(); i != route.headers.cend(); ++i)
                request.setRawHeader(i.key(), i.value());
        }
        request.setRawHeader("Accept-Encoding", "identity");
        if (!range.isEmpty())
            request.setRawHeader("Range", range);
        if (!ifRange.isEmpty())
            request.setRawHeader("If-Range", ifRange);
        reply = head ? route.manager->head(request) : route.manager->get(request);
        reply->setReadBufferSize(windowBytes);
        connect(reply, &QNetworkReply::metaDataChanged, this, &Transfer::pump);
        connect(reply, &QNetworkReply::readyRead, this, &Transfer::pump);
        connect(reply, &QNetworkReply::finished, this, &Transfer::pump);
    }

    bool sendHeaders() {
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        if (!status && !reply->isFinished())
            return false;
        if (status == 429 || reply->hasRawHeader("Retry-After"))
            route.refuse();
        if (status == 401 || status == 403 || status == 407 || status == 451 ||
            reply->hasRawHeader("WWW-Authenticate") || reply->hasRawHeader("Proxy-Authenticate")) {
            refuse();
            fail(status >= 400 && status <= 599 ? status : 502);
            return false;
        }
        if (!route.refused &&
            (status == 301 || status == 302 || status == 303 || status == 307 || status == 308)) {
            const QUrl location = QUrl::fromEncoded(reply->rawHeader("Location"), QUrl::StrictMode);
            const QUrl next = reply->url().resolved(location);
            const bool downgrade = reply->url().scheme() == "https" && next.scheme() != "https";
            releaseReply();
            if (!location.isValid() || location.isEmpty() || downgrade ||
                (route.scope == Scope::Instance && unsafePath(location.path(QUrl::FullyDecoded)))) {
                refuse();
                fail(502);
            } else {
                fetch(next);
            }
            return false;
        }
        if (route.refused || (status != 200 && status != 206)) {
            if (status == 502 || status == 503 || status == 504 ||
                reply->error() == QNetworkReply::RemoteHostClosedError ||
                reply->error() == QNetworkReply::TimeoutError ||
                reply->error() == QNetworkReply::ConnectionRefusedError ||
                reply->error() == QNetworkReply::HostNotFoundError ||
                reply->error() == QNetworkReply::TemporaryNetworkFailureError)
                interrupted();
            fail(status >= 400 && status <= 599 ? status : 502);
            return false;
        }
        const auto type = reply->rawHeader("Content-Type").split(';').first().trimmed().toLower();
        const auto encoding = reply->rawHeader("Content-Encoding").trimmed().toLower();
        static const QSet<QByteArray> mediaTypes = {"audio/aac",
                                                    "audio/mp4",
                                                    "audio/webm",
                                                    "audio/ogg",
                                                    "audio/mpeg",
                                                    "audio/x-m4a",
                                                    "audio/opus",
                                                    "audio/flac",
                                                    "audio/x-flac",
                                                    "video/mp4",
                                                    "video/webm",
                                                    "application/ogg",
                                                    "application/octet-stream"};
        if (hls::playlist(part)) {
            static const QSet<QByteArray> types{
                playlistMime,      "application/x-mpegurl",    "audio/mpegurl",
                "audio/x-mpegurl", "application/octet-stream", "text/plain"};
            if (status != 200 || !types.contains(type) || (!encoding.isEmpty() && encoding != "identity") ||
                reply->header(QNetworkRequest::ContentLengthHeader).toLongLong() >
                    hls::maximumPlaylistBytes) {
                fail(502);
                return false;
            }
            return true;
        }
        static const QSet<QByteArray> episodeTypes{
            "audio/aacp", "audio/mp3",   "audio/m4a",       "audio/m4b",          "audio/wav",
            "audio/wave", "audio/x-wav", "audio/x-aac",     "audio/3gpp",         "audio/3gpp2",
            "video/ogg",  "video/x-m4v", "video/quicktime", "video/x-matroska",   "video/mpeg",
            "video/3gpp", "video/3gpp2", "application/mp4", "binary/octet-stream"};
        const bool validType =
            caption ? type == "text/vtt" || type == "text/plain"
                    : mediaTypes.contains(type) ||
                          (route.scope == Scope::Publisher && episodeTypes.contains(type)) ||
                          (part != hls::Part::None && (type == "video/mp2t" || type == "video/iso.segment" ||
                                                       type == "audio/iso.segment"));
        if (!validType || (!encoding.isEmpty() && encoding != "identity")) {
            fail(502);
            return false;
        }
        if (!head && part != hls::Part::None) {
            if (reply->bytesAvailable() < 8 && !reply->isFinished())
                return false;
            const auto prefix = reply->peek(8);
            const bool transport =
                prefix.startsWith(char(0x47)) || prefix.startsWith("ID3") ||
                (prefix.size() >= 2 && uchar(prefix.at(0)) == 0xff && (uchar(prefix.at(1)) & 0xf0) == 0xf0);
            static const QSet<QByteArray> boxes{"ftyp", "styp", "moof", "sidx",
                                                "emsg", "mdat", "free", "prft"};
            if (!(part == hls::Part::Segment ? transport : boxes.contains(prefix.mid(4, 4)))) {
                route.refuse();
                fail(502);
                return false;
            }
        }
        QByteArray response = status == 206 ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n";
        response += "Connection: close\r\nCache-Control: no-store\r\nContent-Type: " + type + "\r\n";
        const auto etag = reply->rawHeader("ETag");
        if (strongEtag(etag))
            response += "ETag: " + etag + "\r\n";
        for (const auto *name : {"Content-Length", "Content-Range", "Accept-Ranges"}) {
            const auto value = reply->rawHeader(name);
            if (!value.isEmpty() && !value.contains('\r') && !value.contains('\n'))
                response += QByteArray(name) + ": " + value + "\r\n";
        }
        sent = true;
        socket->write(response + "\r\n");
        if (audioRequest) {
            audioSize = wholeMediaSize(*reply, status);
            const auto declared = route.resources.value(path).size;
            if (!audioSize || (declared && declared != audioSize))
                audioRequest = 0;
        }
        return true;
    }

    void servePlaylist() {
        if (playlistBytes.size() + reply->bytesAvailable() > hls::maximumPlaylistBytes)
            return fail(502);
        playlistBytes += reply->readAll();
        if (!reply->isFinished())
            return;
        if (reply->error() != QNetworkReply::NoError) {
            interrupted();
            return fail(502);
        }
        QByteArray output;
        if (!head) {
            if (route.resources.value(path).request != sequence)
                return fail(409);
            output = route.rewritePlaylist(path, part, reply->url(), playlistBytes);
            if (output.isEmpty()) {
                route.refuse();
                return fail(502);
            }
        }
        cancel();
        sent = true;
        QByteArray header = "HTTP/1.1 200 OK\r\nConnection: close\r\nCache-Control: "
                            "no-store\r\nContent-Type: application/vnd.apple.mpegurl\r\n";
        if (!head)
            header += "Content-Length: " + QByteArray::number(output.size()) + "\r\n";
        socket->write(header + "\r\n");
        if (!output.isEmpty())
            socket->write(output);
        socket->disconnectFromHost();
    }

    void pump() {
        if (!reply || (!sent && !sendHeaders()))
            return;
        if (hls::playlist(part))
            return servePlaylist();
        bool received = false;
        while (!head && reply->bytesAvailable() && socket->bytesToWrite() < windowBytes) {
            const auto bytes = reply->read(windowBytes - socket->bytesToWrite());
            if (bytes.isEmpty() || socket->write(bytes) != bytes.size())
                return fail(502);
            if (audioRequest && route.observer)
                route.observer->append(audioRequest, audioSize, bytes);
            received = true;
        }
        if (reply->isFinished() && (head || !reply->bytesAvailable())) {
            if (reply->error() != QNetworkReply::NoError) {
                if (reply->error() == QNetworkReply::RemoteHostClosedError ||
                    reply->error() == QNetworkReply::TimeoutError ||
                    reply->error() == QNetworkReply::TemporaryNetworkFailureError)
                    interrupted();
                return fail(502);
            }
            if (audioRequest && route.observer)
                route.observer->finish(std::exchange(audioRequest, 0), audioSize);
            cancel();
            socket->disconnectFromHost();
        } else if (socket->bytesToWrite() >= windowBytes) {
            timeout.stop();
        } else if (received || !timeout.isActive()) {
            timeout.start(requestTimeoutMs);
        }
    }

    QTcpSocket *socket;
    Route &route;
    QPointer<QNetworkReply> reply;
    QTimer timeout;
    QSet<QUrl> visited;
    QUrl companionOrigin;
    QByteArray path;
    QByteArray range;
    QByteArray ifRange;
    QByteArray playlistBytes;
    hls::Part part = hls::Part::None;
    quint64 sequence = 0;
    quint64 audioRequest = 0;
    qsizetype audioSize = 0;
    bool sent = false;
    bool head = false;
    bool caption = false;
};
}

class Streams::Lease final : public QObject {
  public:
    Lease(QNetworkAccessManager *manager, Scope scope, const QUrl &base = {}, const Headers &headers = {},
          const QList<QUrl> &companions = {}, bool suggestHosts = false) {
        route.scope = scope;
        if (scope == Scope::Instance) {
            route.base = base;
            route.headers = headers;
            route.companions = companions;
            route.suggestHosts = suggestHosts;
        }
        route.manager = manager;
        server.setProxy(QNetworkProxy::NoProxy);
        connect(manager, &QObject::destroyed, this, &Lease::stop);
        connect(&server, &QTcpServer::newConnection, this, [this] {
            while (auto *socket = server.nextPendingConnection()) {
                if (socket->peerAddress() != QHostAddress::LocalHost || route.refused) {
                    socket->abort();
                    socket->deleteLater();
                    continue;
                }
                new Transfer(socket, route);
            }
        });
    }

    ~Lease() override { stop(); }

    bool listen() {
        if (!server.listen(QHostAddress::LocalHost))
            return false;
        route.authority = "127.0.0.1:" + QByteArray::number(server.serverPort());
        return true;
    }

    void stop() {
        server.close();
        route.refuse();
        for (auto *socket : server.findChildren<QTcpSocket *>())
            socket->abort();
        route.headers.clear();
        route.resources.clear();
        route.windows.clear();
        route.requestedHost.clear();
    }

    void observeAudio(StreamAudio *observer, const std::weak_ptr<void> &lease) {
        route.observer = observer;
        route.lease = lease;
    }

    QUrl takeRequestedHost() { return std::exchange(route.requestedHost, {}); }

    bool retryable() const {
        return !route.refused && (route.video.interrupted || route.audio.interrupted ||
                                  route.videoPlaylist.interrupted || route.audioPlaylist.interrupted);
    }

    QUrl publish(const Stream &stream, bool audioOnly = false) {
        const bool caption = stream.mime == "text/vtt";
        const bool playlist = stream.mime == playlistMime;
        const auto path = privatePath(caption ? ".vtt" : playlist ? ".m3u8" : "");
        const auto role = stream.videoOnly                ? Role::Video
                          : stream.audioOnly || audioOnly ? Role::Audio
                                                          : Role::Combined;
        route.resources.insert(
            path, {stream.url, caption, playlist ? hls::Part::Root : hls::Part::None, role, 0, stream.size});
        return QUrl::fromEncoded("http://" + route.authority + path);
    }

  private:
    Route route;
    QTcpServer server;
};

Streams::~Streams() { invalidate(); }

void Streams::setAudioObserver(StreamAudio *observer) {
    audioObserver = observer;
}

QString Streams::takePlaybackError(const Source &source, QUrl *requestedHost) {
    if (requestedHost)
        requestedHost->clear();
    if (!source.lease)
        return {};
    for (const auto &ref : std::as_const(leases)) {
        if (const auto lease = ref.lock(); lease == source.lease) {
            const auto host = lease->takeRequestedHost();
            if (host.isEmpty())
                return {};
            if (requestedHost)
                *requestedHost = host;
            return tr("Playback needs %1. If you trust this host, allow it under "
                      "Instances and accounts → Media hosts…").arg(host.host());
        }
    }
    return {};
}

void Streams::invalidate() {
    for (const auto &ref : std::as_const(leases)) {
        if (const auto lease = ref.lock())
            lease->stop();
    }
    leases.clear();
}

std::shared_ptr<Streams::Lease> Streams::start(std::unique_ptr<Lease> pending, Source &result) {
    if (!pending->listen()) {
        result.formats.clear();
        result.error = tr("Could not open a private media route.");
        return {};
    }
    auto lease = std::shared_ptr<Lease>(pending.release(), [](Lease *lease) {
        if (lease->thread() == QThread::currentThread())
            lease->stop();
        lease->deleteLater();
    });
    leases.removeIf([](const auto &lease) { return lease.expired(); });
    leases.append(lease);
    result.lease = lease;
    result.retryable = [ref = std::weak_ptr<Lease>(lease)] {
        const auto active = ref.lock();
        return active && active->retryable();
    };
    return lease;
}

Source Streams::episode(const MediaItem &item, QNetworkAccessManager *manager) {
    Source result;
    result.item = item;
    result.item.url.clear();
    result.extra.insert("noRetry", true);
    Stream media;
    if (manager && item.kind == Kind::Episode && !item.id.isEmpty())
        media.url = episodeMedia(item.url, *manager);
    if (media.url.isEmpty()) {
        result.error = tr("The episode address is unavailable or blocked.");
        return result;
    }
    if (const auto lease = start(std::make_unique<Lease>(manager, Scope::Publisher), result))
        result.url = lease->publish(media);
    return result;
}

Source Streams::resolve(const QJsonObject &metadata, const MediaItem &item, const Instance &instance,
                        QNetworkAccessManager *manager, const Headers &headers, bool audioOnly, bool download,
                        PlaybackQuality quality) {
    Source result;
    result.item = item;
    result.instanceId = instance.id;
    result.item.instanceId = instance.id;
    const QUrl base = normalizedInstance(instance.url.toString(QUrl::FullyEncoded));
    static const QRegularExpression videoId(QStringLiteral("^[A-Za-z0-9_-]{11}$"));
    if (!manager || base.isEmpty() || !instance.url.isValid() || instance.url.isRelative() ||
        item.id.size() != 11 || !videoId.match(item.id).hasMatch() ||
        metadata.value("videoId").toString() != item.id) {
        result.error = tr("The instance returned an invalid playback source.");
        return result;
    }
    if (download && (item.live || metadata.value("liveNow").toBool())) {
        result.error = tr("Live recordings cannot be downloaded.");
        return result;
    }
    auto linkCount =
        metadata.value("formatStreams").toArray().size() + metadata.value("adaptiveFormats").toArray().size();
    if (!download) {
        linkCount += metadata.value("captions").toArray().size();
        if (!metadata.value("hlsUrl").toString().isEmpty())
            ++linkCount;
    }
    if (linkCount > maximumMediaLinks) {
        result.error = tr("This instance returned too many media tracks.");
        return result;
    }
    bool blockedOrigin = false;
    const auto companions = download ? QList<QUrl>{} : approvedCompanions(instance);
    auto available = availableStreams(metadata, base, audioOnly, companions, blockedOrigin);
    if (download && !audioOnly)
        preferDownloadAudio(available);
    const auto audio = std::find_if(available.cbegin(), available.cend(),
                                    [](const Candidate &c) { return c.stream.audioOnly; });
    QJsonArray tracks;
    const bool standaloneAudio = download && audioOnly && item.kind == Kind::Video;
    if (download) {
        const int requested = quality.downloadAudioKbps;
        quality = {};
        if (audioOnly && (requested == 64 || requested == 128))
            quality.audioKbps = requested;
    }
    const qint64 audioLimit = quality.audioKbps > 0 ? qint64(quality.audioKbps) * 1000 : quality.audioKbps;
    qsizetype picture = 0, soundtrack = -1;
    int height = 0, bitrate = 0;
    const Candidate *primarySoundtrack = nullptr;
    for (const auto &c : available) {
        if (standaloneAudio && !c.stream.audioOnly)
            continue;
        if (c.stream.videoOnly && audio == available.cend())
            continue;
        if (c.stream.audioOnly) {
            if (soundtrack < 0 ||
                (closerQuality(c.bitrate, bitrate, audioLimit) && sameSoundtrack(*audio, c))) {
                soundtrack = result.formats.size();
                bitrate = c.bitrate;
            }
        } else if (!audioOnly && quality.videoHeight != 0) {
            const auto &track = c.stream.videoOnly ? *audio : c;
            if (!primarySoundtrack)
                primarySoundtrack = &track;
            if (closerQuality(c.height, height, quality.videoHeight) &&
                sameVideoSoundtrack(*primarySoundtrack, track)) {
                picture = result.formats.size();
                height = c.height;
            }
        }
        result.formats.append(c.stream);
        if (!download)
            tracks.append(castTrack(c.format));
    }
    if (!download && (metadata.value("liveNow").toBool() || result.formats.isEmpty() ||
                      (!audioOnly && result.formats.first().audioOnly))) {
        const auto raw = metadata.value("hlsUrl").toString().trimmed();
        const auto url = mediaUrl(base, raw, true);
        if (!url.isEmpty()) {
            Stream live;
            live.url = url;
            live.label = tr("Auto");
            live.mime = playlistMime;
            result.formats.prepend(live);
            tracks.prepend(QJsonObject{});
            result.extra.insert("leasedHls", true);
        } else if (!raw.isEmpty() && !QUrl(raw).isRelative() && !sameOrigin(base, QUrl(raw))) {
            blockedOrigin = true;
        }
    }
    if (result.formats.isEmpty() || (!audioOnly && result.formats.first().audioOnly)) {
        result.formats.clear();
        if (blockedOrigin) {
            result.extra.insert("blockedOrigin", true);
            result.error = tr("The media source is outside the selected instance.");
            if (!download && item.isPublic && (item.kind == Kind::Video || item.kind == Kind::Song) &&
                !restrictedPlaybackOrigin(item) && !restrictedPlaybackOrigin(metadata) &&
                !instance.id.trimmed().isEmpty() && headers.isEmpty()) {
                const auto host = requiredPlaybackHost(metadata, base, audioOnly, companions);
                if (!host.isEmpty())
                    result.extra.insert("requestedPlaybackHost", host.toString());
            }
        } else {
            result.extra.insert("unsupported", true);
            result.error = tr("This instance returned no supported media.");
        }
        return result;
    }

    const bool suggestHosts = !download && !instance.id.trimmed().isEmpty();
    const auto lease = start(
        std::make_unique<Lease>(manager, Scope::Instance, base, headers, companions, suggestHosts), result);
    if (!lease)
        return result;
    if (audioObserver && !download && !item.live &&
        (!metadata.contains("liveNow") || !metadata.value("liveNow").toBool(true)) &&
        !result.extra.value("leasedHls").toBool() && headers.isEmpty() && item.isPublic &&
        (item.kind == Kind::Video || item.kind == Kind::Song) &&
        !restrictedPlaybackOrigin(item) && !restrictedPlaybackOrigin(metadata))
        lease->observeAudio(audioObserver, result.lease);
    if (!download) {
        result.extra.insert("castTracks", tracks);
        result.subtitles = captions(metadata, base, item.id);
        for (auto &subtitle : result.subtitles)
            subtitle.url = lease->publish(subtitle);
    }
    for (auto &stream : result.formats)
        stream.url = lease->publish(stream, audioOnly);
    if (result.extra.value("leasedHls").toBool()) {
        result.url = result.formats.first().url;
    } else if (audioOnly && soundtrack >= 0) {
        result.url = result.formats.at(soundtrack).url;
    } else {
        const auto &video = result.formats.at(picture);
        result.url = video.url;
        if (video.videoOnly)
            result.audioUrl = result.formats.at(soundtrack).url;
    }
    return result;
}

}
