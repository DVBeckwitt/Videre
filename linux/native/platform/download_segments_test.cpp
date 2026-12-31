#include "download_segments.h"
#include "download_mux.h"

#include <QTemporaryDir>
#include <QTest>

namespace videre {
namespace {

MediaItem song() {
    MediaItem item;
    item.id = "A123456789_";
    item.kind = Kind::Song;
    item.isPublic = true;
    item.instanceId = "fixture";
    item.durationMs = 60000;
    return item;
}

QJsonObject span(qint64 startMs, qint64 endMs, const QString &category = "sponsor") {
    return {{"startMs", startMs}, {"endMs", endMs}, {"category", category}};
}

Result answer(const QJsonArray &rows) {
    Result result;
    result.extra["segments"] = rows;
    return result;
}

}

class DownloadSegmentsTest : public QObject {
    Q_OBJECT

private slots:
    void explicitPublicRequestRequired() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        const auto track = song();
        QVERIFY(eligiblePublicDownload(track));
        QVERIFY(downloadSkipCategories(store).isEmpty());
        QVERIFY(!downloadSegmentQuery(store, track, true));
        store.setSetting("sponsorBlock", true);
        QVERIFY(!downloadSegmentQuery(store, track, false));
        const auto query = downloadSegmentQuery(store, track, true);
        QVERIFY(query);
        QCOMPARE(query->type, QueryType::SponsorSegments);
        QCOMPARE(query->id, track.id);
        QCOMPARE(query->options["durationMs"].toInteger(), track.durationMs);
        const QJsonArray defaults{"sponsor", "music_offtopic"};
        QCOMPARE(query->options["categories"].toArray(), defaults);
        auto video = track;
        video.kind = Kind::Video;
        video.durationMs = 0;
        QVERIFY(downloadSegmentQuery(store, video, true));
        auto invalid = track;
        invalid.id = "not an id";
        QVERIFY(!downloadSegmentQuery(store, invalid, true));
        invalid = track;
        invalid.live = true;
        QVERIFY(!downloadSegmentQuery(store, invalid, true));
        invalid = track;
        invalid.kind = Kind::Episode;
        QVERIFY(!downloadSegmentQuery(store, invalid, true));
        invalid = track;
        invalid.isPublic = false;
        QVERIFY(!downloadSegmentQuery(store, invalid, true));
        invalid = track;
        invalid.url = QUrl("https://fixture.example/audio.ogg");
        QVERIFY(!eligiblePublicDownload(invalid));
        invalid.url = QUrl::fromLocalFile(dir.filePath("audio.ogg"));
        QVERIFY(!downloadSegmentQuery(store, invalid, true));
        store.setSetting("incognito", true);
        QVERIFY(!downloadSegmentQuery(store, track, true));
        QVERIFY(!downloadEdits(store, track, *query, answer({})).error.isEmpty());
    }

    void malformedOrPrivateOriginsAreRejected() {
        QTemporaryDir dir;
        Store store(dir.path());
        store.setSetting("sponsorBlock", true);
        const auto query = downloadSegmentQuery(store, song(), true);
        QVERIFY(query);
        for (const auto *name :
             {"authenticated", "isPrivate", "isUnlisted", "isUpcoming", "isListed", "downloaded",
              "libraryPath", "openedFile", "membersOnly", "downloadPlaybackOnly", "sponsorSegmentsRemoved"}) {
            auto item = song();
            item.extra[name] = QString(name) != "isListed";
            QVERIFY2(!downloadSegmentQuery(store, item, true), name);
            item.extra[name] = "false";
            QVERIFY2(!downloadSegmentQuery(store, item, true), name);
            QVERIFY2(!downloadEdits(store, item, *query, answer({})).error.isEmpty(), name);
        }
        auto item = song();
        item.extra = {{"isListed", true}, {"authenticated", false}};
        QVERIFY(downloadSegmentQuery(store, item, true));
    }

    void onlyCurrentSkipCategories() {
        QTemporaryDir dir;
        Store store(dir.path());
        store.setSetting("sponsorBlock", true);
        const auto item = song();
        store.setSetting("sponsorBlockPolicies",
                         QVariantMap{{"intro", "prompt"}, {"sponsor", "off"}, {"outro", "skip"}});
        const auto query = downloadSegmentQuery(store, item, true);
        QVERIFY(query);
        const QJsonArray skips{"outro", "music_offtopic"};
        QCOMPARE(query->options["categories"].toArray(), skips);
        const auto response = answer({span(50, 200, "outro")});
        QVERIFY(downloadEdits(store, item, *query, response).error.isEmpty());
        store.setSetting("sponsorBlockPolicies", QVariantMap{{"sponsor", "off"}});
        QVERIFY(!downloadEdits(store, item, *query, response).error.isEmpty());
        store.setSetting("sponsorBlockPolicies",
                         QVariantMap{{"sponsor", "off"}, {"music_offtopic", "prompt"}});
        QVERIFY(downloadSkipCategories(store).isEmpty());
        QVERIFY(!downloadSegmentQuery(store, item, true));
    }

    void checkedEmptyResultAndMergedIntervals() {
        QTemporaryDir dir;
        Store store(dir.path());
        store.setSetting("sponsorBlock", true);
        const auto item = song();
        const auto query = downloadSegmentQuery(store, item, true);
        QVERIFY(query);
        auto shorterHint = *query;
        shorterHint.options["durationMs"] = 55000;
        QVERIFY(downloadEdits(store, item, shorterHint, answer({span(58000, 60000)})).error.isEmpty());
        const auto checked = downloadEdits(store, item, *query, answer({}));
        QVERIFY(checked.error.isEmpty());
        QVERIFY(checked.cuts.isEmpty());
        auto explicitSkip = span(900, 1100);
        explicitSkip["actionType"] = "skip";
        const auto result = answer({span(58000, 60000), span(500, 900), span(0, 600, "music_offtopic"),
                                    explicitSkip, span(550, 650), span(500, 900)});
        const auto edited = downloadEdits(store, item, *query, result);
        QVERIFY(edited.error.isEmpty());
        const QList<QPair<qint64, qint64>> expected{{0, 1100}, {58000, 60000}};
        QCOMPARE(edited.cuts, expected);
    }

    void uncheckedAndInvalidResultsNeverPublishCuts() {
        QTemporaryDir dir;
        Store store(dir.path());
        store.setSetting("sponsorBlock", true);
        const auto item = song();
        const auto query = downloadSegmentQuery(store, item, true);
        QVERIFY(query);
        const auto rejected = [&](const Result &response) {
            const auto edits = downloadEdits(store, item, *query, response);
            return !edits.error.isEmpty() && edits.cuts.isEmpty();
        };
        QVERIFY(rejected({}));
        auto result = answer({});
        result.error = "Unavailable";
        QVERIFY(rejected(result));
        result = answer({});
        result.extra["segments"] = QJsonObject();
        QVERIFY(rejected(result));
        result = answer({});
        result.instanceId = "another";
        QVERIFY(rejected(result));
        auto wrong = *query;
        wrong.id = "other";
        QVERIFY(!downloadEdits(store, item, wrong, answer({})).error.isEmpty());
        auto unknown = item;
        unknown.durationMs = 0;
        QVERIFY(!downloadEdits(store, unknown, *query, answer({})).error.isEmpty());
        auto muted = span(200, 300);
        muted["actionType"] = "mute";
        auto fractional = span(200, 300);
        fractional["endMs"] = 200.5;
        for (const auto &invalid : QJsonArray{QJsonObject{}, false, span(-1, 4), span(10, 10), span(12, 1),
                                              span(20, 60001), span(5, 10, "intro"), muted, fractional})
            QVERIFY(rejected(answer({span(1, 3), invalid})));
        QVERIFY(rejected(answer({span(1200, 60000), span(0, 1200)})));
        QJsonArray many;
        for (int i = 0; i < maxDownloadCuts; ++i)
            many.append(span(2 * i, 2 * i + 1));
        QCOMPARE(downloadEdits(store, item, *query, answer(many)).cuts.size(), maxDownloadCuts);
        many.append(span(1, 2));
        QVERIFY(rejected(answer(many)));
    }
};

}

QTEST_GUILESS_MAIN(videre::DownloadSegmentsTest)
#include "download_segments_test.moc"
