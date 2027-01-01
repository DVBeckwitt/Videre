#include "LibraryWidget.h"
#include "LibraryDialogs.h"

#include <QApplication>
#include <QCheckBox>
#include <QClipboard>
#include <QDialog>
#include <QDialogButtonBox>

#include <QComboBox>
#include <QLabel>
#include <QLineEdit>
#include <QListView>
#include <QMenu>
#include <QMimeData>
#include <QPlainTextEdit>
#include <QPushButton>
#include <QTableView>
#include <QSignalSpy>
#include <QSpinBox>
#include <QScopeGuard>
#include <QTabWidget>
#include <QTemporaryDir>
#include <QTest>
#include <QThreadPool>
#include <QTimer>
#include <QToolButton>

using namespace videre::library;

namespace {
Track song(const QString &name, const QString &artist, int number, qint64 duration) {
    Track track;
    track.title = name;
    track.path = "/generated/" + name + ".mp3";
    track.root = "/generated";
    track.artist = artist;
    track.album = "After dark";
    track.trackNumber = number;
    track.durationMs = duration;
    track.codec = "mp3";
    return track;
}

void selectSong(QTableView *table, int row) {
    table->selectionModel()->setCurrentIndex(table->model()->index(row, 0),
                                             QItemSelectionModel::ClearAndSelect | QItemSelectionModel::Rows);
}
}

class WidgetTest final : public QObject {
    Q_OBJECT
private slots:
    void findTargetsTheVisibleLibraryFromSidebarFocus() {
        QWidget window;
        QPushButton sidebar("Local music", &window);
        LibraryWidget page(&window);
        const auto track = song("Zephyr", "Café", 1, 90000);
        page.setFolders({track.root});
        page.setTracks({track});
        auto *search = page.findChild<QLineEdit *>("localMusicSearch");
        QVERIFY(search);
        window.show();
        window.activateWindow();
        sidebar.setFocus();
        QTRY_VERIFY(sidebar.hasFocus());
        QTest::keyClick(&sidebar, Qt::Key_F, Qt::ControlModifier);
        QVERIFY(search->hasFocus());
        page.hide();
        sidebar.setFocus();
        QTest::keyClick(&sidebar, Qt::Key_F, Qt::ControlModifier);
        QVERIFY(sidebar.hasFocus());
    }

    void filteredPlaybackAndSelection() {
        LibraryWidget page;
        const auto first = song("Zephyr", "Café", 1, 90000);
        const auto second = song("Dawn", "Café", 12, 610000);
        const auto third = song("Memory", "Rook", 2, 220000);
        page.setFolders({first.root});
        page.setTracks({first, second, third});
        auto *table = page.findChild<QTableView *>("musicTable");
        auto *search = page.findChild<QLineEdit *>("localMusicSearch");
        auto *play = page.findChild<QToolButton *>("playMusic");
        auto *queue = page.findChild<QToolButton *>("queueMusic");
        Tracks played, queued;
        int current = -1;
        connect(&page, &LibraryWidget::playRequested, this, [&](const Tracks &tracks, int index) {
            played = tracks;
            current = index;
        });
        connect(&page, &LibraryWidget::queueRequested, this, [&](const Tracks &tracks) { queued = tracks; });
        play->click();
        QCOMPARE(played, Tracks({second, third, first}));
        QCOMPARE(current, 0);
        search->setText("café   DARK");
        QCOMPARE(table->model()->rowCount(), 2);
        table->sortByColumn(7, Qt::AscendingOrder);
        table->activated(table->model()->index(1, 0));
        QCOMPARE(played, Tracks({first, second}));
        QCOMPARE(current, 1);
        selectSong(table, 0);
        queue->click();
        QCOMPARE(queued, Tracks({first}));
        search->setText("not in library");
        QVERIFY(!play->isEnabled());
        QVERIFY(!queue->isEnabled());
        page.findChild<QPushButton *>("primary")->click();
        QCOMPARE(table->model()->rowCount(), 3);
        table->sortByColumn(3, Qt::AscendingOrder);
        queue->click();
        QCOMPARE(queued, Tracks({first, third, second}));
        page.findChild<QToolButton *>("shuffleMusic")->click();
        QCOMPARE(played.size(), 3);
        for (const auto &track : queued) QVERIFY(played.contains(track));
    }

    void searchKeepsOnlyTheSelectedRanges() {
        LibraryWidget page;
        Tracks tracks;
        for (int i = 1; i <= 6; ++i)
            tracks.append(song(QString("Track%1").arg(i), "Duo", i, 60000));
        page.setTracks(tracks);
        auto *table = page.findChild<QTableView *>("musicTable");
        auto *search = page.findChild<QLineEdit *>("localMusicSearch");
        QVERIFY(table && search);
        auto *selection = table->selectionModel();
        auto *model = table->model();
        selectSong(table, 0);
        for (int row : {2, 3})
            selection->setCurrentIndex(model->index(row, 0), QItemSelectionModel::Select | QItemSelectionModel::Rows);

        search->setText("Duo");
        QCOMPARE(model->rowCount(), 6);
        QCOMPARE(selection->selectedRows().size(), 3);
        for (int row : {0, 2, 3}) QVERIFY(selection->isRowSelected(row));
        QCOMPARE(table->currentIndex().row(), 3);

        search->setText("Duo Track3");
        QCOMPARE(model->rowCount(), 1);
        QVERIFY(selection->isRowSelected(0));
        QCOMPARE(table->currentIndex().row(), 0);
    }

    void keyboardSearchOpensChosenMatch_data() {
        QTest::addColumn<bool>("grid");
        QTest::newRow("table") << false;
        QTest::newRow("grid") << true;
    }

    void keyboardSearchOpensChosenMatch() {
        QFETCH(bool, grid);
        LibraryWidget page;
        const auto first = song("Dawn", "Duo", 1, 60000);
        const auto second = song("Twilight", "Duo", 2, 90000);
        constexpr int librarySize = 5000;
        Tracks tracks{second, first};
        for (int number = 3; number <= librarySize; ++number)
            tracks.append(song(QStringLiteral("Track %1").arg(number), "Trio", number, 40000));
        page.setArtworkEnabled(false);
        page.setTracks(tracks);
        page.resize(1000, 600);
        page.show();
        if (grid) page.findChild<QToolButton *>("toggleGrid")->click();
        auto *view = page.findChild<QAbstractItemView *>(grid ? "musicGrid" : "musicTable");
        auto *search = page.findChild<QLineEdit *>("localMusicSearch");
        QVERIFY(view && search);
        QTRY_VERIFY(view->isVisible());
        view->setFocus();
        QTRY_VERIFY(view->hasFocus());
        int plays = 0;
        Tracks played;
        int current = -1;
        connect(&page, &LibraryWidget::playRequested, this, [&](const Tracks &tracks, int index) {
            ++plays;
            played = tracks;
            current = index;
        });

        const auto top = view->model()->index(0, 0);
        const auto last = view->model()->index(librarySize - 1, 0);
        view->setCurrentIndex(top);
        view->scrollTo(last, QAbstractItemView::PositionAtBottom);
        QTRY_VERIFY(view->viewport()->rect().intersects(view->visualRect(last)));
        QVERIFY(!view->viewport()->rect().intersects(view->visualRect(top)));
        QTest::keyClick(view, Qt::Key_F, Qt::ControlModifier);
        QTest::keyClick(search, Qt::Key_Down);
        QVERIFY(view->hasFocus());
        QTRY_VERIFY(view->viewport()->rect().intersects(view->visualRect(top)));
        QCOMPARE(view->currentIndex(), top);
        QCOMPARE(plays, 0);
        view->setCurrentIndex(last);

        QTest::keyClick(view, Qt::Key_F, Qt::ControlModifier);
        QTRY_VERIFY(search->hasFocus());
        QTest::keyClicks(search, "duo");
        QCOMPARE(view->model()->rowCount(), 2);
        QTest::keyClick(search, Qt::Key_Down);
        QVERIFY(view->hasFocus());
        QCOMPARE(view->currentIndex().row(), 0);
        QCOMPARE(view->selectionModel()->selectedRows(0).size(), 1);
        QCOMPARE(plays, 0);
        QTest::keyClick(view, grid ? Qt::Key_Right : Qt::Key_Down);
        QCOMPARE(view->currentIndex().row(), 1);
        QTest::keyClick(view, Qt::Key_Return);
        QCOMPARE(plays, 1);
        QCOMPARE(played, Tracks({first, second}));
        QCOMPARE(current, 1);

        QTest::keyClick(view, Qt::Key_F, Qt::ControlModifier);
        QCOMPARE(search->selectedText(), "duo");
        QTest::keyClick(search, Qt::Key_Return);
        QCOMPARE(plays, 2);
        QCOMPARE(played, Tracks({first, second}));
        QCOMPARE(current, 0);
        QVERIFY(search->hasFocus());
        search->selectAll();
        QTest::keyClicks(search, "absent");
        QCOMPARE(view->model()->rowCount(), 0);
        QTest::keyClick(search, Qt::Key_Down);
        QVERIFY(search->hasFocus());
        QTest::keyClick(search, Qt::Key_Return);
        QCOMPARE(plays, 2);
    }

    void accentSearchPreservesScriptsAndUpdatesAfterChanges() {
        LibraryWidget page;
        auto first = song("São Paulo", "Cafe\u0301", 1, 10000);
        first.genre = "Été";
        first.albumArtist = "Björk";
        const auto second = song("東京", "ガラス", 2, 20000);
        const auto third = song("Київ", "Київ", 3, 30000);
        page.setTracks({first, second, third});
        auto *search = page.findChild<QLineEdit *>("localMusicSearch");
        auto *model = page.findChild<QTableView *>("musicTable")->model();
        search->setText("CAFE   sao ete bjork");
        QCOMPARE(model->rowCount(), 1);
        QCOMPARE(model->index(0, 0).data().toString(), first.title);
        search->setText("Café");
        QCOMPARE(model->rowCount(), 1);
        first.artist = "Guest";
        page.setTracks({first, second, third});
        QCOMPARE(model->rowCount(), 0);
        search->setText("ガラス 東京");
        QCOMPARE(model->rowCount(), 1);
        search->setText("カラス");
        QCOMPARE(model->rowCount(), 0);
        search->setText("КИЇВ");
        QCOMPARE(model->rowCount(), 1);
        search->setText("Киів");
        QCOMPARE(model->rowCount(), 0);
        first.artist = "Café\\/Club";
        search->setText("cafe/club");
        page.setTracks({first, second, third});
        QCOMPARE(model->rowCount(), 0);
        page.setTagSeparators("/");
        QCOMPARE(model->rowCount(), 1);
        page.setTagSeparators({});
        QCOMPARE(model->rowCount(), 0);
        search->clear();
        QCOMPARE(model->rowCount(), 3);
    }

    void refiningPlaylistSearchKeepsDuplicatesAndRestoresBroaderResults() {
        LibraryWidget page;
        const auto sunset = song("Sunset", "Café", 1, 60000);
        const auto sunrise = song("Sunrise", "Cafe", 2, 120000);
        const auto moon = song("Moon", "Rook", 3, 180000);
        page.setTracks({moon, sunrise, sunset});
        page.setPlaylists({{"Mix", "mix.m3u", {sunset.path, moon.path, sunrise.path, sunset.path}}});
        auto *scope = page.findChild<QComboBox *>("musicScope");
        scope->setCurrentIndex(scope->findData("mix.m3u"));
        auto *search = page.findChild<QLineEdit *>("localMusicSearch");
        auto *table = page.findChild<QTableView *>("musicTable");
        auto *play = page.findChild<QToolButton *>("playMusic");
        auto *summary = page.findChild<QLabel *>("muted", Qt::FindDirectChildrenOnly);
        QVERIFY(search && table && play && summary);
        Tracks played;
        connect(&page, &LibraryWidget::playRequested, this, [&](const Tracks &tracks) { played = tracks; });
        search->setText("cafe");
        play->click();
        QCOMPARE(played, Tracks({sunset, sunrise, sunset}));
        search->setText("CAFÉ   sun");
        selectSong(table, 2);
        search->setText("cafe suns");
        QCOMPARE(table->model()->rowCount(), 2);
        QVERIFY(table->selectionModel()->isRowSelected(1));
        QVERIFY(summary->text().contains("2 min"));
        search->setText("cafe sunset x");
        QVERIFY(!play->isEnabled());
        search->setText("cafe sunr");
        play->click();
        QCOMPARE(played, Tracks({sunrise}));
        search->setText("cafe sun");
        play->click();
        QCOMPARE(played, Tracks({sunset, sunrise, sunset}));

        auto *browse = page.findChild<QComboBox *>("browseMusic");
        auto *group = page.findChild<QComboBox *>("musicGroup");
        QVERIFY(browse && group);
        scope->setCurrentIndex(0);
        play->click();
        QCOMPARE(played, Tracks({sunrise, sunset}));
        browse->setCurrentText("Artists");
        group->setCurrentIndex(group->findData("café"));
        scope->setCurrentIndex(scope->findData("mix.m3u"));
        play->click();
        QCOMPARE(played, Tracks({sunset, sunset}));
        group->setCurrentIndex(0);
        play->click();
        QCOMPARE(played, Tracks({sunset, sunrise, sunset}));
        search->clear();
        play->click();
        QCOMPARE(played, Tracks({sunset, moon, sunrise, sunset}));
    }

    void missingValuesStayLastInBothDirections() {
        LibraryWidget page;
        auto early = song("Zulu", "A", 2, 9000);
        early.revision.bytes = 900;
        early.date = "1998";
        auto late = song("Alpha", "B", 12, 13000);
        late.revision.bytes = 12000;
        late.date = "2023";
        auto unknown = song("Missing", {}, 0, 0);
        unknown.cuePath = "/generated/Source.cue";
        unknown.cueStartUs = 0;
        unknown.revision.bytes = 5000;
        page.setTracks({unknown, late, early});
        auto *sort = page.findChild<QComboBox *>("musicSort");
        auto *reverse = page.findChild<QToolButton *>("reverseMusicSort");
        auto *play = page.findChild<QToolButton *>("playMusic");
        Tracks played;
        connect(&page, &LibraryWidget::playRequested, this, [&](const Tracks &tracks) { played = tracks; });
        for (const auto *column : {"Artist", "Track", "Year", "Time", "Size"}) {
            sort->setCurrentText(column);
            play->click();
            QCOMPARE(played, Tracks({early, late, unknown}));
            reverse->click();
            play->click();
            QCOMPARE(played, Tracks({late, early, unknown}));
        }
    }

    void gridContextQueuesOnlyTheRequestedSongInRightToLeftLayout() {
        LibraryWidget page;
        page.setLayoutDirection(Qt::RightToLeft);
        const auto first = song("Alpha", "Artist", 1, 90000);
        const auto second = song("Zulu", "Artist", 2, 60000);
        page.setTracks({first, second});
        page.resize(860, 520);
        page.findChild<QToolButton *>("toggleGrid")->click();
        page.show();
        auto *grid = page.findChild<QListView *>("musicGrid");
        QTRY_VERIFY(grid->isVisible());
        const auto index = grid->model()->index(1, 0);
        const auto point = grid->visualRect(index).center();
        QCOMPARE(grid->indexAt(point), index);
        Tracks next;
        connect(&page, &LibraryWidget::playNextRequested, this, [&](const Tracks &rows) { next = rows; });
        emit grid->customContextMenuRequested(point);
        auto *menu = qobject_cast<QMenu *>(QApplication::activePopupWidget());
        QVERIFY(menu);
        auto *playNext = menu->findChild<QAction *>("playNextMusic");
        QVERIFY(playNext);
        playNext->trigger();
        menu->close();
        QCOMPARE(next, Tracks{second});
        QCOMPARE(grid->currentIndex(), index);
    }

    void moreActionsRespectsDeselection_data() {
        QTest::addColumn<bool>("grid");
        QTest::newRow("table") << false;
        QTest::newRow("grid") << true;
    }

    void moreActionsRespectsDeselection() {
        QFETCH(bool, grid);
        LibraryWidget page;
        const auto first = song("Alpha", "Artist", 1, 90000);
        const auto second = song("Zulu", "Artist", 2, 60000);
        page.setTracks({first, second});
        page.resize(860, 520);
        if (grid) page.findChild<QToolButton *>("toggleGrid")->click();
        page.show();
        auto *view = page.findChild<QAbstractItemView *>(grid ? "musicGrid" : "musicTable");
        QVERIFY(view);
        QTRY_VERIFY(view->isVisible());
        const auto secondIndex = view->model()->index(1, 0);
        const auto point = view->visualRect(secondIndex).center();
        QTest::mouseClick(view->viewport(), Qt::LeftButton, Qt::NoModifier, point);
        QVERIFY(view->selectionModel()->isSelected(secondIndex));
        QTest::mouseClick(view->viewport(), Qt::LeftButton, Qt::ControlModifier, point);
        QVERIFY(!view->selectionModel()->hasSelection());
        QCOMPARE(view->currentIndex(), secondIndex);

        Tracks next;
        connect(&page, &LibraryWidget::playNextRequested, this, [&](const Tracks &rows) { next = rows; });
        page.findChild<QToolButton *>("musicActions")->click();
        QVERIFY(!view->selectionModel()->hasSelection());
        QVERIFY(!page.findChild<QAction *>("hideSelection"));
        auto *action = page.findChild<QAction *>("playNextMusic");
        QVERIFY(action);
        action->trigger();
        QCOMPARE(next, Tracks({first, second}));
        QVERIFY(!view->selectionModel()->hasSelection());
    }

    void playNextUsesDisplayedOccurrences_data() {
        QTest::addColumn<bool>("selection");
        QTest::newRow("visible playlist") << false;
        QTest::newRow("selected copies") << true;
    }

    void playNextUsesDisplayedOccurrences() {
        QFETCH(bool, selection);
        LibraryWidget page;
        const auto first = song("Zulu", "Artist", 1, 90000);
        const auto second = song("Alpha", "Artist", 2, 60000);
        page.setTracks({first, second});
        page.setPlaylists({{"Set", "set.m3u", {first.path, second.path, first.path}}});
        page.findChild<QComboBox *>("musicScope")->setCurrentIndex(1);
        auto *table = page.findChild<QTableView *>("musicTable");
        if (selection) {
            selectSong(table, 2);
            table->selectionModel()->select(table->model()->index(0, 0),
                                            QItemSelectionModel::Select | QItemSelectionModel::Rows);
        }
        Tracks next;
        connect(&page, &LibraryWidget::playNextRequested, this, [&](const Tracks &rows) { next = rows; });
        page.findChild<QToolButton *>("musicActions")->click();
        auto *action = page.findChild<QAction *>("playNextMusic");
        QVERIFY(action);
        action->trigger();
        QCOMPARE(next, selection ? Tracks({first, first}) : Tracks({first, second, first}));
    }

    void separateAlbumFoldersAndCueSheets() {
        LibraryWidget page;
        auto first = song("Home", "Band", 1, 90000);
        first.path = "/generated/Original/Home.mp3";
        auto copy = first;
        copy.path = "/generated/Remaster/Home.mp3";
        auto clip = first;
        clip.cuePath = "/generated/Original/Set.cue";
        clip.cueStartUs = 0;
        auto guest = clip;
        guest.artist = "Guest";
        guest.trackNumber = 2;
        guest.cueStartUs = 5000000;
        auto alternate = clip;
        alternate.cuePath = "/generated/Original/Alternate.cue";
        page.setTracks({first, copy, clip, guest, alternate});
        page.findChild<QComboBox *>("browseMusic")->setCurrentText("Albums");
        auto *group = page.findChild<QComboBox *>("musicGroup");
        QCOMPARE(group->count(), 5);
        QSet<QString> labels;
        QList<Tracks> releases;
        connect(&page, &LibraryWidget::playRequested, this, [&](const Tracks &tracks) { releases.append(tracks); });
        for (int i = 1; i < group->count(); ++i) {
            group->setCurrentIndex(i);
            labels.insert(group->currentText());
            page.findChild<QToolButton *>("playMusic")->click();
        }
        QCOMPARE(labels.size(), 4);
        QVERIFY(releases.contains({first}));
        QVERIFY(releases.contains({copy}));
        QVERIFY(releases.contains({clip, guest}));
        QVERIFY(releases.contains({alternate}));
    }

    void albumOrderRespectsExplicitSortAndPlaylistOrder() {
        LibraryWidget page;
        auto first = song("Zulu", "Band", 1, 90000);
        auto second = song("Beta", "Band", 2, 60000);
        second.discNumber = 1;
        auto later = song("Alpha", "Band", 1, 100000);
        later.discNumber = 2;
        const auto unnumbered = song("Bonus", "Band", 0, 20000);
        page.setTracks({later, unnumbered, second, first});
        auto *sort = page.findChild<QComboBox *>("musicSort");
        auto *group = page.findChild<QComboBox *>("musicGroup");
        auto *play = page.findChild<QToolButton *>("playMusic");
        Tracks played;
        connect(&page, &LibraryWidget::playRequested, this, [&](const Tracks &tracks) { played = tracks; });
        page.findChild<QComboBox *>("browseMusic")->setCurrentText("Albums");
        group->setCurrentIndex(1);
        play->click();
        QCOMPARE(played, Tracks({first, second, later, unnumbered}));
        page.findChild<QToolButton *>("reverseMusicSort")->click();
        play->click();
        QCOMPARE(played, Tracks({later, second, first, unnumbered}));
        sort->setCurrentText("Time");
        play->click();
        QCOMPARE(played, Tracks({unnumbered, second, first, later}));
        group->setCurrentIndex(0);
        QCOMPARE(sort->currentText(), "Title");
        play->click();
        QCOMPARE(played, Tracks({later, second, unnumbered, first}));
        page.setPlaylists({{"Set", "set.m3u", {second.path, first.path, second.path}}});
        page.findChild<QComboBox *>("musicScope")->setCurrentIndex(1);
        group->setCurrentIndex(1);
        play->click();
        QCOMPARE(played, Tracks({second, first, second}));
    }

    void playlistOrderAndRemovedRoots() {
        LibraryWidget page;
        const auto first = song("Zephyr", "Café", 1, 90000);
        auto second = song("Dawn", "Rook", 2, 610000);
        second.root = "/other";
        second.path = "/other/Dawn.mp3";
        auto cue = first;
        cue.title = "Clip";
        cue.cueStartUs = 100;
        page.setFolders({first.root, second.root});
        page.setTracks({first, second, cue});
        page.setPlaylists({{"Set", "/generated/Set.m3u", {first.path, "/missing", second.path, first.path}}});
        auto *scope = page.findChild<QComboBox *>("musicScope");
        auto *play = page.findChild<QToolButton *>("playMusic");
        Tracks played;
        connect(&page, &LibraryWidget::playRequested, this, [&](const Tracks &tracks) { played = tracks; });
        scope->setCurrentIndex(scope->findData(second.root));
        play->click();
        QCOMPARE(played, Tracks({second}));
        scope->setCurrentIndex(scope->findData("/generated/Set.m3u"));
        play->click();
        QCOMPARE(played, Tracks({first, second, first}));
        page.setTracks({first, cue});
        play->click();
        QCOMPARE(played, Tracks({first, first}));
        page.setPlaylists({});
        page.setFolders({first.root});
        play->click();
        QCOMPARE(played, Tracks({cue, first}));
        page.setTracks({});
        page.setFolders({});
        QVERIFY(!play->isEnabled());
    }

    void resetAndNestedFolders() {
        LibraryWidget page;
        auto first = song("Zephyr", "Café", 1, 60000);
        first.path = "/generated/album/Zephyr.mp3";
        auto second = song("Afternoon", "Rook", 2, 60000);
        second.path = "/generated/album-2/Afternoon.mp3";
        page.setFolders({first.root, "/generated/album"});
        page.setTracks({first, second});
        auto *scope = page.findChild<QComboBox *>("musicScope");
        auto *model = page.findChild<QTableView *>("musicTable")->model();
        scope->setCurrentIndex(scope->findData("/generated/album"));
        QCOMPARE(model->rowCount(), 1);
        QCOMPARE(model->index(0, 0).data().toString(), first.title);
        QString previous;
        connect(model, &QAbstractItemModel::modelAboutToBeReset, this, [&] {
            previous = model->index(0, 0).data().toString();
        });
        page.setTracks({});
        QCOMPARE(previous, first.title);
        QCOMPARE(model->rowCount(), 0);
    }

    void browseGroupsAndKeepSelection() {
        LibraryWidget page;
        auto concert = song("Concert", "House Band", 1, 20000);
        concert.path = "/generated/shows/set/one.mp3";
        concert.albumArtist = "House Band";
        concert.genre = "Jazz";
        auto encore = concert;
        encore.artist = "Guest";
        encore.title = "Encore";
        encore.path = "/generated/shows/set/two.mp3";
        auto studio = song("Original", "Guest", 3, 46000);
        studio.path = "/generated/shows-2/other.mp3";
        studio.genre = "Blues";
        page.setFolders({concert.root});
        page.setTracks({studio, concert, encore});
        auto *browse = page.findChild<QComboBox *>("browseMusic");
        auto *group = page.findChild<QComboBox *>("musicGroup");
        auto *table = page.findChild<QTableView *>("musicTable");
        auto *model = table->model();
        auto showGroup = [&](const QString &category, const QString &prefix) {
            browse->setCurrentText(category);
            group->setCurrentIndex(group->findText(prefix, Qt::MatchStartsWith));
        };
        showGroup("Albums", "After dark — House Band");
        QCOMPARE(model->rowCount(), 2);
        QCOMPARE(model->index(0, 0).data().toString(), "Concert");
        showGroup("Artists", "Guest");
        QCOMPARE(model->rowCount(), 2);
        QCOMPARE(model->index(0, 0).data().toString(), "Encore");
        showGroup("Genres", "Blues");
        QCOMPARE(model->rowCount(), 1);
        QCOMPARE(model->index(0, 0).data().toString(), "Original");
        browse->setCurrentText("Subfolders");
        group->setCurrentIndex(group->findData("/generated/shows"));
        QCOMPARE(model->rowCount(), 2);
        selectSong(table, 1);
        page.setTracks({concert, studio, encore});
        QCOMPARE(group->currentData().toString(), "/generated/shows");
        QCOMPARE(model->rowCount(), 2);
        QVERIFY(table->selectionModel()->isRowSelected(1));
        page.setTracks({studio});
        QVERIFY(!table->selectionModel()->hasSelection());
        QCOMPARE(group->currentIndex(), 0);
        QCOMPARE(model->rowCount(), 1);
    }

    void escapedArtistAndGenreSeparators() {
        LibraryWidget page;
        auto first = song("First", "AC\\/DC / Ensemble / ensemble", 1, 10000);
        first.albumArtist = "Band + Guest";
        first.genre = "Rhythm \\& blues & Jazz";
        const auto second = song("Second", "Ensemble", 2, 10000);
        page.setTracks({first, second});
        auto *browse = page.findChild<QComboBox *>("browseMusic");
        auto *group = page.findChild<QComboBox *>("musicGroup");
        auto *table = page.findChild<QTableView *>("musicTable");
        browse->setCurrentText("Artists");
        QCOMPARE(group->count(), 3);
        QCOMPARE(group->findData("ac/dc"), -1);
        auto *menu = page.findChild<QToolButton *>("musicFolders")->menu();
        menu->aboutToShow();
        auto *action = menu->findChild<QAction *>("tagSeparators");
        QVERIFY(action);
        int selected = 0;
        QTimer::singleShot(0, &page, [&] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            if (!dialog) return;
            for (auto *box : dialog->findChildren<QCheckBox *>()) {
                box->setChecked(true);
                ++selected;
            }
            dialog->accept();
        });
        action->trigger();
        QCOMPARE(selected, 5);
        QCOMPARE(group->count(), 3);
        QVERIFY(group->findData("ensemble") > 0);
        QCOMPARE(group->findText("Ensemble · 2"), group->findData("ensemble"));
        QVERIFY(group->findData("ac/dc") > 0);
        group->setCurrentIndex(group->findData("ac/dc"));
        QCOMPARE(table->model()->rowCount(), 1);
        QCOMPARE(table->model()->index(0, 1).data().toString(), first.artist);
        auto *search = page.findChild<QLineEdit *>("localMusicSearch");
        search->setText("AC/DC");
        QCOMPARE(table->model()->rowCount(), 1);
        search->clear();
        browse->setCurrentText("Genres");
        QVERIFY(group->findData("rhythm & blues") > 0);
        QVERIFY(group->findData("jazz") > 0);
        browse->setCurrentText("Album artists");
        QVERIFY(group->findData("band") > 0);
        QVERIFY(group->findData("guest") > 0);
        QVERIFY(group->findData("ensemble") > 0);
        page.resetProfileView();
        page.setTracks({first, second});
        browse->setCurrentText("Artists");
        QCOMPARE(group->findData("ac/dc"), -1);
    }

    void repeatedFolderMenusReleaseRemovedPaths() {
        LibraryWidget page;
        auto *menu = page.findChild<QToolButton *>("musicFolders")->menu();
        for (const auto &folder : QStringList{"/previous", "/current", "/new"}) {
            page.setFolders({folder});
            menu->aboutToShow();
            const auto children = menu->findChildren<QMenu *>(QString(), Qt::FindDirectChildrenOnly);
            QCOMPARE(children.size(), 1);
            QCOMPARE(children.first()->actions().size(), 1);
            QCOMPARE(children.first()->actions().first()->text(), folder);
        }
        page.setFolders({});
        menu->aboutToShow();
        const auto children = menu->findChildren<QMenu *>(QString(), Qt::FindDirectChildrenOnly);
        for (const auto *child : children) QVERIFY(child->actions().isEmpty());
    }

    void selectedSeparatorsPersistOnlyWhenAccepted() {
        LibraryWidget page;
        const auto track = song("Night", "Rook, Co / North\\\\West", 1, 1000);
        page.setTracks({track});
        auto *menu = page.findChild<QToolButton *>("musicFolders")->menu();
        menu->aboutToShow();
        auto *action = menu->findChild<QAction *>("tagSeparators");
        QVERIFY(action);
        QSignalSpy saved(&page, &LibraryWidget::tagSeparatorsChanged);
        auto edit = [&](bool save) {
            int checked = 0;
            QTimer::singleShot(0, &page, [&] {
                auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
                if (!dialog) return;
                for (auto *box : dialog->findChildren<QCheckBox *>()) {
                    if (box->isChecked()) ++checked;
                    box->setChecked(save && box->text().contains('/'));
                }
                if (save) dialog->accept();
                else dialog->reject();
            });
            action->trigger();
            return checked;
        };
        QCOMPARE(edit(true), 0);
        QCOMPARE(saved.size(), 1);
        QCOMPARE(saved.first().first().toString(), "/");
        QCOMPARE(edit(false), 1);
        auto *browse = page.findChild<QComboBox *>("browseMusic");
        auto *group = page.findChild<QComboBox *>("musicGroup");
        browse->setCurrentText("Artists");
        QCOMPARE(group->count(), 3);
        QVERIFY(group->findData("rook, co") > 0);
        QVERIFY(group->findData("north\\west") > 0);
        page.setTagSeparators("?!");
        QCOMPARE(group->count(), 2);
        page.resetProfileView();
        QCOMPARE(saved.size(), 1);
    }

    void numericFileSortAndPlaylistOccurrences() {
        LibraryWidget page;
        auto small = song("Zulu", "Jazz", 1, 30000);
        small.revision.bytes = 900;
        small.revision.modifiedNs = 1800000000000000000;
        auto large = song("Alpha", "Pop", 3, 13000);
        large.revision.bytes = 20000;
        large.revision.modifiedNs = 1200000000000000000;
        page.setTracks({large, small});
        auto *table = page.findChild<QTableView *>("musicTable");
        auto *sort = page.findChild<QComboBox *>("musicSort");
        auto *scope = page.findChild<QComboBox *>("musicScope");
        auto *model = table->model();
        auto changes = 0;
        connect(&page, &LibraryWidget::sortingChanged, this, [&] { ++changes; });
        page.setSorting(8, Qt::AscendingOrder);
        QCOMPARE(changes, 0);
        QCOMPARE(model->index(0, 0).data().toString(), "Zulu");
        selectSong(table, 0);
        sort->setCurrentText("Modified");
        QCOMPARE(model->index(0, 0).data().toString(), "Alpha");
        QVERIFY(table->selectionModel()->isRowSelected(1));
        QCOMPARE(table->currentIndex(), model->index(1, 0));
        page.findChild<QToolButton *>("reverseMusicSort")->click();
        QCOMPARE(model->index(0, 0).data().toString(), "Zulu");
        QCOMPARE(page.sorting(), qMakePair(9, Qt::DescendingOrder));
        QCOMPARE(changes, 2);
        page.setSorting(200, Qt::AscendingOrder);
        QCOMPARE(page.sorting(), qMakePair(9, Qt::DescendingOrder));
        table->clearSelection();
        page.setPlaylists({{"Concert", "concert.m3u", {small.path, large.path, small.path}}});
        scope->setCurrentIndex(scope->findData("concert.m3u"));
        selectSong(table, 2);
        sort->setCurrentText("Modified");
        QVERIFY(table->selectionModel()->isRowSelected(2));
        QVERIFY(!table->selectionModel()->isRowSelected(1));
        QCOMPARE(table->currentIndex(), model->index(2, 0));
        scope->setCurrentIndex(0);
        QCOMPARE(model->index(0, 0).data().toString(), "Zulu");
        QCOMPARE(changes, 2);
    }

    void hiddenActionsAndScanReport() {
        LibraryWidget page;
        const auto track = song("Song", "Artist", 1, 10000);
        page.setFolders({track.root});
        page.setTracks({track});
        page.setHiddenCount(2);
        page.setHideExplicit(true);
        bool restored = false;
        bool showExplicit = false;
        QString excluded;
        Tracks hidden;
        connect(&page, &LibraryWidget::restoreRequested, this, [&] { restored = true; });
        connect(&page, &LibraryWidget::hideExplicitRequested, this, [&](bool hide) { showExplicit = !hide; });
        connect(&page, &LibraryWidget::excludeRequested, this, [&](const QString &dir) { excluded = dir; });
        connect(&page, &LibraryWidget::hideRequested, this, [&](const Tracks &rows) { hidden = rows; });
        auto *menu = page.findChild<QToolButton *>("musicFolders")->menu();
        menu->aboutToShow();
        auto *review = menu->findChild<QAction *>("reviewHidden");
        QVERIFY(review);
        QVERIFY(review->text().contains("2"));
        review->trigger();
        QVERIFY(restored);
        page.findChild<QAction *>("hideExplicit")->trigger();
        QVERIFY(showExplicit);
        auto *table = page.findChild<QTableView *>("musicTable");
        selectSong(table, 0);
        page.findChild<QToolButton *>("musicActions")->click();
        auto *pair = page.findChild<QAction *>("pairMusicVideo");
        QVERIFY(pair);
        Track pairing;
        connect(&page, &LibraryWidget::pairVideoRequested, this, [&](const Track &row) { pairing = row; });
        pair->trigger();
        QVERIFY(pairing == track);
        auto *repair = page.findChild<QAction *>("repairSavedLinksAction");
        QVERIFY(repair);
        Track repaired;
        connect(&page, &LibraryWidget::repairSavedRequested, this, [&](const Track &row) { repaired = row; });
        repair->trigger();
        QVERIFY(repaired == track);
        auto *hide = page.findChild<QAction *>("hideSelection");
        auto *exclude = page.findChild<QAction *>("excludeFolder");
        QVERIFY(hide && exclude);
        hide->trigger();
        QCOMPARE(hidden, Tracks({track}));
        exclude->trigger();
        QCOMPARE(excluded, track.root);
        auto *issues = page.findChild<QToolButton *>("scanIssues");
        QVERIFY(issues->isHidden());
        ScanReport report;
        report.inspected = 2;
        report.invalid = 1;
        report.failures = {"/generated/<bad>.wav: Invalid audio"};
        report.unavailableFolders = {"/unmounted/album"};
        page.setScanReport(report);
        QVERIFY(!issues->isHidden());
        issues->click();
        auto *details = page.findChild<QPlainTextEdit *>();
        QVERIFY(details);
        QVERIFY(details->isReadOnly());
        QVERIFY(details->toPlainText().contains(report.failures.first()));
        QVERIFY(details->toPlainText().contains(report.unavailableFolders.first()));
        page.setScanReport({});
        QVERIFY(issues->isHidden());
        restored = false;
        page.setTracks({});
        auto *action = page.findChild<QPushButton *>("primary");
        QVERIFY(action->text().contains("Review hidden"));
        action->click();
        QVERIFY(restored);
    }

    void selectedCueRequiresSameBoundariesAndRevision() {
        LibraryWidget page;
        auto clip = song("Excerpt", "Concert", 1, 32000);
        clip.cueStartUs = 0;
        clip.cueEndUs = 32000000;
        clip.cuePath = "/generated/concert.cue";
        clip.cueRevision = FileRevision{};
        page.setTracks({clip});
        auto *table = page.findChild<QTableView *>("musicTable");
        selectSong(table, 0);
        page.setTracks({clip});
        QVERIFY(table->selectionModel()->isRowSelected(0));
        ++clip.cueEndUs;
        page.setTracks({clip});
        QVERIFY(!table->selectionModel()->hasSelection());
        selectSong(table, 0);
        ++clip.cueRevision->modifiedNs;
        page.setTracks({clip});
        QVERIFY(!table->selectionModel()->hasSelection());
    }

    void resetProfileClearsQueryAndSelection() {
        LibraryWidget page;
        auto first = song("Evening", "Rook", 1, 10000);
        auto second = song("Dawn", "Morning", 2, 10000);
        page.setFolders({first.root});
        page.setTracks({first, second});
        page.setPlaylists({{"Set", "mix.m3u", {first.path, second.path}}});
        page.setSorting(8, Qt::DescendingOrder);
        auto *search = page.findChild<QLineEdit *>("localMusicSearch");
        auto *scope = page.findChild<QComboBox *>("musicScope");
        auto *browse = page.findChild<QComboBox *>("browseMusic");
        auto *group = page.findChild<QComboBox *>("musicGroup");
        auto *table = page.findChild<QTableView *>("musicTable");
        scope->setCurrentIndex(scope->findData("mix.m3u"));
        browse->setCurrentText("Artists");
        group->setCurrentIndex(group->findText("Rook", Qt::MatchStartsWith));
        search->setText("Rook");
        selectSong(table, 0);
        QCOMPARE(table->model()->rowCount(), 1);
        page.findChild<QToolButton *>("musicActions")->click();
        auto *menu = page.findChild<QMenu *>(QString(), Qt::FindDirectChildrenOnly);
        QVERIFY(menu && menu->isVisible());
        QSignalSpy sorting(&page, &LibraryWidget::sortingChanged);
        page.resetProfileView();
        QVERIFY(!menu->isVisible());
        QVERIFY(search->text().isEmpty());
        QVERIFY(!search->isUndoAvailable());
        QCOMPARE(scope->currentIndex(), 0);
        QCOMPARE(scope->count(), 2);
        QCOMPARE(browse->currentIndex(), 0);
        QVERIFY(group->isHidden());
        QCOMPARE(table->model()->rowCount(), 0);
        page.setTracks({first, second});
        QCOMPARE(table->model()->rowCount(), 2);
        QVERIFY(!table->selectionModel()->hasSelection());
        QVERIFY(!table->currentIndex().isValid());
        QCOMPARE(sorting.count(), 0);
        QCOMPARE(page.sorting(), qMakePair(0, Qt::AscendingOrder));
    }

    void copySelectedPhysicalFiles() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        LibraryWidget page;
        auto first = song("A #1", "Jazz", 1, 10000);
        auto second = song("B 100%", "Jazz", 2, 10000);
        for (Track *track : {&first, &second}) {
            track->root = temp.path();
            track->path = temp.filePath(track->title + ".mp3");
            QFile file(track->path);
            QVERIFY(file.open(QIODevice::WriteOnly));
            QCOMPARE(file.write("test"), 4);
            file.close();
            const auto revision = fileRevision(track->path);
            QVERIFY(revision);
            track->revision = *revision;
        }
        page.setFolders({temp.path()});
        page.setTracks({first, second});
        auto *table = page.findChild<QTableView *>("musicTable");
        auto *actions = page.findChild<QToolButton *>("musicActions");
        auto *clipboard = QApplication::clipboard();
        clipboard->setText("test");
        auto select = [&] {
            if (auto *popup = QApplication::activePopupWidget()) popup->close();
            table->setCurrentIndex(table->model()->index(0, 0));
            table->selectAll();
            actions->click();
            auto *menu = qobject_cast<QMenu *>(QApplication::activePopupWidget());
            return menu ? menu->findChild<QAction *>("copyMusicFiles") : nullptr;
        };
        auto *copy = select();
        QVERIFY(copy && copy->isEnabled());
        copy->trigger();
        QTRY_VERIFY(clipboard->mimeData()->hasUrls());
        QCOMPARE(clipboard->mimeData()->urls(), QList<QUrl>({QUrl::fromLocalFile(first.path), QUrl::fromLocalFile(second.path)}));
        clipboard->setText("unchanged");
        copy = select();
        QVERIFY(copy && copy->isEnabled());
        copy->trigger();
        page.resetProfileView();
        QVERIFY(QThreadPool::globalInstance()->waitForDone(5000));
        QCoreApplication::sendPostedEvents();
        QCOMPARE(clipboard->text(), "unchanged");
        auto cue = first;
        cue.cueStartUs = 0;
        page.setTracks({first, cue});
        copy = select();
        QVERIFY(copy && !copy->isEnabled());
        page.setTracks({first, second});
        QVERIFY(QFile::remove(second.path));
        copy = select();
        QVERIFY(copy && copy->isEnabled());
        copy->trigger();
        auto *notice = page.findChild<QLabel *>("libraryNotice");
        QTRY_VERIFY(!notice->text().isEmpty());
        QCOMPARE(clipboard->text(), "unchanged");
    }

    void selectedAlbumActionNeedsExplicitMp3Selection() {
        LibraryWidget page;
        auto first = song("First", "Artist", 1, 90000);
        auto second = song("Second", "Artist", 2, 90000);
        second.path.replace(".mp3", ".MP3");
        auto clip = second;
        clip.cueStartUs = 0;
        auto other = first;
        other.path.replace(".mp3", ".wav");
        page.setFolders({first.root});
        auto *table = page.findChild<QTableView *>("musicTable");
        auto *actions = page.findChild<QToolButton *>("musicActions");
        auto open = [&](const Tracks &rows, bool all) {
            if (auto *previous = QApplication::activePopupWidget()) previous->close();
            page.setTracks(rows);
            table->setCurrentIndex(table->model()->index(0, 0));
            if (all) table->selectAll();
            else selectSong(table, 0);
            actions->click();
            auto *menu = qobject_cast<QMenu *>(QApplication::activePopupWidget());
            return menu ? menu->findChild<QAction *>("editAlbumTags") : nullptr;
        };
        QVERIFY(!open({first, second}, false));
        auto *batch = open({first, second, other}, true);
        QVERIFY(batch && batch->isEnabled());
        auto *unsupported = open({other, clip}, true);
        QVERIFY(!unsupported || !unsupported->isEnabled());
    }

    void validateTrackAndDiscTotalsBeforeSaving() {
        auto original = song("South", "Ensemble", 3, 70000);
        original.trackTotal = 10;
        original.discNumber = 2;
        original.discTotal = 3;
        QTimer::singleShot(0, [&] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            QVERIFY(dialog);
            const auto close = qScopeGuard([&] { if (dialog->isVisible()) dialog->reject(); });
            auto *save = dialog->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Save);
            auto *track = dialog->findChild<QSpinBox *>("trackNumber");
            auto *tracks = dialog->findChild<QSpinBox *>("trackTotal");
            auto *disc = dialog->findChild<QSpinBox *>("discNumber");
            auto *discs = dialog->findChild<QSpinBox *>("discTotal");
            auto *warning = dialog->findChild<QLabel *>("numberWarning");
            QVERIFY(save && track && tracks && disc && discs && warning);
            QCOMPARE(tracks->value(), 10);
            QCOMPARE(discs->value(), 3);
            QVERIFY(!save->isEnabled());
            track->setValue(11);
            QVERIFY(!save->isEnabled() && warning->isVisible());
            tracks->setValue(12);
            QVERIFY(save->isEnabled() && !warning->isVisible());
            disc->setValue(0);
            QVERIFY(!save->isEnabled());
            discs->setValue(0);
            QVERIFY(save->isEnabled());
            save->click();
        });
        const auto edit = editTrackDialog(nullptr, original);
        QVERIFY(edit);
        QCOMPARE(edit->track.trackNumber, 11);
        QCOMPARE(edit->track.trackTotal, 12);
        QCOMPARE(edit->track.discNumber, 0);
        QCOMPARE(edit->track.discTotal, 0);
    }

    void tagAndArtworkEditsCanBeCombined() {
        auto original = song("Zephyr", "Café", 1, 90000);
        original.embeddedArt = true;
        bool availableArtwork = false;
        QTimer::singleShot(0, [&] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            if (!dialog) return;
            dialog->findChild<QLineEdit *>("songTitle")->setText("New title");
            availableArtwork = dialog->findChild<QTabWidget *>()->isTabEnabled(2);
            dialog->accept();
        });
        const auto edit = editTrackDialog(nullptr, original);
        QVERIFY(edit);
        QVERIFY(availableArtwork);
        QVERIFY(!edit->artwork);
        QCOMPARE(edit->track.title, "New title");
        QCOMPARE(edit->track.artist, original.artist);
        bool availableTags = false;
        QTimer::singleShot(0, [&] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            if (!dialog) return;
            auto *tabs = dialog->findChild<QTabWidget *>();
            tabs->setCurrentIndex(2);
            dialog->findChild<QPushButton *>("removeCover")->click();
            availableTags = tabs->isTabEnabled(0) && tabs->isTabEnabled(1);
            dialog->accept();
        });
        const auto removal = editTrackDialog(nullptr, original);
        QVERIFY(removal);
        QVERIFY(availableTags);
        QVERIFY(removal->artwork && removal->artwork->isEmpty());
        QCOMPARE(removal->track, original);
        QTimer::singleShot(0, [&] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            if (!dialog) return;
            dialog->findChild<QLineEdit *>("songTitle")->setText("New title");
            auto *tabs = dialog->findChild<QTabWidget *>();
            tabs->setCurrentIndex(2);
            if (tabs->currentIndex() == 2) dialog->findChild<QPushButton *>("removeCover")->click();
            dialog->accept();
        });
        const auto combined = editTrackDialog(nullptr, original);
        QVERIFY(combined);
        QVERIFY(combined->artwork && combined->artwork->isEmpty());
        QCOMPARE(combined->track, edit->track);
        original.cueStartUs = 1;
        QVERIFY(!editTrackDialog(nullptr, original));
        QVERIFY(!renameTrackDialog(nullptr, original));
    }

    void renameKeepsExtensionAndRejectsDirectories() {
        auto original = song("Zephyr", "Café", 1, 90000);
        bool invalid = false;
        QTimer::singleShot(0, [&] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            if (!dialog) return;
            auto *entry = dialog->findChild<QLineEdit *>();
            entry->setText("../unsafe");
            invalid = !dialog->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Save)->isEnabled();
            entry->setText("Café #2");
            dialog->accept();
        });
        const auto renamed = renameTrackDialog(nullptr, original);
        QVERIFY(invalid);
        QVERIFY(renamed);
        QCOMPARE(*renamed, "Café #2.mp3");
    }

    void switchingToGridKeepsSongSelectedFromArtistColumnInView() {
        LibraryWidget page;
        Tracks songs;
        for (int i = 0; i < 100; ++i)
            songs.append(song(QString::number(i), "Artist", i + 1, 4000));
        page.setTracks(songs);
        page.resize(860, 520);
        page.show();
        auto *table = page.findChild<QTableView *>("musicTable");
        auto *grid = page.findChild<QListView *>("musicGrid");
        auto *toggle = page.findChild<QToolButton *>("toggleGrid");
        QVERIFY(table && grid && toggle);
        QTRY_VERIFY(table->isVisible());
        selectSong(table, 0);
        const auto artist = table->model()->index(songs.size() - 1, 1);
        table->scrollTo(artist);
        QTRY_VERIFY(table->viewport()->rect().contains(table->visualRect(artist).center()));
        QTest::mouseClick(table->viewport(), Qt::LeftButton, Qt::ControlModifier, table->visualRect(artist).center());
        QCOMPARE(table->currentIndex(), artist);
        QCOMPARE(table->selectionModel()->selectedRows().size(), 2);

        toggle->click();
        QTRY_VERIFY(grid->isVisible());
        const auto title = artist.siblingAtColumn(0);
        QCOMPARE(grid->currentIndex(), title);
        QTRY_VERIFY(grid->viewport()->rect().intersects(grid->visualRect(title)));
        QVERIFY(grid->selectionModel()->isRowSelected(0));
        QVERIFY(grid->selectionModel()->isRowSelected(title.row()));
        QCOMPARE(grid->selectionModel()->selectedRows().size(), 2);
    }

    void gridFillsAvailableWidthAndKeepsSelection() {
        LibraryWidget page;
        page.setArtworkEnabled(false);
        Tracks songs;
        for (int i = 0; i < 40; ++i)
            songs.append(song(QString::number(i), "Artist", i + 1, 4000));
        page.setTracks(songs);
        page.resize(420, 600);
        page.show();
        auto *toggle = page.findChild<QToolButton *>("toggleGrid");
        auto *grid = page.findChild<QListView *>("musicGrid");
        QVERIFY(toggle && grid);
        QTest::keyClick(toggle, Qt::Key_Space);
        QTRY_VERIFY(grid->isVisible());
        const auto selected = grid->model()->index(1, 0);
        grid->setCurrentIndex(selected);
        const auto firstRowFits = [grid] {
            const auto viewport = grid->viewport()->rect();
            const int cellWidth = grid->gridSize().width();
            if (cellWidth <= 0) return false;
            const int columns = viewport.width() / cellWidth;
            if (columns < 2) return false;
            const auto first = grid->visualRect(grid->model()->index(0, 0));
            const auto last = grid->visualRect(grid->model()->index(columns - 1, 0));
            const int gap = grid->isRightToLeft() ? last.left() - viewport.left() : viewport.right() - last.right();
            return first.top() == last.top() && viewport.contains(last) && gap <= columns;
        };
        for (int width : {420, 1000, 720, 420}) {
            page.resize(width, 600);
            QTRY_VERIFY(firstRowFits());
            QCOMPARE(grid->currentIndex(), selected);
            QVERIFY(grid->selectionModel()->isSelected(selected));
        }
    }

    void scanActionsAndNarrowGrid() {
        LibraryWidget page;
        page.resize(420, 600);
        page.show();
        page.setFolders({"/generated"});
        const auto track = song("Small screen", "Test", 1, 4000);
        page.setTracks({track});
        auto *refresh = page.findChild<QToolButton *>("refreshLibrary");
        QSignalSpy scan(&page, &LibraryWidget::refreshRequested);
        QSignalSpy cancel(&page, &LibraryWidget::cancelRequested);
        refresh->click();
        QCOMPARE(scan.count(), 1);
        QCOMPARE(scan.takeFirst().at(0).toBool(), false);
        page.setScanning(true);
        page.setProgress(41);
        refresh->click();
        QCOMPARE(cancel.count(), 1);
        page.setScanning(false);
        page.findChild<QToolButton *>("toggleGrid")->click();
        auto *grid = page.findChild<QListView *>("musicGrid");
        QTRY_VERIFY(grid->isVisible());
        QTRY_VERIFY(grid->visualRect(grid->model()->index(0, 0)).height() > 150);
        QVERIFY(page.minimumSizeHint().width() <= 420);
        grid->setCurrentIndex(grid->model()->index(0, 0));
        QVERIFY(page.findChild<QToolButton *>("playMusic")->text().contains("selection"));
        page.showError("Unavailable");
        QCOMPARE(page.findChild<QLabel *>("libraryNotice")->text(), "Unavailable");
    }
};

QTEST_MAIN(WidgetTest)
#include "WidgetTest.moc"
