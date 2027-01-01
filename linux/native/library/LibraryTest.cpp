#include "CompactLyrics.h"
#include "FileRevision.h"
#include "LibraryMedia.h"
#include "LibraryWidget.h"
#include "LocalCatalog.h"
#include "LocalLyrics.h"
#include "LyricsDialog.h"
#include "MusicMetadata.h"
#include "PlaylistReview.h"
#include "VideoFile.h"
#include "core/modules.h"
#include "core/sources.h"
#include "recovery.h"

#include <QAction>
#include <QApplication>
#include <QCheckBox>
#include <QComboBox>
#include <QDataStream>
#include <QDialog>
#include <QDialogButtonBox>
#include <QDir>
#include <QDoubleSpinBox>
#include <QFile>
#include <QFileDialog>
#include <QInputDialog>
#include <QJsonDocument>
#include <QLabel>
#include <QLineEdit>
#include <QListView>
#include <QListWidget>
#include <QMessageBox>
#include <QPlainTextEdit>
#include <QPointer>
#include <QPushButton>
#include <QScopeGuard>
#include <QSignalSpy>
#include <QSpinBox>
#include <QTabWidget>
#include <QTableView>
#include <QTemporaryDir>
#include <QTest>
#include <QThreadPool>
#include <QTimer>
#include <utility>

namespace videre::library {
namespace {

bool audio(const QString &path, char value = 0, bool tagged = false) {
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly))
        return false;
    const QByteArray samples(16000, value);
    QDataStream out(&file);
    out.setByteOrder(QDataStream::LittleEndian);
    QByteArray tags;
    if (tagged) {
        QDataStream info(&tags, QIODevice::WriteOnly);
        info.setByteOrder(QDataStream::LittleEndian);
        info.writeRawData("INFO", 4);
        for (const auto &field : {QByteArray("IARTBand"), QByteArray("INAMEcho"), QByteArray("IPRDCity")}) {
            info.writeRawData(field.constData(), 4);
            info << quint32(5);
            info.writeRawData(field.constData() + 4, 4);
            info << quint16(0);
        }
    }
    out.writeRawData("RIFF", 4);
    out << quint32(36 + samples.size() + (tagged ? 8 + tags.size() : 0));
    out.writeRawData("WAVEfmt ", 8);
    out << quint32(16) << quint16(1) << quint16(1) << quint32(8000) << quint32(16000) << quint16(2)
        << quint16(16);
    if (tagged) {
        out.writeRawData("LIST", 4);
        out << quint32(tags.size());
        out.writeRawData(tags.constData(), tags.size());
    }
    out.writeRawData("data", 4);
    out << quint32(samples.size());
    return out.writeRawData(samples.constData(), samples.size()) == samples.size() && file.flush();
}

std::optional<VideoPairing> makeVideo(const QString &path) {
    QFile file(path);
    const QByteArray header("YUV4MPEG2 W8 H8 F10:1 Ip A1:1 C420jpeg\n");
    const auto frame = "FRAME\n" + QByteArray(96, char(128));
    const auto bytes = header + frame.repeated(15);
    if (!file.open(QIODevice::WriteOnly) || file.write(bytes) != bytes.size() || !file.flush())
        return {};
    file.close();
    qint64 duration = 0;
    const auto revision = inspectVideo(path, nullptr, &duration);
    if (!revision)
        return {};
    return VideoPairing{path, *revision, -250, duration};
}

void enterNewName(QWidget *owner, const QString &baseName) {
    QTimer::singleShot(0, owner, [baseName] {
        auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
        QVERIFY(dialog);
        const auto close = qScopeGuard([dialog] {
            if (dialog->isVisible())
                dialog->reject();
        });
        auto *name = dialog->findChild<QLineEdit *>();
        QVERIFY(name);
        name->setText(baseName);
        dialog->accept();
    });
}

class Session {
  public:
    explicit Session(const QString &profile) : store(profile), app(store) {
        Views views;
        installLibrary(app, views);
        widget.reset(qobject_cast<LibraryWidget *>(views.localMusic));
        table = widget->findChild<QTableView *>("musicTable");
    }

    Store store;
    App app;
    std::unique_ptr<LibraryWidget> widget;
    QTableView *table;
};

}

class LibraryTest : public QObject {
    Q_OBJECT
  public:
    static void initMain() {
        QCoreApplication::setAttribute(Qt::AA_DontUseNativeDialogs);
    }

  private slots:
    void offlineQueueRestartsAndRevocationIsImmediate() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto music = dir.filePath("音楽 & beats");
        QVERIFY(QDir().mkpath(music));
        const auto first = music + "/A #1.wav";
        const auto last = music + "/B 100%.wav";
        QVERIFY(audio(first));
        QVERIFY(audio(last, 1));
        const auto profile = dir.filePath("profile");
        MediaItem chosen;
        {
            Session active(profile);
            QVERIFY(active.table);
            QSignalSpy play(&active.app, &App::playRequested);
            QSignalSpy requests(&active.app, &App::resolveRequested);
            emit active.widget->addFolderRequested(music);
            QTRY_COMPARE(active.table->model()->rowCount(), 2);
            emit active.table->activated(active.table->model()->index(1, 0));
            QTRY_COMPARE(play.size(), 1);
            QCOMPARE(active.app.queue().size(), 2);
            QCOMPARE(active.app.currentIndex(), 1);
            QCOMPARE(active.app.source().url.toLocalFile(), last);
            QCOMPARE(requests.size(), 0);
            chosen = active.app.source().item;
            QVERIFY(matchesFile(chosen, {music}));
            QVERIFY(!matchesFile(chosen, {music.left(music.size() - 1)}));
        }
        {
            Session restored(profile);
            QCOMPARE(restored.app.queue().size(), 2);
            QCOMPARE(restored.app.currentIndex(), 1);
            QSignalSpy play(&restored.app, &App::playRequested);
            QSignalSpy requests(&restored.app, &App::resolveRequested);
            restored.app.playIndex(1);
            QTRY_COMPARE(play.size(), 1);
            QCOMPARE(restored.app.source().url.toLocalFile(), last);
            QCOMPARE(restored.app.source().item.id, chosen.id);
            QTRY_COMPARE(restored.table->model()->rowCount(), 2);
            const auto lyrics = activeLyricTrack(restored.app);
            QVERIFY(lyrics);
            QCOMPARE(lyrics->path, last);
            QCOMPARE(localId(*lyrics), chosen.id);
            emit restored.widget->removeFolderRequested(music);
            QVERIFY(!activeLyricTrack(restored.app));
            restored.app.play(chosen);
            QTRY_COMPARE(restored.app.state().status, PlaybackStatus::Error);
            QCOMPARE(play.size(), 1);
            QCOMPARE(requests.size(), 0);
            QVERIFY(QFile::exists(last));
        }
        Session revoked(profile);
        revoked.app.play(chosen);
        QTRY_COMPARE(revoked.app.state().status, PlaybackStatus::Error);
        QCOMPARE(revoked.table->model()->rowCount(), 0);
    }

    void playNextStartsAnEmptyQueueAndPreservesTheTail() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto music = dir.filePath("music");
        const auto profile = dir.filePath("profile");
        QVERIFY(QDir().mkpath(music));
        Tracks tracks;
        for (const auto *file : {"a.wav", "b.wav", "c.wav"}) {
            const auto path = music + '/' + file;
            QVERIFY(audio(path));
            auto track = readMetadata(path);
            QVERIFY(track);
            track->root = music;
            tracks.append(*track);
        }
        const Tracks expected{tracks[0], tracks[1], tracks[0], tracks[1], tracks[2], tracks[2]};
        {
            Session session(profile);
            QSignalSpy network(&session.app, &App::resolveRequested);
            QSignalSpy playing(&session.app, &App::playRequested);
            emit session.widget->addFolderRequested(music);
            QTRY_COMPARE(session.table->model()->rowCount(), 3);
            emit session.widget->playNextRequested({tracks[0], tracks[2]});
            emit session.widget->playNextRequested({tracks[1], tracks[0], tracks[1]});
            emit session.widget->queueRequested({tracks[2]});
            QTRY_COMPARE(session.app.queue().size(), expected.size());
            QCOMPARE(session.app.currentIndex(), 0);
            QCOMPARE(playing.size(), 1);
            QCOMPARE(session.app.source().url.toLocalFile(), tracks.first().path);
            for (qsizetype i = 0; i < expected.size(); ++i)
                QCOMPARE(session.app.queue().at(i).url.toLocalFile(), expected.at(i).path);
            QVERIFY(network.isEmpty());
        }
        Session restored(profile);
        QCOMPARE(restored.app.queue().size(), expected.size());
        for (qsizetype i = 0; i < expected.size(); ++i)
            QCOMPARE(restored.app.queue().at(i).url.toLocalFile(), expected.at(i).path);
        restored.app.playIndex(1);
        QTRY_COMPARE(restored.app.source().url.toLocalFile(), tracks[1].path);
    }

    void addingChangedTracksKeepsTheCurrentQueue_data() {
        QTest::addColumn<bool>("next");
        QTest::newRow("append") << false;
        QTest::newRow("play next") << true;
    }

    void addingChangedTracksKeepsTheCurrentQueue() {
        QFETCH(bool, next);
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto music = dir.filePath("music");
        QVERIFY(QDir().mkpath(music));
        Tracks tracks;
        for (const auto *file : {"a.wav", "b.wav"}) {
            const auto path = music + '/' + file;
            QVERIFY(audio(path));
            auto track = readMetadata(path);
            QVERIFY(track);
            track->root = music;
            tracks.append(*track);
        }
        Session session(dir.filePath("profile"));
        emit session.widget->addFolderRequested(music);
        QTRY_COMPARE(session.table->model()->rowCount(), 2);
        session.app.play(localItem(tracks.first()));
        QTRY_COMPARE(session.app.source().url.toLocalFile(), tracks.first().path);
        auto *notice = session.widget->findChild<QLabel *>("libraryNotice");
        QVERIFY(notice);
        QVERIFY(notice->text().isEmpty());
        QVERIFY(QFile::remove(tracks.last().path));
        QSignalSpy changed(&session.app, &App::queueChanged);
        if (next)
            emit session.widget->playNextRequested(tracks);
        else
            emit session.widget->queueRequested(tracks);
        QTRY_VERIFY(!notice->text().isEmpty() || !changed.isEmpty());
        QVERIFY(!notice->text().isEmpty());
        QVERIFY(changed.isEmpty());
        QCOMPARE(session.app.queue().size(), 1);
        QCOMPARE(session.app.queue().first().url.toLocalFile(), tracks.first().path);
    }

    void restoredArtworkPreferenceInvalidatesPendingImages() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto folder = dir.filePath("album");
        QVERIFY(QDir().mkpath(folder));
        const auto song = folder + "/song.wav";
        QVERIFY(audio(song));
        QImage image(QSize(24, 24), QImage::Format_RGB32);
        image.fill(Qt::magenta);
        QVERIFY(image.save(folder + "/cover.png"));
        auto track = readMetadata(song);
        QVERIFY(track);
        track->root = folder;
        const auto item = localItem(*track);
        Session session(dir.filePath("profile"));
        emit session.widget->addFolderRequested(folder);
        QTRY_COMPARE(session.table->model()->rowCount(), 1);
        QSignalSpy ready(&session.app, &App::imageReady);
        emit session.app.localImageRequested(1, item, image.size());
        QVERIFY(QThreadPool::globalInstance()->waitForDone(5000));
        QVERIFY(ready.isEmpty());
        session.store.setSetting("localMusicArtwork", false);
        emit session.app.localImageRequested(2, item, image.size());
        QCOMPARE(ready.size(), 1);
        QCOMPARE(ready.first().first().toULongLong(), 2u);
        QVERIFY(qvariant_cast<QImage>(ready.first().last()).isNull());
        auto *show = session.widget->findChild<QAction *>("showMusicArtwork");
        QVERIFY(show && !show->isChecked());
        session.store.setSetting("localMusicArtwork", true);
        QVERIFY(show->isChecked());
        QTRY_COMPARE(ready.size(), 2);
        QCOMPARE(ready.last().first().toULongLong(), 1u);
        QVERIFY(qvariant_cast<QImage>(ready.last().last()).isNull());
        emit session.app.localImageRequested(3, item, image.size());
        QTRY_COMPARE(ready.size(), 3);
        QCOMPARE(ready.last().first().toULongLong(), 3u);
        QCOMPARE(qvariant_cast<QImage>(ready.last().last()).pixelColor(0, 0), QColor(Qt::magenta));
        show->trigger();
        QVERIFY(!session.store.setting("localMusicArtwork", true).toBool());
        session.store.setSetting("localMusicArtwork", {});
        QVERIFY(show->isChecked());
    }

    void playlistReviewIncludesOnlyApprovedMatches() {
        const auto song = QStringLiteral("/library/original.wav");
        const auto suggestion = QStringLiteral("/library/another.wav");
        const auto chosen = QStringLiteral("/library/My song.wav");
        using Match = PlaylistEntry::Match;
        const QList<PlaylistEntry> entries{{"D:/missing/another.wav", suggestion, Match::Suggested},
                                           {"original.wav", song, Match::Exact},
                                           {"ambiguous.wav", {}, Match::Missing},
                                           {"D:/missing/another.wav", suggestion, Match::Suggested},
                                           {"https://example.invalid/test.wav", {}, Match::Unsupported}};
        Tracks catalog;
        for (const auto &path : {song, suggestion, chosen}) {
            Track track;
            track.path = path;
            catalog.append(track);
        }
        PlaylistReview review(nullptr, entries, catalog);
        review.show();
        auto *table = review.findChild<QTableView *>("playlistMatches");
        auto *choose = review.findChild<QPushButton *>("choosePlaylistSong");
        auto *include = review.findChild<QPushButton *>("includeSuggestions");
        auto *buttons = review.findChild<QDialogButtonBox *>();
        QVERIFY(table && choose && include && buttons);
        auto *save = buttons->button(QDialogButtonBox::Save);
        QVERIFY(save);
        auto *model = table->model();
        QCOMPARE(review.selectedPaths(), QStringList{song});
        QVERIFY(model->setData(model->index(1, 0), Qt::Unchecked, Qt::CheckStateRole));
        QVERIFY(review.selectedPaths().isEmpty());
        QVERIFY(!save->isEnabled());
        QVERIFY(model->setData(model->index(3, 0), Qt::Checked, Qt::CheckStateRole));
        QVERIFY(save->isEnabled());
        QCOMPARE(review.selectedPaths(), QStringList({suggestion, suggestion}));
        QCOMPARE(model->index(0, 0).data(Qt::CheckStateRole).toInt(), int(Qt::Checked));
        QVERIFY(model->setData(model->index(0, 0), Qt::Unchecked, Qt::CheckStateRole));
        QVERIFY(review.selectedPaths().isEmpty());
        table->selectRow(4);
        QVERIFY(!choose->isEnabled());
        QVERIFY(!model->setData(model->index(4, 0), Qt::Checked, Qt::CheckStateRole));
        table->selectRow(2);
        QVERIFY(choose->isEnabled());
        table->selectionModel()->setCurrentIndex(model->index(0, 1), QItemSelectionModel::NoUpdate);
        QCOMPARE(table->selectionModel()->selectedRows().value(0).row(), 2);
        QTimer::singleShot(0, &review, [] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            QVERIFY(dialog);
            const auto finish = qScopeGuard([dialog] {
                if (dialog->isVisible())
                    dialog->reject();
            });
            auto *search = dialog->findChild<QLineEdit *>("findPlaylistSong");
            auto *songs = dialog->findChild<QListView *>("playlistSongs");
            auto *buttons = dialog->findChild<QDialogButtonBox *>();
            QVERIFY(search && songs && buttons);
            QCOMPARE(songs->editTriggers(), QAbstractItemView::NoEditTriggers);
            search->setText("My song");
            QCOMPARE(songs->model()->rowCount(), 1);
            songs->setCurrentIndex(songs->model()->index(0, 0));
            search->clear();
            songs->selectionModel()->setCurrentIndex(songs->model()->index(0, 0),
                                                     QItemSelectionModel::NoUpdate);
            buttons->button(QDialogButtonBox::Ok)->click();
        });
        choose->click();
        QCOMPARE(review.selectedPaths(), QStringList{chosen});
        include->click();
        QCOMPARE(review.selectedPaths(), QStringList({suggestion, chosen, suggestion}));
        save->click();
        QCOMPARE(review.result(), int(QDialog::Accepted));
    }

    void enqueueNotificationStaysInItsProfile() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto music = dir.filePath("music");
        QVERIFY(QDir().mkpath(music));
        const auto path = music + "/Song.wav";
        QVERIFY(audio(path));
        auto track = readMetadata(path);
        QVERIFY(track);
        track->root = music;
        Session session(dir.filePath("profiles"));
        const auto other = session.store.addProfile("Other");
        QVERIFY(!other.isEmpty());
        emit session.widget->addFolderRequested(music);
        QTRY_COMPARE(session.table->model()->rowCount(), 1);
        QSignalSpy notices(&session.app, &App::notification);
        connect(&session.app, &App::queueChanged, &session.app,
                [&] { QVERIFY(session.store.switchProfile(other)); }, Qt::SingleShotConnection);
        emit session.widget->queueRequested({*track});
        QTRY_COMPARE(session.store.profileId(), other);
        QVERIFY(session.app.queue().isEmpty());
        QVERIFY(notices.isEmpty());

        emit session.widget->queueRequested({*track});
        QTRY_COMPARE(session.app.queue().size(), 1);
        QCOMPARE(notices.size(), 1);
    }

    void preventsLatePlayAndProfileLeaks() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto music = dir.filePath("music");
        QVERIFY(QDir().mkpath(music));
        const auto path = music + "/Song.wav";
        QVERIFY(audio(path));
        Session session(dir.filePath("profiles"));
        auto &store = session.store;
        const auto profile = store.profileId();
        const auto alternate = store.addProfile("Other");
        QVERIFY(!alternate.isEmpty());
        emit session.widget->addFolderRequested(music);
        QTRY_COMPARE(session.table->model()->rowCount(), 1);
        QSignalSpy play(&session.app, &App::playRequested);
        emit session.table->activated(session.table->model()->index(0, 0));
        session.app.clearQueue();
        QVERIFY(QThreadPool::globalInstance()->waitForDone(5000));
        QCoreApplication::sendPostedEvents();
        QVERIFY(session.app.queue().isEmpty());
        QCOMPARE(play.size(), 0);
        emit session.table->activated(session.table->model()->index(0, 0));
        QVERIFY(store.switchProfile(alternate));
        QVERIFY(QThreadPool::globalInstance()->waitForDone(5000));
        QCoreApplication::sendPostedEvents();
        QVERIFY(session.app.queue().isEmpty());
        QCOMPARE(play.size(), 0);
        QCOMPARE(session.table->model()->rowCount(), 1);
        const auto track = readMetadata(path);
        QVERIFY(track);
        emit session.widget->hideRequested({*track});
        QCOMPARE(session.table->model()->rowCount(), 0);
        session.app.play(localItem(*track));
        QTRY_COMPARE(session.app.state().status, PlaybackStatus::Error);
        QVERIFY(store.switchProfile(profile));
        QCOMPARE(session.table->model()->rowCount(), 1);
        emit session.widget->excludeRequested(music);
        QCOMPARE(session.table->model()->rowCount(), 0);
        QVERIFY(store.switchProfile(alternate));
        QCOMPARE(session.table->model()->rowCount(), 0);
        QTimer::singleShot(0, this, [] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            QVERIFY(dialog);
            auto *list = dialog->findChild<QListWidget *>();
            if (!list || list->count() != 1) {
                dialog->reject();
                QFAIL("Expected the one hidden track");
            }
            list->selectAll();
            dialog->accept();
        });
        emit session.widget->restoreRequested();
        QCOMPARE(session.table->model()->rowCount(), 1);
        QVERIFY(store.switchProfile(profile));
        QCOMPARE(session.table->model()->rowCount(), 0);
        QVERIFY(QFile::exists(path));
    }

    void songMatchRetainsPublicIdentityAndHonorsServerPreference() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto music = dir.filePath("music");
        QVERIFY(QDir().mkpath(music));
        const auto path = music + "/Home.wav";
        QVERIFY(audio(path, 0, true));
        Session session(dir.filePath("profiles"));
        QSignalSpy play(&session.app, &App::playRequested);
        QSignalSpy network(&session.app, &App::resolveRequested);
        QSignalSpy resolved(&session.app, &App::resolved);
        emit session.widget->addFolderRequested(music);
        QTRY_COMPARE(session.table->model()->rowCount(), 1);
        MediaItem song;
        song.id = "test-song-1";
        song.kind = Kind::Song;
        song.title = "Band — Echo (Official Audio)";
        song.author = "Band - Topic";
        song.album = "City";
        song.durationMs = 1000;
        song.isPublic = true;
        session.app.play(song);
        QTRY_COMPARE(play.size() + network.size(), 1);
        QCOMPARE(network.size(), 0);
        QCOMPARE(play.size(), 1);
        QCOMPARE(session.app.source().url.toLocalFile(), path);
        QCOMPARE(session.app.source().item.id, song.id);
        QVERIFY(session.app.source().item.url.isEmpty());
        QVERIFY(session.app.source().extra.contains("localTrack"));
        QCOMPARE(session.app.queue().first().id, song.id);
        const auto matched = activeLyricTrack(session.app);
        QVERIFY(matched);
        QCOMPARE(matched->path, path);
        session.store.setSetting("music.preferServer." + song.id, true);
        const auto direct = session.app.resolve(song, true);
        QTRY_COMPARE(network.size(), 1);
        QCOMPARE(network.first().first().toULongLong(), direct);
        session.app.cancel(direct);
        session.store.setSetting("music.preferServer." + song.id, false);
        const auto restored = session.app.resolve(song, true);
        QTRY_COMPARE(resolved.size(), 2);
        QCOMPARE(resolved.last().first().toULongLong(), restored);
        QCOMPARE(resolved.last().last().value<Source>().url.toLocalFile(), path);
        QCOMPARE(network.size(), 1);
        const auto transfer = session.app.resolve(song, true, true);
        QTRY_COMPARE(network.size(), 2);
        session.app.cancel(transfer);
        auto privateSong = song;
        privateSong.isPublic = false;
        const auto hidden = session.app.resolve(privateSong, true);
        QTRY_COMPARE(network.size(), 3);
        session.app.cancel(hidden);
        QVERIFY(QFile::copy(path, music + "/Copy.wav"));
        emit session.widget->refreshRequested(false);
        QTRY_COMPARE(session.table->model()->rowCount(), 2);
        const auto ambiguous = session.app.resolve(song, true);
        QTRY_COMPARE(network.size(), 4);
        session.app.cancel(ambiguous);
        QCOMPARE(resolved.size(), 2);
        QVERIFY(audio(path, 1));
        QVERIFY(!activeLyricTrack(session.app));
    }

    void matchedSongKeepsIdentityAndPairingAfterRename() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto music = dir.filePath("music");
        QVERIFY(QDir().mkpath(music));
        const auto path = music + "/Home.wav";
        const auto renamed = music + "/Away.wav";
        QVERIFY(audio(path, 0, true));
        auto track = readMetadata(path);
        QVERIFY(track);
        track->root = music;
        Session session(dir.filePath("profiles"));
        emit session.widget->addFolderRequested(music);
        QTRY_COMPARE(session.table->model()->rowCount(), 1);
        MediaItem song;
        song.kind = Kind::Song;
        song.id = "test-public";
        song.title = "Echo";
        song.author = "Band";
        song.album = "City";
        song.durationMs = 1000;
        song.isPublic = true;
        session.app.play(song);
        QTRY_COMPARE(session.app.source().url.toLocalFile(), path);
        const auto clip = makeVideo(dir.filePath("local.y4m"));
        QVERIFY(clip);
        QString error;
        VideoPairings videos(session.store.profileDir());
        QVERIFY2(videos.replace(localId(*track), {}, clip, &error), qPrintable(error));
        auto state = session.app.state();
        state.status = PlaybackStatus::Playing;
        state.positionMs = 100;
        session.app.updateState(state);
        enterNewName(session.widget.get(), "Away");
        emit session.widget->renameRequested(*track);
        QTRY_VERIFY(!videos.get(localId(*track)));
        QCOMPARE(session.app.source().url.toLocalFile(), renamed);
        QCOMPARE(session.app.queue().first().id, song.id);
        QCOMPARE(session.app.state().item.id, song.id);
        QCOMPARE(session.app.source().item.id, song.id);
        const auto local = MediaItem::fromJson(session.app.source().extra.value("localTrack").toObject());
        QCOMPARE(local.url.toLocalFile(), renamed);
        QVERIFY(matchesFile(local, {music}));
        QVERIFY(PlaybackSources::forApp(session.app).localVideo(local));
        state = session.app.state();
        state.status = PlaybackStatus::Paused;
        state.positionMs = 400;
        session.app.updateState(state);
        const auto history = session.store.items("history");
        QCOMPARE(history.size(), 1);
        QCOMPARE(history.first().extra.value("positionMs").toInteger(), 400);
        for (const auto &publicItem :
             {session.app.queue().first(), state.item, session.app.source().item, history.first()}) {
            QCOMPARE(publicItem.id, song.id);
            QVERIFY(!publicItem.url.isLocalFile());
            QVERIFY(!publicItem.extra.contains("localTrack"));
            QVERIFY(!QJsonDocument(publicItem.toJson()).toJson().contains(music.toUtf8()));
        }
    }

    void activeLocalHistoryAfterRename_data() {
        QTest::addColumn<bool>("erase");
        QTest::newRow("preserve playback") << false;
        QTest::newRow("respect cleared history") << true;
    }

    void activeLocalHistoryAfterRename() {
        QFETCH(bool, erase);
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto root = dir.filePath("songs");
        QVERIFY(QDir().mkpath(root));
        const auto original = root + "/Before.wav";
        const auto renamed = root + "/After.wav";
        QVERIFY(audio(original));
        auto track = readMetadata(original);
        QVERIFY(track);
        track->root = root;
        Session session(dir.filePath("profile"));
        emit session.widget->addFolderRequested(root);
        QTRY_COMPARE(session.table->model()->rowCount(), 1);
        auto choice = localItem(*track);
        choice.extra.insert("playlistId", "local:road");
        choice.extra.insert("playlistTitle", "Road");
        session.app.play(choice);
        QTRY_COMPARE(session.app.source().url.toLocalFile(), original);
        auto state = session.app.state();
        state.status = PlaybackStatus::Playing;
        state.positionMs = 100;
        session.app.updateState(state);
        const auto before = session.store.items("history");
        QCOMPARE(before.size(), 1);
        if (erase)
            session.store.remove("history", before.first());
        enterNewName(session.widget.get(), "After");
        emit session.widget->renameRequested(*track);
        QTRY_COMPARE(session.app.source().url.toLocalFile(), renamed);
        state = session.app.state();
        QCOMPARE(state.item.url.toLocalFile(), renamed);
        for (const auto &updated : {state.item, session.app.source().item, session.app.queue().first()}) {
            QCOMPARE(updated.extra.value("playlistId").toString(), "local:road");
            QCOMPARE(updated.extra.value("playlistTitle").toString(), "Road");
        }
        state.status = PlaybackStatus::Paused;
        state.positionMs = 400;
        session.app.updateState(state);
        const auto after = session.store.items("history");
        if (erase) {
            QVERIFY(after.isEmpty());
            QCOMPARE(session.store.progress(state.item), 0);
        } else {
            QCOMPARE(after.size(), 1);
            QCOMPARE(after.first().id, state.item.id);
            QCOMPARE(after.first().extra.value("watchedAt"), before.first().extra.value("watchedAt"));
            QCOMPARE(after.first().extra.value("positionMs").toInteger(), 400);
            QCOMPARE(after.first().extra.value("playlistId").toString(), "local:road");
            QCOMPARE(after.first().extra.value("playlistTitle").toString(), "Road");
            QCOMPARE(session.store.progress(state.item), 400);
        }
    }

    void filtersUnsafeRecordingMatchesAndPrivateFolders() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.filePath("private"));
        LocalCatalog catalog(store);
        Track track;
        track.path = dir.filePath("Fixture.wav");
        track.title = "L’été";
        track.artist = "Band";
        track.album = "City";
        track.durationMs = 150000;
        track.revision.bytes = 36000;
        track.isExplicit = true;
        MediaItem song;
        song.kind = Kind::Song;
        song.id = "device-fallback";
        song.title = "L'été";
        song.author = "Band";
        song.durationMs = 153000;
        song.isPublic = true;
        catalog.reset({track});
        QVERIFY(catalog.match(song));
        song.durationMs++;
        QVERIFY(!catalog.match(song));
        song.durationMs = 150000;
        song.album = "City (Live)";
        QVERIFY(!catalog.match(song));
        song.album.clear();
        track.releaseType = "live";
        catalog.reset({track});
        QVERIFY(!catalog.match(song));
        track.releaseType.clear();
        catalog.hideExplicit(true);
        catalog.reset({track});
        QVERIFY(!catalog.match(song));
        QVERIFY(!catalog.allows(localItem(track)));
        catalog.hideExplicit(false);
        track.path = store.profileDir() + "/downloads/Fixture.wav";
        catalog.reset({track});
        QVERIFY(!catalog.match(song));
        QVERIFY(!catalog.allows(localItem(track)));
    }

    void albumPlaylistReplacementNeedsConfirmation() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Session session(dir.filePath("profile"));
        const auto path = dir.filePath("song.wav");
        QVERIFY(audio(path));
        auto song = readMetadata(path);
        QVERIFY(song);
        MediaItem previous;
        previous.kind = Kind::Song;
        previous.id = "existing";
        session.store.save("playlist:Mix", previous);
        QTimer::singleShot(0, this, [this] {
            auto *input = qobject_cast<QInputDialog *>(QApplication::activeModalWidget());
            QVERIFY(input);
            input->setTextValue("mix");
            QTimer::singleShot(0, this, [] {
                auto *box = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
                QVERIFY(box);
                box->button(QMessageBox::Cancel)->click();
            });
            input->accept();
        });
        emit session.widget->savePlaylistRequested({*song});
        QCOMPARE(session.store.items("playlist:Mix").first().id, previous.id);
        QCOMPARE(session.store.count("playlist:mix"), 0);
    }

    void replacingSongsPreservesPlaylistMetadataAndRejectsStaleConfirmation_data() {
        QTest::addColumn<bool>("externalChange");
        QTest::addColumn<bool>("changedFile");
        QTest::newRow("replace songs only") << false << false;
        QTest::newRow("playlist changed while confirming") << true << false;
        QTest::newRow("song changed after validation") << false << true;
    }

    void replacingSongsPreservesPlaylistMetadataAndRejectsStaleConfirmation() {
        QFETCH(bool, externalChange);
        QFETCH(bool, changedFile);
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Session session(dir.filePath("profile"));
        const auto music = dir.filePath("music");
        QVERIFY(QDir().mkpath(music));
        const auto path = music + "/song.wav";
        QVERIFY(audio(path));
        emit session.widget->addFolderRequested(music);
        QTRY_COMPARE(session.table->model()->rowCount(), 1);
        auto song = readMetadata(path);
        QVERIFY(song);
        MediaItem header;
        header.kind = Kind::Playlist;
        header.id = "playlist:Mix";
        header.title = "Mix";
        header.description = "Original description";
        header.extra = {{"portablePlaylistId", "local:mix"}, {"folder", "Night"}, {"music", true}};
        session.store.save("playlists", header);
        MediaItem previous;
        previous.kind = Kind::Song;
        previous.id = "existing";
        session.store.save(header.id, previous);
        auto intervening = previous;
        intervening.id = "new";
        QTimer::singleShot(0, this, [&] {
            auto *input = qobject_cast<QInputDialog *>(QApplication::activeModalWidget());
            QVERIFY(input);
            input->setTextValue("mix");
            QTimer::singleShot(0, this, [&] {
                QPointer<QMessageBox> box = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
                QVERIFY(box);
                if (externalChange)
                    session.store.replace(header.id, {intervening});
                if (box && box->isVisible())
                    box->button(QMessageBox::Yes)->click();
            });
            input->accept();
        });
        QSignalSpy notices(&session.app, &App::notification);
        emit session.widget->savePlaylistRequested({*song, *song});
        if (changedFile) {
            QVERIFY(QThreadPool::globalInstance()->waitForDone(5000));
            QVERIFY(audio(path, 1, true));
            QTRY_VERIFY(!notices.isEmpty());
            QVERIFY(notices.last().first().toString().contains("changed"));
        } else if (!externalChange) {
            QTRY_COMPARE(session.store.count(header.id), 2);
        }
        QCOMPARE(session.store.count("playlists"), 1);
        QCOMPARE(session.store.items("playlists").first().toJson(), header.toJson());
        QCOMPARE(session.store.count("playlist:mix"), 0);
        const auto result = session.store.items(header.id);
        if (externalChange || changedFile) {
            QCOMPARE(result.size(), 1);
            QCOMPARE(result.first().toJson(), (externalChange ? intervening : previous).toJson());
        } else {
            QCOMPARE(result.size(), 2);
            for (const auto &row : result)
                QCOMPARE(row.toJson(), localItem(*song).toJson());
        }
    }

    void savingPlaylistChecksFiles_data() {
        QTest::addColumn<bool>("clip");
        QTest::addColumn<bool>("changeAudio");
        QTest::addColumn<bool>("changeSheet");
        QTest::addColumn<bool>("afterValidation");
        QTest::newRow("changed song") << false << true << false << false;
        QTest::newRow("changed CUE backing") << true << true << false << false;
        QTest::newRow("changed CUE sheet") << true << false << true << false;
        QTest::newRow("changed song after validation") << false << true << false << true;
        QTest::newRow("changed CUE after validation") << true << false << true << true;
        QTest::newRow("valid CUE") << true << false << false << false;
    }

    void savingPlaylistChecksFiles() {
        QFETCH(bool, clip);
        QFETCH(bool, changeAudio);
        QFETCH(bool, changeSheet);
        QFETCH(bool, afterValidation);
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto music = dir.filePath("music");
        QVERIFY(QDir().mkpath(music));
        const auto path = music + "/song.wav";
        QVERIFY(audio(path));
        QFile cue(music + "/album.cue");
        QVERIFY(cue.open(QIODevice::WriteOnly));
        QVERIFY(cue.write("FILE \"song.wav\" WAVE\nTRACK 01 AUDIO\nTITLE \"Part\"\nINDEX 01 00:00:30\n") > 0);
        cue.close();
        Session session(dir.filePath("profile"));
        emit session.widget->addFolderRequested(music);
        QTRY_COMPARE(session.table->model()->rowCount(), 2);
        auto song = readMetadata(path);
        QVERIFY(song);
        song->root = music;
        const auto parts = readCollections({cue.fileName()}, {*song}).cues;
        QCOMPARE(parts.size(), 1);
        const auto &selected = clip ? parts.first() : *song;
        QSignalSpy notices(&session.app, &App::notification);
        auto save = [&] {
            enterNewName(session.widget.get(), "Mix");
            emit session.widget->savePlaylistRequested({selected});
        };
        if (afterValidation) {
            save();
            QVERIFY(QThreadPool::globalInstance()->waitForDone(5000));
        }
        if (changeAudio)
            QVERIFY(audio(path, 1, true));
        if (changeSheet) {
            QVERIFY(cue.open(QIODevice::Append));
            QVERIFY(cue.write("REM changed\n") > 0);
            cue.close();
        }
        if (!afterValidation)
            save();
        QTRY_VERIFY(!notices.isEmpty());
        if (changeAudio || changeSheet) {
            QCOMPARE(session.store.count("playlist:Mix"), 0);
            QCOMPARE(session.store.count("playlists"), 0);
            QVERIFY(notices.last().first().toString().contains("changed"));
        } else {
            QCOMPARE(session.store.count("playlists"), 1);
            QCOMPARE(session.store.count("playlist:Mix"), 1);
            QCOMPARE(session.store.items("playlist:Mix").first().toJson(), localItem(selected).toJson());
        }
    }

    void pendingPlaylistSaveRespectsChanges_data() {
        QTest::addColumn<QString>("change");
        for (const auto *change : {"songs", "headers", "profile", "library"})
            QTest::newRow(change) << QString::fromLatin1(change);
    }

    void pendingPlaylistSaveRespectsChanges() {
        QFETCH(QString, change);
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto music = dir.filePath("music");
        QVERIFY(QDir().mkpath(music));
        const auto path = music + "/song.wav";
        QVERIFY(audio(path));
        Session session(dir.filePath("profile"));
        emit session.widget->addFolderRequested(music);
        QTRY_COMPARE(session.table->model()->rowCount(), 1);
        auto song = readMetadata(path);
        QVERIFY(song);
        song->root = music;
        const auto profile = session.store.profileId();
        enterNewName(session.widget.get(), "Mix");
        emit session.widget->savePlaylistRequested({*song});
        MediaItem other;
        other.kind = Kind::Playlist;
        other.id = "playlist:Other";
        other.title = "Other";
        if (change == "songs")
            session.store.replace("playlist:mix", {localItem(*song)});
        else if (change == "headers")
            session.store.replace("playlists", {other});
        else if (change == "profile")
            QVERIFY(session.store.switchProfile(session.store.addProfile("Next")));
        else
            emit session.widget->removeFolderRequested(music);
        QVERIFY(QThreadPool::globalInstance()->waitForDone(5000));
        QCoreApplication::processEvents();
        QCOMPARE(session.store.count("playlist:Mix"), 0);
        if (change == "profile") {
            QCOMPARE(session.store.count("playlists"), 0);
            QVERIFY(session.store.switchProfile(profile));
            QCOMPARE(session.store.count("playlist:Mix"), 0);
        }
        QCOMPARE(session.store.count("playlist:mix"), change == "songs" ? 1 : 0);
        QCOMPARE(session.store.count("playlists"), change == "headers" ? 1 : 0);
        if (change == "headers")
            QCOMPARE(session.store.items("playlists").first().toJson(), other.toJson());
    }

    void caseAmbiguousPlaylistCannotBeReplaced() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Session session(dir.filePath("profile"));
        const auto path = dir.filePath("song.wav");
        QVERIFY(audio(path));
        const auto song = readMetadata(path);
        QVERIFY(song);
        MediaItem first;
        first.kind = Kind::Playlist;
        first.id = "playlist:Mix";
        first.title = "Mix";
        auto second = first;
        second.id = "playlist:mix";
        second.title = "mix";
        session.store.replace("playlists", {first, second});
        MediaItem existing;
        existing.id = "existing";
        existing.kind = Kind::Song;
        session.store.replace(first.id, {existing});
        QObject prompt;
        QSignalSpy notices(&session.app, &App::notification);
        QTimer::singleShot(0, &prompt, [&] {
            auto *input = qobject_cast<QInputDialog *>(QApplication::activeModalWidget());
            QVERIFY(input);
            input->setTextValue(second.title);
            QTimer::singleShot(0, &prompt, [] {
                if (auto *box = qobject_cast<QMessageBox *>(QApplication::activeModalWidget()))
                    box->button(QMessageBox::Yes)->click();
            });
            input->accept();
        });
        emit session.widget->savePlaylistRequested({*song});
        QCOMPARE(session.store.items(first.id).value(0).toJson(), existing.toJson());
        QCOMPARE(session.store.count(second.id), 0);
        QVERIFY(!notices.isEmpty());
        QVERIFY(notices.first().first().toString().contains("More than one playlist"));
    }

    void groupingPreferencesAreProfileScoped() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Track track;
        track.path = dir.filePath("grouping.wav");
        track.artist = "First / Second";
        const auto profile = dir.filePath("profile");
        {
            Session session(profile);
            emit session.widget->tagSeparatorsChanged("/");
        }
        Session session(profile);
        auto *browse = session.widget->findChild<QComboBox *>("browseMusic");
        auto *group = session.widget->findChild<QComboBox *>("musicGroup");
        auto groupCount = [&] {
            session.widget->setTracks({track});
            browse->setCurrentText("Artists");
            return group->count();
        };
        const auto first = session.store.profileId();
        QCOMPARE(groupCount(), 3);
        QVERIFY(session.store.switchProfile(session.store.addProfile("Other")));
        QCOMPARE(groupCount(), 2);
        QVERIFY(session.store.switchProfile(first));
        QCOMPARE(groupCount(), 3);
    }

    void videoPairingIsLocalAndFollowsOnlyTheAuthorizedRecording() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto music = dir.filePath("songs");
        QVERIFY(QDir().mkpath(music));
        const auto path = music + "/song.wav";
        QVERIFY(audio(path));
        auto track = readMetadata(path);
        QVERIFY(track);
        track->root = music;
        const auto item = localItem(*track);
        const auto profile = dir.filePath("profile");
        const auto pair = makeVideo(dir.filePath("private pairing #1.y4m"));
        QVERIFY(pair && pair->durationMs == 1500);
        QString error;
        {
            Session session(profile);
            emit session.widget->addFolderRequested(music);
            QTRY_COMPARE(session.table->model()->rowCount(), 1);
            VideoPairings saved(session.store.profileDir());
            auto &sources = PlaybackSources::forApp(session.app);
            QVERIFY(sources.localVideo);
            QSignalSpy notices(&session.app, &App::notification);
            QVERIFY(!sources.localVideo(item));
            QCOMPARE(notices.size(), 1);
            QVERIFY(notices.first().first().toString().contains("Pair"));
            QTimer::singleShot(0, session.widget.get(), [pair] {
                auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
                QVERIFY(dialog);
                const auto close = qScopeGuard([dialog] {
                    if (dialog->isVisible())
                        dialog->reject();
                });
                auto *choose = dialog->findChild<QPushButton *>("chooseVideo");
                auto *offset = dialog->findChild<QDoubleSpinBox *>();
                QVERIFY(choose && offset);
                QTimer::singleShot(0, choose, [dialog, pair] {
                    auto *picker = dialog->findChild<QFileDialog *>();
                    QVERIFY(picker);
                    const auto closePicker = qScopeGuard([picker] {
                        if (picker->isVisible())
                            picker->reject();
                    });
                    picker->setFocus();
                    picker->selectFile(pair->path);
                    static_cast<QDialog *>(picker)->accept();
                });
                choose->click();
                QVERIFY(offset->isEnabled());
                offset->setValue(pair->offsetMs / 1000.0);
                dialog->accept();
            });
            emit session.widget->pairVideoRequested(*track);
            QTRY_VERIFY(saved.get(item.id) == pair);
            auto video = sources.localVideo(item);
            QVERIFY(video && video->lease);
            QCOMPARE(video->item.durationMs, 1500);
            QCOMPARE(video->extra.value("offsetMs").toInteger(), -250);
            QVERIFY(!QJsonDocument(session.store.exportProfile()).toJson().contains("private pairing"));
            QSignalSpy changes(&sources, &PlaybackSources::localVideoChanged);
            session.app.play(item);
            QTRY_COMPARE(session.app.source().url, item.url);
            QTimer::singleShot(0, this, [] {
                auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
                QVERIFY(dialog);
                const auto close = qScopeGuard([dialog] {
                    if (dialog->isVisible())
                        dialog->reject();
                });
                auto *offset = dialog->findChild<QDoubleSpinBox *>();
                QVERIFY(offset);
                offset->setValue(0.125);
                dialog->accept();
            });
            emit session.app.windowRequested("local-video-pair");
            QCOMPARE(changes.size(), 1);
            video = sources.localVideo(item);
            QVERIFY(video);
            QCOMPARE(video->extra.value("offsetMs").toInteger(), 125);
            emit session.widget->hideRequested({*track});
            QCOMPARE(changes.size(), 2);
            notices.clear();
            QVERIFY(!sources.localVideo(item));
            QCOMPARE(notices.size(), 1);
            QVERIFY(!notices.first().first().toString().isEmpty());
        }
        Session session(profile);
        auto &sources = PlaybackSources::forApp(session.app);
        QVERIFY(!sources.localVideo(item));
        const auto original = session.store.profileId();
        QVERIFY(session.store.switchProfile(session.store.addProfile("Other")));
        QTRY_COMPARE(session.table->model()->rowCount(), 1);
        QVERIFY(!sources.localVideo(item));
        const auto privateCopy = makeVideo(session.store.profileDir() + "/private.y4m");
        QVERIFY(privateCopy);
        QVERIFY(VideoPairings(session.store.profileDir()).replace(item.id, {}, privateCopy, &error));
        QVERIFY(!sources.localVideo(item));
        QVERIFY(session.store.switchProfile(original));
        VideoPairings saved(session.store.profileDir());
        const auto edited = saved.get(item.id);
        QVERIFY(edited && edited->offsetMs == 125);
        QCOMPARE(edited->revision, pair->revision);
        session.store.setSetting("localMusicVisibility", {});
        Session restored(profile);
        QTRY_COMPARE(restored.table->model()->rowCount(), 1);
        auto &lookup = PlaybackSources::forApp(restored.app).localVideo;
        QVERIFY(lookup(item));
        QVERIFY(QFile::rename(pair->path, dir.filePath("previous.y4m")));
        QVERIFY(makeVideo(pair->path));
        QVERIFY(!lookup(item));
        QTimer::singleShot(0, this, [] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            QVERIFY(dialog);
            const auto close = qScopeGuard([dialog] {
                if (dialog->isVisible())
                    dialog->reject();
            });
            auto *remove = dialog->findChild<QPushButton *>("removeVideo");
            QVERIFY(remove);
            remove->click();
            dialog->accept();
        });
        emit restored.widget->pairVideoRequested(*track);
        QVERIFY(!saved.get(item.id));
        QVERIFY(QFileInfo::exists(pair->path));
    }

    void renameNeverChangesTheNextProfile_data() {
        QTest::addColumn<bool>("switchOnQueue");
        QTest::newRow("switch while updating the queue") << true;
        QTest::newRow("switch while saving a draft") << false;
    }

    void renameNeverChangesTheNextProfile() {
        QFETCH(bool, switchOnQueue);
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto root = dir.filePath("songs");
        QVERIFY(QDir().mkpath(root));
        const auto path = root + "/before.wav";
        QVERIFY(audio(path));
        auto track = readMetadata(path);
        QVERIFY(track);
        track->root = root;
        const auto item = localItem(*track);
        const auto key = "localLyrics:" + item.id;
        const auto playlist = QStringLiteral("playlist:Personal");
        Session session(dir.filePath("profiles"));
        auto &store = session.store;
        const auto owner = store.profileId();
        const auto other = store.addProfile("Other");
        QVERIFY(store.switchProfile(other));
        store.replace(playlist, {item});
        store.setSetting(key, "Other profile draft");
        QVERIFY(store.switchProfile(owner));
        store.setSetting(key, "Owner draft");
        emit session.widget->addFolderRequested(root);
        QTRY_COMPARE(session.table->model()->rowCount(), 1);
        session.app.enqueue(item);
        bool switched = false;
        QObject observer;
        auto changeProfile = [&] {
            if (!std::exchange(switched, true))
                QVERIFY(store.switchProfile(other));
        };
        if (switchOnQueue) {
            connect(&session.app, &App::queueChanged, &observer, changeProfile);
        } else {
            connect(&store, &Store::settingChanged, &observer, [&](const QString &setting) {
                if (setting.startsWith("localLyrics:") && setting != key)
                    changeProfile();
            });
        }
        enterNewName(session.widget.get(), "after");
        emit session.widget->renameRequested(*track);
        QTRY_VERIFY(switched);
        QCOMPARE(store.profileId(), other);
        QCOMPARE(store.setting(key).toString(), "Other profile draft");
        QCOMPARE(store.items(playlist).value(0).toJson(), item.toJson());
    }

    void renameMigratesQueueHistoryPlaylistsAndDrafts_data() {
        QTest::addColumn<bool>("collision");
        QTest::newRow("move video pairing") << false;
        QTest::newRow("preserve existing video pairing") << true;
    }

    void renameMigratesQueueHistoryPlaylistsAndDrafts() {
        QFETCH(bool, collision);
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto music = dir.filePath("songs");
        QVERIFY(QDir().mkpath(music));
        const auto path = music + "/before.wav";
        const auto renamed = music + "/after.wav";
        QVERIFY(audio(path));
        auto song = readMetadata(path);
        QVERIFY(song);
        song->root = music;
        Session session(dir.filePath("profile"));
        emit session.widget->addFolderRequested(music);
        QTRY_COMPARE(session.table->model()->rowCount(), 1);
        auto item = localItem(*song);
        item.extra.insert("watchedAt", "2026-01-01T00:00:00Z");
        item.extra.insert("positionMs", 120);
        item.extra.insert("playedMs", 95);
        item.extra.insert("source", "autoplay");
        item.extra.insert("skipped", true);
        session.store.save("history", item);
        session.store.save("favorites", item);
        const auto savedAt = session.store.items("favorites").first().extra.value("savedAt").toInteger();
        QVERIFY(savedAt > 0);
        session.store.replace("playlist:Repeat", {item, item});
        MediaItem header;
        header.id = "c62102c5-395d-466e-941d-5646c1e61727";
        header.title = "Evening";
        header.kind = Kind::Playlist;
        header.extra = {
            {"version", 1},   {"count", 2}, {"index", 1}, {"positionMs", 120}, {"repeat", int(Repeat::All)},
            {"shuffle", true}};
        const auto named = "namedQueue:" + header.id;
        auto listed = item;
        listed.extra["playlistId"] = "local:second";
        listed.extra["playlistTitle"] = "Repeat";
        session.store.replace(named, {header, item, listed});
        session.store.replace("playlist:Archived", {listed, item});
        QVERIFY(deletePlaylist(session.store, "playlist:Archived"));
        const auto deleted = deletedPlaylists(session.store);
        QCOMPARE(deleted.size(), 1);
        emit session.app.windowRequested("deleted-playlists");
        auto *recovery = session.widget->findChild<QDialog *>("deletedPlaylistsDialog");
        QVERIFY(recovery && recovery->isVisible());
        recovery->reject();
        session.store.setProgress(item, 120);
        session.store.setSetting("localLyrics:" + item.id, "private draft");
        session.store.setSetting("music-lyrics-timing-" + item.id, -400);
        VideoPairings pairings(session.store.profileDir());
        const auto video = makeVideo(dir.filePath("silent.y4m"));
        QVERIFY(video);
        QString error;
        QVERIFY2(pairings.replace(item.id, {}, video, &error), qPrintable(error));
        std::optional<VideoPairing> occupied;
        if (collision) {
            Track target;
            target.path = renamed;
            occupied = makeVideo(dir.filePath("other.y4m"));
            QVERIFY(occupied);
            QVERIFY2(pairings.replace(localId(target), {}, occupied, &error), qPrintable(error));
        }
        QSignalSpy notices(&session.app, &App::notification);
        session.app.enqueue(item);
        enterNewName(session.widget.get(), "after");
        emit session.widget->renameRequested(*song);
        QTRY_COMPARE(session.store.items("favorites").first().url.toLocalFile(), renamed);
        QCOMPARE(session.store.items("favorites").first().extra.value("savedAt").toInteger(), savedAt);
        const auto result = session.store.items("history").first();
        QCOMPARE(result.extra.value("watchedAt").toString(), "2026-01-01T00:00:00Z");
        QCOMPARE(result.extra.value("positionMs").toInteger(), 120);
        QCOMPARE(result.extra.value("playedMs").toInteger(), 95);
        QCOMPARE(result.extra.value("source").toString(), "autoplay");
        QVERIFY(result.extra.value("skipped").toBool());
        QCOMPARE(result.url.toLocalFile(), renamed);
        QVERIFY(result.id != item.id);
        QVERIFY(matchesFile(result, {music}));
        QCOMPARE(session.store.progress(result), 120);
        QCOMPARE(session.store.progress(item), 0);
        QCOMPARE(session.store.setting("localLyrics:" + result.id).toString(), "private draft");
        QVERIFY(!session.store.setting("localLyrics:" + item.id).isValid());
        QCOMPARE(session.store.setting("music-lyrics-timing-" + result.id).toInt(), -400);
        QVERIFY(!session.store.setting("music-lyrics-timing-" + item.id).isValid());
        QCOMPARE(session.store.count("playlist:Repeat"), 2);
        if (collision) {
            QVERIFY(pairings.get(item.id) == video);
            QVERIFY(pairings.get(result.id) == occupied);
            QVERIFY(!notices.isEmpty());
            QVERIFY(notices.last().first().toString().contains("Both pairings were kept"));
        } else {
            QVERIFY(!pairings.get(item.id));
            QVERIFY(pairings.get(result.id) == video);
        }
        QCOMPARE(session.store.items("playlist:Repeat").last().id, result.id);
        const auto restored = session.store.items(named);
        QCOMPARE(restored.size(), 3);
        QCOMPARE(restored.first().toJson(), header.toJson());
        for (const auto &entry : {restored.at(1), restored.at(2)}) {
            QCOMPARE(entry.id, result.id);
            QVERIFY(matchesFile(entry, {music}));
        }
        QVERIFY(!restored.at(1).extra.contains("playlistId"));
        QCOMPARE(restored.at(2).extra.value("playlistId").toString(), "local:second");
        QCOMPARE(restored.at(2).extra.value("playlistTitle").toString(), "Repeat");
        QVERIFY(restorePlaylist(session.store, deleted.first().id, "Archived"));
        const auto recovered = session.store.items("playlist:Archived");
        QCOMPARE(recovered.size(), 2);
        for (const auto &entry : recovered) {
            QCOMPARE(entry.id, result.id);
            QVERIFY(matchesFile(entry, {music}));
        }
        QCOMPARE(session.app.queue().first().id, result.id);
        QTRY_COMPARE(session.table->model()->index(0, 0).data().toString(), "after");
        QVERIFY(session.store.setting("localMusicMoves").toMap().isEmpty());
    }

    void savedLinksRequireApprovalAfterRestart_data() {
        QTest::addColumn<QString>("action");
        for (const auto *action : {"confirm", "cancel", "rename", "profile", "file", "queue", "playlist",
                                   "reordered", "mixed", "currentInQueue"})
            QTest::newRow(action) << QString::fromLatin1(action);
    }

    void savedLinksRequireApprovalAfterRestart() {
        QFETCH(QString, action);
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto music = dir.filePath("music");
        const auto profile = dir.filePath("profile");
        const auto path = music + "/before.wav";
        QVERIFY(QDir().mkpath(music));
        QVERIFY(audio(path));
        const auto original = readMetadata(path);
        QVERIFY(original);
        auto old = localItem(*original);
        old.extra.insert("playlistTitle", "Retained context");
        auto clip = *original;
        clip.cuePath = music + "/record.cue";
        clip.cueStartUs = 0;
        const auto segment = localItem(clip);
        const auto list = QStringLiteral("playlist:Repeat");
        {
            Session seed(profile);
            emit seed.widget->addFolderRequested(music);
            QTRY_COMPARE(seed.table->model()->rowCount(), 1);
            seed.store.replace(list, {old, segment, old});
            seed.store.save("favorites", old);
            if (action == "rename") {
                seed.store.setProgress(old, 120);
                seed.store.setSetting("localLyrics:" + old.id, "Original draft");
            }
            seed.app.enqueue(old);
        }
        if (action == "mixed") {
            QVERIFY(QFile::rename(path, path + ".old"));
            QVERIFY(audio(path, 1));
            auto middle = readMetadata(path);
            QVERIFY(middle);
            Store store(profile);
            store.save("watchLater", localItem(*middle));
        }
        QVERIFY(audio(path, 2, true));
        auto updated = readMetadata(path);
        QVERIFY(updated);
        updated->root = music;
        const auto replacement = localItem(*updated);
        QVERIFY(!matchesFile(old, {music}));
        {
            Session current(profile);
            QTRY_COMPARE(current.table->model()->rowCount(), 1);
            const auto active = current.store.profileId();
            QCOMPARE(current.app.queue().size(), 1);
            QCOMPARE(current.app.queue().first().extra.value("revision"), old.extra.value("revision"));
            auto fresh = replacement;
            fresh.extra["label"] = "Keep this copy";
            QObject observer;
            if (action == "confirm") {
                current.store.replace("playlist:Mixed", {old, fresh});
                current.store.replace("playlist:Edited", {old});
                connect(
                    &current.app, &App::queueChanged, &observer,
                    [&] {
                        current.store.replace("playlist:Late", {old});
                        current.store.replace("playlist:Edited", {old, old});
                    },
                    Qt::SingleShotConnection);
            }
            if (action == "currentInQueue")
                current.app.enqueue(fresh);
            QSignalSpy messages(&current.app, &App::notification);
            emit current.widget->repairSavedRequested(*updated);
            QPointer<QMessageBox> prompt = current.widget->findChild<QMessageBox *>("repairSavedLinks");
            if (action == "mixed" || action == "currentInQueue") {
                QVERIFY(!prompt);
                QVERIFY(!messages.isEmpty());
            } else {
                QVERIFY(prompt && prompt->isVisible());
                QVERIFY(prompt->defaultButton() == prompt->button(QMessageBox::Cancel));
                QCOMPARE(prompt->textFormat(), Qt::PlainText);
                QVERIFY(prompt->text().contains(old.title));
                QVERIFY(prompt->text().contains(replacement.title));
                if (action == "profile") {
                    QVERIFY(current.store.switchProfile(current.store.addProfile("New")));
                    QVERIFY(!prompt || !prompt->isVisible());
                    QCOMPARE(current.store.count(list), 0);
                    QVERIFY(current.store.switchProfile(active));
                } else {
                    if (action == "file")
                        QVERIFY(audio(path, 3));
                    if (action == "queue")
                        current.app.enqueue(old);
                    if (action == "playlist")
                        current.store.replace(list, {old, segment});
                    if (action == "reordered")
                        current.store.replace(list, {old, old, segment});
                    const bool decline = action == "cancel" || action == "rename";
                    prompt->button(decline ? QMessageBox::Cancel : QMessageBox::Yes)->click();
                    if (action == "rename") {
                        current.store.replace("playlist:Current", {fresh});
                        current.app.enqueue(fresh);
                        enterNewName(current.widget.get(), "after");
                        emit current.widget->renameRequested(*updated);
                        QTRY_VERIFY(!messages.isEmpty());
                        const auto renamed = current.store.items("playlist:Current").first();
                        QCOMPARE(renamed.url.toLocalFile(), music + "/after.wav");
                        QVERIFY(matchesFile(renamed, {music}));
                        QCOMPARE(current.store.progress(old), 120);
                        QCOMPARE(current.store.progress(renamed), 0);
                        QCOMPARE(current.store.setting("localLyrics:" + old.id).toString(), "Original draft");
                        QVERIFY(!current.store.setting("localLyrics:" + renamed.id).isValid());
                        QCOMPARE(current.app.queue().last().url, renamed.url);
                        QVERIFY(matchesFile(current.app.queue().last(), {music}));
                    }
                }
            }
            if (action == "currentInQueue")
                QCOMPARE(current.app.queue().last().toJson(), fresh.toJson());
            if (action == "confirm") {
                const auto mixed = current.store.items("playlist:Mixed");
                QCOMPARE(mixed.size(), 2);
                QVERIFY(matchesFile(mixed.first(), {music}));
                QCOMPARE(mixed.last().toJson(), fresh.toJson());
                QCOMPARE(current.store.items("playlist:Late").first().toJson(), old.toJson());
                const auto edited = current.store.items("playlist:Edited");
                QCOMPARE(edited.size(), 2);
                for (const auto &entry : edited)
                    QCOMPARE(entry.toJson(), old.toJson());
            }
            const auto expected = action == "confirm" ? replacement : old;
            QCOMPARE(current.app.queue().first().extra.value("revision"), expected.extra.value("revision"));
            QCOMPARE(current.store.items("favorites").first().extra.value("revision"),
                     expected.extra.value("revision"));
            const auto songs = current.store.items(list);
            QCOMPARE(songs.size(), action == "playlist" ? 2 : 3);
            const int cue = action == "reordered" ? 2 : 1;
            QCOMPARE(songs.at(cue).toJson(), segment.toJson());
            for (int i = 0; i < songs.size(); ++i) {
                if (i == cue)
                    continue;
                QCOMPARE(songs.at(i).extra.value("revision"), expected.extra.value("revision"));
                QCOMPARE(songs.at(i).extra.value("playlistTitle").toString(), "Retained context");
            }
        }
        Session replay(profile);
        const bool twoQueued = action == "queue" || action == "currentInQueue" || action == "rename";
        QCOMPARE(replay.app.queue().size(), twoQueued ? 2 : 1);
        if (action == "rename")
            QVERIFY(matchesFile(replay.app.queue().last(), {music}));
        QCOMPARE(matchesFile(replay.app.queue().first(), {music}), action == "confirm");
        QSignalSpy played(&replay.app, &App::playRequested);
        QSignalSpy requests(&replay.app, &App::resolveRequested);
        replay.app.playIndex(0);
        if (action == "confirm") {
            QTRY_COMPARE(played.size(), 1);
            QCOMPARE(replay.app.source().url, replacement.url);
        } else {
            QTRY_COMPARE(replay.app.state().status, PlaybackStatus::Error);
            QCOMPARE(played.size(), 0);
        }
        QCOMPARE(requests.size(), 0);
    }

    void replacedMoveDestinationWithdrawsRepairOffer() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto music = dir.filePath("music");
        QVERIFY(QDir().mkpath(music));
        const auto old = music + "/before.wav";
        const auto destination = music + "/after.wav";
        QVERIFY(audio(old));
        auto track = readMetadata(old);
        QVERIFY(track);
        Session session(dir.filePath("profile"));
        emit session.widget->addFolderRequested(music);
        QTRY_COMPARE(session.table->model()->rowCount(), 1);
        session.store.save("favorites", localItem(*track));
        const auto saved = session.store.items("favorites").first();
        QVERIFY(saved.extra.value("savedAt").toInteger() > 0);
        QVERIFY(QFile::rename(old, destination));
        emit session.widget->refreshRequested(false);
        QTRY_VERIFY(session.store.setting("localMusicMoves").toMap().contains(old));
        QVERIFY(audio(destination, 1, true));
        emit session.widget->refreshRequested(false);
        QTRY_COMPARE(session.table->model()->index(0, 0).data().toString(), "Echo");
        QVERIFY(session.store.setting("localMusicMoves").toMap().isEmpty());
        QCOMPARE(session.store.items("favorites").first().toJson(), saved.toJson());
    }

    void onlineLyricsRequiresActionAndKeepsUnsavedChanges() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Session session(dir.filePath("profile"));
        Track track;
        track.title = "Fixture";
        track.path = dir.filePath("fixture.flac");
        auto &sources = PlaybackSources::forApp(session.app);
        QSignalSpy requests(&sources, &PlaybackSources::lyricsRequested);
        bool current = true;
        showLyrics(session.widget.get(), session.app, track, {}, [&] { return current; }, {});
        auto *editor = session.widget->findChild<QPlainTextEdit *>("lyricsEditor");
        auto *search = session.widget->findChild<QPushButton *>("searchOnlineLyrics");
        auto *save = editor ? editor->window()->findChild<QPushButton *>("primary") : nullptr;
        QVERIFY(editor && search && save);
        QCOMPARE(editor->window()->objectName(), "lyricsReader");
        auto *tabs = editor->window()->findChild<QTabWidget *>();
        auto *plain = editor->window()->findChild<QPlainTextEdit *>("plainLyrics");
        QVERIFY(tabs && plain);
        QVERIFY(!tabs->isTabVisible(tabs->indexOf(plain)));
        QCOMPARE(requests.size(), 0);
        search->click();
        QCOMPARE(requests.size(), 1);
        QCOMPARE(requests.first().first().value<MediaItem>().id, localId(track));
        const auto key = "localLyrics:" + localId(track);
        session.store.setSetting(key, "[00:00.12]Fixture text");
        QCOMPARE(editor->toPlainText(), "[00:00.12]Fixture text");
        QVERIFY(tabs->isTabVisible(tabs->indexOf(plain)));
        tabs->setCurrentWidget(plain);
        QVERIFY(plain->isVisible());
        tabs->setCurrentWidget(editor);
        QVERIFY(!plain->isVisible());
        editor->setPlainText("local draft");
        session.store.setSetting(key, "external replacement");
        QCOMPARE(editor->toPlainText(), "local draft");
        save->click();
        QCOMPARE(session.store.setting(key).toString(), "external replacement");
        current = false;
        search->click();
        QCOMPARE(requests.size(), 1);
        QCOMPARE(editor->toPlainText(), "local draft");
    }

    void timedLyricsRespectFileOffsetAndReadingSettings() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Session session(dir.filePath("profile"));
        Track track;
        track.title = "Generated recording";
        track.path = dir.filePath("recording.flac");
        const auto id = localId(track);
        const auto saved = QStringLiteral("[offset:+1000]\n[00:03.100]Cue A\n[00:05.100]Cue B");
        session.store.setSetting("localLyrics:" + id, saved);
        PlayerState state;
        state.item = localItem(track);
        state.seekable = true;
        state.positionMs = 2100;
        state.durationMs = 20000;
        state.status = PlaybackStatus::Paused;
        session.app.updateState(state);
        showLyrics(session.widget.get(), session.app, track, {}, [] { return true; }, {});
        auto *editor = session.widget->findChild<QPlainTextEdit *>("lyricsEditor");
        QVERIFY(editor);
        auto *reader = editor->window();
        auto *tabs = reader->findChild<QTabWidget *>();
        auto *timed = reader->findChild<QPlainTextEdit *>("timedLyrics");
        auto *settings = reader->findChild<QPushButton *>("lyricsSettings");
        auto *stamp = reader->findChild<QPushButton *>("stampLyrics");
        QVERIFY(tabs && timed && settings && stamp);
        QVERIFY(!timed->extraSelections().isEmpty());
        tabs->setCurrentWidget(editor);
        editor->setPlainText("[offset:+1000]\nDraft");
        editor->moveCursor(QTextCursor::End);
        stamp->click();
        QCOMPARE(editor->toPlainText(), "[offset:+1000]\n[00:03.100]Draft");
        settings->click();
        QPointer<QDialog> preferences = reader->findChild<QDialog *>("lyricsAppearance");
        QVERIFY(preferences && preferences->isVisible());
        preferences->findChild<QComboBox *>("lyricsTextSize")->setCurrentIndex(2);
        preferences->findChild<QCheckBox *>("centerLyrics")->click();
        preferences->findChild<QSpinBox *>("lyricsOffset")->setValue(500);
        preferences->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Save)->click();
        QTRY_VERIFY(preferences.isNull());
        QCOMPARE(editor->toPlainText(), "[offset:+1000]\n[00:03.100]Draft");
        QCOMPARE(tabs->currentWidget(), editor);
        editor->moveCursor(QTextCursor::End);
        stamp->click();
        QCOMPARE(editor->toPlainText(), "[offset:+1000]\n[00:02.600]Draft");
        editor->setPlainText("[offset:1000]\n[offset:-500]\nConflict");
        editor->moveCursor(QTextCursor::End);
        stamp->click();
        QCOMPARE(editor->toPlainText(), "[offset:1000]\n[offset:-500]\nConflict");
        tabs->setCurrentWidget(timed);
        QCOMPARE(timed->font().pixelSize(), 26);
        QVERIFY(timed->document()->defaultTextOption().alignment() & Qt::AlignHCenter);
        QVERIFY(timed->extraSelections().isEmpty());
        state.positionMs = 2700;
        session.app.updateState(state);
        QVERIFY(!timed->extraSelections().isEmpty());
        QSignalSpy seeks(&session.app, &App::seekRequested);
        QTest::keyClick(timed, Qt::Key_Return);
        QCOMPARE(seeks.size(), 1);
        QCOMPARE(seeks.first().first().toLongLong(), 2600);
        QCOMPARE(session.store.setting("localLyrics:" + id).toString(), saved);
        QCOMPARE(session.store.setting("music-lyrics-timing-" + id).toInt(), 500);
    }

    void lyricsStopWritingWhenIncognitoBegins() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Session session(dir.filePath("profile"));
        Track track;
        track.path = dir.filePath("recording.flac");
        const auto key = "localLyrics:" + localId(track);
        session.store.setSetting(key, "Private draft");
        showLyrics(session.widget.get(), session.app, track, {}, [] { return true; }, {});
        auto *editor = session.widget->findChild<QPlainTextEdit *>("lyricsEditor");
        QVERIFY(editor);
        auto *dialog = editor->window();
        auto *stamp = dialog->findChild<QPushButton *>("stampLyrics");
        auto *reset = dialog->findChild<QPushButton *>("resetLyrics");
        auto *save = dialog->findChild<QPushButton *>("primary");
        auto *prefs = dialog->findChild<QPushButton *>("lyricsSettings");
        auto *tabs = dialog->findChild<QTabWidget *>();
        QVERIFY(stamp && reset && save && prefs && tabs);
        tabs->setCurrentWidget(editor);
        PlayerState state;
        state.item = localItem(track);
        for (auto status : {PlaybackStatus::Loading, PlaybackStatus::Error, PlaybackStatus::Stopped}) {
            state.status = status;
            session.app.updateState(state);
            QVERIFY(!stamp->isEnabled());
        }
        editor->setPlainText("Keep my changes");
        QTimer::singleShot(0, editor, [&] {
            auto *confirm = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
            QVERIFY(confirm);
            session.store.setSetting("incognito", true);
            confirm->button(QMessageBox::Reset)->click();
        });
        reset->click();
        QCOMPARE(session.store.setting(key).toString(), "Private draft");
        QCOMPARE(editor->toPlainText(), "Keep my changes");
        QVERIFY(!reset->isEnabled() && !save->isEnabled() && !prefs->isEnabled());
        save->click();
        QCOMPARE(session.store.setting(key).toString(), "Private draft");
        session.store.setSetting("incognito", false);
        QVERIFY(reset->isEnabled() && save->isEnabled() && prefs->isEnabled());
        save->click();
        QCOMPARE(session.store.setting(key).toString(), "Keep my changes");
    }

    void resetDoesNotEraseNewLyricsDuringConfirmation() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Session session(dir.filePath("profile"));
        Track track;
        track.path = dir.filePath("local.flac");
        const auto key = "localLyrics:" + localId(track);
        session.store.setSetting(key, "Initial fixture");
        showLyrics(session.widget.get(), session.app, track, {}, [] { return true; }, {});
        auto *editor = session.widget->findChild<QPlainTextEdit *>("lyricsEditor");
        QVERIFY(editor);
        QPushButton *reset = nullptr;
        for (auto *button : editor->window()->findChildren<QPushButton *>())
            if (button->text() == "Reset")
                reset = button;
        QVERIFY(reset && reset->isEnabled());
        QTimer::singleShot(0, editor, [&] {
            auto *confirm = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
            QVERIFY(confirm);
            session.store.setSetting(key, "Changed during reset");
            confirm->button(QMessageBox::Reset)->click();
        });
        reset->click();
        QCOMPARE(session.store.setting(key).toString(), "Changed during reset");
        QCOMPARE(editor->toPlainText(), "Changed during reset");
    }

    void failedEmbeddedSaveKeepsDraftAndConcurrentChanges() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Session session(dir.filePath("profile"));
        Track track;
        track.title = "A song";
        track.path = dir.filePath("song.mp3");
        const auto id = localId(track);
        const auto key = "localLyrics:" + id;
        LocalLyrics source;
        source.source = "song.ttml";
        source.text = "<tt><body><p begin='1s' dur='1s'>First</p></body></tt>";
        source.lines = parseTimedLyrics(source.text, "ttml");
        std::function<void(bool)> completion;
        showLyrics(
            session.widget.get(), session.app, track, source, [] { return true; },
            [&](const QString &text, std::function<void(bool)> done) {
                QCOMPARE(text, "draft to keep");
                completion = std::move(done);
            });
        auto *editor = session.widget->findChild<QPlainTextEdit *>("lyricsEditor");
        QVERIFY(editor);
        auto *dialog = qobject_cast<QDialog *>(editor->window());
        QVERIFY(dialog);
        auto *tabs = dialog->findChild<QTabWidget *>();
        auto *save = dialog->findChild<QPushButton *>("primary");
        auto *embed = dialog->findChild<QPushButton *>("embedLyrics");
        auto *timed = dialog->findChild<QPlainTextEdit *>("timedLyrics");
        QVERIFY(tabs && save && embed && timed);
        QCOMPARE(tabs->currentIndex(), 0);
        QCOMPARE(timed->toPlainText(), "First");
        QCOMPARE(editor->toPlainText(), "[00:01.000]First");
        save->click();
        QCOMPARE(tabs->currentIndex(), 0);
        QVERIFY(!session.store.setting(key).isValid());
        tabs->setCurrentWidget(editor);
        editor->setPlainText("draft to keep");
        QTimer::singleShot(0, this, [] {
            auto *box = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
            QVERIFY(box);
            box->button(QMessageBox::Yes)->click();
        });
        embed->click();
        QVERIFY(completion);
        QVERIFY(!dialog->isEnabled());
        completion(false);
        QVERIFY(dialog->isVisible());
        QVERIFY(dialog->isEnabled());
        QCOMPARE(editor->toPlainText(), "draft to keep");
        session.store.setSetting(key, "newer draft");
        save->click();
        QCOMPARE(session.store.setting(key).toString(), "newer draft");
        QCOMPARE(editor->toPlainText(), "draft to keep");
        QPointer<QDialog> guard(dialog);
        QVERIFY(session.store.switchProfile(session.store.addProfile("other")));
        QTRY_VERIFY(!guard || !guard->isVisible());
        QVERIFY(!session.store.setting(key).isValid());
    }

    void hiddenCueFileAndFolderAreIndependent() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.filePath("profiles"));
        LocalCatalog catalog(store);
        auto folder = dir.filePath("music");
        QVERIFY(QDir().mkpath(folder + "/separate"));
        const auto path = folder + "/original.wav";
        QVERIFY(audio(path));
        auto song = readMetadata(path);
        QVERIFY(song);
        song->root = folder;
        auto clip = *song;
        clip.cuePath = folder + "/set.cue";
        clip.cueStartUs = 0;
        clip.cueEndUs = 500000;
        auto second = clip;
        second.cueStartUs = 500000;
        second.cueEndUs = -1;
        catalog.reset({*song});
        catalog.hide({clip});
        catalog.loadProfile();
        catalog.reset({*song});
        QVERIFY(!catalog.allowsClip(clip));
        QVERIFY(catalog.allowsClip(second));
        QVERIFY(catalog.allows(localItem(*song)));
        catalog.hide({*song});
        const auto next = folder + "/renamed.wav";
        QVERIFY(QFile::rename(path, next));
        QVERIFY(audio(path, 1));
        auto replacement = readMetadata(path);
        auto renamed = readMetadata(next);
        QVERIFY(replacement && renamed);
        replacement->root = renamed->root = folder;
        catalog.reset({*replacement, *renamed});
        QVERIFY(catalog.find(path));
        QVERIFY(!catalog.find(next));
        auto other = *replacement;
        other.path = folder + "/separate/included.wav";
        catalog.reset({*replacement, *renamed, other});
        catalog.exclude(folder + "/separate");
        QVERIFY(!catalog.allowsCollection(folder + "/separate/private.m3u"));
        QVERIFY(catalog.allowsCollection(folder + "/mix.m3u"));
    }

    void compactLyricsFollowCurrentFolderAccess() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto music = dir.filePath("music");
        QVERIFY(QDir().mkpath(music));
        const auto file = music + "/song.wav";
        QVERIFY(audio(file));
        QFile sidecar(music + "/song.lrc");
        QVERIFY(sidecar.open(QIODevice::WriteOnly));
        const QByteArray lines = "[00:00.000]First cue\n[00:00.400]Next cue\n";
        QCOMPARE(sidecar.write(lines), lines.size());
        sidecar.close();
        Session session(dir.filePath("profile"));
        auto &app = session.app;
        installLyricDisplays(app);
        auto &sources = PlaybackSources::forApp(app);
        QSignalSpy inlineLines(&sources, &PlaybackSources::lyricLineChanged);
        QSignalSpy network(&app, &App::resolveRequested);
        emit session.widget->addFolderRequested(music);
        QTRY_COMPARE(session.table->model()->rowCount(), 1);
        emit session.table->activated(session.table->model()->index(0, 0));
        QTRY_COMPARE(app.source().url.toLocalFile(), file);
        auto state = app.state();
        state.status = PlaybackStatus::Playing;
        state.positionMs = 100;
        app.updateState(state);
        session.store.setSetting("miniPlayerLyrics", true);
        emit app.windowRequested("mini-lyrics-show");
        emit app.windowRequested("compact-lyrics");
        QPointer<QDialog> compact;
        for (auto *window : QApplication::topLevelWidgets()) {
            if (window->objectName() == "compactLyrics" && window->isVisible())
                compact = qobject_cast<QDialog *>(window);
        }
        QVERIFY(compact);
        const auto close = qScopeGuard([&] {
            if (compact)
                compact->reject();
        });
        auto *line = compact->findChild<QLabel *>("timedLyrics");
        QVERIFY(line);
        QTRY_COMPARE(line->text(), "First cue");
        QVERIFY(!inlineLines.isEmpty());
        QCOMPARE(inlineLines.last().first().toString(), state.item.key());
        QCOMPARE(inlineLines.last().last().toString(), "First cue");
        state.positionMs = 500;
        app.updateState(state);
        QCOMPARE(line->text(), "Next cue");
        const auto key = "localLyrics:" + state.item.id;
        const auto draft = QStringLiteral("[00:00.100]Saved cue");
        session.store.setSetting(key, draft);
        QTRY_COMPARE(line->text(), "Saved cue");
        QCOMPARE(inlineLines.last().last().toString(), "Saved cue");
        emit session.widget->removeFolderRequested(music);
        QTRY_VERIFY(line->text().isEmpty());
        QVERIFY(!line->isVisible());
        QVERIFY(inlineLines.last().last().toString().isEmpty());
        QVERIFY(!activeLyricTrack(app));
        QCOMPARE(session.store.setting(key).toString(), draft);
        QVERIFY(QFile::exists(file));
        QVERIFY(sidecar.open(QIODevice::ReadOnly));
        QCOMPARE(sidecar.readAll(), lines);
        sidecar.close();
        emit session.widget->addFolderRequested(music);
        QTRY_COMPARE(session.table->model()->rowCount(), 1);
        QTRY_COMPARE(line->text(), "Saved cue");
        QCOMPARE(inlineLines.last().last().toString(), "Saved cue");
        QVERIFY(network.isEmpty());
    }

    void activeLyricsUseCurrentCueAndRejectAReplacedSheet() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto music = dir.filePath("music");
        QVERIFY(QDir().mkpath(music));
        QVERIFY(audio(music + "/album.wav"));
        QFile sheet(music + "/album.cue");
        QVERIFY(sheet.open(QIODevice::WriteOnly));
        const QByteArray cues =
            "FILE \"album.wav\" WAVE\nTRACK 01 AUDIO\nTITLE \"Part\"\nINDEX 01 00:00:30\n";
        QCOMPARE(sheet.write(cues), cues.size());
        sheet.close();
        QFile sidecar(music + "/album.lrc");
        QVERIFY(sidecar.open(QIODevice::WriteOnly));
        const QByteArray lines = "[00:00.100]Earlier\n[00:00.600]Cue line\n";
        QCOMPARE(sidecar.write(lines), lines.size());
        sidecar.close();
        Session session(dir.filePath("profile"));
        QVERIFY(!activeLyricTrack(session.app));
        emit session.widget->addFolderRequested(music);
        auto *model = session.table->model();
        QTRY_COMPARE(model->rowCount(), 2);
        const auto row = model->index(0, 0).data().toString() == "Part" ? 0 : 1;
        QCOMPARE(model->index(row, 0).data().toString(), "Part");
        QSignalSpy play(&session.app, &App::playRequested);
        emit session.table->activated(model->index(row, 0));
        QTRY_COMPARE(play.size(), 1);
        const auto clip = activeLyricTrack(session.app);
        QVERIFY(clip && clip->isCue());
        QCOMPARE(clip->cueStartUs, 400000);
        const auto lyrics = localLyrics(*clip);
        QCOMPARE(lyrics.lines.size(), 1);
        QCOMPARE(lyrics.lines.first().text, "Cue line");
        QCOMPARE(lyrics.lines.first().startMs, 200);
        QVERIFY(sheet.open(QIODevice::Append));
        QVERIFY(sheet.write("REM modified\n") > 0);
        sheet.close();
        QVERIFY(!activeLyricTrack(session.app));
    }

    void changedAudioAndCueAreRejected() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto path = dir.filePath("album.wav");
        QVERIFY(audio(path));
        auto track = readMetadata(path);
        QVERIFY(track);
        const auto song = localItem(*track);
        QVERIFY(matchesFile(song, {dir.path()}));
        track->cuePath = dir.filePath("album.cue");
        QFile cue(track->cuePath);
        QVERIFY(cue.open(QIODevice::WriteOnly));
        QVERIFY(cue.write("FILE \"album.wav\" WAVE\n") > 0);
        cue.close();
        track->cueRevision = fileRevision(track->cuePath);
        track->cueStartUs = 0;
        track->cueEndUs = 500000;
        const auto item = localItem(*track);
        QVERIFY(song.id != item.id);
        QVERIFY(matchesFile(item, {dir.path()}));
        QVERIFY(cue.open(QIODevice::Append));
        QVERIFY(cue.write("TRACK 02 AUDIO\n") > 0);
        cue.close();
        QVERIFY(!matchesFile(localItem(*track), {dir.path()}));
        QVERIFY(cue.remove());
        QVERIFY(!matchesFile(item, {dir.path()}));
        QVERIFY(matchesFile(song, {dir.path()}));
        QVERIFY(QFile::rename(path, path + ".previous"));
        QVERIFY(audio(path, 1));
        QVERIFY(!matchesFile(song, {dir.path()}));
    }
};

}

QTEST_MAIN(videre::library::LibraryTest)
#include "LibraryTest.moc"
