#include "document.h"
#include "controller.h"
#include "core/app.h"
#include "core/sources.h"
#include "remote.h"

#include <QJsonArray>
#include <QJsonDocument>
#include <QNetworkReply>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>
#include <cstring>

using namespace videre::sync;

namespace {

Config settings() {
    return {QUrl("https://dav.example.invalid/videre/"), "tester", "test only", *Pairing::create()};
}

const Point first{12000, 24000, Intent::Position, {{"phone", 1}}};
const Point rewindPoint{7000, 24000, Intent::Position, {{"phone", 2}}};
const Point laptop{15000, 24000, Intent::Position, {{"laptop", 1}}};
const QString id = "watch:QAfixture01";

class Reply : public QNetworkReply {
public:
    Reply(const QNetworkRequest &request, int status, QByteArray tag, QByteArray body, QObject *parent)
        : QNetworkReply(parent), body(std::move(body)) {
        setRequest(request);
        setUrl(request.url());
        setAttribute(QNetworkRequest::HttpStatusCodeAttribute, status);
        setRawHeader("ETag", tag);
        open(QIODevice::ReadOnly | QIODevice::Unbuffered);
        QTimer::singleShot(0, this, [this] {
            if (!isFinished()) {
                emit readyRead();
                setFinished(true);
                emit finished();
            }
        });
    }
    void abort() override {
        setError(OperationCanceledError, {});
        setFinished(true);
        emit finished();
    }
    qint64 bytesAvailable() const override {
        return body.size() - offset + QNetworkReply::bytesAvailable();
    }
protected:
    qint64 readData(char *data, qint64 maximum) override {
        const auto available = qMin<qint64>(maximum, body.size() - offset);
        if (!available)
            return -1;
        std::memcpy(data, body.constData() + offset, size_t(available));
        offset += available;
        return available;
    }
private:
    QByteArray body;
    qint64 offset = 0;
};

class Dav : public QNetworkAccessManager {
public:
    QByteArray data;
    QByteArray tag;
    int revision = 0;
    int puts = 0;
    int deletes = 0;
    int races = 0;
    bool ignoreConditions = false;
    bool redirect = false;
    QList<QNetworkRequest> requests;
protected:
    QNetworkReply *createRequest(Operation op, const QNetworkRequest &req, QIODevice *outgoing) override {
        requests.append(req);
        int status = 0;
        if (redirect) {
            status = 307;
        } else if (op == GetOperation) {
            status = data.isEmpty() ? 404 : 200;
        } else if (op == PutOperation) {
            ++puts;
            const bool create = req.rawHeader("If-None-Match") == "*";
            const bool allowed = create ? data.isEmpty() : req.rawHeader("If-Match") == tag;
            if (races > 0) {
                --races;
                status = 412;
            } else if (!allowed && !ignoreConditions) {
                status = 412;
            } else {
                data = outgoing->readAll();
                tag = '"' + QByteArray::number(++revision) + '"';
                status = 201;
            }
        } else if (op == DeleteOperation) {
            ++deletes;
            data.clear();
            status = 204;
        }
        return new Reply(req, status, tag, op == GetOperation ? data : QByteArray{}, this);
    }
};

}

class SyncTest : public QObject {
    Q_OBJECT
private slots:
    void readsAndroidWebDavEnvelope() {
        QByteArray key;
        for (int i = 0; i < 32; ++i)
            key.append(char(i));
        const Pairing pairing{"12345678-1234-4321-8901-123456789abc", key};
        const auto bytes = QByteArray::fromBase64(
            "AcUPGjZGehjw8xbedvhbN5TZBscBV15QTc9lnnaM+hTWAsgOgRMMugP6Go7ccQWf"
            "ijYWaMnBRHJ8BuWm73jdAPWcGKQyBS63nfPKxRFIJ5Ta/jOnJyN9DUjr5iNm1HCv"
            "MAPSDetKnhMTz4Uv8Wy0zaV/jGspnx0W5BLHJpM2aJrgSCKkb64VhGo9sYUqQpIW");
        const auto plain = pairing.open(bytes);
        QVERIFY(plain);
        const Document expected{{id, {first}}};
        QVERIFY(decode(*plain) == expected);
    }

    void pairingAndConfiguration() {
        const auto config = settings();
        const auto copy = Config::parse(config.encode());
        QVERIFY(copy);
        QCOMPARE(copy->document(), config.document());
        QCOMPARE(copy->pairing.key, config.pairing.key);
        QCOMPARE(copy->document().fileName(), "videre-playback-" + config.pairing.collection + ".bin");
        for (auto url : {"http://example.invalid/", "https://user@example.invalid/",
                         "https://example.invalid/?account", "https://example.invalid/#fragment"}) {
            auto value = config.encode();
            value["url"] = url;
            QVERIFY(!Config::parse(value));
        }
        QVERIFY(!Pairing::parse("v1.a.b"));
        QVERIFY(!Pairing::parse(config.pairing.value() + '.'));
    }

    void authenticatedEnvelope() {
        const auto config = settings();
        auto encoded = encode({{id, {first}}});
        QVERIFY(encoded);
        const auto sealed = config.pairing.seal(*encoded);
        QVERIFY(sealed);
        QCOMPARE(sealed->size(), encoded->size() + 29);
        QCOMPARE(sealed->front(), char(1));
        QCOMPARE(config.pairing.open(*sealed).value(), *encoded);
        QVERIFY(!settings().pairing.open(*sealed));
        auto unrelated = config.pairing;
        unrelated.collection = settings().pairing.collection;
        QVERIFY(!unrelated.open(*sealed));
        auto damaged = *sealed;
        damaged.back() ^= 1;
        QVERIFY(!config.pairing.open(damaged));
        QVERIFY(!config.pairing.seal(QByteArray(maxDocumentBytes, 'a')));
    }

    void androidSchemaAndRewind() {
        const auto bytes = R"({"version":1,"items":{"watch:QAfixture01":[{"position":12000,"duration":24000,"intent":0,"revision":{"phone":1}}]}})";
        const auto document = decode(bytes);
        QVERIFY(document);
        QCOMPARE(document->value(id), Alternatives{first});
        auto rewound = merge(*document, {{id, {rewindPoint}}});
        QVERIFY(rewound);
        QCOMPARE(rewound->value(id), Alternatives{rewindPoint});
        QVERIFY(merge(*rewound, *document) == rewound);
        auto two = merge(*rewound, {{id, {laptop}}});
        QVERIFY(two);
        const auto points = two->value(id);
        QVERIFY(conflict(points));
        QVERIFY(!resume(points, 24000));
        QCOMPARE(resume(points, 24000, laptop).value().position, 15000);
        QVERIFY(!resume({laptop}, 26000));
        QVERIFY(resume({laptop}, 25000));
        Point selected = laptop;
        selected.revision = {{"phone", 2}, {"laptop", 2}};
        const auto resolved = merge(*two, {{id, {selected}}});
        QVERIFY(resolved);
        QCOMPARE(resolved->value(id), Alternatives{selected});
        auto invalid = selected;
        invalid.position = 2000;
        QVERIFY(!merge(*resolved, {{id, {invalid}}}));
    }

    void strictLimits() {
        for (auto url : {"podcast://a", "watch:", "youtube:id", "watch:../file", "watch:b\n"})
            QVERIFY(!validKey(url));
        QVERIFY(!decode(R"({"version":1,"items":{"watch:bad":[]}})"));
        QVERIFY(!decode(R"({"version":1,"items":{"watch:bad":[{"position":1,"duration":24000,"intent":1,"revision":{"phone":1}}]}})"));
        QVERIFY(!decode(R"({"version":1,"items":{"watch:bad":[{"position":1,"duration":24000,"intent":0,"revision":{"phone":0}}]}})"));
        QVERIFY(!encode({{id, {Point{1, 1, Intent::Completed, {{"phone", 1}}}}}}));
    }

    void concurrentProgressIsPreservedOnConditionalWrite() {
        Dav server;
        const auto config = settings();
        const auto original = encode({{id, {laptop}}});
        server.data = *config.pairing.seal(*original);
        server.tag = "\"one\"";
        server.races = 1;
        Remote remote(config, server);
        QSignalSpy done(&remote, &Remote::finished);
        remote.synchronize({{id, {first}}});
        QTRY_COMPARE(done.size(), 1);
        QCOMPARE(done.at(0).first().value<Remote::Problem>(), Remote::Problem::None);
        QCOMPARE(server.puts, 2);
        QCOMPARE(server.requests.size(), 4);
        QCOMPARE(server.requests.at(1).rawHeader("If-Match"), "\"one\"");
        const auto result = decode(*config.pairing.open(server.data));
        QVERIFY(result);
        QVERIFY(conflict(result->value(id)));
        remote.synchronize(*result);
        QTRY_COMPARE(done.size(), 2);
        QCOMPARE(server.puts, 2);
        for (const auto &request : std::as_const(server.requests)) {
            QVERIFY(request.url() == config.document());
            QVERIFY(!request.hasRawHeader("Cookie"));
            QCOMPARE(request.attribute(QNetworkRequest::RedirectPolicyAttribute).toInt(),
                     int(QNetworkRequest::ManualRedirectPolicy));
        }
    }

    void clearWhileOfflineIncludesUnknownRemoteVideosAndSurvivesRetries() {
        QTemporaryDir dir;
        videre::Store store(dir.path());
        const auto config = settings();
        const auto otherId = QStringLiteral("watch:QAfixture02");
        const auto podcast = QStringLiteral("podcast:timeline");
        Ledger initial(store);
        QVERIFY(initial.load(config.pairing.collection));
        QVERIFY(initial.apply({{id, {first}}, {podcast, {first}}}));
        QVERIFY(initial.resetWatch());
        const auto pending = initial.pendingClear();
        QVERIFY(!pending.isEmpty());
        Ledger restored(store);
        QVERIFY(restored.load(config.pairing.collection));
        QCOMPARE(restored.pendingClear(), pending);
        QCOMPARE(restored.document().value(id).first().intent, Intent::Reset);
        QVERIFY(restored.document().value(podcast).first() == first);
        QVERIFY(!restored.apply({{otherId, {first}}}));
        Dav server;
        const auto original = encode({{id, {rewindPoint}}, {otherId, {first}}, {podcast, {first}}});
        server.data = *config.pairing.seal(*original);
        server.tag = "\"new\"";
        server.races = 1;
        Remote remote(config, server);
        connect(&remote, &Remote::finished, this, [&](Remote::Problem problem, const Document &data) {
            QCOMPARE(problem, Remote::Problem::None);
            QVERIFY(restored.apply(data, pending));
        });
        remote.synchronize(restored.document(), [&](const Document &incoming) {
            return restored.prepare(incoming, pending);
        });
        QTRY_VERIFY(!remote.active());
        QCOMPARE(server.puts, 2);
        const auto received = decode(*config.pairing.open(server.data));
        QVERIFY(received);
        QVERIFY(conflict(received->value(id)));
        QCOMPARE(received->value(otherId).size(), 1);
        QCOMPARE(received->value(otherId).first().intent, Intent::Reset);
        QVERIFY(received->value(otherId).first().includes(first));
        QVERIFY(received->value(podcast).first() == first);
        Ledger checked(store);
        QVERIFY(checked.load(config.pairing.collection));
        QVERIFY(checked.pendingClear().isEmpty());
        QVERIFY(equivalent(checked.document(), *received));
        const auto shown = checked.document().value(id);
        QVERIFY(checked.choose(id, rewindPoint, shown));
        QVERIFY(!checked.choose(id, rewindPoint, shown));
        QVERIFY(checked.resetWatch());
        QVERIFY(!checked.apply(*received, pending));
        QVERIFY(!checked.prepare(*received, pending));
    }

    void deletionWhileDisconnectedNeverReinstatesResume() {
        QTemporaryDir dir;
        videre::Store store(dir.path());
        videre::App app(store);
        const auto config = settings();
        Ledger initial(store);
        QVERIFY(initial.load(config.pairing.collection));
        QVERIFY(initial.apply({{id, {first}}}));
        videre::MediaItem item;
        item.id = "QAfixture01";
        item.durationMs = 24000;
        store.save("history", item);
        store.setProgress(item, 12000);
        Controller controller(app);
        QVERIFY(!controller.enabled());
        store.setSetting("incognito", true);
        store.remove("history", item);
        Ledger cleared(store);
        QVERIFY(cleared.load(config.pairing.collection));
        QCOMPARE(cleared.position(item).value_or(-1), 0);
        QCOMPARE(store.progress(item), 0);
        QVERIFY(cleared.pendingClear().isEmpty());
        store.clear("history");
        QVERIFY(cleared.load(config.pairing.collection));
        QVERIFY(!cleared.pendingClear().isEmpty());
        QVERIFY(cleared.load(Pairing::create()->collection));
        QVERIFY(cleared.pendingClear().isEmpty());
        QVERIFY(cleared.document().isEmpty());
        QVERIFY(!controller.busy());
    }

    void accountAndUnlistedPlaybackDoNotCreateRemoteRecords() {
        QTemporaryDir dir;
        videre::Store store(dir.path());
        videre::App app(store);
        const auto collection = settings().pairing.collection;
        Ledger ledger(store);
        QVERIFY(ledger.load(collection));
        Controller controller(app);
        for (bool account : {true, false}) {
            videre::MediaItem item;
            item.id = account ? "QAfixture01" : "QAfixture02";
            item.extra[account ? "authenticated" : "isListed"] = account;
            item.durationMs = 24000;
            QVERIFY(!ledger.record(item, 1000, 24000, false));
            store.save("history", item);
            store.remove("history", item);
            QVERIFY(ledger.load(collection));
            QVERIFY(ledger.document().isEmpty());
        }
    }

    void emptyProfileCanClearRemoteVideosWithoutAlteringPodcasts() {
        QTemporaryDir dir;
        videre::Store store(dir.path());
        Ledger ledger(store);
        const auto pair = Pairing::create();
        QVERIFY(ledger.load(pair->collection));
        QVERIFY(ledger.resetWatch());
        const auto pending = ledger.pendingClear();
        const auto update = ledger.prepare({{id, {first}}, {"podcast:episode", {first}}}, pending);
        QVERIFY(update);
        QCOMPARE(update->size(), 1);
        QCOMPARE(update->value(id).first().intent, Intent::Reset);
        QVERIFY(ledger.apply(*update, pending));
        QVERIFY(ledger.pendingClear().isEmpty());
    }

    void rejectsUnknownDataAndRedirects() {
        Dav server;
        Remote remote(settings(), server);
        QSignalSpy done(&remote, &Remote::finished);
        server.data = "unrelated data";
        server.tag = "\"server\"";
        remote.synchronize({{id, {first}}});
        QTRY_COMPARE(done.size(), 1);
        QCOMPARE(done.takeFirst().first().value<Remote::Problem>(), Remote::Problem::InvalidDocument);
        server.tag = "W/\"server\"";
        remote.synchronize({{id, {first}}});
        QTRY_COMPARE(done.size(), 1);
        QCOMPARE(done.takeFirst().first().value<Remote::Problem>(), Remote::Problem::Preconditions);
        server.redirect = true;
        remote.synchronize({{id, {first}}});
        QTRY_COMPARE(done.size(), 1);
        QCOMPARE(done.takeFirst().first().value<Remote::Problem>(), Remote::Problem::Connection);
        QCOMPARE(server.puts, 0);
    }

    void verifiesServerWithDisposableData() {
        Dav server;
        const auto config = settings();
        Remote remote(config, server);
        QSignalSpy done(&remote, &Remote::finished);
        remote.test();
        QTRY_COMPARE(done.size(), 1);
        QCOMPARE(done.takeFirst().first().value<Remote::Problem>(), Remote::Problem::None);
        QCOMPARE(server.deletes, 1);
        QVERIFY(server.data.isEmpty());
        for (const auto &request : std::as_const(server.requests)) {
            QVERIFY(request.url() != config.document());
            QVERIFY(request.url().fileName().startsWith("videre-probe-"));
        }
        server.ignoreConditions = true;
        remote.test();
        QTRY_COMPARE(done.size(), 1);
        QCOMPARE(done.takeFirst().first().value<Remote::Problem>(), Remote::Problem::Preconditions);
        QCOMPARE(server.deletes, 2);
        QVERIFY(server.data.isEmpty());
    }
};

QTEST_GUILESS_MAIN(SyncTest)
#include "sync_test.moc"
