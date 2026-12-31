#include "Catalog.h"
#include "Theme.h"
#include "core/app.h"
#include "core/community.h"
#include "core/instance_presets.h"

#include <QJsonDocument>
#include <QLayout>
#include <QLineEdit>
#include <QListView>
#include <QMenu>
#include <QPushButton>
#include <QScrollBar>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>

using namespace videre;

namespace {

MediaItem entry(int index, Kind kind = Kind::Video) {
    MediaItem item;
    item.kind = kind;
    item.id = QString::number(index);
    item.title = "Example " + item.id;
    item.author = "Creator " + item.id;
    item.durationMs = index * 1000;
    return item;
}

QPushButton *button(QWidget &catalog, const QString &text) {
    for (auto *candidate : catalog.findChildren<QPushButton *>())
        if (candidate->text() == text && candidate->isVisible())
            return candidate;
    return nullptr;
}

}

class CatalogTest : public QObject {
    Q_OBJECT
private slots:
    void initTestCase() { applyTheme("dark"); }

    void gridRespondsToResizeAndOnlyRequestsVisibleImages() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        QSignalSpy images(&app, &App::imageRequested);
        QSignalSpy cancelled(&app, &App::cancelRequested);
        Items entries;
        for (int i = 0; i < 5000; ++i) {
            auto item = entry(i);
            item.thumbnail = QUrl("https://fixture.invalid/" + item.id);
            entries.append(item);
        }
        catalog.resize(490, 316);
        catalog.setRoute("music");
        catalog.setPage("Music", "Generated collection", entries, true);
        catalog.show();
        auto *results = catalog.findChild<QListView *>();
        QVERIFY(results);
        QCOMPARE(results->model()->rowCount(), 5000);
        QTRY_VERIFY(!images.isEmpty());
        QVERIFY(images.size() < 20);
        const auto firstRequest = images.first().first().toULongLong();
        const auto first = results->model()->index(0, 0);
        const auto second = results->model()->index(1, 0);
        QTRY_VERIFY(results->visualRect(first).width() <= results->viewport()->width());
        QCOMPARE(catalog.width(), 490);
        catalog.resize(1480, 860);
        QTRY_VERIFY(results->visualRect(second).x() > results->visualRect(first).x());
        auto *list = button(catalog, "List");
        QVERIFY(list);
        list->click();
        QTRY_VERIFY(results->visualRect(second).y() > results->visualRect(first).y());
        catalog.resize(420, 290);
        QTRY_VERIFY(results->visualRect(first).width() <= results->viewport()->width());
        QCOMPARE(results->horizontalScrollBar()->maximum(), 0);
        QCOMPARE(catalog.width(), 420);
        catalog.setPage("History", {}, {entry(3)});
        QTRY_VERIFY(!cancelled.isEmpty());
        const auto before = catalog.grab().toImage();
        QImage stale(48, 48, QImage::Format_RGB32);
        stale.fill(Qt::red);
        emit app.imageReady(firstRequest, stale);
        QCOMPARE(catalog.grab().toImage(), before);
    }

    void compactMusicGridFillsBothColumnsWithScrollbar() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        Items songs;
        for (int i = 0; i < 40; ++i)
            songs.append(entry(i, Kind::Song));
        catalog.setRoute("music");
        catalog.setPage("Music", {}, songs, true);
        auto *results = catalog.findChild<QListView *>();
        catalog.resize(640 - 64, 480 - 62);
        catalog.show();
        QTRY_VERIFY(results->verticalScrollBar()->isVisible());
        for (const int width : {576, 575, 577, 576}) {
            catalog.resize(width, 418);
            QCoreApplication::processEvents();
            const auto first = results->visualRect(results->model()->index(0, 0));
            const auto second = results->visualRect(results->model()->index(1, 0));
            QCOMPARE(second.top(), first.top());
            QVERIFY(second.left() > first.right());
            QVERIFY(second.right() < results->viewport()->width());
            QCOMPARE(results->horizontalScrollBar()->maximum(), 0);
        }
    }

    void fullViewportDoesNotKeepRequestingTheSameCovers() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        QSignalSpy images(&app, &App::imageRequested);
        Items items;
        for (int i = 0; i < 500; ++i) {
            auto song = entry(i, Kind::Song);
            song.thumbnail = QUrl("https://fixture.invalid/" + song.id);
            items.append(song);
        }
        catalog.resize(3840, 2160);
        catalog.setRoute("music");
        catalog.setPage("Music", {}, items, true);
        catalog.show();
        auto *view = catalog.findChild<QListView *>();
        QTRY_VERIFY(!images.isEmpty());
        QSet<QString> loaded;
        while (!images.isEmpty()) {
            const auto request = images.takeFirst();
            const auto song = request.at(1).value<MediaItem>();
            QVERIFY(!loaded.contains(song.id));
            loaded.insert(song.id);
            QImage cover(request.at(2).toSize(), QImage::Format_RGB32);
            cover.fill(Qt::darkGreen);
            emit app.imageReady(request.first().toULongLong(), cover);
            if (images.isEmpty())
                QCoreApplication::processEvents();
        }
        QVERIFY(loaded.size() > 8);
        QVERIFY(loaded.size() < items.size());
        view->viewport()->repaint();
        QCoreApplication::processEvents();
        QVERIFY(images.isEmpty());
    }

    void hiddenCatalogCancelsWorkAndResumesOnlyMissingArtwork() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        QSignalSpy images(&app, &App::imageRequested);
        QSignalSpy cancelled(&app, &App::cancelRequested);
        auto first = entry(1);
        auto second = entry(2);
        first.thumbnail = QUrl("https://fixture.invalid/first");
        second.thumbnail = QUrl("https://fixture.invalid/second");
        catalog.resize(790, 500);
        catalog.setRoute("search");
        catalog.setPage("Search", "Example", {first, second});
        catalog.show();
        QTRY_COMPARE(images.size(), 2);
        QImage cover(80, 45, QImage::Format_RGB32);
        cover.fill(Qt::blue);
        emit app.imageReady(images.first().first().toULongLong(), cover);
        const auto missing = images.last();
        catalog.hide();
        QCOMPARE(cancelled.size(), 1);
        QCOMPARE(cancelled.first().first(), missing.first());
        emit app.imageReady(missing.first().toULongLong(), cover);
        QCoreApplication::processEvents();
        QCOMPARE(images.size(), 2);
        catalog.show();
        QTRY_COMPARE(images.size(), 3);
        QCOMPARE(images.last().at(1).value<MediaItem>().id, missing.at(1).value<MediaItem>().id);
        QVERIFY(images.last().first() != missing.first());
    }

    void disablingThumbnailsPreventsImageRequests() {
        QTemporaryDir root;
        Store store(root.path());
        store.setSetting("showThumbnails", false);
        App app(store);
        Catalog catalog(app);
        QSignalSpy images(&app, &App::imageRequested);
        QSignalSpy cancelled(&app, &App::cancelRequested);
        auto video = entry(0);
        video.title = "<img src='https://fixture.invalid/never'>";
        video.thumbnail = QUrl("https://fixture.invalid/thumbnail");
        catalog.setPage("Home", {}, {video});
        catalog.show();
        auto *results = catalog.findChild<QListView *>();
        QVERIFY(results);
        const auto item = results->model()->index(0, 0);
        QVERIFY(!item.data(Qt::ToolTipRole).toString().contains("<img"));
        catalog.grab();
        QCoreApplication::processEvents();
        QVERIFY(images.isEmpty());
        QVERIFY(!button(catalog, "List"));
        store.setSetting("showThumbnails", true);
        QTRY_COMPARE(images.size(), 1);
        store.setSetting("showThumbnails", false);
        QTRY_COMPARE(cancelled.size(), 1);
        catalog.grab();
        QCoreApplication::processEvents();
        QCOMPARE(images.size(), 1);
    }

    void keyboardMouseAndPlaylistActions() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        QSignalSpy activated(&catalog, &Catalog::activated);
        QSignalSpy commands(&catalog, &Catalog::actionRequested);
        catalog.resize(760, 480);
        catalog.setRoute("playlist:Fixtures");
        catalog.setPage("Fixtures", {}, {entry(1), entry(2), entry(3)});
        catalog.show();
        auto *results = catalog.findChild<QListView *>();
        catalog.focusResults();
        QTRY_VERIFY(results->hasFocus());
        QTest::keyClick(results, Qt::Key_F, Qt::ControlModifier);
        auto *filter = catalog.findChild<QLineEdit *>();
        QTRY_VERIFY(filter->hasFocus());
        QTest::keyClick(filter, Qt::Key_Return);
        QTRY_VERIFY(results->hasFocus());
        QTest::keyClick(results, Qt::Key_Down);
        QTest::keyClick(results, Qt::Key_Return);
        QCOMPARE(activated.size(), 1);
        QCOMPARE(activated.first().first().value<MediaItem>().id, "2");
        QTest::keyClick(results, Qt::Key_Menu);
        auto *menu = qobject_cast<QMenu *>(QApplication::activePopupWidget());
        QVERIFY(menu);
        QAction *move = nullptr;
        for (auto *action : menu->actions())
            if (action->text() == "Move up")
                move = action;
        QVERIFY(move && move->text() == "Move up");
        move->trigger();
        menu->close();
        QCOMPARE(commands.size(), 1);
        QCOMPARE(commands.first().first().toString(), "move-up");
        QCOMPARE(commands.first().last().value<MediaItem>().id, "2");
        QTest::mouseClick(results->viewport(), Qt::LeftButton, Qt::NoModifier,
                          results->visualRect(results->model()->index(0, 0)).center());
        QCOMPARE(activated.size(), 2);
        QCOMPARE(activated.last().first().value<MediaItem>().id, "1");
    }

    void longToolbarLabelsWrapAboveTheActions() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        catalog.setRoute("home");
        catalog.setPage("Home", {}, {entry(1)});
        catalog.resize(1200, 480);
        catalog.show();
        auto *filter = catalog.findChild<QLineEdit *>();
        auto *play = button(catalog, "Play all");
        auto *shuffle = button(catalog, "Shuffle");
        auto *sort = button(catalog, "Sort");
        auto *mode = button(catalog, "List");
        QVERIFY(filter && play && shuffle && sort && mode);
        play->setText("Alle Titel dieser Wiedergabeliste abspielen");
        shuffle->setText("Zufällige Wiedergabereihenfolge");
        sort->setText("Sortieren");
        mode->setText("Listenansicht");
        const auto *tools = filter->parentWidget();
        const auto margins = catalog.layout()->contentsMargins();
        int actions = margins.left() + margins.right() + 3 * tools->layout()->spacing();
        for (const auto *action : {play, shuffle, sort, mode})
            actions += action->sizeHint().width();
        catalog.resize(actions + filter->minimumWidth() / 2, 480);
        QTRY_VERIFY(filter->geometry().bottom() < play->geometry().top());
        for (const auto *action : {play, shuffle, sort, mode}) {
            QVERIFY(action->isVisible());
            QVERIFY(tools->rect().contains(action->geometry()));
            QVERIFY(action->width() >= action->sizeHint().width());
        }
        catalog.resize(actions + filter->sizeHint().width() + tools->layout()->spacing(), 480);
        QTRY_VERIFY(filter->geometry().right() < play->geometry().left());
    }

    void rightToLeftMenuAndArtworkStayOnOppositeSides() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        catalog.setLayoutDirection(Qt::RightToLeft);
        catalog.resize(760, 480);
        catalog.setRoute("history");
        auto first = entry(1);
        first.title = QStringLiteral("موسيقى");
        first.thumbnail = QUrl("https://fixture.invalid/cover");
        QSignalSpy requests(&app, &App::imageRequested);
        QSignalSpy opened(&catalog, &Catalog::activated);
        catalog.setPage("History", {}, {first, entry(2)});
        catalog.show();
        auto *view = catalog.findChild<QListView *>();
        QVERIFY(view);
        QTRY_COMPARE(requests.size(), 1);
        QImage cover(160, 90, QImage::Format_RGB32);
        cover.fill(Qt::green);
        emit app.imageReady(requests.first().first().toULongLong(), cover);
        const auto row = view->visualRect(view->model()->index(0, 0));
        const QPoint artwork(row.right() - 28, row.center().y());
        const QPoint overflow(row.left() + 20, row.center().y());
        const auto image = view->viewport()->grab().toImage();
        const auto pixel = image.pixelColor(artwork * image.devicePixelRatio());
        QCOMPARE(pixel.hue(), QColor(Qt::green).hue());
        QTest::mouseClick(view->viewport(), Qt::LeftButton, Qt::NoModifier, overflow);
        QVERIFY(opened.isEmpty());
        auto *menu = qobject_cast<QMenu *>(QApplication::activePopupWidget());
        QVERIFY(menu);
        menu->close();
        QTest::mouseClick(view->viewport(), Qt::LeftButton, Qt::NoModifier, artwork);
        QCOMPARE(opened.size(), 1);
        QCOMPARE(opened.first().first().value<MediaItem>().id, first.id);
        QTest::keyClick(view, Qt::Key_Menu);
        menu = qobject_cast<QMenu *>(QApplication::activePopupWidget());
        QVERIFY(menu);
        menu->close();
    }

    void multiSelectKeepsDisplayOrderAndSkipsNonplayableRows() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        catalog.resize(760, 530);
        catalog.setRoute("later");
        catalog.setPage("Saved", {}, {entry(3), entry(1, Kind::Artist), entry(2, Kind::Song)});
        catalog.show();
        auto *view = catalog.findChild<QListView *>();
        catalog.focusResults();
        QTRY_VERIFY(view->hasFocus());
        QSignalSpy opened(&catalog, &Catalog::activated);
        QSignalSpy played(&catalog, &Catalog::playAllRequested);
        auto click = [view](int row, Qt::KeyboardModifiers modifiers) {
            QTest::mouseClick(view->viewport(), Qt::LeftButton, modifiers,
                              view->visualRect(view->model()->index(row, 0)).center());
        };
        QTest::keyClick(view, Qt::Key_A, Qt::ControlModifier);
        QCOMPARE(view->selectionModel()->selectedRows().size(), 3);
        click(1, Qt::ControlModifier);
        QCOMPARE(view->selectionModel()->selectedRows().size(), 2);
        click(2, Qt::ShiftModifier);
        QVERIFY(opened.isEmpty());
        QTest::keyClick(view, Qt::Key_A, Qt::ControlModifier);
        QTest::keyClick(view, Qt::Key_F10, Qt::ShiftModifier);
        auto *menu = qobject_cast<QMenu *>(QApplication::activePopupWidget());
        QVERIFY(menu);
        QCOMPARE(menu->actions().first()->text(), "Play selection (2)");
        menu->actions().first()->trigger();
        menu->close();
        QCOMPARE(played.size(), 1);
        const auto batch = played.first().first().value<Items>();
        QCOMPARE(batch.size(), 2);
        QCOMPARE(batch.first().id, "3");
        QCOMPARE(batch.last().id, "2");
    }

    void filteringPlayAllAndPaginationKeepOriginalIdentity() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        catalog.resize(925, 550);
        catalog.setRoute("search");
        catalog.setPage("Results", "Example", {entry(1), entry(2, Kind::Channel), entry(21, Kind::Song)});
        catalog.show();
        auto *results = catalog.findChild<QListView *>();
        auto *filter = catalog.findChild<QLineEdit *>();
        filter->setText("example 2");
        QCOMPARE(results->model()->rowCount(), 2);
        QSignalSpy play(&catalog, &Catalog::playAllRequested);
        auto *shuffle = button(catalog, "Shuffle");
        QVERIFY(shuffle);
        shuffle->click();
        QCOMPARE(play.size(), 1);
        const auto batch = play.first().first().value<Items>();
        QCOMPARE(batch.size(), 1);
        QCOMPARE(batch.first().id, "21");
        QVERIFY(play.first().last().toBool());
        catalog.setHasMore(true);
        QSignalSpy next(&catalog, &Catalog::moreRequested);
        auto *more = button(catalog, "Load more");
        QVERIFY(more);
        more->click();
        more->click();
        QCOMPARE(next.size(), 1);
        catalog.setMoreError("Connection lost");
        more->click();
        QCOMPARE(next.size(), 2);
        QCOMPARE(results->model()->rowCount(), 2);
        results->setCurrentIndex(results->model()->index(1, 0));
        catalog.appendItems({entry(22), entry(4)});
        QCOMPARE(results->model()->rowCount(), 3);
        QCOMPARE(results->currentIndex().data().toString(), "Example 21");
    }

    void watchedOverridesFollowProfileAndPreservePortableState() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        auto video = entry(1);
        video.id = "abcdefghijk";
        video.extra["positionMs"] = 920;
        MediaItem record;
        record.id = video.id;
        record.extra["text"] = R"({"videoId":"abcdefghijk","manualWatched":false,"completed":true,"localPlayback":true})";
        store.save("watchState", record);
        catalog.setRoute("history");
        catalog.setPage("History", {}, {video});
        catalog.show();
        auto *view = catalog.findChild<QListView *>();
        auto watched = [&] {
            return view->model()->index(0, 0).data(Qt::AccessibleTextRole).toString().contains("Watched");
        };
        QVERIFY(!watched());
        auto mark = [&](const QString &label) {
            QTest::keyClick(view, Qt::Key_Menu);
            auto *menu = qobject_cast<QMenu *>(QApplication::activePopupWidget());
            QVERIFY(menu);
            QAction *toggle = nullptr;
            for (auto *action : menu->actions())
                if (action->text() == label)
                    toggle = action;
            QVERIFY(toggle);
            toggle->trigger();
            menu->close();
        };
        mark("Mark as watched");
        QVERIFY(watched());
        store.setProgress(video, 920);
        mark("Mark as unwatched");
        QVERIFY(!watched());
        QCOMPARE(store.progress(video), 0);
        const auto text = store.items("watchState").first().extra.value("text").toString();
        const auto state = QJsonDocument::fromJson(text.toUtf8()).object();
        QCOMPARE(state.value("videoId").toString(), video.id);
        QVERIFY(state.value("localPlayback").toBool());
        QCOMPARE(state.value("manualWatched"), QJsonValue(false));
        QCOMPARE(state.value("completed"), QJsonValue(false));
        record.extra["text"] = R"({"videoId":"abcdefghijk","manualWatched":null,"completed":true,"localPlayback":true})";
        store.save("watchState", record);
        QVERIFY(watched());
        video.extra.remove("positionMs");
        catalog.setPage("History", {}, {video});
        const auto original = store.profileId();
        QVERIFY(store.switchProfile(store.addProfile("Other")));
        QVERIFY(!watched());
        QVERIFY(store.switchProfile(original));
        QVERIFY(watched());
    }

    void communityFiltersReprojectLoadedPagesWithoutRefetching() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        auto &community = CommunityServices::forApp(app);
        bool hide = true;
        community.lookup = [&](const MediaItem &item, bool music) {
            const auto channelId = item.kind == Kind::Channel ? item.id : item.authorId;
            if (music || channelId != "listed")
                return CommunityView{};
            return CommunityView{hide, {"Community warning"}};
        };
        Catalog catalog(app);
        catalog.resize(640, 440);
        QSignalSpy opened(&community, &CommunityServices::itemSettingsRequested);
        QSignalSpy played(&catalog, &Catalog::playAllRequested);
        QSignalSpy requests(&app, &App::queryRequested);
        QSignalSpy images(&app, &App::imageRequested);
        QSignalSpy more(&catalog, &Catalog::moreRequested);
        auto video = entry(1);
        video.authorId = "listed";
        video.thumbnail = QUrl("https://fixture.invalid/cover");
        auto channel = entry(3, Kind::Channel);
        channel.id = "listed";
        catalog.setRoute("search");
        catalog.setPage("Search", "Topic", {video});
        catalog.setHasMore(true);
        catalog.show();
        QCoreApplication::processEvents();
        auto *view = catalog.findChild<QListView *>();
        auto *toggle = catalog.findChild<QPushButton *>("communityHidden");
        QVERIFY(toggle && toggle->isVisible());
        QCOMPARE(view->model()->rowCount(), 0);
        QVERIFY(images.isEmpty());
        auto *next = button(catalog, "Load more");
        QVERIFY(next);
        next->click();
        QCOMPARE(more.size(), 1);
        catalog.appendItems({entry(2), channel});
        catalog.setHasMore(true);
        QCOMPARE(view->model()->rowCount(), 1);
        QVERIFY(toggle->text().contains('2'));
        auto *all = button(catalog, "Play all");
        QVERIFY(all);
        all->click();
        QCOMPARE(played.first().first().value<Items>().size(), 1);
        toggle->click();
        QCOMPARE(view->model()->rowCount(), 3);
        const auto first = view->model()->index(0, 0);
        QVERIFY(first.data(Qt::AccessibleTextRole).toString().contains("Community warning"));
        QVERIFY(first.data(Qt::ToolTipRole).toString().contains("Community warning"));
        view->setCurrentIndex(first);
        QTest::keyClick(view, Qt::Key_Menu);
        auto *menu = qobject_cast<QMenu *>(QApplication::activePopupWidget());
        QVERIFY(menu);
        for (auto *action : menu->actions())
            if (action->text() == "Community filters…")
                action->trigger();
        menu->close();
        QCOMPARE(opened.size(), 1);
        QCOMPARE(opened.first().first().value<MediaItem>().toJson(), video.toJson());
        QCOMPARE(opened.first().last().toBool(), false);
        toggle->click();
        QCOMPARE(view->model()->rowCount(), 1);
        auto *filter = catalog.findChild<QLineEdit *>();
        filter->setText("Example 1");
        QCOMPARE(view->model()->rowCount(), 0);
        hide = false;
        emit community.changed();
        QCOMPARE(filter->text(), "Example 1");
        QCOMPARE(view->model()->rowCount(), 1);
        QVERIFY(!toggle->isVisible());
        QVERIFY(button(catalog, "Load more"));
        QVERIFY(requests.isEmpty());
        filter->clear();
        QCOMPARE(view->model()->rowCount(), 3);
    }

    void revealingCommunityResultsPreservesPersonalMasks() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        auto &community = CommunityServices::forApp(app);
        community.lookup = [](const MediaItem &, bool) { return CommunityView{true, {}}; };
        MediaItem rule;
        rule.id = "rule";
        rule.extra["text"] = R"({"type":"title","operation":"contain","value":"Example","daysOfWeek":[],"startTime":"00:00:00","endTime":"23:59:59"})";
        store.save("filters", rule);
        Catalog catalog(app);
        catalog.setRoute("local-feed");
        catalog.setPage("Feed", {}, {entry(1)});
        catalog.show();
        auto *view = catalog.findChild<QListView *>();
        auto *toggle = catalog.findChild<QPushButton *>("communityHidden");
        QVERIFY(toggle && toggle->isVisible());
        QCOMPARE(view->model()->rowCount(), 0);
        toggle->click();
        QCOMPARE(view->model()->rowCount(), 1);
        const auto index = view->model()->index(0, 0);
        QCOMPARE(index.data().toString(), "Filtered video");
        QVERIFY(!index.data(Qt::AccessibleTextRole).toString().contains("Hidden in browsing"));
        QVERIFY(!button(catalog, "Play all"));
        QTest::keyClick(view, Qt::Key_Return);
        QCOMPARE(index.data().toString(), "Example 1");
        QVERIFY(index.data(Qt::AccessibleTextRole).toString().contains("Hidden in browsing"));
        toggle->click();
        QCOMPARE(view->model()->rowCount(), 0);
        toggle->click();
        QCOMPARE(view->model()->index(0, 0).data().toString(), "Filtered video");
        emit community.changed();
        QCOMPARE(view->model()->rowCount(), 0);

        catalog.setRoute("search");
        catalog.setPage("Search", {}, {entry(2)});
        toggle->click();
        QCOMPARE(view->model()->index(0, 0).data().toString(), "Filtered video");
    }

    void communityMusicFiltersProtectExplicitCollectionsAndLocalFiles() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        auto &community = CommunityServices::forApp(app);
        int lookups = 0;
        community.lookup = [&](const MediaItem &, bool music) {
            ++lookups;
            return CommunityView{music, {"Listed artist"}};
        };
        Catalog catalog(app);
        auto *model = catalog.findChild<QListView *>()->model();
        auto song = entry(1, Kind::Song);
        song.authorId = "listed";
        auto local = song;
        local.url = QUrl::fromLocalFile("/fixture/song.ogg");
        const Items page{song, entry(2, Kind::Artist), entry(3, Kind::Album), local,
                         entry(4, Kind::LocalAudio), entry(5, Kind::Playlist)};
        for (const QString route : {"music", "music-search", "radio", ""}) {
            catalog.setRoute(route);
            catalog.setPage("Music", {}, page, true);
            QCOMPARE(model->rowCount(), 5);
            QCOMPARE(lookups, 1);
            lookups = 0;
        }
        for (const QString route : {"playlist", "playlist:Saved", "album", "account-playlist", "history",
                                   "later", "favorites", "offline", "subscriptions"}) {
            catalog.setRoute(route);
            catalog.setPage("Saved", {}, page, true);
            emit community.changed();
            QCOMPARE(model->rowCount(), 6);
            QCOMPARE(lookups, 0);
        }
    }

    void masksKeepEntriesOutOfArtworkAndPlaybackUntilRevealed() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        catalog.resize(640, 540);
        QSignalSpy images(&app, &App::imageRequested);
        QSignalSpy played(&catalog, &Catalog::playAllRequested);
        QSignalSpy activated(&catalog, &Catalog::activated);
        MediaItem rule;
        rule.id = "rule";
        rule.extra["text"] = R"({"type":"title","operation":"contain","value":"Sensitive","hideFromFeed":false,"daysOfWeek":[],"startTime":"00:00:00","endTime":"23:59:59"})";
        store.save("filters", rule);
        auto video = entry(1);
        video.isPublic = true;
        video.title = "Sensitive title";
        video.thumbnail = QUrl("https://fixture.invalid/cover");
        catalog.setRoute("home");
        catalog.setPage("Home", {}, {});
        catalog.appendItems({video});
        auto *view = catalog.findChild<QListView *>();
        QCOMPARE(view->model()->rowCount(), 0);
        catalog.setRoute("feed");
        catalog.setPage("Feed", {}, {video, entry(2)});
        catalog.show();
        QCoreApplication::processEvents();
        auto index = view->model()->index(0, 0);
        QCOMPARE(index.data().toString(), "Filtered video");
        QVERIFY(!index.data(Qt::ToolTipRole).toString().contains(video.title));
        QVERIFY(!index.data(Qt::AccessibleTextRole).toString().contains(video.title));
        QVERIFY(images.isEmpty());
        auto *all = button(catalog, "Play all");
        QVERIFY(all);
        all->click();
        QCOMPARE(played.first().first().value<Items>().size(), 1);
        QTest::keyClick(view, Qt::Key_Return);
        QCOMPARE(index.data().toString(), video.title);
        QVERIFY(activated.isEmpty());
        QTRY_COMPARE(images.size(), 1);
        rule.extra["text"] = rule.extra.value("text").toString().replace("false", "true");
        store.save("filters", rule);
        QCOMPARE(view->model()->rowCount(), 1);
        catalog.appendItems({video});
        QCOMPARE(view->model()->rowCount(), 1);
        store.clear("filters");
        QCOMPARE(view->model()->rowCount(), 3);
        store.save("filters", rule);
        catalog.setRoute("playlist:Explicit");
        catalog.setPage("Explicit", {}, {video});
        QCOMPARE(view->model()->rowCount(), 1);
        QCOMPARE(view->model()->index(0, 0).data().toString(), video.title);
    }

    void impressionsRequireVisibleActiveProfileAndDiscoveryPage() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        catalog.resize(790, 450);
        Items videos;
        for (int i = 0; i < 200; ++i) {
            auto video = entry(i);
            video.isPublic = true;
            videos.append(video);
        }
        auto views = [&] { return store.setting("ranking/watchViews").toMap(); };
        catalog.setRoute("home");
        catalog.setPage("Home", {}, videos);
        QCoreApplication::processEvents();
        QVERIFY(views().isEmpty());
        catalog.show();
        catalog.activateWindow();
        QTRY_VERIFY(catalog.isActiveWindow());
        QTRY_VERIFY(views().contains("0"));
        QVERIFY(!views().contains("199"));
        auto *list = catalog.findChild<QListView *>();
        list->scrollToBottom();
        QTRY_VERIFY(views().contains("199"));

        auto song = entry(3, Kind::Song);
        song.isPublic = true;
        auto listens = [&] { return store.setting("ranking/musicViews").toMap(); };
        catalog.setRoute("music-search");
        catalog.setPage("Search", {}, {song}, true);
        catalog.grab();
        QCoreApplication::processEvents();
        QVERIFY(listens().isEmpty());
        QWidget foreground;
        foreground.show();
        foreground.activateWindow();
        QTRY_VERIFY(foreground.isActiveWindow());
        catalog.setRoute("music");
        catalog.setPage("Music", {}, {song}, true);
        catalog.grab();
        QCoreApplication::processEvents();
        QVERIFY(listens().isEmpty());
        foreground.hide();
        catalog.activateWindow();
        QTRY_VERIFY(catalog.isActiveWindow());
        QTRY_VERIFY(listens().contains("3"));

        store.setSetting("incognito", true);
        song.id = "private";
        catalog.setPage("Music", {}, {song}, true);
        catalog.grab();
        QCoreApplication::processEvents();
        QVERIFY(!listens().contains(song.id));
        store.setSetting("incognito", false);
        catalog.setPage("Music", {}, {song}, true);
        catalog.grab();
        QVERIFY(store.switchProfile(store.addProfile("Next")));
        QCoreApplication::processEvents();
        QVERIFY(listens().isEmpty());
    }

    void musicAndLocalPlaylistCommands() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        catalog.resize(760, 480);
        catalog.show();
        QSignalSpy commands(&catalog, &Catalog::pageActionRequested);
        for (const QString route : {"home", "music", "playlists", "playlist:Mix", "account-playlists",
                                    "search", "music-search", "trending"}) {
            catalog.setRoute(route);
            catalog.setPage(route, {}, {});
            auto *options = button(catalog, "Options");
            QVERIFY(options && options->menu());
            const auto check = [&](const QString &label, const QString &command, bool visible) {
                QAction *match = nullptr;
                for (auto *action : options->menu()->actions())
                    if (action->text() == label)
                        match = action;
                QCOMPARE(match != nullptr, visible);
                if (match) {
                    match->trigger();
                    QCOMPARE(commands.size(), 1);
                    QCOMPARE(commands.takeFirst().first().toString(), command);
                }
            };
            const bool playlists = route == "playlists" || route == "playlist:Mix";
            check("Edit video interests…", "watch-interests", route == "home");
            check("Edit music interests…", "music-interests", route == "music");
            check("Listening statistics…", "music-stats", route == "music");
            check("Charts…", "music-charts", route == "music");
            check("Playlist tools…", "playlist-tools", playlists);
            check("Saved queues…", "saved-queues", route == "music" || playlists);
            check("Share queue…", "shared-queue", route == "music" || playlists);
        }
    }

    void playlistAttributionTracksPrivacyChangesOnTheOpenPage() {
        QTemporaryDir root;
        Store store(root.path());
        store.setSetting("rememberHistory", false);
        App app(store);
        Catalog catalog(app);
        auto playlist = entry(1, Kind::Playlist);
        playlist.id = "PLfixture";
        playlist.isPublic = true;
        catalog.setRoute("playlist", playlist);
        catalog.setPage("Tracks", {}, {entry(2)});
        catalog.show();
        QSignalSpy plays(&catalog, &Catalog::playAllRequested);
        auto *play = button(catalog, "Play all");
        QVERIFY(play);
        const auto check = [&](bool expected) {
            play->click();
            QCOMPARE(plays.size(), 1);
            const auto items = plays.takeFirst().first().value<Items>();
            QCOMPARE(items.size(), 1);
            QCOMPARE(items.first().extra.contains("playlistId"), expected);
            QCOMPARE(items.first().extra.contains("playlistTitle"), expected);
        };
        check(false);
        store.setSetting("rememberHistory", true);
        check(true);
        store.setSetting("incognito", true);
        check(false);
        store.setSetting("incognito", false);
        check(true);
        store.setSetting("rememberHistory", false);
        check(false);
    }

    void ratingsRequireAnEligibleRecording() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        catalog.resize(760, 480);
        catalog.setRoute("music");
        catalog.show();
        auto *list = catalog.findChild<QListView *>("catalogResults");
        QVERIFY(list);
        QSignalSpy commands(&catalog, &Catalog::actionRequested);
        const auto check = [&](const MediaItem &item, bool eligible) {
            catalog.setPage("Music", {}, {item}, true);
            QTest::keyClick(list, Qt::Key_Menu);
            auto *menu = qobject_cast<QMenu *>(QApplication::activePopupWidget());
            QVERIFY(menu);
            for (auto *action : menu->actions())
                if (action->text() == "Rate recording…")
                    action->trigger();
            menu->close();
            QCOMPARE(commands.size(), eligible ? 1 : 0);
            if (eligible) {
                const auto command = commands.takeFirst();
                QCOMPARE(command.first().toString(), "rate-recording");
                QCOMPARE(command.last().value<MediaItem>().key(), item.key());
            }
        };
        auto item = entry(1, Kind::Song);
        check(item, false);
        item.id = "abcdefghijk";
        check(item, true);
        item.extra["authenticated"] = true;
        check(item, true);
        item.extra = {{"isListed", false}};
        check(item, true);
        item.extra = {};
        item.live = true;
        check(item, false);
        item.live = false;
        item.kind = Kind::Video;
        check(item, false);
        item.kind = Kind::LocalAudio;
        item.id = "device:" + QString(64, 'a');
        check(item, true);
        store.setSetting("incognito", true);
        check(item, false);
    }

    void offlineWelcomeAndRouteFilters() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        catalog.resize(430, 270);
        catalog.setRoute("home");
        catalog.setMessage("Welcome", "Browse locally or choose an instance.", false, true);
        catalog.show();
        QSignalSpy actions(&catalog, &Catalog::pageActionRequested);
        auto *local = button(catalog, "Browse local music");
        auto *connect = button(catalog, "Connect an instance");
        QVERIFY(local && connect);
        local->click();
        connect->click();
        QCOMPARE(actions.size(), 2);
        QCOMPARE(actions.first().first().toString(), "library");
        QCOMPARE(actions.last().first().toString(), "accounts");
        QCoreApplication::processEvents();
        QCOMPARE(catalog.size(), QSize(430, 270));
        for (const auto &preset : instancePresets()) {
            auto *choice = button(catalog, preset.name);
            QVERIFY(choice && choice->isEnabled());
            QCOMPARE(choice->accessibleDescription(), preset.url.toDisplayString());
            QCOMPARE(choice->toolTip(), preset.url.toDisplayString());
            QVERIFY(catalog.rect().contains(QRect(choice->mapTo(&catalog, QPoint()), choice->size())));
        }
        catalog.setMessage("Home", "Fixture unavailable", true, true);
        for (const auto &preset : instancePresets())
            QVERIFY(!button(catalog, preset.name));
        catalog.setRoute("music-search");
        catalog.setPage("Music", {}, {entry(1)});
        auto *options = button(catalog, "Options");
        QVERIFY(options && options->menu());
        auto *types = options->menu()->actions().first()->menu();
        QVERIFY(types);
        QSignalSpy filters(&catalog, &Catalog::filterRequested);
        types->actions().at(1)->trigger();
        QCOMPARE(filters.size(), 1);
        QCOMPARE(filters.first(), QVariantList({"type", "songs"}));
        catalog.setRoute("search");
        QVERIFY(options->menu()->actions().first()->menu()->actions().first()->isChecked());
    }
};

QTEST_MAIN(CatalogTest)
#include "CatalogTest.moc"
