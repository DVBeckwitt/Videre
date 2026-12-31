#include "FileRevision.h"
#include "LibraryMedia.h"
#include "LibraryWidget.h"
#include "MusicMetadata.h"
#include "core/modules.h"

#include <QApplication>
#include <QDialogButtonBox>
#include <QLineEdit>
#include <QMessageBox>
#include <QPlainTextEdit>
#include <QPointer>
#include <QProgressDialog>
#include <QPushButton>
#include <QScopeGuard>
#include <QSemaphore>
#include <QSignalSpy>
#include <QTableView>
#include <QTemporaryDir>
#include <QTest>
#include <QThreadPool>
#include <QTimer>
#include <functional>
#include <memory>
#include <utility>

namespace videre::library {
namespace {

QByteArray silentFrames() {
    return (QByteArray::fromHex("fffb9000") + QByteArray(413, '\0')).repeated(40);
}

QByteArray taggedMp3(const QByteArray &title, int number) {
    const auto size = [](qsizetype length) {
        QByteArray bytes(4, '\0');
        for (int i = 3; i >= 0; --i) {
            bytes[i] = char(length & 127);
            length >>= 7;
        }
        return bytes;
    };
    const auto text = [&](const QByteArray &key, const QByteArray &value) {
        return key + size(value.size() + 1) + QByteArray("\0\0\3", 3) + value;
    };
    const auto fields = text("TIT2", title) + text("TPE1", "First artist") + text("TALB", "Original") +
                        text("TRCK", QByteArray::number(number) + "/2") + text("TPOS", "1/1");
    return QByteArray("ID3\4\0\0", 6) + size(fields.size()) + fields + silentFrames();
}

bool writeFile(const QString &path, const QByteArray &bytes) {
    QFile file(path);
    return file.open(QIODevice::WriteOnly) && file.write(bytes) == bytes.size() && file.flush();
}

QByteArray contents(const QString &path) {
    QFile file(path);
    return file.open(QIODevice::ReadOnly) ? file.readAll() : QByteArray{};
}

}

class AlbumBatchTest final : public QObject {
    Q_OBJECT
    std::unique_ptr<QTemporaryDir> dir;
    std::unique_ptr<Store> store;
    std::unique_ptr<App> app;
    std::unique_ptr<LibraryWidget> widget;
    Tracks songs;
    Track nonMp3;

    QAbstractItemModel *openLibrary() {
        widget.reset();
        app.reset();
        store.reset();
        store = std::make_unique<Store>(dir->filePath("profile"));
        app = std::make_unique<App>(*store);
        Views views;
        installLibrary(*app, views);
        widget.reset(qobject_cast<LibraryWidget *>(views.localMusic));
        auto *table = widget ? widget->findChild<QTableView *>("musicTable") : nullptr;
        return table ? table->model() : nullptr;
    }

    template <class Action> void withEditor(const Tracks &selection, Action action) {
        QObject context;
        bool opened = false;
        QTimer::singleShot(0, &context, [&] {
            QPointer<QDialog> dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            QVERIFY(dialog);
            const auto close = qScopeGuard([&] {
                if (dialog && dialog->isVisible())
                    dialog->reject();
            });
            QCOMPARE(dialog->objectName(), "albumTagsDialog");
            auto *rows = dialog->findChild<QTableView *>("albumRows");
            auto *review = dialog->findChild<QPushButton *>("albumReview");
            auto *apply = dialog->findChild<QPushButton *>("albumApply");
            QVERIFY(rows && rows->model() && review && apply);
            QCOMPARE(rows->model()->rowCount(), 2);
            opened = true;
            action(*dialog, *rows->model(), *review, *apply);
        });
        emit widget->editAlbumRequested(selection);
        QVERIFY(opened);
    }

    void edit(const Tracks &selection, const std::function<void(QDialog &, QPushButton &)> &reviewed) {
        withEditor(selection, [&](QDialog &dialog, QAbstractItemModel &, QPushButton &review, QPushButton &apply) {
            const std::pair<const char *, const char *> fields[]{
                {"albumTitle", "Shared album"}, {"albumArtist", "Duo"}, {"albumAlbumArtist", "Ensemble"},
                {"albumGenre", "Folk"}, {"albumDate", "2024-02-29"}};
            for (const auto &[name, value] : fields) {
                auto *input = dialog.findChild<QLineEdit *>(name);
                QVERIFY(input);
                input->setText(value);
            }
            QVERIFY(review.isEnabled());
            review.click();
            QVERIFY(apply.isEnabled());
            reviewed(dialog, apply);
        });
    }

  public:
    static void initMain() {
        QCoreApplication::setAttribute(Qt::AA_DontUseNativeDialogs);
    }

  private slots:
    void init() {
        dir = std::make_unique<QTemporaryDir>();
        QVERIFY(dir->isValid());
        const auto folder = dir->filePath("music");
        QVERIFY(QDir().mkpath(folder));
        const auto first = folder + "/01 start.mp3";
        const auto second = folder + "/02 end.MP3";
        const auto flac = folder + "/03 silent.flac";
        QVERIFY(writeFile(first, taggedMp3("Start", 1)));
        QVERIFY(writeFile(second, taggedMp3("End", 2)));
        const auto silentFlac = QByteArray::fromHex(
            "664c6143800000220190019000001000001001f402f0000001906ad00f47d8ad4f12005b22b2caa48f78"
            "fff8741800018f43000000000000f154");
        QVERIFY(writeFile(flac, silentFlac));
        for (const auto &path : {first, second, flac}) {
            auto track = readMetadata(path);
            QVERIFY(track);
            track->root = folder;
            songs.append(*track);
        }
        nonMp3 = songs.takeLast();
        auto *model = openLibrary();
        QVERIFY(model);
        emit widget->addFolderRequested(folder);
        QTRY_COMPARE(model->rowCount(), 3);
    }

    void cleanup() {
        widget.reset();
        app.reset();
        store.reset();
        dir.reset();
        songs.clear();
    }

    void sharedTagsUpdatePlaybackAndCollections() {
        const auto first = localItem(songs.first());
        const auto second = localItem(songs.last());
        store->replace("playlist:Repeats", {second, first, second});
        store->save("favorites", second);
        QSignalSpy plays(app.get(), &App::playRequested);
        app->playQueue({first, second});
        QTRY_COMPARE(plays.size(), 1);
        auto state = app->state();
        state.status = PlaybackStatus::Playing;
        state.positionMs = 120;
        app->updateState(state);
        QSignalSpy notices(app.get(), &App::notification);
        edit({songs.first(), songs.last(), songs.first(), nonMp3},
             [](QDialog &, QPushButton &apply) { apply.click(); });
        QTRY_VERIFY(!notices.isEmpty() && notices.last().first().toString().startsWith("Updated 2 MP3"));
        QCOMPARE(app->queue().size(), 2);
        QVERIFY(!widget->findChild<QDialog *>("albumEditResults"));
        QCOMPARE(plays.size(), 1);
        QVERIFY(fileRevision(nonMp3.path) == nonMp3.revision);
        for (int i = 0; i < songs.size(); ++i) {
            const auto &old = songs.at(i);
            const auto updated = readMetadata(old.path);
            QVERIFY(updated);
            QCOMPARE(updated->album, "Shared album");
            QCOMPARE(updated->artist, "Duo");
            QCOMPARE(updated->albumArtist, "Ensemble");
            QCOMPARE(updated->genre, "Folk");
            QCOMPARE(updated->date, "2024-02-29");
            QCOMPARE(updated->title, old.title);
            QCOMPARE(updated->trackNumber, i + 1);
            QCOMPARE(updated->discNumber, 1);
            QVERIFY(contents(old.path).endsWith(silentFrames()));
            QVERIFY(!matchesFile(localItem(old), {old.root}));
            const auto &queued = app->queue().at(i);
            QCOMPARE(queued.id, localId(old));
            QCOMPARE(queued.album, updated->album);
            QVERIFY(matchesFile(queued, {old.root}));
        }
        QCOMPARE(app->source().item.id, first.id);
        QCOMPARE(app->state().positionMs, 120);
        const auto beforePause = store->items("history");
        QCOMPARE(beforePause.size(), 1);
        QCOMPARE(beforePause.first().album, "Shared album");
        QVERIFY(matchesFile(beforePause.first(), {songs.first().root}));
        state = app->state();
        state.status = PlaybackStatus::Paused;
        state.positionMs = 340;
        app->updateState(state);
        const auto history = store->items("history");
        const auto favorites = store->items("favorites");
        const auto playlist = store->items("playlist:Repeats");
        QCOMPARE(history.size(), 1);
        QCOMPARE(history.first().extra.value("positionMs").toInteger(), 340);
        QCOMPARE(favorites.size(), 1);
        QCOMPARE(playlist.size(), 3);
        QCOMPARE(playlist.first().id, second.id);
        QCOMPARE(playlist.at(1).id, first.id);
        QCOMPARE(playlist.last().id, second.id);
        for (const auto &item : {app->source().item, state.item, history.first(), favorites.first(),
                                 playlist.first(), playlist.at(1), playlist.last()}) {
            QCOMPARE(item.album, "Shared album");
            QCOMPARE(item.author, "Duo");
            QVERIFY(matchesFile(item, {songs.first().root}));
        }
        app->next();
        QTRY_COMPARE(plays.size(), 2);
        QCOMPARE(app->source().item.id, second.id);
    }

    void duplicatePlaylistResumeSurvivesTagEdits() {
        auto first = localItem(songs.first());
        first.extra["playlistId"] = "local:repeat";
        first.extra["playlistTitle"] = "Repeat";
        first.extra["playlistOccurrence"] = 0;
        auto repeated = first;
        repeated.extra["playlistOccurrence"] = 1;
        const auto playlist = QStringLiteral("playlist:Repeat");
        store->replace(playlist, {first, localItem(songs.last()), repeated});
        QSignalSpy started(app.get(), &App::playRequested);
        app->playQueue(store->items(playlist), 2);
        QTRY_COMPARE(started.size(), 1);
        auto state = app->state();
        state.status = PlaybackStatus::Playing;
        app->updateState(state);
        state.status = PlaybackStatus::Paused;
        state.positionMs = 340;
        app->updateState(state);
        QSignalSpy notices(app.get(), &App::notification);
        edit(songs, [](QDialog &, QPushButton &apply) { apply.click(); });
        QTRY_VERIFY(!notices.isEmpty() && notices.last().first().toString().startsWith("Updated 2 MP3"));
        QVERIFY(!matchesFile(repeated, {songs.first().root}));
        auto *library = openLibrary();
        QVERIFY(library);
        QTRY_COMPARE(library->rowCount(), 3);
        for (const auto &rows : {store->items(playlist), app->queue()}) {
            QCOMPARE(rows.size(), 3);
            QCOMPARE(rows.first().extra.value("playlistOccurrence").toInt(-1), 0);
            QCOMPARE(rows.last().extra.value("playlistOccurrence").toInt(-1), 1);
            QCOMPARE(rows.first().id, first.id);
            QCOMPARE(rows.last().id, first.id);
            QVERIFY(matchesFile(rows.first(), {songs.first().root}));
            QVERIFY(matchesFile(rows.last(), {songs.first().root}));
        }
        QCOMPARE(app->currentIndex(), 2);
        QCOMPARE(app->state().positionMs, 340);
        QSignalSpy resumed(app.get(), &App::playRequested);
        QSignalSpy network(app.get(), &App::resolveRequested);
        app->playIndex(app->currentIndex());
        QTRY_COMPARE(resumed.size(), 1);
        QCOMPARE(resumed.first().at(1).toLongLong(), 340);
        QCOMPARE(app->source().url, repeated.url);
        QCOMPARE(app->source().item.extra.value("playlistOccurrence").toInt(-1), 1);
        QCOMPARE(network.size(), 0);
    }

    void totalsSurviveWarmRestart() {
        auto *library = openLibrary();
        QVERIFY(library);
        QTRY_COMPARE(library->rowCount(), 3);
        QSignalSpy refreshed(library, &QAbstractItemModel::modelReset);
        QSignalSpy notices(app.get(), &App::notification);
        const auto checkPositions = [](QAbstractItemModel &rows, int trackTotal, int discTotal) {
            for (int i = 0; i < rows.rowCount(); ++i) {
                QCOMPARE(rows.index(i, 2).data(Qt::EditRole).toInt(), i + 1);
                QCOMPARE(rows.index(i, 3).data(Qt::EditRole).toInt(), 1);
                QCOMPARE(rows.index(i, 4).data(Qt::EditRole).toInt(), trackTotal);
                QCOMPARE(rows.index(i, 5).data(Qt::EditRole).toInt(), discTotal);
            }
        };
        for (auto &song : songs) {
            song.trackTotal = 0;
            song.discTotal = 0;
        }
        withEditor(songs, [&](QDialog &, QAbstractItemModel &rows, QPushButton &review, QPushButton &apply) {
            checkPositions(rows, 2, 1);
            for (int i = 0; i < rows.rowCount(); ++i) {
                QVERIFY(rows.setData(rows.index(i, 4), 12, Qt::EditRole));
                QVERIFY(rows.setData(rows.index(i, 5), 3, Qt::EditRole));
            }
            QVERIFY(review.isEnabled());
            review.click();
            QVERIFY(apply.isEnabled());
            apply.click();
        });
        QTRY_VERIFY(!notices.isEmpty() && notices.last().first().toString().startsWith("Updated 2 MP3"));
        QTRY_VERIFY(!refreshed.isEmpty());
        for (auto &song : songs) {
            const auto updated = readMetadata(song.path);
            QVERIFY(updated);
            QCOMPARE(updated->trackNumber, song.trackNumber);
            QCOMPARE(updated->discNumber, song.discNumber);
            QCOMPARE(updated->trackTotal, 12);
            QCOMPARE(updated->discTotal, 3);
            QCOMPARE(updated->album, song.album);
            song.revision = updated->revision;
        }
        library = openLibrary();
        QVERIFY(library);
        QTRY_COMPARE(library->rowCount(), 3);
        withEditor(songs, [&](QDialog &dialog, QAbstractItemModel &rows, QPushButton &, QPushButton &) {
            checkPositions(rows, 12, 3);
            dialog.reject();
        });
    }

    void editsDoNotAdoptAnotherRecordingAtTheSamePath() {
        const auto previous = localItem(songs.first());
        app->enqueue(previous);
        QVERIFY(writeFile(songs.first().path, taggedMp3("Other recording", 1)));
        const auto current = readMetadata(songs.first().path);
        QVERIFY(current);
        songs.first() = *current;
        songs.first().root = songs.last().root;
        const auto replacement = localItem(songs.first());
        QVERIFY(!matchesFile(previous, {songs.first().root}));
        store->replace("playlist:Mixed", {previous, replacement, localItem(songs.last())});
        auto *library = openLibrary();
        QVERIFY(library);
        QTRY_COMPARE(library->rowCount(), 3);
        QSignalSpy notices(app.get(), &App::notification);
        edit(songs, [](QDialog &, QPushButton &apply) { apply.click(); });
        QTRY_VERIFY(!notices.isEmpty() && notices.last().first().toString().startsWith("Updated 2 MP3"));
        library = openLibrary();
        QVERIFY(library);
        QTRY_COMPARE(library->rowCount(), 3);
        const auto rows = store->items("playlist:Mixed");
        QCOMPARE(rows.size(), 3);
        QCOMPARE(rows.first().toJson(), previous.toJson());
        QCOMPARE(app->queue().size(), 1);
        QCOMPARE(app->queue().first().toJson(), previous.toJson());
        for (const auto &item : {rows.at(1), rows.at(2)}) {
            QCOMPARE(item.album, "Shared album");
            QVERIFY(matchesFile(item, {songs.first().root}));
        }
    }

    void changedDuringReviewIsSkipped() {
        const auto replacement = taggedMp3("Externally replaced", 2);
        std::optional<FileRevision> revision;
        edit(songs, [&](QDialog &, QPushButton &apply) {
            QVERIFY(writeFile(songs.last().path, replacement));
            revision = fileRevision(songs.last().path);
            QVERIFY(revision && revision != songs.last().revision);
            apply.click();
        });
        QTRY_VERIFY(widget->findChild<QMessageBox *>("albumEditResults"));
        auto *results = widget->findChild<QMessageBox *>("albumEditResults");
        QVERIFY(results->detailedText().contains(QFileInfo(songs.last().path).fileName()));
        results->accept();
        QVERIFY(fileRevision(songs.last().path) == revision);
        QCOMPARE(contents(songs.last().path), replacement);
        const auto first = readMetadata(songs.first().path);
        QVERIFY(first);
        QCOMPARE(first->album, "Shared album");
    }

    void unapprovedWritesAreBlocked_data() {
        QTest::addColumn<bool>("switchProfile");
        QTest::newRow("decline review") << false;
        QTest::newRow("profile changed during review") << true;
    }

    void unapprovedWritesAreBlocked() {
        QFETCH(bool, switchProfile);
        edit(songs, [&](QDialog &dialog, QPushButton &apply) {
            if (!switchProfile) {
                dialog.reject();
                return;
            }
            QPointer<QPushButton> button(&apply);
            QVERIFY(store->switchProfile(store->addProfile("Other")));
            if (button && button->isVisible())
                button->click();
        });
        QVERIFY(QThreadPool::globalInstance()->waitForDone(5000));
        QCoreApplication::sendPostedEvents();
        QVERIFY(!widget->findChild<QProgressDialog *>("albumEditProgress"));
        for (const auto &track : songs)
            QVERIFY(fileRevision(track.path) == track.revision);
    }

    void stopBeforeQueuedWorkerRuns() {
        auto *pool = QThreadPool::globalInstance();
        QVERIFY(pool->waitForDone(5000));
        {
            const int previous = pool->maxThreadCount();
            QSemaphore occupied;
            QSemaphore resume;
            const auto restore = qScopeGuard([&] {
                resume.release();
                pool->waitForDone();
                pool->setMaxThreadCount(previous);
            });
            pool->setMaxThreadCount(1);
            pool->start([&] {
                occupied.release();
                resume.acquire();
            });
            QTRY_COMPARE(occupied.available(), 1);
            edit(songs, [](QDialog &, QPushButton &apply) { apply.click(); });
            QCoreApplication::sendPostedEvents(nullptr, QEvent::MetaCall);
            auto *progress = widget->findChild<QProgressDialog *>("albumEditProgress");
            QVERIFY(progress);
            auto *stop = progress->findChild<QPushButton *>();
            QVERIFY(stop && stop->isEnabled());
            stop->click();
        }
        QTRY_VERIFY(widget->findChild<QMessageBox *>("albumEditResults"));
        widget->findChild<QMessageBox *>("albumEditResults")->accept();
        for (const auto &track : songs)
            QVERIFY(fileRevision(track.path) == track.revision);
    }

    void switchAfterCommitBeforeDelivery_data() {
        QTest::addColumn<bool>("close");
        QTest::newRow("switch profile") << false;
        QTest::newRow("close library") << true;
    }

    void switchAfterCommitBeforeDelivery() {
        QFETCH(bool, close);
        const auto original = store->profileId();
        const auto alternate = store->addProfile("Other");
        const auto first = localItem(songs.first());
        const auto second = localItem(songs.last());
        store->save("favorites", first);
        app->playQueue({first, second});
        QTRY_COMPARE(app->source().url, first.url);
        edit(songs, [](QDialog &, QPushButton &apply) { apply.click(); });
        QCoreApplication::sendPostedEvents(nullptr, QEvent::MetaCall);
        QVERIFY(QThreadPool::globalInstance()->waitForDone(5000));
        const auto saved = readMetadata(songs.first().path);
        QVERIFY(saved);
        QCOMPARE(saved->album, "Shared album");
        QCOMPARE(app->source().item.album, "Original");
        if (close) {
            widget.reset();
            QCOMPARE(app->queue().size(), 2);
            QVERIFY(matchesFile(app->queue().first(), {songs.first().root}));
            auto *model = openLibrary();
            QVERIFY(model);
            QTRY_COMPARE(model->rowCount(), 3);
        } else {
            QVERIFY(store->switchProfile(alternate));
            QTRY_VERIFY(!widget->findChild<QProgressDialog *>("albumEditProgress"));
            QVERIFY(!widget->findChild<QMessageBox *>("albumEditResults"));
            QVERIFY(app->queue().isEmpty());
            QVERIFY(store->items("playbackQueue").isEmpty());
            QVERIFY(store->items("favorites").isEmpty());
            QVERIFY(store->switchProfile(original));
        }
        const auto favorites = store->items("favorites");
        QCOMPARE(favorites.size(), 1);
        QCOMPARE(app->queue().size(), 2);
        for (const auto &item : {favorites.first(), app->queue().first()}) {
            QCOMPARE(item.id, first.id);
            QCOMPARE(item.album, "Shared album");
            QVERIFY(matchesFile(item, {songs.first().root}));
        }
        QCOMPARE(app->queue().last().id, second.id);
        QVERIFY(matchesFile(app->queue().last(), {songs.last().root}));
        QVERIFY(matchesFile(second, {songs.last().root}));
        app->playIndex(0);
        QTRY_COMPARE(app->source().url, first.url);
        QCOMPARE(app->source().item.album, "Shared album");
    }

    void interruptSingleEdit_data() {
        QTest::addColumn<QString>("action");
        QTest::addColumn<bool>("queued");
        QTest::addColumn<bool>("close");
        for (const auto *action : {"title", "rename", "lyrics"}) {
            QTest::addRow("%s queued switch", action) << QString(action) << true << false;
            QTest::addRow("%s committed switch", action) << QString(action) << false << false;
            QTest::addRow("%s queued close", action) << QString(action) << true << true;
            QTest::addRow("%s committed close", action) << QString(action) << false << true;
        }
    }

    void interruptSingleEdit() {
        QFETCH(QString, action);
        QFETCH(bool, queued);
        QFETCH(bool, close);
        const auto original = store->profileId();
        const auto alternate = store->addProfile("Other");
        const auto track = songs.first();
        const auto first = localItem(track);
        const auto renamed = track.root + "/Renamed.mp3";
        const auto destination = action == "rename" ? renamed : track.path;
        store->save("favorites", first);
        store->replace("playlist:Repeat", {first, first});
        store->setSetting("music-lyrics-timing-" + first.id, 125);
        app->play(first);
        QTRY_COMPARE(app->source().url, first.url);
        QPushButton *embed = nullptr;
        if (action == "lyrics") {
            emit widget->lyricsRequested(track);
            QTRY_VERIFY(widget->findChild<QPushButton *>("embedLyrics"));
            embed = widget->findChild<QPushButton *>("embedLyrics");
            auto *editor = widget->findChild<QPlainTextEdit *>("lyricsEditor");
            QVERIFY(editor && embed->isEnabled());
            editor->setPlainText("Generated lyrics");
        }
        auto *pool = QThreadPool::globalInstance();
        QVERIFY(pool->waitForDone(5000));
        {
            const int previous = pool->maxThreadCount();
            QSemaphore occupied;
            QSemaphore resume;
            const auto restore = qScopeGuard([&] {
                resume.release();
                pool->waitForDone();
                pool->setMaxThreadCount(previous);
            });
            if (queued) {
                pool->setMaxThreadCount(1);
                pool->start([&] {
                    occupied.release();
                    resume.acquire();
                });
                QTRY_COMPARE(occupied.available(), 1);
            }
            QObject context;
            bool submitted = false;
            QTimer::singleShot(0, &context, [&] {
                QPointer<QDialog> dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
                QVERIFY(dialog);
                const auto dismiss = qScopeGuard([&] {
                    if (dialog && dialog->isVisible())
                        dialog->reject();
                });
                if (action == "lyrics") {
                    auto *box = qobject_cast<QMessageBox *>(dialog.data());
                    QVERIFY(box && box->button(QMessageBox::Yes));
                    box->button(QMessageBox::Yes)->click();
                } else {
                    auto *input = action == "rename" ? dialog->findChild<QLineEdit *>()
                                                      : dialog->findChild<QLineEdit *>("songTitle");
                    auto *buttons = dialog->findChild<QDialogButtonBox *>();
                    QVERIFY(input && buttons);
                    input->setText(action == "rename" ? "Renamed" : "Updated title");
                    auto *save = buttons->button(QDialogButtonBox::Save);
                    QVERIFY(save && save->isEnabled());
                    save->click();
                }
                submitted = true;
            });
            if (embed)
                embed->click();
            else if (action == "rename")
                emit widget->renameRequested(track);
            else
                emit widget->editRequested(track);
            QVERIFY(submitted);
            if (!queued) {
                QVERIFY(pool->waitForDone(5000));
                QVERIFY(fileRevision(destination) != track.revision);
                QVERIFY(!matchesFile(store->items("favorites").first(), {track.root}));
            }
            if (close)
                widget.reset();
            else
                QVERIFY(store->switchProfile(alternate));
        }
        if (close) {
            QCOMPARE(app->queue().size(), 1);
            QVERIFY(matchesFile(app->queue().first(), {track.root}));
        } else {
            QCoreApplication::sendPostedEvents();
            QVERIFY(store->items("favorites").isEmpty());
            QVERIFY(store->items("playlist:Repeat").isEmpty());
            QVERIFY(app->queue().isEmpty());
            QVERIFY(store->switchProfile(original));
        }
        auto *library = openLibrary();
        QVERIFY(library);
        QTRY_COMPARE(library->rowCount(), 3);
        const auto saved = readMetadata(queued ? track.path : destination);
        QVERIFY(saved);
        if (queued) {
            QVERIFY(saved->revision == track.revision);
            QVERIFY(!QFile::exists(renamed));
        } else if (action == "rename") {
            QVERIFY(!QFile::exists(track.path));
            QVERIFY(!store->setting("music-lyrics-timing-" + first.id).isValid());
        } else if (action == "lyrics") {
            QCOMPARE(readEmbeddedLyrics(*saved), "Generated lyrics");
        } else {
            QCOMPARE(saved->title, "Updated title");
        }
        QCOMPARE(store->setting("music-lyrics-timing-" + localId(*saved)).toInt(), 125);
        const auto favorites = store->items("favorites");
        const auto playlist = store->items("playlist:Repeat");
        QCOMPARE(favorites.size(), 1);
        QCOMPARE(playlist.size(), 2);
        QCOMPARE(app->queue().size(), 1);
        for (const auto &item : {favorites.first(), playlist.first(), playlist.last(), app->queue().first()}) {
            QCOMPARE(item.id, localId(*saved));
            QCOMPARE(item.title, saved->title);
            QVERIFY(matchesFile(item, {track.root}));
        }
    }

    void stopAfterFirstWritePreservesNextSong_data() {
        QTest::addColumn<bool>("switchProfile");
        QTest::newRow("stop progress") << false;
        QTest::newRow("switch active profile") << true;
    }

    void stopAfterFirstWritePreservesNextSong() {
        QFETCH(bool, switchProfile);
        const auto original = store->profileId();
        const auto alternate = switchProfile ? store->addProfile("Other") : QString{};
        store->save("favorites", localItem(songs.first()));
        app->play(localItem(songs.first()));
        QTRY_COMPARE(app->source().url.toLocalFile(), songs.first().path);
        QObject context;
        bool stopped = false;
        connect(app.get(), &App::stateChanged, &context, [&](const PlayerState &state) {
            if (stopped || state.item.album != "Shared album")
                return;
            stopped = true;
            if (switchProfile) {
                QMetaObject::invokeMethod(&context, [&] { QVERIFY(store->switchProfile(alternate)); },
                                          Qt::QueuedConnection);
                return;
            }
            auto *progress = widget->findChild<QProgressDialog *>("albumEditProgress");
            QVERIFY(progress);
            auto *stop = progress->findChild<QPushButton *>();
            QVERIFY(stop && stop->isEnabled());
            stop->click();
        });
        edit(songs, [](QDialog &, QPushButton &apply) { apply.click(); });
        QTRY_VERIFY(stopped);
        if (switchProfile) {
            QTRY_COMPARE(store->profileId(), alternate);
            QTRY_VERIFY(!widget->findChild<QProgressDialog *>("albumEditProgress"));
            QVERIFY(!widget->findChild<QMessageBox *>("albumEditResults"));
            QVERIFY(app->queue().isEmpty());
            QVERIFY(store->items("history").isEmpty());
            QVERIFY(store->items("favorites").isEmpty());
            QVERIFY(store->switchProfile(original));
        } else {
            QTRY_VERIFY(widget->findChild<QMessageBox *>("albumEditResults"));
            widget->findChild<QMessageBox *>("albumEditResults")->accept();
            QVERIFY(matchesFile(app->source().item, {songs.first().root}));
        }
        const auto favorites = store->items("favorites");
        QCOMPARE(favorites.size(), 1);
        QCOMPARE(favorites.first().album, "Shared album");
        QVERIFY(matchesFile(favorites.first(), {songs.first().root}));
        const auto saved = readMetadata(songs.first().path);
        QVERIFY(saved);
        QCOMPARE(saved->album, "Shared album");
        QVERIFY(fileRevision(songs.last().path) == songs.last().revision);
    }
};

}

QTEST_MAIN(videre::library::AlbumBatchTest)
#include "AlbumBatchTest.moc"
