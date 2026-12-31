#include "core/app.h"
#include "core/sources.h"
#include "dialog.h"
#include "feeds.h"
#include "similar.h"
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
    void similarSongsLookup();
    void suggestionsBeyondExistingQueue();
    void similarSongsPrivacy();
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
    QByteArray posted;

private:
    QNetworkReply *createRequest(Operation op, const QNetworkRequest &request, QIODevice *data) override {
        operation = op;
        posted = data ? data->readAll() : QByteArray{};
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

namespace {
MediaItem knownSong() {
    MediaItem item;
    item.kind = Kind::Song;
    item.id = "Synthetic01";
    item.title = "Example & Signal";
    item.author = "Fixture";
    item.authorId = "channel";
    item.album = "Not included";
    item.isPublic = true;
    item.instanceId = "private-configuration";
    return item;
}

QByteArray lookupMatches() {
    return R"([
       {"artist_credit_name":"Fixture","recording_name":"Other","recording_mbid":"22222222-2222-2222-2222-222222222222"},
       {"artist_credit_name":"Fixture","recording_name":"Example & Signal","recording_mbid":"not-a-recording"},
       {"artist_credit_name":"FIXTURE","recording_name":"Example & Signal","recording_mbid":"11111111-1111-1111-1111-111111111111"}
    ])";
}
}

void ChartsTest::similarSongsLookup() {
    QTemporaryDir folder;
    Store store(folder.path());
    App app(store);
    QMainWindow window;
    const auto song = knownSong();
    MediaItem blocked;
    blocked.kind = Kind::Channel;
    blocked.id = "excluded";
    blocked.title = "Other artist";
    store.save("blockedChannels", blocked);
    auto hidden = song;
    hidden.title = "Excluded";
    hidden.id = "Synthetic02";
    store.save("hidden", hidden);
    auto queued = song;
    queued.title = "Queued";
    queued.id = "Synthetic03";
    app.enqueue(queued);
    QCoreApplication::processEvents();
    QSignalSpy opens(&app, &App::navigationRequested);
    QSignalSpy resolves(&app, &App::resolveRequested);
    auto *network = new Fixtures;
    QPointer<QDialog> dialog = charts::similar(app, window, song, std::unique_ptr<Fixtures>(network));
    QVERIFY(dialog && dialog->isVisible());
    auto *consent = dialog->findChild<QCheckBox *>("chartConsent");
    auto *load = dialog->findChild<QPushButton *>("chartLoad");
    auto *table = dialog->findChild<QTreeWidget *>("chartRows");
    auto *search = dialog->findChild<QPushButton *>("chartSearch");
    QVERIFY(consent && load && table && search);
    QVERIFY(!consent->isChecked() && !load->isEnabled());
    auto *preview = dialog->findChild<QLabel *>("similarPreview");
    QVERIFY(preview && preview->text().contains(song.author) && preview->text().contains(song.title));
    QVERIFY(!preview->text().contains(song.id) && !preview->text().contains(song.album));
    consent->click();
    QVERIFY(network->requests.isEmpty());
    load->click();
    QCOMPARE(network->requests.size(), 1);
    QCOMPARE(network->operation, QNetworkAccessManager::GetOperation);
    const auto url = network->requests.first().url();
    QCOMPARE(url.toEncoded(), QByteArray("https://labs.api.listenbrainz.org/recording-search/"
                                         "json?query=Fixture%20Example%20%26%20Signal"));
    network->reply->respond(lookupMatches());
    QCOMPARE(network->requests.size(), 2);
    QCOMPARE(network->operation, QNetworkAccessManager::PostOperation);
    QCOMPARE(network->requests.last().url().toString(),
             "https://labs.api.listenbrainz.org/similar-recordings/json");
    QVERIFY(!network->requests.last().hasRawHeader("Cookie"));
    const auto json = QJsonDocument::fromJson(network->posted).array();
    QCOMPARE(json.size(), 1);
    const auto post = json.at(0).toObject();
    QCOMPARE(post.size(), 2);
    QCOMPARE(post["recording_mbids"].toArray(), QJsonArray{"11111111-1111-1111-1111-111111111111"});
    QVERIFY(post["algorithm"].toString().startsWith("session_based_"));
    QVERIFY(!network->posted.contains(song.id.toUtf8()) && !network->posted.contains(song.author.toUtf8()));
    network->reply->respond(R"([
        {"artist_credit_name":"Other artist","recording_name":"Blocked"},
        {"artist_credit_name":"Fixture","recording_name":"Example & Signal"},
        {"artist_credit_name":"Fixture","recording_name":"Excluded"},
        {"artist_credit_name":"Fixture","recording_name":"Queued"},
        {"artist_credit_name":"Group A","recording_name":"First"},
        {"artist_credit_name":"Group A","recording_name":"first"},
        {"artist_credit_name":"Group A","recording_name":"Third"},
        {"artist_credit_name":"Group B","recording_name":"Second"}
    ])");
    QTRY_COMPARE(table->topLevelItemCount(), 3);
    QCOMPARE(table->topLevelItem(0)->text(1), "First");
    QCOMPARE(table->topLevelItem(1)->text(1), "Second");
    QCOMPARE(table->topLevelItem(2)->text(1), "Third");
    QVERIFY(opens.isEmpty() && resolves.isEmpty());
    QVERIFY(!store.setting("music/chartChoices").isValid());
    auto next = song;
    next.id = "Synthetic04";
    next.author = "Group B";
    next.title = "Second";
    app.enqueue(next);
    QCOMPARE(table->topLevelItemCount(), 2);
    QCOMPARE(table->topLevelItem(1)->text(1), "Third");
    app.removeAt(app.queue().size() - 1);
    QCOMPARE(table->topLevelItemCount(), 3);
    QCOMPARE(table->topLevelItem(1)->text(1), "Second");
    QCOMPARE(network->requests.size(), 2);
    QVERIFY(table->currentItem());
    QCOMPARE(table->currentItem()->text(1), "First");
    search->click();
    QCOMPARE(opens.size(), 1);
    const auto selected = opens.first().at(1).value<MediaItem>();
    QCOMPARE(selected.title, "First Group A");
    QVERIFY(selected.id.isEmpty() && selected.url.isEmpty());
    QTRY_VERIFY(dialog.isNull());
}

void ChartsTest::suggestionsBeyondExistingQueue() {
    QJsonArray entries;
    Items queued;
    for (int i = 1; i <= 41; ++i) {
        auto track = knownSong();
        track.title = QString("Sample %1").arg(i);
        entries.append(QJsonObject{{"recording_name", track.title}, {"artist_credit_name", track.author}});
        if (i <= 20)
            queued.append(track);
    }
    const auto pool =
        suggestions({}, "11111111-1111-1111-1111-111111111111", QJsonDocument(entries).toJson());
    QCOMPARE(outsideQueue(pool.rows, {}).size(), 20);
    const auto filtered = outsideQueue(pool.rows, queued);
    QCOMPARE(filtered.size(), 20);
    QCOMPARE(filtered.first().title, "Sample 21");
    QCOMPARE(filtered.first().rank, 1);
    QCOMPARE(filtered.last().title, "Sample 40");
    QCOMPARE(filtered.last().rank, 20);
}

void ChartsTest::similarSongsPrivacy() {
    QTemporaryDir folder;
    Store store(folder.path());
    App app(store);
    QMainWindow window;
    auto song = knownSong();
    QVERIFY(seedFor(app, song));
    for (const auto key :
         {"authenticated", "libraryPath", "openedFile", "private", "isUnlisted", "isUpcoming"}) {
        song.extra = QJsonObject{{key, true}};
        QVERIFY(!seedFor(app, song));
    }
    song.extra = QJsonObject{{"isListed", false}};
    QVERIFY(!seedFor(app, song));
    song.extra = {};
    song.url = QUrl::fromLocalFile("/private/song.wav");
    QVERIFY(!seedFor(app, song));
    song.url.clear();
    song.isPublic = false;
    QVERIFY(!seedFor(app, song));
    song.isPublic = true;
    song.live = true;
    QVERIFY(!seedFor(app, song));
    song.live = false;
    store.setSetting("incognito", true);
    QVERIFY(!seedFor(app, song));
    store.setSetting("incognito", false);
    auto *network = new Fixtures;
    QPointer<QDialog> dialog = charts::similar(app, window, song, std::unique_ptr<Fixtures>(network));
    QVERIFY(dialog);
    auto *consent = dialog->findChild<QCheckBox *>("chartConsent");
    auto *load = dialog->findChild<QPushButton *>("chartLoad");
    consent->click();
    load->click();
    network->reply->respond(lookupMatches().replace("Example", "Wrong song"));
    QCOMPARE(network->requests.size(), 1);
    QVERIFY(dialog->findChild<QLabel *>("chartStatus")->text().contains("No matching"));
    load->click();
    network->reply->respond(lookupMatches());
    QCOMPARE(network->requests.size(), 3);
    auto *pending = network->reply;
    consent->click();
    QVERIFY(pending->aborted);
    consent->click();
    load->click();
    pending = network->reply;
    store.save("hidden", song);
    QVERIFY(pending->aborted);
    QTRY_VERIFY(dialog.isNull());
    QVERIFY(!seedFor(app, song));
    store.remove("hidden", song);
    installCharts(app, window);
    emit PlaybackSources::forApp(app).similarSongsRequested(song);
    dialog = window.findChild<QDialog *>("similarSongs");
    QVERIFY(dialog && !dialog->findChild<QCheckBox *>("chartConsent")->isChecked());
    store.setSetting("incognito", true);
    QTRY_VERIFY(dialog.isNull());
}

QTEST_MAIN(ChartsTest)
#include "test_charts.moc"
