#include "core/app.h"
#include "dialog.h"
#include "feeds.h"
#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLabel>
#include <QMainWindow>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QPointer>
#include <QPushButton>
#include <QScreen>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <QTreeWidget>
#include <cstring>

using namespace videre;
using namespace videre::charts;

class ChartsTest final : public QObject {
    Q_OBJECT
private slots:
    void marketsAndLimits();
    void appleAndSalesFeeds();
    void spotifyAndSoundcharts();
    void consentAndCatalogSearch();
    void revokeAndCancel();
    void proxyAndBounds();
    void nativePlaylistRoute();
};

namespace {
class SyntheticReply final : public QNetworkReply {
public:
    explicit SyntheticReply(QObject *parent) : QNetworkReply(parent) {
        open(QIODevice::ReadOnly | QIODevice::Unbuffered);
    }

    void abort() override {
        aborted = true;
        setFinished(true);
        emit finished();
    }

    void respond(const QByteArray &value, const QByteArray &mime = "application/json", int status = 200) {
        setAttribute(QNetworkRequest::HttpStatusCodeAttribute, status);
        setRawHeader("Content-Type", mime);
        setRawHeader("Retry-After", "15");
        buffer = value;
        emit readyRead();
        if (!aborted) {
            setFinished(true);
            emit finished();
        }
    }

    qint64 bytesAvailable() const override { return buffer.size() + QNetworkReply::bytesAvailable(); }
    bool aborted = false;

private:
    QByteArray buffer;
    qint64 readData(char *data, qint64 length) override {
        const auto count = std::min<qint64>(buffer.size(), length);
        if (!count)
            return -1;
        std::memcpy(data, buffer.constData(), count);
        buffer.remove(0, count);
        return count;
    }
};

class Fixtures final : public QNetworkAccessManager {
public:
    QList<QNetworkRequest> requests;
    SyntheticReply *reply = nullptr;
    Operation operation = UnknownOperation;

private:
    QNetworkReply *createRequest(Operation op, const QNetworkRequest &request, QIODevice *) override {
        operation = op;
        requests.append(request);
        reply = new SyntheticReply(this);
        return reply;
    }
};

QByteArray apple() {
    return R"({"feed":{"country":"us","results":[
        {"name":"Sample A","artistName":"Test Artist","url":"https://example.invalid/omitted"},
        {"name":"","artistName":"No title"},
        {"name":"Sample B","artistName":"Test Ensemble"}]}})";
}

QByteArray spotify(const Edition &edition) {
    return QByteArray(R"(<html><head><script type="application/json" id="__NEXT_DATA__">
      {"props":{"pageProps":{"state":{"data":{"entity":{
      "type":"playlist","uri":"spotify:playlist:LISTID","name":"Top 50 - Fixture","subtitle":"Spotify",
      "trackList":[{"title":"Fixture A","subtitle":"Test Artist","uri":"spotify:track:0123456789ABCDEFGHIJKL"}]}}}}}}
      </script></head></html>)")
        .replace("LISTID", edition.code.toUtf8());
}

struct Browser {
    QTemporaryDir dir;
    Store store{dir.path()};
    App app{store};
    QMainWindow window;
    Fixtures *network = new Fixtures;
    QPointer<QDialog> dialog{charts::open(app, window, std::unique_ptr<Fixtures>(network))};
    QComboBox *provider = dialog->findChild<QComboBox *>("chartProvider");
    QComboBox *market = dialog->findChild<QComboBox *>("chartMarket");
    QComboBox *edition = dialog->findChild<QComboBox *>("chartEdition");
    QCheckBox *consent = dialog->findChild<QCheckBox *>("chartConsent");
    QPushButton *load = dialog->findChild<QPushButton *>("chartLoad");
    QPushButton *search = dialog->findChild<QPushButton *>("chartSearch");
    QTreeWidget *table = dialog->findChild<QTreeWidget *>("chartRows");
    QLabel *status = dialog->findChild<QLabel *>("chartStatus");

    void choose(Provider type) { provider->setCurrentIndex(provider->findData(int(type))); }

    void loadApple() {
        choose(Provider::Apple);
        consent->setChecked(true);
        load->click();
    }
};
}

void ChartsTest::marketsAndLimits() {
    QCOMPARE(markets(Provider::YouTube).size(), 9);
    QCOMPARE(markets(Provider::Apple).size(), 22);
    QCOMPARE(markets(Provider::Spotify).size(), 14);
    QCOMPARE(markets(Provider::Amazon), QStringList{"GLOBAL"});
    QVERIFY(editions(Provider::Apple, "INVALID").isEmpty());
    QVERIFY(editions(Provider::Amazon, "US").isEmpty());
    QCOMPARE(editions(Provider::YouTube, "US").size(), 9);
    QCOMPARE(editions(Provider::YouTube, "GLOBAL").size(), 2);
    for (auto provider : {Provider::YouTube, Provider::Spotify, Provider::Apple, Provider::Amazon}) {
        for (const auto &market : markets(provider)) {
            const auto choices = editions(provider, market);
            QVERIFY(!choices.isEmpty());
            for (const auto &edition : choices) {
                if (provider == Provider::YouTube) {
                    QVERIFY(edition.url.isEmpty());
                    QVERIFY(edition.code.startsWith("PL"));
                } else {
                    QCOMPARE(edition.url.scheme(), "https");
                    QVERIFY(edition.url.userInfo().isEmpty());
                    QVERIFY(byteLimit(edition.feed) <= 1024 * 1024);
                }
            }
        }
    }
}
void ChartsTest::appleAndSalesFeeds() {
    const auto choices = editions(Provider::Apple, "US");
    auto chart = parse(choices.first(), apple());
    QCOMPARE(chart.rows.size(), 2);
    QCOMPARE(chart.rows.last().rank, 3);
    QCOMPARE(chart.rows.first().artist, "Test Artist");
    QVERIFY(parse(editions(Provider::Apple, "CA").first(), apple()).rows.isEmpty());
    for (const auto &choice : choices) {
        if (choice.code != "14")
            continue;
        if (choice.feed == Feed::AppleGenre) {
            const auto fixture = QByteArray(R"(<html><script id="serialized-server-data">
                  {"data":[{"data":{"canonicalURL":"URL","sections":[{"itemKind":"trackLockup","items":[
                    {"title":"Fixture","rankingText":"2","subtitleLinks":[{"title":"One"},{"title":"Two"}],
                    "contentDescriptor":{"kind":"song","identifiers":{"storeAdamID":"111"}}}]}]}}]}
                  </script></html>)")
                                     .replace(R"("URL")", '"' + choice.url.toEncoded() + '"');
            const auto ranked = parse(choice, fixture);
            QCOMPARE(ranked.rows.size(), 1);
            QCOMPARE(ranked.rows.first().rank, 2);
            QCOMPARE(ranked.rows.first().artist, "One, Two");
            QVERIFY(parse(choice, QByteArray(fixture).replace("genreId=14", "genreId=20")).rows.isEmpty());
        }
        if (choice.feed == Feed::Store) {
            const auto fixture = QByteArray(R"({"feed":{"id":{"label":"URL"},"entry":[
                  {"im:contentType":{"attributes":{"term":"Music"},"im:contentType":{"attributes":{"term":"Track"}}},
                   "id":{"attributes":{"im:id":"123"}},"category":{"attributes":{"im:id":"14"}},
                   "im:name":{"label":"Sample"},"im:artist":{"label":"Fixture"}}
                 ]}})")
                                     .replace("URL", choice.url.toEncoded());
            const auto sales = parse(choice, fixture);
            QCOMPARE(sales.rows.size(), 1);
            QCOMPARE(sales.rows.first().title, "Sample");
            QVERIFY(parse(choice, QByteArray(fixture).replace("Track", "Podcast")).rows.isEmpty());
        }
    }
}

void ChartsTest::spotifyAndSoundcharts() {
    const auto top = editions(Provider::Spotify, "GLOBAL").first();
    const auto page = spotify(top);
    const auto chart = parse(top, page);
    QCOMPARE(chart.rows.size(), 1);
    QCOMPARE(chart.rows.first().title, "Fixture A");
    QVERIFY(!chart.note.isEmpty());
    QVERIFY(parse(editions(Provider::Spotify, "JP").first(), page).rows.isEmpty());
    QVERIFY(parse(top, QByteArray(page).replace("spotify:track:", "spotify:episode:")).rows.isEmpty());
    const auto weekly = editions(Provider::Amazon, "GLOBAL").first();
    const QByteArray table = R"(<html><body>
          <div class="chart-hero__body"><h1>Amazon Charts - Global</h1>
          <span class="chart-page__subtitle">Week of January 1, 2025</span></div>
          <div class="chart-panel__list">
            <a class="rank" href="/en/song/11111111-aaaa-bbbb-cccc-111111111111">
              <span class="rank__position">1</span><b class="rank__name">Test &amp; Test</b>
              <span class="rank__artists">Fixture</span>
            </a>
          </div></body></html>)";
    const auto global = parse(weekly, table);
    QCOMPARE(global.rows.size(), 1);
    QCOMPARE(global.rows.first().title, "Test & Test");
    QVERIFY(global.note.contains("January 1, 2025"));
    QVERIFY(parse(weekly, QByteArray(table).replace("Test &amp; Test", "???")).rows.isEmpty());
    QVERIFY(parse(weekly, QByteArray(table).replace("<a class", "<a hidden class")).rows.isEmpty());
    QVERIFY(parse(weekly, QByteArray(table).replace("January 1", "January 32")).rows.isEmpty());
    QVERIFY(parse(weekly, QByteArray(table).replace(">1<", ">4<")).rows.isEmpty());
}
void ChartsTest::consentAndCatalogSearch() {
    Browser browser;
    QSignalSpy pages(&browser.app, &App::navigationRequested);
    QSignalSpy queries(&browser.app, &App::queryRequested);
    QSignalSpy playback(&browser.app, &App::resolveRequested);
    QVERIFY(browser.dialog->isVisible());
    auto area = browser.dialog->screen()->availableGeometry().size();
    QCOMPARE(browser.dialog->size(), browser.dialog->size().boundedTo(area));
    QCOMPARE(browser.provider->currentData().toInt(), int(Provider::YouTube));
    browser.choose(Provider::Spotify);
    QVERIFY(browser.consent->isVisible() && !browser.consent->isChecked());
    QVERIFY(!browser.load->isEnabled());
    browser.consent->click();
    QVERIFY(browser.load->isEnabled());
    browser.choose(Provider::Apple);
    QVERIFY(!browser.consent->isChecked());
    QVERIFY(browser.network->requests.isEmpty() && queries.isEmpty());
    browser.loadApple();
    QCOMPARE(browser.network->requests.size(), 1);
    QCOMPARE(browser.network->operation, QNetworkAccessManager::GetOperation);
    const auto request = browser.network->requests.first();
    QCOMPARE(request.url().toString(),
             "https://rss.marketingtools.apple.com/api/v2/us/music/most-played/50/songs.json");
    QCOMPARE(request.attribute(QNetworkRequest::RedirectPolicyAttribute).toInt(),
             int(QNetworkRequest::ManualRedirectPolicy));
    QCOMPARE(request.attribute(QNetworkRequest::CookieLoadControlAttribute).toInt(),
             int(QNetworkRequest::Manual));
    QCOMPARE(request.attribute(QNetworkRequest::CookieSaveControlAttribute).toInt(),
             int(QNetworkRequest::Manual));
    QVERIFY(!request.hasRawHeader("Authorization") && !request.hasRawHeader("Cookie"));
    browser.network->reply->respond(apple());
    QTRY_COMPARE(browser.table->topLevelItemCount(), 2);
    QCOMPARE(browser.table->topLevelItem(1)->text(0), "3");
    browser.choose(Provider::Amazon);
    QVERIFY(!browser.consent->isChecked());
    QCOMPARE(browser.table->topLevelItemCount(), 0);
    browser.loadApple();
    QCOMPARE(browser.table->topLevelItemCount(), 2);
    QCOMPARE(browser.network->requests.size(), 1);
    browser.load->click();
    QCOMPARE(browser.network->requests.size(), 2);
    browser.network->reply->respond(apple());
    QTRY_COMPARE(browser.table->topLevelItemCount(), 2);
    QVERIFY(queries.isEmpty() && playback.isEmpty() && pages.isEmpty());
    browser.table->setCurrentItem(browser.table->topLevelItem(1));
    browser.search->click();
    QCOMPARE(pages.size(), 1);
    QCOMPARE(pages.first().at(0).value<Page>(), Page::Search);
    const auto song = pages.first().at(1).value<MediaItem>();
    QCOMPARE(song.title, "Sample B Test Ensemble");
    QVERIFY(song.extra["music"].toBool());
    QVERIFY(song.id.isEmpty() && song.url.isEmpty() && song.thumbnail.isEmpty() && song.instanceId.isEmpty());
    QVERIFY(playback.isEmpty());
    QTRY_VERIFY(browser.dialog.isNull());
    auto *dialog = charts::open(browser.app, browser.window, {});
    QCOMPARE(dialog->findChild<QComboBox *>("chartProvider")->currentData().toInt(), int(Provider::Apple));
    QVERIFY(!dialog->findChild<QCheckBox *>("chartConsent")->isChecked());
    dialog->close();
}

void ChartsTest::revokeAndCancel() {
    Browser browser;
    browser.loadApple();
    auto *pending = browser.network->reply;
    browser.consent->click();
    QVERIFY(pending->aborted);
    QVERIFY(!browser.search->isEnabled());
    browser.loadApple();
    pending = browser.network->reply;
    browser.market->setCurrentIndex(browser.market->findData("JP"));
    QVERIFY(pending->aborted && !browser.consent->isChecked());
    browser.loadApple();
    pending = browser.network->reply;
    browser.store.setSetting("incognito", true);
    QVERIFY(pending->aborted && !browser.dialog->isVisible());
    QTRY_VERIFY(browser.dialog.isNull());
    installCharts(browser.app, browser.window);
    emit browser.app.windowRequested("music-charts");
    QVERIFY(!browser.window.findChild<QDialog *>("musicCharts"));
    browser.store.setSetting("incognito", false);
    emit browser.app.windowRequested("music-charts");
    emit browser.app.windowRequested("music-charts");
    QCOMPARE(browser.window.findChildren<QDialog *>("musicCharts").size(), 1);
    auto *dialog = browser.window.findChild<QDialog *>("musicCharts");
    QVERIFY(dialog->isVisible());
    const auto newProfile = browser.store.addProfile("Test profile");
    QVERIFY(browser.store.switchProfile(newProfile));
    QVERIFY(!dialog->isVisible());
    QVERIFY(!browser.store.setting("music/chartChoices").isValid());
}

void ChartsTest::proxyAndBounds() {
    Browser browser;
    browser.dialog->close();
    QTRY_VERIFY(browser.dialog.isNull());
    browser.store.setSetting("network/proxyPort", 0);
    browser.store.setSetting("network/proxyEnabled", true);
    auto *network = new Fixtures;
    browser.dialog = charts::open(browser.app, browser.window, std::unique_ptr<Fixtures>(network));
    auto *load = browser.dialog->findChild<QPushButton *>("chartLoad");
    QVERIFY(!load->isEnabled());
    QVERIFY(browser.dialog->findChild<QLabel *>("chartStatus")->text().contains("proxy"));
    browser.store.setSetting("network/proxyPort", 9031);
    QTRY_VERIFY(browser.dialog.isNull());
    network = new Fixtures;
    browser.dialog = charts::open(browser.app, browser.window, std::unique_ptr<Fixtures>(network));
    browser.dialog->findChild<QComboBox *>("chartProvider")->setCurrentIndex(2);
    browser.dialog->findChild<QCheckBox *>("chartConsent")->click();
    load = browser.dialog->findChild<QPushButton *>("chartLoad");
    load->click();
    QCOMPARE(network->proxy().type(), QNetworkProxy::Socks5Proxy);
    QCOMPARE(network->proxy().port(), 9031);
    network->reply->respond(QByteArray(byteLimit(Feed::Apple) + 1, 'x'));
    QVERIFY(network->reply->aborted);
    QVERIFY(browser.dialog->findChild<QLabel *>("chartStatus")->text().contains("size"));
    load->click();
    network->reply->respond(apple(), "text/html");
    QVERIFY(browser.dialog->findChild<QLabel *>("chartStatus")->text().contains("Could not"));
    load->click();
    network->reply->respond(apple(), "application/json", 429);
    load->click();
    QCOMPARE(network->requests.size(), 3);
    QVERIFY(browser.dialog->findChild<QLabel *>("chartStatus")->text().contains("limiting"));
    browser.store.setSetting("network/proxyEnabled", false);
    QTRY_VERIFY(browser.dialog.isNull());
}

void ChartsTest::nativePlaylistRoute() {
    Browser browser;
    QSignalSpy pages(&browser.app, &App::navigationRequested);
    QSignalSpy requested(&browser.app, &App::queryRequested);
    browser.market->setCurrentIndex(browser.market->findData("US"));
    browser.edition->setCurrentIndex(1);
    browser.load->click();
    QTRY_COMPARE(requested.size(), 1);
    const auto check = requested.first().at(1).value<Query>();
    QCOMPARE(check.type, QueryType::Playlist);
    QVERIFY(check.options["music"].toBool());
    MediaItem playlist;
    playlist.id = check.id;
    playlist.kind = Kind::Playlist;
    playlist.isPublic = true;
    playlist.title = "Example";
    playlist.authorId = "Unverified";
    Result data;
    data.extra["playlist"] = playlist.toJson();
    emit browser.app.queryFinished(requested.first().first().toULongLong(), data);
    QVERIFY(pages.isEmpty());
    browser.load->click();
    QTRY_COMPARE(requested.size(), 2);
    playlist.authorId = "UCrKZcyOJVWnJ60zM1XWllNw";
    playlist.extra.insert("isListed", false);
    data.extra["playlist"] = playlist.toJson();
    emit browser.app.queryFinished(requested.last().first().toULongLong(), data);
    QVERIFY(pages.isEmpty());
    browser.load->click();
    QTRY_COMPARE(requested.size(), 3);
    playlist.extra.insert("isListed", true);
    data.extra["playlist"] = playlist.toJson();
    emit browser.app.queryFinished(requested.last().first().toULongLong(), data);
    QCOMPARE(pages.size(), 1);
    QCOMPARE(pages.first().first().value<Page>(), Page::Details);
    const auto item = pages.first().last().value<MediaItem>();
    QCOMPARE(item.id, playlist.id);
    QCOMPARE(item.kind, Kind::Playlist);
    QVERIFY(item.extra["music"].toBool());
    QVERIFY(browser.network->requests.isEmpty());
}

QTEST_MAIN(ChartsTest)
#include "test_charts.moc"
