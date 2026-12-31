#include "core/community.h"
#include "core/home.h"

#include <QDateTime>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>

using namespace videre;

namespace {

MediaItem video(int index) {
    MediaItem item;
    item.kind = Kind::Video;
    item.id = QString("id%1").arg(index, 9, 10, QLatin1Char('0'));
    item.title = QString("Observation %1").arg(index);
    item.author = QString("Author %1").arg(index);
    item.authorId = "UC" + item.id + item.id;
    item.durationMs = 180000;
    item.isPublic = true;
    item.instanceId = "primary";
    return item;
}

struct Profile {
    QTemporaryDir root;
    Store store{root.path()};
    App app{store};
    HomeDiscovery discovery{app};
    QSignalSpy queries{&app, &App::queryRequested};
    QSignalSpy pages{&discovery, &HomeDiscovery::pageReady};
    QSignalSpy cancelled{&app, &App::cancelRequested};

    Profile() {
        store.setInstances({{"primary", "Primary", QUrl("https://first.invalid"), {}},
                            {"backup", "Backup", QUrl("https://second.invalid"), {{"watchBackup", 1}}}});
    }

    void start(bool music = false, const QString &instance = "primary") {
        discovery.start(music, {video(0)}, instance);
        QCoreApplication::processEvents();
    }

    Query query(int index) const { return queries.at(index).at(1).value<Query>(); }

    void respond(int index, const Items &items, const QString &next = {},
                 const QString &error = {}, const QString &instance = "primary") {
        Result result;
        result.instanceId = instance;
        result.items = items;
        result.continuation = next;
        result.error = error;
        emit app.queryFinished(queries.at(index).first().toULongLong(), result);
        QCoreApplication::processEvents();
    }

    Items entries() const { return pages.last().first().value<Items>(); }

    void topics(const QStringList &terms = {"Astronomy"}) {
        store.setSetting("interests", terms);
        store.setSetting("discoveryTopics", true);
    }
};

}

class HomeTest final : public QObject {
    Q_OBJECT
private slots:
    void noQueriesWithoutConsentOrExplicitPrimary() {
        Profile p;
        p.store.setSetting("interests", QStringList{"Astronomy"});
        p.start();
        p.topics();
        p.start(false, "backup");
        p.start(false, {});
        p.start(true);
        for (const QString key : {"rememberHistory", "recommendations", "watchLearningEnabled"}) {
            p.store.setSetting(key, false);
            p.start();
            p.store.setSetting(key, true);
        }
        p.store.setSetting("incognito", true);
        p.start();
        QVERIFY(p.queries.isEmpty());
        p.store.setSetting("incognito", false);
        p.start();
        QCOMPARE(p.queries.size(), 1);
        QCOMPARE(p.query(0).text, "Astronomy");
        QCOMPARE(p.query(0).type, QueryType::Search);
        QCOMPARE(p.query(0).instanceId, "primary");
        QVERIFY(!p.query(0).options.value("authenticated").toBool());
        p.store.setSetting("watchLearningEnabled", false);
        QCOMPARE(p.cancelled.size(), 1);
        p.respond(0, {video(1)});
        QCOMPARE(p.pages.size(), 1);
        QVERIFY(p.entries().isEmpty());
        QVERIFY(!p.discovery.hasMore());
        QVERIFY(!p.store.exportProfile().value("settings").toObject().contains("discoveryTopics"));
        QCOMPARE(p.store.count("searchHistory"), 0);
    }

    void topicsAreBoundedAndDeduplicatedInRequestOrder() {
        Profile p;
        p.topics({"Physics", "Space", "Desert", "River"});
        p.start();
        QCOMPARE(p.queries.size(), 2);
        p.respond(1, {video(0), video(2), video(4), video(1)});
        QCOMPARE(p.queries.size(), 3);
        QVERIFY(p.pages.isEmpty());
        auto hidden = video(20);
        hidden.extra["isListed"] = false;
        p.respond(0, {video(1), video(2), hidden, video(5)});
        auto privateItem = video(21);
        privateItem.extra["authenticated"] = true;
        auto wrong = video(22);
        wrong.instanceId = "backup";
        p.respond(2, {video(3), video(6), privateItem, wrong});
        QCOMPARE(p.queries.size(), 3);
        QCOMPARE(p.pages.size(), 1);
        const auto firstOrder = p.entries();
        QCOMPARE(firstOrder.size(), 6);
        QSet<QString> ids;
        for (const auto &item : firstOrder)
            ids.insert(item.id);
        for (int i = 1; i <= 6; ++i)
            QVERIFY(ids.contains(video(i).id));
        p.start();
        QCOMPARE(p.queries.size(), 5);
        p.respond(3, {video(1), video(2), hidden, video(5)});
        p.respond(5, {video(3), video(6), privateItem, wrong});
        p.respond(4, {video(0), video(2), video(4), video(1)});
        const auto otherOrder = p.entries();
        QCOMPARE(otherOrder.size(), firstOrder.size());
        for (qsizetype i = 0; i < firstOrder.size(); ++i)
            QCOMPARE(otherOrder.at(i).id, firstOrder.at(i).id);
    }

    void paginationIsExplicitAndStopsOnDuplicates() {
        Profile p;
        p.topics();
        p.start();
        Items first;
        for (int i = 0; i <= 60; ++i)
            first.append(video(i));
        p.respond(0, first, "2");
        QCOMPARE(p.entries().size(), 40);
        QCOMPARE(p.queries.size(), 1);
        QVERIFY(p.discovery.hasMore());
        p.discovery.more();
        p.discovery.more();
        QTRY_COMPARE(p.queries.size(), 2);
        QCOMPARE(p.query(1).page, 2);
        QCOMPARE(p.query(1).continuation, "2");
        p.respond(1, {video(2), video(41)}, "3");
        QCOMPARE(p.entries().size(), 1);
        QCOMPARE(p.entries().first().id, video(41).id);
        p.discovery.more();
        QTRY_COMPARE(p.queries.size(), 3);
        p.respond(2, {video(41), video(2)}, "4");
        QVERIFY(p.entries().isEmpty());
        QVERIFY(!p.discovery.hasMore());
    }

    void proxyUsesOneRequestAndNeverReusesPreviousRoutes() {
        Profile p;
        p.topics({"Clouds", "Wildlife"});
        p.store.setSetting("network/proxyEnabled", true);
        p.store.setSetting("discoveryCache", true);
        p.start();
        QCOMPARE(p.queries.size(), 1);
        p.respond(0, {video(1)});
        QCOMPARE(p.queries.size(), 2);
        p.respond(1, {video(2)});
        QCOMPARE(p.entries().size(), 2);
        p.start();
        QCOMPARE(p.queries.size(), 2);
        QCOMPARE(p.pages.size(), 2);
        p.store.setSetting("network/proxyPort", 10001);
        p.start();
        QCOMPARE(p.queries.size(), 3);
        p.store.setSetting("incognito", true);
        QCOMPARE(p.cancelled.size(), 1);
        p.respond(2, {video(3)});
        QCOMPARE(p.queries.size(), 3);
        QVERIFY(p.entries().isEmpty());
        p.store.setSetting("incognito", false);
        p.start();
        QCOMPARE(p.queries.size(), 4);
        const auto id = p.store.addProfile("Other");
        QVERIFY(p.store.switchProfile(id));
        QCOMPARE(p.cancelled.size(), 2);
        p.respond(3, {video(4)});
        QVERIFY(p.entries().isEmpty());
    }

    void errorsAllowRetryWithoutDiscardingSucceededPages() {
        Profile p;
        p.topics({"Nature", "Sports"});
        p.start();
        QCOMPARE(p.queries.size(), 2);
        p.respond(0, {video(5)});
        p.respond(1, {video(6)}, {}, {}, "backup");
        QCOMPARE(p.entries().size(), 1);
        QVERIFY(!p.pages.first().last().toString().isEmpty());
        QVERIFY(p.discovery.hasMore());
        p.discovery.more();
        QTRY_COMPARE(p.queries.size(), 3);
        QCOMPARE(p.query(2).text, p.query(1).text);
        p.respond(2, {video(6)});
        QCOMPARE(p.entries().size(), 1);
        QCOMPARE(p.entries().first().id, video(6).id);
        QVERIFY(p.pages.last().last().toString().isEmpty());
        QVERIFY(!p.discovery.hasMore());
    }

    void onlyPublicHistoryAndSubscriptionsCanSeedRequests() {
        Profile p;
        const auto now = QDateTime::currentDateTimeUtc();
        auto seed = video(1);
        seed.extra["watchedAt"] = now.addSecs(-5).toString(Qt::ISODateWithMs);
        seed.extra["playedMs"] = 100000;
        auto forbidden = video(2);
        forbidden.extra = seed.extra;
        forbidden.extra["isListed"] = false;
        auto channel = video(3);
        channel.id = channel.authorId;
        channel.kind = Kind::Channel;
        auto privateChannel = video(4);
        privateChannel.id = privateChannel.authorId;
        privateChannel.kind = Kind::Channel;
        privateChannel.extra["authenticated"] = true;
        p.store.setSetting("discoveryRelated", true);
        p.store.setSetting("discoverySubscriptions", true);
        p.store.replace("history", {forbidden});
        p.store.replace("subscriptions", {privateChannel});
        p.start();
        QVERIFY(p.queries.isEmpty());
        p.store.replace("history", {forbidden, seed});
        p.store.replace("subscriptions", {privateChannel, channel});
        auto &community = CommunityServices::forApp(p.app);
        community.lookup = [](const MediaItem &, bool) { return CommunityView{true, {}}; };
        p.start();
        QVERIFY(p.queries.isEmpty());
        community.lookup = {};
        p.start();
        QCOMPARE(p.queries.size(), 2);
        QCOMPARE(p.query(0).type, QueryType::Channel);
        QCOMPARE(p.query(0).id, channel.id);
        QCOMPARE(p.query(1).type, QueryType::Video);
        QCOMPARE(p.query(1).id, seed.id);
        p.respond(0, {video(3)});
        p.respond(1, {seed, video(8)});
        QCOMPARE(p.entries().size(), 2);
        p.store.setSetting("ranking/watchTimeline", QVariantMap{{"reset", now.toMSecsSinceEpoch()}});
        p.start();
        QCOMPARE(p.queries.size(), 3);
        QCOMPARE(p.query(2).type, QueryType::Channel);
        emit community.changed();
        QCOMPARE(p.cancelled.size(), 1);
    }

    void musicHistoryDoesNotDisplaceVideos() {
        Profile p;
        auto clip = video(510);
        clip.extra["watchedAt"] = QDateTime::currentDateTimeUtc().addSecs(-50).toString(Qt::ISODateWithMs);
        Items rows;
        for (int i = 1; i <= 500; ++i) {
            auto song = video(i);
            song.kind = Kind::Song;
            rows.append(song);
        }
        rows.append(clip);
        p.store.replace("history", rows);
        p.store.setSetting("discoveryRelated", true);
        p.start();
        QCOMPARE(p.queries.size(), 1);
        QCOMPARE(p.query(0).id, clip.id);
    }

    void artistDiscoveryUsesChosenNamesAndLimitsSongCount() {
        Profile p;
        p.store.setSetting("discoveryMusic", true);
        p.store.setSetting("musicInterests", QStringList{"file:///path", "me@example.com"});
        p.start(true);
        QVERIFY(p.queries.isEmpty());
        p.store.setSetting("music-starter-artists-v1", QVariantList{QVariantMap{{"name", "Demo artist"}}});
        p.start(true);
        QCOMPARE(p.queries.size(), 1);
        QCOMPARE(p.query(0).type, QueryType::MusicSearch);
        QCOMPARE(p.query(0).text, "Demo artist");
        QCOMPARE(p.query(0).options.value("type").toString(), "songs");
        Items items{video(19)};
        for (int index = 1; index < 12; ++index) {
            auto item = video(index);
            item.kind = Kind::Song;
            items.append(item);
        }
        p.respond(0, items);
        QCOMPARE(p.entries().size(), 6);
        for (const auto &item : p.entries())
            QCOMPARE(item.kind, Kind::Song);
    }

    void malformedDetailsCannotIntroduceRelatedResults() {
        Profile p;
        auto seed = video(1);
        seed.extra["watchedAt"] = QDateTime::currentDateTimeUtc().addSecs(-50).toString(Qt::ISODateWithMs);
        p.store.save("history", seed);
        p.store.setSetting("discoveryRelated", true);
        auto restricted = seed;
        restricted.isPublic = false;
        auto other = seed;
        other.instanceId = "backup";
        auto wrongType = seed;
        wrongType.kind = Kind::Song;
        for (const auto &detail : {restricted, other, wrongType, video(3)}) {
            const auto queryCount = p.queries.size();
            const auto pageCount = p.pages.size();
            p.start();
            QCOMPARE(p.queries.size(), queryCount + 1);
            QCOMPARE(p.query(queryCount).id, seed.id);
            p.respond(queryCount, {detail, video(2)});
            QCOMPARE(p.pages.size(), pageCount + 1);
            QVERIFY(p.entries().isEmpty());
        }
    }

    void recheckRelatedHistoryAfterProgress_data() {
        QTest::addColumn<QString>("change");
        for (const auto *flag : {"authenticated", "isListed", "live", "hidden", "blocked", "filtered",
                                 "notInterested", "isUpcoming"})
            QTest::newRow(flag) << QString(flag);
    }

    void recheckRelatedHistoryAfterProgress() {
        QFETCH(QString, change);
        Profile p;
        auto playing = video(7);
        playing.extra["watchedAt"] = QDateTime::currentDateTimeUtc().addSecs(-20).toString(Qt::ISODateWithMs);
        p.store.save("history", playing);
        p.store.setSetting("discoveryRelated", true);
        p.start();
        QCOMPARE(p.queries.size(), 1);
        QCOMPARE(p.query(0).type, QueryType::Video);
        QCOMPARE(p.query(0).id, playing.id);
        playing.extra["positionMs"] = 12000;
        p.store.save("history", playing);
        QVERIFY(p.cancelled.isEmpty());
        QVERIFY(p.pages.isEmpty());
        if (change == "live")
            playing.live = true;
        else
            playing.extra[change] = change != "isListed";
        p.store.save("history", playing);
        QCOMPARE(p.cancelled.size(), 1);
        QCOMPARE(p.cancelled.first().first(), p.queries.first().first());
        QCOMPARE(p.pages.size(), 1);
        QVERIFY(p.entries().isEmpty());
        p.respond(0, {video(7), video(8)});
        QCOMPARE(p.pages.size(), 1);
        p.start();
        QCOMPARE(p.queries.size(), 1);
    }

    void suppressedSubscriptionIsNotSentToTheServer() {
        Profile p;
        auto channel = video(1);
        channel.kind = Kind::Channel;
        channel.id = channel.authorId;
        p.store.setSetting("discoverySubscriptions", true);
        for (const QString flag : {"hidden", "blocked", "filtered", "notInterested"}) {
            channel.extra = {{flag, true}};
            p.store.replace("subscriptions", {channel});
            p.start();
            QVERIFY(p.queries.isEmpty());
        }
    }

    void blockedCandidatesDoNotUseUpASupplementaryPage() {
        Profile p;
        p.topics();
        auto &rules = CommunityServices::forApp(p.app);
        rules.lookup = [](const MediaItem &item, bool) {
            return CommunityView{item.id != video(41).id, {}};
        };
        p.start();
        QCOMPARE(p.queries.size(), 1);
        Items results;
        for (int i = 1; i <= 41; ++i)
            results.append(video(i));
        p.respond(0, results);
        QCOMPARE(p.entries().size(), 1);
        QCOMPARE(p.entries().first().id, video(41).id);
    }

    void progressCheckpointsKeepActivePagesAndConsentChangesCancelThem() {
        Profile p;
        auto playing = video(5);
        playing.extra["watchedAt"] = QDateTime::currentDateTimeUtc().addSecs(-20).toString(Qt::ISODateWithMs);
        p.store.save("history", playing);
        p.topics();
        p.start();
        QCOMPARE(p.queries.size(), 1);
        playing.extra["positionMs"] = 20000;
        p.store.save("history", playing);
        QVERIFY(p.cancelled.isEmpty());
        p.respond(0, {video(2)}, "2");
        QVERIFY(p.discovery.hasMore());
        p.discovery.more();
        QTRY_COMPARE(p.queries.size(), 2);
        p.store.clear("history");
        QCOMPARE(p.cancelled.size(), 1);
        QVERIFY(!p.discovery.hasMore());
    }
};

QTEST_GUILESS_MAIN(HomeTest)
#include "home_test.moc"
