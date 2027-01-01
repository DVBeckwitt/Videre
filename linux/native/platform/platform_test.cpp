#include "core/modules.h"
#include "platform/launch_request.h"
#include "platform/feed_notifications.h"
#include "platform/notification_target.h"

#include <QFile>
#include <QJsonDocument>
#include <QSqlQuery>
#include <QTemporaryDir>
#include <QWidget>
#include <QtTest>
#include <memory>
#include <stdexcept>

using namespace videre;

class PlatformTest : public QObject {
    Q_OBJECT
private slots:
    void feedCatchesUpOnlyForRememberedAccount() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const Instance selected{"primary", "Fixture", QUrl("https://feed.example"), {}};
        const QVariantMap binding{{selected.id, "fixture-binding"}};
        const auto deliver = [](App &app, QSignalSpy &queries, const QString &id) {
            QTRY_COMPARE(queries.size(), 1);
            Result result;
            result.instanceId = "primary";
            MediaItem item;
            item.id = id;
            result.items.append(item);
            emit app.queryFinished(queries.takeFirst().first().toULongLong(), result);
        };
        {
            Store store(dir.path());
            store.setInstances({selected});
            store.setSetting("feedNotifications", true);
            store.setSetting("accountSessionBindings", binding);
            App app(store);
            FeedNotifications feed(app);
            QSignalSpy queries(&app, &App::queryRequested);
            QSignalSpy updates(&feed, &FeedNotifications::newUploads);
            emit app.accountSessionChanged(selected.id, true);
            deliver(app, queries, "first-upload");
            QVERIFY(updates.isEmpty());
            QVERIFY(!QJsonDocument(store.exportProfile()).toJson().contains("first-upload"));
        }
        {
            Store store(dir.path());
            App app(store);
            FeedNotifications feed(app);
            QSignalSpy queries(&app, &App::queryRequested);
            QSignalSpy updates(&feed, &FeedNotifications::newUploads);
            emit app.accountSessionChanged(selected.id, true);
            deliver(app, queries, "second-upload");
            QCOMPARE(updates.size(), 1);
            store.setSetting("accountSessionBindings", {});
            emit app.accountSessionChanged(selected.id, false);
            store.setSetting("accountSessionBindings", binding);
            emit app.accountSessionChanged(selected.id, true);
            deliver(app, queries, "other-user");
            QCOMPARE(updates.size(), 1);
            store.setSetting("feedNotifications", false);
            store.setSetting("feedNotifications", true);
            deliver(app, queries, "after-opt-out");
            QCOMPARE(updates.size(), 1);
            auto replacement = selected;
            replacement.url = QUrl("https://other.example");
            store.setInstances({replacement});
            feed.check();
            QCoreApplication::processEvents();
            QVERIFY(queries.isEmpty());
            emit app.accountSessionChanged(replacement.id, true);
            deliver(app, queries, "other-instance");
            QCOMPARE(updates.size(), 1);
        }
    }

    void switchProfileWhileSavingAlert_data() {
        QTest::addColumn<bool>("individual");
        QTest::addColumn<bool>("writeFailure");
        QTest::newRow("feed") << false << false;
        QTest::newRow("channel") << true << false;
        QTest::newRow("feed storage error") << false << true;
        QTest::newRow("channel storage error") << true << true;
    }

    void switchProfileWhileSavingAlert() {
        QFETCH(bool, individual);
        QFETCH(bool, writeFailure);
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        const auto other = store.addProfile("Other");
        store.setInstances({{"primary", "Fixture", QUrl("https://feed.example"), {}}});
        store.setSetting("feedNotifications", !individual);
        store.setSetting("accountSessionBindings", QVariantMap{{"primary", "fixture-binding"}});
        App app(store);
        FeedNotifications feed(app);
        TargetNotifications targets(app);
        QSignalSpy requests(&app, &App::queryRequested);
        QSignalSpy feedUpdates(&feed, &FeedNotifications::newUploads);
        QSignalSpy targetUpdates(&targets, &TargetNotifications::newUploads);
        if (individual) {
            MediaItem channel;
            channel.id = "UCchannel";
            channel.title = "Channel";
            channel.kind = Kind::Channel;
            channel.isPublic = true;
            channel.instanceId = "primary";
            QVERIFY(setNotificationEnabled(store, channel, true));
        } else {
            emit app.accountSessionChanged("primary", true);
        }
        QTRY_COMPARE(requests.size(), 1);
        Result result;
        result.instanceId = "primary";
        emit app.queryFinished(requests.first().first().toULongLong(), result);
        if (writeFailure) {
            {
                auto db = QSqlDatabase::addDatabase("QSQLITE", dir.path());
                db.setDatabaseName(dir.filePath("videre.sqlite"));
                QVERIFY(db.open());
                QSqlQuery query(db);
                QVERIFY(
                    query.exec("CREATE TRIGGER deny_snapshots BEFORE INSERT ON settings "
                               "WHEN NEW.name IN ('feedNotificationSnapshot','targetNotificationSnapshots') "
                               "BEGIN SELECT RAISE(FAIL,'fixture write failure'); END"));
            }
            QSqlDatabase::removeDatabase(dir.path());
            connect(&app, &App::notification, &store, [&](const QString &message) {
                QVERIFY(!message.isEmpty());
                QVERIFY(!message.contains("fixture write failure"));
                QVERIFY(store.switchProfile(other));
            });
        } else {
            connect(&store, &Store::settingChanged, &app, [&](const QString &key) {
                if (key == "feedNotificationSnapshot" || key == "targetNotificationSnapshots")
                    QVERIFY(store.switchProfile(other));
            });
        }
        if (individual)
            targets.check();
        else
            feed.check();
        QTRY_COMPARE(requests.size(), 2);
        MediaItem video;
        video.id = "first";
        result.items.append(video);
        try {
            emit app.queryFinished(requests.last().first().toULongLong(), result);
        } catch (const std::runtime_error &) {
            QFAIL("Saving the notification snapshot raised an uncaught storage error.");
        }
        QCOMPARE(store.profileId(), other);
        QVERIFY(feedUpdates.isEmpty());
        QVERIFY(targetUpdates.isEmpty());
    }

    void individualAlertsSurviveRestart_data() {
        QTest::addColumn<bool>("playlist");
        QTest::newRow("empty channel") << false;
        QTest::newRow("playlist removals reset the baseline") << true;
    }

    void individualAlertsSurviveRestart() {
        QFETCH(bool, playlist);
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const Instance site{"primary", "Fixture", QUrl("https://feed.example"), {}};
        MediaItem target;
        target.kind = playlist ? Kind::Playlist : Kind::Channel;
        target.id = playlist ? "PLvideos" : "UCchannel";
        target.title = "Followed videos";
        target.instanceId = site.id;
        target.isPublic = true;
        target.description = "Not needed to check uploads";
        const auto deliver = [&](App &app, QSignalSpy &queries, QStringList ids, int total) {
            QTRY_COMPARE(queries.size(), 1);
            const auto arguments = queries.takeFirst();
            const auto query = arguments.at(1).value<Query>();
            QCOMPARE(query.id, target.id);
            QCOMPARE(query.instanceId, site.id);
            QCOMPARE(query.type, playlist ? QueryType::Playlist : QueryType::Channel);
            QVERIFY(!query.options.value("authenticated").toBool());
            Result result;
            result.instanceId = site.id;
            if (playlist) {
                auto detail = target;
                detail.extra.insert("videoCount", total);
                result.extra.insert("playlist", detail.toJson());
            } else {
                QCOMPARE(query.options.value("tab").toString(), QString("videos"));
            }
            for (const auto &id : ids) {
                MediaItem video;
                video.id = id;
                result.items.append(video);
            }
            emit app.queryFinished(arguments.first().toULongLong(), result);
        };
        {
            Store store(dir.path());
            store.setInstances({site});
            App app(store);
            TargetNotifications alerts(app);
            QSignalSpy queries(&app, &App::queryRequested);
            QSignalSpy updates(&alerts, &TargetNotifications::newUploads);
            QVERIFY(setNotificationEnabled(store, target, true));
            QVERIFY(notificationEnabled(store, target));
            const auto saved = store.items("notificationTargets");
            QCOMPARE(saved.size(), 1);
            QVERIFY(saved.first().description.isEmpty());
            QVERIFY(!QJsonDocument(store.exportProfile()).toJson().contains("notificationTargets"));
            if (playlist) {
                deliver(app, queries, {"one", "two"}, 3);
                alerts.check();
                deliver(app, queries, {"one"}, 1);
            } else {
                deliver(app, queries, {}, 0);
            }
            QVERIFY(updates.isEmpty());
            const auto *timer = alerts.findChild<QTimer *>();
            QVERIFY(timer && timer->isActive());
            store.setSetting("feedNotificationHours", 4);
            QCOMPARE(timer->interval(), 4 * 60 * 60 * 1000);
        }
        Store store(dir.path());
        App app(store);
        QSignalSpy queries(&app, &App::queryRequested);
        TargetNotifications alerts(app);
        QSignalSpy updates(&alerts, &TargetNotifications::newUploads);
        deliver(app, queries, {"new", "new", "one"}, 3);
        QCOMPARE(updates.size(), 1);
        QCOMPARE(updates.first().first().value<MediaItem>().key(), target.key());
        QCOMPARE(updates.first().at(1).toLongLong(), 2);
        alerts.check();
        deliver(app, queries, {"new", "one"}, 3);
        QCOMPARE(updates.size(), 1);
        QVERIFY(setNotificationEnabled(store, target, false));
        QVERIFY(!notificationEnabled(store, target));
        QVERIFY(!alerts.findChild<QTimer *>()->isActive());
        QVERIFY(setNotificationEnabled(store, target, true));
        deliver(app, queries, {"after", "new", "one"}, 4);
        QCOMPARE(updates.size(), 1);
    }

    void channelAlertsIgnoreRemovedAndReorderedUploads_data() {
        QTest::addColumn<QString>("latest");
        QTest::addColumn<int>("initialUploads");
        QTest::newRow("new subscription") << QString() << 0;
        QTest::newRow("legacy empty channel") << QString("") << 3;
        QTest::newRow("legacy known upload") << QString("b") << 1;
        QTest::newRow("legacy removed upload") << QString("removed") << 0;
    }

    void channelAlertsIgnoreRemovedAndReorderedUploads() {
        QFETCH(QString, latest);
        QFETCH(int, initialUploads);
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const Instance site{"primary", "Fixture", QUrl("https://feed.example"), {}};
        MediaItem channel;
        channel.kind = Kind::Channel;
        channel.id = "UCchannel";
        channel.title = "Channel";
        channel.instanceId = site.id;
        channel.isPublic = true;
        const auto deliver = [&](App &app, QSignalSpy &queries, const QStringList &ids) {
            QTRY_COMPARE(queries.size(), 1);
            Result result;
            result.instanceId = site.id;
            for (const auto &id : ids) {
                MediaItem video;
                video.id = id;
                result.items.append(video);
            }
            emit app.queryFinished(queries.takeFirst().first().toULongLong(), result);
        };
        {
            Store store(dir.path());
            store.setInstances({site});
            QVERIFY(setNotificationEnabled(store, channel, true));
            if (!latest.isNull()) {
                const QVariantMap snapshot{{"instance", site.id}, {"endpoint", site.url.toString()},
                                           {"latest", latest}};
                store.setSetting("targetNotificationSnapshots", QVariantMap{{channel.key(), snapshot}});
            }
            App app(store);
            QSignalSpy queries(&app, &App::queryRequested);
            TargetNotifications alerts(app);
            QSignalSpy updates(&alerts, &TargetNotifications::newUploads);
            deliver(app, queries, {"a", "b", "c"});
            QCOMPARE(updates.size(), initialUploads ? 1 : 0);
            if (initialUploads)
                QCOMPARE(updates.first().at(1).toInt(), initialUploads);
        }
        Store store(dir.path());
        App app(store);
        QSignalSpy queries(&app, &App::queryRequested);
        TargetNotifications alerts(app);
        QSignalSpy updates(&alerts, &TargetNotifications::newUploads);
        deliver(app, queries, {"b", "c", "older"});
        QVERIFY(updates.isEmpty());
        alerts.check();
        deliver(app, queries, {"new", "new", "b", "c"});
        QCOMPARE(updates.size(), 1);
        QCOMPARE(updates.first().at(1).toLongLong(), 1);
        QSignalSpy changes(&store, &Store::settingChanged);
        alerts.check();
        deliver(app, queries, {"b", "new", "c"});
        QCOMPARE(updates.size(), 1);
        QVERIFY(changes.isEmpty());
    }

    void targetScopeAndCancellation() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        const Instance selected{"primary", "Fixture", QUrl("https://feed.example"), {}};
        store.setInstances({selected});
        App app(store);
        TargetNotifications alerts(app);
        QSignalSpy requests(&app, &App::queryRequested);
        QSignalSpy cancelled(&app, &App::cancelRequested);
        QSignalSpy updates(&alerts, &TargetNotifications::newUploads);
        MediaItem channel;
        channel.kind = Kind::Channel;
        channel.title = "Channel";
        channel.id = "UCchannel";
        channel.instanceId = selected.id;
        QVERIFY(!setNotificationEnabled(store, channel, true));
        channel.isPublic = true;
        auto playlist = channel;
        playlist.kind = Kind::Playlist;
        playlist.id = "PLpublic";
        playlist.extra["authenticated"] = true;
        QVERIFY(!notificationTarget(store, playlist));
        playlist.extra.remove("authenticated");
        for (const auto key : {"authenticated", "isListed", "private", "isUnlisted"}) {
            playlist.extra[key] = QString("invalid");
            QVERIFY(!setNotificationEnabled(store, playlist, true));
            playlist.extra.remove(key);
        }
        QCOMPARE(store.count("notificationTargets"), 0);
        QVERIFY(setNotificationEnabled(store, channel, true));
        QVERIFY(setNotificationEnabled(store, playlist, true));
        alerts.check();
        QTRY_COMPARE(requests.size(), 1);
        QCOMPARE(requests.first().at(1).value<Query>().id, channel.id);
        Result empty;
        empty.instanceId = selected.id;
        emit app.queryFinished(requests.first().first().toULongLong(), empty);
        QTRY_COMPARE(requests.size(), 2);
        QCOMPARE(requests.last().at(1).value<Query>().id, playlist.id);
        QVERIFY(setNotificationEnabled(store, playlist, false));
        QCOMPARE(cancelled.size(), 1);
        alerts.check();
        QTRY_COMPARE(requests.size(), 3);
        const auto pending = requests.last().first().toULongLong();
        auto changed = selected;
        changed.url = QUrl("https://changed.example");
        store.setInstances({changed});
        QCOMPARE(cancelled.size(), 2);
        QVERIFY(!notificationEnabled(store, channel));
        QVERIFY(!alerts.findChild<QTimer *>()->isActive());
        Result late;
        late.instanceId = selected.id;
        MediaItem item;
        item.id = "late-video";
        late.items.append(item);
        emit app.queryFinished(pending, late);
        store.setSetting("incognito", true);
        store.setInstances({selected});
        alerts.check();
        QCoreApplication::processEvents();
        QCOMPARE(requests.size(), 3);
        QVERIFY(!setNotificationEnabled(store, playlist, true));
        store.setSetting("incognito", false);
        QTRY_COMPARE(requests.size(), 4);
        const auto previous = requests.last().first().toULongLong();
        QVERIFY(store.switchProfile(store.addProfile("Other")));
        QCOMPARE(cancelled.size(), 3);
        emit app.queryFinished(previous, late);
        QVERIFY(updates.isEmpty());
        QVERIFY(!alerts.findChild<QTimer *>()->isActive());
    }

    void intervalChangesPreserveTheCurrentFeed() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        store.setInstances({{"current", "Fixture", QUrl("https://feed.example"), {}}});
        store.setSetting("feedNotifications", true);
        App app(store);
        FeedNotifications feed(app);
        QSignalSpy queries(&app, &App::queryRequested);
        QSignalSpy updates(&feed, &FeedNotifications::newUploads);
        emit app.accountSessionChanged("current", true);
        QTRY_COMPARE(queries.size(), 1);
        Result result;
        result.instanceId = "current";
        MediaItem item;
        item.id = "original";
        result.items.append(item);
        emit app.queryFinished(queries.last().first().toULongLong(), result);
        const auto *timer = feed.findChild<QTimer *>();
        QVERIFY(timer && timer->isActive());
        constexpr int hour = 60 * 60 * 1000;
        QCOMPARE(timer->interval(), hour);
        store.setSetting("feedNotificationHours", 6);
        QCOMPARE(timer->interval(), 6 * hour);
        store.setSetting("feedNotificationHours", 25);
        QCOMPARE(timer->interval(), 24 * hour);
        store.setSetting("feedNotificationHours", 0);
        QCOMPARE(timer->interval(), hour);
        feed.check();
        QTRY_COMPARE(queries.size(), 2);
        store.setSetting("feedNotificationHours", 3);
        item.id = "new";
        result.items.prepend(item);
        emit app.queryFinished(queries.last().first().toULongLong(), result);
        QCOMPARE(updates.size(), 1);
        QCOMPARE(timer->interval(), 3 * hour);
        store.setSetting("feedNotifications", false);
        store.setSetting("feedNotificationHours", 12);
        QVERIFY(!timer->isActive());
    }

    void firstUploadAfterEmptyFeed() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        store.setInstances({{"current", "Fixture", QUrl("https://feed.example"), {}}});
        store.setSetting("feedNotifications", true);
        App app(store);
        FeedNotifications feed(app);
        QSignalSpy queries(&app, &App::queryRequested);
        QSignalSpy updates(&feed, &FeedNotifications::newUploads);
        emit app.accountSessionChanged("current", true);
        QTRY_COMPARE(queries.size(), 1);
        Result result;
        result.instanceId = "current";
        emit app.queryFinished(queries.last().first().toULongLong(), result);
        feed.check();
        QTRY_COMPARE(queries.size(), 2);
        MediaItem item;
        item.id = "first";
        result.items.append(item);
        emit app.queryFinished(queries.last().first().toULongLong(), result);
        QCOMPARE(updates.size(), 1);
        QCOMPARE(updates.first().first().toInt(), 1);
        feed.check();
        QTRY_COMPARE(queries.size(), 3);
        emit app.queryFinished(queries.last().first().toULongLong(), result);
        QCOMPARE(updates.size(), 1);
    }

    void feedUpdatesStayInTheirAccount() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        store.setInstances({{"selected", "Fixture", QUrl("https://feed.example"), {}}});
        App app(store);
        FeedNotifications feed(app);
        QSignalSpy queries(&app, &App::queryRequested);
        QSignalSpy updates(&feed, &FeedNotifications::newUploads);
        QSignalSpy cancelled(&app, &App::cancelRequested);
        emit app.accountSessionChanged("selected", true);
        feed.check();
        QCoreApplication::processEvents();
        QVERIFY(queries.isEmpty());
        store.setSetting("feedNotifications", true);
        feed.check();
        QTRY_COMPARE(queries.size(), 1);
        const auto query = qvariant_cast<Query>(queries.first()[1]);
        QCOMPARE(query.type, QueryType::Feed);
        QCOMPARE(query.instanceId, "selected");

        const auto deliver = [&](QStringList ids) {
            Result result;
            result.instanceId = "selected";
            for (const auto &id : ids) {
                MediaItem item;
                item.id = id;
                result.items.append(item);
            }
            emit app.queryFinished(queries.constLast().first().toULongLong(), result);
        };
        deliver({"pinned", "a", "b"});
        QVERIFY(updates.isEmpty());
        feed.check();
        QTRY_COMPARE(queries.size(), 2);
        deliver({"pinned", "c", "c", "a", "older"});
        QCOMPARE(updates.size(), 1);
        QCOMPARE(updates.first().first(), 1);

        feed.check();
        QTRY_COMPARE(queries.size(), 3);
        store.setSetting("incognito", true);
        QCOMPARE(cancelled.size(), 1);
        deliver({"d", "c"});
        feed.check();
        QCoreApplication::processEvents();
        QCOMPARE(queries.size(), 3);
        QCOMPARE(updates.size(), 1);
        store.setSetting("incognito", false);
        QTRY_COMPARE(queries.size(), 4);
        deliver({"d", "c"});
        QCOMPARE(updates.size(), 1);

        feed.check();
        QTRY_COMPARE(queries.size(), 5);
        emit app.accountSessionChanged("selected", false);
        QCOMPARE(cancelled.size(), 2);
        deliver({"e", "d"});
        QCOMPARE(updates.size(), 1);
        emit app.accountSessionChanged("selected", true);
        QTRY_COMPARE(queries.size(), 6);
        const auto second = store.addProfile("Second");
        QVERIFY(store.switchProfile(second));
        deliver({"e", "d"});
        QCOMPARE(updates.size(), 1);
        store.setInstances({{"selected", "Fixture", QUrl("https://feed.example"), {}}});
        store.setSetting("feedNotifications", true);
        emit app.accountSessionChanged("other", true);
        feed.check();
        QCoreApplication::processEvents();
        QCOMPARE(queries.size(), 6);
        emit app.accountSessionChanged("selected", true);
        QTRY_COMPARE(queries.size(), 7);
        deliver({"f", "e"});
        feed.check();
        QTRY_COMPARE(queries.size(), 8);
        deliver({});
        feed.check();
        QTRY_COMPARE(queries.size(), 9);
        deliver({"g", "f", "e"});
        QCOMPARE(updates.size(), 2);
        QCOMPARE(updates.last().first(), 1);
        feed.check();
        QTRY_COMPARE(queries.size(), 10);
        store.setSetting("feedNotifications", false);
        deliver({"h", "g"});
        QCOMPARE(updates.size(), 2);
    }

    void launchForwardsIdsAndPositions() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        QSignalSpy resolutions(&app, &App::resolveRequested);
        dispatchLaunch(app, {"https://music.youtube.com/watch?v=ABCDEFGHIJK&t=1m3s"});
        QTRY_COMPARE(resolutions.size(), 1);
        const auto request = resolutions.first();
        const auto item = qvariant_cast<MediaItem>(request[1]);
        QCOMPARE(item.kind, Kind::Song);
        QCOMPARE(item.id, "ABCDEFGHIJK");
        QVERIFY(item.url.isEmpty());
        QVERIFY(request[2].toBool());
        QVERIFY(!request[3].toBool());
        QCOMPARE(app.state().positionMs, 63000);

        QSignalSpy notices(&app, &App::notification);
        dispatchLaunch(app, {"https://outside.example/watch?v=ABCDEFGHIJK"});
        QCOMPARE(notices.size(), 1);
        QCOMPARE(app.queue().size(), 1);
        QCOMPARE(app.queue().first().kind, Kind::Song);
        QCOMPARE(resolutions.size(), 1);

        QSignalSpy routes(&app, &App::navigationRequested);
        dispatchLaunch(app, {"https://music.youtube.com/search?q=two+words"});
        QCOMPARE(routes.size(), 1);
        QCOMPARE(qvariant_cast<Page>(routes.first()[0]), Page::Search);
        const auto query = qvariant_cast<MediaItem>(routes.first()[1]);
        QCOMPARE(query.title, "two words");
        QVERIFY(query.extra.value("music").toBool());
    }

    void desktopOpenAndProfileSwitch() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        QFile audio(dir.filePath("Music #1.wav"));
        QVERIFY(audio.open(QIODevice::WriteOnly));
        QCOMPARE(audio.write(QByteArray(64, '\0')), 64);
        audio.close();
        Store store(dir.path());
        App app(store);
        Views views;
        installPlatform(app, views);
        std::unique_ptr<QWidget> downloads(views.downloads);
        std::unique_ptr<QWidget> podcasts(views.podcasts);
        QVERIFY(downloads && podcasts);
        QSignalSpy started(&app, &App::playRequested);
        QSignalSpy actions(&app, &App::windowRequested);
        QSignalSpy notices(&app, &App::notification);
        app.open(QUrl("--shuffle-local-music"));
        QVERIFY(actions.isEmpty());
        QCOMPARE(notices.size(), 1);
        app.open(QUrl::fromLocalFile(audio.fileName()));
        QTRY_COMPARE(started.size(), 1);
        const auto source = qvariant_cast<Source>(started.first()[0]);
        QCOMPARE(source.item.kind, Kind::LocalAudio);
        QVERIFY(source.item.extra.value("openedFile").toBool());
        QCOMPARE(source.url.toLocalFile(), audio.fileName());
        const auto first = store.profileId();
        const auto second = store.addProfile("Second");
        QVERIFY(store.switchProfile(second));
        QVERIFY(app.queue().isEmpty());
        QVERIFY(store.switchProfile(first));
        QVERIFY(app.queue().isEmpty());
        QCOMPARE(store.count("history"), 0);
    }
};

QTEST_MAIN(PlatformTest)
#include "platform_test.moc"
