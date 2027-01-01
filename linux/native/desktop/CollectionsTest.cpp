#include "Browser.h"
#include "Catalog.h"
#include "core/community.h"
#include "core/sources.h"
#include "core/watch.h"
#include "recommendations/preferences.h"

#include <QBuffer>
#include <QDateTime>
#include <QFile>
#include <QJsonArray>
#include <QLabel>
#include <QLineEdit>
#include <QListView>
#include <QMenu>
#include <QMessageBox>
#include <QPushButton>
#include <QSignalSpy>
#include <QSqlQuery>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>

using namespace videre;

namespace {

Items songs(int count) {
    Items items;
    for (int i = 0; i < count; ++i) {
        MediaItem item;
        item.kind = Kind::Song;
        item.id = QString::number(i);
        item.title = "Song " + item.id;
        item.album = i == count - 1 ? "Debut" : "Concert";
        item.durationMs = (i + 1) * 1000;
        items.append(item);
    }
    return items;
}

struct Fixture {
    QTemporaryDir dir;
    Store store{dir.path()};
    App app{store};
    Catalog view{app};
    Browser browser{app, &view};
    QListView *list = view.findChild<QListView *>();
    QAbstractItemModel *model = list->model();
    QLineEdit *filter = view.findChild<QLineEdit *>();

    Fixture() {
        view.resize(960, 520);
        view.show();
    }

    QPushButton *button(const QString &text) {
        for (auto *button : view.findChildren<QPushButton *>())
            if (button->text() == text && button->isVisible())
                return button;
        return nullptr;
    }

    QAction *action(const QString &text) {
        for (auto *button : view.findChildren<QPushButton *>())
            if (button->menu() && !button->isHidden())
                for (auto *action : button->menu()->actions())
                    if (action->text() == text)
                        return action;
        return nullptr;
    }
};

}

class CollectionsTest : public QObject {
    Q_OBJECT
private slots:
    void signingInRetriesOnlyTheBlockedHomePage() {
        Fixture f;
        f.store.setInstances({{"server", "Server", QUrl("https://fixture.invalid"), {}}});
        QSignalSpy queries(&f.app, &App::queryRequested);
        for (const auto route : {"home", "music"}) {
            f.browser.open(route);
            QTRY_COMPARE(queries.size(), 1);
            Result blocked;
            blocked.error = "Sign in to continue";
            blocked.extra["requiresSignIn"] = "server";
            emit f.app.queryFinished(queries.takeFirst().first().toULongLong(), blocked);
            emit f.app.accountSessionChanged("other", true);
            emit f.app.accountSessionChanged("server", false);
            QCoreApplication::processEvents();
            QVERIFY(queries.isEmpty());
            emit f.app.accountSessionChanged("server", true);
            QTRY_COMPARE(queries.size(), 1);
            const auto retry = queries.takeFirst();
            QCOMPARE(retry.last().value<Query>().type, QString(route) == "home" ? QueryType::Popular : QueryType::MusicHome);
            emit f.app.accountSessionChanged("server", true);
            QCoreApplication::processEvents();
            QVERIFY(queries.isEmpty());
        }
    }

    void largeCollectionLoadsOnlyRequestedPagesThenFiltersAcrossAllRows() {
        Fixture f;
        constexpr int size = 5000;
        f.store.replace("favorites", songs(size));
        f.browser.open("favorites");
        QCoreApplication::processEvents();
        const int first = f.model->rowCount();
        QVERIFY(first > 0 && first < size);
        QVERIFY(f.button("Load more"));
        f.button("Load more")->click();
        QVERIFY(f.model->rowCount() > first && f.model->rowCount() < size);
        QCOMPARE(f.model->index(first, 0).data().toString(), "Song " + QString::number(first));
        f.filter->setText("debUt");
        QTRY_COMPARE(f.model->rowCount(), 1);
        QCOMPARE(f.model->index(0, 0).data().toString(), "Song 4999");
        QVERIFY(!f.button("Load more"));
        QSignalSpy play(&f.view, &Catalog::playAllRequested);
        QVERIFY(f.button("Play all"));
        f.button("Play all")->click();
        QCOMPARE(play.size(), 1);
        QCOMPARE(play.first().first().value<Items>().size(), 1);
        f.filter->clear();
        QCOMPARE(f.model->rowCount(), size);
    }

    void wholeCollectionSortAndShuffleIncludeLaterPages() {
        Fixture f;
        const auto all = songs(571);
        f.store.replace("playlist:Mix", all);
        f.browser.open("playlist:Mix");
        QSignalSpy play(&f.view, &Catalog::playAllRequested);
        QVERIFY(f.button("Shuffle"));
        f.button("Shuffle")->click();
        QTRY_COMPARE(play.size(), 1);
        QCOMPARE(play.first().first().value<Items>().size(), all.size());
        QCOMPARE(play.first().last().toBool(), true);
        f.browser.reload();
        QVERIFY(f.action("Longest first"));
        f.action("Longest first")->trigger();
        QTRY_COMPARE(f.model->rowCount(), all.size());
        QCOMPARE(f.model->index(0, 0).data().toString(), all.last().title);
    }

    void playlistMoveOnlyWritesAdjacentRowsInTheActiveProfile() {
        Fixture f;
        const QString bucket = "playlist:Mix";
        const auto original = f.store.profileId();
        const auto other = f.store.addProfile("Other");
        const auto tracks = songs(5);
        QVERIFY(f.store.switchProfile(other));
        f.store.replace(bucket, tracks);
        QVERIFY(f.store.switchProfile(original));
        auto duplicate = tracks.at(1);
        duplicate.title = "Later copy";
        f.store.replace(bucket, {tracks.at(0), tracks.at(1), tracks.at(4), tracks.at(2), duplicate, tracks.at(3)});
        f.store.remove(bucket, tracks.at(4));
        f.browser.open(bucket);
        QSignalSpy changed(&f.store, &Store::collectionChanged);
        QSqlDatabase db;
        for (const auto &name : QSqlDatabase::connectionNames()) {
            const auto connection = QSqlDatabase::database(name);
            if (connection.databaseName() == f.dir.filePath("videre.sqlite"))
                db = connection;
        }
        QVERIFY(db.isOpen());
        const auto writes = [&db] {
            QSqlQuery query("SELECT total_changes()", db);
            return query.next() ? query.value(0).toLongLong() : -1;
        };
        const auto before = writes();
        f.browser.action("move-up", tracks.first());
        f.browser.action("move-down", tracks.at(3));
        f.browser.action("move-down", tracks.at(4));
        QVERIFY(changed.isEmpty());
        f.browser.action("move-down", duplicate);
        QCOMPARE(writes() - before, 2);
        QCOMPARE(changed.size(), 1);
        QCOMPARE(changed.first().first().toString(), bucket);
        const auto moved = f.store.items(bucket);
        QCOMPARE(moved.size(), 5);
        QCOMPARE(moved.at(1).title, tracks.at(2).title);
        QCOMPARE(moved.at(2).title, tracks.at(1).title);
        QCOMPARE(moved.at(3).title, duplicate.title);
        f.browser.action("move-up", tracks.at(1));
        QCOMPARE(f.store.items(bucket).at(1).title, tracks.at(1).title);
        QVERIFY(f.store.switchProfile(other));
        QCOMPARE(f.store.items(bucket).at(1).title, tracks.at(1).title);
        QCOMPARE(f.store.count(bucket), tracks.size());
    }

    void navigationCancelsPendingCollectionActions() {
        Fixture f;
        f.store.replace("favorites", songs(600));
        f.store.replace("watchLater", songs(1));
        f.browser.open("favorites");
        QSignalSpy play(&f.view, &Catalog::playAllRequested);
        QVERIFY(f.button("Play all"));
        f.button("Play all")->click();
        f.browser.open("later");
        QCoreApplication::processEvents();
        QCOMPARE(play.size(), 0);
        QCOMPARE(f.model->rowCount(), 1);
        QCOMPARE(f.model->index(0, 0).data().toString(), "Song 0");
    }

    void layoutAndDensityApplyLiveAndRetainRouteDefaults() {
        Fixture f;
        f.store.replace("favorites", songs(12));
        f.browser.open("favorites");
        QVERIFY(f.button("Grid"));
        const auto normal = f.list->gridSize();
        f.store.setSetting("catalogDensity", "compact");
        QVERIFY(f.list->gridSize().height() < normal.height());
        f.store.setSetting("catalogDensity", "large");
        QVERIFY(f.list->gridSize().height() > normal.height());
        f.store.setSetting("catalogLayout", "grid");
        QVERIFY(f.button("List"));
        f.store.setSetting("catalogLayout", "auto");
        QVERIFY(f.button("Grid"));
        f.store.setSetting("catalogLayout", "list");
        f.view.setRoute("home");
        QVERIFY(f.button("Grid"));
    }

    void visiblePublicCardsUseAlternateArtworkWithoutChangingMedia() {
        Fixture f;
        auto &watch = WatchServices::forApp(f.app);
        auto items = songs(100);
        for (auto &item : items) {
            item.id = item.id.rightJustified(11, '0');
            item.isPublic = true;
            item.kind = Kind::Video;
            item.thumbnail = QUrl("https://fixture.invalid/" + item.id);
        }
        items[0].isPublic = false;
        items[0].thumbnail.clear();
        items[2].extra["authenticated"] = true;
        items[2].thumbnail.clear();
        items[3].extra["isListed"] = false;
        items[3].thumbnail.clear();
        QSet<QString> visible;
        bool requestedDetails = false;
        bool requestedThumbnails = false;
        QImage cover(32, 18, QImage::Format_RGB32);
        cover.fill(Qt::green);
        watch.lookup = [&](const MediaItem &item, bool details, bool thumbnails) {
            visible.insert(item.id);
            requestedDetails |= details;
            requestedThumbnails |= thumbnails;
            return WatchData{"Alternate title", thumbnails ? cover : QImage{}};
        };
        QSignalSpy images(&f.app, &App::imageRequested);
        QSignalSpy activated(&f.view, &Catalog::activated);
        f.view.setRoute("home");
        f.view.setPage("Home", {}, items);
        QTRY_VERIFY(!visible.isEmpty());
        QVERIFY(visible.size() < items.size());
        QVERIFY(!visible.contains(items.first().id));
        QVERIFY(!visible.contains(items.at(2).id));
        QVERIFY(!visible.contains(items.at(3).id));
        QVERIFY(!requestedDetails);
        QVERIFY(requestedThumbnails);
        QCOMPARE(images.size(), 0);
        const auto index = f.model->index(1, 0);
        const auto before = f.list->viewport()->grab().toImage();
        visible.clear();
        cover.fill(Qt::blue);
        emit watch.changed(items.at(1).id);
        QTRY_VERIFY(visible.contains(items.at(1).id));
        QVERIFY(f.list->viewport()->grab().toImage() != before);
        f.list->setCurrentIndex(index);
        QTest::keyClick(f.list, Qt::Key_Return);
        QCOMPARE(activated.size(), 1);
        QCOMPARE(activated.first().first().value<MediaItem>().title, items.at(1).title);
        requestedThumbnails = false;
        visible.clear();
        f.store.setSetting("showThumbnails", false);
        QTRY_VERIFY(!visible.isEmpty());
        QVERIFY(!requestedThumbnails);
    }

    void offlinePageOnlyOpensValidatedCopies() {
        Fixture f;
        const auto items = songs(402);
        f.store.replace("downloads", items);
        PlaybackSources::forApp(f.app).download = [](MediaItem item) -> std::optional<MediaItem> {
            if (item.id != "401")
                return {};
            item.url = QUrl::fromLocalFile("/fixture.offline");
            return item;
        };
        f.browser.open("offline");
        QTRY_COMPARE(f.model->rowCount(), 1);
        QCOMPARE(f.model->index(0, 0).data().toString(), items.last().title);
        f.store.clear("downloads");
        QCOMPARE(f.model->rowCount(), 0);
    }

    void batchDownloadPromptsForRemoteItemsAndChecksProfile() {
        Fixture f;
        auto items = songs(13);
        for (auto &item : items)
            item.id = item.id.rightJustified(11, '0');
        items[8].kind = Kind::Episode;
        items[9].extra["isUpcoming"] = true;
        items[10].extra["downloaded"] = true;
        items[11].extra["libraryPath"] = true;
        items[12].id = "malformed";
        items[0].kind = Kind::LocalAudio;
        items[1].url = QUrl::fromLocalFile("/fixture.audio");
        items[2].kind = Kind::LocalVideo;
        items[3].live = true;
        items[4].kind = Kind::Channel;
        f.store.replace("playlist:Mix", items);
        f.browser.open("playlist:Mix");
        QSignalSpy batches(&f.app, &App::downloadBatchRequested);
        auto *action = f.action("Download all…");
        QVERIFY(action);
        bool confirmed = false;
        QTimer::singleShot(0, &f.view, [&] {
            auto *box = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
            if (box) {
                confirmed = box->text().contains("3 items");
                box->button(QMessageBox::Yes)->click();
            }
        });
        action->trigger();
        QVERIFY(confirmed);
        QCOMPARE(batches.size(), 1);
        QCOMPARE(batches.first().first().toString(), f.store.profileId());
        QCOMPARE(batches.first().last().value<Items>().size(), 3);
        const auto second = f.store.addProfile("Second");
        QTimer::singleShot(0, &f.view, [&] {
            auto *box = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
            if (box) {
                f.store.switchProfile(second);
                box->button(QMessageBox::Yes)->click();
            }
        });
        action->trigger();
        QCOMPARE(batches.size(), 1);
        QCOMPARE(f.model->rowCount(), 0);
    }

    void playlistNotificationTracksCurrentPublicInstanceAndPrivacy() {
        Fixture f;
        f.store.setInstances({{"first", "Fixture", QUrl("https://fixture.invalid"), {}}});
        MediaItem playlist;
        playlist.kind = Kind::Playlist;
        playlist.title = "Mix";
        playlist.isPublic = true;
        playlist.instanceId = "first";
        playlist.id = "PLfixture";
        f.view.setRoute("playlist", playlist);
        f.view.setPage(playlist.title, {}, songs(1));
        auto *options = f.button("Options");
        QVERIFY(options && options->menu());
        emit options->menu()->aboutToShow();
        auto *alert = f.action("Notify about new videos");
        QVERIFY(alert && !alert->isChecked());
        alert->trigger();
        QVERIFY(f.store.contains("notificationTargets", playlist));
        emit options->menu()->aboutToShow();
        alert = f.action("Notify about new videos");
        QVERIFY(alert && alert->isChecked());
        alert->trigger();
        QVERIFY(!f.store.contains("notificationTargets", playlist));
        f.store.setSetting("incognito", true);
        emit options->menu()->aboutToShow();
        QVERIFY(!f.action("Notify about new videos"));
    }

    void interestEditorsCanBeOpenedOfflineOnlyFromTheirOwnPage() {
        Fixture f;
        QSignalSpy requests(&f.app, &App::windowRequested);
        QSignalSpy queries(&f.app, &App::queryRequested);
        QSignalSpy writes(&f.store, &Store::settingChanged);
        for (const QString route : {"home", "music"}) {
            f.browser.open(route);
            QVERIFY(f.button("Options"));
            const bool music = route == "music";
            auto *edit = f.action(music ? "Edit music interests…" : "Edit video interests…");
            QVERIFY(edit && edit->isVisible() && edit->isEnabled());
            emit f.view.pageActionRequested(music ? "watch-interests" : "music-interests");
            QVERIFY(requests.isEmpty());
            edit->trigger();
            QCOMPARE(requests.size(), 1);
            const QString action = music ? "music-interests" : "watch-interests";
            QCOMPARE(requests.takeFirst().first().toString(), action);
            QVERIFY(writes.isEmpty());
            f.store.setSetting("incognito", true);
            QVERIFY(!edit->isVisible());
            emit f.view.pageActionRequested(action);
            QVERIFY(requests.isEmpty());
            f.store.setSetting("incognito", false);
            QVERIFY(edit->isVisible() && edit->isEnabled());
            writes.clear();
        }
        f.browser.open("subscriptions");
        emit f.view.pageActionRequested("watch-interests");
        emit f.view.pageActionRequested("music-interests");
        QCoreApplication::processEvents();
        QVERIFY(requests.isEmpty() && queries.isEmpty() && writes.isEmpty());
    }

    void groupsStayAccessibleOnEmptyAccountFeedAndTrackRenames() {
        Fixture f;
        MediaItem group;
        group.id = "group";
        group.title = "R&B";
        f.store.save("subscriptionGroups", group);
        f.browser.open("feed");
        auto *submenu = f.action("On-device feed");
        QVERIFY(submenu && submenu->menu());
        auto *menu = submenu->menu();
        emit menu->aboutToShow();
        QCOMPARE(menu->actions().last()->text(), "R&&B");
        group.title = "New name";
        f.store.save("subscriptionGroups", group);
        emit menu->aboutToShow();
        QCOMPARE(menu->actions().last()->text(), group.title);
        QSignalSpy opened(&f.browser, &Browser::openRequested);
        menu->actions().last()->trigger();
        QCOMPARE(opened.size(), 1);
        QCOMPARE(opened.first().first().toString(), "local-feed");
        QCOMPARE(opened.first().last().value<MediaItem>().id, group.id);
    }

    void confirmationCannotClearAnotherCollection() {
        Fixture f;
        f.store.replace("history", songs(2));
        f.store.replace("playlist:Mix", songs(3));
        f.store.replace("favorites", songs(4));
        for (const QString route : {"history", "playlist:Mix"}) {
            f.browser.open(route);
            auto *action = f.action(route == "history" ? "Clear history" : "Delete playlist");
            QVERIFY(action);
            QTimer::singleShot(0, &f.view, [&] {
                auto *box = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
                if (box) {
                    f.browser.open("favorites");
                    box->button(QMessageBox::Yes)->click();
                }
            });
            action->trigger();
            QCOMPARE(f.store.count("favorites"), 4);
            QCOMPARE(f.store.count("history"), 2);
            QCOMPARE(f.store.count("playlist:Mix"), 3);
            QCOMPARE(f.model->rowCount(), 4);
        }
    }

    void copyLinkRejectsPrivatePlaylistsAndMissingOrSensitiveEpisodeLinks() {
        MediaItem item;
        item.kind = Kind::Episode;
        item.id = "episode-key";
        QVERIFY(Browser::itemLink(item).isEmpty());
        item.url = QUrl("https://fixture.invalid/audio?private=1");
        QVERIFY(Browser::itemLink(item).isEmpty());
        item.url = QUrl("https://fixture.invalid/audio");
        QCOMPARE(Browser::itemLink(item), item.url);
        item.kind = Kind::Playlist;
        item.id = "IVPprivate";
        QVERIFY(Browser::itemLink(item).isEmpty());
        item.id = "PLpublic";
        QCOMPARE(Browser::itemLink(item), QUrl("https://www.youtube.com/playlist?list=PLpublic"));
        item.extra["authenticated"] = true;
        QVERIFY(Browser::itemLink(item).isEmpty());
    }

    void playlistBrowserRetainsMetadataAndFiltersByFolder() {
        Fixture f;
        MediaItem list;
        list.kind = Kind::Playlist;
        list.id = "playlist:Acoustic";
        list.title = "Acoustic";
        list.extra["folder"] = "Music/Folk";
        f.store.save("playlists", list);
        f.store.replace("playlist:Other", songs(1));
        f.browser.open("playlists");
        QCOMPARE(f.model->rowCount(), 2);
        f.filter->setText("folk");
        QCOMPARE(f.model->rowCount(), 1);
        const auto index = f.model->index(0, 0);
        QVERIFY(index.data(Qt::AccessibleTextRole).toString().contains("Music/Folk"));
        QSignalSpy activated(&f.view, &Catalog::activated);
        QTest::keyClick(f.list, Qt::Key_Return);
        QCOMPARE(activated.size(), 1);
        QCOMPARE(activated.first().first().value<MediaItem>().extra, list.extra);
    }

    void changingCollectionInvalidatesOffsetsButKeepsFilteringAndOrder() {
        Fixture f;
        const auto items = songs(551);
        f.store.replace("playlist:Long", items);
        f.browser.open("playlist:Long");
        f.filter->setText("Concert");
        auto *sort = f.action("Longest first");
        QVERIFY(sort);
        sort->trigger();
        QTRY_COMPARE(f.model->rowCount(), 550);
        f.store.remove("playlist:Long", items.at(549));
        QTRY_COMPARE(f.model->rowCount(), 549);
        QCOMPARE(f.filter->text(), "Concert");
        QCOMPARE(f.model->index(0, 0).data().toString(), items.at(548).title);
        QCOMPARE(f.model->index(548, 0).data().toString(), items.first().title);
    }

    void supplementaryHomeSearchRequiresAFreshFirstPageAndConsent() {
        Fixture f;
        f.store.setInstances({{"first", "Fixture", QUrl("https://fixture.invalid"), {}},
                              {"second", "Fallback", QUrl("https://fallback.invalid"), {}}});
        f.store.setSetting("interests", QStringList{"Astronomy"});
        QSignalSpy requests(&f.app, &App::queryRequested);
        auto candidate = [](const QString &id) {
            MediaItem item;
            item.kind = Kind::Video;
            item.id = id;
            item.title = "Video " + id;
            item.author = "Channel " + id;
            item.authorId = "UC" + id + id;
            item.durationMs = 180'000;
            item.isPublic = true;
            return item;
        };
        Result page;
        page.instanceId = "first";
        page.items = {candidate("abcdefghijk")};
        auto open = [&](const Result &result) {
            requests.clear();
            f.browser.open("home");
            QTRY_COMPARE(requests.size(), 1);
            QCOMPARE(requests.first().last().value<Query>().type, QueryType::Popular);
            emit f.app.queryFinished(requests.first().first().toULongLong(), result);
            QCoreApplication::processEvents();
            QCOMPARE(f.model->rowCount(), 1);
        };
        open(page);
        QCOMPARE(requests.size(), 1);

        f.store.setSetting("discoveryTopics", true);
        auto fallback = page;
        fallback.instanceId = "second";
        open(fallback);
        QCOMPARE(requests.size(), 1);
        auto paged = page;
        paged.continuation = "cursor";
        open(paged);
        QCOMPARE(requests.size(), 1);
        auto *more = f.button("Load more");
        QVERIFY(more);
        more->click();
        QTRY_COMPARE(requests.size(), 2);
        QCOMPARE(requests.last().last().value<Query>().continuation, "cursor");
        emit f.app.queryFinished(requests.last().first().toULongLong(), page);
        QCoreApplication::processEvents();
        QCOMPARE(requests.size(), 2);

        auto cached = page;
        cached.extra["cachedAt"] = QDateTime::currentMSecsSinceEpoch();
        open(cached);
        QCOMPARE(requests.size(), 1);
        f.store.setSetting("incognito", true);
        open(page);
        QCOMPARE(requests.size(), 1);
        f.store.setSetting("incognito", false);

        open(page);
        QTRY_COMPARE(requests.size(), 2);
        const auto search = requests.last().last().value<Query>();
        QCOMPARE(search.type, QueryType::Search);
        QCOMPARE(search.text, "Astronomy");
        QCOMPARE(search.instanceId, page.instanceId);
        QVERIFY(!search.options.value("authenticated").toBool());
        Result supplement;
        supplement.instanceId = page.instanceId;
        supplement.items = {candidate("lmnopqrstuv")};
        emit f.app.queryFinished(requests.last().first().toULongLong(), supplement);
        QTRY_COMPARE(f.model->rowCount(), 2);
        QCOMPARE(f.model->index(0, 0).data().toString(), page.items.first().title);
        QCOMPARE(f.model->index(1, 0).data().toString(), supplement.items.first().title);
        QCOMPARE(f.store.count("searchHistory"), 0);

        open(page);
        QTRY_COMPARE(requests.size(), 2);
        const auto pending = requests.last().first().toULongLong();
        QSignalSpy cancelled(&f.app, &App::cancelRequested);
        f.browser.open("favorites");
        QVERIFY(!cancelled.isEmpty());
        QCOMPARE(cancelled.last().first().toULongLong(), pending);
        emit f.app.queryFinished(pending, supplement);
        QCoreApplication::processEvents();
        QCOMPARE(f.model->rowCount(), 0);
    }

    void onRepeatIsBrowsableOfflineAndHonorsHistoryAndSectionChanges() {
        Fixture f;
        const auto repeat = Browser::musicSection("onRepeat");
        auto song = songs(1).first();
        song.durationMs = 100'000;
        song.extra["playedMs"] = 92'000;
        const auto now = QDateTime::currentDateTimeUtc();
        for (int days : {7, 0}) {
            song.extra["watchedAt"] = now.addDays(-days).addSecs(-120).toString(Qt::ISODateWithMs);
            f.store.save("history", song);
        }
        QSignalSpy requests(&f.app, &App::queryRequested);
        f.browser.open("music", repeat);
        QCOMPARE(f.model->rowCount(), 1);
        QCOMPARE(f.model->index(0, 0).data().toString(), song.title);
        QVERIFY(f.app.queue().isEmpty());
        QVERIFY(f.button("Play all"));
        QSignalSpy plays(&f.view, &Catalog::playAllRequested);
        f.button("Play all")->click();
        QCOMPARE(plays.size(), 1);
        const auto tracks = plays.first().first().value<Items>();
        QCOMPARE(tracks.size(), 1);
        QCOMPARE(tracks.first().id, song.id);
        QVERIFY(!tracks.first().extra.contains("musicPlays"));
        MediaItem video;
        video.id = "abcdefghijk";
        video.title = "Another video";
        f.store.save("history", video);
        f.filter->setText(song.title);
        QSignalSpy resets(f.model, &QAbstractItemModel::modelReset);
        f.store.remove("history", video);
        QVERIFY(resets.isEmpty());
        QCOMPARE(f.filter->text(), song.title);
        QCOMPARE(f.model->rowCount(), 1);
        f.store.setSetting("musicSections", QStringList{});
        QCOMPARE(f.model->rowCount(), 0);
        f.store.setSetting("musicSections", QStringList{"onRepeat"});
        QCOMPARE(f.model->rowCount(), 1);
        f.store.setSetting("incognito", true);
        f.browser.open("music", repeat);
        QCOMPARE(f.model->rowCount(), 0);
        f.store.setSetting("incognito", false);
        f.browser.open("music", repeat);
        QCOMPARE(f.model->rowCount(), 1);
        f.store.clear("history");
        QCOMPARE(f.model->rowCount(), 0);
        const auto emptyState = [&] {
            for (auto *label : f.view.findChildren<QLabel *>())
                if (label->isVisible() && label->text() == "Songs you play often will appear here.")
                    return true;
            return false;
        };
        QVERIFY(emptyState());
        f.store.setSetting("rememberHistory", false);
        f.browser.reload();
        QVERIFY(!emptyState());
        QCoreApplication::processEvents();
        QVERIFY(requests.isEmpty());
    }

    void genreChoicesUseVidereCatalogTerms() {
        Fixture f;
        f.store.setInstances({{"first", "Fixture", QUrl("https://fixture.invalid"), {}}});
        auto genres = Browser::musicGenres();
        QCOMPARE(genres.mid(0, 4), QStringList({"Pop", "Jazz", "Classical", "Electronic"}));
        QCOMPARE(genres.removeDuplicates(), 0);
        QCOMPARE(genres.size(), 65);
        const QMap<QString, QString> searches{
            {"Children’s music", "children's music"},
            {"Drum and bass", "drum and bass official music video"},
            {"R&B/Soul", "r&b soul music"},
            {"World", "world music"}
        };
        QSignalSpy requests(&f.app, &App::queryRequested);
        for (const auto &[genre, term] : searches.asKeyValueRange()) {
            QVERIFY(genres.contains(genre));
            f.browser.open("music", Browser::musicSection("genres", genre));
            QTRY_COMPARE(requests.size(), 1);
            QCOMPARE(requests.takeFirst().last().value<Query>().text, term);
        }
        f.browser.open("music", Browser::musicSection("genres", "Unknown genre"));
        QCoreApplication::processEvents();
        QVERIFY(requests.isEmpty());
    }

    void genreSelectionKeepsMusicSearchSeparateFromDiscover() {
        Fixture f;
        f.store.setInstances({{"first", "Fixture", QUrl("https://fixture.invalid"), {}}});
        f.store.setSetting("country", "GB");
        f.store.setSetting("discoveryCache", true);
        f.store.setSetting("discoveryMusic", true);
        f.store.setSetting("musicInterests", QStringList{"Piano"});
        const auto jazz = Browser::musicSection("genres", "Jazz");
        QSignalSpy requests(&f.app, &App::queryRequested);
        f.browser.open("music", jazz);
        QTRY_VERIFY(!requests.isEmpty());
        const auto query = requests.first().last().value<Query>();
        QCOMPARE(query.type, QueryType::MusicSearch);
        QCOMPARE(query.text, "jazz music");
        QCOMPARE(query.options.value("type").toString(), "songs");
        QCOMPARE(query.options.value("region").toString(), "GB");
        QVERIFY(!query.options.contains("discoveryCache"));
        Result result;
        result.instanceId = "first";
        result.items = songs(1);
        result.items.first().isPublic = true;
        result.items.first().durationMs = 200'000;
        result.items.first().id = "abcdefghijk";
        emit f.app.queryFinished(requests.first().first().toULongLong(), result);
        QCoreApplication::processEvents();
        QCOMPARE(requests.size(), 1);
        QCOMPARE(f.model->rowCount(), 1);
        QVERIFY(f.browser.canResumeRoute("music"));
        QVERIFY(!f.browser.canResumeRoute("home"));
        QVERIFY(f.browser.canResume("music", jazz));
        QVERIFY(!f.browser.canResume("music", {}));
        QVERIFY(!f.browser.canResume("music", Browser::musicSection("genres")));
        f.browser.open("music", Browser::musicSection("genres"));
        QTRY_COMPARE(requests.size(), 2);
        QCOMPARE(requests.last().last().value<Query>().text, "pop music");
        const auto pending = requests.last().first().toULongLong();
        QSignalSpy cancelled(&f.app, &App::cancelRequested);
        f.browser.open("music", Browser::musicSection("onRepeat"));
        QCOMPARE(cancelled.size(), 1);
        QCOMPARE(cancelled.first().first().toULongLong(), pending);
        emit f.app.queryFinished(pending, result);
        QCoreApplication::processEvents();
        QCOMPARE(requests.size(), 2);
        QCOMPARE(f.model->rowCount(), 0);
        QVERIFY(f.store.items("searchHistory").isEmpty());
    }

    void supplementaryMusicPagesRetryAndCancelOnNavigation() {
        Fixture f;
        f.store.setInstances({{"first", "Fixture", QUrl("https://fixture.invalid"), {}}});
        f.store.setSetting("discoveryMusic", true);
        f.store.setSetting("musicInterests", QStringList{"Piano"});
        QSignalSpy requests(&f.app, &App::queryRequested);
        f.browser.open("music");
        QTRY_COMPARE(requests.size(), 1);
        Result page;
        page.instanceId = "first";
        auto song = songs(1).first();
        song.isPublic = true;
        song.durationMs = 200'000;
        song.id = "abcdefghijk";
        page.items = {song};
        emit f.app.queryFinished(requests.first().first().toULongLong(), page);
        QTRY_COMPARE(requests.size(), 2);
        const auto query = requests.last().last().value<Query>();
        QCOMPARE(query.type, QueryType::MusicSearch);
        QCOMPARE(query.options.value("type").toString(), "songs");
        QCOMPARE(query.text, "Piano");
        song.id = "lmnopqrstuv";
        song.title = "More music";
        page.items.append(song);
        page.continuation = "next";
        emit f.app.queryFinished(requests.last().first().toULongLong(), page);
        QTRY_COMPARE(f.model->rowCount(), 2);
        auto *more = f.button("Load more");
        QVERIFY(more);
        more->click();
        QTRY_COMPARE(requests.size(), 3);
        QCOMPARE(requests.last().last().value<Query>().continuation, "next");
        Result error;
        error.error = "Unavailable";
        emit f.app.queryFinished(requests.last().first().toULongLong(), error);
        QCOMPARE(f.model->rowCount(), 2);
        auto *retry = f.button("Try again");
        QVERIFY(retry);
        retry->click();
        QTRY_COMPARE(requests.size(), 4);
        QCOMPARE(requests.last().last().value<Query>().continuation, "next");
        f.browser.cancel();
        QVERIFY(!f.browser.canResume("music", {}));
        emit f.app.queryFinished(requests.last().first().toULongLong(), page);
        QCOMPARE(f.model->rowCount(), 2);
    }

    void rankedHomeRetainsHiddenRowsForLocalReveal() {
        Fixture f;
        f.store.setInstances({{"first", "Fixture", QUrl("https://fixture.invalid"), {}}});
        QSignalSpy requests(&f.app, &App::queryRequested);
        auto &community = CommunityServices::forApp(f.app);
        community.lookup = [](const MediaItem &item, bool) {
            return CommunityView{item.authorId == "listed", {}};
        };
        for (const QString route : {"home", "music"}) {
            requests.clear();
            f.browser.open(route);
            QTRY_COMPARE(requests.size(), 1);
            Result result;
            auto item = songs(1).first();
            item.kind = route == "music" ? Kind::Song : Kind::Video;
            item.id = "abcdefghijk";
            item.authorId = "listed";
            item.durationMs = 180'000;
            item.isPublic = true;
            result.items = {item};
            emit f.app.queryFinished(requests.first().first().toULongLong(), result);
            QCOMPARE(f.model->rowCount(), 0);
            auto *toggle = f.view.findChild<QPushButton *>("communityHidden");
            QVERIFY(toggle && toggle->isVisible());
            toggle->click();
            QCOMPARE(f.model->rowCount(), 1);
            QCOMPARE(f.model->index(0, 0).data().toString(), item.title);
            QCoreApplication::processEvents();
            QCOMPARE(requests.size(), 1);
        }
    }

    void cacheFallbackIndicatesSavedCopyOnlyOnRequestedPublicRoutes() {
        Fixture f;
        f.store.setInstances({{"first", "Fixture", QUrl("https://fixture.invalid"), {}}});
        QSignalSpy requests(&f.app, &App::queryRequested);
        auto request = [&](const QString &route) {
            f.browser.open(route);
            QCoreApplication::processEvents();
            return requests.isEmpty() ? Query{} : requests.last().last().value<Query>();
        };
        QVERIFY(!request("home").options.contains("discoveryCache"));
        f.store.setSetting("discoveryCache", true);
        for (const auto route : {"home", "music", "trending"}) {
            QVERIFY(request(route).options.value("discoveryCache").toBool());
            Result result;
            result.extra["cachedAt"] = QDateTime::currentMSecsSinceEpoch();
            result.extra["refreshError"] = "offline";
            emit f.app.queryFinished(requests.last().first().toULongLong(), result);
            auto *status = f.view.findChild<QLabel *>("muted");
            QVERIFY(status && status->isVisible());
            QVERIFY(status->text().contains("Offline copy"));
            QVERIFY(status->text().contains("Saved"));
        }
        for (const auto route : {"search", "music-search", "feed", "account-playlists"})
            QVERIFY(!request(route).options.contains("discoveryCache"));
        f.store.setSetting("incognito", true);
        QVERIFY(!request("home").options.contains("discoveryCache"));
    }

    void listenBrainzNeedsAnExplicitPublicSongSelection() {
        Fixture f;
        auto song = songs(1).first();
        song.id = "ABCDEFGHIJK";
        song.author = "Fixture";
        song.isPublic = true;
        QSignalSpy queries(&f.app, &App::queryRequested);
        QSignalSpy requests(&PlaybackSources::forApp(f.app), &PlaybackSources::similarSongsRequested);
        f.view.setRoute("music");
        auto check = [&](const MediaItem &item, bool available) {
            f.view.setPage("Music", {}, {item}, true);
            QTest::keyClick(f.list, Qt::Key_Menu);
            auto *menu = qobject_cast<QMenu *>(QApplication::activePopupWidget());
            QVERIFY(menu);
            QAction *similar = nullptr;
            for (auto *action : menu->actions())
                if (action->text() == "Similar songs with ListenBrainz…")
                    similar = action;
            QCOMPARE(similar != nullptr, available);
            QVERIFY(requests.isEmpty());
            if (similar) {
                similar->trigger();
                QCOMPARE(requests.size(), 1);
                QCOMPARE(requests.takeFirst().first().value<MediaItem>().key(), item.key());
            } else {
                f.browser.action("similar-songs", item);
                QVERIFY(requests.isEmpty());
            }
            menu->close();
        };
        check(song, true);
        auto invalid = song;
        invalid.author = " ";
        check(invalid, false);
        invalid = song;
        invalid.id = "short";
        check(invalid, false);
        invalid = song;
        invalid.live = true;
        check(invalid, false);
        invalid = song;
        invalid.isPublic = false;
        check(invalid, false);
        invalid = song;
        invalid.url = QUrl("https://fixture.invalid/song");
        check(invalid, false);
        invalid = song;
        invalid.extra = {{"authenticated", true}};
        check(invalid, false);
        invalid.extra = {{"isListed", false}};
        check(invalid, false);
        f.store.setSetting("incognito", true);
        check(song, false);
        QCoreApplication::processEvents();
        QVERIFY(queries.isEmpty());
    }

    void explicitLyricsAndRecommendationChoicesOnSavedSongs() {
        Fixture f;
        auto song = songs(1).first();
        song.id = "ABCDEFGHIJK";
        f.store.save("favorites", song);
        f.browser.open("favorites");
        QSignalSpy lyrics(&PlaybackSources::forApp(f.app), &PlaybackSources::lyricsRequested);
        auto trigger = [&](const QString &label) {
            QTest::keyClick(f.list, Qt::Key_Menu);
            auto *menu = qobject_cast<QMenu *>(QApplication::activePopupWidget());
            if (!menu)
                return false;
            for (auto *action : menu->actions()) {
                if (action->text() == label) {
                    action->trigger();
                    menu->close();
                    return true;
                }
            }
            menu->close();
            return false;
        };
        QCOMPARE(lyrics.size(), 0);
        QVERIFY(trigger("Lyrics…"));
        QCOMPARE(lyrics.size(), 1);
        QCOMPARE(lyrics.first().first().value<MediaItem>().key(), song.key());
        QVERIFY(trigger("Ignore for recommendations"));
        QVERIFY(f.store.contains("ignoredMusic", song));
        QVERIFY(trigger("Allow for recommendations"));
        QVERIFY(!f.store.contains("ignoredMusic", song));
        f.store.setSetting("incognito", true);
        QVERIFY(!trigger("Ignore for recommendations"));
        f.browser.action("music-ignore", song);
        QVERIFY(!f.store.contains("ignoredMusic", song));
    }

    void playlistContextIsLimitedToValidatedPlaybackAndClearedOnReplay() {
        Fixture f;
        auto song = songs(1).first();
        song.id = "ABCDEFGHIJK";
        f.store.save("playlist:Local playlist", song);
        f.browser.open("playlist:Local playlist");
        QSignalSpy plays(&f.view, &Catalog::playAllRequested);
        auto play = [&] {
            auto *button = f.button("Play all");
            if (!button)
                return MediaItem{};
            button->click();
            return plays.takeFirst().first().value<Items>().first();
        };
        const auto local = play();
        QVERIFY(local.extra.value("playlistId").toString().startsWith("local:"));
        QVERIFY(!local.extra.value("playlistId").toString().contains("Local playlist"));
        QCOMPARE(local.extra.value("playlistTitle").toString(), "Local playlist");
        QCOMPARE(local.extra.value("playlistOccurrence").toInt(-1), 0);
        QVERIFY(!f.store.items("playlist:Local playlist").first().extra.contains("playlistId"));
        MediaItem list;
        list.kind = Kind::Playlist;
        list.id = "PLvideo";
        list.isPublic = true;
        list.title = "Public mix";
        f.view.setRoute("playlist", list);
        f.view.setPage(list.title, {}, {song});
        QCOMPARE(play().extra.value("playlistId").toString(), list.id);
        list.extra["authenticated"] = true;
        f.view.setRoute("account-playlist", list);
        f.view.setPage(list.title, {}, {song});
        QVERIFY(!play().extra.contains("playlistId"));
        auto historical = local;
        historical.extra["watchedAt"] = "2025-05-10T00:00:00Z";
        historical.extra["musicPlays"] = QJsonArray{1, 2};
        historical.extra["positionMs"] = 1000;
        f.store.save("history", historical);
        f.browser.open("history");
        const auto replay = play();
        QCOMPARE(replay.id, song.id);
        for (auto key : {"musicPlays", "positionMs", "playlistTitle", "playlistId", "playlistOccurrence", "watchedAt"})
            QVERIFY(!replay.extra.contains(key));
    }

    void localPlaylistCoverIsRenderedWithoutRequestingRemoteArtwork() {
        Fixture f;
        MediaItem local;
        local.kind = Kind::Playlist;
        local.id = "playlist:Test";
        local.title = "Test";
        QImage cover(96, 96, QImage::Format_RGB32);
        cover.fill(Qt::green);
        QBuffer encoded;
        QVERIFY(encoded.open(QIODevice::WriteOnly));
        QVERIFY(cover.save(&encoded, "JPEG"));
        local.extra["cover"] = QString::fromLatin1(encoded.data().toBase64());
        f.store.save("playlists", local);
        QSignalSpy requests(&f.app, &App::imageRequested);
        f.browser.open("playlists");
        QCoreApplication::processEvents();
        auto image = f.list->viewport()->grab().toImage();
        const auto rect = f.list->visualRect(f.model->index(0, 0));
        const auto center = (rect.topLeft() + QPoint(rect.width() / 2, rect.width() / 4)) * image.devicePixelRatio();
        QVERIFY(image.rect().contains(center));
        QVERIFY(image.pixelColor(center).green() > 245);
        QCOMPARE(requests.size(), 0);
    }

    void temporaryDiscoveryCopyIsReplacedByLivePageAndCancelsOnNavigation() {
        Fixture f;
        f.store.setInstances({{"first", "Fixture", QUrl("https://fixture.invalid"), {}}});
        f.store.setSetting("discoveryCache", true);
        QSignalSpy requests(&f.app, &App::queryRequested);
        QSignalSpy cancellations(&f.app, &App::cancelRequested);
        QSignalSpy images(&f.app, &App::imageRequested);
        int lookups = 0;
        WatchServices::forApp(f.app).lookup = [&](const MediaItem &, bool, bool) {
            ++lookups;
            return WatchData{};
        };
        f.browser.open("trending");
        QTRY_COMPARE(requests.size(), 2);
        QVERIFY(requests.first().last().value<Query>().options.value("cacheOnly").toBool());
        QVERIFY(!requests.last().last().value<Query>().options.contains("cacheOnly"));
        Result cached;
        cached.items = songs(1);
        auto &item = cached.items.first();
        item.kind = Kind::Video;
        item.id = "ABCDEFGHIJK";
        item.title = "Temporarily saved";
        item.isPublic = true;
        item.thumbnail = QUrl("https://fixture.invalid/unused.jpg");
        cached.extra["cachedAt"] = QDateTime::currentMSecsSinceEpoch();
        emit f.app.queryFinished(requests.first().first().toULongLong(), cached);
        QCOMPARE(f.model->rowCount(), 1);
        QCOMPARE(f.model->index(0, 0).data().toString(), "Temporarily saved");
        f.view.grab();
        QCOMPARE(lookups, 0);
        QCOMPARE(images.size(), 0);
        Result live;
        live.items = songs(3);
        emit f.app.queryFinished(requests.last().first().toULongLong(), live);
        QCOMPARE(f.model->rowCount(), 3);
        f.browser.reload();
        QTRY_COMPARE(requests.size(), 4);
        const auto preview = requests.at(2).first().toULongLong();
        emit f.app.queryFinished(requests.last().first().toULongLong(), live);
        emit f.app.queryFinished(preview, cached);
        QCOMPARE(f.model->rowCount(), 3);
        QVERIFY(!cancellations.isEmpty());
        QCOMPARE(cancellations.last().first().toULongLong(), preview);
        f.browser.reload();
        QTRY_COMPARE(requests.size(), 6);
        f.browser.open("favorites");
        emit f.app.queryFinished(requests.at(4).first().toULongLong(), cached);
        emit f.app.queryFinished(requests.last().first().toULongLong(), live);
        QCOMPARE(f.model->rowCount(), 0);
    }

    void resumePlaylistFindsAnItemBeyondTheFirstPageOnlyOnExplicitAction() {
        Fixture f;
        MediaItem playlist;
        playlist.kind = Kind::Playlist;
        playlist.id = "playlist:Recent";
        playlist.title = "Recent";
        auto items = songs(300);
        auto track = items.at(285);
        items[0] = track;
        items[1] = track;
        items[1].extra["sponsorSegmentsRemoved"] = true;
        items[2] = items[1];
        items[2].extra["sponsorEditId"] = "0546b25b-ab35-468b-99b5-970df90c1acf";
        track.extra["playlistId"] = recommendationPlaylistId(playlist);
        track.extra["playlistOccurrence"] = 1;
        f.store.save("playlists", playlist);
        f.store.replace(playlist.id, items);
        f.store.save("history", track);
        f.store.setProgress(track, 3000);
        f.browser.open(playlist.id);
        QVERIFY(f.app.queue().isEmpty());
        auto *options = f.button("Options");
        QVERIFY(options && options->menu());
        emit options->menu()->aboutToShow();
        auto *resume = f.action("Resume playlist");
        QVERIFY(resume && resume->isVisible());
        QVERIFY(f.model->rowCount() < items.size());
        resume->trigger();
        QTRY_COMPARE(f.app.queue().size(), items.size());
        QCOMPARE(f.app.currentIndex(), 285);
        QCOMPARE(f.app.queue().at(285).key(), track.key());
        QCOMPARE(f.app.queue().at(285).extra.value("playlistOccurrence").toInt(-1), 1);
        QCOMPARE(f.app.queue().first().extra.value("playlistOccurrence").toInt(-1), 0);
        QVERIFY(!f.app.queue().at(1).extra.contains("playlistOccurrence"));
        QCOMPARE(f.app.queue().at(2).extra.value("playlistOccurrence").toInt(-1), 0);
        f.store.setSetting("incognito", true);
        emit options->menu()->aboutToShow();
        QVERIFY(!resume->isVisible());
    }

    void resumePlaylistFindsTheSelectedOccurrenceAcrossPages() {
        Fixture f;
        MediaItem playlist;
        playlist.kind = Kind::Playlist;
        playlist.id = "PLfixture";
        playlist.title = "Reprises";
        playlist.isPublic = true;
        auto tracks = songs(3);
        for (auto &track : tracks) {
            track.id = "song123456" + track.id;
            track.isPublic = true;
            track.durationMs = 60000;
        }
        const Items firstPage{tracks[0], tracks[1]};
        const Items secondPage{tracks[0], tracks[2]};
        f.view.setRoute("playlist", playlist);
        f.view.setPage(playlist.title, {}, firstPage);
        f.view.appendItems(secondPage);
        QCOMPARE(f.model->rowCount(), 4);
        f.list->setCurrentIndex(f.model->index(2, 0));
        QTest::keyClick(f.list, Qt::Key_Return);
        QCOMPARE(f.app.queue().size(), 1);
        const auto selected = f.app.queue().first();
        QCOMPARE(selected.key(), tracks[0].key());
        QCOMPARE(selected.extra.value("playlistId").toString(), playlist.id);
        QCOMPARE(selected.extra.value("playlistOccurrence").toInt(-1), 1);
        f.store.save("history", selected);
        f.store.setProgress(selected, 12000);
        f.app.clearQueue();

        f.view.setPage(playlist.title, {}, firstPage);
        f.view.setHasMore(true);
        auto *options = f.button("Options");
        QVERIFY(options && options->menu());
        emit options->menu()->aboutToShow();
        auto *resume = f.action("Resume playlist");
        QVERIFY(resume && !resume->isVisible());
        f.view.appendItems(secondPage);
        emit options->menu()->aboutToShow();
        QVERIFY(resume->isVisible());
        QVERIFY(f.app.queue().isEmpty());
        resume->trigger();
        QCOMPARE(f.app.queue().size(), 4);
        QCOMPARE(f.app.currentIndex(), 2);
        QCOMPARE(f.app.state().positionMs, 12000);
        QCOMPARE(f.app.state().item.extra.value("playlistOccurrence").toInt(-1), 1);
        f.app.next();
        QCOMPARE(f.app.state().item.key(), tracks[2].key());
    }

    void resumePlaylistRejectsChangedTimeline_data() {
        QTest::addColumn<bool>("editedHistory");
        QTest::newRow("original-history-edited-playlist") << false;
        QTest::newRow("edited-history-original-playlist") << true;
    }

    void resumePlaylistRejectsChangedTimeline() {
        QFETCH(bool, editedHistory);
        Fixture f;
        MediaItem playlist;
        playlist.kind = Kind::Playlist;
        playlist.id = "playlist:Recent";
        playlist.title = "Recent";
        auto original = songs(1).first();
        original.id = "song1234567";
        original.isPublic = true;
        original.durationMs = 60000;
        auto edited = original;
        edited.url = QUrl::fromLocalFile(f.dir.filePath("edited.m4a"));
        edited.durationMs = 45000;
        edited.extra = {{"downloaded", true}, {"sponsorSegmentsRemoved", true},
                        {"sponsorEditId", "594a364b-e668-4176-ab5b-945cddcee69a"}};
        QCOMPARE(original.key(), edited.key());
        f.store.save("downloads", edited);
        f.store.save("playlists", playlist);
        f.store.replace(playlist.id, {original});
        const auto record = [&](MediaItem item, qint64 position) {
            item.extra["playlistId"] = recommendationPlaylistId(playlist);
            f.store.save("history", item);
            f.store.setProgress(item, position);
        };
        record(original, 12000);
        f.browser.open(playlist.id);
        auto *options = f.button("Options");
        QVERIFY(options && options->menu());
        emit options->menu()->aboutToShow();
        auto *resume = f.action("Resume playlist");
        QVERIFY(resume && resume->isVisible());

        if (editedHistory) {
            record(edited, 8000);
            QCOMPARE(f.store.progress(edited), 8000);
        } else {
            f.store.replace(playlist.id, {edited});
        }
        QCOMPARE(f.store.progress(original), 12000);
        QCOMPARE(f.model->rowCount(), 1);
        resume->trigger();
        QVERIFY(f.app.queue().isEmpty());
        emit options->menu()->aboutToShow();
        QVERIFY(!resume->isVisible());
    }

    void staleDeleteConfirmationCannotEraseAReplacementPlaylist() {
        Fixture f;
        const QString collection = "playlist:Test";
        f.store.replace(collection, songs(1));
        f.browser.open(collection);
        auto *erase = f.action("Delete playlist");
        QVERIFY(erase);
        QSignalSpy replaced(&f.browser, &Browser::playlistReplaced);
        QTimer::singleShot(0, &f.view, [&] {
            auto *box = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
            if (box) {
                f.store.clear(collection);
                f.store.replace(collection, songs(3));
                if (box->isVisible())
                    box->button(QMessageBox::Yes)->click();
            }
        });
        erase->trigger();
        QCOMPARE(f.store.count(collection), 3);
        QCOMPARE(f.store.count("deletedPlaylists"), 0);
        QVERIFY(replaced.isEmpty());
    }

    void localPlaylistDeletionIsRecoverableAndExposesRecoveryTools() {
        Fixture f;
        f.store.replace("playlist:Daybreak", songs(4));
        f.browser.open("playlist:Daybreak");
        auto *erase = f.action("Delete playlist");
        QVERIFY(erase);
        QSignalSpy replaced(&f.browser, &Browser::playlistReplaced);
        QTimer::singleShot(0, &f.view, [] {
            auto *box = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
            if (box)
                box->button(QMessageBox::Yes)->click();
        });
        erase->trigger();
        QCOMPARE(replaced.size(), 1);
        QCOMPARE(f.store.count("playlist:Daybreak"), 0);
        QCOMPARE(f.store.count("deletedPlaylists"), 1);
        f.browser.open("playlists");
        QSignalSpy tools(&f.app, &App::windowRequested);
        for (const auto label : {"Recently deleted…", "Smart playlists…"}) {
            auto *action = f.action(label);
            QVERIFY(action);
            action->trigger();
        }
        QCOMPARE(tools.size(), 2);
        QCOMPARE(tools.at(0).first().toString(), "deleted-playlists");
        QCOMPARE(tools.at(1).first().toString(), "smart-playlists");
    }

    void channelLinksKeepTheSelectedCreatorAndInstance() {
        Fixture f;
        QSignalSpy opened(&f.browser, &Browser::openRequested);
        QSignalSpy playback(&f.app, &App::resolveRequested);
        MediaItem upload;
        upload.kind = Kind::Video;
        upload.id = "abcdefghijk";
        upload.instanceId = "first";
        upload.author = "Uploader";
        upload.authorId = "UCfixture";
        upload.extra = {{"authenticated", true}, {"continuation", "only-for-this-page"}};
        emit f.view.actionRequested("channel", upload);
        QCOMPARE(opened.size(), 1);
        QCOMPARE(opened.first().first().toString(), "channel");
        const auto owner = opened.takeFirst().last().value<MediaItem>();
        QCOMPARE(owner.kind, Kind::Channel);
        QCOMPARE(owner.id, upload.authorId);
        QCOMPARE(owner.instanceId, upload.instanceId);
        QCOMPARE(owner.extra, QJsonObject({{"authenticated", true}}));
        QVERIFY(!owner.isPublic);

        emit f.app.accountSessionChanged(upload.instanceId, false);
        MediaItem comment;
        comment.kind = Kind::Comment;
        comment.id = "comment-id";
        comment.instanceId = "second";
        comment.authorId = upload.authorId;
        comment.title = "Commenter";
        comment.extra = {{"replies", "only-for-this-thread"}};
        emit f.view.activated(comment);
        QCOMPARE(opened.size(), 1);
        QCOMPARE(opened.first().first().toString(), "channel");
        const auto author = opened.takeFirst().last().value<MediaItem>();
        QCOMPARE(author.id, comment.authorId);
        QCOMPARE(author.title, comment.title);
        QCOMPARE(author.instanceId, comment.instanceId);
        QVERIFY(author.extra.isEmpty());
        comment.authorId = "  ";
        emit f.view.actionRequested("channel", comment);
        QVERIFY(opened.isEmpty());
        QVERIFY(playback.isEmpty());
    }

    void musicBylinesKeepArtistAndPrivacy_data() {
        QTest::addColumn<Kind>("kind");
        QTest::addColumn<bool>("music");
        QTest::addColumn<Kind>("expected");
        QTest::newRow("song") << Kind::Song << false << Kind::Artist;
        QTest::newRow("album") << Kind::Album << false << Kind::Artist;
        QTest::newRow("music playlist") << Kind::Playlist << true << Kind::Artist;
        QTest::newRow("video playlist") << Kind::Playlist << false << Kind::Channel;
    }

    void musicBylinesKeepArtistAndPrivacy() {
        QFETCH(Kind, kind);
        QFETCH(bool, music);
        QFETCH(Kind, expected);
        Fixture f;
        MediaItem source;
        source.kind = kind;
        source.id = "abcdefghijk";
        source.author = "Creator";
        source.authorId = "UCabcdefghijklmnopqrstuv";
        source.instanceId = "original";
        source.extra = {{"music", music}, {"authenticated", true}, {"isListed", false}, {"indexId", "private"}};
        QSignalSpy opened(&f.browser, &Browser::openRequested);
        emit f.view.actionRequested("channel", source);
        QCOMPARE(opened.size(), 1);
        QCOMPARE(opened.first().first().toString(), "channel");
        const auto creator = opened.first().last().value<MediaItem>();
        QCOMPARE(creator.kind, expected);
        QCOMPARE(creator.id, source.authorId);
        QCOMPARE(creator.title, source.author);
        QCOMPARE(creator.instanceId, source.instanceId);
        QVERIFY(!creator.isPublic);
        QCOMPARE(creator.extra, QJsonObject({{"authenticated", true}, {"isListed", false}}));
    }

    void channelActionAcceptsAlreadyResolvedCreators() {
        Fixture f;
        QSignalSpy opened(&f.browser, &Browser::openRequested);
        for (const auto kind : {Kind::Channel, Kind::Artist}) {
            MediaItem creator;
            creator.kind = kind;
            creator.id = "UCfixture";
            creator.title = "Artist";
            creator.instanceId = "original";
            creator.extra["isListed"] = false;
            emit f.view.actionRequested("channel", creator);
            QCOMPARE(opened.size(), 1);
            QCOMPARE(opened.first().first().toString(), "channel");
            QCOMPARE(opened.takeFirst().last().value<MediaItem>().toJson(), creator.toJson());
        }
    }

    void derivedPrivateRowsStayLocal_data() {
        QTest::addColumn<QJsonObject>("origin");
        QTest::addColumn<bool>("portable");
        QTest::newRow("listed") << QJsonObject{} << true;
        QTest::newRow("account") << QJsonObject{{"authenticated", true}} << false;
        QTest::newRow("unlisted") << QJsonObject{{"isListed", false}} << false;
    }

    void derivedPrivateRowsStayLocal() {
        QFETCH(QJsonObject, origin);
        QFETCH(bool, portable);
        Fixture f;
        auto video = songs(1).first();
        video.kind = Kind::Video;
        video.id = "abcdefghijk";
        video.authorId = "UCfixture";
        video.extra = origin;
        video.isPublic = portable;
        f.view.setRoute("history");
        f.view.setPage("History", {}, {video});
        QTest::keyClick(f.list, Qt::Key_Menu);
        auto *menu = qobject_cast<QMenu *>(QApplication::activePopupWidget());
        QVERIFY(menu);
        for (auto *action : menu->actions())
            if (action->text() == "Mark as watched")
                action->trigger();
        menu->close();
        f.browser.action("block-channel", video);
        const auto exported = f.store.exportProfile().value("collections").toObject();
        for (const QString bucket : {"watchState", "blockedChannels"}) {
            QCOMPARE(f.store.count(bucket), 1);
            QCOMPARE(exported.value(bucket).toArray().size(), portable ? 1 : 0);
        }
        QSignalSpy opened(&f.browser, &Browser::openRequested);
        f.browser.action("channel", video);
        QCOMPARE(opened.size(), 1);
        const auto channel = opened.first().last().value<MediaItem>();
        QCOMPARE(channel.extra, origin);
        QCOMPARE(channel.isPublic, portable);
        QCOMPARE(channel.id, video.authorId);
        auto song = video;
        song.kind = Kind::Song;
        QSignalSpy ratings(&f.app, &App::musicRatingRequested);
        f.browser.action("rate-recording", song);
        f.browser.action("music-ignore", song);
        QCOMPARE(ratings.size(), 1);
        QCOMPARE(ratings.first().first().value<MediaItem>().extra, origin);
        QCOMPARE(f.store.count("ignoredMusic"), 1);
        const auto ignored = f.store.exportProfile().value("collections").toObject().value("ignoredMusic").toArray();
        QCOMPARE(ignored.size(), portable ? 1 : 0);
    }

    void disablingVideoAutoplayKeepsMusicAndLocalPlaybackImmediate() {
        Fixture f;
        f.store.setSetting("autoplayVideoOnLoad", false);
        QSignalSpy opened(&f.browser, &Browser::openRequested);
        QSignalSpy resolves(&f.app, &App::resolveRequested);
        MediaItem video;
        video.id = "testvideo01";
        video.instanceId = "fixture";
        emit f.view.activated(video);
        QCOMPARE(opened.size(), 1);
        QCOMPARE(opened.first().first().toString(), "details");
        QCOMPARE(opened.first().last().value<MediaItem>().id, video.id);
        QVERIFY(f.app.queue().isEmpty());
        const auto song = songs(1).first();
        emit f.view.activated(song);
        QTRY_COMPARE(resolves.size(), 1);
        QCOMPARE(resolves.first().at(1).value<MediaItem>().key(), song.key());
        QVERIFY(resolves.first().at(2).toBool());
        QSignalSpy plays(&f.app, &App::playRequested);
        QFile file(f.dir.filePath("local.mp4"));
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.close();
        MediaItem local;
        local.kind = Kind::LocalVideo;
        local.url = QUrl::fromLocalFile(file.fileName());
        emit f.view.activated(local);
        QTRY_COMPARE(plays.size(), 1);
        QCOMPARE(plays.first().first().value<Source>().url, local.url);
        QCOMPARE(resolves.size(), 1);
        QCOMPARE(opened.size(), 1);
    }

    void upcomingVideoDoesNotReplaceCurrentQueue() {
        Fixture f;
        f.app.playQueue(songs(2));
        MediaItem upcoming;
        upcoming.id = "testvideo01";
        upcoming.extra["isUpcoming"] = true;
        QSignalSpy opened(&f.browser, &Browser::openRequested);
        emit f.view.activated(upcoming);
        QCOMPARE(opened.size(), 1);
        QCOMPARE(opened.first().first().toString(), "details");
        QCOMPARE(f.app.queue().size(), 2);
        QCOMPARE(f.app.state().item.kind, Kind::Song);
    }

    void restrictedVideoAutoplayRequiresItsOriginalInstance() {
        Fixture f;
        f.store.setInstances({{"other", "Other", QUrl("https://fixture.invalid"), {}}});
        QSignalSpy opened(&f.browser, &Browser::openRequested);
        QSignalSpy resolves(&f.app, &App::resolveRequested);
        MediaItem item;
        item.id = "testvideo01";
        item.extra["authenticated"] = true;
        emit f.view.activated(item);
        QCOMPARE(opened.size(), 1);
        QCOMPARE(opened.first().first().toString(), "details");
        QCoreApplication::processEvents();
        QVERIFY(resolves.isEmpty() && f.app.queue().isEmpty());
        item.instanceId = "original";
        emit f.view.activated(item);
        QTRY_COMPARE(resolves.size(), 1);
        const auto request = resolves.first().at(1).value<MediaItem>();
        QCOMPARE(request.instanceId, item.instanceId);
        QVERIFY(request.extra.value("authenticated").toBool());
        QCOMPARE(opened.size(), 1);
    }

    void restrictedItemsCannotDefaultToAnotherInstance() {
        Fixture f;
        f.store.setInstances({{"first", "Fixture", QUrl("https://fixture.invalid"), {}}});
        QSignalSpy requests(&f.app, &App::queryRequested);
        QSignalSpy opened(&f.browser, &Browser::openRequested);
        const QList<QJsonObject> restrictions{
            {{"authenticated", true}}, {{"authenticated", "true"}}, {{"authenticated", 1}},
            {{"isListed", false}}, {{"isListed", "false"}}, {{"isListed", QJsonValue::Null}},
            {{"private", true}}, {{"isUnlisted", true}}
        };
        for (const auto &origin : restrictions) {
            MediaItem item;
            item.kind = Kind::Playlist;
            item.id = "PLfixture";
            item.extra = origin;
            item.isPublic = true;
            f.browser.open("playlist", item);
            f.browser.reload();
            QCoreApplication::processEvents();
            QVERIFY(requests.isEmpty());
            item.kind = Kind::Song;
            item.id = "abcdefghijk";
            f.browser.action("mix", item);
            f.browser.action("radio", item);
            QVERIFY(opened.isEmpty());
        }
    }

    void playlistDetailsCannotPromotePinnedOrRestrictedNotifications() {
        Fixture f;
        f.store.setInstances({{"first", "Fixture", QUrl("https://fixture.invalid"), {}}});
        QSignalSpy requests(&f.app, &App::queryRequested);
        MediaItem playlist;
        playlist.kind = Kind::Playlist;
        playlist.id = "PLfixture";
        playlist.instanceId = "first";
        playlist.title = "Mix";
        const auto check = [&](bool initiallyPublic, bool listed, bool expectAlert) {
            requests.clear();
            playlist.isPublic = initiallyPublic;
            f.browser.open("playlist", playlist);
            QTRY_COMPARE(requests.size(), 1);
            auto detail = playlist;
            detail.isPublic = true;
            detail.extra["isListed"] = listed;
            Result result;
            result.items = songs(1);
            result.instanceId = playlist.instanceId;
            result.extra["playlist"] = detail.toJson();
            emit f.app.queryFinished(requests.first().first().toULongLong(), result);
            auto *options = f.button("Options");
            QVERIFY(options && options->menu());
            emit options->menu()->aboutToShow();
            QCOMPARE(f.action("Notify about new videos") != nullptr, expectAlert);
        };
        check(true, true, true);
        check(false, true, false);
        check(true, false, false);
    }

    void playlistVisibilityChangeRetiresPreviouslyPublicPages() {
        Fixture f;
        f.store.setInstances({{"first", "Fixture", QUrl("https://fixture.invalid"), {}}});
        QSignalSpy requests(&f.app, &App::queryRequested);
        MediaItem playlist;
        playlist.kind = Kind::Playlist;
        playlist.id = "PLfixture";
        playlist.instanceId = "first";
        playlist.isPublic = true;
        f.browser.open("playlist", playlist);
        QTRY_COMPARE(requests.size(), 1);
        Result page;
        page.instanceId = "first";
        page.items = songs(1);
        page.items.first().isPublic = true;
        page.continuation = "next";
        page.extra["playlist"] = playlist.toJson();
        emit f.app.queryFinished(requests.first().first().toULongLong(), page);
        QCOMPARE(f.model->rowCount(), 1);
        auto *more = f.button("Load more");
        QVERIFY(more);
        more->click();
        QTRY_COMPARE(requests.size(), 2);
        playlist.extra["isListed"] = false;
        page.extra["playlist"] = playlist.toJson();
        emit f.app.queryFinished(requests.last().first().toULongLong(), page);
        QCoreApplication::processEvents();
        QCOMPARE(f.model->rowCount(), 0);
        QCOMPARE(requests.size(), 2);
        QVERIFY(!f.button("Play all"));
        auto *retry = f.button("Try again");
        QVERIFY(retry);
        retry->click();
        QTRY_COMPARE(requests.size(), 3);
        const auto query = requests.last().last().value<Query>();
        QCOMPARE(query.instanceId, "first");
        QVERIFY(query.continuation.isEmpty());
        emit f.app.queryFinished(requests.last().first().toULongLong(), page);
        QCOMPARE(f.model->rowCount(), 1);
        QSignalSpy plays(&f.view, &Catalog::playAllRequested);
        auto *play = f.button("Play all");
        QVERIFY(play);
        play->click();
        QCOMPARE(plays.size(), 1);
        const auto rows = plays.first().first().value<Items>();
        QCOMPARE(rows.size(), 1);
        QVERIFY(!rows.first().isPublic);
        QVERIFY(!rows.first().extra.value("isListed").toBool(true));
    }

    void pinnedPlaylistsRejectForeignResultsWithoutChangingTheirCursor() {
        Fixture f;
        f.store.setInstances({{"first", "Fixture", QUrl("https://fixture.invalid"), {}}});
        QSignalSpy requests(&f.app, &App::queryRequested);
        MediaItem listing;
        listing.kind = Kind::Playlist;
        listing.id = "PLfixture";
        listing.instanceId = "first";
        listing.extra["isListed"] = false;
        f.browser.open("playlist", listing);
        QTRY_COMPARE(requests.size(), 1);
        Result page;
        page.items = songs(1);
        page.continuation = "second";
        emit f.app.queryFinished(requests.first().first().toULongLong(), page);
        QCOMPARE(f.model->rowCount(), 1);
        page.continuation = "untrusted";
        for (int i = 0; i < 3; ++i) {
            auto *button = f.button(i ? "Try again" : "Load more");
            QVERIFY(button);
            button->click();
            QTRY_COMPARE(requests.size(), i + 2);
            const auto query = requests.last().last().value<Query>();
            QCOMPARE(query.instanceId, "first");
            QCOMPARE(query.continuation, "second");
            auto result = page;
            if (i == 0)
                result.instanceId = "other";
            else if (i == 1)
                result.items.first().instanceId = "other";
            else {
                listing.instanceId = "other";
                result.extra["playlist"] = listing.toJson();
            }
            emit f.app.queryFinished(requests.last().first().toULongLong(), result);
            QCOMPARE(f.model->rowCount(), 1);
        }
    }

    void unlistedPlaylistPrivacySurvivesMetadataAndPagination() {
        Fixture f;
        f.store.setInstances({{"first", "Fixture", QUrl("https://fixture.invalid"), {}}});
        QSignalSpy requests(&f.app, &App::queryRequested);
        MediaItem listing;
        listing.kind = Kind::Playlist;
        listing.id = "PLfixture";
        listing.title = "Unlisted";
        listing.instanceId = "first";
        listing.extra["isListed"] = false;
        f.browser.open("playlist", listing);
        QTRY_COMPARE(requests.size(), 1);
        listing.isPublic = true;
        listing.extra = {};
        Result result;
        result.extra["playlist"] = listing.toJson();
        result.items = songs(1);
        result.items.first().isPublic = true;
        result.continuation = "more";
        emit f.app.queryFinished(requests.last().first().toULongLong(), result);
        QVERIFY(f.button("Load more"));
        f.button("Load more")->click();
        QTRY_COMPARE(requests.size(), 2);
        result.items.first().id = "second";
        result.continuation.clear();
        emit f.app.queryFinished(requests.last().first().toULongLong(), result);
        QSignalSpy plays(&f.view, &Catalog::playAllRequested);
        QVERIFY(f.button("Play all"));
        f.button("Play all")->click();
        QCOMPARE(plays.size(), 1);
        const auto played = plays.first().first().value<Items>();
        QCOMPARE(played.size(), 2);
        for (const auto &item : played) {
            QVERIFY(!item.isPublic);
            QVERIFY(!item.extra.value("isListed").toBool(true));
            QCOMPARE(item.instanceId, "first");
            QVERIFY(!item.extra.contains("playlistId"));
            f.browser.action("favorite", item);
        }
        QCOMPARE(f.store.count("favorites"), 2);
        QVERIFY(!f.store.exportProfile().value("collections").toObject().contains("favorites"));
    }

    void channelPlaylistUsesOriginalInstanceWithoutAccountEndpoint() {
        Fixture f;
        f.store.setInstances({{"first", "Fixture", QUrl("https://first.invalid"), {}},
                              {"second", "Other", QUrl("https://second.invalid"), {}}});
        QSignalSpy requests(&f.app, &App::queryRequested);
        MediaItem list;
        list.kind = Kind::Playlist;
        list.id = "PLfixture";
        list.instanceId = "second";
        list.extra = {{"authenticated", true}, {"fromChannel", true}};
        f.browser.open("playlist", list);
        QTRY_COMPARE(requests.size(), 1);
        const auto query = requests.first().last().value<Query>();
        QCOMPARE(query.type, QueryType::Playlist);
        QCOMPARE(query.instanceId, list.instanceId);
        QVERIFY(!query.options.contains("authenticated"));
        Result result;
        result.instanceId = list.instanceId;
        result.items = songs(1);
        result.items.first().isPublic = true;
        emit f.app.queryFinished(requests.first().first().toULongLong(), result);
        QSignalSpy plays(&f.view, &Catalog::playAllRequested);
        QVERIFY(f.button("Play all"));
        f.button("Play all")->click();
        QCOMPARE(plays.size(), 1);
        const auto items = plays.first().first().value<Items>();
        QCOMPARE(items.size(), 1);
        QCOMPARE(items.first().instanceId, list.instanceId);
        QVERIFY(!items.first().isPublic && items.first().extra.value("authenticated").toBool());
        emit f.app.accountSessionChanged(list.instanceId, false);
        QCOMPARE(f.model->rowCount(), 0);
    }

    void switchingAccountsCannotRetryThePreviousPrivatePlaylist() {
        Fixture f;
        f.store.setInstances({{"first", "Fixture", QUrl("https://fixture.invalid"), {}}});
        QSignalSpy requests(&f.app, &App::queryRequested);
        MediaItem list;
        list.kind = Kind::Playlist;
        list.id = "IVPprivate";
        list.title = "Private";
        list.instanceId = "first";
        list.extra["authenticated"] = true;
        f.browser.open("playlist", list);
        QTRY_COMPARE(requests.size(), 1);
        QVERIFY(requests.first().last().value<Query>().options.value("authenticated").toBool());
        const auto pending = requests.takeFirst().first().toULongLong();
        emit f.app.accountSessionChanged("first", false);
        emit f.app.accountSessionChanged("first", true);
        f.browser.reload();
        QCoreApplication::processEvents();
        QVERIFY(requests.isEmpty());
        Result stale;
        stale.items = songs(3);
        emit f.app.queryFinished(pending, stale);
        QCOMPARE(f.model->rowCount(), 0);
    }
};

QTEST_MAIN(CollectionsTest)
#include "CollectionsTest.moc"
