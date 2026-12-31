#include "platform/launch_request.h"

#include <QDir>
#include <QFileInfo>
#include <QRegularExpression>
#include <QSet>
#include <QUrlQuery>
#include <optional>

namespace videre {
namespace {
using Action = LaunchRequest::Kind;

std::optional<Action> shortcut(const QString &arg) {
    if (arg == "--music-home")
        return Action::MusicHome;
    if (arg == "--music-search")
        return Action::MusicSearch;
    if (arg == "--music-library")
        return Action::MusicLibrary;
    if (arg == "--shuffle-local-music")
        return Action::ShuffleLocal;
    return {};
}

bool invalidText(const QString &text) {
    static const QRegularExpression invalid(R"([\x00-\x1f\x7f\\])");
    return invalid.match(text).hasMatch();
}

std::optional<LaunchRequest> localFile(const QUrl &url) {
    if (!url.authority().isEmpty() || url.hasQuery() || url.hasFragment() ||
        url.path(QUrl::FullyEncoded).contains("%2F", Qt::CaseInsensitive))
        return {};
    const auto path = url.toLocalFile();
    if (!path.startsWith('/') || path.startsWith("//") || invalidText(path))
        return {};

    const QFileInfo file(path);
    if (!file.isFile() || !file.isReadable())
        return {};
    static const QSet<QString> audio = {"aac", "aif", "aiff", "alac", "ape", "flac", "m4a", "m4b",
                                        "mp3", "oga", "ogg",  "opus", "wav", "wma",  "wv"};
    static const QSet<QString> video = {"avi",  "flv", "m4v", "mkv",  "mov", "mp4",
                                        "mpeg", "mpg", "ogv", "webm", "wmv"};
    const auto resolved = file.canonicalFilePath();
    if (resolved.isEmpty() || invalidText(resolved))
        return {};
    const auto extension = QFileInfo(resolved).suffix().toLower();
    const bool isAudio = audio.contains(extension);
    if (!isAudio && !video.contains(extension))
        return {};
    return LaunchRequest{Action::LocalFile, resolved, -1, isAudio};
}

int effectivePort(const QUrl &url) {
    return url.port(url.scheme() == "https" ? 443 : 80);
}

qint64 position(const QUrl &url) {
    static const QRegularExpression valid(R"(^(?:[0-9]{1,9}|(?:[0-9]{1,6}[hms]){1,3})$)");
    static const QRegularExpression part(R"(([0-9]+)([hms]))");
    const QUrlQuery query(url);
    const QUrlQuery fragment(url.fragment());
    for (const QString &text : {query.queryItemValue("t"), query.queryItemValue("start"),
                                query.queryItemValue("time_continue"), fragment.queryItemValue("t")}) {
        if (!valid.match(text).hasMatch())
            continue;
        if (text.back().isDigit())
            return text.toLongLong();
        qint64 total = 0;
        auto parts = part.globalMatch(text);
        while (parts.hasNext()) {
            const auto match = parts.next();
            const auto unit = match.captured(2);
            total += match.captured(1).toLongLong() * (unit == "h" ? 3600 : unit == "m" ? 60 : 1);
        }
        return total;
    }
    return -1;
}

std::optional<LaunchRequest> content(const QUrl &url, QString path, bool shortHost, bool music,
                                     int depth = 0) {
    if (path.endsWith('/'))
        path.chop(1);
    const QUrlQuery query(url);
    if (!shortHost && path == "/attribution_link" && depth < 2) {
        const auto wrapped = query.queryItemValue("u", QUrl::FullyDecoded);
        if (wrapped.size() > 4096 || invalidText(wrapped) || !wrapped.startsWith('/') ||
            wrapped.startsWith("//"))
            return {};
        const QUrl target(wrapped, QUrl::StrictMode);
        if (!target.isValid() || !target.isRelative() || !target.authority().isEmpty())
            return {};
        return content(target, target.path(QUrl::FullyEncoded), false, music, depth + 1);
    }

    if (!shortHost) {
        static const QRegularExpression channel(
            R"(^/(channel|browse)/(UC[\w-]{22})(?:/(?:videos|shorts|streams|playlists|releases|featured|about))?$)");
        const auto match = channel.match(path);
        if (match.hasMatch() && (music || match.captured(1) == "channel"))
            return LaunchRequest{Action::Channel, match.captured(2), -1, music};

        const bool album = music && path.startsWith("/browse/VL");
        if (path == "/playlist" || path == "/embed/videoseries" || album) {
            const QString id = album ? path.mid(8) : query.queryItemValue("list");
            static const QRegularExpression playlist(R"(^(?:PL|OLAK5uy_|RD|UU|LL|FL)[\w-]+$)");
            static const QRegularExpression musicList(R"(^(?:VL)?(?:PL|OLAK5uy_|RD)[\w-]+$)");
            if (id.size() > 200 || !(music ? musicList : playlist).match(id).hasMatch())
                return {};
            return LaunchRequest{Action::Playlist, id, -1, music};
        }

        if (path == "/search" || path == "/results") {
            const auto field = query.hasQueryItem("search_query") ? "search_query" : "q";
            auto encoded = query.queryItemValue(field, QUrl::FullyEncoded).toUtf8();
            const auto text = QUrl::fromPercentEncoding(encoded.replace('+', ' ')).trimmed();
            if (text.isEmpty() || text.size() > 2000 || invalidText(text))
                return {};
            return LaunchRequest{Action::Search, text, -1, music};
        }
    }

    static const QRegularExpression idPattern(R"(^[\w-]{11}$)");
    static const QRegularExpression videoRoute(R"(^/(?:shorts|live|embed|v)/([\w-]{11})$)");
    const QString id = shortHost          ? path.mid(1)
                       : path == "/watch" ? query.queryItemValue("v")
                                          : videoRoute.match(path).captured(1);
    if (!idPattern.match(id).hasMatch())
        return {};
    return LaunchRequest{Action::Video, id, position(url), music};
}

std::optional<LaunchRequest> parseArgument(const QString &arg, const QUrl &instance) {
    if (arg.size() > maxLaunchArgumentSize || invalidText(arg))
        return {};
    const QUrl url(arg, QUrl::StrictMode);
    if (!url.isValid() || url.authority().contains('@'))
        return {};
    if (url.isLocalFile())
        return localFile(url);
    if ((url.scheme() != "https" && url.scheme() != "http") || url.host().isEmpty())
        return {};

    auto host = url.host();
    if (host.endsWith('.'))
        host.chop(1);
    const auto path = url.path(QUrl::FullyEncoded);
    static const QSet<QString> hosts = {"youtube.com", "www.youtube.com", "m.youtube.com",
                                        "music.youtube.com", "youtu.be"};
    if (hosts.contains(host)) {
        if (effectivePort(url) != (url.scheme() == "https" ? 443 : 80))
            return {};
        return content(url, path, host == "youtu.be", host == "music.youtube.com");
    }
    if (url.host() != instance.host() || url.scheme() != instance.scheme() ||
        effectivePort(url) != effectivePort(instance))
        return {};
    auto prefix = instance.path(QUrl::FullyEncoded);
    while (prefix.endsWith('/'))
        prefix.chop(1);
    if (!path.startsWith(prefix + '/'))
        return {};
    return content(url, path.mid(prefix.size()), false, false);
}

} // namespace

QStringList normalizeArguments(const QStringList &args) {
    QStringList result;
    const auto start = qMax<qsizetype>(0, args.size() - maxLaunchArguments);
    for (auto i = start; i < args.size(); ++i) {
        const auto &arg = args[i];
        if (arg.size() > maxLaunchArgumentSize || invalidText(arg)) {
            result.append(QString());
        } else if (arg.isEmpty() || arg.startsWith('-') || arg.contains("://") ||
                   !QUrl(arg, QUrl::StrictMode).isRelative()) {
            result.append(arg);
        } else {
            const auto path = QFileInfo(arg).absoluteFilePath();
            const auto encoded = QUrl::fromLocalFile(path).toString(QUrl::FullyEncoded);
            result.append(encoded.size() <= maxLaunchArgumentSize ? encoded : QString());
        }
    }
    return result;
}

QList<LaunchRequest> parseLaunchRequests(const QStringList &args, const QUrl &selectedInstance) {
    if (args.isEmpty())
        return {{Action::Activate, {}}};
    if (args.size() == 1) {
        if (auto action = shortcut(args.first()))
            return {{*action, {}}};
    }
    QList<LaunchRequest> result;
    const auto limit = qMin<qsizetype>(args.size(), maxLaunchArguments);
    for (qsizetype i = 1; i <= limit; ++i) {
        if (auto request = parseArgument(args.at(args.size() - i), selectedInstance))
            result.append(*request);
    }
    return result;
}

} // namespace videre
