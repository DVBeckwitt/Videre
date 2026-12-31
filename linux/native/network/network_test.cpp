#include "core/modules.h"
#include "network/network.h"
#include "network/session_vault.h"
#include "network/transport.h"
#include <QUrlQuery>

#include <QApplication>
#include <QBuffer>
#include <QCheckBox>
#include <QComboBox>
#include <QDateTime>
#include <QDialog>
#include <QDialogButtonBox>
#include <QElapsedTimer>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLocale>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QPushButton>
#include <QScopeGuard>
#include <QSignalSpy>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>
#include <algorithm>
#include <memory>

using namespace videre;

namespace {
const QString videoId = "QAfixture01";

MediaItem recording(bool music = false) {
    MediaItem item;
    item.id = videoId;
    item.title = "Fixture";
    item.kind = music ? Kind::Song : Kind::Video;
    item.isPublic = true;
    return item;
}

QByteArray response(const QByteArray &body, const QByteArray &type = "application/json") {
    return "HTTP/1.1 200 OK\r\nContent-Type: " + type +
           "\r\nConnection: close\r\nContent-Length: " + QByteArray::number(body.size()) + "\r\n\r\n" + body;
}

QByteArray metadata(bool listed = true, bool playable = true) {
    QJsonObject json{{"videoId", videoId}, {"title", "Fixture"}, {"isListed", listed}, {"lengthSeconds", 60}};
    if (playable) {
        json["formatStreams"] = QJsonArray{QJsonObject{{"type", "video/mp4"},
                                                       {"url", "/videoplayback?itag=18"},
                                                       {"itag", "18"},
                                                       {"resolution", "360p"}}};
    }
    return response(QJsonDocument(json).toJson(QJsonDocument::Compact));
}

QByteArray discoveryListing(const QString &title, bool channel = false, bool listed = true) {
    const QJsonArray rows{QJsonObject{{"videoId", videoId},
                                      {"title", title},
                                      {"authorId", "UCfixture"},
                                      {"author", "Fixture artist"},
                                      {"lengthSeconds", 80},
                                      {"isListed", listed},
                                      {"genre", "Music"}}};
    const auto page = channel ? QJsonDocument(QJsonObject{{"videos", rows}, {"continuation", "next"}})
                              : QJsonDocument(rows);
    return response(page.toJson(QJsonDocument::Compact));
}

Query discoveryQuery(QueryType type = QueryType::Popular) {
    Query query;
    query.type = type;
    query.options.insert("discoveryCache", true);
    if (type == QueryType::Channel) {
        query.id = "UCfixture";
        query.instanceId = "a";
        query.options["tab"] = "videos";
        query.options["sort"] = "newest";
    }
    return query;
}

class Site final : public QTcpServer {
  public:
    Site() {
        setProxy(QNetworkProxy::NoProxy);
        if (!listen(QHostAddress::LocalHost))
            qFatal("Could not bind loopback fixture.");
        connect(this, &QTcpServer::newConnection, this, [this] {
            while (auto *socket = nextPendingConnection()) {
                connect(socket, &QTcpSocket::readyRead, this, [this, socket] {
                    const auto index = socket->peek(65536).indexOf("\r\n\r\n");
                    if (index < 0)
                        return;
                    requests.append(socket->readAll());
                    if (!answer.isEmpty())
                        socket->write(answer);
                    if (!stall)
                        socket->disconnectFromHost();
                });
                connect(socket, &QTcpSocket::disconnected, this, [this] { ++closed; });
            }
        });
    }
    Instance instance(const QString &id, int backup = 0) const {
        QJsonObject options;
        if (backup)
            options = {{"musicBackup", backup}, {"watchBackup", backup}};
        return {id, id, QUrl("http://127.0.0.1:" + QString::number(serverPort())), options};
    }
    QByteArray answer = metadata();
    QList<QByteArray> requests;
    bool stall = false;
    int closed = 0;
};

class NoVault final : public SessionVault {
  public:
    void request(Action, const QString &, const QString &, const QByteArray &, QObject *, Completion) override {
        QFAIL("Public browsing and route repair must not access the desktop keyring.");
    }
};

class SponsorManager final : public QNetworkAccessManager {
  public:
    QList<QNetworkRequest> requests;
    int status = 200;
    QByteArray body = "[]";
    QByteArray contentType = "application/json";
    bool stall = false;
    bool retryAfter = false;
    int aborted = 0;

  private:
    QNetworkReply *createRequest(Operation operation, const QNetworkRequest &request, QIODevice *data) override;
};

class SponsorReply final : public QNetworkReply {
  public:
    SponsorReply(SponsorManager &manager, const QNetworkRequest &request)
        : QNetworkReply(&manager), aborted(manager.aborted) {
        setUrl(request.url());
        setRequest(request);
        setAttribute(QNetworkRequest::HttpStatusCodeAttribute, manager.status);
        setRawHeader("Content-Type", manager.contentType);
        setHeader(QNetworkRequest::ContentLengthHeader, manager.body.size());
        if (manager.retryAfter)
            setRawHeader("Retry-After", "60");
        buffer.setData(manager.body);
        buffer.open(ReadOnly);
        open(ReadOnly | Unbuffered);
        QTimer::singleShot(0, this, [this, stall = manager.stall] {
            if (isFinished())
                return;
            emit metaDataChanged();
            if (stall || isFinished())
                return;
            emit readyRead();
            if (!isFinished()) {
                setFinished(true);
                emit finished();
            }
        });
    }

    void abort() override {
        if (isFinished())
            return;
        ++aborted;
        setError(OperationCanceledError, "Cancelled");
        setFinished(true);
        emit finished();
    }
    qint64 bytesAvailable() const override { return buffer.bytesAvailable() + QNetworkReply::bytesAvailable(); }

  private:
    qint64 readData(char *data, qint64 size) override { return buffer.read(data, size); }
    QBuffer buffer;
    int &aborted;
};

QNetworkReply *SponsorManager::createRequest(Operation operation, const QNetworkRequest &request,
                                             QIODevice *data) {
    if (operation != GetOperation || data)
        QTest::qFail("Expected a read-only SponsorBlock lookup", __FILE__, __LINE__);
    requests.append(request);
    return new SponsorReply(*this, request);
}

struct SponsorFixture {
    QTemporaryDir root;
    Site site;
    Store store{root.path()};
    NoVault vault;
    SponsorManager sponsor;
    std::unique_ptr<App> app = std::make_unique<App>(store);
    QSignalSpy resolved{app.get(), &App::resolved};
    MediaItem item = recording(true);

    SponsorFixture() {
        store.setInstances({site.instance("a")});
        store.setSetting("sponsorBlock", true);
        item.instanceId = "a";
        item.extra["downloadSponsorCategories"] = QJsonArray{"sponsor", "music_offtopic"};
        site.answer = response(R"({
            "videoId":"QAfixture01","title":"Fixture","isListed":true,"lengthSeconds":60,
            "adaptiveFormats":[{"type":"audio/mp4","url":"/videoplayback?itag=140","bitrate":128000}]
        })");
        installNetworkWithVault(*app, vault, Transport::deadlineMs, &sponsor);
    }

    Source source() const { return resolved.first().at(1).value<Source>(); }

    void checkRejected() const {
        const auto rejected = source();
        QVERIFY(!rejected.error.isEmpty());
        QVERIFY(!rejected.lease);
        QVERIFY(rejected.url.isEmpty());
        QVERIFY(rejected.audioUrl.isEmpty());
        QVERIFY(rejected.formats.isEmpty());
        QVERIFY(!rejected.extra.contains("downloadSponsorSegments"));
    }
};

struct Fixture {
    QTemporaryDir root;
    Site primary, first, last;
    Store store{root.path()};
    App app{store};
    QSignalSpy resolved{&app, &App::resolved};
    QSignalSpy queries{&app, &App::queryFinished};
    Fixture() {
        store.setInstances({primary.instance("a"), first.instance("b", 1), last.instance("c", 2)});
        installNetwork(app);
    }
    Source source() const { return resolved.first().at(1).value<Source>(); }

    Result browse(Query query, bool preview = false) {
        if (preview)
            query.options.insert("cacheOnly", true);
        const auto id = app.query(query);
        if (!queries.wait() || queries.last().first().toULongLong() != id) {
            QTest::qFail("Missing catalog response", __FILE__, __LINE__);
            return {};
        }
        return queries.last().at(1).value<Result>();
    }
};
}

class NetworkTest final : public QObject {
    Q_OBJECT
  private slots:
    void refusalWithSilentBody_data() {
        QTest::addColumn<QByteArray>("delay");
        QTest::newRow("seconds") << QByteArray("60");
        const auto until = QDateTime::currentDateTimeUtc().addSecs(60);
        QTest::newRow("HTTP date")
            << QLocale::c().toString(until, "ddd, dd MMM yyyy HH:mm:ss 'GMT'").toLatin1();
    }

    void refusalWithSilentBody() {
        QFETCH(QByteArray, delay);
        Site site;
        site.stall = true;
        site.answer = "HTTP/1.1 503 Unavailable\r\nRetry-After: " + delay + "\r\nContent-Length: 12\r\n\r\n";
        const auto instance = site.instance("a");
        Transport transport;
        QNetworkAccessManager manager;
        manager.setProxy(QNetworkProxy::NoProxy);
        QList<Response> results;
        auto receive = [&](quint64, const Response &result) { results.append(result); };
        const auto url = instance.url.resolved(QUrl("/api/v1/popular"));
        transport.get(1, manager, instance, url, {}, false, false, 500, receive);
        QTRY_COMPARE(results.size(), 1);
        QVERIFY(!results.first().retryable);
        transport.get(2, manager, instance, url, {}, false, false, 500, receive);
        QTRY_COMPARE(results.size(), 2);
        QVERIFY(results.last().cooldown);
        QCOMPARE(site.requests.size(), 1);
    }

    void oversizedArtworkIsRefusedBeforeBodyArrives() {
        Site site;
        site.stall = true;
        site.answer = "HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\nContent-Length: 8388608\r\n\r\n";
        const auto instance = site.instance("a");
        Transport transport;
        QNetworkAccessManager manager;
        manager.setProxy(QNetworkProxy::NoProxy);
        QList<Response> results;
        transport.get(1, manager, instance, instance.url, {}, false, true, 1000,
                      [&](quint64, const Response &result) { results.append(result); });
        QTRY_COMPARE(results.size(), 1);
        QVERIFY(!results.first().error.isEmpty());
        QVERIFY(!results.first().retryable);
        QTRY_COMPARE(site.closed, 1);
    }

    void cooldownSurvivesPreferenceChangesAndStaysOnItsOrigin() {
        Fixture f;
        f.primary.answer = "HTTP/1.1 503 Unavailable\r\nRetry-After: 60\r\nContent-Length: 0\r\n\r\n";
        f.app.resolve(recording(), false);
        QVERIFY(f.resolved.wait());
        f.store.setSetting("network/language", "fr");
        f.primary.answer = metadata();
        f.app.resolve(recording(), false);
        QVERIFY(f.resolved.wait());
        QVERIFY(!f.resolved.last().at(1).value<Source>().error.isEmpty());
        QCOMPARE(f.primary.requests.size(), 1);
        QVERIFY(f.first.requests.isEmpty());
        f.store.setInstances({f.first.instance("a")});
        f.app.resolve(recording(), false);
        QVERIFY(f.resolved.wait());
        QVERIFY(f.resolved.last().at(1).value<Source>().error.isEmpty());
        QCOMPARE(f.first.requests.size(), 1);
    }

    void qualitySettingsReachWatchAndMusic() {
        Fixture f;
        f.primary.answer = response(R"({
            "videoId":"QAfixture01","title":"Fixture","isListed":true,"lengthSeconds":60,
            "formatStreams":[
                {"type":"video/mp4","url":"/videoplayback?itag=22","resolution":"720p"},
                {"type":"video/mp4","url":"/videoplayback?itag=18","resolution":"360p"}],
            "adaptiveFormats":[
                {"type":"audio/mp4","url":"/videoplayback?itag=141","bitrate":192000},
                {"type":"audio/mp4","url":"/videoplayback?itag=140","bitrate":64000}]
        })");
        f.store.setSetting("network/videoHeight", 360);
        f.store.setSetting("network/audioKbps", 96);
        f.app.resolve(recording(), false);
        f.app.resolve(recording(true), true);
        QTRY_COMPARE(f.resolved.size(), 2);
        for (const auto &result : std::as_const(f.resolved)) {
            const auto source = result.at(1).value<Source>();
            QVERIFY2(source.error.isEmpty(), qPrintable(source.error));
            QCOMPARE(source.formats.size(), 4);
            const auto &initial =
                source.item.kind == Kind::Song ? source.formats.last() : source.formats.at(1);
            QCOMPARE(initial.label, source.item.kind == Kind::Song ? "64 kb/s" : "360p");
            QCOMPARE(source.url, initial.url);
        }
        QCOMPARE(f.primary.requests.size(), 1);
        QVERIFY(f.first.requests.isEmpty());
        QVERIFY(f.last.requests.isEmpty());
    }

    void audioDownloadQuality_data() {
        QTest::addColumn<QJsonValue>("requested");
        QTest::addColumn<bool>("audioOnly");
        QTest::addColumn<bool>("download");
        QTest::addColumn<int>("expected");
        QTest::newRow("low") << QJsonValue(64) << true << true << 64;
        QTest::newRow("medium") << QJsonValue(128) << true << true << 128;
        QTest::newRow("remote-only") << QJsonValue(QJsonValue::Undefined) << true << true << 192;
        QTest::newRow("unsupported") << QJsonValue(96) << true << true << 192;
        QTest::newRow("data-saver") << QJsonValue(-1) << true << true << 192;
        QTest::newRow("fraction") << QJsonValue(64.5) << true << true << 192;
        QTest::newRow("string") << QJsonValue("128") << true << true << 192;
        QTest::newRow("video-download") << QJsonValue(64) << false << true << 192;
        QTest::newRow("music-playback") << QJsonValue(128) << true << false << 64;
    }

    void audioDownloadQuality() {
        QFETCH(QJsonValue, requested);
        QFETCH(bool, audioOnly);
        QFETCH(bool, download);
        QFETCH(int, expected);
        Fixture f;
        f.primary.answer = response(R"({
            "videoId":"QAfixture01","title":"Fixture","isListed":true,"lengthSeconds":60,
            "downloadAudioKbps":64,
            "adaptiveFormats":[
                {"type":"video/mp4","url":"/video.mp4","resolution":"720p"},
                {"type":"audio/mp4","url":"/high.m4a","bitrate":192000,"audioTrack":{"id":"en.1"}},
                {"type":"audio/mp4","url":"/dub.m4a","bitrate":128000,"audioTrack":{"id":"de.1"}},
                {"type":"audio/mp4","url":"/mid.m4a","bitrate":128000,"audioTrack":{"id":"en.1"}},
                {"type":"audio/mp4","url":"/low.m4a","bitrate":64000,"audioTrack":{"id":"en.1"}}]
        })");
        f.store.setSetting("network/audioKbps", 64);
        auto item = recording(audioOnly);
        item.extra.insert("downloadAudioKbps", requested);
        f.app.resolve(item, audioOnly, download);
        QVERIFY(f.resolved.wait());
        const auto source = f.source();
        QVERIFY2(source.error.isEmpty(), qPrintable(source.error));
        const auto url = audioOnly ? source.url : source.audioUrl;
        const auto track = std::find_if(source.formats.cbegin(), source.formats.cend(),
                                        [&](const Stream &stream) { return stream.url == url; });
        QVERIFY(track != source.formats.cend());
        QCOMPARE(track->language, "en");
        QCOMPARE(track->label, QString("%1 kb/s").arg(expected));
        QVERIFY(!source.item.extra.contains("downloadAudioKbps"));
    }

    void segmentRequestsRespectCategoryConsent() {
        QTemporaryDir root;
        Store store(root.path());
        Source source;
        source.item = recording();
        source.instanceId = "a";
        source.lease = std::make_shared<int>(0);
        Query query;
        query.type = QueryType::SponsorSegments;
        query.id = videoId;
        const auto url = [&] { return sponsorSegmentUrl(query, source, store); };
        QVERIFY(url().isEmpty());
        store.setSetting("sponsorBlock", true);
        const auto requested = [&](const QUrl &request) {
            const auto value = QUrlQuery(request).queryItemValue("categories", QUrl::FullyDecoded);
            return QJsonDocument::fromJson(value.toUtf8()).array();
        };
        QCOMPARE(requested(url()), QJsonArray{"sponsor"});
        query.options["categories"] = QJsonArray{"sponsor", "music_offtopic"};
        QCOMPARE(requested(url()), query.options.value("categories").toArray());
        query.options["categories"] = QJsonArray{"intro", "music_offtopic"};
        QVERIFY(url().isEmpty());
        store.setSetting("sponsorBlockPolicies", QVariantMap{{"intro", "prompt"}, {"sponsor", "off"}});
        const auto approved = url();
        QCOMPARE(approved.adjusted(QUrl::RemoveQuery), QUrl("https://sponsor.ajay.app/api/skipSegments"));
        QCOMPARE(QUrlQuery(approved).queryItems().size(), 2);
        QCOMPARE(QUrlQuery(approved).queryItemValue("videoID"), videoId);
        QCOMPARE(requested(approved), query.options.value("categories").toArray());
        query.options["categories"] = QJsonArray{"sponsor"};
        QVERIFY(url().isEmpty());
        query.options["categories"] = QJsonArray{"intro", "invalid"};
        QVERIFY(url().isEmpty());
        query.options["categories"] = QJsonArray{};
        QVERIFY(url().isEmpty());
        query.options["categories"] = QJsonArray{"intro"};
        source.item = recording(true);
        QCOMPARE(requested(url()), QJsonArray{"intro"});
        store.setSetting("incognito", true);
        QVERIFY(url().isEmpty());
        store.setSetting("incognito", false);
        source.item.live = true;
        QVERIFY(url().isEmpty());
        source.item.live = false;
        source.item.isPublic = false;
        QVERIFY(url().isEmpty());
        source.item = recording();
        source.item.kind = Kind::Episode;
        QVERIFY(url().isEmpty());
        source.item = recording();
        source.lease.reset();
        QVERIFY(url().isEmpty());
    }

    void segmentRequestsRequirePublicOriginAndBooleanConsent_data() {
        QTest::addColumn<QJsonObject>("markers");
        QTest::addColumn<QJsonValue>("consent");
        QTest::newRow("account") << QJsonObject{{"authenticated", true}} << QJsonValue(true);
        QTest::newRow("malformed-account") << QJsonObject{{"authenticated", "true"}} << QJsonValue(true);
        QTest::newRow("unlisted") << QJsonObject{{"isListed", false}} << QJsonValue(true);
        QTest::newRow("malformed-listed") << QJsonObject{{"isListed", 0}} << QJsonValue(true);
        QTest::newRow("text-off") << QJsonObject{} << QJsonValue("off");
        QTest::newRow("text-true") << QJsonObject{} << QJsonValue("true");
        QTest::newRow("number") << QJsonObject{} << QJsonValue(1);
    }

    void segmentRequestsRequirePublicOriginAndBooleanConsent() {
        QFETCH(QJsonObject, markers);
        QFETCH(QJsonValue, consent);
        QTemporaryDir root;
        Store store(root.path());
        store.setSetting("sponsorBlock", consent.toVariant());
        Query query;
        query.type = QueryType::SponsorSegments;
        query.id = videoId;
        for (bool music : {false, true}) {
            Source source;
            source.item = recording(music);
            source.item.instanceId = source.instanceId = "a";
            source.item.extra = markers;
            source.lease = std::make_shared<int>(0);
            QVERIFY(sponsorSegmentUrl(query, source, store).isEmpty());
        }
    }

    void downloadSponsorResults_data() {
        QTest::addColumn<bool>("perBatch");
        QTest::addColumn<bool>("video");
        QTest::addColumn<int>("status");
        QTest::addColumn<QByteArray>("body");
        QTest::addColumn<QJsonArray>("expected");
        const QByteArray body = R"([{"category":"sponsor","actionType":"skip","segment":[1.25,2.5]}])";
        const QJsonArray expected{QJsonObject{{"category", "sponsor"}, {"startMs", 1250}, {"endMs", 2500}}};
        QTest::newRow("saved") << false << false << 200 << body << expected;
        QTest::newRow("batch") << true << false << 200 << body << expected;
        QTest::newRow("standalone-audio") << false << true << 200 << body << expected;
        QTest::newRow("empty") << false << false << 200 << QByteArray("[]") << QJsonArray{};
        QTest::newRow("missing") << true << false << 404 << QByteArray("Not found") << QJsonArray{};
    }

    void downloadSponsorResults() {
        QFETCH(bool, perBatch);
        QFETCH(bool, video);
        QFETCH(int, status);
        QFETCH(QByteArray, body);
        QFETCH(QJsonArray, expected);
        SponsorFixture f;
        if (perBatch) {
            f.store.setSetting("sponsorBlockPolicies", QVariantMap{{"music_offtopic", "off"}});
            f.item.extra["downloadSponsorExplicit"] = true;
            f.item.extra["downloadSponsorCategories"] = QJsonArray{"sponsor"};
        } else {
            f.store.setSetting("downloadRemoveSponsors", true);
        }
        if (video)
            f.item.kind = Kind::Video;
        f.sponsor.status = status;
        f.sponsor.body = body;
        const auto id = f.app->resolve(f.item, true, true);
        QVERIFY(f.resolved.wait());
        QCOMPARE(f.resolved.size(), 1);
        QCOMPARE(f.resolved.first().first().toULongLong(), id);
        const auto source = f.source();
        QVERIFY2(source.error.isEmpty(), qPrintable(source.error));
        QVERIFY(source.lease);
        QCOMPARE(source.url.host(), "127.0.0.1");
        QCOMPARE(source.item.kind, f.item.kind);
        QCOMPARE(source.item.durationMs, 60000);
        QCOMPARE(source.extra.value("downloadSponsorSegments"), QJsonValue(expected));
        QVERIFY(!source.item.extra.contains("downloadSponsorCategories"));
        QVERIFY(!source.item.extra.contains("downloadSponsorExplicit"));
        QCOMPARE(f.site.requests.size(), 1);
        QCOMPARE(f.sponsor.requests.size(), 1);
        const auto &request = f.sponsor.requests.first();
        QCOMPARE(request.url().adjusted(QUrl::RemoveQuery), QUrl("https://sponsor.ajay.app/api/skipSegments"));
        const QUrlQuery query(request.url());
        QCOMPARE(query.queryItems().size(), 2);
        QCOMPARE(query.queryItemValue("videoID"), f.item.id);
        const auto categories = query.queryItemValue("categories", QUrl::FullyDecoded);
        QCOMPARE(QJsonDocument::fromJson(categories.toUtf8()).array(),
                 f.item.extra.value("downloadSponsorCategories").toArray());
        QCOMPARE(request.attribute(QNetworkRequest::RedirectPolicyAttribute).toInt(),
                 int(QNetworkRequest::ManualRedirectPolicy));
        for (const auto control : {QNetworkRequest::CookieLoadControlAttribute,
                                   QNetworkRequest::CookieSaveControlAttribute,
                                   QNetworkRequest::AuthenticationReuseAttribute})
            QCOMPARE(request.attribute(control).toInt(), int(QNetworkRequest::Manual));
        for (const auto *header : {"Cookie", "Authorization", "X-Invidious-Token"})
            QVERIFY(!request.hasRawHeader(header));
    }

    void downloadSponsorInvalidReply_data() {
        QTest::addColumn<int>("status");
        QTest::addColumn<QByteArray>("body");
        QTest::newRow("malformed") << 200 << QByteArray("[");
        QTest::newRow("wrong-shape") << 200 << QByteArray("{}");
        QTest::newRow("mixed") << 200 << QByteArray(R"([
            {"category":"sponsor","actionType":"skip","segment":[1,2]},
            {"category":"sponsor","actionType":"skip","segment":[59,61]}])");
        QTest::newRow("unselected") << 200 << QByteArray(
            R"([{"category":"intro","actionType":"skip","segment":[1,2]}])");
        QTest::newRow("wrong-action") << 200 << QByteArray(
            R"([{"category":"sponsor","actionType":"mute","segment":[1,2]}])");
        QTest::newRow("invalid-duration") << 200 << QByteArray(
            R"([{"category":"sponsor","actionType":"skip","segment":[1,2],"videoDuration":"60"}])");
        QTest::newRow("unavailable") << 503 << QByteArray("[]");
        QTest::newRow("rate-limited-missing") << 404 << QByteArray("[]");
        QTest::newRow("html-missing") << 404 << QByteArray("<html>Sign in</html>");
    }

    void downloadSponsorInvalidReply() {
        QFETCH(int, status);
        QFETCH(QByteArray, body);
        SponsorFixture f;
        f.store.setSetting("downloadRemoveSponsors", true);
        f.sponsor.status = status;
        if (status == 404) {
            if (body.startsWith("<html>"))
                f.sponsor.contentType = "text/html";
            else
                f.sponsor.retryAfter = true;
        }
        f.sponsor.body = body;
        f.app->resolve(f.item, true, true);
        QVERIFY(f.resolved.wait());
        f.checkRejected();
        QCOMPARE(f.sponsor.requests.size(), 1);
        QCOMPARE(f.site.requests.size(), 1);
    }

    void downloadSponsorDenied_data() {
        QTest::addColumn<QString>("reason");
        for (const auto *reason : {"default", "disabled", "prompt", "mismatch", "unknown", "empty",
                                   "malformed", "duplicate", "private", "unlisted", "account", "duration",
                                   "incognito", "malformed-setting", "malformed-batch", "isPrivate",
                                   "visibility", "isUpcoming", "fresh-live", "fresh-upcoming"})
            QTest::newRow(reason) << QString(reason);
    }

    void downloadSponsorDenied() {
        QFETCH(QString, reason);
        SponsorFixture f;
        if (reason == "malformed-setting")
            f.store.setSetting("downloadRemoveSponsors", "true");
        else if (reason != "default" && reason != "malformed-batch")
            f.store.setSetting("downloadRemoveSponsors", true);
        if (reason == "malformed-batch")
            f.item.extra["downloadSponsorExplicit"] = "true";
        if (reason == "disabled")
            f.store.setSetting("sponsorBlock", false);
        if (reason == "prompt")
            f.store.setSetting("sponsorBlockPolicies", QVariantMap{{"sponsor", "prompt"}});
        if (reason == "mismatch")
            f.item.extra["downloadSponsorCategories"] = QJsonArray{"sponsor"};
        if (reason == "unknown")
            f.item.extra["downloadSponsorCategories"] = QJsonArray{"sponsor", "unknown"};
        if (reason == "empty")
            f.item.extra["downloadSponsorCategories"] = QJsonArray{};
        if (reason == "malformed")
            f.item.extra["downloadSponsorCategories"] = "sponsor";
        if (reason == "duplicate")
            f.item.extra["downloadSponsorCategories"] = QJsonArray{"sponsor", "music_offtopic", "sponsor"};
        if (reason == "private")
            f.item.isPublic = false;
        if (reason == "unlisted")
            f.site.answer = metadata(false);
        if (reason == "account")
            f.item.extra["authenticated"] = true;
        if (reason == "isPrivate")
            f.item.extra["isPrivate"] = true;
        if (reason == "visibility")
            f.item.extra["visibility"] = "private";
        if (reason == "isUpcoming")
            f.item.extra["isUpcoming"] = "false";
        if (reason == "fresh-live" || reason == "fresh-upcoming") {
            QJsonObject json{{"videoId", videoId}, {"title", "Fixture"}, {"isListed", true},
                             {"lengthSeconds", 60}, {"adaptiveFormats", QJsonArray{QJsonObject{
                                 {"type", "audio/mp4"}, {"url", "/videoplayback?itag=140"}}}}};
            json[reason == "fresh-live" ? "liveNow" : "isUpcoming"] = "false";
            f.site.answer = response(QJsonDocument(json).toJson(QJsonDocument::Compact));
        }
        if (reason == "duration") {
            f.item.durationMs = 60000;
            f.site.answer = response(R"({"videoId":"QAfixture01","title":"Fixture","isListed":true,
                "adaptiveFormats":[{"type":"audio/mp4","url":"/videoplayback?itag=140","bitrate":128000}]})");
        }
        if (reason == "incognito")
            f.store.setSetting("incognito", true);
        f.app->resolve(f.item, true, true);
        QVERIFY(f.resolved.wait());
        f.checkRejected();
        QVERIFY(f.sponsor.requests.isEmpty());
        QVERIFY(f.site.requests.size() <= 1);
    }

    void noImplicitDownloadSponsorLookup() {
        SponsorFixture f;
        f.store.setSetting("downloadRemoveSponsors", true);
        for (bool download : {false, true}) {
            auto item = f.item;
            if (download)
                item.extra.remove("downloadSponsorCategories");
            f.app->resolve(item, true, download);
            QVERIFY(f.resolved.wait());
            const auto source = f.resolved.last().at(1).value<Source>();
            QVERIFY2(source.error.isEmpty(), qPrintable(source.error));
            QVERIFY(source.lease);
            QVERIFY(!source.extra.contains("downloadSponsorSegments"));
            QVERIFY(f.sponsor.requests.isEmpty());
        }
    }

    void cancelDownloadSponsor_data() {
        QTest::addColumn<QString>("action");
        for (const auto *action : {"cancel", "profile", "teardown", "incognito", "disable", "policy"})
            QTest::newRow(action) << QString(action);
    }

    void cancelDownloadSponsor() {
        QFETCH(QString, action);
        SponsorFixture f;
        f.store.setSetting("downloadRemoveSponsors", true);
        f.sponsor.stall = true;
        const auto id = f.app->resolve(f.item, true, true);
        QTRY_COMPARE(f.sponsor.requests.size(), 1);
        QVERIFY(f.resolved.isEmpty());
        if (action == "cancel")
            f.app->cancel(id);
        else if (action == "profile")
            QVERIFY(f.store.switchProfile(f.store.addProfile("Other")));
        else if (action == "teardown")
            f.app.reset();
        else if (action == "incognito")
            f.store.setSetting("incognito", true);
        else if (action == "disable")
            f.store.setSetting("downloadRemoveSponsors", false);
        else
            f.store.setSetting("sponsorBlockPolicies", QVariantMap{{"sponsor", "prompt"}});
        QTRY_COMPARE(f.sponsor.aborted, 1);
        if (action == "cancel" || action == "profile" || action == "teardown")
            QVERIFY(f.resolved.isEmpty());
        else {
            QCOMPARE(f.resolved.size(), 1);
            f.checkRejected();
        }
        QCOMPARE(f.site.requests.size(), 1);
        QCOMPARE(f.sponsor.requests.size(), 1);
    }

    void cachedDiscovery_data() {
        QTest::addColumn<int>("type");
        QTest::newRow("Home") << int(QueryType::Popular);
        QTest::newRow("Trending") << int(QueryType::Trending);
        QTest::newRow("Music") << int(QueryType::MusicHome);
        QTest::newRow("On-device subscriptions") << int(QueryType::Channel);
    }

    void cachedDiscovery() {
        QFETCH(int, type);
        const auto query = discoveryQuery(QueryType(type));
        const bool channel = query.type == QueryType::Channel;
        Fixture f;
        MediaItem subscription;
        if (channel) {
            subscription.kind = Kind::Channel;
            subscription.id = query.id;
            subscription.isPublic = true;
            subscription.instanceId = "a";
            f.store.save("subscriptions", subscription);
        }
        f.primary.answer = discoveryListing("First", channel);
        QVERIFY(f.browse(query, true).items.isEmpty());
        QVERIFY(f.primary.requests.isEmpty());
        QCOMPARE(f.browse(query).items.size(), 1);
        f.store.setSetting("discoveryCache", true);
        QVERIFY(f.browse(query, true).items.isEmpty());
        QCOMPARE(f.browse(query).items.size(), 1);
        const auto cached = f.browse(query, true);
        QCOMPARE(cached.items.size(), 1);
        QCOMPARE(cached.items.first().title, "First");
        QVERIFY(cached.extra.value("cachedAt").toInteger() > 0);
        QVERIFY(cached.continuation.isEmpty());
        QCOMPARE(f.primary.requests.size(), 2);
        f.primary.answer = discoveryListing("Fresh", channel);
        const auto live = f.browse(query);
        QVERIFY(!live.extra.contains("cachedAt"));
        QCOMPARE(live.items.value(0).title, "Fresh");
        f.primary.answer = f.first.answer = f.last.answer =
            "HTTP/1.1 503 Offline\r\nContent-Length: 0\r\n\r\n";
        const auto offline = f.browse(query);
        QVERIFY(offline.error.isEmpty());
        QCOMPARE(offline.items.value(0).title, "Fresh");
        QVERIFY(!offline.extra.value("refreshError").toString().isEmpty());
        QVERIFY(offline.extra.value("cachedAt").toInteger() > 0);
        QVERIFY(offline.continuation.isEmpty());
        QCOMPARE(offline.instanceId, "a");
        QCOMPARE(f.primary.requests.size(), 4);
        QCOMPARE(f.first.requests.size(), channel ? 0 : 1);
        QCOMPARE(f.last.requests.size(), channel ? 0 : 1);
        if (channel) {
            f.store.remove("subscriptions", subscription);
            QVERIFY(f.browse(query, true).items.isEmpty());
            f.store.save("subscriptions", subscription);
            QVERIFY(f.browse(query, true).items.isEmpty());
        }
    }

    void concurrentDiscoveryFailuresShareOneRequestAndSavedPage() {
        Fixture f;
        f.store.setInstances({f.primary.instance("a")});
        f.store.setSetting("discoveryCache", true);
        const auto query = discoveryQuery();
        f.primary.answer = discoveryListing("Public");
        QCOMPARE(f.browse(query).items.size(), 1);
        f.queries.clear();
        f.primary.answer = "HTTP/1.1 503 Offline\r\nContent-Length: 0\r\n\r\n";
        f.app.query(query);
        f.app.query(query);
        QTRY_COMPARE(f.queries.size(), 2);
        QCOMPARE(f.primary.requests.size(), 2);
        for (const auto &arguments : std::as_const(f.queries)) {
            const auto page = arguments.at(1).value<Result>();
            QCOMPARE(page.items.value(0).title, "Public");
            QVERIFY(page.extra.value("offline").toBool());
        }
    }

    void primaryRefusalDiscardsOlderBackupSnapshot_data() {
        QTest::addColumn<QByteArray>("answer");
        QTest::newRow("refusal") << QByteArray("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n");
        QTest::newRow("challenge") << response("<html>Sign in</html>");
        QTest::newRow("no-store") << discoveryListing("Updated").replace(
            "Content-Type:", "Cache-Control: no-store\r\nContent-Type:");
        QTest::newRow("empty") << response("[]");
        QTest::newRow("private") << discoveryListing("Private", false, false);
    }

    void primaryRefusalDiscardsOlderBackupSnapshot() {
        QFETCH(QByteArray, answer);
        Fixture f;
        f.store.setSetting("discoveryCache", true);
        const auto query = discoveryQuery();
        f.primary.answer = "HTTP/1.1 503 Offline\r\nContent-Length: 0\r\n\r\n";
        f.first.answer = discoveryListing("Backup");
        QCOMPARE(f.browse(query).instanceId, "b");
        QCOMPARE(f.browse(query, true).items.value(0).title, "Backup");
        f.primary.answer = answer;
        f.browse(query);
        QVERIFY(f.browse(query, true).items.isEmpty());
        QCOMPARE(f.first.requests.size(), 1);
        QVERIFY(f.last.requests.isEmpty());
    }

    void cacheOptOutRefusalAndScopeChanges() {
        Fixture f;
        const auto query = discoveryQuery();
        f.store.setSetting("discoveryCache", true);
        f.primary.answer = discoveryListing("Visible");
        QCOMPARE(f.browse(query).items.size(), 1);
        const auto original = f.store.profileId();
        QVERIFY(f.store.switchProfile(f.store.addProfile("Second")));
        f.store.setSetting("discoveryCache", true);
        f.store.setInstances({f.primary.instance("a")});
        QVERIFY(f.browse(query, true).items.isEmpty());
        QVERIFY(f.store.switchProfile(original));
        QCOMPARE(f.browse(query, true).items.size(), 1);
        f.store.setSetting("incognito", true);
        QVERIFY(f.browse(query, true).items.isEmpty());
        f.primary.answer = discoveryListing("Private");
        QCOMPARE(f.browse(query).items.value(0).title, "Private");
        f.store.setSetting("incognito", false);
        QCOMPARE(f.browse(query, true).items.value(0).title, "Visible");
        f.primary.answer = "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n";
        QVERIFY(!f.browse(query).error.isEmpty());
        QVERIFY(f.browse(query, true).items.isEmpty());
        QVERIFY(f.first.requests.isEmpty());
        f.primary.answer = discoveryListing("Listed");
        QCOMPARE(f.browse(query).items.size(), 1);
        f.primary.answer.replace("Content-Type:", "Cache-Control: no-store\r\nContent-Type:");
        QCOMPARE(f.browse(query).items.size(), 1);
        QVERIFY(f.browse(query, true).items.isEmpty());
        f.primary.answer = discoveryListing("Restored");
        QCOMPARE(f.browse(query).items.size(), 1);
        f.store.setSetting("discoveryCache", false);
        f.store.setSetting("discoveryCache", true);
        QVERIFY(f.browse(query, true).items.isEmpty());
        QCOMPARE(f.browse(query).items.size(), 1);
        f.store.setInstances({f.first.instance("a")});
        QVERIFY(f.browse(query, true).items.isEmpty());
        f.store.setInstances({f.primary.instance("a")});
        QVERIFY(f.browse(query, true).items.isEmpty());
    }

    void cacheOnlyNeverDispatchesSensitiveOrUnsupportedQueries() {
        Fixture f;
        f.store.setSetting("discoveryCache", true);
        for (auto type : {QueryType::Search, QueryType::MusicSearch, QueryType::Feed, QueryType::Video,
                          QueryType::Subscriptions, QueryType::SponsorSegments}) {
            auto query = discoveryQuery(type);
            query.text = "Fixture";
            query.id = videoId;
            QVERIFY(f.browse(query, true).items.isEmpty());
        }
        QVERIFY(f.primary.requests.isEmpty());
        QVERIFY(f.first.requests.isEmpty());
        QVERIFY(f.last.requests.isEmpty());
    }

    void sharedRequestThatStartedBeforeConsentDoesNotPopulateCache() {
        Fixture f;
        f.primary.answer.clear();
        f.primary.stall = true;
        const auto query = discoveryQuery();
        f.app.query(query);
        QTRY_COMPARE(f.primary.requests.size(), 1);
        f.store.setSetting("discoveryCache", true);
        f.app.query(query);
        auto *socket = f.primary.findChild<QTcpSocket *>();
        QVERIFY(socket);
        QTimer::singleShot(0, &f.app, [&f, socket] {
            QTimer::singleShot(0, &f.app, [socket] {
                socket->write(discoveryListing("Before opt-in"));
                socket->disconnectFromHost();
            });
        });
        QTRY_COMPARE(f.queries.size(), 2);
        QCOMPARE(f.primary.requests.size(), 1);
        QVERIFY(f.browse(query, true).items.isEmpty());
        QCOMPARE(f.primary.requests.size(), 1);
    }

    void optOutDuringFetchInvalidatesPendingCacheWrite() {
        Fixture f;
        f.store.setSetting("discoveryCache", true);
        f.primary.answer.clear();
        f.primary.stall = true;
        const auto query = discoveryQuery();
        f.app.query(query);
        QTRY_COMPARE(f.primary.requests.size(), 1);
        f.store.setSetting("discoveryCache", false);
        f.store.setSetting("discoveryCache", true);
        auto *socket = f.primary.findChild<QTcpSocket *>();
        QVERIFY(socket);
        socket->write(discoveryListing("Discard"));
        socket->disconnectFromHost();
        QVERIFY(f.queries.wait());
        QCOMPARE(f.queries.last().at(1).value<Result>().items.size(), 1);
        QVERIFY(f.browse(query, true).items.isEmpty());
        QCOMPARE(f.primary.requests.size(), 1);
    }

    void repairStaleProfileThroughAccountsDialog_data() {
        QTest::addColumn<QString>("fault");
        for (const auto *name : {"proxy-port", "proxy-choice", "primary-type", "backup-without-primary"})
            QTest::newRow(name) << QString(name);
    }

    void repairStaleProfileThroughAccountsDialog() {
        QFETCH(QString, fault);
        QTemporaryDir root;
        Site alternate, owner;
        {
            Store saved(root.path());
            auto first = alternate.instance("alternate");
            auto second = owner.instance("owner");
            if (fault == "proxy-port") {
                saved.setSetting("network/proxyPort", 0);
                saved.setSetting("network/proxyEnabled", true);
            } else if (fault == "proxy-choice") {
                saved.setSetting("network/proxyEnabled", "false");
            } else if (fault == "primary-type") {
                second.options.insert("watchPrimary", "true");
            } else {
                first.options.insert("watchBackup", 1);
            }
            saved.setInstances({first, second});
        }

        Store store(root.path());
        NoVault vault;
        App app(store);
        installNetworkWithVault(app, vault, Transport::deadlineMs);
        QSignalSpy pages(&app, &App::queryFinished);
        Query direct;
        direct.type = QueryType::Video;
        direct.id = videoId;
        app.query(direct);
        QVERIFY(pages.wait());
        QVERIFY(!pages.first().at(1).value<Result>().error.isEmpty());
        QVERIFY(alternate.requests.isEmpty());
        QVERIFY(owner.requests.isEmpty());

        bool repaired = false;
        QTimer::singleShot(0, &app, [&] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            QVERIFY(dialog);
            const auto close = qScopeGuard([dialog] {
                if (dialog->isVisible())
                    dialog->reject();
            });
            auto *proxy = dialog->findChild<QCheckBox *>("proxyEnabled");
            auto *primary = dialog->findChild<QComboBox *>("watchPrimary");
            auto *buttons = dialog->findChild<QDialogButtonBox *>();
            QVERIFY(proxy && primary && buttons);
            proxy->setChecked(false);
            const auto index = primary->findData("owner");
            QVERIFY(index > 0);
            primary->setCurrentIndex(index);
            buttons->button(QDialogButtonBox::Save)->click();
            repaired = dialog->result() == QDialog::Accepted;
        });
        emit app.accountsRequested();
        QVERIFY(repaired);
        QVERIFY(alternate.requests.isEmpty());
        QVERIFY(owner.requests.isEmpty());
        owner.answer = discoveryListing("Repaired");
        Query home;
        home.type = QueryType::Popular;
        app.query(home);
        QVERIFY(pages.wait());
        const auto result = pages.last().at(1).value<Result>();
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        QCOMPARE(result.instanceId, "owner");
        QCOMPARE(result.items.value(0).title, "Repaired");
        QCOMPARE(owner.requests.size(), 1);
        QVERIFY(alternate.requests.isEmpty());
    }

    void authenticatedOriginRequiresItsInstanceId() {
        Fixture f;
        auto item = recording();
        item.extra["authenticated"] = true;
        f.app.resolve(item, false);
        QTRY_COMPARE(f.resolved.size(), 1);
        QVERIFY(!f.source().error.isEmpty());
        QVERIFY(f.primary.requests.isEmpty());
    }

    void restrictedProvenanceStaysPinnedAfterPublicMetadataRefresh() {
        for (const auto &field : {QString("authenticated"), QString("isListed")}) {
            Fixture f;
            auto item = recording();
            item.instanceId = "b";
            item.extra[field] = field == "authenticated";
            f.app.resolve(item, false);
            QVERIFY(f.resolved.wait());
            QVERIFY(f.source().error.isEmpty());
            QVERIFY(!f.source().item.isPublic);
            QVERIFY(f.source().extra.value("noRetry").toBool());
            QCOMPARE(f.source().instanceId, "b");
            QVERIFY(f.primary.requests.isEmpty());
            QCOMPARE(f.first.requests.size(), 1);
        }
    }

    void malformedPlaybackOrigin_data() {
        QTest::addColumn<bool>("music");
        QTest::addColumn<bool>("download");
        QTest::addColumn<QJsonObject>("markers");
        QTest::newRow("watch-account") << false << false << QJsonObject{{"authenticated", "true"}};
        QTest::newRow("music-account") << true << false << QJsonObject{{"authenticated", 1}};
        QTest::newRow("download-account") << false << true << QJsonObject{{"authenticated", QJsonValue::Null}};
        QTest::newRow("watch-listed") << false << false << QJsonObject{{"isListed", "false"}};
        QTest::newRow("music-listed") << true << false << QJsonObject{{"isListed", 0}};
        QTest::newRow("download-listed") << true << true << QJsonObject{{"isListed", QJsonValue::Null}};
    }

    void malformedPlaybackOrigin() {
        QFETCH(bool, music);
        QFETCH(bool, download);
        QFETCH(QJsonObject, markers);
        Fixture f;
        auto backup = f.first.instance("b", 1);
        backup.options.insert("downloadBackup", 1);
        f.store.setInstances({f.primary.instance("a"), backup, f.last.instance("c", 2)});
        auto item = recording(music);
        item.instanceId = "b";
        item.extra = markers;
        f.app.resolve(MediaItem::fromJson(item.toJson()), music, download);
        QVERIFY(f.resolved.wait());
        QVERIFY(f.primary.requests.isEmpty());
        QVERIFY(f.last.requests.isEmpty());
        QCOMPARE(f.first.requests.size(), 1);
        const auto source = f.source();
        QVERIFY2(source.error.isEmpty(), qPrintable(source.error));
        QCOMPARE(source.instanceId, "b");
        QVERIFY(!source.item.isPublic);
        QVERIFY(source.extra.value("noRetry").toBool());
        if (markers.contains("authenticated"))
            QVERIFY(source.item.extra.value("authenticated").toBool());
        else
            QVERIFY(!source.item.extra.value("isListed").toBool(true));

        f.first.answer = "HTTP/1.1 503 Offline\r\nContent-Length: 0\r\n\r\n";
        f.app.resolve(item, music, download);
        QVERIFY(f.resolved.wait());
        QVERIFY(!f.resolved.last().at(1).value<Source>().error.isEmpty());
        QCOMPARE(f.first.requests.size(), 2);
        item.instanceId.clear();
        f.app.resolve(item, music, download);
        QVERIFY(f.resolved.wait());
        QVERIFY(!f.resolved.last().at(1).value<Source>().error.isEmpty());
        QCOMPARE(f.first.requests.size(), 2);
        QVERIFY(f.primary.requests.isEmpty());
        QVERIFY(f.last.requests.isEmpty());
    }

    void conflictingDetailPrivacy_data() {
        QTest::addColumn<QJsonObject>("markers");
        QTest::newRow("account-string") << QJsonObject{{"authenticated", "true"}};
        QTest::newRow("account-number") << QJsonObject{{"authenticated", 0}};
        QTest::newRow("account-null") << QJsonObject{{"authenticated", QJsonValue::Null}};
        QTest::newRow("unlisted") << QJsonObject{{"isListed", false}};
        QTest::newRow("listed-string") << QJsonObject{{"isListed", "true"}};
        QTest::newRow("listed-number") << QJsonObject{{"isListed", 0}};
        QTest::newRow("listed-null") << QJsonObject{{"isListed", QJsonValue::Null}};
    }

    void conflictingDetailPrivacy() {
        QFETCH(QJsonObject, markers);
        Fixture f;
        Query query;
        query.type = QueryType::Video;
        query.id = videoId;
        query.instanceId = "b";
        query.options = markers;
        query.options.insert("knownPublic", true);
        query.options.insert("knownPublicId", videoId);
        f.first.answer = "HTTP/1.1 503 Offline\r\nContent-Length: 0\r\n\r\n";
        const auto denied = f.browse(query);
        QVERIFY(!denied.error.isEmpty());
        QVERIFY(f.primary.requests.isEmpty());
        QVERIFY(f.last.requests.isEmpty());
        if (markers.contains("authenticated")) {
            QVERIFY(f.first.requests.isEmpty());
            return;
        }
        QCOMPARE(f.first.requests.size(), 1);
        f.first.answer = metadata();
        const auto result = f.browse(query);
        QVERIFY(result.error.isEmpty());
        QCOMPARE(result.instanceId, "b");
        QCOMPARE(result.items.size(), 1);
        QVERIFY(!result.items.first().isPublic);
        QCOMPARE(f.first.requests.size(), 2);
        QVERIFY(f.primary.requests.isEmpty());
        QVERIFY(f.last.requests.isEmpty());
    }

    void playlistContextStaysLocalOnMatchingPublicMusic() {
        for (const QString &playlist : {QString("PLfixture"), QString("local:my_set"), QString("bad/PL")}) {
            Fixture f;
            auto song = recording(true);
            song.extra = {{"playlistId", playlist}, {"playlistTitle", "Test playlist"}};
            f.app.resolve(song, true);
            QVERIFY(f.resolved.wait());
            const auto source = f.source();
            QVERIFY(source.error.isEmpty());
            const bool allowed = !playlist.contains('/');
            QCOMPARE(source.item.extra.value("playlistId").toString(), allowed ? playlist : QString());
            QCOMPARE(source.item.extra.value("playlistTitle").toString(),
                     allowed ? QString("Test playlist") : QString());
            QCOMPARE(f.primary.requests.size(), 1);
            QVERIFY(!f.primary.requests.first().contains(playlist.toUtf8()));
            QVERIFY(!f.primary.requests.first().contains("playlist"));
        }
        for (bool account : {false, true}) {
            Fixture f;
            f.primary.answer = metadata(account);
            auto song = recording(true);
            song.instanceId = "a";
            song.extra = {
                {"playlistId", "PLfixture"}, {"playlistTitle", "Test playlist"}, {"authenticated", account}};
            f.app.resolve(song, true);
            QVERIFY(f.resolved.wait());
            QVERIFY(f.source().error.isEmpty());
            QVERIFY(!f.source().item.extra.contains("playlistId"));
            QVERIFY(!f.source().item.extra.contains("playlistTitle"));
        }
    }

    void healthyPrimary() {
        Fixture f;
        Query query;
        query.type = QueryType::Video;
        query.id = videoId;
        f.app.query(query);
        f.app.resolve(recording(), false);
        QTRY_COMPARE(f.resolved.size(), 1);
        QTRY_COMPARE(f.queries.size(), 1);
        QCOMPARE(f.primary.requests.size(), 1);
        QCOMPARE(f.first.requests.size(), 0);
        QCOMPARE(f.last.requests.size(), 0);
        QCOMPARE(f.source().instanceId, "a");
        QVERIFY(f.source().error.isEmpty());
        QCOMPARE(f.source().url.host(), "127.0.0.1");
        QVERIFY(f.source().url.port() != f.primary.serverPort());
        QVERIFY(f.source().lease);
    }

    void cancelledSubscriberDoesNotAbortSharedRequest() {
        Fixture f;
        f.primary.stall = true;
        f.primary.answer.clear();
        const auto one = f.app.resolve(recording(), false);
        const auto two = f.app.resolve(recording(), false);
        QTRY_COMPARE(f.primary.requests.size(), 1);
        f.app.cancel(one);
        auto *socket = f.primary.findChild<QTcpSocket *>();
        QVERIFY(socket);
        socket->write(metadata());
        socket->disconnectFromHost();
        QTRY_COMPARE(f.resolved.size(), 1);
        QCOMPARE(f.resolved.first().first().toULongLong(), two);
        QCOMPARE(f.primary.requests.size(), 1);
        QCOMPARE(f.source().instanceId, "a");
    }

    void independentDeadlinesOnSharedConnection() {
        Site site;
        site.answer.clear();
        site.stall = true;
        Transport transport;
        QNetworkAccessManager manager;
        manager.setProxy(QNetworkProxy::NoProxy);
        QHash<quint64, Response> results;
        const auto instance = site.instance("a");
        auto receive = [&](quint64 token, const Response &response) { results.insert(token, response); };
        transport.get(1, manager, instance, instance.url, {}, false, false, 3000, receive);
        transport.get(2, manager, instance, instance.url, {}, false, false, 200, receive);
        QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 1500);
        QVERIFY(results.value(2).retryable);
        QCOMPARE(site.requests.size(), 1);
        QCOMPARE(site.closed, 0);
        auto *socket = site.findChild<QTcpSocket *>();
        QVERIFY(socket);
        socket->write(metadata());
        socket->disconnectFromHost();
        QTRY_COMPARE(results.size(), 2);
        QVERIFY(results.value(1).error.isEmpty());
        QVERIFY(!results.value(1).body.isEmpty());
        QCOMPARE(site.requests.size(), 1);
    }

    void reentrantCancellationDuringCompletion() {
        Site site;
        Transport transport;
        QNetworkAccessManager manager;
        manager.setProxy(QNetworkProxy::NoProxy);
        int count = 0;
        const auto instance = site.instance("a");
        for (int id : {1, 2}) {
            transport.get(id, manager, instance, instance.url, {}, false, false, 3000,
                          [&](quint64 token, const Response &result) {
                              ++count;
                              QVERIFY(result.error.isEmpty());
                              transport.cancel(3 - token);
                          });
        }
        QTRY_COMPARE(count, 1);
        QCOMPARE(site.requests.size(), 1);
    }

    void pinnedRequestsStayOnTheirInstance() {
        Fixture f;
        auto item = recording();
        item.isPublic = false;
        item.instanceId = "b";
        f.first.answer = response("{");
        f.app.resolve(item, false);
        QTRY_COMPARE(f.resolved.size(), 1);
        QVERIFY(!f.source().error.isEmpty());
        QCOMPARE(f.primary.requests.size(), 0);
        QCOMPARE(f.first.requests.size(), 1);
        QCOMPARE(f.last.requests.size(), 0);
        item.instanceId = "removed";
        f.app.resolve(item, false);
        QTRY_COMPARE(f.resolved.size(), 2);
        QCOMPARE(f.primary.requests.size(), 0);
    }

    void publicDetailsRequireTrustedListing_data() {
        QTest::addColumn<bool>("music");
        QTest::addColumn<QString>("origin");
        QTest::addColumn<QString>("listing");
        QTest::addColumn<bool>("knownPublic");
        QTest::addColumn<bool>("success");
        QTest::newRow("Watch") << false << QString("a") << videoId << true << true;
        QTest::newRow("Music") << true << QString("a") << videoId << true << true;
        QTest::newRow("unverified") << false << QString("a") << videoId << false << false;
        QTest::newRow("different id") << false << QString("a") << QString("QAfixture02") << true << false;
        QTest::newRow("missing origin") << false << QString{} << videoId << true << false;
        QTest::newRow("unapproved origin") << false << QString("other") << videoId << true << false;
    }

    void publicDetailsRequireTrustedListing() {
        QFETCH(bool, music);
        QFETCH(QString, origin);
        QFETCH(QString, listing);
        QFETCH(bool, knownPublic);
        QFETCH(bool, success);
        Fixture f;
        if (origin == "other")
            f.store.setInstances(
                {f.first.instance("b"), f.primary.instance("other"), f.last.instance("c", 1)});
        f.primary.answer = f.first.answer = "HTTP/1.1 503 Offline\r\nContent-Length: 0\r\n\r\n";
        Query query;
        query.type = QueryType::Video;
        query.id = videoId;
        query.instanceId = origin;
        query.options = {{"music", music}, {"knownPublic", knownPublic}, {"knownPublicId", listing}};
        f.app.query(query);
        if (success)
            f.app.resolve(recording(music), music);
        QVERIFY(f.queries.wait());
        const auto result = f.queries.first().at(1).value<Result>();
        QCOMPARE(result.error.isEmpty(), success);
        if (success) {
            QTRY_COMPARE(f.resolved.size(), 1);
            QCOMPARE(f.source().instanceId, "c");
            QCOMPARE(result.instanceId, "c");
            QCOMPARE(result.items.first().id, videoId);
            QCOMPARE(result.items.first().kind, music ? Kind::Song : Kind::Video);
        }
        QCOMPARE(f.primary.requests.size(), 1);
        QCOMPARE(f.first.requests.size(), success ? 1 : 0);
        QCOMPARE(f.last.requests.size(), success ? 1 : 0);
    }

    void publicDetailsRespectProviderRefusal() {
        Fixture f;
        f.primary.answer = "HTTP/1.1 429 Busy\r\nContent-Length: 0\r\n\r\n";
        Query query;
        query.type = QueryType::Video;
        query.id = videoId;
        query.instanceId = "a";
        query.options = {{"knownPublic", true}, {"knownPublicId", videoId}};
        f.app.query(query);
        QVERIFY(f.queries.wait());
        QVERIFY(!f.queries.first().at(1).value<Result>().error.isEmpty());
        QCOMPARE(f.primary.requests.size(), 1);
        QVERIFY(f.first.requests.isEmpty());
        QVERIFY(f.last.requests.isEmpty());
    }

    void publicRetry_data() {
        QTest::addColumn<bool>("music");
        QTest::addColumn<QByteArray>("failure");
        QTest::newRow("Watch malformed") << false << response("{");
        QTest::newRow("Music malformed") << true << response("{");
        QTest::newRow("Watch missing media") << false << metadata(true, false);
        QTest::newRow("Music missing media") << true << metadata(true, false);
        QTest::newRow("Wrong id") << false
                                  << response(R"({"videoId":"QAfixture02","title":"Other","isListed":true})");
    }

    void publicRetry() {
        QFETCH(bool, music);
        QFETCH(QByteArray, failure);
        Fixture f;
        f.primary.answer = failure;
        f.first.answer = "HTTP/1.1 503 Unavailable\r\nContent-Length: 0\r\n\r\n";
        QElapsedTimer elapsed;
        elapsed.start();
        f.app.resolve(recording(music), music);
        QVERIFY(f.resolved.wait());
        QCOMPARE(f.resolved.size(), 1);
        QVERIFY2(f.source().error.isEmpty(), qPrintable(f.source().error));
        QCOMPARE(f.source().instanceId, "c");
        QCOMPARE(f.source().item.kind, music ? Kind::Song : Kind::Video);
        QCOMPARE(f.source().extra.value("failedInstances").toArray(), QJsonArray({"a", "b"}));
        QCOMPARE(f.primary.requests.size(), 1);
        QCOMPARE(f.first.requests.size(), 1);
        QCOMPARE(f.last.requests.size(), 1);
        QVERIFY(f.source().extra.value("noRetry").toBool());
        QVERIFY(f.source().retryable);
        QVERIFY(!f.source().retryable());
        qInfo() << "Three ordered metadata requests, µs:" << elapsed.nsecsElapsed() / 1000;
    }

    void refusal_data() {
        QTest::addColumn<QByteArray>("failure");
        QTest::newRow("not listed") << metadata(false, false);
        QTest::newRow("authentication") << QByteArray("HTTP/1.1 401 Denied\r\nContent-Length: 0\r\n\r\n");
        QTest::newRow("throttle") << QByteArray("HTTP/1.1 429 Busy\r\nContent-Length: 0\r\n\r\n");
        QTest::newRow("html") << response("<html></html>", "text/html");
        QTest::newRow("redirect") << QByteArray(
            "HTTP/1.1 302 Found\r\nLocation: /login\r\nContent-Length: 0\r\n\r\n");
        QTest::newRow("structured refusal") << response(R"({"error":{"code":403}})");
        QTest::newRow("numeric quota refusal") << response(R"({"errorCode":429})");
        QTest::newRow("auth required") << response(R"({"error":"Denied"})");
    }

    void refusal() {
        QFETCH(QByteArray, failure);
        Fixture f;
        f.primary.answer = failure;
        f.app.resolve(recording(), false);
        QTRY_COMPARE(f.resolved.size(), 1);
        QVERIFY(!f.source().error.isEmpty());
        QCOMPARE(f.primary.requests.size(), 1);
        QCOMPARE(f.first.requests.size(), 0);
        QCOMPARE(f.last.requests.size(), 0);
    }

    void terminalTransportFailureIsNotAPlaybackCompletion() {
        Fixture f;
        f.store.setInstances({f.primary.instance("a")});
        f.app.play(recording());
        QTRY_COMPARE(f.resolved.size(), 1);
        QVERIFY(f.app.source().retryable);
        QVERIFY(f.app.source().extra.value("noRetry").toBool());
        f.primary.answer = "HTTP/1.1 503 Offline\r\nContent-Length: 0\r\n\r\n";
        QNetworkAccessManager decoder;
        decoder.setProxy(QNetworkProxy::NoProxy);
        auto *reply = decoder.get(QNetworkRequest(f.app.source().url));
        QTRY_VERIFY(reply->isFinished());
        QVERIFY(f.app.source().retryable());
        auto failed = f.app.state();
        failed.status = PlaybackStatus::Error;
        f.app.updateState(failed);
        QCOMPARE(f.app.state().status, PlaybackStatus::Error);
        QCOMPARE(f.primary.requests.size(), 2);
        QCOMPARE(f.first.requests.size(), 0);
    }

    void decoderRecovery_data() {
        QTest::addColumn<bool>("music");
        QTest::addColumn<bool>("refused");
        QTest::newRow("Watch") << false << false;
        QTest::newRow("Music") << true << false;
        QTest::newRow("Quota refusal") << false << true;
    }

    void decoderRecovery() {
        QFETCH(bool, music);
        QFETCH(bool, refused);
        Fixture f;
        QSignalSpy playback(&f.app, &App::playRequested);
        f.app.play(recording(music));
        QTRY_COMPARE(playback.size(), 1);
        QVERIFY(f.app.source().retryable);
        QVERIFY(!f.app.source().retryable());
        f.primary.answer = refused ? "HTTP/1.1 429 Busy\r\nContent-Length: 0\r\n\r\n"
                                   : "HTTP/1.1 503 Offline\r\nContent-Length: 0\r\n\r\n";
        QNetworkAccessManager decoder;
        decoder.setProxy(QNetworkProxy::NoProxy);
        auto *reply = decoder.get(QNetworkRequest(f.app.source().url));
        QTRY_VERIFY(reply->isFinished());
        QVERIFY(reply->error() != QNetworkReply::NoError);
        QCOMPARE(f.app.source().retryable(), !refused);
        auto failure = f.app.state();
        failure.status = PlaybackStatus::Error;
        failure.positionMs = 6543;
        f.app.updateState(failure);
        if (refused) {
            QCOMPARE(f.app.state().status, PlaybackStatus::Error);
            QCOMPARE(f.first.requests.size(), 0);
        } else {
            QTRY_COMPARE(playback.size(), 2);
            QCOMPARE(f.app.source().instanceId, "b");
            QCOMPARE(playback.last().at(1).toLongLong(), 6543);
            QCOMPARE(f.first.requests.size(), 1);
        }
        QCOMPARE(f.primary.requests.size(), 2);
        QVERIFY(f.last.requests.isEmpty());
    }

    void failedLeasesSkipOnlyAlreadyTriedInstances() {
        Fixture f;
        auto item = recording();
        item.extra["failedInstance"] = "b";
        item.extra["failedInstances"] = QJsonArray{"a", "b"};
        f.app.resolve(item, false);
        QTRY_COMPARE(f.resolved.size(), 1);
        QCOMPARE(f.source().instanceId, "c");
        QCOMPARE(f.primary.requests.size(), 0);
        QCOMPARE(f.first.requests.size(), 0);
        QCOMPARE(f.last.requests.size(), 1);
    }

    void rankingOnlyReordersApprovedAlternatesForThatActivity() {
        Fixture f;
        f.store.setSetting("network/rankWatch", true);
        f.store.setSetting("network/rankMusic", true);
        f.primary.answer = f.first.answer = response("{");
        f.app.resolve(recording(), false);
        QTRY_COMPARE(f.resolved.size(), 1);
        QCOMPARE(f.source().instanceId, "c");
        f.first.answer = metadata();
        f.app.resolve(recording(), false);
        QTRY_COMPARE(f.resolved.size(), 2);
        QCOMPARE(f.resolved.last().at(1).value<Source>().instanceId, "c");
        QCOMPARE(f.first.requests.size(), 1);
        f.app.resolve(recording(true), true);
        QTRY_COMPARE(f.resolved.size(), 3);
        QCOMPARE(f.resolved.last().at(1).value<Source>().instanceId, "b");
        QCOMPARE(f.primary.requests.size(), 3);
        QCOMPARE(f.first.requests.size(), 2);
        QCOMPARE(f.last.requests.size(), 2);
    }

    void downloadRetryUsesOnlyApprovedDownloadRoutes() {
        Fixture f;
        auto backup = f.first.instance("b");
        backup.options.insert("downloadBackup", 1);
        f.store.setInstances({f.primary.instance("a"), backup, f.last.instance("c", 2)});
        auto item = recording();
        f.app.resolve(item, false, true);
        QVERIFY(f.resolved.wait());
        const auto source = f.source();
        QVERIFY2(source.error.isEmpty(), qPrintable(source.error));
        QVERIFY(source.retryable);
        QVERIFY(!source.extra.value("noRetry").toBool());
        f.primary.answer = "HTTP/1.1 503 Offline\r\nContent-Length: 0\r\n\r\n";
        QNetworkAccessManager reader;
        reader.setProxy(QNetworkProxy::NoProxy);
        auto *reply = reader.get(QNetworkRequest(source.url));
        QTRY_VERIFY(reply->isFinished());
        QVERIFY(source.retryable());
        item.extra.insert("failedInstances", QJsonArray{source.instanceId});
        f.app.resolve(item, false, true);
        QVERIFY(f.resolved.wait());
        const auto recovered = f.resolved.last().at(1).value<Source>();
        QCOMPARE(recovered.instanceId, "b");
        QVERIFY(recovered.extra.value("noRetry").toBool());
        QCOMPARE(f.primary.requests.size(), 2);
        QCOMPARE(f.first.requests.size(), 1);
        QVERIFY(f.last.requests.isEmpty());
    }

    void noBackupsForDownloadsWithoutConsent() {
        Fixture f;
        f.primary.answer = response("{");
        f.app.resolve(recording(), false, true);
        QTRY_COMPARE(f.resolved.size(), 1);
        QVERIFY(!f.source().error.isEmpty());
        QCOMPARE(f.primary.requests.size(), 1);
        QCOMPARE(f.first.requests.size(), 0);
        QCOMPARE(f.last.requests.size(), 0);
    }

    void allFailed() {
        Fixture f;
        f.primary.answer = f.first.answer = f.last.answer = response("{");
        f.app.resolve(recording(), false);
        QTRY_COMPARE(f.resolved.size(), 1);
        QVERIFY(!f.source().error.isEmpty());
        QCOMPARE(f.primary.requests.size(), 1);
        QCOMPARE(f.first.requests.size(), 1);
        QCOMPARE(f.last.requests.size(), 1);
    }

    void silentBodyReleasesPrimaryBeforeFallback() {
        Fixture f;
        f.primary.stall = true;
        f.primary.answer = "HTTP/1.1 200 OK\r\nContent-Length: 128\r\n\r\n{";
        f.first.answer = response("{");
        QElapsedTimer timer;
        timer.start();
        f.app.resolve(recording(), false);
        QVERIFY(f.resolved.wait(Transport::deadlineMs));
        QCOMPARE(f.resolved.size(), 1);
        QCOMPARE(f.source().instanceId, "c");
        QTRY_COMPARE(f.primary.closed, 1);
        qInfo() << "Silent primary to second available backup, ms:" << timer.elapsed();
        QVERIFY(timer.elapsed() < Transport::deadlineMs);
    }

    void cancellationStopsSilentReply() {
        Fixture f;
        f.primary.stall = true;
        f.primary.answer.clear();
        const auto id = f.app.resolve(recording(), false);
        QTRY_COMPARE(f.primary.requests.size(), 1);
        f.app.cancel(id);
        QTRY_COMPARE(f.primary.closed, 1);
        QCOMPARE(f.resolved.size(), 0);
        QCOMPARE(f.first.requests.size(), 0);
    }

    void profileChangeRetiresRequestsAndGrants() {
        Fixture f;
        const auto second = f.store.addProfile("Other");
        f.app.resolve(recording(), false);
        QTRY_COMPARE(f.resolved.size(), 1);
        const auto lease = f.source();
        QVERIFY(lease.lease);
        f.primary.answer.clear();
        f.primary.stall = true;
        f.app.resolve(recording(), true);
        QTRY_COMPARE(f.primary.requests.size(), 2);
        QVERIFY(f.store.switchProfile(second));
        QTRY_COMPARE(f.primary.closed, 2);
        QTcpSocket reader;
        reader.setProxy(QNetworkProxy::NoProxy);
        reader.connectToHost(QHostAddress::LocalHost, lease.url.port());
        QVERIFY(!reader.waitForConnected(1000));
        QCOMPARE(f.resolved.size(), 1);
        QCOMPARE(f.first.requests.size(), 0);
    }

    void episodeUsesOnlyPublisherLeaseForPlayback() {
        Fixture f;
        MediaItem episode;
        episode.kind = Kind::Episode;
        episode.id = "fixture-episode";
        episode.url = f.primary.instance("publisher").url.resolved(QUrl("/episode.mp3"));
        episode.extra["mime"] = "audio/mpeg";
        f.app.setEpisodeResolver([episode](const QString &) { return episode; });
        f.app.resolve(episode, true);
        QTRY_COMPARE(f.resolved.size(), 1);
        const auto source = f.source();
        QVERIFY2(source.error.isEmpty(), qPrintable(source.error));
        QVERIFY(source.lease);
        QVERIFY(source.item.url.isEmpty());
        QCOMPARE(source.item.id, episode.id);
        QCOMPARE(source.url.host(), "127.0.0.1");
        QVERIFY(source.url.port() != episode.url.port());
        f.app.resolve(episode, true, true);
        QTRY_COMPARE(f.resolved.size(), 2);
        QCOMPARE(f.resolved.last().at(1).value<Source>().url, episode.url);
        f.store.setSetting("network/proxyHost", "bad proxy");
        f.store.setSetting("network/proxyEnabled", true);
        f.app.resolve(episode, true);
        QTRY_COMPARE(f.resolved.size(), 3);
        QVERIFY(!f.resolved.last().at(1).value<Source>().error.isEmpty());
        QVERIFY(f.primary.requests.isEmpty());
    }

    void privateAccountAndSponsorQueriesRequireConsent() {
        Fixture f;
        for (const auto type : {QueryType::Feed, QueryType::SponsorSegments}) {
            Query query;
            query.type = type;
            query.id = videoId;
            f.app.query(query);
        }
        QTRY_COMPARE(f.queries.size(), 2);
        for (const auto &row : std::as_const(f.queries))
            QVERIFY(!row.at(1).value<Result>().error.isEmpty());
        QVERIFY(f.primary.requests.isEmpty());
    }

    void artworkIsBoundedScopedAndCached() {
        Fixture f;
        QImage image(80, 40, QImage::Format_RGB32);
        image.fill(Qt::red);
        QBuffer png;
        QVERIFY(png.open(QIODevice::WriteOnly));
        QVERIFY(image.save(&png, "PNG"));
        f.primary.answer = response(png.data(), "image/png");
        auto item = recording();
        item.instanceId = "a";
        item.thumbnail = f.primary.instance("a").url.resolved(QUrl("/vi/" + videoId + "/default.jpg"));
        QSignalSpy ready(&f.app, &App::imageReady);
        f.app.image(item, {40, 40});
        f.app.image(item, {40, 40});
        QTRY_COMPARE(ready.size(), 2);
        QCOMPARE(ready.first().at(1).value<QImage>().size(), QSize(40, 20));
        QCOMPARE(ready.first().at(1).value<QImage>().cacheKey(),
                 ready.last().at(1).value<QImage>().cacheKey());
        f.app.image(item, {40, 40});
        QTRY_COMPARE(ready.size(), 3);
        QCOMPARE(ready.first().at(1).value<QImage>().cacheKey(),
                 ready.last().at(1).value<QImage>().cacheKey());
        QCOMPARE(f.primary.requests.size(), 1);
        item.instanceId = "b";
        f.app.image(item, {40, 40});
        QTRY_COMPARE(ready.size(), 4);
        QVERIFY(ready.last().at(1).value<QImage>().isNull());
        QCOMPARE(f.primary.requests.size(), 1);
        QVERIFY(f.first.requests.isEmpty());
    }
};

QTEST_MAIN(NetworkTest)
#include "network_test.moc"
