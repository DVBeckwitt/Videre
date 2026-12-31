// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#include "choices.h"
#include "controls.h"
#include "core/discovery.h"

#include <QCheckBox>
#include <QComboBox>
#include <QJsonArray>
#include <QListWidget>
#include <QMainWindow>
#include <QMessageBox>
#include <QPlainTextEdit>
#include <QPointer>
#include <QPushButton>
#include <QTabWidget>
#include <QTemporaryDir>
#include <QTest>

using namespace videre;

namespace {

const auto channelId = "UC" + QString(22, 'K');
const auto trackId = QStringLiteral("first_song1");

MediaItem channel() {
    MediaItem item;
    item.id = channelId;
    item.kind = Kind::Channel;
    item.title = "Astronomy club";
    return item;
}

MediaItem song() {
    MediaItem item;
    item.id = trackId;
    item.kind = Kind::Song;
    item.title = "Midnight";
    item.author = "Raven";
    item.authorId = channelId;
    item.isPublic = true;
    item.durationMs = 180'000;
    return item;
}

MediaItem playlist() {
    MediaItem list;
    list.id = "playlist:Evening songs";
    list.title = "Evening songs";
    list.kind = Kind::Playlist;
    return list;
}

struct ControlsFixture {
    QTemporaryDir temp;
    Store store{temp.path()};
    App app{store};
    QMainWindow window;
    ControlsFixture() { installRecommendationControls(app, window); }

    QDialog *open(const QString &action = "recommendation-settings") {
        emit app.windowRequested(action);
        return window.findChild<QDialog *>("recommendationSettings");
    }
};
}

class ControlsTest : public QObject {
    Q_OBJECT
private slots:
    void restoredDisabledModesNeverLearnTheirPriorHistory() {
        QTemporaryDir temp;
        Store store(temp.path());
        const auto original = store.profileId();
        store.setSetting(preferences::enabledKey(true), false);
        App app(store);
        QMainWindow window;
        installRecommendationControls(app, window);
        store.setSetting(preferences::enabledKey(true), true);
        QVERIFY(!preferences::accepts(profileOptions(store, true), 500));
        const auto other = store.addProfile("Imported");
        QVERIFY(store.switchProfile(other));
        store.setSetting("recommendations", false);
        store.setSetting(preferences::timelineKey(false), {});
        QVERIFY(store.switchProfile(original));
        QVERIFY(store.switchProfile(other));
        store.setSetting("recommendations", true);
        QVERIFY(!preferences::accepts(profileOptions(store, false), 500));
    }

    void nestedPauseIntervalsCannotReopenAnOuterWindow() {
        ControlsFixture f;
        f.store.setSetting(preferences::timelineKey(true), QVariantMap{
            {"ranges", QVariantList{QVariant{QVariantList{700, 750}}, QVariant{QVariantList{500, 900}},
                                    QVariant{QVariantList{500, 550}}, QVariant{QVariantList{650, 700}}}}});
        const auto options = profileOptions(f.store, true);
        QVERIFY(!preferences::accepts(options, 850));
        QVERIFY(!preferences::accepts(options, 600));
        QVERIFY(preferences::accepts(options, 900));
    }

    void pausedHistoryFreezesBothModesWithoutPrivatePreferenceWrites() {
        QTemporaryDir temp;
        Store store(temp.path());
        store.setSetting("rememberHistory", false);
        store.setSetting("incognito", true);
        App app(store);
        QMainWindow window;
        installRecommendationControls(app, window);
        for (const bool music : {false, true})
            QVERIFY(!store.setting(preferences::timelineKey(music)).isValid());
        store.setSetting("incognito", false);
        for (const bool music : {false, true}) {
            const auto key = preferences::timelineKey(music);
            const auto timeline = store.setting(key).toMap();
            QCOMPARE(timeline.value("pause").toLongLong(), preferences::earliestEventMs);
            preferences::resetLearning(store, music, 100);
            QCOMPARE(store.setting(key).toMap().value("pause").toLongLong(), 100);
        }
        store.setSetting("rememberHistory", true);
        for (const bool music : {false, true}) {
            const auto options = profileOptions(store, music);
            QVERIFY(options.learningEnabled);
            QVERIFY(!preferences::accepts(options, 200));
        }
    }

    void independentPlaybackWindowsKeepHistoryWithoutRelearningIt() {
        QTemporaryDir temp;
        Store store(temp.path());
        const auto key = preferences::enabledKey(true);
        store.setSetting(key, false);
        preferences::updateLearningWindow(store, true, 100);
        QVERIFY(!profileOptions(store, true).learningEnabled);
        QVERIFY(profileOptions(store, false).learningEnabled);
        recordMusicSave(store, song(), false, 110);
        QVERIFY(!store.setting(profile_signals::saves.name).isValid());
        recordRecommendationImpressions(store, true, {song()}, 111);
        QVERIFY(!store.setting(profile_signals::musicViews.name).isValid());
        store.setSetting(key, true);
        preferences::updateLearningWindow(store, true, 200);
        const auto music = profileOptions(store, true);
        QVERIFY(music.learningEnabled);
        QVERIFY(preferences::accepts(music, 99));
        QVERIFY(!preferences::accepts(music, 100));
        QVERIFY(!preferences::accepts(music, 199));
        QVERIFY(preferences::accepts(music, 200));
        QVERIFY(preferences::accepts(profileOptions(store, false), 150));
    }

    void clearingOneDomainDoesNotEraseHistoryOrOtherPreferences() {
        ControlsFixture f;
        auto &store = f.store;
        store.setSetting("interests", QStringList{"space"});
        store.setSetting("musicInterests", QStringList{"jazz"});
        QVERIFY(preferences::saveImport(store, true, {"funk"}));
        QVERIFY(preferences::saveImport(store, false, {"astronomy"}));
        auto item = song();
        item.extra["watchedAt"] = QDateTime::currentDateTimeUtc().addDays(-1).toString(Qt::ISODateWithMs);
        item.extra["playedMs"] = 170'000;
        store.save("history", item);
        store.save("favorites", item);
        recordMusicSave(store, item, false);
        auto video = item;
        video.kind = Kind::Video;
        recordRecommendationImpressions(store, false, {video});
        QVERIFY(store.setting(profile_signals::watchViews.name).isValid());
        const auto now = QDateTime::currentMSecsSinceEpoch();
        preferences::resetLearning(store, true, now);
        QCOMPARE(store.count("history"), 1);
        QCOMPARE(store.count("favorites"), 1);
        QVERIFY(!store.setting("musicInterests").isValid());
        QVERIFY(!store.setting(profile_signals::saves.name).isValid());
        QVERIFY(profileOptions(store, true).subscriptionInterests.isEmpty());
        QCOMPARE(profileOptions(store, true).learnedAfterMs, now);
        QCOMPARE(profileOptions(store, false).subscriptionInterests, QStringList{"astronomy"});
        QCOMPARE(store.setting("interests").toStringList(), QStringList{"space"});
        QVERIFY(store.setting(profile_signals::watchViews.name).isValid());
        const auto neutral = song();
        auto other = neutral;
        other.id = "another_one";
        other.authorId = "other";
        const auto rows = f.app.recommend({other, neutral});
        QCOMPARE(rows.size(), 2);
        QCOMPARE(rows.first().extra.value("recommendationScore"), rows.last().extra.value("recommendationScore"));
    }

    void subscriptionSuggestionsRequireVisibleFollowedUploadsAndReview() {
        ControlsFixture f;
        auto &store = f.store;
        store.save("subscriptions", channel());
        auto first = song();
        first.kind = Kind::Video;
        first.title = "Watch Jupiter live";
        first.extra["keywords"] = QJsonArray{"Space", "Space", "Optics"};
        auto second = first;
        second.id = "other_song2";
        second.title = "Jupiter and the night";
        second.extra["keywords"] = QJsonArray{"Space", "https://fixture.invalid"};
        auto unlisted = first;
        unlisted.id = "other_song3";
        unlisted.extra["isUnlisted"] = true;
        unlisted.extra["keywords"] = QJsonArray{"private"};
        auto unrelated = first;
        unrelated.id = "other_song4";
        unrelated.authorId = "unknown";
        unrelated.extra["keywords"] = QJsonArray{"unrelated"};
        auto restricted = first;
        restricted.id = "other_song5";
        restricted.extra["authenticated"] = true;
        restricted.extra["keywords"] = QJsonArray{"private"};
        store.replace("history", {first, second, unlisted, unrelated, restricted});
        const auto terms = preferences::subscriptionSuggestions(store, false);
        QCOMPARE(terms, QStringList({"Jupiter", "Space", "Optics", "Astronomy club"}));
        QVERIFY(profileOptions(store, false).subscriptionInterests.isEmpty());
        QVERIFY(preferences::saveImport(store, false, {" astronomy   club ", "Astronomy Club", "Jupiter"}));
        QCOMPARE(profileOptions(store, false).subscriptionInterests,
                 QStringList({"astronomy club", "Jupiter"}));
        QVERIFY(!preferences::saveImport(store, true, {"https://example.invalid"}));
        QVERIFY(!preferences::saveImport(store, true, {QString(81, 'x')}));
        QStringList oversized;
        for (int i = 0; i < 33; ++i)
            oversized.append("word" + QString::number(i));
        QVERIFY(!preferences::saveImport(store, false, oversized));
        store.save("blockedChannels", channel());
        QVERIFY(preferences::subscriptionSuggestions(store, false).isEmpty());
    }

    void pausedOrResetPlaysCannotRepopulateOnboarding() {
        ControlsFixture f;
        f.store.save("subscriptions", channel());
        auto item = song();
        item.extra["watchedAt"] = 1'000;
        item.extra["playedMs"] = 80'000;
        f.store.save("history", item);
        QVERIFY(preferences::subscriptionSuggestions(f.store, true).contains(item.author));
        QCOMPARE(preferences::artistSuggestions(f.store).size(), 1);
        preferences::resetLearning(f.store, true, 1'100);
        QVERIFY(!preferences::subscriptionSuggestions(f.store, true).contains(item.author));
        QVERIFY(preferences::artistSuggestions(f.store).isEmpty());
        item.extra["watchedAt"] = 1'500;
        item.extra["playlistId"] = "local:Private";
        f.store.save("history", item);
        preferences::setPlaylistExclusion(f.store, "local:Private", true);
        QVERIFY(preferences::artistSuggestions(f.store).isEmpty());
        preferences::setPlaylistExclusion(f.store, "local:Private", false);
        QCOMPARE(preferences::artistSuggestions(f.store).size(), 1);
        f.store.setSetting(preferences::timelineKey(true), QVariantMap{
            {"ranges", QVariantList{QVariant{QVariantList{1'400, 1'600}}}}});
        QVERIFY(preferences::artistSuggestions(f.store).isEmpty());
        QVERIFY(!preferences::subscriptionSuggestions(f.store, true).contains(item.author));
        f.store.save("favorites", song());
        QCOMPARE(preferences::artistSuggestions(f.store).size(), 1);
        f.store.setSetting(preferences::enabledKey(true), false);
        QVERIFY(preferences::artistSuggestions(f.store).isEmpty());
    }

    void starterArtistsIgnoreInvalidAndDuplicateChoices() {
        ControlsFixture f;
        auto &store = f.store;
        store.save("favorites", song());
        const auto choices = preferences::artistSuggestions(store);
        QCOMPARE(choices.size(), 1);
        QCOMPARE(choices.first().id, channelId);
        QVERIFY(preferences::saveStarterArtists(store, choices));
        QVERIFY(!preferences::saveStarterArtists(store, {{"A", {}}, {"a", {}}}));
        QVERIFY(!preferences::saveStarterArtists(store, {{"A", {}}, {"B", {}}, {"C", {}}, {"D", {}}}));
        QVERIFY(!preferences::saveStarterArtists(store, {{QString(101, 'x'), {}}}));
        QVERIFY(!preferences::saveStarterArtists(store, {{"Bad", "not an artist ID"}}));
        QCOMPARE(profileOptions(store, true).starterArtists, choices);
        QVERIFY(profileOptions(store, false).starterArtists.isEmpty());
        QVERIFY(store.switchProfile(store.addProfile("Other")));
        QVERIFY(profileOptions(store, true).starterArtists.isEmpty());
    }

    void ignoredPrivateSongsRemainOnThisProfile() {
        ControlsFixture f;
        for (const bool unlisted : {false, true}) {
            auto item = song();
            item.extra.insert(unlisted ? "isListed" : "authenticated", !unlisted);
            QVERIFY(setMusicIgnored(f.store, item, true));
            QVERIFY(musicIgnored(f.store, item));
            QVERIFY(!f.store.exportProfile().value("collections").toObject().contains(preferences::ignored));
            QVERIFY(setMusicIgnored(f.store, item, false));
        }
    }

    void ignoredSongsAndPlaylistExclusionsAreReversible() {
        ControlsFixture f;
        auto &store = f.store;
        auto item = song();
        item.url = QUrl("https://fixture.invalid/music");
        item.extra["privateField"] = "unused";
        QVERIFY(setMusicIgnored(store, item, true));
        QVERIFY(musicIgnored(store, item));
        const auto saved = store.items(preferences::ignored).first();
        QVERIFY(saved.url.isEmpty());
        QVERIFY(saved.extra.isEmpty());
        QVERIFY(profileOptions(store, true).ignoredSongs.contains(item.id));
        QVERIFY(profileOptions(store, false).ignoredSongs.isEmpty());
        recordMusicSave(store, item, true);
        QVERIFY(!store.setting(profile_signals::playlists.name).isValid());
        QVERIFY(setMusicIgnored(store, item, false));
        QVERIFY(!musicIgnored(store, item));
        const auto id = recommendationPlaylistId(playlist());
        QVERIFY(id.startsWith("local:"));
        QVERIFY(!id.contains("Evening"));
        preferences::setPlaylistExclusion(store, id, true);
        const auto options = profileOptions(store, true);
        QVERIFY(!preferences::accepts(options, 1, id));
        QVERIFY(preferences::accepts(options, 1, "other"));
        QVERIFY(!store.setting(preferences::excluded).toStringList().join("").contains(id));
        preferences::setPlaylistExclusion(store, id, false);
        QVERIFY(profileOptions(store, true).excludedPlaylists.isEmpty());
    }

    void desktopSettingsAndProfileSwitch() {
        ControlsFixture f;
        f.store.save("subscriptions", channel());
        f.store.save("playlists", playlist());
        QVERIFY(setMusicIgnored(f.store, song(), true));
        QPointer<QDialog> dialog = f.open();
        QVERIFY(dialog);
        auto *tabs = dialog->findChild<QTabWidget *>("preferenceTabs");
        QVERIFY(tabs);
        dialog->findChild<QPushButton *>("suggestWatch")->click();
        QVERIFY(profileOptions(f.store, false).subscriptionInterests.isEmpty());
        dialog->findChild<QPushButton *>("saveWatch")->click();
        QCOMPARE(profileOptions(f.store, false).subscriptionInterests, QStringList{"Astronomy club"});
        dialog->findChild<QPushButton *>("resetWatch")->click();
        QPointer<QMessageBox> confirm = dialog->findChild<QMessageBox *>();
        QVERIFY(confirm);
        confirm->button(QMessageBox::Yes)->click();
        QTRY_VERIFY(!confirm);
        QVERIFY(profileOptions(f.store, false).subscriptionInterests.isEmpty());
        tabs->setCurrentIndex(1);
        dialog->findChild<QCheckBox *>("musicLearningEnabled")->click();
        QVERIFY(!profileOptions(f.store, true).learningEnabled);
        QVERIFY(profileOptions(f.store, false).learningEnabled);
        dialog->findChild<QCheckBox *>("musicLearningEnabled")->click();
        QCOMPARE(f.open("starter-artists"), dialog.data());
        QCOMPARE(tabs->currentIndex(), 2);
        dialog->findChild<QComboBox *>("starterArtist0")->setEditText("Nova");
        dialog->findChild<QPushButton *>("saveStarters")->click();
        QCOMPARE(preferences::starterArtists(f.store).first().name, "Nova");
        tabs->setCurrentIndex(3);
        auto *ignored = dialog->findChild<QListWidget *>("ignoredSongs");
        ignored->setCurrentRow(0);
        dialog->findChild<QPushButton *>("allowRecording")->click();
        QCOMPARE(ignored->count(), 0);
        auto *lists = dialog->findChild<QListWidget *>("excludedPlaylists");
        QCOMPARE(lists->count(), 1);
        lists->item(0)->setCheckState(Qt::Checked);
        QCOMPARE(profileOptions(f.store, true).excludedPlaylists.size(), 1);
        QVERIFY(f.store.switchProfile(f.store.addProfile("Other")));
        QTRY_VERIFY(!dialog);
        QVERIFY(profileOptions(f.store, true).excludedPlaylists.isEmpty());
        dialog = f.open("starter-artists");
        QVERIFY(dialog);
        f.store.setSetting("incognito", true);
        QTRY_VERIFY(!dialog);
        QVERIFY(!f.open());
        QVERIFY(!setMusicIgnored(f.store, song(), true));
        QVERIFY(!preferences::saveStarterArtists(f.store, {{"Other", {}}}));
    }
};

QTEST_MAIN(ControlsTest)
#include "controls_test.moc"
