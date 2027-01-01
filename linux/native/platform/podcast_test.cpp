#include "core/app.h"
#include "core/sources.h"
#include "downloads.h"
#include "podcast_request.h"
#include "podcast_store.h"
#include "podcasts.h"
#include <QCheckBox>
#include <QCryptographicHash>
#include <QDialogButtonBox>
#include <QDir>
#include <QFile>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QMessageBox>
#include <QPlainTextEdit>
#include <QPushButton>
#include <QScrollBar>
#include <QScroller>
#include <QSqlQuery>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTemporaryDir>
#include <QTimer>
#include <QtTest>

using namespace videre::podcasts;

class PodcastTest final : public QObject {
    Q_OBJECT

    const QUrl source{"https://publisher.example/rss"};
    const QUrl document{"https://cdn.example/sub/feed.xml"};

    Feed rss(QByteArray items) const {
        return parseFeed("<rss><channel><title>News</title>" + items + "</channel></rss>", source, document);
    }

    static bool saveDownload(videre::Store &store, videre::MediaItem &item) {
        QDir directory(store.profileDir() + "/downloads");
        if (!directory.mkpath("."))
            return false;
        const auto hash = QCryptographicHash::hash(item.key().toUtf8(), QCryptographicHash::Sha256).toHex();
        QFile local(directory.filePath(QString::fromLatin1(hash) + ".mp3"));
        if (!local.open(QIODevice::WriteOnly) || local.write("fixture") != 7)
            return false;
        local.close();
        item.url = QUrl::fromLocalFile(local.fileName());
        item.extra.insert("downloaded", true);
        item.extra.insert("downloadBytes", local.size());
        store.save("downloads", item);
        return true;
    }

private slots:
    void publisherPolicy();
    void androidEpisodeAndTimelineIdentity();
    void privateModeSuspendsAutomaticRefresh();
    void privateDatabaseFiles();
    void idleUntilOpened();
    void emptyFeedGuidanceFits();
    void filterRefreshesOnlyChangedSelection();
    void scrollsEpisodesWithoutStartingPlayback();
    void subscriptionsViewAddsAndRemovesFeed();
    void refreshAndRetainLastGoodFeed();
    void downloadLatestOnRefresh();
    void scheduledDownloadStaysWithProfile();
    void waitForDatedRelease();
    void automaticFailurePreservesLastSuccess();
    void retryScheduleUpgradesExistingLibrary();
    void transcriptFormats();
    void offlinePlaybackKeepsDownloadGrantAndProfile();
    void changedEpisodeTypeUsesCurrentFeed();
    void cancelPublisherOnProfileChange();
    void publisherRequests();
    void rssBasesTypesDatesAndIdentity();
    void atomAndAlternateSources();
    void malformedAndBounded();
    void nestedOpmlAndExport();
    void persistsTransactionallyPerProfile();
};

void PodcastTest::publisherPolicy() {
    QCOMPARE(publisherUrl(QUrl("https://EXAMPLE.com.:443")), QUrl("https://example.com/"));
    for (const auto &url :
         {"https://user@publisher.example/secret", "https://google.co.uk./private", "file:///etc/empty",
          "https://example.com/feed#fragment", "https://img.ytimg.com/x", "https://www.youtube.com/",
          "https://redirect.feedburner.com/abc", "https://accounts.googleapis.com/"})
        QVERIFY2(publisherUrl(QUrl(url)).isEmpty(), url);
    QVERIFY(!publisherUrl(QUrl("https://notyoutube.com/path?ref=youtube.com")).isEmpty());
}

void PodcastTest::androidEpisodeAndTimelineIdentity() {
    const QUrl feedUrl("https://publisher.example/feed.xml?private=token");
    const auto parse = [&](QByteArray body) {
        const auto feed =
            parseFeed("<rss><channel><title>Local podcast</title><item>" + body + "</item></channel></rss>",
                      feedUrl, feedUrl);
        return toItem(feed.episodes.value(0), feed.show.title);
    };
    const QByteArray audio(R"(<enclosure url="/one.mp3" type="audio/mpeg"/>)");
    const QByteArray video(R"(<enclosure url="movie.mp4" type="video/MP4; codecs=avc1"/>)");
    const auto first = parse("<guid>episode-one</guid>" + audio);
    QCOMPARE(first.id, QString("e8587378a83bebb35d36848e51eda5e88d0f75eb60d0bc5add954a05d9045fee"));
    QCOMPARE(first.extra.value("syncTimelineId").toString(),
             QString("046e6f3b95f7874e1652685201eb8444ef86a9ba63500ce4108c25782eb5114d"));
    const auto updated = parse(R"(<guid>episode-one</guid><enclosure url="/fresh.mp3" type="audio/mpeg"/>)");
    QCOMPARE(updated.id, first.id);
    QCOMPARE(updated.extra.value("syncTimelineId").toString(),
             QString("a1a628093ee3e774a5c6d51bc408678bff0c9201dfc35c379ea2b2763f148adf"));
    const auto mixed = parse("<guid/>" + audio + video);
    QCOMPARE(mixed.id, QString("3085732469798598ed08e545593d7f01820f56e014b83d8a677d6fd455ea8d1e"));
    QCOMPARE(mixed.id, parse(audio).id);
    QCOMPARE(mixed.extra.value("syncTimelineId").toString(),
             QString("006f48059e91a26a887c77677f7e0a16e6cefc408650291b7e3068f096b683db"));
    const auto inferred = parse(R"(<enclosure url="/one.mp3"/>)" + video);
    QCOMPARE(inferred.id, QString("57cb0de417e03534b6925a08aee436c461b2bac302976cf56b1bc2913def6247"));
    QCOMPARE(parse("<guid>  part\none  </guid><id>other</id>" + audio).id,
             parse("<guid>part one</guid>" + audio).id);
}

void PodcastTest::rssBasesTypesDatesAndIdentity() {
    const auto first = rss(R"(<item xml:base="../audio/"><guid>1</guid><title>First</title>
          <pubDate>Mon, 18 Jan 2021 17:26:00 EST</pubDate><duration>01:12:02</duration>
          <description><![CDATA[<p>News &amp; music</p><script>hidden</script>]]></description>
          <enclosure url="one.mp3" type="audio/mpeg"/>
          <media:group xmlns:media="http://search.yahoo.com/mrss/" xml:base="movies/">
          <media:content url="sample.mp4" expression="sample"/><media:content url="full.mp4"/></media:group>
          <p:transcript xmlns:p="https://podcastindex.org/namespace/1.0" language="en"
            url="one.vtt" type="text/vtt"/></item>
          <item><guid>1</guid><enclosure url="duplicate.mp3"/></item>
          <item><enclosure url="https://www.youtube.com/x" type="audio/mp3"/></item>
          <item><enclosure type="text/html" url="poster.mp3"/></item>)");
    QVERIFY2(first.error.isEmpty(), qPrintable(first.error));
    QCOMPARE(first.show.url, source);
    QCOMPARE(first.episodes.size(), 1);
    const auto episode = first.episodes.first();
    QCOMPARE(episode.title, QString("First"));
    QCOMPARE(episode.description, QString("News & music"));
    QCOMPARE(episode.media, QUrl("https://cdn.example/audio/movies/full.mp4"));
    QCOMPARE(episode.mime, QString("video/mp4"));
    QCOMPARE(episode.published.toString(Qt::ISODate), QString("2021-01-18T22:26:00Z"));
    QCOMPARE(episode.seconds, 4322);
    QCOMPARE(episode.transcripts.size(), 1);
    QCOMPARE(episode.transcripts.first().url, QUrl("https://cdn.example/audio/one.vtt"));
    const auto changed = rss(R"(<item><guid>1</guid><enclosure url="changed.mp3"/></item>)");
    QCOMPARE(changed.episodes.first().id, episode.id);
}

void PodcastTest::atomAndAlternateSources() {
    const auto atom = parseFeed(R"(<feed xmlns="http://www.w3.org/2005/Atom"><title>Show</title>
          <entry><id>tag:podcast.example,2025:2</id><title>Two</title>
          <published>2025-03-22T14:00:00+02:00</published>
          <link rel="alternate" href="two.html"/><link rel="enclosure" href="two.aac"/></entry></feed>)",
                                source, document);
    QVERIFY2(atom.error.isEmpty(), qPrintable(atom.error));
    QCOMPARE(atom.episodes.size(), 1);
    QCOMPARE(atom.episodes.first().media, QUrl("https://cdn.example/sub/two.aac"));
    QCOMPARE(atom.episodes.first().published.toString(Qt::ISODate), QString("2025-03-22T12:00:00Z"));
    const auto alternate = rss(R"(<item xmlns:p="https://podcastindex.org/namespace/1.0">
          <p:alternateEnclosure type="audio/mpeg"><p:source uri="a.mp3"/></p:alternateEnclosure></item>)");
    QCOMPARE(alternate.episodes.size(), 1);
    QCOMPARE(alternate.episodes.first().mime, QString("audio/mpeg"));
}

void PodcastTest::malformedAndBounded() {
    for (const auto &data :
         {"<html/>", "<rss><channel></rss>", "<rss/>", "<!DOCTYPE feed><feed><title>Feed</title></feed>",
          "<rss><channel><title>News</title></channel></rss><broken>"})
        QVERIFY2(!parseFeed(data, source, source).error.isEmpty(), data);
    QVERIFY(!rss(R"(<item><enclosure type="audio/mpeg" url=""/></item>)").error.isEmpty());
    QVERIFY(!parseFeed(QByteArray(maxFeedBytes + 1, ' '), source, source).error.isEmpty());
    QByteArray items;
    for (int i = 0; i <= maxEpisodes; ++i)
        items += "<item><enclosure url=\"" + QByteArray::number(i) + ".mp3\"/></item>";
    QCOMPARE(rss(items).episodes.size(), maxEpisodes);
}

void PodcastTest::nestedOpmlAndExport() {
    const auto data = parseOpml(R"(<opml><body><outline text="folder">
          <outline text="Books &amp; music" xmlUrl="https://shows.example/1?a=1&amp;b=2"/>
          <outline title="News" xmlUrl="https://shows.example/2"/>
          <outline xmlUrl="https://shows.example/2"/><outline xmlUrl="https://youtube.com/3"/>
          </outline></body></opml>)");
    QVERIFY2(data.error.isEmpty(), qPrintable(data.error));
    QCOMPARE(data.shows.size(), 2);
    QCOMPARE(data.rejected, 1);
    const auto exported = parseOpml(writeOpml(data.shows));
    QCOMPARE(exported.shows.size(), 2);
    QCOMPARE(exported.shows.first().title, QString("Books & music"));
    QCOMPARE(exported.shows.first().url, data.shows.first().url);
    QVERIFY(!parseOpml("<!DOCTYPE opml><opml><body/></opml>").error.isEmpty());
    QVERIFY(!parseOpml("<opml><body>").error.isEmpty());
    QVERIFY(!parseOpml(QByteArray(maxOpmlBytes + 1, ' ')).error.isEmpty());
}

void PodcastTest::persistsTransactionallyPerProfile() {
    QTemporaryDir profile;
    QTemporaryDir second;
    QVERIFY(profile.isValid() && second.isValid());
    const auto feed = rss(R"(<item><guid>1</guid><enclosure url="one.mp3"/></item>)");
    const auto id = feed.episodes.first().id;
    {
        PodcastStore store(profile.path());
        QVERIFY(store.ready());
        QVERIFY(store.save(feed));
        QVERIFY(store.setRefresh(source, 0));
        QVERIFY(!store.setRefresh(source, -1));
        QVERIFY(!store.setRefresh(source, 17));
        auto update = feed;
        update.show.title = "Refreshed";
        QVERIFY(store.save(update));
        update.show.title = "Invalid";
        update.episodes.append(feed.episodes.first());
        QVERIFY(!store.save(update));
        QVERIFY(!store.save(rss("<item>")));
        QVERIFY(!PodcastStore(second.path()).find(id));
    }
    PodcastStore store(profile.path());
    const auto shows = store.subscriptions();
    QCOMPARE(shows.size(), 1);
    QCOMPARE(shows.first().title, QString("Refreshed"));
    QCOMPARE(shows.first().refreshMinutes, 0);
    QCOMPARE(store.episodes(source).size(), 1);
    const auto item = store.find(id);
    QVERIFY(item.has_value());
    QCOMPARE(item->url, QUrl("https://cdn.example/sub/one.mp3"));
    QVERIFY(store.unsubscribe(source));
    QVERIFY(!store.find(id));
    QVERIFY(store.episodes(source).isEmpty());
}

void PodcastTest::publisherRequests() {
    QTcpServer server;
    QVERIFY(server.listen(QHostAddress::LocalHost));
    const auto base = QUrl("http://127.0.0.1:" + QString::number(server.serverPort()));
    int calls = 0;
    connect(&server, &QTcpServer::newConnection, &server, [&] {
        auto *socket = server.nextPendingConnection();
        connect(socket, &QTcpSocket::readyRead, socket, [&, socket] {
            if (!socket->peek(socket->bytesAvailable()).contains("\r\n\r\n"))
                return;
            const QByteArray request = socket->readAll();
            ++calls;
            QVERIFY(!request.toLower().contains("cookie:"));
            QVERIFY(!request.toLower().contains("authorization:"));
            if (request.startsWith("GET /start "))
                socket->write("HTTP/1.1 302 Found\r\nSet-Cookie: test=123\r\nLocation: /news\r\n\r\n");
            else if (request.startsWith("GET /blocked "))
                socket->write("HTTP/1.1 302 Found\r\nLocation: file:///private-token\r\n\r\n");
            else if (request.startsWith("GET /credentials "))
                socket->write("HTTP/1.1 302 Found\r\nLocation: http://user:password@127.0.0.1:" +
                              QByteArray::number(server.serverPort()) + "/news\r\n\r\n");
            else if (request.startsWith("GET /too-big "))
                socket->write("HTTP/1.1 200 OK\r\nContent-Length: 4194305\r\n\r\nx");
            else
                socket->write("HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\nrss");
            socket->disconnectFromHost();
        });
    });
    QList<Response> responses;
    QObject context;
    auto request = [&](const char *path) {
        fetch(&context, QNetworkProxy::NoProxy, base.resolved(QUrl(path)), "application/rss+xml",
              [&](Response response) { responses.append(response); });
    };
    request("/start");
    QTRY_COMPARE(responses.size(), 1);
    QCOMPARE(responses.first().document.path(), QString("/news"));
    QCOMPARE(responses.first().data, QByteArray("rss"));
    QCOMPARE(calls, 2);
    request("/blocked");
    QTRY_COMPARE(responses.size(), 2);
    QVERIFY(!responses.last().error.isEmpty());
    QVERIFY(!responses.last().error.contains("private-token"));
    request("/too-big");
    QTRY_COMPARE(responses.size(), 3);
    QVERIFY(!responses.last().error.isEmpty());
    QCOMPARE(calls, 4);
    request("/credentials");
    QTRY_COMPARE(responses.size(), 4);
    QVERIFY(!responses.last().error.isEmpty());
    QVERIFY(!responses.last().error.contains("password"));
    QCOMPARE(calls, 5);
}

void PodcastTest::offlinePlaybackKeepsDownloadGrantAndProfile() {
    QTemporaryDir profile;
    QVERIFY(profile.isValid());
    videre::Store store(profile.path());
    videre::App app(store);
    auto feed = rss(R"(<item><guid>1</guid><title>One</title><description>Updated</description>
                          <enclosure url="one.mp3"/></item>)");
    feed.show.refreshMinutes = 0;
    QVERIFY(PodcastStore(store.profileDir()).save(feed));
    std::unique_ptr<QWidget> page(videre::createPodcastsPage(app));
    auto *episodes = page->findChild<QListWidget *>("podcastEpisodes");
    auto *play = page->findChild<QPushButton *>("playPodcast");
    auto *download = page->findChild<QPushButton *>("downloadPodcast");
    auto *queue = page->findChild<QPushButton *>("queuePodcast");
    QVERIFY(episodes && play && download && queue);
    QCOMPARE(episodes->count(), 1);
    QSignalSpy downloads(&app, &videre::App::downloadRequested);
    download->click();
    QCOMPARE(downloads.size(), 1);
    auto item = qvariant_cast<videre::MediaItem>(downloads.first().first());
    QCOMPARE(item.id, feed.episodes.first().id);
    const auto online = item;
    std::unique_ptr<QWidget> library(videre::createDownloadsPage(app));
    auto oldRecording = feed.episodes.first();
    oldRecording.media = QUrl("https://cdn.example/sub/older.mp3");
    const auto savedTimeline = toItem(oldRecording, feed.show.title).extra.value("syncTimelineId");
    QVERIFY(savedTimeline != item.extra.value("syncTimelineId"));
    item.extra.insert("syncTimelineId", savedTimeline);
    item.description = "Original";
    QVERIFY(saveDownload(store, item));
    QFile local(item.url.toLocalFile());
    QTRY_VERIFY(!download->isEnabled());
    QSignalSpy requested(&app, &videre::App::resolveRequested);
    QSignalSpy resolved(&app, &videre::App::resolved);
    queue->click();
    QCOMPARE(app.queue().size(), 1);
    QCOMPARE(app.queue().first().url, item.url);
    QCOMPARE(app.queue().first().description, QString("Updated"));
    QCOMPARE(app.queue().first().extra.value("syncTimelineId"), savedTimeline);
    QCOMPARE(app.queue().first().extra.value("downloadBytes").toInteger(), local.size());
    play->click();
    QTRY_COMPARE(resolved.size(), 1);
    const auto media = qvariant_cast<videre::Source>(resolved.first().at(1));
    QVERIFY2(media.error.isEmpty(), qPrintable(media.error));
    QCOMPARE(media.url, item.url);
    QCOMPARE(media.item.description, QString("Updated"));
    QCOMPARE(media.item.extra.value("syncTimelineId"), savedTimeline);
    QCOMPARE(media.item.extra.value("downloadBytes").toInteger(), local.size());
    QVERIFY(requested.isEmpty());

    QVERIFY(local.resize(2));
    queue->click();
    QCOMPARE(app.queue().size(), 2);
    QCOMPARE(app.queue().last().url, online.url);
    QVERIFY(!app.queue().last().extra.value("downloaded").toBool());
    QCOMPARE(app.queue().last().extra.value("syncTimelineId"), online.extra.value("syncTimelineId"));
    QVERIFY(download->isEnabled());
    play->click();
    QTRY_COMPARE(requested.size(), 1);
    QCOMPARE(requested.first().at(1).value<videre::MediaItem>().url, online.url);
    QVERIFY(local.remove());
    play->click();
    QTRY_COMPARE(requested.size(), 2);
    QCOMPARE(requested.last().at(1).value<videre::MediaItem>().url, online.url);
    QCOMPARE(resolved.size(), 1);
    const auto first = store.profileId();
    QVERIFY(store.switchProfile(store.addProfile("Other")));
    QCOMPARE(episodes->count(), 0);
    QVERIFY(!videre::podcastEpisode(store, item.id));
    QVERIFY(store.switchProfile(first));
    QCOMPARE(episodes->count(), 1);
    QVERIFY(videre::podcastEpisode(store, item.id));
}

void PodcastTest::changedEpisodeTypeUsesCurrentFeed() {
    QTemporaryDir profile;
    QVERIFY(profile.isValid());
    videre::Store store(profile.path());
    videre::App app(store);
    auto feed = rss(R"(<item><guid>1</guid><enclosure url="one.mp4" type="video/mp4"/></item>)");
    feed.show.refreshMinutes = 0;
    QVERIFY(PodcastStore(store.profileDir()).save(feed));
    const auto online = toItem(feed.episodes.first(), feed.show.title);
    const auto old = rss(R"(<item><guid>1</guid><enclosure url="one.mp3" type="audio/mpeg"/></item>)");
    auto saved = toItem(old.episodes.first(), old.show.title);
    QCOMPARE(saved.id, online.id);
    QVERIFY(saved.isAudio() && !online.isAudio());
    QVERIFY(saveDownload(store, saved));
    videre::Downloads library(app);
    QCOMPARE(library.media(0).url, saved.url);
    std::unique_ptr<QWidget> page(videre::createPodcastsPage(app));
    auto *play = page->findChild<QPushButton *>("playPodcast");
    auto *queue = page->findChild<QPushButton *>("queuePodcast");
    auto *download = page->findChild<QPushButton *>("downloadPodcast");
    QVERIFY(play && queue && download);
    queue->click();
    QCOMPARE(app.queue().size(), 1);
    QCOMPARE(app.queue().first().url, online.url);
    QVERIFY(download->isEnabled());
    QSignalSpy requested(&app, &videre::App::resolveRequested);
    play->click();
    QTRY_COMPARE(requested.size(), 1);
    QCOMPARE(requested.first().at(1).value<videre::MediaItem>().url, online.url);
    QVERIFY(!requested.first().at(2).toBool());
}

void PodcastTest::cancelPublisherOnProfileChange() {
    QTemporaryDir dir;
    QVERIFY(dir.isValid());
    QTcpServer server;
    QVERIFY(server.listen(QHostAddress::LocalHost));
    const auto url = QUrl("http://127.0.0.1:" + QString::number(server.serverPort()) + "/feed");
    videre::Store store(dir.path());
    videre::App app(store);
    const auto first = store.profileId();
    const auto second = store.addProfile("Other");
    auto feed = parseFeed("<rss><channel><title>Saved</title></channel></rss>", url, url);
    feed.show.refreshMinutes = 0;
    QVERIFY(PodcastStore(store.profileDir()).save(feed));
    std::unique_ptr<QWidget> page(videre::createPodcastsPage(app));
    auto *refresh = page->findChild<QPushButton *>("refreshPodcast");
    QVERIFY(refresh && refresh->isEnabled());
    refresh->click();
    QTRY_VERIFY(server.hasPendingConnections());
    auto *socket = server.nextPendingConnection();
    QTRY_VERIFY(socket->bytesAvailable() > 0);
    QVERIFY(store.switchProfile(second));
    QTRY_COMPARE(socket->state(), QAbstractSocket::UnconnectedState);
    QVERIFY(PodcastStore(store.profileDir()).subscriptions().isEmpty());
    QVERIFY(store.switchProfile(first));
    QCOMPARE(PodcastStore(store.profileDir()).subscriptions().first().title, QString("Saved"));
}

void PodcastTest::transcriptFormats() {
    const auto json = R"({"segments":[{"speaker":"A","body":"Hello"},{"speaker":"A","body":"there."},
                                        {"speaker":"B","body":"Welcome."}]})";
    QCOMPARE(transcriptText(json, "application/json"), QString("A: Hello there.\n\nB: Welcome."));
    QCOMPARE(transcriptText("WEBVTT\n\nNOTE test\n\n00:01.000 --> 00:03.000\n<v Ana>Hello</v>\n", "text/vtt"),
             QString("Ana: Hello"));
    QCOMPARE(transcriptText("1\r\n00:00:03,500 --> 00:00:04,000\r\nSubtitle\r\n", "application/srt"),
             QString("Subtitle"));
    QCOMPARE(transcriptText("<html><head><title>Hidden</title></head><body><p>One</p><p>Two</p></body></html>",
                            "text/html"),
             QString("One\nTwo"));
    QVERIFY(transcriptText(QByteArray(maxFeedBytes + 1, 'x'), "text/plain").isEmpty());
}

void PodcastTest::idleUntilOpened() {
    QTemporaryDir dir;
    QVERIFY(dir.isValid());
    videre::Store store(dir.path());
    videre::App app(store);
    const QDir profile(store.profileDir());
    std::unique_ptr<QWidget> page(videre::createPodcastsPage(app));
    QVERIFY(!profile.exists("podcasts.sqlite3"));
    page->show();
    QVERIFY(profile.exists("podcasts.sqlite3"));
    auto *add = page->findChild<QPushButton *>("addPodcast");
    QVERIFY(add && add->isEnabled());
}

void PodcastTest::emptyFeedGuidanceFits() {
    QTemporaryDir dir;
    QVERIFY(dir.isValid());
    videre::Store store(dir.path());
    videre::App app(store);
    std::unique_ptr<QWidget> page(videre::createPodcastsPage(app));
    QVERIFY(QMetaObject::invokeMethod(page.get(), "setSubscriptionsView", Q_ARG(bool, true)));
    page->show();
    auto *empty = page->findChild<QWidget *>("podcastEmpty");
    QVERIFY(empty && empty->isVisible());
    auto *help = empty->findChild<QLabel *>("muted");
    QVERIFY(help && help->isVisible() && help->hasHeightForWidth());
    for (const int width : {1040, 400, 1040}) {
        page->resize(width, 720);
        QCoreApplication::processEvents();
        const int required = help->heightForWidth(help->width());
        QVERIFY(required > 0);
        QVERIFY2(help->height() >= required,
                 qPrintable(QString("Label %1 × %2 needs %3 px of height")
                                .arg(help->width()).arg(help->height()).arg(required)));
    }
}

void PodcastTest::filterRefreshesOnlyChangedSelection() {
    QTemporaryDir dir;
    QVERIFY(dir.isValid());
    videre::Store store(dir.path());
    videre::App app(store);
    auto feed = rss(R"(<item><title>First</title><description>Intro</description><enclosure url="a.mp3"/></item>
                       <item><title>Second</title><description>Review</description><enclosure url="b.mp3"/></item>)");
    feed.show.refreshMinutes = 0;
    QCOMPARE(feed.episodes.size(), 2);
    QVERIFY(PodcastStore(store.profileDir()).save(feed));
    store.setProgress(toItem(feed.episodes.last(), feed.show.title), 83000);
    int lookups = 0;
    videre::PlaybackSources::forApp(app).download = [&](const videre::MediaItem &) {
        ++lookups;
        return std::optional<videre::MediaItem>{};
    };
    std::unique_ptr<QWidget> page(videre::createPodcastsPage(app));
    auto *filter = page->findChild<QLineEdit *>();
    auto *notes = page->findChild<QPlainTextEdit *>();
    auto *play = page->findChild<QPushButton *>("playPodcast");
    QVERIFY(filter && notes && play);
    QCOMPARE(notes->toPlainText(), QString("Intro"));
    lookups = 0;
    filter->setText("Sec");
    QCOMPARE(notes->toPlainText(), QString("Review"));
    QCOMPARE(play->text(), QString("Resume 1:23"));
    QCOMPARE(lookups, 1);
    notes->selectAll();
    filter->setText("Second");
    QVERIFY(notes->textCursor().hasSelection());
    QCOMPARE(lookups, 1);
    filter->setText("Unknown");
    QVERIFY(!play->isEnabled());
    QVERIFY(notes->toPlainText().isEmpty());
    QCOMPARE(lookups, 1);
    filter->clear();
    QVERIFY(play->isEnabled());
    QCOMPARE(play->text(), QString("Play"));
    QCOMPARE(notes->toPlainText(), QString("Intro"));
    QCOMPARE(lookups, 2);
}

void PodcastTest::scrollsEpisodesWithoutStartingPlayback() {
    QTemporaryDir dir;
    QVERIFY(dir.isValid());
    videre::Store store(dir.path());
    videre::App app(store);
    QByteArray episodes;
    for (int i = 0; i < 40; ++i) {
        const auto number = QByteArray::number(i);
        episodes += "<item><title>Episode " + number + "</title><enclosure url='/" + number + ".mp3'/></item>";
    }
    auto feed = rss(episodes);
    feed.show.refreshMinutes = 0;
    QVERIFY(PodcastStore(store.profileDir()).save(feed));
    std::unique_ptr<QWidget> page(videre::createPodcastsPage(app));
    page->setStyleSheet("QScrollBar:vertical { width: 0; } QScrollBar:horizontal { height: 0; }");
    page->resize(660, 440);
    page->show();
    QVERIFY(QTest::qWaitForWindowExposed(page.get()));
    auto *shows = page->findChild<QListWidget *>("podcastShows");
    auto *list = page->findChild<QListWidget *>("podcastEpisodes");
    auto *notes = page->findChild<QPlainTextEdit *>();
    QVERIFY(shows && list && notes);
    QCOMPARE(list->count(), 40);
    auto *viewport = list->viewport();
    auto *bar = list->verticalScrollBar();
    QVERIFY(bar->maximum() > 0);
    QCOMPARE(viewport->size(), list->contentsRect().size());
    QSignalSpy playback(&app, &videre::App::resolveRequested);
    list->setFocus();
    QTest::keyClick(list, Qt::Key_End);
    QCOMPARE(list->currentRow(), list->count() - 1);
    QTRY_VERIFY(bar->value() > 0);
    QTest::keyClick(list, Qt::Key_Home);
    QTRY_COMPARE(bar->value(), 0);
    const QPoint start(viewport->width() / 2, 3 * viewport->height() / 4);
    const QPoint end(start.x(), viewport->height() / 4);
    auto touch = QTest::touchEvent(viewport, QTest::createTouchDevice(), false);
    touch.press(0, start, viewport).commit();
    touch.move(0, (start + end) / 2, viewport).commit();
    touch.move(0, end, viewport).commit();
    QTRY_VERIFY(bar->value() > 0);
    touch.release(0, end, viewport).commit();
    QScroller::scroller(viewport)->stop();
    QVERIFY(playback.isEmpty());
    QVERIFY(app.queue().isEmpty());
    QVERIFY(QScroller::hasScroller(shows->viewport()));
    QVERIFY(QScroller::hasScroller(notes->viewport()));
    QTest::keyClick(list, Qt::Key_Return);
    QTRY_COMPARE(playback.size(), 1);
    const auto episode = playback.first().at(1).value<videre::MediaItem>();
    QCOMPARE(episode.kind, videre::Kind::Episode);
    QCOMPARE(episode.author, feed.show.title);
    QVERIFY(episode.authorId.isEmpty());
}

void PodcastTest::subscriptionsViewAddsAndRemovesFeed() {
    QTemporaryDir dir;
    QVERIFY(dir.isValid());
    QTcpServer server;
    QVERIFY(server.listen(QHostAddress::LocalHost));
    const auto url = "http://127.0.0.1:" + QString::number(server.serverPort()) + "/feed";
    videre::Store store(dir.path());
    videre::App app(store);
    std::unique_ptr<QWidget> page(videre::createPodcastsPage(app));
    page->show();
    auto *title = page->findChild<QLabel *>("pageTitle");
    auto *empty = page->findChild<QWidget *>("podcastEmpty");
    auto *shows = page->findChild<QListWidget *>("podcastShows");
    auto *add = page->findChild<QPushButton *>("addPodcast");
    auto *manage = page->findChild<QPushButton *>("managePodcasts");
    auto *remove = page->findChild<QPushButton *>("unsubscribePodcast");
    auto *status = page->findChild<QLabel *>("podcastStatus");
    QVERIFY(title && empty && shows && add && manage && remove && status);
    QCOMPARE(title->text(), QString("Podcasts"));
    QVERIFY(QMetaObject::invokeMethod(page.get(), "setSubscriptionsView", Q_ARG(bool, true)));
    QCOMPARE(title->text(), QString("RSS feeds"));
    QVERIFY(empty->isVisible() && !shows->isVisible() && !remove->isVisible());
    QVERIFY(add->isVisible() && add->isEnabled() && manage->isVisible() && manage->menu());

    QTimer::singleShot(0, page.get(), [&] {
        auto *dialog = page->findChild<QDialog *>();
        QVERIFY(dialog);
        QTimer::singleShot(0, dialog, &QDialog::reject);
        auto *address = dialog->findChild<QLineEdit *>();
        auto *buttons = dialog->findChild<QDialogButtonBox *>();
        auto *error = dialog->findChild<QLabel *>("feedError");
        QVERIFY(address && buttons && error);
        const QString blocked = "https://www.youtube.com/feeds/videos.xml";
        address->setText(blocked);
        buttons->button(QDialogButtonBox::Ok)->click();
        QVERIFY(dialog->isVisible() && error->isVisible());
        QVERIFY(error->text().contains("YouTube"));
        QCOMPARE(address->text(), blocked);
        address->setText(url);
        buttons->button(QDialogButtonBox::Ok)->click();
    });
    add->click();
    QTRY_VERIFY(server.hasPendingConnections());
    auto *socket = server.nextPendingConnection();
    QTRY_VERIFY(socket->bytesAvailable() > 0);
    socket->readAll();
    const QByteArray data = "<rss><channel><title>New show</title></channel></rss>";
    socket->write("HTTP/1.1 200 OK\r\nContent-Length: " + QByteArray::number(data.size()) +
                  "\r\nConnection: close\r\n\r\n" + data);
    socket->disconnectFromHost();
    QTRY_COMPARE(shows->count(), 1);
    QVERIFY(!empty->isVisible() && shows->isVisible() && remove->isEnabled());
    QVERIFY(status->text().contains("audio or video"));
    QVERIFY(QMetaObject::invokeMethod(page.get(), "setSubscriptionsView", Q_ARG(bool, false)));
    QCOMPARE(title->text(), QString("Podcasts"));
    QCOMPARE(shows->count(), 1);
    QTimer::singleShot(0, page.get(), [&] {
        auto *dialog = page->findChild<QMessageBox *>();
        QVERIFY(dialog);
        dialog->button(QMessageBox::Yes)->click();
    });
    remove->click();
    QCOMPARE(shows->count(), 0);
    QVERIFY(empty->isVisible() && !shows->isVisible() && !remove->isVisible());
    QVERIFY(add->isEnabled() && manage->isEnabled());
    QVERIFY(!status->text().isEmpty());
    QVERIFY(PodcastStore(store.profileDir()).subscriptions().isEmpty());
}

void PodcastTest::downloadLatestOnRefresh() {
    QTemporaryDir dir;
    QVERIFY(dir.isValid());
    QTcpServer server;
    QVERIFY(server.listen(QHostAddress::LocalHost));
    const auto url = QUrl("http://127.0.0.1:" + QString::number(server.serverPort()) + "/feed");
    videre::Store store(dir.path());
    videre::App app(store);
    auto episode = [](int day) {
        const auto stamp = QDate(2025, 1, day).toString(Qt::ISODate).toUtf8();
        return "<item><guid>" + stamp + "</guid><title>" + stamp + "</title><pubDate>" + stamp +
               "T10:00:00Z</pubDate><enclosure url='/" + stamp + ".mp3'/></item>";
    };
    auto xml = [](const QByteArray &items) {
        return "<rss><channel><title>News</title>" + items + "</channel></rss>";
    };
    auto feed = parseFeed(xml(episode(1)), url, url);
    feed.show.refreshMinutes = 0;
    QVERIFY(PodcastStore(store.profileDir()).save(feed));
    QStringList paused;
    std::unique_ptr<QWidget> page(videre::createPodcastsPage(
        app, nullptr, [&](const QString &id) { paused.append(id); }));
    auto *refresh = page->findChild<QPushButton *>("refreshPodcast");
    auto *automatic = page->findChild<QCheckBox *>("downloadLatestPodcast");
    QVERIFY(refresh && automatic && !automatic->isChecked());
    QList<videre::MediaItem> requests;
    connect(&app, &videre::App::downloadRequested, this,
            [&](const videre::MediaItem &item) { requests.append(item); });
    auto update = [&](const QByteArray &items) {
        const auto data = xml(items);
        refresh->click();
        QTRY_VERIFY(server.hasPendingConnections());
        auto *socket = server.nextPendingConnection();
        QTRY_VERIFY(socket->bytesAvailable() > 0);
        socket->readAll();
        socket->write("HTTP/1.1 200 OK\r\nContent-Length: " + QByteArray::number(data.size()) +
                      "\r\nConnection: close\r\n\r\n" + data);
        socket->disconnectFromHost();
        QTRY_VERIFY(refresh->isEnabled());
        QVERIFY(!server.hasPendingConnections());
    };
    update(episode(2));
    automatic->click();
    QVERIFY(automatic->isChecked());
    QVERIFY(requests.isEmpty());
    update(episode(3) + episode(5) + episode(4));
    QCOMPARE(requests.size(), 1);
    const auto latest = parseFeed(xml(episode(5)), url, url);
    QCOMPARE(requests.first().id, latest.episodes.first().id);
    QVERIFY(requests.first().extra.value("automaticEpisode").toBool());
    QCOMPARE(requests.first().extra.value("podcastShowId").toString(),
             QString::fromLatin1(QCryptographicHash::hash(url.toEncoded(), QCryptographicHash::Sha256).toHex()));
    update(episode(5));
    update(episode(4));
    update(episode(5));
    QCOMPARE(requests.size(), 1);
    const auto queued = toItem(parseFeed(xml(episode(6)), url, url).episodes.first(), "News");
    store.save("downloadQueue", queued);
    update(episode(6));
    auto saved = toItem(parseFeed(xml(episode(7)), url, url).episodes.first(), "News");
    QVERIFY(saveDownload(store, saved));
    update(episode(7));
    QCOMPARE(requests.size(), 1);
    store.setSetting("incognito", true);
    QCOMPARE(paused, QStringList{QString()});
    QVERIFY(!automatic->isEnabled());
    update(episode(8));
    store.setSetting("incognito", false);
    QVERIFY(automatic->isEnabled());
    update(episode(8));
    QCOMPARE(requests.size(), 1);
    automatic->click();
    QCOMPARE(paused.size(), 2);
    QCOMPARE(paused.last(), requests.first().extra.value("podcastShowId").toString());
    update(episode(9));
    QCOMPARE(requests.size(), 1);
    QVERIFY(store.contains("downloadQueue", queued));
    QVERIFY(store.contains("downloads", saved));
    QVERIFY(QFile::exists(saved.url.toLocalFile()));
}

void PodcastTest::waitForDatedRelease() {
    QTemporaryDir profile;
    QVERIFY(profile.isValid());
    PodcastStore cache(profile.path());
    auto feed = rss(R"(<item><guid>scheduled</guid><enclosure url="/soon.mp3"/></item>)");
    auto &episode = feed.episodes.first();
    episode.published = feed.show.updated.addDays(10);
    QVERIFY(cache.save(feed));
    QVERIFY(cache.setDownloadLatest(source, true));
    QVERIFY(!cache.latestDownload(feed));
    feed.show.updated = episode.published;
    QVERIFY(cache.latestDownload(feed));
    QVERIFY(cache.save(feed));
    QVERIFY(!cache.latestDownload(feed));
    episode.published = episode.published.addDays(1);
    feed.show.updated = episode.published;
    QVERIFY(!cache.latestDownload(feed));
    episode.published = {};
    episode.id = "undated";
    QVERIFY(!cache.latestDownload(feed));
}

void PodcastTest::scheduledDownloadStaysWithProfile() {
    QTemporaryDir dir;
    QVERIFY(dir.isValid());
    QTcpServer server;
    QVERIFY(server.listen(QHostAddress::LocalHost));
    const auto url = QUrl("http://127.0.0.1:" + QString::number(server.serverPort()) + "/feed");
    videre::Store store(dir.path());
    const auto original = store.profileId();
    const auto second = store.addProfile("Second");
    auto feed = parseFeed("<rss><channel><title>Saved</title></channel></rss>", url, url);
    feed.show.updated = QDateTime::currentDateTimeUtc().addDays(-1);
    PodcastStore cache(store.profileDir());
    QVERIFY(cache.save(feed));
    QVERIFY(cache.setDownloadLatest(url, true));
    videre::App app(store);
    QSignalSpy requested(&app, &videre::App::downloadRequested);
    connect(&app, &videre::App::downloadRequested, this, [&] { QVERIFY(store.switchProfile(second)); });
    std::unique_ptr<QWidget> page(videre::createPodcastsPage(app));
    auto *automatic = page->findChild<QCheckBox *>("downloadLatestPodcast");
    QVERIFY(automatic && automatic->isChecked());
    QTRY_VERIFY(server.hasPendingConnections());
    auto *socket = server.nextPendingConnection();
    QTRY_VERIFY(socket->bytesAvailable() > 0);
    socket->readAll();
    const QByteArray body(R"(<rss><channel><title>News</title><item><title>Published</title>
        <pubDate>2025-01-12T12:00:00Z</pubDate><enclosure url="/one.mp3"/></item>
        <item><title>Undated</title><enclosure url="/two.mp3"/></item></channel></rss>)");
    socket->write("HTTP/1.1 200 OK\r\nContent-Length: " + QByteArray::number(body.size()) +
                  "\r\nConnection: close\r\n\r\n" + body);
    socket->disconnectFromHost();
    QTRY_COMPARE(requested.size(), 1);
    QCOMPARE(requested.first().first().value<videre::MediaItem>().title, QString("Published"));
    QCOMPARE(store.profileId(), second);
    QVERIFY(!automatic->isChecked());
    QVERIFY(store.switchProfile(original));
    QVERIFY(automatic->isChecked());
    QCOMPARE(requested.size(), 1);
    QVERIFY(!server.hasPendingConnections());
}

void PodcastTest::automaticFailurePreservesLastSuccess() {
    QTemporaryDir dir;
    QVERIFY(dir.isValid());
    QTcpServer server;
    QVERIFY(server.listen(QHostAddress::LocalHost));
    const auto url = QUrl("http://127.0.0.1:" + QString::number(server.serverPort()) + "/feed");
    videre::Store store(dir.path());
    videre::App app(store);
    auto feed = parseFeed(R"(<rss><channel><title>Saved</title><item><enclosure url="one.mp3"/></item>
                             </channel></rss>)", url, url);
    feed.show.updated = QDateTime::fromSecsSinceEpoch(QDateTime::currentSecsSinceEpoch()).toUTC().addDays(-2);
    feed.show.refreshMinutes = 1440;
    QVERIFY(PodcastStore(store.profileDir()).save(feed));
    std::unique_ptr<QWidget> page(videre::createPodcastsPage(app));
    auto *refresh = page->findChild<QPushButton *>("refreshPodcast");
    QVERIFY(refresh);
    for (int delay : {15, 30}) {
        const auto before = QDateTime::currentSecsSinceEpoch();
        if (delay == 30)
            refresh->click();
        QTRY_VERIFY(server.hasPendingConnections());
        auto *socket = server.nextPendingConnection();
        QTRY_VERIFY(socket->bytesAvailable() > 0);
        socket->readAll();
        socket->write("HTTP/1.1 503 Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        socket->disconnectFromHost();
        QTRY_VERIFY(refresh->isEnabled());
        PodcastStore cache(store.profileDir());
        const auto shows = cache.subscriptions();
        QCOMPARE(shows.size(), 1);
        QCOMPARE(shows.first().updated, feed.show.updated);
        QCOMPARE(cache.episodes(url).size(), 1);
        const auto due = shows.first().nextRefreshAt().toSecsSinceEpoch();
        QVERIFY(due >= before + delay * 60);
        QVERIFY(due <= QDateTime::currentSecsSinceEpoch() + delay * 60);
        QVERIFY(!server.hasPendingConnections());
    }
}

void PodcastTest::retryScheduleUpgradesExistingLibrary() {
    using Result = PodcastStore::RefreshResult;
    QTemporaryDir dir;
    QVERIFY(dir.isValid());
    const auto updated = QDateTime::fromString("2025-01-01T10:00:00Z", Qt::ISODate);
    {
        auto db = QSqlDatabase::addDatabase("QSQLITE", dir.path());
        db.setDatabaseName(dir.filePath("podcasts.sqlite3"));
        QVERIFY(db.open());
        QSqlQuery query(db);
        QVERIFY(query.exec("CREATE TABLE shows(showId INTEGER PRIMARY KEY, url TEXT UNIQUE NOT NULL,"
                           "title TEXT NOT NULL, author TEXT, description TEXT, updated INTEGER NOT NULL,"
                           "refresh INTEGER NOT NULL)"));
        QVERIFY(query.prepare("INSERT INTO shows(url,title,updated,refresh) VALUES(?,'News',?,60)"));
        query.addBindValue(source.toString());
        query.addBindValue(updated.toSecsSinceEpoch());
        QVERIFY(query.exec());
    }
    QSqlDatabase::removeDatabase(dir.path());
    PodcastStore store(dir.path());
    QVERIFY(store.ready());
    auto show = store.subscriptions().value(0);
    QCOMPARE(show.title, QString("News"));
    QVERIFY(!show.downloadLatest);
    QVERIFY(store.setDownloadLatest(source, true));
    QCOMPARE(show.nextRefreshAt(), updated.addSecs(3600));
    int count = 0;
    for (int delay : {15, 30, 60, 60, 60, 60, 60, 60, 60}) {
        const auto now = show.nextRefreshAt();
        QVERIFY(store.deferRefresh(show, now, Result::Failed));
        show = store.subscriptions().value(0);
        QCOMPARE(show.updated, updated);
        QCOMPARE(show.refreshFailures, qMin(++count, 8));
        QCOMPARE(show.nextRefreshAt(), now.addSecs(delay * 60));
        QVERIFY(!show.due(show.nextRefreshAt().addSecs(-1)));
        QVERIFY(show.due(show.nextRefreshAt()));
    }
    const auto next = show.nextRefreshAt();
    QVERIFY(store.deferRefresh(show, next, Result::Cancelled));
    show = store.subscriptions().value(0);
    QCOMPARE(show.updated, updated);
    QCOMPARE(show.refreshFailures, 8);
    QCOMPARE(show.nextRefreshAt(), next.addSecs(3600));
    auto feed = rss(R"(<item><guid>1</guid><enclosure url="one.mp3"/></item>)");
    feed.show.updated = next;
    QVERIFY(store.save(feed));
    show = store.subscriptions().value(0);
    QCOMPARE(show.refreshFailures, 0);
    QVERIFY(!show.retryAfter.isValid());
    QCOMPARE(show.nextRefreshAt(), next.addSecs(3600));
    QVERIFY(store.deferRefresh(show, next, Result::Failed));
    QVERIFY(store.setRefresh(source, 0));
    show = store.subscriptions().value(0);
    QVERIFY(!show.nextRefreshAt().isValid());
    QCOMPARE(show.refreshFailures, 0);
    QVERIFY(!store.deferRefresh(show, next, Result::Failed));
    QVERIFY(store.setRefresh(source, 15));
    show = store.subscriptions().value(0);
    QVERIFY(store.deferRefresh(show, next, Result::Failed));
    QVERIFY(store.subscriptions().value(0).downloadLatest);
    QVERIFY(store.unsubscribe(source));
    QVERIFY(!store.setDownloadLatest(source, true));
    QVERIFY(!store.deferRefresh(show, next, Result::Failed));
    QVERIFY(store.save(feed));
    QVERIFY(!store.subscriptions().value(0).retryAfter.isValid());
    QVERIFY(!store.subscriptions().value(0).downloadLatest);
}

void PodcastTest::refreshAndRetainLastGoodFeed() {
    QTemporaryDir dir;
    QVERIFY(dir.isValid());
    QTcpServer server;
    QVERIFY(server.listen(QHostAddress::LocalHost));
    const auto url = QUrl("http://127.0.0.1:" + QString::number(server.serverPort()) + "/feed");
    videre::Store store(dir.path());
    videre::App app(store);
    auto feed = parseFeed("<rss><channel><title>Saved</title></channel></rss>", url, url);
    feed.show.refreshMinutes = 0;
    QVERIFY(PodcastStore(store.profileDir()).save(feed));
    std::unique_ptr<QWidget> page(videre::createPodcastsPage(app));
    auto *refresh = page->findChild<QPushButton *>("refreshPodcast");
    auto *episodes = page->findChild<QListWidget *>("podcastEpisodes");
    QVERIFY(refresh && episodes);
    QCOMPARE(episodes->count(), 0);
    const QByteArray valid(R"(<rss><channel><title>New</title>
        <item><title>Example</title><enclosure url="/recording.ogg"/></item></channel></rss>)");
    for (const QByteArray &data : {valid, QByteArray("<rss>")}) {
        refresh->click();
        QTRY_VERIFY(server.hasPendingConnections());
        auto *socket = server.nextPendingConnection();
        QTRY_VERIFY(socket->bytesAvailable() > 0);
        socket->readAll();
        socket->write("HTTP/1.1 200 OK\r\nContent-Length: " + QByteArray::number(data.size()) +
                      "\r\nConnection: close\r\n\r\n" + data);
        socket->disconnectFromHost();
        QTRY_VERIFY(refresh->isEnabled());
        QCOMPARE(episodes->count(), 1);
        QVERIFY(episodes->item(0)->text().contains("Example"));
        QCOMPARE(PodcastStore(store.profileDir()).subscriptions().first().refreshMinutes, 0);
    }
}

void PodcastTest::privateDatabaseFiles() {
    QTemporaryDir first;
    QTemporaryDir other;
    QVERIFY(first.isValid() && other.isValid());
    const auto path = first.filePath("podcasts.sqlite3");
    QVERIFY(!PodcastStore(first.path(), PodcastStore::Access::ReadOnly).ready());
    QVERIFY(!QFileInfo::exists(path));
    QVERIFY(PodcastStore(first.path()).ready());
    const auto permissions = QFileInfo(path).permissions();
    QVERIFY(!permissions.testFlag(QFile::ReadGroup));
    QVERIFY(!permissions.testFlag(QFile::ReadOther));
    QVERIFY(QFile::link(path, other.filePath("podcasts.sqlite3")));
    QVERIFY(!PodcastStore(other.path()).ready());
    QVERIFY(!PodcastStore(other.path(), PodcastStore::Access::ReadOnly).ready());
}

void PodcastTest::privateModeSuspendsAutomaticRefresh() {
    QTemporaryDir dir;
    QVERIFY(dir.isValid());
    QTcpServer server;
    QVERIFY(server.listen(QHostAddress::LocalHost));
    const auto url = QUrl("http://127.0.0.1:" + QString::number(server.serverPort()) + "/feed");
    videre::Store store(dir.path());
    store.setSetting("incognito", true);
    videre::App app(store);
    auto feed = parseFeed("<rss><channel><title>Saved</title></channel></rss>", url, url);
    feed.show.updated = QDateTime::currentDateTimeUtc().addDays(-1);
    QVERIFY(PodcastStore(store.profileDir()).save(feed));
    std::unique_ptr<QWidget> page(videre::createPodcastsPage(app));
    auto *refresh = page->findChild<QPushButton *>("refreshPodcast");
    QCoreApplication::processEvents();
    QVERIFY(refresh && refresh->isEnabled());
    QVERIFY(!server.hasPendingConnections());
    store.setSetting("incognito", false);
    QTRY_VERIFY(server.hasPendingConnections());
    auto *socket = server.nextPendingConnection();
    QTRY_VERIFY(socket->bytesAvailable() > 0);
    QVERIFY(!refresh->isEnabled());
    store.setSetting("incognito", true);
    QTRY_COMPARE(socket->state(), QAbstractSocket::UnconnectedState);
    QVERIFY(refresh->isEnabled());
    QVERIFY(!server.hasPendingConnections());
}

QTEST_MAIN(PodcastTest)
#include "podcast_test.moc"
