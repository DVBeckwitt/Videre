#include "feeds.h"

#include <QCryptographicHash>
#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QPointer>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <QThreadPool>
#include <QNetworkProxy>
#include <utility>
#include <cstring>

using namespace videre;
using namespace videre::community;

namespace {

const auto video = List::Aislist;
const auto music = List::Aimusic;
const QByteArray tag = R"(W/"fixture")";

QByteArray payload(List list, int version) {
    const QJsonObject tier{{"ids", QJsonArray{}}, {"handles", QJsonArray{}}};
    const QJsonObject object{{"schema", 1},
                             {"list", list == video ? "aislist" : "aimusic"},
                             {"version", version},
                             {"block", tier},
                             {"warn", tier}};
    return QJsonDocument(object).toJson(QJsonDocument::Compact) + QByteArray(4096, ' ');
}

std::optional<Manifest> testManifest(const QByteArray &envelope, List list) {
    if (envelope != "one" && envelope != "two" && envelope != "conflict")
        return {};
    Manifest manifest;
    manifest.version = envelope == "one" ? 1 : 2;
    manifest.generatedAt = QDateTime::fromMSecsSinceEpoch(1700000000000, Qt::UTC);
    auto bytes = payload(list, manifest.version);
    if (envelope == "conflict")
        bytes.append(' ');
    manifest.size = bytes.size();
    manifest.hash = QCryptographicHash::hash(bytes, QCryptographicHash::Sha256).toHex();
    return manifest;
}

class Reply final : public QNetworkReply {
  public:
    Reply(const QNetworkRequest &request, QObject *parent) : QNetworkReply(parent) {
        setOperation(QNetworkAccessManager::GetOperation);
        setUrl(request.url());
        setRequest(request);
        open(ReadOnly | Unbuffered);
    }

    void respond(int status, const QByteArray &body = {}, const QByteArray &etag = {}) {
        if (isFinished())
            return;
        setAttribute(QNetworkRequest::HttpStatusCodeAttribute, status);
        if (!etag.isEmpty())
            setRawHeader("ETag", etag);
        data = body;
        emit metaDataChanged();
        if (isFinished())
            return;
        if (!data.isEmpty())
            emit readyRead();
        if (isFinished())
            return;
        setFinished(true);
        emit finished();
    }

    void headersOnly(int status, const QByteArray &header = {}, const QByteArray &value = {}) {
        setAttribute(QNetworkRequest::HttpStatusCodeAttribute, status);
        if (!header.isEmpty())
            setRawHeader(header, value);
        emit metaDataChanged();
    }

    void abort() override {
        if (isFinished())
            return;
        setError(OperationCanceledError, "cancelled");
        setFinished(true);
        emit finished();
    }

    qint64 bytesAvailable() const override { return data.size() - offset + QNetworkReply::bytesAvailable(); }

  protected:
    qint64 readData(char *destination, qint64 capacity) override {
        const auto count = qMin<qint64>(capacity, data.size() - offset);
        if (count <= 0)
            return -1;
        std::memcpy(destination, data.constData() + offset, size_t(count));
        offset += count;
        return count;
    }

  private:
    QByteArray data;
    qint64 offset = 0;
};

class Client final : public QNetworkAccessManager {
  public:
    QList<QNetworkRequest> requests;
    QPointer<Reply> pending;

  protected:
    QNetworkReply *createRequest(Operation operation, const QNetworkRequest &request, QIODevice *) override {
        if (operation != GetOperation)
            qFatal("Unexpected list request");
        requests.append(request);
        pending = new Reply(request, this);
        return pending;
    }
};

struct Fixture {
    QTemporaryDir root;
    Store store{root.path()};
    Client client;
    Feeds feeds{store, nullptr, &client, testManifest};
    QSignalSpy failures{&feeds, &Feeds::failed};

    QString cache() const { return store.profileDir() + "/community-lists/aislist.bin"; }

    void populate(const QByteArray &etag = tag) {
        feeds.setEnabled(video, true);
        QTRY_COMPARE(client.requests.size(), 1);
        client.pending->respond(200, "two", etag);
        QCOMPARE(client.requests.size(), 2);
        client.pending->respond(200, payload(video, 2));
        QTRY_VERIFY(!feeds.busy(video));
        QVERIFY(feeds.snapshot(video));
        QCOMPARE(feeds.snapshot(video)->version, 2);
        QVERIFY(failures.isEmpty());
    }
};

QByteArray readFile(const QString &fileName) {
    QFile file(fileName);
    return file.open(QIODevice::ReadOnly) ? file.readAll() : QByteArray{};
}

}

class FeedsTest final : public QObject {
    Q_OBJECT

  private slots:
    void consentAndConditionalChecks() {
        Fixture f;
        f.feeds.refresh(video, true);
        QVERIFY(!f.feeds.busy(video));
        QVERIFY(f.client.requests.isEmpty());
        const auto before = f.store.exportProfile();
        f.populate();
        QCOMPARE(f.store.exportProfile(), before);
        QVERIFY(!f.feeds.snapshot(music));
        const auto saved = readFile(f.cache());
        QVERIFY(!saved.isEmpty() && saved.size() < payload(video, 2).size());
        QVERIFY(!(QFileInfo(f.cache()).permissions() & (QFileDevice::ReadGroup | QFileDevice::ReadOther)));
        QCOMPARE(f.client.requests.first().url(),
                 QUrl("https://ailist.flow-tube.org/v1/aislist/manifest.json"));
        QCOMPARE(f.client.requests.last().url(),
                 QUrl("https://ailist.flow-tube.org/v1/aislist/snapshot/2.json"));
        for (const auto &request : std::as_const(f.client.requests)) {
            QVERIFY(!request.hasRawHeader("Authorization") && !request.hasRawHeader("Cookie"));
            QVERIFY(!request.hasRawHeader("If-None-Match"));
            QCOMPARE(request.attribute(QNetworkRequest::CookieLoadControlAttribute).toInt(),
                     int(QNetworkRequest::Manual));
            QCOMPARE(request.attribute(QNetworkRequest::RedirectPolicyAttribute).toInt(),
                     int(QNetworkRequest::ManualRedirectPolicy));
            QCOMPARE(request.rawHeader("Accept-Encoding"), QByteArray("identity"));
            QCOMPARE(request.rawHeader("Accept"), QByteArray("application/json"));
        }

        f.feeds.refresh(video);
        QCOMPARE(f.client.requests.size(), 2);
        f.feeds.refresh(video, true);
        f.feeds.refresh(video, true);
        QCOMPARE(f.client.requests.size(), 3);
        QCOMPARE(f.client.requests.last().rawHeader("If-None-Match"), tag);
        f.client.pending->respond(304);
        QVERIFY(!f.feeds.busy(video));
        QCOMPARE(readFile(f.cache()), saved);
        f.feeds.refresh(video, true);
        f.client.pending->respond(200, "two");
        QCOMPARE(f.client.requests.size(), 4);
        QCOMPARE(readFile(f.cache()), saved);
        QVERIFY(f.failures.isEmpty());
    }

    void rejectsRollbackAndInvalidValidators() {
        Fixture f;
        f.populate("unquoted");
        const auto saved = readFile(f.cache());
        for (const auto *body : {"one", "conflict", "invalid"}) {
            const auto before = f.client.requests.size();
            f.feeds.refresh(video, true);
            QVERIFY(!f.client.requests.last().hasRawHeader("If-None-Match"));
            f.client.pending->respond(200, body);
            QVERIFY(!f.feeds.busy(video));
            QCOMPARE(f.client.requests.size(), before + 1);
            QCOMPARE(readFile(f.cache()), saved);
            QVERIFY(f.feeds.snapshot(video));
            QCOMPARE(f.feeds.snapshot(video)->version, 2);
        }
        QCOMPARE(f.failures.size(), 3);
        f.feeds.refresh(video);
        QCOMPARE(f.client.requests.size(), 5);
    }

    void incognitoReadsVerifiedLocalCopyOnly() {
        Fixture f;
        f.populate();
        f.feeds.setEnabled(video, false);
        QVERIFY(!f.feeds.snapshot(video));
        f.store.setSetting("incognito", true);
        f.feeds.setEnabled(video, true);
        QTRY_VERIFY(!f.feeds.busy(video));
        QVERIFY(f.feeds.snapshot(video));
        QCOMPARE(f.feeds.snapshot(video)->version, 2);
        f.feeds.refresh(video, true);
        QCOMPARE(f.client.requests.size(), 2);
        f.feeds.setEnabled(video, false);
        QFile damaged(f.cache());
        QVERIFY(damaged.open(QIODevice::Append));
        QCOMPARE(damaged.write("trailing"), 8);
        damaged.close();
        f.feeds.setEnabled(video, true);
        QTRY_VERIFY(!f.feeds.busy(video));
        QVERIFY(!f.feeds.snapshot(video));
        QCOMPARE(f.client.requests.size(), 2);
    }

    void cancellationAndProfileIsolation() {
        Fixture f;
        f.feeds.setEnabled(video, true);
        QTRY_COMPARE(f.client.requests.size(), 1);
        auto *first = f.client.pending.data();
        f.feeds.setEnabled(video, false);
        QVERIFY(first->isFinished());
        QVERIFY(!f.feeds.busy(video));
        f.feeds.setEnabled(music, true);
        QTRY_COMPARE(f.client.requests.size(), 2);
        QCOMPARE(f.client.requests.last().url(),
                 QUrl("https://ailist.flow-tube.org/v1/aimusic/manifest.json"));
        f.client.pending->respond(200, "one");
        QCOMPARE(f.client.requests.size(), 3);
        auto *second = f.client.pending.data();
        f.store.setSetting("incognito", true);
        QVERIFY(second->isFinished());
        QVERIFY(!f.feeds.busy(music));
        f.store.setSetting("incognito", false);
        QTRY_COMPARE(f.client.requests.size(), 4);
        auto *third = f.client.pending.data();
        QVERIFY(f.store.switchProfile(f.store.addProfile("Other")));
        QVERIFY(third->isFinished());
        f.feeds.refresh(music, true);
        QVERIFY(!f.feeds.busy(music));
        QVERIFY(!f.feeds.snapshot(music));
        QCOMPARE(f.client.requests.size(), 4);
        QVERIFY(f.failures.isEmpty());
    }

    void honorsProxyAndInvalidatesInFlight() {
        Fixture f;
        f.store.setSetting("network/proxyEnabled", true);
        f.feeds.setEnabled(video, true);
        QTRY_COMPARE(f.client.requests.size(), 1);
        QCOMPARE(f.client.proxy().type(), QNetworkProxy::Socks5Proxy);
        QCOMPARE(f.client.proxy().port(), 9050);
        auto *reply = f.client.pending.data();
        f.store.setSetting("network/proxyHost", "invalid host");
        QVERIFY(reply->isFinished());
        QTRY_COMPARE(f.failures.size(), 1);
        QCOMPARE(f.client.requests.size(), 1);
        QVERIFY(!f.feeds.busy(video));
    }

    void refusesWithoutBodyAndRespectsServerBackoff() {
        Fixture f;
        f.feeds.setEnabled(video, true);
        QTRY_COMPARE(f.client.requests.size(), 1);
        f.client.pending->headersOnly(403);
        QVERIFY(!f.feeds.busy(video));
        f.feeds.refresh(video, true);
        f.client.pending->headersOnly(200, "WWW-Authenticate", "Basic");
        QVERIFY(!f.feeds.busy(video));
        f.feeds.refresh(video, true);
        f.client.pending->headersOnly(429, "Retry-After", "7200");
        QVERIFY(!f.feeds.busy(video));
        QCOMPARE(f.failures.size(), 3);
        f.feeds.refresh(video, true);
        f.feeds.setEnabled(video, false);
        f.feeds.setEnabled(video, true);
        QTRY_VERIFY(!f.feeds.busy(video));
        QCOMPARE(f.client.requests.size(), 3);
        QVERIFY(f.store.switchProfile(f.store.addProfile("Other")));
        f.feeds.refresh(video, true);
        QCOMPARE(f.client.requests.size(), 3);
    }

    void repairsEvictedCacheAfterConditionalCheck() {
        Fixture f;
        f.populate();
        f.feeds.refresh(video, true);
        QCOMPARE(f.client.requests.last().rawHeader("If-None-Match"), tag);
        QVERIFY(QFile::remove(f.cache()));
        f.client.pending->respond(304);
        QCOMPARE(f.failures.size(), 1);
        QVERIFY(f.feeds.snapshot(video));
        QVERIFY(!QFileInfo::exists(f.cache()));
        f.feeds.refresh(video, true);
        QVERIFY(!f.client.requests.last().hasRawHeader("If-None-Match"));
        f.client.pending->respond(200, "two", tag);
        QCOMPARE(f.client.requests.size(), 5);
        f.client.pending->respond(200, payload(video, 2));
        QTRY_VERIFY(!f.feeds.busy(video));
        QVERIFY(!readFile(f.cache()).isEmpty());
        QCOMPARE(f.failures.size(), 1);
    }

    void invalidResponsesNeverPublish() {
        Fixture f;
        f.feeds.setEnabled(video, true);
        QTRY_COMPARE(f.client.requests.size(), 1);
        f.client.pending->respond(302);
        f.feeds.refresh(video, true);
        f.client.pending->respond(304);
        f.feeds.refresh(video, true);
        f.client.pending->respond(200, QByteArray(manifestLimit + 1, 'x'));
        f.feeds.refresh(video, true);
        f.client.pending->respond(200, "two");
        auto invalid = payload(video, 2);
        invalid[4] = 'X';
        f.client.pending->respond(200, invalid);
        QTRY_VERIFY(!f.feeds.busy(video));
        QCOMPARE(f.failures.size(), 4);
        QVERIFY(!f.feeds.snapshot(video));
        QVERIFY(!QFileInfo::exists(f.cache()));
    }

    void cancelWhileVerifying() {
        Fixture f;
        f.feeds.setEnabled(video, true);
        QTRY_COMPARE(f.client.requests.size(), 1);
        f.client.pending->respond(200, "two");
        f.client.pending->respond(200, payload(video, 2));
        QVERIFY(f.feeds.busy(video));
        f.feeds.setEnabled(video, false);
        QThreadPool::globalInstance()->waitForDone();
        QCoreApplication::processEvents();
        QVERIFY(!f.feeds.snapshot(video));
        QVERIFY(!QFileInfo::exists(f.cache()));
        QVERIFY(f.failures.isEmpty());
    }
};

QTEST_GUILESS_MAIN(FeedsTest)
#include "feeds_test.moc"
