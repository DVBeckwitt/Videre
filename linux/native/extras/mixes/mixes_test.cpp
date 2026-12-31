#include "mixes.h"
#include "share.h"
#include "list.h"
#include "core/cover.h"
#include "recommendations/ratings.h"

#include <QComboBox>
#include <QDialog>
#include <QLabel>
#include <QLineEdit>
#include <QMainWindow>
#include <QPushButton>
#include <QTabWidget>

#include <QJsonDocument>
#include <QNetworkAccessManager>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>

using namespace videre;
using namespace videre::mixes;

namespace {

MediaItem song(QString id, QString name) {
    MediaItem item;
    item.id = id;
    item.kind = Kind::Song;
    item.isPublic = true;
    item.title = name;
    item.durationMs = 61000;
    item.album = "Mélodies";
    item.author = "Åsa";
    return item;
}

const auto first = song("track000001", "Breeze");
const auto second = song("track000002", "Arc");
const auto third = song("track000003", "Café");

struct Host {
    QTemporaryDir directory;
    Store store{directory.path()};
    App app{store};
    SharedQueue sharing{app};
    QNetworkAccessManager guest;
    int status = 0;
    QString key;

    Host() {
        guest.setProxy(QNetworkProxy::NoProxy);
    }

    void resolve() {
        QObject::connect(&app, &App::resolveRequested, &app, [this](quint64 id, const MediaItem &item) {
            Source source;
            source.item = item;
            source.url = QUrl("http://127.0.0.1/sample");
            emit app.resolved(id, source);
        });
    }

    QNetworkReply *request(const QString &path, const QJsonObject &json = {}) {
        QNetworkRequest req(QUrl(sharing.address() + path));
        req.setRawHeader("Origin", sharing.address().toUtf8());
        req.setRawHeader("Content-Type", "application/json");
        if (!key.isEmpty())
            req.setRawHeader("X-Queue-Guest", key.toUtf8());
        if (json.isEmpty())
            return guest.get(req);
        return guest.post(req, QJsonDocument(json).toJson(QJsonDocument::Compact));
    }

    QByteArray finish(QNetworkReply *reply) {
        QSignalSpy done(reply, &QNetworkReply::finished);
        if (!reply->isFinished() && !done.wait(3000))
            qFatal("Shared queue did not respond");
        status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const auto data = reply->readAll();
        reply->deleteLater();
        return data;
    }

    QJsonObject post(const QString &path, const QJsonObject &json) {
        return QJsonDocument::fromJson(finish(request(path, json))).object();
    }
};

}

class MixesTest : public QObject {
    Q_OBJECT
private slots:
    void smartPlaylists() {
        Rule rule;
        rule.name = "Road";
        rule.title = "cafe";
        rule.artist = "asa";
        rule.album = "melodies";
        rule.minimum = 60;
        rule.maximum = 61;
        rule.rating = 4;
        rule.limit = 1;
        rule.descending = true;
        QVERIFY(Rule::fromRow(rule.toRow("one")) == rule);
        const Items candidates{first, second, third};
        QCOMPARE(rule.resolve(candidates, {{third.id, 3}}).size(), 0);
        const auto matches = rule.resolve(candidates, {{third.id, 4}});
        QCOMPARE(matches.size(), 1);
        QCOMPARE(matches.first().id, third.id);
        rule.minimum = 62;
        QVERIFY(!rule.valid());
        QVERIFY(!Rule::fromRow(rule.toRow("one")));
        rule.minimum = 60;
        QVERIFY(!Rule::fromRow(rule.toRow("bad id")));
        rule.title.clear();
        rule.artist = "Loïc";
        auto collaboration = first;
        collaboration.extra["artistCredits"] = QJsonArray{QJsonObject{{"name", "Åsa"}},
                                                         QJsonObject{{"name", "Loic"}}};
        QCOMPARE(rule.resolve({collaboration}, {{first.id, 5}}).size(), 1);
    }

    void stableOrdering() {
        Rule rule;
        rule.name = "Ordered";
        auto unknown = first;
        unknown.title = unknown.id;
        unknown.durationMs = 0;
        auto other = second;
        other.title = third.title;
        const Items rows{unknown, other, third};
        rule.order = Rule::Order::Title;
        for (bool descending : {false, true}) {
            rule.descending = descending;
            const auto sorted = rule.resolve(rows, {});
            QCOMPARE(sorted.size(), 3);
            QCOMPARE(sorted.first().id, other.id);
            QCOMPARE(sorted.last().id, unknown.id);
        }
        rule.order = Rule::Order::Duration;
        QCOMPARE(rule.resolve(rows, {}).last().id, unknown.id);
        rule.minimum = 0;
        QCOMPARE(rule.resolve(rows, {}).size(), 2);
    }

    void restartNamedQueue() {
        QTemporaryDir path;
        QString id;
        {
            Store store(path.path());
            App app(store);
            auto item = third;
            item.url = QUrl("https://example.invalid/file?temporary=true");
            item.extra["temporary"] = true;
            app.playQueue({first, item, first}, 1);
            auto state = app.state();
            state.status = PlaybackStatus::Playing;
            state.positionMs = 18000;
            app.updateState(state);
            app.setShuffle(true);
            app.setRepeat(Repeat::One);
            auto saved = SavedQueue::capture(app, "Tonight");
            QVERIFY(saved);
            QVERIFY(saved->save(store));
            id = saved->id;
        }
        Store store(path.path());
        App app(store);
        auto saved = SavedQueue::read(store, id);
        QVERIFY(saved);
        QCOMPARE(saved->name, "Tonight");
        QCOMPARE(saved->positionMs, 18000);
        QCOMPARE(saved->items.size(), 3);
        QVERIFY(saved->items.at(1).url.isEmpty());
        QVERIFY(!saved->items.at(1).extra.contains("temporary"));
        QVERIFY(saved->resume(app));
        QCOMPARE(app.currentIndex(), 1);
        QCOMPARE(app.repeat(), Repeat::One);
        QVERIFY(app.shuffled());
        QCOMPARE(app.queue().at(1).id, third.id);
        QVERIFY(store.switchProfile(store.addProfile("Other")));
        QVERIFY(!SavedQueue::read(store, id));
        QVERIFY(!saved->save(store));
        QVERIFY(!saved->resume(app));
    }

    void editDuplicateOccurrences() {
        Draft draft{{first, second, first, third, third}, {0, 2, 3}};
        QCOMPARE(draft.duplicates(), (QList<int>{2, 4}));
        draft.shift(true);
        QCOMPARE(draft.selected, (QList<int>{0, 1, 2}));
        QCOMPARE(draft.items.at(1).id, first.id);
        QCOMPARE(draft.items.at(2).id, third.id);
        draft.shift(false);
        QCOMPARE(draft.selected, (QList<int>{1, 2, 3}));
        draft.remove();
        QCOMPARE(draft.items.size(), 2);
        QCOMPARE(draft.items.first().id, second.id);
        QCOMPARE(draft.items.last().id, third.id);
        QVERIFY(draft.selected.isEmpty());
    }

    void coverAndFolders() {
        Host host;
        const auto path = host.directory.filePath("cover.png");
        QImage image(640, 480, QImage::Format_RGB32);
        image.fill(QColor(127, 50, 210));
        QVERIFY(image.save(path));
        auto row = playlist("Café");
        row.extra["cover"] = makeCover(path);
        QVERIFY(QFile::remove(path));
        host.store.save("playlists", row);
        const auto loaded = playlistCover(host.store.items("playlists").first());
        QCOMPARE(loaded.size(), QSize(320, 240));
        row.extra["cover"] = "bad";
        QVERIFY(playlistCover(row).isNull());
        QVERIFY(validFolder("Jazz/Café"));
        QVERIFY(!validFolder("../Private"));
        QVERIFY(!validFolder("Jazz//Live"));
        QVERIFY(!validFolder("/root"));
    }

    void editorWorksWithoutStoringAnUnconfirmedDraft() {
        Host host;
        QMainWindow window;
        installMixes(host.app, window);
        const auto row = playlist("Demo");
        host.store.save("playlists", row);
        host.store.replace(row.id, {first, second, first});
        emit host.app.playlistToolsRequested(row.id);
        auto *tools = window.findChild<QDialog *>("playlist-tools");
        QVERIFY(tools);
        QVERIFY(tools->isVisible());
        auto *list = tools->findChild<QListView *>("editorTracks");
        auto *move = tools->findChild<QPushButton *>("moveSelectionUp");
        auto *undo = tools->findChild<QPushButton *>("undoPlaylistEdit");
        auto *save = tools->findChild<QPushButton *>("savePlaylist");
        auto *folder = tools->findChild<QLineEdit *>("playlistFolder");
        QVERIFY(list && move && undo && save && folder);
        QCOMPARE(list->model()->rowCount(), 3);
        list->setCurrentIndex(list->model()->index(2, 0));
        QVERIFY(move->isEnabled());
        move->click();
        QVERIFY(list->model()->index(1, 0).data().toString().contains(first.title));
        QCOMPARE(host.store.items(row.id).at(1).id, second.id);
        undo->click();
        QVERIFY(list->model()->index(1, 0).data().toString().contains(second.title));
        move->click();
        QTest::keyClicks(folder, "Jazz/Live");
        save->click();
        QCOMPARE(host.store.items(row.id).at(1).id, first.id);
        QCOMPARE(host.store.items("playlists").first().extra.value("folder").toString(), "Jazz/Live");
        QTest::keyClicks(folder, "/Draft");
        host.store.replace(row.id, {third});
        QVERIFY(!save->isEnabled());
        const auto original = host.store.profileId();
        QVERIFY(host.store.switchProfile(host.store.addProfile("Other")));
        QVERIFY(!tools->isVisible());
        QCOMPARE(host.store.count("playlists"), 0);
        QVERIFY(host.store.switchProfile(original));
        QCOMPARE(host.store.items("playlists").first().extra.value("folder").toString(), "Jazz/Live");
        QCOMPARE(host.store.items(row.id).size(), 1);
    }

    void reusedEditorSwitchesPlaylistsWithoutLosingDrafts() {
        Host host;
        QMainWindow window;
        installMixes(host.app, window);
        const auto a = playlist("A");
        const auto b = playlist("B");
        host.store.replace("playlists", {a, b});
        host.store.replace(a.id, {first});
        host.store.replace(b.id, {second, third});
        emit host.app.playlistToolsRequested(a.id);
        auto *tools = window.findChild<QDialog *>("playlist-tools");
        QVERIFY(tools);
        auto *list = tools->findChild<QListView *>("editorTracks");
        auto *folder = tools->findChild<QLineEdit *>("playlistFolder");
        auto *save = tools->findChild<QPushButton *>("savePlaylist");
        QVERIFY(list && folder && save);
        QCOMPARE(list->model()->rowCount(), 1);
        emit host.app.windowRequested("smart-playlists");
        emit host.app.playlistToolsRequested(b.id);
        QCOMPARE(tools->findChild<QTabWidget *>()->currentIndex(), 0);
        QCOMPARE(list->model()->rowCount(), 2);
        QTest::keyClicks(folder, "Draft");
        emit host.app.playlistToolsRequested(a.id);
        QCOMPARE(folder->text(), "Draft");
        QCOMPARE(list->model()->rowCount(), 2);
        save->click();
        QCOMPARE(host.store.itemsByKeys("playlists", {b.key()}).first().extra.value("folder").toString(), "Draft");
        emit host.app.playlistToolsRequested(a.id);
        QCOMPARE(list->model()->rowCount(), 1);
        QVERIFY(folder->text().isEmpty());
        tools->close();
    }

    void smartRulesReloadOnImport() {
        Host host;
        QMainWindow window;
        installMixes(host.app, window);
        emit host.app.windowRequested("smart-playlists");
        auto *tools = window.findChild<QDialog *>("playlist-tools");
        QVERIFY(tools);
        auto *combo = tools->findChild<QComboBox *>("smartPlaylists");
        auto *name = tools->findChild<QLineEdit *>("smartName");
        QVERIFY(combo && name);
        Rule rule;
        rule.name = "First";
        const auto id = QUuid::createUuid().toString(QUuid::WithoutBraces);
        host.store.replace("musicRules", {rule.toRow(id)});
        QCOMPARE(combo->count(), 2);
        combo->setCurrentIndex(1);
        QCOMPARE(name->text(), "First");
        rule.name = "Updated";
        host.store.replace("musicRules", {rule.toRow(id)});
        QCOMPARE(name->text(), "Updated");
        host.store.clear("musicRules");
        QCOMPARE(combo->count(), 1);
        QVERIFY(name->text().isEmpty());
        tools->close();
    }

    void smartPreviewReflectsBookmarkChanges() {
        Host host;
        QMainWindow window;
        installMixes(host.app, window);
        auto item = first;
        item.extra["artistCredits"] = QJsonArray{QJsonObject{{"name", "Åsa"}}, QJsonObject{{"name", "Loïc"}}};
        host.store.save("favorites", item);
        host.store.save("favorites", second);
        emit host.app.windowRequested("smart-playlists");
        auto *tools = window.findChild<QDialog *>("playlist-tools");
        QVERIFY(tools);
        QCOMPARE(tools->findChild<QTabWidget *>()->currentIndex(), 1);
        auto *name = tools->findChild<QLineEdit *>("smartName");
        auto *artist = tools->findChild<QLineEdit *>("smartArtist");
        auto *preview = tools->findChild<QPushButton *>("previewSmart");
        auto *results = tools->findChild<QListView *>("smartResults");
        auto *save = tools->findChild<QPushButton *>("saveSmart");
        QVERIFY(name && artist && preview && results && save);
        QTest::keyClicks(name, "Evening");
        QTest::keyClicks(artist, "Loic");
        preview->click();
        QCOMPARE(results->model()->rowCount(), 1);
        QVERIFY(results->model()->index(0, 0).data().toString().contains(first.title));
        save->click();
        QCOMPARE(host.store.count("musicRules"), 1);
        host.store.setSetting(privateRecordingRatingsKey, QVariantMap{{first.id, 4}});
        QCOMPARE(results->model()->rowCount(), 0);
        preview->click();
        QCOMPARE(results->model()->rowCount(), 1);
        host.store.remove("favorites", item);
        QCOMPARE(results->model()->rowCount(), 0);
        preview->click();
        QCOMPARE(results->model()->rowCount(), 0);
        tools->reject();
    }

    void queueWindows() {
        Host host;
        QMainWindow window;
        installMixes(host.app, window);
        host.app.enqueue({first, second, first});
        emit host.app.windowRequested("saved-queues");
        auto *saved = window.findChild<QDialog *>("saved-queues");
        QVERIFY(saved);
        auto *name = saved->findChild<QLineEdit *>("queueName");
        auto *save = saved->findChild<QPushButton *>("saveCurrentQueue");
        QVERIFY(name && save);
        name->setText("Study");
        save->click();
        QCOMPARE(saved->findChild<QListView *>("savedQueueList")->model()->rowCount(), 1);
        emit host.app.windowRequested("shared-queue");
        auto *share = window.findChild<QDialog *>("shared-queue");
        QVERIFY(share);
        auto *toggle = share->findChild<QPushButton *>("toggleQueueSharing");
        auto *address = share->findChild<QLabel *>("sharingAddress");
        QVERIFY(toggle && address);
        QVERIFY(!address->text().startsWith("http"));
        toggle->click();
        QVERIFY(address->text().startsWith("http://127.0.0.1:"));
        host.store.setSetting("incognito", true);
        QVERIFY(!share->isVisible());
        QVERIFY(!saved->isVisible());
        QVERIFY(!address->text().startsWith("http"));
    }

    void privateQueue() {
        Host host;
        QVERIFY(!SharedQueue::local(QHostAddress::AnyIPv4));
        QVERIFY(!SharedQueue::local(QHostAddress("203.0.113.4")));
        QVERIFY(SharedQueue::local(QHostAddress("192.168.1.10")));
        host.store.setSetting("incognito", true);
        host.app.play(first);
        QVERIFY(!SavedQueue::capture(host.app, "Private"));
        QVERIFY(!host.sharing.start(QHostAddress::LocalHost));
        host.store.setSetting("incognito", false);
        QVERIFY(!SavedQueue::capture(host.app, "Sticky"));
        QVERIFY(host.sharing.start(QHostAddress::LocalHost));
        host.store.setSetting("incognito", true);
        QVERIFY(!host.sharing.active());
        QVERIFY(host.sharing.code().isEmpty());
    }

    void guestFlow() {
        Host host;
        host.resolve();
        auto hidden = second;
        auto live = third;
        live.live = true;
        auto privateSong = song("track000004", "Private");
        privateSong.isPublic = false;
        host.store.save("hidden", hidden);
        auto blocked = song("track000005", "Blocked");
        blocked.authorId = "channel";
        auto creator = blocked;
        creator.kind = Kind::Channel;
        creator.id = blocked.authorId;
        host.store.save("blockedChannels", creator);
        connect(&host.app, &App::queryRequested, this, [&](quint64 id, const Query &query) {
            QCOMPARE(query.type, QueryType::MusicSearch);
            QCOMPARE(query.text, "Summer");
            QCOMPARE(query.options.value("type").toString(), "songs");
            Result result;
            result.items = {hidden, first, first, live, privateSong, blocked};
            emit host.app.queryFinished(id, result);
        });
        QVERIFY(host.sharing.start(QHostAddress::LocalHost));
        for (const auto path : {"/", "/queue.js", "/queue.css"}) {
            QVERIFY(host.finish(host.request(path)).size() > 100);
            QCOMPARE(host.status, 200);
        }
        host.post("/join", {{"code", "wrong"}});
        QCOMPARE(host.status, 403);
        host.key = host.post("/join", {{"code", host.sharing.code()}}).value("key").toString();
        QVERIFY(!host.key.isEmpty());
        QCOMPARE(host.sharing.guests(), QList<int>{1});
        auto result = host.post("/search", {{"query", "Summer"}});
        QCOMPARE(host.status, 200);
        auto matches = result.value("results").toArray();
        QCOMPARE(matches.size(), 1);
        const auto row = matches.first().toObject();
        QCOMPARE(row.size(), 3);
        QCOMPARE(row.value("title").toString(), first.title);
        QVERIFY(!row.contains("id"));
        host.post("/search", {{"query", "Summer"}});
        QCOMPARE(host.status, 429);
        QJsonObject request{{"candidate", row.value("candidate")}, {"requestId", "0123456789abcdef"}};
        host.post("/add", request);
        QCOMPARE(host.status, 200);
        host.post("/add", request);
        QCOMPARE(host.status, 200);
        QCOMPARE(host.app.queue().size(), 1);
        QCOMPARE(host.app.queue().first().id, first.id);
        request["candidate"] = "different";
        host.post("/add", request);
        QCOMPARE(host.status, 409);
        host.sharing.revoke(1);
        QVERIFY(host.sharing.guests().isEmpty());
        host.post("/add", request);
        QCOMPARE(host.status, 401);
        QVERIFY(host.store.switchProfile(host.store.addProfile("Other")));
        QVERIFY(!host.sharing.active());
    }

    void revokeDuringSearch() {
        Host host;
        QVERIFY(host.sharing.start(QHostAddress::LocalHost));
        const auto code = QUrl(host.sharing.invitation()).fragment();
        host.key = host.post("/join", {{"code", code}}).value("key").toString();
        QVERIFY(!host.key.isEmpty());
        QSignalSpy started(&host.app, &App::queryRequested);
        QSignalSpy cancelled(&host.app, &App::cancelRequested);
        auto *request = host.request("/search", {{"query", "Summer"}});
        QTRY_COMPARE(started.size(), 1);
        host.sharing.revoke(1);
        host.finish(request);
        QCOMPARE(host.status, 401);
        QCOMPARE(cancelled.size(), 1);
        QCOMPARE(cancelled.first().first(), started.first().first());
        QVERIFY(host.app.queue().isEmpty());
    }
};

QTEST_MAIN(MixesTest)
#include "mixes_test.moc"
