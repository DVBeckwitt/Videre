#include "core/app.h"
#include "core/sources.h"
#include "playback/queue.h"

#include <QAbstractButton>
#include <QApplication>
#include <QContextMenuEvent>
#include <QInputDialog>
#include <QLineEdit>
#include <QListView>
#include <QMenu>
#include <QMessageBox>
#include <QMimeData>
#include <QPointer>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <QVBoxLayout>

namespace {

videre::Items tracks() {
    videre::Items entries;
    for (const auto *name : {"North", "East", "West"}) {
        videre::MediaItem track;
        track.kind = videre::Kind::Song;
        track.id = name;
        track.title = name;
        track.author = "An artist";
        track.durationMs = 90000;
        entries.append(track);
    }
    return entries;
}

class QueueTest : public QObject {
    Q_OBJECT
private slots:
    void shortcutFocusFollowsQueueContents() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        videre::Store store(root.path());
        videre::App app(store);
        QWidget window;
        QVBoxLayout layout(&window);
        QLineEdit search;
        layout.addWidget(&search);
        auto *queue = videre::createQueue(app);
        layout.addWidget(queue);
        auto *list = queue->findChild<QListView *>("queueList");
        auto *close = queue->findChild<QAbstractButton *>("queueClose");
        QVERIFY(list && close);
        window.show();
        auto openFromSearch = [&] {
            queue->hide();
            search.setFocus(Qt::ShortcutFocusReason);
            queue->show();
            queue->setFocus(Qt::ShortcutFocusReason);
        };
        openFromSearch();
        QVERIFY(!list->isVisible() && close->isVisible());
        QCOMPARE(window.focusWidget(), close);
        app.playQueue(tracks(), 1);
        openFromSearch();
        QVERIFY(list->isVisible());
        QCOMPARE(window.focusWidget(), list);
        app.clearQueue();
        openFromSearch();
        QVERIFY(!list->isVisible());
        QCOMPARE(window.focusWidget(), close);
    }

    void navigationAndRemoval() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        videre::Store store(root.path());
        videre::App app(store);
        std::unique_ptr<QWidget> queue(videre::createQueue(app));
        auto *list = queue->findChild<QListView *>("queueList");
        auto *remove = queue->findChild<QAbstractButton *>("queueRemove");
        auto *clear = queue->findChild<QAbstractButton *>("queueClear");
        auto *close = queue->findChild<QAbstractButton *>("queueClose");
        QVERIFY(list && remove && clear && close);
        QCOMPARE(list->model()->rowCount(), 0);
        QVERIFY(!remove->isEnabled() && !clear->isEnabled());
        app.playQueue(tracks(), 1);
        queue->resize(232, 340);
        queue->show();
        QVERIFY(queue->minimumSizeHint().width() <= 232);
        auto *model = list->model();
        QCOMPARE(model->rowCount(), 3);
        QCOMPARE(list->currentIndex().row(), 1);
        const auto accessible = model->index(1, 0).data(Qt::AccessibleTextRole).toString();
        QVERIFY(accessible.contains("East") && accessible.contains("1:30"));
        QTest::keyClick(list, Qt::Key_Up);
        QTest::keyClick(list, Qt::Key_Return);
        QCOMPARE(app.currentIndex(), 0);
        QTest::keyClick(list, Qt::Key_Down, Qt::AltModifier);
        QCOMPARE(app.queue()[1].title, "North");
        QCOMPARE(app.currentIndex(), 1);
        QCOMPARE(list->currentIndex().row(), 1);
        QTest::keyClick(list, Qt::Key_Down);
        QTest::keyClick(list, Qt::Key_Delete);
        QCOMPARE(app.queue().size(), 2);
        QCOMPARE(app.queue()[1].title, "North");
        clear->click();
        QVERIFY(app.queue().isEmpty());
        QCOMPARE(model->rowCount(), 0);
        QVERIFY(!remove->isEnabled() && !clear->isEnabled());
        QSignalSpy requested(&app, &videre::App::windowRequested);
        close->click();
        QCOMPARE(requested.size(), 1);
        QCOMPARE(requested.first().first().toString(), "queue");
    }

    void findAndLockQueue() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        videre::Store store(root.path());
        videre::App app(store);
        app.playQueue(tracks(), 1);
        std::unique_ptr<QWidget> queue(videre::createQueue(app));
        auto *list = queue->findChild<QListView *>("queueList");
        auto *find = queue->findChild<QAction *>("queueFind");
        auto *jump = queue->findChild<QAction *>("queueJump");
        auto *lock = queue->findChild<QAction *>("queueLocked");
        auto *autoplay = queue->findChild<QAction *>("autoplayNext");
        auto *clear = queue->findChild<QAbstractButton *>("queueClear");
        QVERIFY(list && find && jump && lock && autoplay && clear);
        find->trigger();
        auto *dialog = queue->findChild<QInputDialog *>();
        QVERIFY(dialog);
        dialog->setTextValue("ARTIST noR");
        dialog->accept();
        QCOMPARE(list->currentIndex().row(), 0);
        QCOMPARE(app.currentIndex(), 1);
        jump->trigger();
        QCOMPARE(list->currentIndex().row(), 1);
        auto *model = list->model();
        std::unique_ptr<QMimeData> drag(model->mimeData({model->index(1, 0)}));
        lock->trigger();
        QVERIFY(store.setting("queueLocked", false).toBool());
        QVERIFY(!clear->isEnabled());
        QTest::keyClick(list, Qt::Key_Up, Qt::AltModifier);
        QTest::keyClick(list, Qt::Key_Delete);
        QVERIFY(!model->dropMimeData(drag.get(), Qt::MoveAction, 3, 0, {}));
        QCOMPARE(app.queue().size(), 3);
        QCOMPARE(app.queue().at(1).title, "East");
        lock->trigger();
        QVERIFY(clear->isEnabled());
        QVERIFY(autoplay->isChecked());
        autoplay->trigger();
        QVERIFY(!store.setting("autoplayNext", true).toBool());
        store.setSetting("autoplayNext", true);
        QVERIFY(autoplay->isChecked());
    }

    void currentRowPausesAndResumes() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        videre::Store store(root.path());
        videre::App app(store);
        app.playQueue(tracks(), 1);
        std::unique_ptr<QWidget> queue(videre::createQueue(app));
        auto *list = queue->findChild<QListView *>("queueList");
        auto *play = queue->findChild<QAbstractButton *>("queuePlay");
        QVERIFY(list && play);
        QSignalSpy paused(&app, &videre::App::pauseRequested);
        QSignalSpy stopped(&app, &videre::App::stopRequested);
        auto state = app.state();
        state.status = videre::PlaybackStatus::Playing;
        app.updateState(state);
        play->click();
        QCOMPARE(paused.size(), 1);
        QVERIFY(paused.takeFirst().first().toBool());
        state.status = videre::PlaybackStatus::Paused;
        app.updateState(state);
        QTest::keyClick(list, Qt::Key_Return);
        QCOMPARE(paused.size(), 1);
        QVERIFY(!paused.takeFirst().first().toBool());
        QVERIFY(stopped.isEmpty());
        QCOMPARE(app.currentIndex(), 1);
    }

    void lyricsFromSelectedSong() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        videre::Store store(root.path());
        videre::App app(store);
        auto items = tracks();
        items.last().kind = videre::Kind::Video;
        app.playQueue(items, 0);
        std::unique_ptr<QWidget> queue(videre::createQueue(app));
        queue->resize(232, 340);
        queue->show();
        auto *list = queue->findChild<QListView *>("queueList");
        QVERIFY(list);
        auto &sources = videre::PlaybackSources::forApp(app);
        QSignalSpy requests(&sources, &videre::PlaybackSources::lyricsRequested);
        auto menuFor = [list](int row) {
            list->setCurrentIndex(list->model()->index(row, 0));
            const auto origin = list->viewport()->mapToGlobal(QPoint{});
            QContextMenuEvent event(QContextMenuEvent::Keyboard, QPoint{}, origin);
            QApplication::sendEvent(list->viewport(), &event);
            return QPointer<QMenu>(list->findChild<QMenu *>());
        };
        auto menu = menuFor(1);
        QVERIFY(menu && menu->isVisible());
        auto *lyrics = menu->findChild<QAction *>("queueLyrics");
        QVERIFY(lyrics && lyrics->isEnabled());
        QVERIFY(requests.isEmpty());
        lyrics->trigger();
        QCOMPARE(requests.count(), 1);
        QCOMPARE(requests.first().first().value<videre::MediaItem>().id, items.at(1).id);
        QCOMPARE(app.currentIndex(), 0);
        menu->close();
        QTRY_VERIFY(menu.isNull());
        menu = menuFor(2);
        QVERIFY(menu && menu->isVisible());
        QVERIFY(!menu->findChild<QAction *>("queueLyrics"));
        QCOMPARE(requests.count(), 1);
        menu->close();
    }

    void downloadUpcomingFollowsDisplayedOrder() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        videre::Store store(root.path());
        videre::App app(store);
        std::unique_ptr<QWidget> queue(videre::createQueue(app));
        auto *options = queue->findChild<QAbstractButton *>("queueOptions");
        auto *menu = queue->findChild<QMenu *>("queueMenu");
        auto *download = queue->findChild<QAction *>("queueDownloadUpcoming");
        QVERIFY(options && menu && download);
        queue->show();
        QSignalSpy windows(&app, &videre::App::windowRequested);
        QSignalSpy resolves(&app, &videre::App::resolveRequested);
        QSignalSpy singles(&app, &videre::App::downloadRequested);
        QSignalSpy batches(&app, &videre::App::downloadBatchRequested);
        int lookups = 0;
        videre::PlaybackSources::forApp(app).download = [&](const videre::MediaItem &) {
            ++lookups;
            return std::optional<videre::MediaItem>{};
        };
        auto items = tracks();
        for (auto &item : items) item.isPublic = true;
        items[1].kind = videre::Kind::Video;
        options->click();
        QVERIFY(menu->isVisible());
        QVERIFY(!download->isEnabled());
        app.enqueue(items);
        app.setShuffle(true);
        QVERIFY(download->isEnabled());
        app.move(2, 0);
        QCOMPARE(app.currentIndex(), 1);
        QVERIFY(!download->isEnabled());
        app.move(0, 2);
        QCOMPARE(app.currentIndex(), 0);
        QVERIFY(download->isEnabled());
        QCoreApplication::processEvents();
        QVERIFY(windows.isEmpty() && resolves.isEmpty() && singles.isEmpty() && batches.isEmpty());
        QCOMPARE(lookups, 0);
        download->trigger();
        QCOMPARE(windows.count(), 1);
        QCOMPARE(windows.takeFirst().first().toString(), "download-upcoming");
        QCOMPARE(app.queue().at(2).id, items.last().id);
        QCOMPARE(app.currentIndex(), 0);
        menu->close();
        store.setSetting("incognito", true);
        options->click();
        QVERIFY(!download->isEnabled());
        store.setSetting("incognito", false);
        options->click();
        QVERIFY(!download->isEnabled());
        app.clearQueue();
        items[0].extra["openedFile"] = true;
        app.enqueue(items);
        QVERIFY(!download->isEnabled());
        QCOMPARE(lookups, 0);
        QVERIFY(resolves.isEmpty() && singles.isEmpty() && batches.isEmpty() && windows.isEmpty());
    }

    void optionalRecommendationsContinueMusic() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        videre::Store store(root.path());
        videre::App app(store);
        std::unique_ptr<QWidget> queue(videre::createQueue(app));
        auto *autoplay = queue->findChild<QAction *>("autoplayNext");
        auto *recommend = queue->findChild<QAction *>("autoplayRecommendations");
        QVERIFY(autoplay && recommend && recommend->isEnabled());
        QVERIFY(!recommend->isChecked());
        recommend->trigger();
        QVERIFY(store.setting("autoplayRecommendations", false).toBool());
        autoplay->trigger();
        QVERIFY(!recommend->isEnabled());
        autoplay->trigger();
        queue.reset(videre::createQueue(app));
        recommend = queue->findChild<QAction *>("autoplayRecommendations");
        QVERIFY(recommend && recommend->isEnabled() && recommend->isChecked());

        auto first = tracks().first();
        first.isPublic = true;
        auto related = tracks().last();
        related.kind = videre::Kind::Video;
        related.author = "Another artist";
        related.authorId = "creator";
        related.isPublic = true;
        connect(&app, &videre::App::resolveRequested, &app,
                [&app, related](quint64 id, const videre::MediaItem &item) {
            videre::Source source;
            source.item = item;
            source.url = QUrl("https://example.invalid/media");
            source.extra["recommendations"] = QJsonArray{related.toJson()};
            emit app.resolved(id, source);
        });
        app.play(first);
        QTRY_VERIFY(!app.source().url.isEmpty());
        auto state = app.state();
        state.status = videre::PlaybackStatus::Playing;
        state.positionMs = state.durationMs;
        app.updateState(state);
        app.finished();
        QCOMPARE(app.queue().size(), 2);
        QCOMPARE(app.state().item.id, related.id);
        QCOMPARE(app.state().item.kind, videre::Kind::Song);
        QCOMPARE(app.state().item.extra["source"].toString(), "autoplay");
    }

    void savedAndSharedQueues() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        videre::Store store(root.path());
        videre::App app(store);
        std::unique_ptr<QWidget> queue(videre::createQueue(app));
        queue->resize(232, 340);
        queue->show();
        auto *options = queue->findChild<QAbstractButton *>("queueOptions");
        QVERIFY(options && options->isVisible() && options->isEnabled());
        QSignalSpy requested(&app, &videre::App::windowRequested);
        options->click();
        auto *menu = options->findChild<QMenu *>("queueMenu");
        QVERIFY(menu && menu->isVisible());
        auto *saved = menu->findChild<QAction *>("savedQueues");
        auto *shared = menu->findChild<QAction *>("shareQueue");
        QVERIFY(saved && saved->isEnabled() && shared);
        saved->trigger();
        QCOMPARE(requested.count(), 1);
        QCOMPARE(requested.takeFirst().first().toString(), "saved-queues");
        app.enqueue(tracks());
        shared->trigger();
        QCOMPARE(requested.count(), 1);
        QCOMPARE(requested.takeFirst().first().toString(), "shared-queue");
        QCOMPARE(app.queue().size(), 3);
    }

    void replacementQueueFollowsPlaybackWhenSelectedTrackChanges() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        videre::Store store(root.path());
        videre::App app(store);
        const auto songs = tracks();
        app.playQueue(songs);
        std::unique_ptr<QWidget> queue(videre::createQueue(app));
        auto *list = queue->findChild<QListView *>("queueList");
        QVERIFY(list);
        list->setCurrentIndex(list->model()->index(2, 0));
        app.enqueue(songs.first());
        QCOMPARE(list->currentIndex().row(), 2);
        app.playQueue({songs.at(1), songs.at(0), songs.at(2)});
        QCOMPARE(list->currentIndex().row(), 2);
        app.playQueue({songs.at(0), songs.at(2), songs.at(1)});
        QCOMPARE(list->currentIndex().row(), 0);
        QVERIFY(list->selectionModel()->isSelected(list->currentIndex()));
        QTest::keyClick(list, Qt::Key_Return);
        QCOMPARE(app.currentIndex(), 0);
        list->setCurrentIndex(list->model()->index(2, 0));
        app.playQueue({songs.at(1), songs.at(2)});
        QCOMPARE(list->currentIndex().row(), 0);
    }

    void renamingDuplicateWhileLoadingKeepsSelection() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        videre::Store store(root.path());
        videre::App app(store);
        app.setLocalValidator([](const videre::MediaItem &) { return true; });
        auto song = tracks().first();
        song.kind = videre::Kind::LocalAudio;
        song.url = QUrl::fromLocalFile(root.filePath("old.flac"));
        song.extra["libraryPath"] = true;
        app.playQueue({song, song});
        std::unique_ptr<QWidget> queue(videre::createQueue(app));
        auto *list = queue->findChild<QListView *>("queueList");
        QVERIFY(list);
        list->setCurrentIndex(list->model()->index(1, 0));
        auto renamed = song;
        renamed.id = "renamed";
        renamed.url = QUrl::fromLocalFile(root.filePath("new.flac"));
        app.replaceLocalFile(song.url, renamed);
        QCOMPARE(app.queue().at(1).url, renamed.url);
        QCOMPARE(list->currentIndex().row(), 1);
    }

    void resolvedMetadataKeepsSelection() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        videre::Store store(root.path());
        videre::App app(store);
        connect(&app, &videre::App::resolveRequested, &app,
                [&app](quint64 id, const videre::MediaItem &item) {
            videre::Source source;
            source.item = item;
            source.item.title = "Updated title";
            source.url = QUrl("https://example.invalid/media");
            emit app.resolved(id, source);
        });
        app.playQueue(tracks(), 1);
        std::unique_ptr<QWidget> queue(videre::createQueue(app));
        auto *list = queue->findChild<QListView *>("queueList");
        QVERIFY(list);
        auto *model = list->model();
        QSignalSpy resets(model, &QAbstractItemModel::modelReset);
        list->setCurrentIndex(model->index(2, 0));
        QTRY_COMPARE(app.queue().at(1).title, "Updated title");
        QCOMPARE(model->index(1, 0).data().toString(), "Updated title");
        QCOMPARE(list->currentIndex().row(), 2);
        QCOMPARE(resets.size(), 0);
    }

    void changesOnlyActiveRowsOnPlayback() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        videre::Store store(root.path());
        store.setSetting("rememberQueue", false);
        videre::App app(store);
        auto entries = tracks();
        while (entries.size() < 5000)
            entries.append(entries.first());
        app.playQueue(entries);
        std::unique_ptr<QWidget> queue(videre::createQueue(app));
        auto *list = queue->findChild<QListView *>("queueList");
        QVERIFY(list);
        auto *model = list->model();
        QSignalSpy resets(model, &QAbstractItemModel::modelReset);
        QSignalSpy changed(model, &QAbstractItemModel::dataChanged);
        app.playIndex(4999);
        QCOMPARE(model->rowCount(), 5000);
        QCOMPARE(list->currentIndex().row(), 4999);
        QCOMPARE(resets.size(), 0);
        QCOMPARE(changed.size(), 2);
        QCOMPARE(changed.at(0).first().toModelIndex().row(), 0);
        QCOMPARE(changed.at(1).first().toModelIndex().row(), 4999);
    }

    void removeDuplicateSongsAndUndo() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        videre::Store store(root.path());
        videre::App app(store);
        connect(&app, &videre::App::resolveRequested, &app, [&app](quint64 id, const videre::MediaItem &item) {
            videre::Source source;
            source.item = item;
            if (item.id == "West") source.item.title = "Updated title";
            source.url = QUrl("https://example.invalid/media");
            emit app.resolved(id, source);
        });
        const auto songs = tracks();
        const videre::Items original{songs[0], songs[1], songs[0], songs[2], songs[0]};
        app.playQueue(original, 2);
        QTRY_COMPARE(app.source().item.id, "North");
        auto state = app.state();
        state.status = videre::PlaybackStatus::Playing;
        state.positionMs = 5200;
        app.updateState(state);
        std::unique_ptr<QWidget> queue(videre::createQueue(app));
        auto *list = queue->findChild<QListView *>("queueList");
        auto *undo = queue->findChild<QAction *>("queueUndo");
        QVERIFY(list && undo && !undo->isEnabled());
        queue->show();
        QCOMPARE(list->selectionMode(), QAbstractItemView::ExtendedSelection);
        for (int row : {0, 2, 4})
            list->selectionModel()->select(list->model()->index(row, 0), QItemSelectionModel::Select);
        QSignalSpy changes(&app, &videre::App::queueChanged);
        QSignalSpy stops(&app, &videre::App::stopRequested);
        QSignalSpy resolves(&app, &videre::App::resolveRequested);
        QTest::keyClick(list, Qt::Key_Delete);
        auto *box = queue->findChild<QMessageBox *>("queueRemoveConfirm");
        QVERIFY(box && box->isVisible() && box->button(QMessageBox::Yes) && box->button(QMessageBox::Cancel));
        QVERIFY(changes.isEmpty());
        box->button(QMessageBox::Yes)->click();
        QCoreApplication::processEvents();
        QCOMPARE(changes.size(), 1);
        QVERIFY(stops.isEmpty() && resolves.isEmpty() && undo->isEnabled());
        QCOMPARE(app.queue().size(), 3);
        QCOMPARE(app.queue().first().id, "East");
        QCOMPARE(app.queue().last().id, "West");
        QCOMPARE(app.currentIndex(), 1);
        QVERIFY(list->model()->index(1, 0).data(Qt::UserRole).toBool());
        QCOMPARE(app.state().positionMs, 5200);
        app.next();
        QTRY_COMPARE(app.source().item.id, "West");
        changes.clear();
        stops.clear();
        resolves.clear();
        QVERIFY(undo->isEnabled());
        QTest::keyClick(list, Qt::Key_Z, Qt::ControlModifier);
        QCoreApplication::processEvents();
        QCOMPARE(changes.size(), 1);
        QVERIFY(stops.isEmpty() && resolves.isEmpty() && !undo->isEnabled());
        QCOMPARE(app.queue().size(), original.size());
        auto restored = original;
        restored[3].title = "Updated title";
        for (int i = 0; i < restored.size(); ++i)
            QCOMPARE(app.queue().at(i).toJson(), restored.at(i).toJson());
        QCOMPARE(app.currentIndex(), 3);
        QCOMPARE(app.state().item.id, "West");
    }

    void rejectStaleQueueEdits_data() {
        QTest::addColumn<QString>("change");
        for (const auto *change : {"reorder", "replacement", "reuse", "lock", "privacy", "profile"})
            QTest::newRow(change) << QString(change);
    }

    void rejectStaleQueueEdits() {
        QFETCH(QString, change);
        QTemporaryDir root;
        QVERIFY(root.isValid());
        videre::Store store(root.path());
        videre::App app(store);
        app.enqueue(tracks() + tracks());
        std::unique_ptr<QWidget> queue(videre::createQueue(app));
        auto *list = queue->findChild<QListView *>("queueList");
        auto *remove = queue->findChild<QAbstractButton *>("queueRemove");
        auto *undo = queue->findChild<QAction *>("queueUndo");
        QVERIFY(list && remove && undo);
        queue->show();
        list->selectionModel()->setCurrentIndex(list->model()->index(2, 0), QItemSelectionModel::ClearAndSelect);
        QCOMPARE(list->selectionModel()->selectedRows().size(), 1);
        remove->click();
        QCOMPARE(app.queue().size(), 5);
        QVERIFY(undo->isEnabled());
        list->selectAll();
        remove->click();
        QPointer<QMessageBox> box = queue->findChild<QMessageBox *>("queueRemoveConfirm");
        QVERIFY(box && box->isVisible());
        if (change == "reorder") app.move(1, 2);
        else if (change == "replacement") app.playQueue(tracks(), 1);
        else if (change == "reuse") app.playQueue(app.queue(), 1);
        else if (change == "lock") store.setSetting("queueLocked", true);
        else if (change == "privacy") store.setSetting("incognito", true);
        else QVERIFY(store.switchProfile(store.addProfile("Other")));
        QTRY_VERIFY(!box || !box->isVisible());
        QVERIFY(!undo->isEnabled());
    }

    void dragMoveAndStaleDrop() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        videre::Store store(root.path());
        videre::App app(store);
        app.playQueue(tracks(), 1);
        std::unique_ptr<QWidget> queue(videre::createQueue(app));
        auto *list = queue->findChild<QListView *>("queueList");
        QVERIFY(list);
        auto *model = list->model();
        list->setCurrentIndex(model->index(0, 0));
        std::unique_ptr<QMimeData> data(model->mimeData({model->index(0, 0)}));
        QVERIFY(data);
        QVERIFY(model->dropMimeData(data.get(), Qt::MoveAction, 3, 0, {}));
        QCOMPARE(app.queue().last().title, "North");
        QCOMPARE(app.currentIndex(), 0);
        QCOMPARE(list->currentIndex().row(), 2);
        QVERIFY(!model->dropMimeData(data.get(), Qt::MoveAction, 2, 0, {}));
        QCOMPARE(app.queue().first().title, "East");
    }
};

}

QTEST_MAIN(QueueTest)
#include "queue_test.moc"
