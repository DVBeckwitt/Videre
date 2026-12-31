#include "core/modules.h"
#include "service.h"
#include "settings.h"

#include <QApplication>
#include <QBuffer>
#include <QCheckBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QLineEdit>
#include <QNetworkAccessManager>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QPointer>
#include <QPushButton>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <cstring>

using namespace videre;
using namespace videre::watch;

namespace {

class GeneratedReply final : public QNetworkReply {
public:
    explicit GeneratedReply(QObject *parent) : QNetworkReply(parent) {
        open(QIODevice::ReadOnly | QIODevice::Unbuffered);
    }

    bool cancelled = false;
    void abort() override {
        cancelled = true;
        setFinished(true);
        emit finished();
    }

    void respond(const QByteArray &data, int status = 200, const QByteArray &type = "application/json") {
        setAttribute(QNetworkRequest::HttpStatusCodeAttribute, status);
        setRawHeader("Content-Type", type);
        setRawHeader("Retry-After", "20");
        bytes = data;
        emit readyRead();
        if (!cancelled) {
            setFinished(true);
            emit finished();
        }
    }

    qint64 bytesAvailable() const override { return bytes.size() + QNetworkReply::bytesAvailable(); }

private:
    QByteArray bytes;

    qint64 readData(char *buffer, qint64 count) override {
        const auto available = std::min<qint64>(bytes.size(), count);
        if (!available)
            return -1;
        std::memcpy(buffer, bytes.constData(), available);
        bytes.remove(0, available);
        return available;
    }
};

class GeneratedNetwork final : public QNetworkAccessManager {
public:
    QList<QNetworkRequest> requests;
    QList<QPointer<GeneratedReply>> replies;
    QList<Operation> operations;

protected:
    QNetworkReply *createRequest(Operation op, const QNetworkRequest &request, QIODevice *) override {
        requests.append(request);
        operations.append(op);
        auto *reply = new GeneratedReply(this);
        replies.append(reply);
        return reply;
    }
};

GeneratedNetwork *fixture(App &app) {
    auto manager = std::make_unique<GeneratedNetwork>();
    auto *network = manager.get();
    attach(app, std::move(manager));
    return network;
}

QVariantMap enabled(QString server = defaultServer) {
    return {{"titles", true}, {"thumbnails", true}, {"estimates", true}, {"server", server}};
}

const QByteArray brand = R"({"titles":[{"title":" A generated  title "}],"thumbnails":[{"timestamp":1.25}]})";

QByteArray thumbnail() {
    QImage picture(800, 450, QImage::Format_RGB32);
    picture.fill(QColor("#673AB7"));
    QByteArray result;
    QBuffer output(&result);
    output.open(QIODevice::WriteOnly);
    if (!picture.save(&output, "PNG"))
        return {};
    return result;
}

QDialog *settingsDialog() {
    for (auto *widget : QApplication::topLevelWidgets())
        if (widget->objectName() == "watchSettings" && widget->isVisible())
            return qobject_cast<QDialog *>(widget);
    return nullptr;
}

MediaItem video(QString id = "ExampleA090") {
    MediaItem item;
    item.kind = Kind::Video;
    item.id = id;
    item.isPublic = true;
    item.title = "Original test";
    item.durationMs = 45000;
    return item;
}

}

class WatchServicesTest final : public QObject {
    Q_OBJECT
private slots:

    void consentAndCustomEndpoint() {
        QTemporaryDir data;
        Store store(data.path());
        App app(store);
        auto *network = fixture(app);
        auto &watch = WatchServices::forApp(app);
        QSignalSpy changes(&watch, &WatchServices::changed);
        const auto item = video();
        watch.view(item, true, true);
        QVERIFY(network->requests.isEmpty());
        emit app.windowRequested("watch-services");
        QPointer<QDialog> dialog = settingsDialog();
        QVERIFY(dialog);
        auto *titles = dialog->findChild<QCheckBox *>("useDeArrow");
        auto *images = dialog->findChild<QCheckBox *>("useDeArrowThumbnails");
        auto *ratings = dialog->findChild<QCheckBox *>("useDislikes");
        auto *server = dialog->findChild<QLineEdit *>("dislikeServer");
        auto *http = dialog->findChild<QCheckBox *>("allowDislikeHttp");
        auto *buttons = dialog->findChild<QDialogButtonBox *>();
        QVERIFY(titles && images && ratings && server && http && buttons);
        auto *save = buttons->button(QDialogButtonBox::Save);
        QVERIFY(!images->isEnabled() && !ratings->isChecked() && !titles->isChecked());
        titles->click();
        QVERIFY(images->isEnabled());
        images->click();
        ratings->click();
        server->setText("file:///not-a-server");
        save->click();
        QVERIFY(dialog && dialog->isVisible());
        server->setText("http://example.test/proxy");
        QVERIFY(http->isVisible() && !http->isChecked());
        save->click();
        QVERIFY(dialog && dialog->isVisible());
        http->click();
        server->setText("https://example.test/proxy");
        QVERIFY(!http->isChecked());
        watch.view(item, true, true);
        QVERIFY(network->requests.isEmpty());
        save->click();
        QTRY_VERIFY(!dialog);
        QVERIFY(!changes.isEmpty());
        const auto config = preferences(store);
        QVERIFY(config.titles && config.thumbnails && config.estimates);
        QVERIFY(!store.exportProfile()["settings"].toObject().contains(preferenceKey));
        watch.view(item, true, true);
        QCOMPARE(network->requests.size(), 2);
        QCOMPARE(network->requests.at(1).url().toString(),
                 "https://example.test/proxy/votes?videoId=ExampleA090");
        emit app.windowRequested("watch-services");
        dialog = settingsDialog();
        QVERIFY(dialog);
        dialog->findChild<QCheckBox *>("useDeArrow")->click();
        QVERIFY(!dialog->findChild<QCheckBox *>("useDeArrowThumbnails")->isChecked());
        dialog->reject();
        QTRY_VERIFY(!dialog);
        QVERIFY(preferences(store).thumbnails);
    }

    void onlyPublicVisibleVideos() {
        QTemporaryDir data;
        Store store(data.path());
        store.setSetting(preferenceKey, enabled());
        App app(store);
        auto *network = fixture(app);
        auto &watch = WatchServices::forApp(app);
        auto privateVideo = video();
        privateVideo.isPublic = false;
        watch.view(privateVideo, true, true);
        auto notARecording = video();
        notARecording.kind = Kind::Song;
        watch.view(notARecording, true, true);
        auto file = video();
        file.url = QUrl::fromLocalFile("/private/file.mp4");
        watch.view(file, true, true);
        auto account = video();
        account.extra["authenticated"] = true;
        watch.view(account, true, true);
        auto unlisted = video();
        unlisted.extra["isListed"] = false;
        watch.view(unlisted, true, true);
        watch.view(video("id/invalid?"), true, true);
        QVERIFY(network->requests.isEmpty());
        const auto item = video();
        watch.view(item, false, false);
        watch.view(item, false, true);
        QCOMPARE(network->requests.size(), 1);
        QCOMPARE(network->requests.first().url().toString(),
                 "https://sponsor.ajay.app/api/branding?videoID=ExampleA090");
        network->replies.first()->respond(brand);
        auto dataView = watch.view(item, false, false);
        QCOMPARE(dataView.title, "A generated title");
        QVERIFY(dataView.thumbnail.isNull() && dataView.dislikes == -1);
        QCOMPARE(item.title, "Original test");
        QCOMPARE(network->requests.size(), 1);
        dataView = watch.view(item, true, true);
        QCOMPARE(network->requests.size(), 3);
        QCOMPARE(network->requests.at(1).url().toString(),
                 "https://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID=ExampleA090&time=1.25");
        QCOMPARE(network->requests.at(2).url().toString(),
                 "https://returnyoutubedislikeapi.com/votes?videoId=ExampleA090");
        network->replies.at(2)->respond(R"({"id":"ExampleA090","likes":31,"dislikes":0})");
        const auto image = thumbnail();
        QVERIFY(!image.isEmpty());
        network->replies.at(1)->respond(image, 200, "image/png");
        QTRY_VERIFY(!watch.view(item, true, true).thumbnail.isNull());
        dataView = watch.view(item, true, true);
        QCOMPARE(dataView.thumbnail.size(), QSize(384, 216));
        QCOMPARE(dataView.thumbnail.pixelColor(0, 0), QColor("#673AB7"));
        QCOMPARE(dataView.estimatedLikes, 31);
        QCOMPARE(dataView.dislikes, 0);
        QCOMPARE(watch.view(item, false, true).dislikes, -1);
        QVERIFY(watch.view(item, true, false).thumbnail.isNull());
        QVERIFY(watch.view(privateVideo, true, true).title.isEmpty());
        QCOMPARE(network->requests.size(), 3);
        for (const auto &request : std::as_const(network->requests)) {
            QVERIFY(!request.hasRawHeader("Referer") && !request.hasRawHeader("Authorization") &&
                    !request.hasRawHeader("Cookie"));
            QCOMPARE(request.attribute(QNetworkRequest::CookieLoadControlAttribute).toInt(),
                     int(QNetworkRequest::Manual));
            QCOMPARE(request.attribute(QNetworkRequest::CookieSaveControlAttribute).toInt(),
                     int(QNetworkRequest::Manual));
            QCOMPARE(request.attribute(QNetworkRequest::RedirectPolicyAttribute).toInt(),
                     int(QNetworkRequest::ManualRedirectPolicy));
        }
        for (const auto op : std::as_const(network->operations))
            QCOMPARE(op, QNetworkAccessManager::GetOperation);
    }

    void revokeAndSwitch() {
        QTemporaryDir data;
        Store store(data.path());
        store.setSetting(preferenceKey, enabled());
        store.setSetting("network/proxyEnabled", true);
        store.setSetting("network/proxyHost", "bad proxy");
        App app(store);
        auto *network = fixture(app);
        auto &watch = WatchServices::forApp(app);
        QSignalSpy changes(&watch, &WatchServices::changed);
        const auto item = video();
        watch.view(item, true, true);
        QVERIFY(network->requests.isEmpty());
        store.setSetting("network/proxyHost", "127.0.0.1");
        QTRY_VERIFY(!changes.isEmpty());
        watch.view(item, true, true);
        QCOMPARE(network->requests.size(), 2);
        QCOMPARE(network->proxy().type(), QNetworkProxy::Socks5Proxy);
        QCOMPARE(network->proxy().port(), 9050);
        network->replies.first()->respond(brand);
        const auto branded = watch.view(item, true, true);
        QCOMPARE(branded.title, "A generated title");
        QCOMPARE(network->requests.size(), 3);
        store.setSetting("incognito", true);
        QVERIFY(network->replies.at(1)->cancelled && network->replies.at(2)->cancelled);
        QVERIFY(watch.view(item, true, true).title.isEmpty());
        QCoreApplication::processEvents();
        watch.view(item, true, true);
        QCOMPARE(network->requests.size(), 3);
        store.setSetting("incognito", false);
        store.setSetting("network/proxyPort", 1080);
        store.setSetting("showThumbnails", false);
        QCoreApplication::processEvents();
        watch.view(item, true, true);
        QCOMPARE(network->requests.size(), 5);
        QCOMPARE(network->proxy().port(), 1080);
        network->replies.at(3)->respond(brand);
        QVERIFY(watch.view(item, true, true).thumbnail.isNull());
        QCOMPARE(network->requests.size(), 5);
        emit app.windowRequested("watch-services");
        QPointer<QDialog> dialog = settingsDialog();
        QVERIFY(dialog);
        QVERIFY(store.switchProfile(store.addProfile("Another")));
        QVERIFY(network->replies.at(4)->cancelled);
        QTRY_VERIFY(!dialog);
        QVERIFY(watch.view(item, true, true).title.isEmpty());
        QCOMPARE(network->requests.size(), 5);
    }

    void slowServiceHasNoUnboundedBacklog() {
        QTemporaryDir data;
        Store store(data.path());
        store.setSetting(preferenceKey, enabled());
        App app(store);
        auto *network = fixture(app);
        auto &watch = WatchServices::forApp(app);
        QSignalSpy changes(&watch, &WatchServices::changed);
        for (int i = 0; i < 5000; ++i) {
            const auto item = video(QStringLiteral("A%1").arg(i, 10, 10, QChar('0')));
            QVERIFY(watch.view(item, false, true).title.isEmpty());
        }
        QCOMPARE(network->requests.size(), 2);
        watch.view(video(), true, true);
        QCOMPARE(network->requests.size(), 4);
        network->replies.first()->respond("{}", 404);
        QCOMPARE(changes.size(), 1);
        QVERIFY(changes.first().first().toString().isEmpty());
        QCoreApplication::processEvents();
        QCOMPARE(network->requests.size(), 4);
        store.setSetting(preferenceKey, QVariant{});
        for (int i = 1; i < 4; ++i)
            QVERIFY(network->replies.at(i)->cancelled);
        QCoreApplication::processEvents();
        watch.view(video(), true, true);
        QCOMPARE(network->requests.size(), 4);
    }

    void malformedAndThrottledResponses() {
        QTemporaryDir data;
        Store store(data.path());
        store.setSetting(preferenceKey, enabled());
        App app(store);
        auto *network = fixture(app);
        auto &watch = WatchServices::forApp(app);
        const auto item = video();
        watch.view(item, true, true);
        network->replies[0]->respond(QByteArray(128 * 1024 + 1, ' '));
        QVERIFY(network->replies[0]->cancelled);
        network->replies[1]->respond(R"({"id":"Other","likes":8,"dislikes":1})");
        const auto missing = watch.view(item, true, true);
        QVERIFY(missing.thumbnail.isNull() && missing.title.isEmpty());
        QCOMPARE(missing.estimatedLikes, -1);
        QCOMPARE(missing.dislikes, -1);
        QCOMPARE(network->requests.size(), 2);
        const auto next = video("ExampleA091");
        watch.view(next, true, true);
        network->replies[2]->respond(brand, 302);
        network->replies[3]->respond("{}", 429);
        QVERIFY(watch.view(next, true, true).title.isEmpty());
        const auto last = video("ExampleA092");
        watch.view(last, true, true);
        QCOMPARE(network->requests.size(), 5);
        network->replies[4]->respond(
            R"({"titles":[{"title":"Original","original":true}],"thumbnails":[{"timestamp":60}]})");
        QVERIFY(watch.view(last, true, true).title.isEmpty());
        QCOMPARE(network->requests.size(), 5);
    }
    void estimatesAreIndependent() {
        QTemporaryDir data;
        Store store(data.path());
        store.setSetting(preferenceKey, QVariantMap{{"estimates", true}, {"server", defaultServer}});
        App app(store);
        auto *network = fixture(app);
        auto &watch = WatchServices::forApp(app);
        watch.view(video(), false, true);
        QVERIFY(network->requests.isEmpty());
        watch.view(video(), true, true);
        QCOMPARE(network->requests.size(), 1);
        QCOMPARE(network->requests.first().url().host(), "returnyoutubedislikeapi.com");
        network->replies.first()->respond(R"({"likes":18,"dislikes":2})");
        QCOMPARE(watch.view(video(), true, true).dislikes, 2);
        store.setSetting(preferenceKey, QVariantMap{{"estimates", true}});
        QCoreApplication::processEvents();
        QCOMPARE(watch.view(video(), true, true).dislikes, -1);
        QCOMPARE(network->requests.size(), 1);
        store.setSetting(preferenceKey, QVariantMap{{"titles", true}, {"thumbnails", false}});
        QCoreApplication::processEvents();
        watch.view(video(), true, true);
        QCOMPARE(network->requests.size(), 2);
        network->replies.last()->respond(brand);
        const auto response = watch.view(video(), true, true);
        QCOMPARE(response.title, "A generated title");
        QVERIFY(response.thumbnail.isNull());
        QCOMPARE(network->requests.size(), 2);
    }

    void defaults() {
        QTemporaryDir data;
        Store store(data.path());
        const auto config = preferences(store);
        QVERIFY(!config.titles && !config.thumbnails && !config.estimates);
        QCOMPARE(config.server, QUrl(defaultServer));
        QVERIFY(serverBase("https://example.test:8090/proxy").toString() ==
                "https://example.test:8090/proxy/");
        for (const auto *url : {"not a URL", "file:///path", "https://example.test/?q=secret",
                                "https://example.test/#part", "https://user@example.test"})
            QVERIFY(serverBase(url).isEmpty());
    }
};

QTEST_MAIN(WatchServicesTest)
#include "test_watch.moc"
