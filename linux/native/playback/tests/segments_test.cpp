#include "playback/segments.h"

#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>

using namespace videre;

namespace {

constexpr qint64 duration = 10000;

Source recording(Kind kind = Kind::Video) {
    Source source;
    source.lease = std::make_shared<int>(1);
    source.item.id = "video000001";
    source.item.kind = kind;
    source.item.isPublic = true;
    source.item.durationMs = duration;
    return source;
}

QJsonObject interval(QString category, qint64 start, qint64 end) {
    return {{"category", category}, {"startMs", start}, {"endMs", end}};
}

struct Session {
    Store store;
    App app;
    SponsorSegments segments;
    QSignalSpy queries;
    QSignalSpy cancellations;

    explicit Session(const QString &path)
        : store(path), app(store), segments(app), queries(&app, &App::queryRequested),
          cancellations(&app, &App::cancelRequested) {
        store.setSetting("sponsorBlock", true);
    }

    quint64 request(int index = 0) const { return queries.at(index).first().toULongLong(); }
    Query query(int index = 0) const { return queries.at(index).last().value<Query>(); }

    void answer(QJsonArray rows, int index = 0) {
        Result result;
        result.extra["segments"] = rows;
        emit app.queryFinished(request(index), result);
    }
};

}

class SegmentsTest final : public QObject {
    Q_OBJECT
private slots:
    void profilePolicies() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Store store(root.path());
        const auto primary = store.profileId();
        const auto other = store.addProfile("Other");
        QVERIFY(!other.isEmpty());
        const auto defaults = sponsorPolicies(store);
        QCOMPARE(defaults.size(), 8);
        for (const auto &category : sponsorCategories()) {
            QVERIFY(!category.title.isEmpty());
            QVERIFY(!category.description.isEmpty());
            const bool selected = category.id == "sponsor" || category.id == "music_offtopic";
            QCOMPARE(defaults.value(category.id), selected ? SponsorPolicy::Skip : SponsorPolicy::Off);
        }
        setSponsorPolicy(store, "sponsor", SponsorPolicy::Off);
        setSponsorPolicy(store, "intro", SponsorPolicy::Prompt);
        setSponsorPolicy(store, "selfpromo", SponsorPolicy::Skip);
        setSponsorPolicy(store, "unknown", SponsorPolicy::Skip);
        const auto saved = store.setting("sponsorBlockPolicies").toMap();
        QCOMPARE(saved.value("sponsor").toString(), "off");
        QCOMPARE(saved.value("intro").toString(), "prompt");
        QCOMPARE(saved.value("selfpromo").toString(), "skip");
        QVERIFY(!saved.contains("unknown"));
        QVERIFY(store.switchProfile(other));
        QCOMPARE(sponsorPolicies(store), defaults);
        QVERIFY(store.switchProfile(primary));
        QCOMPARE(sponsorPolicy(store, "intro"), SponsorPolicy::Prompt);
        QCOMPARE(sponsorPolicy(store, "sponsor"), SponsorPolicy::Off);
        setSponsorPolicies(store, {});
        QCOMPARE(sponsorPolicies(store), defaults);
    }

    void consentAndSelectedCategories() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Session s(root.path());
        auto source = recording(Kind::Song);
        s.segments.load(source);
        QTRY_COMPARE(s.queries.size(), 1);
        QCOMPARE(s.query().id, source.item.id);
        QCOMPARE(s.query().type, QueryType::SponsorSegments);
        QCOMPARE(s.query().options["categories"].toArray(), QJsonArray({"sponsor", "music_offtopic"}));
        QCOMPARE(s.query().options["durationMs"].toInteger(), duration);
        setSponsorPolicies(s.store, {{"sponsor", SponsorPolicy::Off},
                                     {"music_offtopic", SponsorPolicy::Off}});
        QCOMPARE(s.cancellations.size(), 1);
        QCOMPARE(s.cancellations.first().first().toULongLong(), s.request());
        s.answer({interval("sponsor", 0, 1000)});
        QCOMPARE(s.segments.actionAt(0, duration).policy, SponsorPolicy::Off);
        QCoreApplication::processEvents();
        QCOMPARE(s.queries.size(), 1);
        setSponsorPolicy(s.store, "outro", SponsorPolicy::Prompt);
        QTRY_COMPARE(s.queries.size(), 2);
        QCOMPARE(s.query(1).options["categories"].toArray(), QJsonArray({"outro"}));
        s.store.setSetting("incognito", true);
        QCOMPARE(s.cancellations.size(), 2);
        s.answer({interval("outro", 9000, duration)}, 1);
        QCOMPARE(s.segments.actionAt(9000, duration).policy, SponsorPolicy::Off);
    }

    void skipAndPromptOverlap() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Session s(root.path());
        setSponsorPolicy(s.store, "intro", SponsorPolicy::Prompt);
        s.segments.load(recording());
        QTRY_COMPARE(s.queries.size(), 1);
        s.answer({interval("music_offtopic", 4000, 5000), interval("intro", 1000, 7000),
                  interval("sponsor", 3000, 4000), interval("sponsor", 3100, 3500)});
        QCOMPARE(s.segments.actionAt(999, duration).endMs, -1);
        const auto prompt = s.segments.actionAt(1000, duration);
        QCOMPARE(prompt.policy, SponsorPolicy::Prompt);
        QCOMPARE(prompt.startMs, 1000);
        QCOMPARE(prompt.endMs, 7000);
        QVERIFY(s.segments.active(prompt, 6999));
        QVERIFY(!s.segments.active(prompt, 7000));
        QCOMPARE(s.segments.actionAt(2200, duration).policy, SponsorPolicy::Off);
        const auto skip = s.segments.actionAt(3000, duration);
        QCOMPARE(skip.policy, SponsorPolicy::Skip);
        QCOMPARE(skip.startMs, 3000);
        QCOMPARE(skip.endMs, 5000);
        QCOMPARE(skip.title.count("Sponsor"), 1);
        QVERIFY(skip.title.contains("Non-music"));
        QCOMPARE(s.segments.actionAt(3500, duration).policy, SponsorPolicy::Off);
        QCOMPARE(s.segments.actionAt(5000, duration).policy, SponsorPolicy::Prompt);
        QCOMPARE(s.segments.actionAt(5800, duration).policy, SponsorPolicy::Off);
        QCOMPARE(s.segments.actionAt(7000, duration).policy, SponsorPolicy::Off);
    }

    void oneReplayAndLateSamples() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Session s(root.path());
        s.segments.load(recording());
        QTRY_COMPARE(s.queries.size(), 1);
        s.answer({interval("sponsor", 1000, 2000), interval("sponsor", 4000, 6000)});
        QCOMPARE(s.segments.actionAt(1000, duration).endMs, 2000);
        const auto later = s.segments.actionAt(4000, duration);
        QCOMPARE(later.endMs, 6000);
        QCOMPARE(s.segments.actionAt(6000, duration).endMs, -1);
        QCOMPARE(s.segments.actionAt(1100, duration).endMs, -1);
        QCOMPARE(s.segments.actionAt(4400, duration).endMs, -1);
        s.segments.allowOnce(later);
        QCOMPARE(s.segments.actionAt(6100, duration).endMs, -1);
        QCOMPARE(s.segments.actionAt(4000, duration).endMs, -1);
        QCOMPARE(s.segments.actionAt(5999, duration).endMs, -1);
        QCOMPARE(s.segments.actionAt(6000, duration).endMs, -1);
        QCOMPARE(s.segments.actionAt(4100, duration).endMs, 6000);
        s.segments.seeked();
        QCOMPARE(s.segments.actionAt(1100, duration).endMs, 2000);
        s.segments.load(recording());
        QVERIFY(!s.segments.valid(later));
        QTRY_COMPARE(s.queries.size(), 2);
        s.answer({interval("sponsor", 4000, 6000)}, 1);
        s.segments.allowOnce(later);
        QCOMPARE(s.segments.actionAt(4100, duration).endMs, 6000);
    }

    void reclassifiesWithoutFetchingAgain() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Session s(root.path());
        s.segments.load(recording());
        QTRY_COMPARE(s.queries.size(), 1);
        setSponsorPolicy(s.store, "sponsor", SponsorPolicy::Prompt);
        s.answer({interval("sponsor", 1000, 2000)});
        const auto prompt = s.segments.actionAt(1200, duration);
        QCOMPARE(prompt.policy, SponsorPolicy::Prompt);
        setSponsorPolicy(s.store, "sponsor", SponsorPolicy::Skip);
        QVERIFY(!s.segments.valid(prompt));
        const auto skip = s.segments.actionAt(1300, duration);
        QCOMPARE(skip.policy, SponsorPolicy::Skip);
        QCoreApplication::processEvents();
        QCOMPARE(s.queries.size(), 1);
        QCOMPARE(s.cancellations.size(), 0);
        const auto other = s.store.addProfile("Other");
        QVERIFY(s.store.switchProfile(other));
        QVERIFY(!s.segments.valid(skip));
        QCOMPARE(s.segments.actionAt(1500, duration).policy, SponsorPolicy::Off);
    }

    void ignoresInvalidEntries() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Session s(root.path());
        s.segments.load(recording());
        QTRY_COMPARE(s.queries.size(), 1);
        auto mute = interval("sponsor", 1000, 2000);
        mute["actionType"] = "mute";
        s.answer({mute, interval("outro", 0, 500), interval("unknown", 0, 500),
                  interval("sponsor", -1, 800), interval("sponsor", 900, 900),
                  interval("sponsor", 1001, 900), interval("sponsor", 1400, duration + 1),
                  interval("sponsor", 4000, 4500)});
        QCOMPARE(s.segments.actionAt(0, duration).policy, SponsorPolicy::Off);
        QCOMPARE(s.segments.actionAt(1500, duration).policy, SponsorPolicy::Off);
        QCOMPARE(s.segments.actionAt(4000, 4100).policy, SponsorPolicy::Off);
        QCOMPARE(s.segments.actionAt(4000, duration).endMs, 4500);
    }
};

QTEST_GUILESS_MAIN(SegmentsTest)
#include "segments_test.moc"
