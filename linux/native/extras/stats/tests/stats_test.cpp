// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#include "extras/stats/listening.h"
#include "extras/stats/stats.h"
#include "core/app.h"
#include "recommendations/ratings.h"

#include <QAction>
#include <QCheckBox>
#include <QPointer>
#include <QComboBox>
#include <QDialogButtonBox>
#include <QFileDialog>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLabel>
#include <QLineEdit>
#include <QMainWindow>
#include <QMessageBox>
#include <QPushButton>
#include <QTabBar>
#include <QTableView>
#include <QTemporaryDir>
#include <QTest>
#include <QUuid>
#include <algorithm>

using namespace videre;
using namespace videre::listening;

namespace {

const QString first = QStringLiteral("first_song1");
const QString second = QStringLiteral("other_song2");
const QString device = "device:" + QString(64, 'a');
const QString artist = "UC" + QString(22, 'A');

qint64 stamp(int day, int hour = 12) {
    return QDateTime(QDate(2024, 2, day), QTime(hour, 0)).toMSecsSinceEpoch();
}

MediaItem song(const QString &id = first, qint64 start = stamp(5), qint64 elapsed = 45'000) {
    MediaItem item;
    item.kind = id.startsWith("device:") ? Kind::LocalAudio : Kind::Song;
    item.id = id;
    item.title = id == first ? "Étude" : "Ballad";
    item.author = "Café";
    item.album = "Arrivals";
    if (item.kind == Kind::Song)
        item.authorId = artist;
    item.isPublic = item.kind == Kind::Song;
    item.durationMs = 120'000;
    item.extra["watchedAt"] = QDateTime::fromMSecsSinceEpoch(start).toUTC().toString(Qt::ISODateWithMs);
    item.extra["playedMs"] = elapsed;
    return item;
}

History read(const Store &store) {
    History data;
    for (const auto &item : store.items("history"))
        data.addRecent(item);
    for (const auto &row : store.items(eventsBucket))
        data.addStored(row);
    data.finish();
    return data;
}

struct Fixture {
    QTemporaryDir temp;
    Store store{temp.path()};
    App app{store};
    QMainWindow window;

    Fixture() { installStats(app, window); }
    void capture(const MediaItem &item) {
        store.save("history", item);
        emit app.musicListeningRecorded(item);
    }
};

}

class StatsTest : public QObject {
    Q_OBJECT
private slots:
    void ratingsAreIndependentAndValidated() {
        Fixture f;
        auto &store = f.store;
        QVERIFY(setRecordingRating(store, first, 5));
        QVERIFY(setRecordingRating(store, device, 1));
        QCOMPARE(recordingRatings(store).size(), 2);
        QCOMPARE(store.count("favorites"), 0);
        for (const auto &id : {"", "bad", "0123456789a\n", "device:/home/name", "queue:first_song1"})
            QVERIFY(!setRecordingRating(store, id, 3));
        QVERIFY(!setRecordingRating(store, second, -1));
        QVERIFY(!setRecordingRating(store, second, 6));
        QVERIFY(setRecordingRating(store, first, 0));
        QCOMPARE(recordingRatings(store).size(), 1);
        const auto profile = store.profileId();
        QVERIFY(store.switchProfile(store.addProfile("Other")));
        QVERIFY(recordingRatings(store).isEmpty());
        QVERIFY(store.switchProfile(profile));
        QCOMPARE(recordingRatings(store).value(device), 1);
        store.setSetting(recordingRatingsKey, QVariantMap{{"version", 1},
            {"ratings", QVariantMap{{first, 2.5}, {second, "3"}, {device, 4}, {"bad", 1}}}});
        QCOMPARE(recordingRatings(store).size(), 1);
        QCOMPARE(recordingRatings(store).value(device), 4);
        QVERIFY(setRecordingRating(store, device, 0));
        QVERIFY(!store.setting(recordingRatingsKey).isValid());
    }

    void checkpointsAndCompactHistoryRepresentTheSameStart() {
        Fixture f;
        auto &store = f.store;
        for (int day = 1; day <= 14; ++day) {
            auto item = song(first, stamp(day), 0);
            f.capture(item);
            item.extra["playedMs"] = day * 1000;
            f.capture(item);
        }
        QCOMPARE(store.count(eventsBucket), 14);
        QCOMPARE(store.count("history"), 1);
        auto data = read(store);
        QCOMPARE(data.events.size(), 14);
        auto totals = summarize(data, {}, {}, stamp(20));
        QCOMPARE(totals.plays, 14);
        QCOMPARE(totals.heardUs, 105'000'000);
        QCOMPARE(totals.songs.size(), 1);
        QCOMPARE(totals.calendar.size(), 14);
        store.removeMusicHistory(first, stamp(14));
        totals = summarize(read(store), {}, {}, stamp(20));
        QCOMPARE(totals.plays, 13);
        QCOMPARE(totals.heardUs, 91'000'000);
        store.removeMusicHistory(first, stamp(10));
        QCOMPARE(read(store).events.size(), 12);
        store.removeMusicHistory(first);
        QVERIFY(read(store).events.isEmpty());
    }

    void archiveDeduplicatesRowsAndDoesNotInferPublicAccess() {
        Fixture f;
        f.capture(song());
        const auto row = f.store.items(eventsBucket).first();
        History data;
        data.addStored(row);
        data.addStored(row);
        data.finish();
        QCOMPARE(data.events.size(), 1);
        QVERIFY(!data.itemFor(0).isPublic);
    }

    void archivePreservesAllArtistCreditsAndReleaseId() {
        Fixture f;
        auto item = song();
        item.album = {};
        item.extra["albumPlaylistId"] = "OLAK5uy_Fixture";
        item.extra["artistCredits"] = QJsonArray{QJsonObject{{"id", artist}, {"name", "Name One"}},
            QJsonObject{{"name", "Name Two"}}, QJsonObject{{"name", "Name Two"}}};
        f.capture(item);
        History data;
        data.addStored(f.store.items(eventsBucket).first());
        data.finish();
        Filter filter;
        filter.search = "Name Two";
        const auto stats = summarize(data, filter, {}, stamp(6));
        QCOMPARE(stats.artists.size(), 2);
        QCOMPARE(stats.artists.at(1).indices.size(), 1);
        QCOMPARE(stats.albums.size(), 1);
        QCOMPARE(stats.albums.first().key, "OLAK5uy_Fixture");
    }

    void calendarWindowsMeasuredTimeAndLegacyHistory() {
        Fixture f;
        auto &store = f.store;
        f.capture(song(first, stamp(1)));
        f.capture(song(first, stamp(21)));
        auto item = song(second, stamp(22));
        item.extra["downloaded"] = true;
        f.capture(item);
        auto third = song(device, stamp(28), 18'500);
        third.author = "CAFE";
        third.url = QUrl::fromLocalFile("/unlisted/path/Track.flac");
        third.extra["path"] = "/other/secret";
        f.capture(third);
        auto older = song("legacy_row1", stamp(20));
        older.extra.remove("playedMs");
        store.save("history", older);
        const auto data = read(store);
        const auto now = stamp(28);
        auto stats = summarize(data, {}, {}, now);
        QCOMPARE(stats.timeline.size(), 5);
        QCOMPARE(stats.plays, 4);
        QCOMPARE(stats.songs.size(), 3);
        QCOMPARE(stats.artists.size(), 1);
        QCOMPARE(stats.artists.first().indices.size(), 4);
        QCOMPARE(stats.heardUs, 153'500'000);
        QCOMPARE(stats.measured, 4);
        QCOMPARE(stats.calendar.value(QDate(2024, 2, 2)), 0);
        QCOMPARE(summarize(data, {}, {}, now - 1).plays, 3);
        Filter window;
        window.days = 7;
        stats = summarize(data, window, {}, now);
        QCOMPARE(stats.plays, 3);
        QCOMPARE(stats.songs.first().title, "Ballad");
        window.days = 0;
        window.first = QDate(2024, 2, 1);
        window.last = QDate(2024, 2, 21);
        QCOMPARE(summarize(data, window, {}, now).plays, 2);
        window = {};
        window.origin = Origin::Download;
        QCOMPARE(summarize(data, window, {}, now).plays, 1);
        window = {};
        window.search = "etude CAFE";
        QCOMPARE(summarize(data, window, {}, now).plays, 2);
        window = {};
        window.minimumRating = 4;
        const QMap<QString, int> ratings{{first, 5}, {second, 2}};
        QCOMPARE(summarize(data, window, ratings, now).plays, 2);
        window.minimumRating = 0;
        QCOMPARE(summarize(data, window, ratings, now).plays, 1);
        const auto report = recap(summarize(data, {}, {}, now), 2024, 2);
        QCOMPARE(report.value("format").toString(), "videre-music-recap");
        QCOMPARE(report.value("distinctSongs").toInt(), 3);
        QCOMPARE(report.value("recordedPlays").toInt(), 4);
        QCOMPARE(report.value("topSongs").toArray().size(), 3);
        QCOMPARE(report.value("topArtists").toArray().size(), 1);
        QCOMPARE(report.value("coverage").toObject().value("firstRecordedDate").toString(), "2024-02-01");
        QVERIFY(recap(stats, 2024, 1).isEmpty());
        const auto json = QJsonDocument(report).toJson();
        for (const auto &token : {device, artist, first, second, QString("/unlisted/"), QString("trackId")})
            QVERIFY(!json.contains(token.toUtf8()));
        for (const auto &row : store.items(eventsBucket)) {
            const auto text = row.extra.value("text").toString();
            QVERIFY(!text.contains("/unlisted/"));
            QVERIFY(!text.contains("/other/"));
        }
    }

    void archiveKeepsDistinctEventIdsAtTheSameMillisecond() {
        Fixture f;
        const auto item = song();
        f.capture(item);
        auto row = f.store.items(eventsBucket).first();
        History history;
        history.addRecent(item);
        history.addStored(row);
        auto copy = QJsonDocument::fromJson(row.extra.value("text").toString().toUtf8()).object();
        const auto label = copy.value("playedAt").toString().chopped(1) + "123Z";
        auto entry = copy.value("entry").toObject();
        entry["created"] = label;
        copy["entry"] = entry;
        copy["playedAt"] = label;
        row.id = QUuid::createUuid().toString(QUuid::WithoutBraces);
        copy["id"] = row.id;
        row.extra["text"] = QString::fromUtf8(QJsonDocument(copy).toJson());
        history.addStored(row);
        history.addStored(row);
        history.finish();
        QCOMPARE(history.events.size(), 2);
        QCOMPARE(summarize(history, {}, {}, stamp(7)).plays, 2);
        f.store.save(eventsBucket, row);
        const auto firstId = history.events.at(0).recordId;
        const auto otherId = history.events.at(1).recordId;
        QVERIFY(!firstId.isEmpty() && !otherId.isEmpty() && firstId != otherId);
        f.store.removeMusicHistory(first, stamp(5), firstId);
        QCOMPARE(f.store.count("history"), 1);
        const auto remaining = read(f.store);
        QCOMPARE(remaining.events.size(), 1);
        QCOMPARE(remaining.events.first().recordId, otherId);
        f.store.removeMusicHistory(first, stamp(5), otherId);
        QVERIFY(read(f.store).events.isEmpty());
        QCOMPARE(f.store.count("history"), 0);
    }

    void eachCompactPlayKeepsItsOwnVisibility() {
        auto item = song(first, stamp(8));
        item.extra["musicPlays"] = QJsonArray{
            QJsonObject{{"timeMs", stamp(5)}, {"playedMs", 6000}, {"authenticated", true}},
            QJsonObject{{"timeMs", stamp(6)}, {"playedMs", 12000}, {"isListed", false}},
            QJsonObject{{"timeMs", stamp(7)}, {"playedMs", 18000}}};
        History history;
        history.addRecent(item);
        history.finish();
        QCOMPARE(history.events.size(), 4);
        QVERIFY(history.itemFor(3).extra.value("authenticated").toBool());
        QVERIFY(!history.itemFor(2).extra.value("isListed").toBool(true));
        QVERIFY(history.itemFor(1).isPublic);
        Filter portable;
        portable.portableOnly = true;
        const auto filtered = summarize(history, portable, {}, stamp(9));
        QCOMPARE(filtered.plays, 2);
        QCOMPARE(filtered.heardUs, 63'000'000);
        QCOMPARE(filtered.calendar.firstKey(), QDate(2024, 2, 7));
        QVERIFY(recap(summarize(history, {}, {}, stamp(9)), 2024).isEmpty());
        item.extra.insert("authenticated", true);
        History withRestrictedMetadata;
        withRestrictedMetadata.addRecent(item);
        withRestrictedMetadata.finish();
        QCOMPARE(summarize(withRestrictedMetadata, portable, {}, stamp(9)).plays, 0);
    }

    void replayUsesTheMatchingVisibilityAndInstance() {
        Fixture f;
        auto save = [&](int day, bool privateTrack) {
            auto item = song(first, stamp(day));
            item.isPublic = !privateTrack;
            item.title = privateTrack ? "Account recording" : "Public recording";
            item.instanceId = privateTrack ? "private" : "public";
            if (privateTrack)
                item.extra["authenticated"] = true;
            f.store.save("history", item);
        };
        save(1, false);
        save(2, true);
        save(3, true);
        save(4, false);
        const auto history = read(f.store);
        QCOMPARE(history.events.size(), 4);
        for (const int index : {1, 2}) {
            const auto actual = history.itemFor(index);
            QCOMPARE(actual.title, "Account recording");
            QCOMPARE(actual.instanceId, "private");
            QVERIFY(!actual.isPublic);
            QVERIFY(actual.extra.value("authenticated").toBool());
        }
        QCOMPARE(history.itemFor(3).instanceId, "public");
        QVERIFY(history.itemFor(3).isPublic);
        Filter portable;
        portable.portableOnly = true;
        const auto report = recap(summarize(history, portable, {}, stamp(9)), 2024);
        QCOMPARE(report.value("recordedPlays").toInt(), 2);
        QVERIFY(!QJsonDocument(report).toJson().contains("Account recording"));
    }

    void restrictedPlaysRemainLocalWhenReplayedOrExported() {
        Fixture f;
        for (const bool unlisted : {false, true}) {
            auto item = song(unlisted ? first : second, stamp(unlisted ? 5 : 6));
            const auto field = unlisted ? "isListed" : "authenticated";
            item.extra.insert(field, !unlisted);
            f.capture(item);
            History archive;
            archive.addStored(f.store.items(eventsBucket).first());
            archive.finish();
            QCOMPARE(archive.events.size(), 1);
            const auto replay = archive.itemFor(0);
            QCOMPARE(replay.extra.value(field), QJsonValue(!unlisted));
            QVERIFY(!replay.isPublic);
        }
        QCOMPARE(read(f.store).events.size(), 2);
        QVERIFY(!f.store.exportProfile().value("collections").toObject().contains(eventsBucket));
        QVERIFY(!QJsonDocument(f.store.exportProfiles()).toJson().contains(first.toUtf8()));
    }

    void privateRecordingRatingsStayLocalAcrossEdits() {
        Fixture f;
        auto item = song();
        item.extra.insert("isListed", false);
        QVERIFY(setRecordingRating(f.store, first, 1));
        QVERIFY(setRecordingRating(f.store, second, 2));
        emit f.app.musicRatingRequested(item);
        auto *editor = f.window.findChild<QDialog *>("recordingRating");
        QVERIFY(editor);
        editor->findChild<QComboBox *>("stars")->setCurrentIndex(4);
        editor->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Save)->click();
        QCOMPARE(recordingRatings(f.store).value(first), 4);
        const auto settings = QJsonDocument(f.store.exportProfile().value("settings").toObject()).toJson();
        QVERIFY(!settings.contains(first.toUtf8()));
        QVERIFY(settings.contains(second.toUtf8()));
        QVERIFY(setRecordingRating(f.store, first, 5));
        QCOMPARE(recordingRatings(f.store).value(first), 5);
        QVERIFY(!QJsonDocument(f.store.exportProfiles()).toJson().contains(first.toUtf8()));
        QVERIFY(setRecordingRating(f.store, first, 0));
        QVERIFY(!recordingRatings(f.store).contains(first));
        f.store.setSetting("incognito", true);
        QVERIFY(!setRecordingRating(f.store, first, 3));
    }

    void exportedRecapOmitsRestrictedTitlesAndCounts() {
        Fixture f;
        auto item = song();
        item.extra.insert("authenticated", true);
        item.title = "Private song";
        item.author = "Private artist";
        f.capture(item);
        f.capture(song(second, stamp(6)));
        emit f.app.windowRequested("music-stats");
        auto *dialog = f.window.findChild<QDialog *>("musicStats");
        QVERIFY(dialog);
        auto *table = dialog->findChild<QTableView *>("listeningTable");
        QTRY_COMPARE(table->model()->rowCount(), 2);
        dialog->findChild<QTabBar *>("listeningTabs")->setCurrentIndex(5);
        const auto path = f.temp.filePath("recap.json");
        dialog->findChild<QPushButton *>("exportRecap")->click();
        auto *save = dialog->findChild<QFileDialog *>();
        QVERIFY(save);
        emit save->fileSelected(path);
        save->reject();
        QFile file(path);
        QVERIFY(file.open(QIODevice::ReadOnly));
        const auto bytes = file.readAll();
        QVERIFY(!bytes.contains("Private"));
        const auto json = QJsonDocument::fromJson(bytes).object();
        QCOMPARE(json.value("recordedPlays").toInt(), 1);
        QCOMPARE(json.value("distinctSongs").toInt(), 1);
    }

    void playlistAttributionExcludesAccountDetailsAndAlbumSources() {
        Fixture f;
        auto item = song();
        item.extra["playlistId"] = "local:mix1";
        item.extra["playlistTitle"] = "Evening";
        item.extra["accountId"] = "private-value";
        f.capture(item);
        const auto row = f.store.items(eventsBucket).first();
        const auto contents = row.extra.value("text").toString();
        QVERIFY(!contents.contains("private-value"));
        const auto ref = QJsonDocument::fromJson(contents.toUtf8()).object().value("playlist").toObject();
        QCOMPARE(ref.value("profileId").toString(), "portable");
        QCOMPARE(ref.value("kind").toString(), "local");
        QCOMPARE(ref.value("displayTitle").toString(), "Evening");
        item = song(second, stamp(6));
        item.extra["playlistId"] = "OLAK5uy_release";
        item.extra["playlistTitle"] = "A release";
        f.capture(item);
        item = song(second, stamp(7));
        item.extra["playlistId"] = "IVPprivate";
        item.extra["playlistTitle"] = "Private list";
        f.capture(item);
        const auto stats = summarize(read(f.store), {}, {}, stamp(8));
        QCOMPARE(stats.playlists.size(), 1);
        QCOMPARE(stats.playlists.first().title, "Evening");
        QCOMPARE(stats.playlists.first().indices.size(), 1);
    }

    void artistNamesOnlyMergeWithUniqueCatalogMatches() {
        Fixture f;
        f.capture(song());
        auto other = song(second, stamp(6));
        other.authorId = "UC" + QString(22, 'B');
        f.capture(other);
        f.capture(song(device, stamp(7)));
        const auto stats = summarize(read(f.store), {}, {}, stamp(8));
        QCOMPARE(stats.artists.size(), 3);
        QCOMPARE(stats.albums.size(), 1);
        QCOMPARE(stats.songs.first().title, "Ballad");
        QCOMPARE(stats.songs.first().key, device);
    }

    void invalidRowsAndUnmeasuredEvents() {
        Fixture f;
        auto item = song();
        item.extra.remove("playedMs");
        QVERIFY(record(f.store, item));
        const auto row = f.store.items(eventsBucket).first();
        const auto original = QJsonDocument::fromJson(row.extra.value("text").toString().toUtf8()).object();
        auto corrupt = [&](const QString &field, const QJsonValue &value) {
            auto broken = row;
            auto json = original;
            json.insert(field, value);
            broken.extra["text"] = QString::fromUtf8(QJsonDocument(json).toJson());
            History data;
            data.addStored(broken);
            QVERIFY(data.events.isEmpty());
        };
        corrupt("id", "stale");
        corrupt("source", "device");
        corrupt("elapsedMicroseconds", -1);
        corrupt("playedAt", "bad");
        corrupt("trackId", "file:///tmp/private");
        corrupt("isLegacy", 1);
        const auto stats = summarize(read(f.store), {}, {}, stamp(6));
        QCOMPARE(stats.plays, 1);
        QCOMPARE(stats.heardUs, -1);
        QCOMPARE(stats.measured, 0);
        item.kind = Kind::Video;
        QVERIFY(!record(f.store, item));
        item.kind = Kind::Song;
        item.extra["openedFile"] = true;
        QVERIFY(!record(f.store, item));
        item.extra.remove("openedFile");
        item.extra["watchedAt"] = QDateTime::currentDateTimeUtc().addDays(1).toString(Qt::ISODateWithMs);
        QVERIFY(!record(f.store, item));
    }

    void actualPlaybackStartPauseAndClearRespectPrivacy() {
        Fixture f;
        auto &app = f.app;
        auto &store = f.store;
        connect(&app, &App::resolveRequested, &app, [&](quint64 id, const MediaItem &item) {
            Source source;
            source.item = item;
            source.url = QUrl("https://fixture.invalid/" + item.id);
            emit app.resolved(id, source);
        });
        connect(&app, &App::playRequested, &app, [&](const Source &source) {
            auto current = app.state();
            current.item = source.item;
            current.status = PlaybackStatus::Playing;
            app.updateState(current);
        });
        store.setSetting("recommendations", false);
        app.play(song());
        QTRY_COMPARE(app.state().status, PlaybackStatus::Playing);
        QCOMPARE(store.count(eventsBucket), 1);
        store.setSetting(pausedKey, true);
        store.removeMusicHistory();
        store.setSetting(pausedKey, false);
        app.stop();
        QCOMPARE(store.count(eventsBucket), 0);
        QCOMPARE(store.count("history"), 0);
        for (const auto &key : {pausedKey, QString("incognito"), QString("rememberHistory")}) {
            store.setSetting(key, key != "rememberHistory");
            QVERIFY(!record(store, song()));
            app.play(song(second));
            QTRY_COMPARE(app.state().status, PlaybackStatus::Playing);
            app.stop();
            QCOMPARE(store.count(eventsBucket), 0);
            QCOMPARE(store.count("history"), 0);
            store.setSetting(key, key == "rememberHistory");
        }
    }

    void ratingsAndListeningHistorySurviveRestart() {
        QTemporaryDir temp;
        {
            Store store(temp.path());
            QVERIFY(record(store, song()));
            QVERIFY(setRecordingRating(store, first, 3));
        }
        Store store(temp.path());
        const auto active = store.profileId();
        QCOMPARE(recordingRatings(store).value(first), 3);
        QCOMPARE(read(store).events.size(), 1);
        QVERIFY(store.switchProfile(store.addProfile("Alternate")));
        QVERIFY(read(store).events.isEmpty());
        QVERIFY(recordingRatings(store).isEmpty());
        QVERIFY(store.switchProfile(active));
        auto video = song(second);
        video.kind = Kind::Video;
        store.save("history", video);
        store.removeMusicHistory();
        QVERIFY(read(store).events.isEmpty());
        QCOMPARE(recordingRatings(store).value(first), 3);
        QVERIFY(store.contains("history", video));
    }

    void elapsedCheckpointMatchesAFullRecountForEveryChart() {
        Fixture f;
        auto current = song(second, stamp(6), 30'000);
        current.extra["playlistId"] = "local:evening";
        current.extra["playlistTitle"] = "Evening";
        f.capture(song());
        f.capture(current);
        auto history = read(f.store);
        auto totals = summarize(history, {}, {}, stamp(7));
        Filter onlyOlder;
        onlyOlder.search = "etude";
        auto filtered = summarize(history, onlyOlder, {}, stamp(7));
        current.extra["playedMs"] = 85'000;
        const auto delta = history.updateCheckpoint(current);
        QVERIFY(delta);
        QCOMPARE(*delta, 55'000'000);
        QVERIFY(totals.advanceNewest(*delta));
        QVERIFY(!filtered.advanceNewest(*delta));
        QCOMPARE(filtered.heardUs, 45'000'000);
        const auto expected = summarize(history, {}, {}, stamp(7));
        QCOMPARE(totals.heardUs, expected.heardUs);
        QCOMPARE(totals.plays, expected.plays);
        QCOMPARE(totals.measured, expected.measured);
        QCOMPARE(totals.calendar, expected.calendar);
        for (auto group : {&Summary::songs, &Summary::artists, &Summary::albums, &Summary::playlists}) {
            const auto &actualRows = totals.*group;
            const auto &expectedRows = expected.*group;
            QCOMPARE(actualRows.size(), expectedRows.size());
            for (int i = 0; i < actualRows.size(); ++i) {
                QCOMPARE(actualRows.at(i).heardUs, expectedRows.at(i).heardUs);
                QCOMPARE(actualRows.at(i).indices, expectedRows.at(i).indices);
            }
        }
        QCOMPARE(history.updateCheckpoint(current).value(), 0);
        current.extra["playedMs"] = 1;
        QVERIFY(!history.updateCheckpoint(current));
        QVERIFY(!history.updateCheckpoint(song()));
    }

    void currentPlaybackCheckpointsKeepTheSelectedRow() {
        Fixture f;
        f.capture(song());
        f.capture(song(second, stamp(6), 10'000));
        emit f.app.windowRequested("music-stats");
        auto *panel = f.window.findChild<QDialog *>("musicStats");
        QVERIFY(panel);
        auto *table = panel->findChild<QTableView *>("listeningTable");
        auto *tabs = panel->findChild<QTabBar *>("listeningTabs");
        QTRY_COMPARE(table->model()->rowCount(), 2);
        table->selectRow(1);
        f.capture(song(second, stamp(6), 60'000));
        QTRY_COMPARE(table->model()->data(table->model()->index(0, 4)).toString(), "1 min 0 s");
        QVERIFY(table->selectionModel()->isRowSelected(1));
        tabs->setCurrentIndex(2);
        table->selectRow(0);
        f.capture(song(second, stamp(6), 75'000));
        QTRY_COMPARE(table->model()->data(table->model()->index(0, 2)).toString(), "2 min 0 s");
        QVERIFY(table->selectionModel()->isRowSelected(0));
        f.store.clear("history");
        QTRY_COMPARE(table->model()->rowCount(), 0);
    }

    void staleHistoryActionsWaitForReload() {
        Fixture f;
        f.capture(song());
        emit f.app.windowRequested("music-stats");
        auto *dialog = f.window.findChild<QDialog *>("musicStats");
        QVERIFY(dialog);
        auto *table = dialog->findChild<QTableView *>("listeningTable");
        QTRY_COMPARE(table->model()->rowCount(), 1);
        table->selectRow(0);
        f.store.removeMusicHistory();
        dialog->findChild<QPushButton *>("queueSelected")->click();
        dialog->findChild<QPushButton *>("rateSelected")->click();
        QVERIFY(!dialog->findChild<QDialog *>("recordingRating"));
        QVERIFY(f.app.queue().isEmpty());
        QTRY_COMPARE(table->model()->rowCount(), 0);
    }

    void chartNavigationUsesVerifiedTargets() {
        Fixture f;
        auto item = song();
        item.extra["albumPlaylistId"] = "OLAK5uy_release";
        item.extra["playlistId"] = "PLcollection";
        item.extra["playlistTitle"] = "Collection";
        f.capture(item);
        Items opened;
        connect(&f.app, &App::navigationRequested, &f.window, [&](Page page, const MediaItem &target) {
            QCOMPARE(page, Page::Details);
            opened.append(target);
        });
        for (const int tab : {2, 3, 4}) {
            emit f.app.windowRequested("music-stats");
            QPointer<QDialog> dialog = f.window.findChild<QDialog *>("musicStats");
            QVERIFY(dialog);
            auto *table = dialog->findChild<QTableView *>("listeningTable");
            QTRY_COMPARE(table->model()->rowCount(), 1);
            dialog->findChild<QTabBar *>("listeningTabs")->setCurrentIndex(tab);
            QTRY_COMPARE(table->model()->rowCount(), 1);
            table->selectRow(0);
            auto *open = dialog->findChild<QPushButton *>("openChart");
            QVERIFY(open && open->isEnabled());
            open->click();
            QTRY_VERIFY(!dialog);
        }
        QCOMPARE(opened.size(), 3);
        QCOMPARE(opened.at(0).kind, Kind::Artist);
        QCOMPARE(opened.at(0).id, artist);
        QCOMPARE(opened.at(1).kind, Kind::Album);
        QCOMPARE(opened.at(1).id, "OLAK5uy_release");
        QCOMPARE(opened.at(2).kind, Kind::Playlist);
        QCOMPARE(opened.at(2).id, "PLcollection");
        for (const auto &target : opened) {
            QVERIFY(target.extra.value("music").toBool());
            QVERIFY(!target.extra.contains("profileId"));
        }
    }

    void playlistChartsResolveLocalIdsWithinTheActiveProfile() {
        Fixture f;
        MediaItem list;
        list.kind = Kind::Playlist;
        list.id = "playlist:Evening";
        list.title = "Evening";
        list.extra.insert("portablePlaylistId", "local:mix1");
        f.store.save("playlists", list);
        auto item = song();
        item.extra["playlistId"] = "local:mix1";
        item.extra["playlistTitle"] = "Previous name";
        f.capture(item);
        Items opened;
        connect(&f.app, &App::navigationRequested, &f.window, [&](Page page, const MediaItem &target) {
            QCOMPARE(page, Page::Details);
            opened.append(target);
        });
        emit f.app.windowRequested("music-stats");
        auto *dialog = f.window.findChild<QDialog *>("musicStats");
        QVERIFY(dialog);
        auto *table = dialog->findChild<QTableView *>("listeningTable");
        QTRY_COMPARE(table->model()->rowCount(), 1);
        dialog->findChild<QTabBar *>("listeningTabs")->setCurrentIndex(4);
        QTRY_COMPARE(table->model()->rowCount(), 1);
        table->selectRow(0);
        auto *open = dialog->findChild<QPushButton *>("openChart");
        QVERIFY(open && open->isEnabled());
        f.store.remove("playlists", list);
        open->click();
        QVERIFY(opened.isEmpty());
        f.store.save("playlists", list);
        open->click();
        QCOMPARE(opened.size(), 1);
        QCOMPARE(opened.first().id, list.id);
        QCOMPARE(opened.first().title, list.title);
        QCOMPARE(opened.first().extra.value("profileId").toString(), f.store.profileId());
        QVERIFY(!opened.first().isPublic);
    }

    void chartNavigationNeverCombinesPublicIdsWithPrivateLabels() {
        Fixture f;
        auto hidden = song(first, stamp(5));
        hidden.extra["authenticated"] = true;
        hidden.extra["albumPlaylistId"] = "OLAK5uy_release";
        hidden.extra["playlistId"] = "PLshared";
        hidden.extra["playlistTitle"] = "Unlisted playlist title";
        f.capture(hidden);
        auto visible = song(second, stamp(6));
        visible.album.clear();
        visible.extra["albumPlaylistId"] = "OLAK5uy_release";
        visible.extra["playlistId"] = "PLshared";
        f.capture(visible);
        Items opened;
        connect(&f.app, &App::navigationRequested, &f.window, [&](Page page, const MediaItem &target) {
            QCOMPARE(page, Page::Details);
            opened.append(target);
        });
        for (const int tab : {3, 4}) {
            emit f.app.windowRequested("music-stats");
            QPointer<QDialog> dialog = f.window.findChild<QDialog *>("musicStats");
            QVERIFY(dialog);
            auto *table = dialog->findChild<QTableView *>("listeningTable");
            QTRY_COMPARE(table->model()->rowCount(), 2);
            dialog->findChild<QTabBar *>("listeningTabs")->setCurrentIndex(tab);
            QTRY_COMPARE(table->model()->rowCount(), 1);
            table->selectRow(0);
            auto *open = dialog->findChild<QPushButton *>("openChart");
            QVERIFY(open && open->isEnabled());
            open->click();
            QTRY_VERIFY(!dialog);
        }
        QCOMPARE(opened.size(), 2);
        QCOMPARE(opened.at(0).title, "OLAK5uy_release");
        QCOMPARE(opened.at(1).title, "PLshared");
    }

    void privateChartMetadataCannotOpenRemoteDetails() {
        Fixture f;
        auto item = song();
        item.extra["authenticated"] = true;
        item.extra["albumPlaylistId"] = "OLAK5uy_release";
        item.extra["playlistId"] = "PLprivate";
        f.capture(item);
        emit f.app.windowRequested("music-stats");
        auto *dialog = f.window.findChild<QDialog *>("musicStats");
        QVERIFY(dialog);
        auto *table = dialog->findChild<QTableView *>("listeningTable");
        QTRY_COMPARE(table->model()->rowCount(), 1);
        for (const int tab : {2, 3, 4}) {
            dialog->findChild<QTabBar *>("listeningTabs")->setCurrentIndex(tab);
            QTRY_COMPARE(table->model()->rowCount(), 1);
            table->selectRow(0);
            auto *open = dialog->findChild<QPushButton *>("openChart");
            QVERIFY(open && !open->isEnabled());
        }
    }

    void timelineSelectionRetainsEveryOccurrence() {
        Fixture f;
        f.capture(song(first, stamp(5)));
        f.capture(song(second, stamp(6)));
        f.capture(song(first, stamp(7)));
        emit f.app.windowRequested("music-stats");
        auto *dialog = f.window.findChild<QDialog *>("musicStats");
        QVERIFY(dialog);
        auto *table = dialog->findChild<QTableView *>("listeningTable");
        QTRY_COMPARE(table->model()->rowCount(), 3);
        table->selectAll();
        dialog->findChild<QPushButton *>("queueSelected")->click();
        const auto queued = f.app.queue();
        QCOMPARE(queued.size(), 3);
        QCOMPARE(queued.at(0).id, first);
        QCOMPARE(queued.at(1).id, second);
        QCOMPARE(queued.at(2).id, first);
        for (const auto &item : queued)
            QVERIFY(!item.extra.contains("musicPlays"));
        const auto profile = f.store.profileId();
        QVERIFY(f.store.switchProfile(f.store.addProfile("Other")));
        QVERIFY(f.app.queue().isEmpty());
        QVERIFY(f.store.switchProfile(profile));
        const auto restored = f.app.queue();
        QCOMPARE(restored.size(), 3);
        for (int i = 0; i < queued.size(); ++i)
            QCOMPARE(restored.at(i).id, queued.at(i).id);
    }

    void playAllAndShuffleFollowTheCurrentFilter() {
        Fixture f;
        f.capture(song(first, stamp(5)));
        f.capture(song(second, stamp(6)));
        f.capture(song(first, stamp(7)));
        emit f.app.windowRequested("music-stats");
        auto *dialog = f.window.findChild<QDialog *>("musicStats");
        QVERIFY(dialog);
        auto *table = dialog->findChild<QTableView *>("listeningTable");
        auto *search = dialog->findChild<QLineEdit *>("listeningSearch");
        auto *play = dialog->findChild<QPushButton *>("playSelected");
        auto *shuffle = dialog->findChild<QPushButton *>("shuffleSelected");
        auto *queue = dialog->findChild<QPushButton *>("queueSelected");
        QTRY_COMPARE(table->model()->rowCount(), 3);
        QVERIFY(play->isEnabled() && queue->isEnabled());
        QVERIFY(shuffle && shuffle->isEnabled());
        search->setText("etude");
        QTRY_COMPARE(table->model()->rowCount(), 2);
        play->click();
        QCOMPARE(f.app.queue().size(), 2);
        QCOMPARE(f.app.queue().at(0).id, first);
        QCOMPARE(f.app.queue().at(1).id, first);
        search->clear();
        QTRY_COMPARE(table->model()->rowCount(), 3);
        shuffle->click();
        auto queued = f.app.queue();
        QCOMPARE(queued.size(), 3);
        QCOMPARE(std::count_if(queued.cbegin(), queued.cend(), [](const auto &item) {
            return item.id == first;
        }), 2);
        QCOMPARE(table->model()->data(table->model()->index(0, 0)).toString(), "Étude");
        dialog->findChild<QTabBar *>("listeningTabs")->setCurrentIndex(1);
        QTRY_COMPARE(table->model()->rowCount(), 2);
        f.app.clearQueue();
        queue->click();
        QCOMPARE(f.app.queue().size(), 2);
        QCOMPARE(f.app.queue().at(0).id, first);
        QCOMPARE(f.app.queue().at(1).id, second);
        search->setText("No matches");
        QTRY_COMPARE(table->model()->rowCount(), 0);
        QVERIFY(!play->isEnabled() && !queue->isEnabled() && !shuffle->isEnabled());
    }

    void desktopHistoryRatingQueueRecapAndRemoval() {
        Fixture f;
        f.capture(song());
        f.capture(song(first, stamp(6)));
        f.capture(song(second, stamp(7)));
        emit f.app.windowRequested("music-stats");
        auto *dialog = f.window.findChild<QDialog *>("musicStats");
        QVERIFY(dialog);
        auto *table = dialog->findChild<QTableView *>("listeningTable");
        auto *tabs = dialog->findChild<QTabBar *>("listeningTabs");
        auto *pause = dialog->findChild<QCheckBox *>("pauseMusicHistory");
        auto *search = dialog->findChild<QLineEdit *>("listeningSearch");
        auto *rating = dialog->findChild<QComboBox *>("listeningRating");
        QVERIFY(table && tabs && pause && search && rating);
        QTRY_COMPARE(table->model()->rowCount(), 3);
        QCOMPARE(table->model()->data(table->model()->index(0, 0)).toString(), "Ballad");
        pause->click();
        QVERIFY(f.store.setting(pausedKey).toBool());
        pause->click();
        QVERIFY(!f.store.setting(pausedKey).toBool());
        search->setText("etude");
        QTRY_COMPARE(table->model()->rowCount(), 2);
        search->clear();
        tabs->setCurrentIndex(1);
        QTRY_COMPARE(table->model()->rowCount(), 2);
        QCOMPARE(table->model()->data(table->model()->index(0, 2)).toInt(), 2);
        table->selectRow(0);
        dialog->findChild<QPushButton *>("queueSelected")->click();
        QCOMPARE(f.app.queue().size(), 1);
        QCOMPARE(f.app.queue().first().id, first);
        for (const auto key : {"musicPlays", "playedMs", "watchedAt", "positionMs", "skipped"})
            QVERIFY(!f.app.queue().first().extra.contains(key));
        dialog->findChild<QPushButton *>("rateSelected")->click();
        QPointer<QDialog> editor = dialog->findChild<QDialog *>("recordingRating");
        QVERIFY(editor);
        editor->findChild<QComboBox *>("stars")->setCurrentIndex(4);
        editor->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Save)->click();
        QTRY_VERIFY(!editor);
        QCOMPARE(recordingRatings(f.store).value(first), 4);
        rating->setCurrentIndex(rating->findData(4));
        QTRY_COMPARE(table->model()->rowCount(), 1);
        rating->setCurrentIndex(0);
        tabs->setCurrentIndex(2);
        QCOMPARE(table->model()->rowCount(), 1);
        QCOMPARE(table->model()->data(table->model()->index(0, 1)).toInt(), 3);
        tabs->setCurrentIndex(3);
        QCOMPARE(table->model()->rowCount(), 1);
        tabs->setCurrentIndex(5);
        auto *month = dialog->findChild<QComboBox *>("recapMonth");
        month->setCurrentIndex(2);
        auto *activity = dialog->findChild<QWidget *>("listeningActivity");
        QVERIFY(activity->isVisible());
        QCOMPARE(activity->accessibleDescription().split(", ").size(), 29);
        QVERIFY(!activity->grab().isNull());
        f.app.clearQueue();
        dialog->findChild<QPushButton *>("queueSelected")->click();
        QCOMPARE(f.app.queue().size(), 2);
        QCOMPARE(f.app.queue().first().id, second);
        QCOMPARE(f.app.queue().last().id, first);
        const auto path = f.temp.filePath("recap.json");
        dialog->findChild<QPushButton *>("exportRecap")->click();
        QPointer<QFileDialog> save = dialog->findChild<QFileDialog *>();
        QVERIFY(save);
        emit save->fileSelected(path);
        save->reject();
        QTRY_VERIFY(!save);
        QFile file(path);
        QVERIFY(file.open(QIODevice::ReadOnly));
        const auto json = QJsonDocument::fromJson(file.readAll()).object();
        QCOMPARE(json.value("recordedPlays").toInt(), 3);
        QCOMPARE(json.value("month").toInt(), 2);
        QVERIFY(!(file.permissions() & (QFile::ReadGroup | QFile::ReadOther)));
        tabs->setCurrentIndex(0);
        table->selectRow(1);
        auto *remove = dialog->findChild<QAction *>("removePlay");
        QVERIFY(remove && remove->isEnabled());
        remove->trigger();
        QPointer<QMessageBox> confirm = dialog->findChild<QMessageBox *>();
        QVERIFY(confirm);
        confirm->button(QMessageBox::Yes)->click();
        QTRY_VERIFY(!confirm);
        QTRY_COMPARE(table->model()->rowCount(), 2);
        QCOMPARE(f.store.count(eventsBucket), 2);
        dialog->findChild<QAction *>("clearMusicHistory")->trigger();
        confirm = dialog->findChild<QMessageBox *>();
        QVERIFY(confirm);
        confirm->button(QMessageBox::Yes)->click();
        QTRY_COMPARE(f.store.count(eventsBucket), 0);
        QCOMPARE(f.store.count("history"), 0);
        QCOMPARE(recordingRatings(f.store).value(first), 4);
    }

    void visibleDialogsCloseBeforeProfileAndPrivacyChanges() {
        Fixture f;
        f.capture(song());
        emit f.app.windowRequested("music-stats");
        emit f.app.musicRatingRequested(song());
        QPointer<QDialog> panel = f.window.findChild<QDialog *>("musicStats");
        QPointer<QDialog> rate = f.window.findChild<QDialog *>("recordingRating");
        QVERIFY(panel && rate);
        QVERIFY(f.store.switchProfile(f.store.addProfile("Fresh")));
        QTRY_VERIFY(!panel && !rate);
        QVERIFY(read(f.store).events.isEmpty());
        QVERIFY(recordingRatings(f.store).isEmpty());
        emit f.app.windowRequested("music-stats");
        panel = f.window.findChild<QDialog *>("musicStats");
        QVERIFY(panel);
        f.store.setSetting("incognito", true);
        QTRY_VERIFY(!panel);
        emit f.app.windowRequested("music-stats");
        emit f.app.musicRatingRequested(song());
        QVERIFY(!f.window.findChild<QDialog *>("musicStats"));
        QVERIFY(!f.window.findChild<QDialog *>("recordingRating"));
    }
};

QTEST_MAIN(StatsTest)
#include "stats_test.moc"
