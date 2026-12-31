#include "feeds.h"
#include "network/proxy.h"

#include <QDir>
#include <QFile>
#include <QFutureWatcher>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QPointer>
#include <QRandomGenerator>
#include <QSaveFile>
#include <QRegularExpression>
#include <QTimer>
#include <QtConcurrentRun>
#include <QtEndian>
#include <zlib.h>
#include <limits>

namespace videre::community {
namespace {

constexpr int etagLimit = 130;
constexpr int timeoutMs = 30000;
constexpr int retrySeconds = 30 * 60;
constexpr auto privateFile = QFileDevice::ReadOwner | QFileDevice::WriteOwner;
constexpr auto lists = {List::Aislist, List::Aimusic};

QString name(List list) {
    return list == List::Aislist ? "aislist" : "aimusic";
}

QString path(const Store &store, List list) {
    return store.profileDir() + "/community-lists/" + name(list) + ".bin";
}

QByteArray validator(const QByteArray &tag) {
    static const QRegularExpression valid(R"(\A(?:W/)?"[\x21\x23-\x7e]{0,126}"\z)");
    if (tag.size() > etagLimit || !valid.match(QString::fromLatin1(tag)).hasMatch())
        return {};
    return tag;
}

struct Record {
    Snapshot snapshot;
    QByteArray hash;
    QByteArray etag;
    bool needsWrite = false;
};

bool denied(const QNetworkReply &reply, int limit, bool conditional) {
    const auto status = reply.attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
    return (status && status != 200 && !(conditional && status == 304)) ||
           reply.hasRawHeader("Retry-After") || reply.hasRawHeader("WWW-Authenticate") ||
           reply.hasRawHeader("Proxy-Authenticate") || reply.bytesAvailable() > limit ||
           reply.header(QNetworkRequest::ContentLengthHeader).toLongLong() > limit ||
           reply.rawHeader("Content-Type").toLower().contains("html");
}

QDateTime retryAfter(QByteArray value) {
    value = value.trimmed();
    bool ok = false;
    const auto seconds = value.toLongLong(&ok);
    if (ok && seconds >= 0)
        return QDateTime::currentDateTimeUtc().addSecs(
            qMin<qint64>(seconds, std::numeric_limits<int>::max()));
    if (value.endsWith(" GMT"))
        value.replace(value.size() - 3, 3, "+0000");
    return QDateTime::fromString(QString::fromLatin1(value), Qt::RFC2822Date).toUTC();
}

std::optional<Record> loadRecord(const QString &fileName, List list, const Feeds::Verifier &verify) {
    const QFileInfo info(fileName);
    const auto maximum = qint64(8 + manifestLimit + etagLimit + compressBound(snapshotLimit));
    if (!info.isFile() || info.isSymLink() || QFileInfo(info.absolutePath()).isSymLink() ||
        info.size() > maximum)
        return {};
    QFile file(fileName);
    if (!file.open(QIODevice::ReadOnly))
        return {};
    const auto data = file.read(maximum + 1);
    if (data.size() > maximum || data.size() < 8)
        return {};
    const auto size = qFromBigEndian<quint32>(data.constData());
    const auto tagSize = qFromBigEndian<quint32>(data.constData() + 4);
    if (!size || size > manifestLimit || tagSize > etagLimit || data.size() <= 8 + size + tagSize)
        return {};
    const auto manifest = verify(data.mid(8, size), list);
    if (!manifest || manifest->size <= 0 || manifest->size > snapshotLimit)
        return {};
    const auto compressed = QByteArrayView(data).sliced(8 + size + tagSize);
    auto input = uLong(compressed.size());
    auto output = uLongf(manifest->size);
    QByteArray body(manifest->size, Qt::Uninitialized);
    if (uncompress2(reinterpret_cast<Bytef *>(body.data()), &output,
                    reinterpret_cast<const Bytef *>(compressed.data()), &input) != Z_OK ||
        input != uLong(compressed.size()) || output != uLongf(manifest->size))
        return {};
    auto snapshot = verifySnapshot(body, list, *manifest, info.lastModified().toUTC());
    if (!snapshot)
        return {};
    return Record{std::move(*snapshot), manifest->hash, validator(data.mid(8 + size, tagSize))};
}

struct Download {
    std::optional<Snapshot> snapshot;
    QByteArray compressed;
};

Download validate(const QByteArray &bytes, List list, const Manifest &manifest) {
    auto snapshot = verifySnapshot(bytes, list, manifest, QDateTime::currentDateTimeUtc());
    if (!snapshot)
        return {};
    auto size = compressBound(bytes.size());
    QByteArray compressed(qsizetype(size), Qt::Uninitialized);
    if (compress2(reinterpret_cast<Bytef *>(compressed.data()), &size,
                  reinterpret_cast<const Bytef *>(bytes.constData()), bytes.size(), Z_BEST_SPEED) != Z_OK)
        return {};
    compressed.truncate(qsizetype(size));
    return {std::move(snapshot), std::move(compressed)};
}

bool saveRecord(const QString &fileName, const QByteArray &envelope, const QByteArray &etag,
                const QByteArray &compressed) {
    const auto dir = QFileInfo(fileName).absolutePath();
    if (QFileInfo(dir).isSymLink() || QFileInfo(fileName).isSymLink() ||
        (!QDir(dir).exists() && !QDir().mkdir(dir, privateFile | QFileDevice::ExeOwner)))
        return false;
    QSaveFile file(fileName);
    if (!file.open(QIODevice::WriteOnly) || !file.setPermissions(privateFile))
        return false;
    char header[8];
    qToBigEndian<quint32>(envelope.size(), header);
    qToBigEndian<quint32>(etag.size(), header + 4);
    return file.write(header, sizeof(header)) == sizeof(header) && file.write(envelope) == envelope.size() &&
           file.write(etag) == etag.size() && file.write(compressed) == compressed.size() && file.commit();
}

struct State {
    QTimer timer;
    QPointer<QNetworkReply> reply;
    std::optional<Record> record;
    QDateTime retryAt;
    QDateTime serverRetry;
    quint64 generation = 0;
    bool enabled = false;
    bool loaded = false;
    bool busy = false;

    void cancel(Feeds &owner) {
        ++generation;
        busy = false;
        timer.stop();
        if (auto *current = reply.data()) {
            reply.clear();
            current->disconnect(&owner);
            current->abort();
            current->deleteLater();
        }
    }
};

}

struct Feeds::Impl {
    Feeds &owner;
    Store &store;
    QPointer<QNetworkAccessManager> client;
    bool ownsClient;
    Verifier verify;
    State video;
    State music;
    const int interval = 24 * 3600 + 60 * QRandomGenerator::global()->bounded(61);

    Impl(Feeds &owner, Store &store, QNetworkAccessManager *manager, Verifier verify)
        : owner(owner), store(store), client(manager), ownsClient(!manager), verify(std::move(verify)) {
        for (auto list : lists) {
            auto &timer = state(list).timer;
            timer.setSingleShot(true);
            timer.setTimerType(Qt::PreciseTimer);
            connect(&timer, &QTimer::timeout, &owner, [this, list] { refresh(list, false); });
        }
        connect(&store, &Store::profileAboutToChange, &owner, [this] {
            for (auto list : lists) {
                disable(list);
                state(list).serverRetry = {};
            }
            if (client)
                client->clearAccessCache();
        });
        connect(&store, &Store::settingChanged, &owner, [this](const QString &key) {
            if (key != "incognito" && !key.startsWith("network/proxy"))
                return;
            for (auto list : lists)
                state(list).cancel(this->owner);
            if (client)
                client->clearAccessCache();
            QMetaObject::invokeMethod(
                &this->owner,
                [this] {
                    for (auto list : lists)
                        refresh(list, false);
                },
                Qt::QueuedConnection);
        });
    }

    ~Impl() {
        for (auto list : lists)
            state(list).cancel(owner);
    }

    State &state(List list) { return list == List::Aislist ? video : music; }

    void disable(List list) {
        auto &s = state(list);
        s.cancel(owner);
        s.enabled = false;
        s.loaded = false;
        s.record.reset();
        s.retryAt = {};
    }

    bool stale(List list) {
        auto &s = state(list);
        const auto now = QDateTime::currentDateTimeUtc();
        const auto checked = s.record ? s.record->snapshot.checkedAt : QDateTime{};
        auto next = s.retryAt;
        if (!next.isValid() && checked.isValid() && checked <= now)
            next = checked.addSecs(interval);
        if (s.serverRetry > next)
            next = s.serverRetry;
        if (!next.isValid() || next <= now)
            return true;
        s.timer.start(int(qMin<qint64>(now.msecsTo(next), interval * 1000)));
        return false;
    }

    void finish(List list, bool success) {
        auto &s = state(list);
        s.busy = false;
        s.retryAt = success ? QDateTime{} : QDateTime::currentDateTimeUtc().addSecs(retrySeconds);
        stale(list);
        const auto generation = s.generation;
        const QPointer<Feeds> guard(&owner);
        emit owner.changed(list);
        if (!success && guard && generation == s.generation && !s.busy)
            emit owner.failed(list);
    }

    void refresh(List list, bool force) {
        auto &s = state(list);
        if (!s.enabled || s.busy)
            return;
        s.timer.stop();
        if (s.loaded) {
            start(list, force);
            return;
        }
        s.busy = true;
        const auto generation = s.generation;
        auto *watcher = new QFutureWatcher<std::optional<Record>>(&owner);
        connect(watcher, &QFutureWatcher<std::optional<Record>>::finished, &owner,
                [this, watcher, list, generation, force] {
                    watcher->deleteLater();
                    auto &s = state(list);
                    if (generation != s.generation)
                        return;
                    s.record = watcher->result();
                    s.loaded = true;
                    start(list, force);
                });
        watcher->setFuture(QtConcurrent::run(loadRecord, path(store, list), list, verify));
        emit owner.changed(list);
    }

    void start(List list, bool force) {
        auto &s = state(list);
        if (store.setting("incognito").toBool() ||
            ((!force || s.serverRetry > QDateTime::currentDateTimeUtc()) && !stale(list))) {
            s.busy = false;
            emit owner.changed(list);
            return;
        }
        const auto proxy = profileProxy(store);
        if (!proxy || (!client && !ownsClient))
            return finish(list, false);
        if (!client)
            client = new QNetworkAccessManager(&owner);
        if (client->proxy() != *proxy)
            client->setProxy(*proxy);
        s.busy = true;
        if (s.record && !QFileInfo::exists(path(store, list))) {
            s.record->etag.clear();
            s.record->needsWrite = true;
        }
        const auto tag = s.record ? s.record->etag : QByteArray{};
        fetch(list, "manifest.json", manifestLimit, tag,
              [this, list](const QByteArray &envelope, const QByteArray &etag) {
                  acceptManifest(list, envelope, etag);
              });
        emit owner.changed(list);
    }

    void acceptManifest(List list, const QByteArray &envelope, const QByteArray &etag) {
        const auto manifest = verify(envelope, list);
        if (!manifest || manifest->version < 1 || manifest->size <= 0 || manifest->size > snapshotLimit)
            return finish(list, false);
        const auto &current = state(list).record;
        if (current && manifest->version <= current->snapshot.version) {
            if (manifest->version != current->snapshot.version || manifest->hash != current->hash)
                return finish(list, false);
            if (!current->needsWrite)
                return unchanged(list);
        }
        fetch(
            list, QString("snapshot/%1.json").arg(manifest->version), manifest->size, {},
            [this, list, manifest = *manifest, envelope, etag](const QByteArray &bytes, const QByteArray &) {
                if (bytes.size() != manifest.size)
                    return finish(list, false);
                const auto generation = state(list).generation;
                auto *watcher = new QFutureWatcher<Download>(&owner);
                connect(watcher, &QFutureWatcher<Download>::finished, &owner,
                        [this, watcher, list, generation, manifest, envelope, etag] {
                            watcher->deleteLater();
                            auto &s = state(list);
                            if (generation != s.generation)
                                return;
                            auto fresh = watcher->result();
                            if (!fresh.snapshot ||
                                !saveRecord(path(store, list), envelope, etag, fresh.compressed))
                                return finish(list, false);
                            s.record = Record{std::move(*fresh.snapshot), manifest.hash, etag};
                            finish(list, true);
                        });
                watcher->setFuture(QtConcurrent::run(validate, bytes, list, manifest));
            });
    }

    void unchanged(List list) {
        auto &s = state(list);
        const auto fileName = path(store, list);
        const auto now = QDateTime::currentDateTimeUtc();
        QFile file(fileName);
        const QFileInfo info(fileName);
        if (!s.record || !info.isFile() || info.isSymLink() || QFileInfo(info.absolutePath()).isSymLink() ||
            !file.open(QIODevice::ReadWrite | QIODevice::ExistingOnly) ||
            !file.setFileTime(now, QFileDevice::FileModificationTime)) {
            if (s.record) {
                s.record->etag.clear();
                s.record->needsWrite = true;
            }
            return finish(list, false);
        }
        s.record->snapshot.checkedAt = now;
        finish(list, true);
    }

    using Received = std::function<void(const QByteArray &, const QByteArray &)>;

    void fetch(List list, const QString &suffix, int limit, const QByteArray &etag, Received received) {
        const QUrl url("https://ailist.flow-tube.org/v1/" + name(list) + "/" + suffix);
        QNetworkRequest request(url);
        request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
        request.setAttribute(QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::Manual);
        request.setAttribute(QNetworkRequest::CookieSaveControlAttribute, QNetworkRequest::Manual);
        request.setAttribute(QNetworkRequest::AuthenticationReuseAttribute, QNetworkRequest::Manual);
        request.setAttribute(QNetworkRequest::CacheLoadControlAttribute, QNetworkRequest::AlwaysNetwork);
        request.setAttribute(QNetworkRequest::CacheSaveControlAttribute, false);
        request.setTransferTimeout(timeoutMs);
        request.setRawHeader("Accept", "application/json");
        request.setRawHeader("Accept-Encoding", "identity");
        request.setRawHeader("User-Agent", "Videre");
        if (!etag.isEmpty())
            request.setRawHeader("If-None-Match", etag);
        auto *reply = client->get(request);
        auto &s = state(list);
        s.reply = reply;
        reply->setReadBufferSize(limit + 1);
        auto *timer = new QTimer(reply);
        timer->setSingleShot(true);
        connect(timer, &QTimer::timeout, reply, &QNetworkReply::abort);
        timer->start(timeoutMs);
        const auto check = [reply, limit, conditional = !etag.isEmpty()] {
            if (reply->isRunning() && denied(*reply, limit, conditional))
                reply->abort();
        };
        connect(reply, &QObject::destroyed, &owner, [this, list] { finish(list, false); });
        connect(reply, &QNetworkReply::metaDataChanged, &owner, check);
        connect(reply, &QNetworkReply::readyRead, &owner, check);
        connect(reply, &QNetworkReply::finished, &owner,
                [this, list, reply, timer, url, limit, etag, received = std::move(received)] {
                    timer->stop();
                    reply->disconnect(&owner);
                    reply->deleteLater();
                    auto &s = state(list);
                    if (reply != s.reply)
                        return;
                    s.reply.clear();
                    const auto status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
                    if (reply->hasRawHeader("Retry-After"))
                        s.serverRetry = retryAfter(reply->rawHeader("Retry-After"));
                    if (reply->error() != QNetworkReply::NoError || reply->url() != url ||
                        denied(*reply, limit, !etag.isEmpty()))
                        return finish(list, false);
                    if (status == 304 && !etag.isEmpty())
                        return unchanged(list);
                    if (status != 200)
                        return finish(list, false);
                    received(reply->readAll(), validator(reply->rawHeader("ETag")));
                });
    }
};

Feeds::Feeds(Store &store, QObject *parent, QNetworkAccessManager *manager, Verifier verifier)
    : QObject(parent), d(std::make_unique<Impl>(*this, store, manager, std::move(verifier))) {
}

Feeds::~Feeds() = default;

void Feeds::setEnabled(List list, bool enabled) {
    auto &s = d->state(list);
    if (s.enabled == enabled)
        return;
    if (!enabled) {
        d->disable(list);
        emit changed(list);
        return;
    }
    s.enabled = true;
    d->refresh(list, false);
}

void Feeds::refresh(List list, bool force) {
    d->refresh(list, force);
}

bool Feeds::busy(List list) const {
    return d->state(list).busy;
}

std::optional<Snapshot> Feeds::snapshot(List list) const {
    const auto &record = d->state(list).record;
    return record ? std::optional<Snapshot>(record->snapshot) : std::nullopt;
}

}
