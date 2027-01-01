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
#include <QScrollArea>
#include <QScrollBar>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <QToolButton>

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

    void compactMusicGridFillsBothColumnsWhileScrolling() {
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
        QTRY_VERIFY(results->verticalScrollBar()->maximum() > 0);
        QCOMPARE(results->viewport()->width(), results->width());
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

    void channelCardsUseTheWholeRow() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        catalog.setRoute("subscriptions");
        catalog.setPage("Channels", {}, {entry(1, Kind::Channel), entry(2, Kind::Channel), entry(3, Kind::Channel)});
        catalog.resize(1040, 820);
        catalog.show();
        auto *view = catalog.findChild<QListView *>();
        QVERIFY(view);
        const auto third = view->model()->index(2, 0);
        QTRY_VERIFY(view->viewport()->rect().contains(view->visualRect(third)));
        QCOMPARE(view->visualRect(third).top(), view->visualRect(view->model()->index(0, 0)).top());
    }

    void narrowSuggestions_data() {
        QTest::addColumn<bool>("rtl");
        QTest::newRow("left-to-right") << false;
        QTest::newRow("right-to-left") << true;
    }

    void narrowSuggestions() {
        QFETCH(bool, rtl);
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        catalog.setLayoutDirection(rtl ? Qt::RightToLeft : Qt::LeftToRight);
        Items videos;
        for (int i = 0; i < 30; ++i)
            videos.append(entry(i));
        catalog.setPage({}, {}, videos);
        catalog.resize(296, 620);
        catalog.show();
        auto *view = catalog.findChild<QListView *>();
        auto *play = button(catalog, "Play all");
        auto *sort = button(catalog, "Sort");
        auto *mode = button(catalog, "List");
        QVERIFY(view && play && sort && mode);
        const auto fourth = view->model()->index(3, 0);
        QTRY_VERIFY(view->viewport()->rect().contains(view->visualRect(fourth)));
        const int compactHeight = view->gridSize().height();
        mode->click();
        QCOMPARE(mode->text(), "Grid");
        mode->click();
        QTRY_VERIFY(view->gridSize().height() > compactHeight);
        store.setSetting("catalogLayout", "auto");
        QTRY_COMPARE(view->gridSize().height(), compactHeight);
        play->setText("Alle abspielen");
        sort->setText("Sortieren");
        mode->setText("Listenansicht");
        catalog.resize(248, 620);
        QTRY_COMPARE(catalog.width(), 248);
        const auto *tools = play->parentWidget();
        for (const auto *action : {play, sort, mode}) {
            QTRY_VERIFY(action->width() >= action->sizeHint().width());
            QVERIFY(tools->rect().contains(action->geometry()));
        }
        QVERIFY(!play->geometry().intersects(sort->geometry()));
        QVERIFY(!mode->geometry().intersects(sort->geometry()));
        QCOMPARE(view->horizontalScrollBar()->maximum(), 0);
        view->setFocus();
        QTest::keyClick(view, Qt::Key_End);
        QTRY_COMPARE(view->currentIndex().row(), videos.size() - 1);
        QVERIFY(view->verticalScrollBar()->value() > 0);
        catalog.resize(1040, 620);
        QTRY_COMPARE(play->y(), mode->y());
        QTRY_VERIFY(view->viewport()->rect().intersects(view->visualRect(view->currentIndex())));
    }

    void relatedSuggestions_data() {
        QTest::addColumn<int>("width");
        QTest::addColumn<bool>("rtl");
        QTest::newRow("left-to-right") << 380 << false;
        QTest::newRow("right-to-left") << 420 << true;
    }

    void relatedSuggestions() {
        QFETCH(int, width);
        QFETCH(bool, rtl);
        QTemporaryDir root;
        Store store(root.path());
        store.setSetting("catalogLayout", "grid");
        App app(store);
        Catalog catalog(app);
        catalog.setLayoutDirection(rtl ? Qt::RightToLeft : Qt::LeftToRight);
        auto video = entry(2);
        video.id = "abcdefghijk";
        video.title = QStringLiteral("A long suggested title ").repeated(8).trimmed();
        video.author = rtl ? QStringLiteral("قناة الاختبار") : QStringLiteral("Studio Channel");
        video.authorId = "UCabcdefghijklmnopqrstuv";
        video.instanceId = "fixture";
        video.isPublic = true;
        auto current = video;
        current.id = "zyxwvutsrqp";
        current.title = "Currently playing";
        catalog.setRelatedMode(true, current);
        catalog.setPage({}, {}, {entry(1), video, entry(3), entry(4)});
        catalog.resize(width, 620);
        catalog.show();
        QCoreApplication::processEvents();
        auto *view = catalog.findChild<QListView *>();
        auto *filter = catalog.findChild<QLineEdit *>();
        auto *all = catalog.findChild<QPushButton *>("relatedAll");
        auto *creator = catalog.findChild<QPushButton *>("relatedCreator");
        auto *options = catalog.findChild<QToolButton *>("relatedOptions");
        QVERIFY(view && filter && all && creator && options);
        QTRY_VERIFY(view->viewport()->rect().contains(view->visualRect(view->model()->index(3, 0))));
        QCOMPARE(catalog.width(), width);
        QCOMPARE(view->horizontalScrollBar()->maximum(), 0);
        QVERIFY(!filter->isVisible() && !button(catalog, "Sort") && !button(catalog, "Play all"));
        QVERIFY(all->isVisible() && creator->isVisible() && options->isVisible());
        const auto row = view->visualRect(view->model()->index(1, 0));
        QVERIFY(row.top() > view->visualRect(view->model()->index(0, 0)).bottom());
        auto click = [&](int x, int y) {
            const QPoint point(rtl ? row.right() - x : row.left() + x, row.top() + y);
            QTest::mouseClick(view->viewport(), Qt::LeftButton, Qt::NoModifier, point);
        };
        QSignalSpy commands(&catalog, &Catalog::actionRequested);
        QSignalSpy opened(&catalog, &Catalog::activated);
        const int line = view->fontMetrics().height();
        click(row.width() * 58 / 100, 7 + 3 * line + line / 2);
        QCOMPARE(commands.size(), 1);
        const auto command = commands.takeFirst();
        QCOMPARE(command.first().toString(), "channel");
        const auto source = command.last().value<MediaItem>();
        QCOMPARE(source.id, video.id);
        QCOMPARE(source.authorId, video.authorId);
        QCOMPARE(source.instanceId, video.instanceId);
        QVERIFY(opened.isEmpty());
        click(row.width() / 4, row.height() / 2);
        QCOMPARE(opened.size(), 1);
        QCOMPARE(opened.takeFirst().first().value<MediaItem>().id, video.id);
        click(row.width() - 18, 20);
        auto *menu = qobject_cast<QMenu *>(QApplication::activePopupWidget());
        QVERIFY(menu);
        QAction *play = nullptr;
        for (auto *action : menu->actions())
            if (action->text() == "Play now")
                play = action;
        QVERIFY(play);
        play->trigger();
        menu->close();
        QVERIFY(opened.isEmpty());
        QCOMPARE(commands.size(), 1);
        QCOMPARE(commands.first().first().toString(), "play");
        QCOMPARE(commands.first().last().value<MediaItem>().id, video.id);
        creator->click();
        QCOMPARE(view->model()->rowCount(), 1);
        QCOMPARE(view->model()->index(0, 0).data().toString(), video.title);
        auto another = video;
        another.id = "987654321ab";
        catalog.appendItems({entry(5), another});
        QCOMPARE(view->model()->rowCount(), 2);
        QVERIFY(options->menu());
        auto *playAll = options->menu()->findChild<QAction *>("playRelated");
        QVERIFY(playAll);
        QSignalSpy queued(&catalog, &Catalog::playAllRequested);
        playAll->trigger();
        QCOMPARE(queued.size(), 1);
        const auto items = queued.first().first().value<Items>();
        QCOMPARE(items.size(), 2);
        QCOMPARE(items.first().id, video.id);
        QCOMPARE(items.last().id, another.id);
        all->click();
        QCOMPARE(view->model()->rowCount(), 6);
        options->menu()->popup(options->mapToGlobal(QPoint()));
        QTRY_VERIFY(options->menu()->isVisible());
        catalog.setPage({}, {}, {entry(1), entry(3)});
        QVERIFY(!options->menu()->isVisible());
        QVERIFY(!creator->isVisible() && !all->isVisible() && options->isVisible());
        catalog.setRelatedMode(false);
        QVERIFY(filter->isVisible() && button(catalog, "Sort") && button(catalog, "Play all"));
        QVERIFY(!all->isVisible() && !creator->isVisible() && !options->isVisible());
    }

    void relatedKeyboardNavigationFollowsSelectionOnWatchPage() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        QScrollArea page;
        page.setObjectName("watchScroll");
        page.setWidgetResizable(true);
        page.resize(400, 300);
        auto *catalog = new Catalog(app);
        page.setWidget(catalog);
        connect(catalog, &Catalog::relatedHeightChanged, catalog, [catalog] {
            catalog->setMinimumHeight(catalog->relatedHeight());
        });
        Items items;
        for (int i = 0; i < 25; ++i)
            items.append(entry(i));
        catalog->setRelatedMode();
        catalog->setPage({}, {}, items);
        page.show();
        auto *view = catalog->findChild<QListView *>("catalogResults");
        QVERIFY(view);
        auto *scroll = page.verticalScrollBar();
        QTRY_VERIFY(scroll->maximum() > page.height());
        QTRY_COMPARE(view->verticalScrollBar()->maximum(), 0);
        QCOMPARE(scroll->value(), 0);
        auto visible = [&] {
            const auto row = view->visualRect(view->currentIndex());
            const int top = view->viewport()->mapTo(page.viewport(), row.topLeft()).y();
            return top >= 0 && top + row.height() <= page.viewport()->height();
        };
        view->setFocus();
        QTest::keyClick(view, Qt::Key_End);
        QCOMPARE(view->currentIndex().row(), items.size() - 1);
        QVERIFY(visible());
        scroll->setValue(0);
        QTest::keyClick(view, Qt::Key_Up);
        QCOMPARE(view->currentIndex().row(), items.size() - 2);
        QVERIFY(visible());
        QTest::keyClick(view, Qt::Key_Home);
        QCOMPARE(view->currentIndex().row(), 0);
        QVERIFY(visible());
        scroll->setValue(scroll->maximum());
        const int position = scroll->value();
        catalog->setPage({}, {}, items);
        QCoreApplication::processEvents();
        QCOMPARE(scroll->value(), position);
        QVERIFY(!visible());
        QTest::keyClick(view, Qt::Key_Home);
        QVERIFY(visible());
    }

    void relatedThumbnailsRespectOuterViewport_data() {
        QTest::addColumn<bool>("showControls");
        QTest::newRow("compact") << false;
        QTest::newRow("list-controls") << true;
    }

    void relatedThumbnailsRespectOuterViewport() {
        QFETCH(bool, showControls);
        QTemporaryDir root;
        Store store(root.path());
        store.setSetting("catalogLayout", "list");
        App app(store);
        QSignalSpy images(&app, &App::imageRequested);
        QScrollArea outer;
        outer.setWidgetResizable(true);
        outer.resize(400, 280);
        auto *catalog = new Catalog(app);
        catalog->setMinimumHeight(1000);
        outer.setWidget(catalog);
        Items videos{entry(1), entry(2), entry(3), entry(4), entry(5), entry(6)};
        videos.first().thumbnail = QUrl("https://fixture.invalid/first");
        videos.last().thumbnail = QUrl("https://fixture.invalid/last");
        catalog->setRelatedMode();
        catalog->setPage({}, {}, videos);
        outer.show();
        auto *view = catalog->findChild<QListView *>();
        QVERIFY(view);
        QTRY_VERIFY(!images.isEmpty());
        if (showControls) {
            view->setFocus();
            QTest::keyClick(view, Qt::Key_F, Qt::ControlModifier);
            auto *filter = catalog->findChild<QLineEdit *>();
            QVERIFY(filter);
            QTRY_VERIFY(filter->hasFocus());
            QTest::keyClick(filter, Qt::Key_Return);
            QTRY_VERIFY(view->hasFocus());
        }
        const auto last = view->visualRect(view->model()->index(videos.size() - 1, 0));
        QVERIFY(view->viewport()->rect().contains(last));
        const auto origin = view->viewport()->mapTo(outer.viewport(), QPoint{});
        QVERIFY(!outer.viewport()->rect().intersects(last.translated(origin)));
        view->viewport()->grab();
        QCOMPARE(images.size(), 1);
        QCOMPARE(images.first().at(1).value<MediaItem>().id, videos.first().id);
        const auto target = view->viewport()->mapTo(catalog, last.center());
        outer.ensureVisible(target.x(), target.y());
        QTRY_COMPARE(images.size(), 2);
        QCOMPARE(images.last().at(1).value<MediaItem>().id, videos.last().id);
    }

    void outerScrollReleasesBusyThumbnailSlotsForNewSuggestions() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        QSignalSpy images(&app, &App::imageRequested);
        QSignalSpy cancelled(&app, &App::cancelRequested);
        QScrollArea page;
        page.setWidgetResizable(true);
        page.resize(400, 1440);
        auto *catalog = new Catalog(app);
        page.setWidget(catalog);
        connect(catalog, &Catalog::relatedHeightChanged, catalog, [catalog] {
            catalog->setMinimumHeight(catalog->relatedHeight());
        });
        Items videos;
        for (int i = 0; i < 40; ++i) {
            auto video = entry(i);
            video.thumbnail = QUrl("https://fixture.invalid/" + video.id);
            videos.append(video);
        }
        catalog->setRelatedMode();
        catalog->setPage({}, {}, videos);
        page.show();
        auto *view = catalog->findChild<QListView *>("catalogResults");
        QVERIFY(view);
        QTRY_VERIFY(page.verticalScrollBar()->maximum() > page.height());
        QTRY_COMPARE(view->verticalScrollBar()->maximum(), 0);
        QTRY_COMPARE(images.size(), 8);
        const QList<QList<QVariant>> original = images;
        page.verticalScrollBar()->setValue(page.verticalScrollBar()->maximum());
        view->viewport()->repaint();
        QCOMPARE(cancelled.size(), original.size());
        for (const auto &request : original)
            QVERIFY(cancelled.contains({request.first()}));
        QTRY_COMPARE(images.size(), 2 * original.size());
        for (const auto &request : images.sliced(original.size())) {
            const int row = request.at(1).value<MediaItem>().id.toInt();
            QVERIFY(view->viewport()->visibleRegion().intersects(view->visualRect(view->model()->index(row, 0))));
        }
    }

    void layoutChangesKeepScrolledCardsInView_data() {
        QTest::addColumn<bool>("rtl");
        QTest::newRow("left-to-right") << false;
        QTest::newRow("right-to-left") << true;
    }

    void layoutChangesKeepScrolledCardsInView() {
        QFETCH(bool, rtl);
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        catalog.setLayoutDirection(rtl ? Qt::RightToLeft : Qt::LeftToRight);
        catalog.resize(960, 620);
        Items items;
        for (int i = 0; i < 360; ++i)
            items.append(entry(i, Kind::Song));
        catalog.setRoute("music");
        catalog.setPage("Music", {}, items, true);
        catalog.show();
        auto *view = catalog.findChild<QListView *>();
        QTRY_VERIFY(view->verticalScrollBar()->maximum() > 0);
        QCOMPARE(view->viewport()->width(), view->width());
        const auto first = view->model()->index(0, 0);
        view->setCurrentIndex(first);
        view->selectionModel()->select(view->model()->index(1, 0), QItemSelectionModel::Select);
        view->scrollTo(view->model()->index(150, 0), QAbstractItemView::PositionAtTop);
        auto visible = [view](const QModelIndex &index) {
            return view->viewport()->rect().intersects(view->visualRect(index));
        };
        QTRY_VERIFY(!visible(first));
        const auto top = view->indexAt(QPoint(rtl ? view->viewport()->width() - 8 : 8, 8));
        QVERIFY(top.isValid());
        for (const auto label : {"List", "Grid"}) {
            auto *mode = button(catalog, label);
            QVERIFY(mode);
            mode->click();
            QCoreApplication::processEvents();
            QVERIFY(visible(top));
            QCOMPARE(view->currentIndex(), first);
            QCOMPARE(view->selectionModel()->selectedRows().size(), 2);
            if (label == QStringLiteral("List")) {
                auto *scroll = view->verticalScrollBar();
                scroll->setValue(scroll->value() + view->gridSize().height() / 2);
                const int position = scroll->value();
                catalog.resize(800, 620);
                QCoreApplication::processEvents();
                QCOMPARE(scroll->value(), position);
            }
        }
    }

    void resizingKeepsTheFocusedCardVisible() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        catalog.resize(1280, 900);
        Items items;
        for (int i = 0; i < 250; ++i)
            items.append(entry(i));
        catalog.setRoute("home");
        catalog.setPage("Videos", {}, items);
        catalog.show();
        auto *view = catalog.findChild<QListView *>();
        catalog.focusResults();
        QTRY_VERIFY(view->hasFocus());
        const auto focused = view->model()->index(87, 0);
        view->setCurrentIndex(focused);
        for (const auto size : {QSize(640, 430), QSize(1280, 900), QSize(640, 900), QSize(640, 430)}) {
            view->scrollTo(focused, QAbstractItemView::PositionAtBottom);
            QTRY_VERIFY(view->viewport()->rect().intersects(view->visualRect(focused)));
            catalog.resize(size);
            QCoreApplication::processEvents();
            QCOMPARE(view->currentIndex(), focused);
            QVERIFY(view->viewport()->rect().intersects(view->visualRect(focused)));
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

    void uploaderClick_data() {
        QTest::addColumn<QString>("layout");
        QTest::addColumn<bool>("rtl");
        QTest::addColumn<bool>("music");
        QTest::newRow("wrapped-grid") << QString("grid") << false << false;
        QTest::newRow("wrapped-grid-rtl") << QString("grid") << true << false;
        QTest::newRow("suggestions") << QString("auto") << false << false;
        QTest::newRow("suggestions-rtl") << QString("auto") << true << false;
        QTest::newRow("watched-list") << QString("list") << false << false;
        QTest::newRow("music-list") << QString("list") << false << true;
    }

    void uploaderClick() {
        QFETCH(QString, layout);
        QFETCH(bool, rtl);
        QFETCH(bool, music);
        QTemporaryDir root;
        Store store(root.path());
        store.setSetting("catalogLayout", layout);
        App app(store);
        Catalog catalog(app);
        catalog.setLayoutDirection(rtl ? Qt::RightToLeft : Qt::LeftToRight);
        auto video = entry(1, music ? Kind::Song : Kind::Video);
        video.id = "abcdefghijk";
        video.title = QStringLiteral("Long title ").repeated(16);
        video.author = rtl ? QStringLiteral("ناشر") : QStringLiteral("Studio");
        video.authorId = "UCabcdefghijklmnopqrstuv";
        video.instanceId = "fixture";
        video.isPublic = true;
        const bool list = layout == "list";
        const bool watched = list && !music;
        if (watched) {
            video.isPublic = false;
            video.extra["authenticated"] = true;
            video.extra["positionMs"] = video.durationMs;
            video.album = "Album";
        }
        catalog.setPage({}, {}, {video}, music);
        catalog.resize(list ? 840 : layout == "grid" ? 420 : 248, 510);
        catalog.show();
        QCoreApplication::processEvents();
        auto *view = catalog.findChild<QListView *>();
        QVERIFY(view);
        const auto index = view->model()->index(0, 0);
        QTRY_VERIFY(view->viewport()->rect().contains(view->visualRect(index)));
        const auto row = view->visualRect(index);
        const auto metrics = view->fontMetrics();
        const int em = metrics.height();
        const bool stacked = layout == "grid";
        const int cover = qMin(music ? row.height() - 24 : (row.height() - 24) * 16 / 9, (row.width() - 8) / 3);
        const int left = row.left() + (stacked ? 16 : 21 + cover);
        const int y = stacked ? row.bottom() - 13 - em / 2 : row.center().y() + 3 + (list ? em / 2 : em);
        const QString prefix = watched ? QStringLiteral("Watched · ") : QString();
        const int x = left + metrics.horizontalAdvance(prefix) + metrics.horizontalAdvance(video.author) / 2;
        const QPoint uploader(rtl ? row.right() - (x - row.left()) : x, y);
        QSignalSpy commands(&catalog, &Catalog::actionRequested);
        QSignalSpy opened(&catalog, &Catalog::activated);
        QTest::mouseClick(view->viewport(), Qt::LeftButton, Qt::NoModifier, uploader);
        QCOMPARE(commands.size(), 1);
        const auto command = commands.takeFirst();
        QCOMPARE(command.first().toString(), "channel");
        const auto source = command.last().value<MediaItem>();
        QCOMPARE(source.kind, video.kind);
        QCOMPARE(source.id, video.id);
        QCOMPARE(source.authorId, video.authorId);
        QCOMPARE(source.instanceId, video.instanceId);
        QCOMPARE(source.extra, video.extra);
        QCOMPARE(source.isPublic, video.isPublic);
        QVERIFY(opened.isEmpty());
        QTest::mouseClick(view->viewport(), Qt::LeftButton, Qt::ControlModifier, uploader);
        QVERIFY(commands.isEmpty() && opened.isEmpty());
        if (!watched)
            return;
        auto touch = QTest::touchEvent(view->viewport(), QTest::createTouchDevice(), false);
        touch.press(0, uploader, view->viewport()).commit();
        touch.release(0, uploader, view->viewport()).commit();
        QTRY_COMPARE(commands.size(), 1);
        QCOMPARE(commands.takeFirst().first().toString(), "channel");
        QVERIFY(opened.isEmpty());
        const QPoint title(x, y - em);
        QTest::mousePress(view->viewport(), Qt::LeftButton, Qt::NoModifier, uploader);
        QTest::mouseMove(view->viewport(), title);
        QTest::mouseRelease(view->viewport(), Qt::LeftButton, Qt::NoModifier, title);
        QVERIFY(commands.isEmpty() && opened.isEmpty());
        const int album = left + metrics.horizontalAdvance(prefix + video.author + "  ·  Album") - em;
        for (const QPoint point : {QPoint(left + em, y), QPoint(album, y), QPoint(album + 4 * em, y), title}) {
            QTest::mouseClick(view->viewport(), Qt::LeftButton, Qt::NoModifier, point);
            QVERIFY(commands.isEmpty());
            QCOMPARE(opened.size(), 1);
            QCOMPARE(opened.takeFirst().first().value<MediaItem>().id, video.id);
        }
        auto missingSource = video;
        missingSource.instanceId.clear();
        auto invalid = video;
        invalid.authorId = "bad/id";
        auto local = video;
        local.url = QUrl::fromLocalFile(root.filePath("clip.mkv"));
        auto other = video;
        other.kind = Kind::LocalAudio;
        for (auto item : {missingSource, invalid, local, other}) {
            item.extra.remove("positionMs");
            catalog.setPage({}, {}, {item});
            QCoreApplication::processEvents();
            QTest::mouseClick(view->viewport(), Qt::LeftButton, Qt::NoModifier, QPoint(left + em, y));
            QVERIFY(commands.isEmpty());
            QCOMPARE(opened.size(), 1);
            opened.clear();
        }
    }

    void collectionBylinesAndChannelMenus() {
        QTemporaryDir root;
        Store store(root.path());
        store.setSetting("catalogLayout", "list");
        App app(store);
        Catalog catalog(app);
        auto album = entry(1, Kind::Album);
        album.id = "MPREb_abcdefghijk";
        album.author = "Studio";
        album.authorId = "UCabcdefghijklmnopqrstuv";
        album.instanceId = "fixture";
        album.isPublic = true;
        auto playlist = album;
        playlist.kind = Kind::Playlist;
        playlist.id = "PLabcdefghijklmnopqrstuvwxyz012345";
        auto local = playlist;
        local.id = "playlist:Name";
        auto invalid = album;
        invalid.id = "MPREb_lmnopqrstuv";
        invalid.authorId = "bad/id";
        const Items items{album, playlist, local, invalid};
        catalog.setPage({}, {}, items, true);
        catalog.resize(840, 640);
        catalog.show();
        QCoreApplication::processEvents();
        auto *view = catalog.findChild<QListView *>();
        QVERIFY(view);
        QSignalSpy actions(&catalog, &Catalog::actionRequested);
        QSignalSpy opened(&catalog, &Catalog::activated);
        const auto metrics = view->fontMetrics();
        for (int i = 0; i < items.size(); ++i) {
            const auto &item = items.at(i);
            const bool linked = i < 2;
            const auto row = view->visualRect(view->model()->index(i, 0));
            QVERIFY(view->viewport()->rect().contains(row));
            const int left = row.left() + 21 + row.height() - 24;
            const int y = row.center().y() + 3 + metrics.height() / 2;
            const auto prefix = item.kind == Kind::Album ? QStringLiteral("Album  ·  ") : QStringLiteral("Playlist  ·  ");
            QTest::mouseClick(view->viewport(), Qt::LeftButton, Qt::NoModifier, QPoint(left + metrics.height(), y));
            QVERIFY(actions.isEmpty());
            QCOMPARE(opened.size(), 1);
            QCOMPARE(opened.takeFirst().first().value<MediaItem>().id, item.id);
            const int x = left + metrics.horizontalAdvance(prefix) + metrics.horizontalAdvance(item.author) / 2;
            QTest::mouseClick(view->viewport(), Qt::LeftButton, Qt::NoModifier, QPoint(x, y));
            QCOMPARE(actions.size(), linked ? 1 : 0);
            QCOMPARE(opened.size(), linked ? 0 : 1);
            opened.clear();
            QTest::keyClick(view, Qt::Key_Menu);
            auto *menu = qobject_cast<QMenu *>(QApplication::activePopupWidget());
            QVERIFY(menu);
            QAction *channel = nullptr;
            for (auto *action : menu->actions())
                if (action->text() == "View channel")
                    channel = action;
            QCOMPARE(channel != nullptr, linked);
            if (channel)
                channel->trigger();
            menu->close();
            QCOMPARE(actions.size(), linked ? 2 : 0);
            while (!actions.isEmpty()) {
                const auto command = actions.takeFirst();
                QCOMPARE(command.first().toString(), "channel");
                QCOMPARE(command.last().value<MediaItem>().id, item.id);
            }
        }
    }

    void keyboardSelectionDoesNotOpenCards() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        catalog.resize(1080, 620);
        catalog.setRoute("home");
        catalog.setPage("Videos", {}, {entry(1), entry(2), entry(3)});
        catalog.show();
        auto *view = catalog.findChild<QListView *>();
        catalog.focusResults();
        QTRY_VERIFY(view->hasFocus());
        QSignalSpy opened(&catalog, &Catalog::activated);
        auto *selection = view->selectionModel();
        const auto first = view->model()->index(0, 0);
        const auto third = view->model()->index(2, 0);
        view->setCurrentIndex(first);
        selection->setCurrentIndex(third, QItemSelectionModel::NoUpdate);
        QTest::keyClick(view, Qt::Key_Space, Qt::ControlModifier);
        QVERIFY(opened.isEmpty());
        QVERIFY(selection->isSelected(first) && selection->isSelected(third));
        QCOMPARE(selection->selectedRows().size(), 2);
        QTest::keyClick(view, Qt::Key_Space, Qt::ControlModifier);
        QVERIFY(opened.isEmpty());
        QVERIFY(selection->isSelected(first) && !selection->isSelected(third));
        QTest::keyClick(view, Qt::Key_Space, Qt::ShiftModifier);
        QVERIFY(opened.isEmpty());
        QTest::keyClick(view, Qt::Key_Space);
        QCOMPARE(opened.size(), 1);
        QCOMPARE(opened.first().first().value<MediaItem>().id, "3");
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

    void refiningSortedFiltersKeepsRevealedAndAppendedRowsInOrder() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        MediaItem rule;
        rule.id = "rule";
        rule.extra["text"] = R"({"type":"title","operation":"contain","value":"Example 29","daysOfWeek":[],"startTime":"","endTime":""})";
        store.save("filters", rule);
        auto first = entry(23);
        auto second = entry(22);
        first.author = "Creator 2";
        second.author = "creator 2";
        Catalog catalog(app);
        catalog.setRoute("feed");
        catalog.setPage("Feed", {}, {entry(29), first, entry(19), second, entry(1)});
        catalog.show();
        auto *view = catalog.findChild<QListView *>();
        auto *filter = catalog.findChild<QLineEdit *>();
        auto *sort = button(catalog, "Sort");
        QVERIFY(view && filter && sort && sort->menu());
        for (auto *action : sort->menu()->actions())
            if (action->text() == "Creator")
                action->trigger();
        auto titles = [&] {
            QStringList result;
            for (int i = 0; i < view->model()->rowCount(); ++i)
                result << view->model()->index(i, 0).data().toString();
            return result;
        };
        filter->setText("e");
        QCOMPARE(view->currentIndex().data().toString(), "Filtered video");
        QTest::keyClick(view, Qt::Key_Return);
        QCOMPARE(view->currentIndex().data().toString(), "Example 29");
        filter->setText("ex");
        const QStringList sorted{"Example 1", "Example 19", first.title, second.title, "Example 29"};
        QCOMPARE(titles(), sorted);
        filter->setText("example 2");
        QCOMPARE(titles(), sorted.mid(2));
        filter->setText("creator 19");
        QCOMPARE(titles(), QStringList{"Example 19"});
        filter->backspace();
        QCOMPARE(titles(), sorted.mid(0, 2));
        filter->setText("creator 4");
        QVERIFY(titles().isEmpty());
        catalog.appendItems({entry(40), entry(5), entry(4)});
        QCOMPARE(titles(), QStringList({"Example 4", "Example 40"}));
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
            check("Top charts", "music-charts", route == "music");
            check("Playlist tools…", "playlist-tools", playlists);
            check("Saved queues…", "saved-queues", route == "music" || playlists);
            check("Share queue…", "shared-queue", route == "music" || playlists);
        }
    }

    void playAllReplacesOnlyPlaybackContextBeforeResolving() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Catalog catalog(app);
        auto playlist = entry(1, Kind::Playlist);
        playlist.id = "PLfixture";
        playlist.isPublic = true;
        auto song = entry(2, Kind::Song);
        song.extra = {{"watchedAt", "old"}, {"positionMs", 20}, {"playedMs", 10}, {"skipped", true},
                      {"musicPlays", 3}, {"source", "history"}, {"playlistId", "PLold"},
                      {"playlistTitle", "Old list"}, {"playlistOccurrence", 5}, {"genre", "Indie"}};
        auto video = entry(3);
        video.extra = song.extra;
        video.extra["authenticated"] = true;
        catalog.setRoute("playlist", playlist);
        catalog.setPage("Tracks", {}, {song, video, song});
        catalog.show();
        connect(&catalog, &Catalog::playAllRequested, &app, [&app](const Items &items) { app.playQueue(items); });
        QSignalSpy requests(&app, &App::resolveRequested);
        auto *play = button(catalog, "Play all");
        QVERIFY(play);
        play->click();
        QTRY_COMPARE(requests.size(), 1);
        QCOMPARE(app.queue().size(), 3);
        QJsonObject expected{{"genre", "Indie"}, {"playlistId", playlist.id},
                             {"playlistTitle", playlist.title}, {"playlistOccurrence", 0}};
        QCOMPARE(requests.first().at(1).value<MediaItem>().extra, expected);
        QCOMPARE(app.queue().at(1).extra, QJsonObject({{"genre", "Indie"}, {"authenticated", true}}));
        expected["playlistOccurrence"] = 1;
        QCOMPARE(app.queue().at(2).extra, expected);
        QCOMPARE(song.extra.value("playlistOccurrence").toInt(), 5);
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
