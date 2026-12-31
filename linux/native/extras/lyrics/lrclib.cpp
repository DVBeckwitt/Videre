#include "lrclib.h"

#include "library/LocalLyrics.h"
#include "network/proxy.h"
#include <QDateTime>
#include <QJsonArray>
#include <QJsonDocument>
#include <QNetworkReply>
#include <QSet>
#include <algorithm>
#include <tuple>
#include <utility>

namespace videre::lyrics {
namespace {

constexpr qsizetype maxResponse = 2 * 1024 * 1024;
constexpr qsizetype maxResults = 20;
constexpr int timeoutMs = 12000;
constexpr qint64 syncToleranceMs = 2000;
constexpr int yearSeconds = 365 * 86400;

QUrl destination(const Recording &track) {
    QByteArray url = "https://lrclib.net/api/search?";
    auto append = [&](QByteArray key, const QString &value) {
        if (!value.trimmed().isEmpty())
            url.append(key).append(QUrl::toPercentEncoding(value.trimmed()));
    };
    append("track_name=", track.title);
    append("&artist_name=", track.artist);
    append("&album_name=", track.album);
    return QUrl::fromEncoded(url, QUrl::StrictMode);
}

QString lyricsText(const QJsonValue &value) {
    const auto text = value.toString().trimmed();
    return text.size() > library::maxLyricLength || text.contains(QChar::Null) ? QString() : text;
}

QList<Match> candidates(const QJsonArray &items, const Recording &track) {
    QSet<qint64> seen;
    QList<Match> matches;
    for (qsizetype index = 0; index < std::min(items.size(), maxResults); ++index) {
        const auto row = items[index].toObject();
        const auto id = row["id"].toInteger(-1);
        const auto seconds = row["duration"].toDouble(-1);
        if (id <= 0 || seen.contains(id) || seconds <= 0 || seconds > yearSeconds ||
            !row["instrumental"].isBool())
            continue;
        Recording recording{row["trackName"].toString(row["name"].toString()).simplified(),
                            row["artistName"].toString().simplified(),
                            row["albumName"].toString().simplified(), qRound64(seconds * 1000)};
        if (recording.title.isEmpty() || recording.artist.isEmpty() || recording.title.size() > 512 ||
            recording.artist.size() > 512 || recording.album.size() > 512)
            continue;
        Match match{recording, lyricsText(row["plainLyrics"]), false, row["instrumental"].toBool()};
        const auto lrc = lyricsText(row["syncedLyrics"]);
        if (!match.instrumental && !lrc.isEmpty()) {
            const auto lines = library::parseTimedLyrics(lrc, "lrc");
            if (!lines.isEmpty() && track.durationMs > 0 &&
                qAbs(recording.durationMs - track.durationMs) <= syncToleranceMs &&
                lines.constLast().startMs <= track.durationMs) {
                match.text = lrc;
                match.synced = true;
            } else if (match.text.isEmpty()) {
                QStringList plain;
                for (const auto &line : lines)
                    plain.append(line.text);
                match.text = plain.join('\n');
            }
        }
        if (match.instrumental)
            match.text.clear();
        else if (match.text.isEmpty() || match.text.size() > library::maxLyricLength)
            continue;
        seen.insert(id);
        matches.append(std::move(match));
    }
    auto rank = [&](const Recording &recording) {
        return std::tuple{
            recording.title.compare(track.title, Qt::CaseInsensitive) != 0,
            !track.artist.isEmpty() && recording.artist.compare(track.artist, Qt::CaseInsensitive) != 0,
            !track.album.isEmpty() && recording.album.compare(track.album, Qt::CaseInsensitive) != 0,
            track.durationMs > 0 ? qAbs(recording.durationMs - track.durationMs) : 0};
    };
    std::stable_sort(matches.begin(), matches.end(), [&](const Match &left, const Match &right) {
        return rank(left.recording) < rank(right.recording);
    });
    return matches;
}

qint64 cooldown(const QByteArray &value) {
    bool valid = false;
    auto delay = value.trimmed().toLongLong(&valid);
    if (!valid) {
        const auto date = QDateTime::fromString(QString::fromLatin1(value), Qt::RFC2822Date);
        delay = date.isValid() ? QDateTime::currentDateTimeUtc().secsTo(date) + 1 : 5;
    }
    return QDateTime::currentSecsSinceEpoch() + std::clamp<qint64>(delay, 1, yearSeconds);
}
}

Lookup::Lookup(Store &store, QNetworkAccessManager &manager, QObject *parent)
    : QObject(parent), store(store), manager(manager) {
    limit.setSingleShot(true);
    connect(&limit, &QTimer::timeout, this, &Lookup::failed);
    connect(&store, &Store::profileAboutToChange, this, &Lookup::revoke);
    connect(&store, &Store::settingChanged, this, [this](const QString &key) {
        if (key == "incognito" || key.startsWith("network/proxy"))
            revoke();
    });
}

Lookup::~Lookup() {
    cancel();
}

bool Lookup::available() const {
    return !store.setting("incognito").toBool() && profileProxy(store).has_value();
}

bool Lookup::busy() const {
    return reply != nullptr;
}

void Lookup::consent(bool allow) {
    allowed = allow && available();
    if (!allowed)
        cancel();
}

void Lookup::revoke() {
    consent(false);
    manager.clearAccessCache();
    emit revoked();
}

void Lookup::search(const Recording &track) {
    const auto proxy = profileProxy(store);
    if (busy() || !allowed || !proxy || store.setting("incognito").toBool())
        return;
    if (track.title.trimmed().isEmpty() || track.title.size() > 256 || track.artist.size() > 256 ||
        track.album.size() > 256) {
        emit completed({}, tr("Enter a song title. Keep each field within 256 characters."));
        return;
    }
    if (retryAt > QDateTime::currentSecsSinceEpoch()) {
        emit completed({}, tr("LRCLIB is limiting requests. Try again later."));
        return;
    }
    manager.setProxy(*proxy);
    QNetworkRequest request(destination(track));
    request.setRawHeader("Accept", "application/json");
    request.setRawHeader("User-Agent", "Videre/" VIDERE_VERSION " (https://github.com/DVBeckwitt/Videre)");
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
    request.setAttribute(QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::CookieSaveControlAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::AuthenticationReuseAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::CacheSaveControlAttribute, false);
    request.setTransferTimeout(timeoutMs);
    reply = manager.get(request);
    reply->setReadBufferSize(64 * 1024);
    connect(reply, &QNetworkReply::readyRead, this, &Lookup::read);
    connect(reply, &QNetworkReply::finished, this, [this, track] { finish(track); });
    limit.start(timeoutMs);
}

void Lookup::cancel() {
    limit.stop();
    body.clear();
    if (auto *pending = std::exchange(reply, nullptr)) {
        pending->disconnect(this);
        if (!pending->isFinished())
            pending->abort();
        pending->deleteLater();
    }
}

void Lookup::read() {
    if (reply->header(QNetworkRequest::ContentLengthHeader).toLongLong() > maxResponse) {
        failed();
        return;
    }
    const auto available = std::min<qint64>(reply->bytesAvailable(), maxResponse + 1 - body.size());
    body.append(reply->read(available));
    if (body.size() > maxResponse)
        failed();
}

void Lookup::finish(const Recording &track) {
    if (reply->bytesAvailable() > 0)
        read();
    if (!reply)
        return;
    const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
    if (status == 429 || status == 503) {
        retryAt = cooldown(reply->rawHeader("Retry-After"));
        cancel();
        emit completed({}, tr("LRCLIB is limiting requests. Try again later."));
        return;
    }
    if (status == 404) {
        cancel();
        emit completed({}, {});
        return;
    }
    const auto type = reply->rawHeader("Content-Type").split(';').first().trimmed().toLower();
    if (status != 200 || reply->error() != QNetworkReply::NoError || type != "application/json") {
        failed();
        return;
    }
    const auto result = QJsonDocument::fromJson(body);
    cancel();
    if (!result.isArray()) {
        emit completed({}, tr("LRCLIB returned an invalid response."));
        return;
    }
    emit completed(candidates(result.array(), track), {});
}

void Lookup::failed() {
    cancel();
    emit completed({}, tr("Could not load lyrics from LRCLIB. Try again."));
}

}
