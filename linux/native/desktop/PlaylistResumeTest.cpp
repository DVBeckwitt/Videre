#include "PlaylistResume.h"
#include "core/app.h"
#include "recommendations/preferences.h"

#include <QTemporaryDir>
#include <QTest>

using namespace videre;

namespace {

MediaItem track(const QString &id, const QString &playlistId, Kind kind = Kind::Video) {
    MediaItem item;
    item.id = id;
    item.kind = kind;
    item.title = "Title " + id;
    item.durationMs = 120000;
    item.extra["playlistId"] = playlistId;
    item.extra["watchedAt"] = "2026-08-01T12:34:56.100Z";
    return item;
}

}

class PlaylistResumeTest : public QObject {
    Q_OBJECT
private slots:
    void playbackCheckpointIsProfileScopedAndReadOnly() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Store store(root.path());
        MediaItem playlist;
        playlist.kind = Kind::Playlist;
        playlist.id = "playlist:My local list";
        const auto id = recommendationPlaylistId(playlist);
        QVERIFY(validResumePlaylistId(id));
        QVERIFY(!id.contains("My local list"));
        const auto item = track("song0000001", id, Kind::Song);
        {
            App app(store);
            PlayerState state;
            state.item = item;
            state.durationMs = item.durationMs;
            state.status = PlaybackStatus::Playing;
            app.updateState(state);
            state.positionMs = 31000;
            state.status = PlaybackStatus::Paused;
            app.updateState(state);
        }
        const auto initial = store.profileId();
        const auto before = store.collections();
        const auto position = playlistPosition(store, id);
        QVERIFY(position);
        QCOMPARE(position->itemKey, item.key());
        QCOMPARE(position->title, item.title);
        QCOMPARE(position->positionMs, 31000);
        QCOMPARE(store.collections(), before);
        QVERIFY(store.switchProfile(store.addProfile("Second")));
        QVERIFY(!playlistPosition(store, id));
        QVERIFY(store.switchProfile(initial));
        QVERIFY(playlistPosition(store, id));
        store.remove("history", item);
        QVERIFY(!playlistPosition(store, id));
    }

    void localResumeRequiresTheCurrentPlaylistMemberEvenPastTheFirstHistoryPage() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Store store(root.path());
        const QString id = "local:local-id";
        const QString bucket = "playlist:Exercise";
        auto item = track("video000001", id);
        Items history;
        for (int i = 0; i < 64; ++i)
            history.append(track(QString::number(i), "PLother"));
        history.append(item);
        store.replace("history", history);
        store.setProgress(item, 22000);
        store.save(bucket, item);
        const auto position = playlistPosition(store, id, bucket);
        QVERIFY(position);
        QCOMPARE(position->itemKey, item.key());
        store.remove(bucket, item);
        QVERIFY(!playlistPosition(store, id, bucket));
        QVERIFY(playlistPosition(store, id));
    }

    void editedBookmarkRequiresTheSameDownloadEdit() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Store store(root.path());
        const QString id = "local:exercise";
        const QString bucket = "playlist:Exercise";
        const auto original = track("music000001", id, Kind::Song);
        auto cut = original;
        cut.extra["sponsorSegmentsRemoved"] = true;
        cut.extra["sponsorEditId"] = "0546b25b-ab35-468b-99b5-970df90c1acf";
        cut.url = QUrl::fromLocalFile(root.filePath("cut.m4a"));
        store.save("downloads", cut);
        store.save(bucket, cut);
        store.save("history", cut);
        store.setProgress(cut, 15000);
        const auto position = playlistPosition(store, id, bucket);
        QVERIFY(position);
        QCOMPARE(position->positionMs, 15000);
        QVERIFY(position->matches(cut));
        QVERIFY(!position->matches(original));
        store.replace(bucket, {original, cut});
        QVERIFY(playlistPosition(store, id, bucket));

        auto different = cut;
        different.extra["sponsorEditId"] = "8d89789c-b0bc-4187-9bfc-e5b262ec5170";
        QVERIFY(!position->matches(different));
        store.replace(bucket, {different});
        QVERIFY(!playlistPosition(store, id, bucket));

        cut.extra["playlistOccurrence"] = 1;
        store.save("history", cut);
        store.replace(bucket, {original, different, cut});
        QVERIFY(!playlistPosition(store, id, bucket));
        store.replace(bucket, {original, cut, different, cut});
        const auto second = playlistPosition(store, id, bucket);
        QVERIFY(second);
        QCOMPARE(second->occurrence, 1);
        cut.extra["playlistOccurrence"] = -1;
        store.save("history", cut);
        QVERIFY(!playlistPosition(store, id, bucket));
    }

    void newestMatchingHistoryEntryOwnsTheBookmark() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Store store(root.path());
        const QString id = "PLexample";
        auto older = track("video000001", id);
        auto latest = track("video000002", id);
        auto unrelated = track("video000003", "PLother");
        latest.extra["positionMs"] = 10;
        store.replace("history", {unrelated, latest, older});
        store.setProgress(older, 12000);
        store.setProgress(latest, 45000);
        store.setProgress(unrelated, 30000);
        const auto position = playlistPosition(store, id);
        QVERIFY(position);
        QCOMPARE(position->itemKey, latest.key());
        QCOMPARE(position->positionMs, 45000);
        store.setProgress(latest, 108000);
        QVERIFY(!playlistPosition(store, id));
        store.setProgress(latest, 0);
        QVERIFY(!playlistPosition(store, id));
        store.setProgress(latest, 2000);
        latest.live = true;
        store.save("history", latest);
        QVERIFY(!playlistPosition(store, id));
        latest.live = false;
        latest.durationMs = 0;
        store.save("history", latest);
        QVERIFY(!playlistPosition(store, id));
    }

    void privacyAndIdentifierGuards() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Store store(root.path());
        const QString id = "local:example-1";
        const auto item = track("local-audio", id, Kind::LocalAudio);
        store.save("history", item);
        store.setProgress(item, 3000);
        QVERIFY(playlistPosition(store, id));
        store.setSetting("incognito", true);
        QVERIFY(!playlistPosition(store, id));
        store.setSetting("incognito", false);
        store.setSetting("rememberHistory", false);
        QVERIFY(!playlistPosition(store, id));
        store.setSetting("rememberHistory", true);
        store.setSetting("musicHistoryRecordingPaused", true);
        QVERIFY(!playlistPosition(store, id));
        store.setSetting("musicHistoryRecordingPaused", false);
        auto authenticated = track("private", "PLprivate");
        authenticated.extra["authenticated"] = true;
        store.save("history", authenticated);
        store.setProgress(authenticated, 15000);
        QVERIFY(!playlistPosition(store, "PLprivate"));
        for (const auto &invalid : QStringList{"", "local:", "IVPprivate", "playlist:private", "PLhas space",
                                               "PLkey\n", "https://fixture.invalid/list", "PL" + QString(241, 'x')}) {
            const auto rejected = track("invalid0001", invalid);
            store.save("history", rejected);
            store.setProgress(rejected, 2000);
            QVERIFY(!validResumePlaylistId(invalid));
            QVERIFY(!playlistPosition(store, invalid));
        }
    }
};

QTEST_MAIN(PlaylistResumeTest)
#include "PlaylistResumeTest.moc"
