#include "core/sources.h"
#include "playback/output_recovery.h"
#include "playback/performance.h"
#include "playback/prefetch.h"

#include <QFile>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>

using namespace videre;

namespace {

Items songs(const QTemporaryDir &root, int count) {
    Items queue;
    for (int i = 0; i < count; ++i) {
        MediaItem item;
        item.id = item.title = QString::number(i);
        item.kind = Kind::LocalAudio;
        QFile file(root.filePath(item.id + ".wav"));
        if (!file.open(QIODevice::WriteOnly) || !file.resize(i == 1 ? 1000 : 1024 * 1024))
            return {};
        item.url = QUrl::fromLocalFile(file.fileName());
        item.extra = {{"libraryPath", true}, {"revision", i}};
        queue.append(item);
    }
    return queue;
}

void simulatePlayback(App &app) {
    QObject::connect(&app, &App::playRequested, &app, [&app](const Source &source) {
        auto state = app.state();
        state.item = source.item;
        state.status = PlaybackStatus::Playing;
        app.updateState(state);
    });
}

}

class PerformanceTest final : public QObject {
    Q_OBJECT

private slots:
    void validatesSavedOptions() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Store store(root.path());
        store.setSetting("playbackPerformance", QVariantMap{{"cacheSeconds", -1}, {"cacheMiB", 4096},
            {"decoderThreads", 500}, {"hardwareDecoding", 0}, {"localPrefetch", 100},
            {"resumeAfterReconnect", "true"}});
        const auto options = PlaybackPreferences::read(store);
        QCOMPARE(options.localPrefetch, 0);
        QVERIFY(!options.resumeAfterReconnect);
        QCOMPARE(options.resources.cacheSeconds, 30);
        QCOMPARE(options.resources.cacheMiB, 32);
        QCOMPARE(options.resources.decoderThreads, 0);
        QVERIFY(options.resources.hardwareDecoding);
        store.setSetting("playbackPerformance",
                         QVariantMap{{"cacheMiB", 4.3}, {"decoderThreads", true}, {"localPrefetch", "5"}});
        const auto malformed = PlaybackPreferences::read(store);
        QCOMPARE(malformed.resources.cacheMiB, 32);
        QCOMPARE(malformed.resources.decoderThreads, 0);
        QCOMPARE(malformed.localPrefetch, 0);
    }

    void prefetchOnlyValidatedOpenings() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        const auto queue = songs(root, 7);
        QCOMPARE(queue.size(), 7);
        Store store(root.filePath("profile"));
        App app(store);
        QStringList validated;
        app.setLocalValidator([&](const MediaItem &item) {
            validated.append(item.id);
            return item.id != "2";
        });
        simulatePlayback(app);
        LocalPrefetch prefetch(app);
        QSignalSpy hints(&prefetch, &LocalPrefetch::requested);
        QSignalSpy network(&app, &App::resolveRequested);
        app.playQueue(queue);
        QTRY_COMPARE(app.state().status, PlaybackStatus::Playing);
        QCOMPARE(validated, QStringList{"0"});
        PlaybackPreferences options;
        options.localPrefetch = 3;
        options.save(store);
        QTRY_COMPARE(hints.size(), 2);
        QCOMPARE(validated, QStringList({"0", "1", "2", "3"}));
        QCOMPARE(hints.at(0).at(0).toUrl(), queue.at(1).url);
        QCOMPARE(hints.at(0).at(1).toLongLong(), 1000);
        QCOMPARE(hints.at(1).at(0).toUrl(), queue.at(3).url);
        QCOMPARE(hints.at(1).at(1).toLongLong(), 256 * 1024);
        app.next();
        QTRY_COMPARE(hints.size(), 3);
        QCOMPARE(hints.last().at(0).toUrl(), queue.at(4).url);
        QCOMPARE(validated.count("3"), 1);
        QCOMPARE(validated.count("1"), 2);
        QVERIFY(network.isEmpty());
    }

    void boundedRepeatPrefetch() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        const auto queue = songs(root, 3);
        QCOMPARE(queue.size(), 3);
        Store store(root.filePath("profile"));
        PlaybackPreferences options;
        options.localPrefetch = 5;
        options.save(store);
        App app(store);
        QStringList validated;
        app.setLocalValidator([&](const MediaItem &item) {
            validated.append(item.id);
            return true;
        });
        simulatePlayback(app);
        LocalPrefetch prefetch(app);
        QSignalSpy hints(&prefetch, &LocalPrefetch::requested);
        app.playQueue(queue, 2);
        QTRY_COMPARE(app.state().status, PlaybackStatus::Playing);
        QCOMPARE(validated, QStringList{"2"});
        app.setRepeat(Repeat::All);
        QTRY_COMPARE(hints.size(), 2);
        QCOMPARE(hints.first().at(0).toUrl(), queue.first().url);
        QCOMPARE(hints.last().at(0).toUrl(), queue.at(1).url);
        QCOMPARE(validated, QStringList({"2", "0", "1"}));
    }

    void skipReplacedDownloads() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        auto queue = songs(root, 6);
        QCOMPARE(queue.size(), 6);
        for (int i = 1; i < queue.size(); ++i) {
            auto &song = queue[i];
            song.kind = Kind::Song;
            song.extra = {{"downloaded", true}, {"downloadFormat", "wav"},
                          {"downloadBytes", QFile(song.url.toLocalFile()).size()}};
        }
        queue[4].extra["sponsorSegmentsRemoved"] = true;
        queue[4].extra["sponsorEditId"] = "first-edit";
        Store store(root.filePath("profile"));
        PlaybackPreferences options;
        options.localPrefetch = 5;
        options.save(store);
        App app(store);
        app.setLocalValidator([](const MediaItem &) { return true; });
        PlaybackSources::forApp(app).download = [](MediaItem current) {
            if (current.id == "1")
                current.extra["downloadBytes"] = 2000;
            if (current.id == "2")
                current.extra["downloadFormat"] = "flac";
            if (current.id == "3")
                current.extra["sponsorSegmentsRemoved"] = true;
            if (current.id == "4")
                current.extra["sponsorEditId"] = "replacement";
            return std::optional{current};
        };
        simulatePlayback(app);
        LocalPrefetch prefetch(app);
        QSignalSpy hints(&prefetch, &LocalPrefetch::requested);
        QSignalSpy network(&app, &App::resolveRequested);
        app.playQueue(queue);
        QTRY_VERIFY(!hints.isEmpty());
        QCOMPARE(hints.size(), 1);
        QCOMPARE(hints.first().at(0).toUrl(), queue.last().url);
        QVERIFY(network.isEmpty());
    }

    void noBackgroundFetch() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        auto queue = songs(root, 4);
        QCOMPARE(queue.size(), 4);
        queue[1].kind = Kind::Song;
        queue[1].url.clear();
        Store store(root.filePath("profile"));
        App app(store);
        int checks = 0;
        app.setLocalValidator([&](const MediaItem &) { ++checks; return true; });
        simulatePlayback(app);
        LocalPrefetch prefetch(app);
        QSignalSpy hints(&prefetch, &LocalPrefetch::requested);
        QSignalSpy network(&app, &App::resolveRequested);
        app.playQueue(queue);
        QTRY_COMPARE(app.state().status, PlaybackStatus::Playing);
        PlaybackPreferences options;
        options.localPrefetch = 5;
        options.save(store);
        auto state = app.state();
        state.status = PlaybackStatus::Paused;
        app.updateState(state);
        QCoreApplication::processEvents();
        QCOMPARE(checks, 1);
        app.setShuffle(true);
        state.status = PlaybackStatus::Playing;
        app.updateState(state);
        QCoreApplication::processEvents();
        QCOMPARE(checks, 1);
        store.setSetting("incognito", true);
        app.setShuffle(false);
        QCoreApplication::processEvents();
        QCOMPARE(checks, 1);
        store.setSetting("musicHistoryRecordingPaused", true);
        store.setSetting("incognito", false);
        QCoreApplication::processEvents();
        QCOMPARE(checks, 1);
        QVERIFY(hints.isEmpty());
        QVERIFY(network.isEmpty());
        app.stop();
    }

    void restoreOnlyAfterAcknowledgedReconnect() {
        using Action = OutputRecovery::Action;
        const QString chosen = "pulse/headset";
        PlayerState state;
        state.item.kind = Kind::Song;
        state.status = PlaybackStatus::Playing;
        OutputRecovery recovery;
        QCOMPARE(recovery.update(chosen, {chosen}, state, true), Action::None);
        QCOMPARE(recovery.update(chosen, {}, state, true), Action::Lost);
        QCOMPARE(recovery.pending(), chosen);
        state.status = PlaybackStatus::Paused;
        QCOMPARE(recovery.update("auto", {"pulse/other"}, state, true), Action::None);
        QCOMPARE(recovery.update("auto", {chosen}, state, true), Action::Select);
        QCOMPARE(recovery.update("auto", {chosen}, state, true), Action::None);
        QCOMPARE(recovery.update("auto", {}, state, true), Action::None);
        QCOMPARE(recovery.update("auto", {chosen}, state, true), Action::Select);
        QCOMPARE(recovery.update(chosen, {chosen}, state, true), Action::Resume);
        QCOMPARE(recovery.update(chosen, {chosen}, state, true), Action::None);
        QVERIFY(recovery.pending().isEmpty());
        QCOMPARE(recovery.update(chosen, {}, state, true), Action::Lost);
        QVERIFY(recovery.pending().isEmpty());
    }

    void cancelPendingReconnect() {
        using Action = OutputRecovery::Action;
        const QString chosen = "pulse/headset";
        for (int scenario = 0; scenario < 5; ++scenario) {
            PlayerState state;
            state.item.kind = scenario == 2 ? Kind::Episode : Kind::LocalAudio;
            state.status = PlaybackStatus::Playing;
            state.casting = scenario == 3;
            state.muted = scenario == 4;
            OutputRecovery recovery;
            const bool enabled = scenario != 0;
            QCOMPARE(recovery.update(chosen, {chosen}, state, enabled), Action::None);
            QCOMPARE(recovery.update(chosen, {}, state, enabled), Action::Lost);
            if (scenario == 1) {
                QCOMPARE(recovery.pending(), chosen);
                recovery.cancel();
            }
            state.status = PlaybackStatus::Paused;
            QVERIFY(recovery.pending().isEmpty());
            QCOMPARE(recovery.update("auto", {chosen}, state, enabled), Action::None);
            QCOMPARE(recovery.update(chosen, {chosen}, state, enabled), Action::None);
        }
    }
};

QTEST_GUILESS_MAIN(PerformanceTest)
#include "performance_test.moc"
