#include "core/app.h"
#include "core/community.h"
#include "core/discovery.h"
#include "core/durable.h"
#include "core/seek_step.h"
#include "core/sources.h"

#include <QElapsedTimer>
#include <QJsonArray>
#include <QJsonDocument>
#include <QSignalSpy>
#include <QSqlQuery>
#include <QTemporaryDir>
#include <QTemporaryFile>
#include <QTest>
#include <limits>

using namespace videre;

namespace {

MediaItem video(QString id) {
    MediaItem item;
    item.id = id;
    item.title = "Video " + id;
    item.durationMs = 60000;
    return item;
}

MediaItem track(const QString &path) {
    MediaItem item;
    item.kind = Kind::LocalAudio;
    item.url = QUrl::fromLocalFile(path);
    item.id = "device:" + path;
    item.extra = {{"libraryPath", true}};
    return item;
}

MediaItem catalogSong() {
    auto song = video("song1234567");
    song.kind = Kind::Song;
    song.isPublic = true;
    return song;
}

MediaItem editedDownload(const QString &path) {
    auto song = catalogSong();
    song.url = QUrl::fromLocalFile(path);
    song.durationMs = 45000;
    song.extra = {{"downloaded", true}, {"sponsorSegmentsRemoved", true},
                  {"sponsorEditId", "594a364b-e668-4176-ab5b-945cddcee69a"}};
    return song;
}

struct Session {
    QTemporaryDir dir;
    Store store{dir.path()};
    App app{store};

    void allowRemote() {
        QObject::connect(&app, &App::resolveRequested, &app, [this](quint64 id, const MediaItem &item) {
            Source source;
            source.item = item;
            source.url = QUrl("http://127.0.0.1/" + item.id);
            emit app.resolved(id, source);
        });
    }

    void advance(qint64 position, PlaybackStatus status = PlaybackStatus::Playing) {
        auto state = app.state();
        state.status = status;
        state.positionMs = position;
        app.updateState(state);
    }
};

}

class CoreTest : public QObject {
    Q_OBJECT
private slots:
    void malformedOriginRemainsRestricted() {
        for (const auto &value : QJsonArray{QJsonValue::Null, "false", 0, 1, QJsonArray{}, QJsonObject{}}) {
            for (const auto *field : {"authenticated", "isListed", "private", "isUnlisted", "isPrivate",
                                      "isPublic", "isMembersOnly", "membersOnly", "paid", "premium",
                                      "privacy", "visibility"}) {
                auto item = video("private-row");
                item.isPublic = true;
                item.extra[field] = value;
                QVERIFY(restrictedPlaybackOrigin(item));
                const auto saved = storedPlaybackItem(item);
                QVERIFY(!saved.isPublic);
                QVERIFY(restrictedPlaybackOrigin(saved));
                const bool account = QString(field) == "authenticated";
                QCOMPARE(saved.extra.value(account ? "authenticated" : "isListed"), QJsonValue(account));
            }
        }
        QVERIFY(!restrictedPlaybackOrigin(QJsonObject{}));
        QVERIFY(!restrictedPlaybackOrigin(QJsonObject{{"authenticated", false}, {"isListed", true}}));
        QVERIFY(!restrictedPlaybackOrigin(QJsonObject{{"privacy", " PUBLIC "}, {"visibility", "Public"},
                                                      {"isPublic", true}, {"paid", false}, {"isPrivate", false}}));
        QVERIFY(restrictedPlaybackOrigin(QJsonObject{{"privacy", "unlisted"}}));
        QVERIFY(restrictedPlaybackOrigin(QJsonObject{{"visibility", "private"}}));
    }

    void malformedIncognitoSettingRequiresExplicitRepair() {
        Session s;
        QVERIFY(!s.store.setting("incognito", false).toBool());
        for (const auto &value : QVariantList{0, false, "false", 1, QVariantList{}}) {
            s.store.setSetting("incognito", value);
            const auto malformed = value.metaType() != QMetaType::fromType<bool>();
            QCOMPARE(s.store.setting("incognito", false).toBool(), malformed);
            QSignalSpy changed(&s.store, &Store::settingChanged);
            s.store.setSetting("incognito", true);
            QCOMPARE(changed.size(), 1);
            s.store.setSetting("incognito", false);
            QVERIFY(!s.store.setting("incognito", false).toBool());
        }
    }

    void settingTypeCanBeRepairedEvenWhenValuesCompareEqual() {
        Session s;
        s.store.setSetting("network/proxyEnabled", 1);
        QSignalSpy changed(&s.store, &Store::settingChanged);
        s.store.setSetting("network/proxyEnabled", true);
        QCOMPARE(changed.size(), 1);
        auto value = s.store.setting("network/proxyEnabled");
        QCOMPARE(value.metaType(), QMetaType::fromType<bool>());
        QVERIFY(value.toBool());
        s.store.setSetting("network/proxyEnabled", true);
        QCOMPARE(changed.size(), 1);
        s.store.setSetting("network/proxyEnabled", 1);
        QCOMPARE(changed.size(), 2);
        QVERIFY(s.store.setting("network/proxyEnabled").metaType() != QMetaType::fromType<bool>());
    }

    void preserveDownloadConstraintsDuringRestore() {
        Session s;
        s.store.setSetting("downloadWifiOnly", true);
        s.store.setSetting("localMusicArtwork", false);
        s.store.setSetting("downloadMusicFormat", "m4a");
        auto incoming = s.store.exportProfile();
        auto settings = incoming.value("settings").toObject();
        QCOMPARE(settings.value("downloadWifiOnly"), QJsonValue(true));
        QCOMPARE(settings.value("localMusicArtwork"), QJsonValue(false));
        QCOMPARE(settings.value("downloadMusicFormat").toString(), "m4a");
        QString error;
        settings.insert("downloadWifiOnly", false);
        settings.insert("downloadMusicFormat", "opus");
        for (const auto replace : {false, true}) {
            incoming["settings"] = settings;
            QVERIFY2(s.store.importProfile(incoming, replace, &error), qPrintable(error));
            QVERIFY(s.store.setting("downloadWifiOnly").toBool());
            QCOMPARE(s.store.setting("downloadMusicFormat").toString(), replace ? "opus" : "m4a");
        }
        settings.remove("downloadWifiOnly");
        incoming["settings"] = settings;
        QVERIFY2(s.store.importProfile(incoming, true, &error), qPrintable(error));
        QVERIFY(s.store.setting("downloadWifiOnly").toBool());
        s.store.setSetting("downloadMusicFormat", "other");
        s.store.setSetting("localMusicArtwork", "false");
        const auto filtered = s.store.exportProfile().value("settings").toObject();
        QVERIFY(!filtered.contains("downloadMusicFormat"));
        QVERIFY(!filtered.contains("localMusicArtwork"));
    }

    void playlistChangesAreAtomicOrderedAndProfileScoped() {
        Session s;
        auto first = video("playlist:One");
        first.kind = Kind::Playlist;
        auto second = video("playlist:Two");
        second.kind = Kind::Playlist;
        const auto profile = s.store.profileId();
        const Items ordered{video("a"), video("b"), video("a")};
        s.store.save("playlists", first);
        s.store.replace(first.id, ordered);
        s.store.save(second.id, video("occupied"));
        QSignalSpy changed(&s.store, &Store::collectionChanged);
        QString error;
        QVERIFY(!s.store.replaceCollections(profile, {{"playlists", {second}}}, &error, first.id, second.id));
        QVERIFY(!error.isEmpty());
        QVERIFY(!s.store.replaceCollections(profile, {{"history", {}}}, &error));
        QVERIFY(!s.store.replaceCollections("another", {{"playlists", {}}}, &error));
        QVERIFY(!s.store.replaceCollections(profile, {}, &error, first.id, first.id));
        QVERIFY(changed.isEmpty());
        QCOMPARE(s.store.items("playlists").first().id, first.id);
        QCOMPARE(s.store.count(first.id), 3);
        s.store.clear(second.id);
        s.store.save("deletedPlaylist:expired", video("expired"));
        changed.clear();
        const auto other = s.store.addProfile("Other");
        connect(&s.store, &Store::collectionChanged, &s.store, [&](const QString &) {
            if (s.store.profileId() != profile)
                return;
            QCOMPARE(s.store.count(first.id), 0);
            QCOMPARE(s.store.count(second.id), 3);
            QCOMPARE(s.store.count("deletedPlaylist:expired"), 0);
            QCOMPARE(s.store.items("playlists").first().id, second.id);
            QVERIFY(s.store.switchProfile(other));
        });
        QVERIFY(s.store.replaceCollections(profile, {{"playlists", {second}}, {"deletedPlaylist:expired", {}}},
                                           &error, first.id, second.id));
        QVERIFY(error.isEmpty());
        QCOMPARE(changed.size(), 1);
        QCOMPARE(s.store.profileId(), other);
        QCOMPARE(s.store.count(second.id), 0);
        QVERIFY(s.store.switchProfile(profile));
        const auto moved = s.store.items(second.id);
        QCOMPARE(moved.size(), ordered.size());
        for (int i = 0; i < ordered.size(); ++i)
            QCOMPARE(moved.at(i).id, ordered.at(i).id);
    }

    void bulkLookupsAreProfileScopedAndKeepCollectionOrder() {
        Session s;
        Items rows;
        QStringList keys;
        for (int i = 0; i < 1100; ++i) {
            rows << video(QString::number(i));
            keys.prepend(rows.last().key());
        }
        rows << rows.first();
        keys << rows.first().key() << "0:absent";
        s.store.replace("list", rows);
        s.store.save("other", video("absent"));
        s.store.setProgress(rows.first(), 900);
        s.store.setProgress(rows.at(999), 18000);
        s.store.setProgress(video("absent"), 2345);
        const auto result = s.store.itemsByKeys("list", keys);
        QCOMPARE(result.size(), rows.size());
        for (int i = 0; i < rows.size(); ++i)
            QCOMPARE(result.at(i).key(), rows.at(i).key());
        const auto positions = s.store.progress(rows);
        QCOMPARE(positions.size(), 2);
        QCOMPARE(positions.value(rows.first().key()), 900);
        QCOMPARE(positions.value(rows.at(999).key()), 18000);
        QVERIFY(s.store.itemsByKeys("list", {}).isEmpty());
        QVERIFY(s.store.progress(Items{}).isEmpty());
        QVERIFY(s.store.switchProfile(s.store.addProfile("Separate")));
        QVERIFY(s.store.itemsByKeys("list", keys).isEmpty());
        QVERIFY(s.store.progress(rows).isEmpty());
    }

    void desktopPreferencesRoundTripWithoutAccountOrNetworkSettings() {
        Session s;
        s.store.setSetting("startupPage", "library");
        const QVariantMap sound{{"pitch", -2}, {"transition", 4}, {"preamp", 0.5}, {"skipSilence", false},
                                {"bands", QVariantList{0, 0, 0, 1, 2, 3, 4, 5, 0, -4}}};
        const QVariantMap performance{{"cacheSeconds", 25}, {"cacheMiB", 24}, {"hardwareDecoding", true},
                                      {"decoderThreads", 2}, {"localPrefetch", 1}, {"resumeAfterReconnect", false}};
        s.store.setSetting("playbackPerformance", performance);
        s.store.setSetting("playbackSound", sound);
        s.store.setSetting("sponsorBlockPolicies", QVariantMap{{"sponsor", "prompt"}, {"intro", "off"}});
        s.store.setSetting("network/videoHeight", 1080);
        s.store.setSetting("network/audioKbps", -1);
        s.store.setSetting("catalogDensity", "compact");
        s.store.setSetting("catalogLayout", "list");
        s.store.setSetting("musicSections", QStringList{"playlists", "onRepeat"});
        s.store.setSetting("hiddenSidebarItems", QStringList{"downloads"});
        s.store.setSetting("musicPlaylistShortcuts", QStringList{"playlist:Late set"});
        s.store.setSetting("blackBackground", true);
        s.store.setSetting("closeToTray", true);
        s.store.setSetting("instances", QStringList{"untrusted"});
        s.store.setSetting("sessionId", "private");
        auto group = video("33e232f1-5473-4bdd-86c6-060f0ca44eae");
        group.kind = Kind::Playlist;
        group.extra["channelIds"] = QJsonArray{"UC123", "UC234"};
        s.store.save("subscriptionGroups", group);
        const auto snapshot = s.store.exportProfile();
        QVERIFY(s.store.switchProfile(s.store.addProfile("New")));
        QString error;
        QVERIFY2(s.store.importProfile(snapshot, true, &error), qPrintable(error));
        QCOMPARE(s.store.setting("startupPage").toString(), "library");
        QCOMPARE(s.store.setting("sponsorBlockPolicies").toMap().value("sponsor").toString(), "prompt");
        QCOMPARE(s.store.setting("network/videoHeight").toInt(), 1080);
        QCOMPARE(s.store.setting("playbackSound").toMap(), sound);
        QCOMPARE(s.store.setting("playbackPerformance").toMap(), performance);
        QCOMPARE(s.store.setting("network/audioKbps").toInt(), -1);
        QCOMPARE(s.store.setting("catalogLayout").toString(), "list");
        QCOMPARE(s.store.setting("catalogDensity").toString(), "compact");
        QCOMPARE(s.store.setting("musicSections").toStringList(), (QStringList{"playlists", "onRepeat"}));
        QCOMPARE(s.store.setting("hiddenSidebarItems").toStringList(), QStringList{"downloads"});
        QCOMPARE(s.store.setting("musicPlaylistShortcuts").toStringList(), QStringList{"playlist:Late set"});
        QVERIFY(s.store.setting("blackBackground").toBool());
        QVERIFY(s.store.setting("closeToTray").toBool());
        QVERIFY(!s.store.setting("sessionId").isValid());
        QVERIFY(!s.store.setting("instances").isValid());
        const auto groups = s.store.items("subscriptionGroups");
        QCOMPARE(groups.size(), 1);
        QCOMPARE(groups.first().extra.value("channelIds"), group.extra.value("channelIds"));
    }

    void archiveCarriesLyricsAppearanceWithoutTrackData() {
        Session s;
        const QVariantMap appearance{{"music-lyrics-text-size", "large"}, {"music-lyrics-text-alignment", "center"},
                                     {"music-lyrics-multiline", true}, {"music-lyrics-trim", false},
                                     {"miniPlayerLyrics", true}};
        for (auto it = appearance.begin(); it != appearance.end(); ++it)
            s.store.setSetting(it.key(), it.value());
        s.store.setSetting("music-lyrics-timing-id123456789", 900);
        s.store.setSetting("music-lyrics-id123456789", "private text");
        const auto settings = s.store.exportProfile().value("settings").toObject();
        for (auto it = appearance.begin(); it != appearance.end(); ++it)
            QCOMPARE(settings.value(it.key()), QJsonValue::fromVariant(it.value()));
        QVERIFY(!settings.contains("music-lyrics-timing-id123456789"));
        QVERIFY(!settings.contains("music-lyrics-id123456789"));
        for (auto it = appearance.begin(); it != appearance.end(); ++it)
            s.store.setSetting(it.key(), "invalid");
        const auto invalid = s.store.exportProfile().value("settings").toObject();
        for (auto it = appearance.begin(); it != appearance.end(); ++it)
            QVERIFY(!invalid.contains(it.key()));
    }

    void archiveRestoresFiltersFoldersAndLearningBoundaries() {
        Session s;
        auto row = video("rule-1");
        row.kind = Kind::Playlist;
        row.title = "From favorites";
        row.extra = {{"titleContains", "Café"}, {"artistContains", "Loic"}, {"albumContains", ""},
                     {"minimumRating", 4}, {"limit", 50}, {"sort", "title"}, {"descending", true}};
        s.store.save("musicRules", row);
        auto list = video("playlist:One");
        list.kind = Kind::Playlist;
        list.extra.insert("folder", "Jazz/Live");
        s.store.save("playlists", list);
        auto ignored = video("id123456789");
        ignored.kind = Kind::Song;
        s.store.save("ignoredMusic", ignored);
        auto heard = video("id987654321");
        heard.kind = Kind::Song;
        heard.extra = {{"playlistId", "local:old"}, {"playlistOccurrence", 0}, {"playedMs", 3000},
                       {"watchedAt", "2026-01-01T04:12:17.000Z"}};
        s.store.save("history", heard);
        heard.extra.insert("playlistId", "local:new");
        heard.extra.insert("playlistOccurrence", 1);
        heard.extra.insert("watchedAt", "2026-12-31T04:12:17.000Z");
        s.store.save("history", heard);
        const QString hash(64, 'a');
        const QVariantMap timeline{{"reset", 1000}, {"pause", 5000},
                                   {"ranges", QVariantList{QVariant{QVariantList{2000, 4000}}}}};
        s.store.setSetting("ranking/excludedPlaylists", QStringList{hash});
        s.store.setSetting("ranking/musicTimeline", timeline);
        s.store.setSetting("watchLearningEnabled", false);
        s.store.setSetting("musicLearningEnabled", false);
        s.store.setSetting("watchSubscriptionInterests", QStringList{"Birds"});
        s.store.setSetting("musicSubscriptionInterests", QStringList{"Jazz"});
        s.store.setSetting("music-starter-artists-v1", QVariantList{QVariantMap{{"name", "Åsa"}}});
        const auto archive = s.store.exportProfiles();
        const auto original = s.store.profileId();
        QString error;
        QVERIFY2(s.store.restoreProfiles(archive, &error), qPrintable(error));
        for (const auto &id : s.store.profiles().keys())
            if (id != original)
                QVERIFY(s.store.switchProfile(id));
        QCOMPARE(s.store.items("musicRules").value(0).extra, row.extra);
        QCOMPARE(s.store.items("playlists").value(0).extra.value("folder").toString(), "Jazz/Live");
        QCOMPARE(s.store.items("ignoredMusic").value(0).id, ignored.id);
        const auto extra = s.store.items("history").value(0).extra;
        QCOMPARE(extra.value("playlistId").toString(), "local:new");
        QCOMPARE(extra.value("playlistOccurrence").toInt(-1), 1);
        QCOMPARE(extra.value("musicPlays").toArray().at(0).toObject().value("playlistId").toString(), "local:old");
        QCOMPARE(extra.value("musicPlays").toArray().at(0).toObject().value("playlistOccurrence").toInt(-1), 0);
        QCOMPARE(s.store.setting("ranking/excludedPlaylists").toStringList(), QStringList{hash});
        QCOMPARE(s.store.setting("ranking/musicTimeline").toMap(), timeline);
        QVERIFY(!s.store.setting("watchLearningEnabled", true).toBool());
        QVERIFY(!s.store.setting("musicLearningEnabled", true).toBool());
        QCOMPARE(s.store.setting("watchSubscriptionInterests").toStringList(), QStringList{"Birds"});
        QCOMPARE(s.store.setting("musicSubscriptionInterests").toStringList(), QStringList{"Jazz"});
        QCOMPARE(s.store.setting("music-starter-artists-v1").toList().first().toMap().value("name").toString(), "Åsa");
        auto broken = s.store.exportProfile();
        auto settings = broken.value("settings").toObject();
        settings.insert("ranking/musicTimeline", QJsonObject{{"reset", -1}, {"ranges", QJsonArray{"broken"}}});
        broken.insert("settings", settings);
        QVERIFY(!s.store.importProfile(broken, true, &error));
        QCOMPARE(s.store.setting("ranking/musicTimeline").toMap(), timeline);
    }

    void privateOriginsAreKeptForLocalPlaybackOnly() {
        Session s;
        auto item = video("id987654321");
        item.isPublic = true;
        item.instanceId = "origin";
        item.extra = {{"authenticated", true}, {"isListed", false}, {"temporary", "ignore"}};
        const auto durable = storedPlaybackItem(item);
        QCOMPARE(durable.instanceId, item.instanceId);
        QVERIFY(!durable.isPublic);
        QVERIFY(!durable.extra.contains("temporary"));
        QVERIFY(durable.extra.value("authenticated").toBool());
        QVERIFY(!durable.extra.value("isListed").toBool(true));
        auto played = durable;
        played.extra.insert("watchedAt", "2026-12-31T04:12:17.000Z");
        s.store.save("history", played);
        s.store.save("favorites", played);
        s.store.setProgress(played, 12000);
        auto other = video("hiddenOnly1");
        other.extra["isListed"] = false;
        s.store.setProgress(other, 5000);
        const auto profile = s.store.exportProfile();
        QVERIFY(!profile.value("collections").toObject().contains("favorites"));
        QVERIFY(!QJsonDocument(profile).toJson().contains(played.id.toUtf8()));
        QVERIFY(!QJsonDocument(profile).toJson().contains(other.id.toUtf8()));
        QVERIFY(!QJsonDocument(s.store.exportProfiles()).toJson().contains(played.id.toUtf8()));
        QString error;
        QVERIFY(s.store.importProfile(profile, true, &error));
        QCOMPARE(s.store.items("favorites").value(0).instanceId, item.instanceId);
        QCOMPARE(s.store.items("history").value(0).instanceId, item.instanceId);
        QCOMPARE(s.store.progress(played), 12000);
        QCOMPARE(s.store.progress(other), 5000);
    }

    void migratingOldProgressHonorsPrivacyAndManualWatchState() {
        QTemporaryDir dir;
        auto hidden = video("migrate1234");
        hidden.extra = {{"watchedAt", "2026-12-31T00:00:01.000Z"}, {"isListed", false}};
        const auto visible = video("allowed1234");
        QString other;
        {
            Store store(dir.path());
            store.save("history", hidden);
            auto manual = video(hidden.id);
            manual.extra["text"] = R"({"videoId":"migrate1234","manualWatched":false})";
            store.replace("watchState", {manual});
            store.setProgress(hidden, 24000);
            store.setProgress(visible, 12000);
            other = store.addProfile("Second");
            QVERIFY(store.switchProfile(other));
            store.setProgress(visible, 1000);
            store.save("history", hidden);
            store.setProgress(hidden, 2000);
        }
        {
            auto legacy = QSqlDatabase::addDatabase("QSQLITE", "migrate");
            legacy.setDatabaseName(dir.filePath("videre.sqlite"));
            QVERIFY(legacy.open());
            QSqlQuery sql(legacy);
            QVERIFY(sql.exec("ALTER TABLE progress DROP COLUMN portable"));
        }
        QSqlDatabase::removeDatabase("migrate");
        for (int i = 0; i < 2; ++i) {
            Store store(dir.path());
            const auto archive = QJsonDocument(store.exportProfiles()).toJson();
            QVERIFY(!archive.contains(hidden.id.toUtf8()));
            QVERIFY(archive.contains(visible.id.toUtf8()));
            QVERIFY(store.switchProfile(other));
            QCOMPARE(store.progress(hidden), 2000);
            QCOMPARE(store.progress(visible), 1000);
            QVERIFY(store.switchProfile("default"));
            QCOMPARE(store.progress(hidden), 24000);
            QCOMPARE(store.progress(visible), 12000);
            const auto text = store.items("watchState").first().extra.value("text").toString();
            QCOMPARE(QJsonDocument::fromJson(text.toUtf8()).object().value("manualWatched"), QJsonValue(false));
        }
    }

    void repeatedSongHistorySeparatesRestrictedAndPublicPlays() {
        Session s;
        auto song = video("separate123");
        song.kind = Kind::Song;
        song.isPublic = true;
        const auto publicTitle = song.title;
        auto save = [&](int time, bool restricted) {
            song.extra = {{"watchedAt", QDateTime::fromMSecsSinceEpoch(time).toUTC().toString(Qt::ISODateWithMs)},
                          {"playedMs", time}, {"source", "autoplay"}, {"skipped", true}};
            song.isPublic = !restricted;
            song.title = restricted ? "Restricted title" : publicTitle;
            song.instanceId = restricted ? "private" : "public";
            if (restricted) {
                song.extra["authenticated"] = true;
                song.extra["isListed"] = false;
                song.extra["playlistId"] = "local:account";
            }
            s.store.save("history", song);
        };
        save(1000, false);
        save(2000, true);
        save(3000, false);
        const auto archive = QJsonDocument(s.store.exportProfiles()).toJson();
        QVERIFY(!archive.contains("local:account"));
        QVERIFY(!archive.contains("Restricted title"));
        const auto collection = s.store.exportProfile().value("collections").toObject();
        const auto extra = collection.value("history").toArray().first().toObject().value("extra").toObject();
        const auto plays = extra.value("musicPlays").toArray();
        QCOMPARE(plays.size(), 1);
        QCOMPARE(plays.first().toObject().value("timeMs").toInteger(), 1000);
        s.store.removeMusicHistory(song.id, 3000);
        const auto restricted = s.store.items("history").first();
        QVERIFY(restrictedPlaybackOrigin(restricted));
        QVERIFY(!restricted.isPublic);
        QCOMPARE(restricted.instanceId, "private");
        QCOMPARE(restricted.title, "Restricted title");
        QCOMPARE(restricted.extra.value("playlistId").toString(), "local:account");
        QVERIFY(!QJsonDocument(s.store.exportProfiles()).toJson().contains(song.id.toUtf8()));
        s.store.removeMusicHistory(song.id, 2000);
        const auto restored = s.store.items("history").first();
        QCOMPARE(restored.title, publicTitle);
        QCOMPARE(restored.instanceId, "public");
        QVERIFY(restored.isPublic);
        QVERIFY(!restrictedPlaybackOrigin(restored));
        QVERIFY(!restored.extra.contains("playlistId"));
        QVERIFY(restored.extra.value("skipped").toBool());
        QCOMPARE(restored.extra.value("source").toString(), "autoplay");
    }

    void modelsRoundTrip() {
        auto item = video("id");
        item.title = QString::fromUtf8("Café – 秋");
        item.url = QUrl::fromLocalFile("/tmp/a # 1");
        item.durationMs = qint64(1) << 40;
        item.extra = {{"title", item.title}, {"favorite", true}};
        item.kind = Kind::Episode;
        QVERIFY(item.isAudio());
        item.extra["mime"] = "video/mp4";
        QVERIFY(!item.isAudio());
        QVERIFY(item.isPlayable());
        QCOMPARE(MediaItem::fromJson(item.toJson()).toJson(), item.toJson());
        auto invalid = item.toJson();
        invalid["kind"] = -1;
        QVERIFY(MediaItem::fromJson(invalid).id.isEmpty());
    }

    void collectionOrderAndPaging() {
        Session s;
        const auto a = video("a"), b = video("b");
        s.store.save("favorites", a);
        s.store.save("favorites", b);
        s.store.save("favorites", a);
        QCOMPARE(s.store.count("favorites"), 2);
        QCOMPARE(s.store.items("favorites", 1).first().id, "a");
        QCOMPARE(s.store.items("favorites", 1, 1).first().id, "b");
        s.store.replace("playlist:test", {a, b, a});
        QCOMPARE(s.store.count("playlist:test"), 3);
        QVERIFY(s.store.contains("playlist:test", a));
        s.store.remove("favorites", b);
        QVERIFY(!s.store.contains("favorites", b));
        QVERIFY(s.store.contains("playlist:test", b));
        QVERIFY(!s.store.addProfile("  ").size());
        QVERIFY(!s.store.removeProfile(s.store.profileId()));
    }

    void removingProfileDeletesOnlyItsPrivateData() {
        Session s;
        const auto first = s.store.profileId();
        const auto second = s.store.addProfile("Second");
        QVERIFY(s.store.switchProfile(second));
        const auto folder = s.store.profileDir();
        QFile external(s.dir.filePath("music.flac"));
        QVERIFY(external.open(QFile::WriteOnly));
        external.write("music");
        external.close();
        QFile file(folder + "/episode");
        QVERIFY(file.open(QFile::WriteOnly));
        file.close();
        QVERIFY(QFile::link(external.fileName(), folder + "/link"));
        QVERIFY(s.store.switchProfile(first));
        QSignalSpy removed(&s.store, &Store::profileRemoved);
        QVERIFY(!s.store.removeProfile(first));
        QCOMPARE(removed.count(), 0);
        QVERIFY(s.store.removeProfile(second));
        QCOMPARE(removed.count(), 1);
        QCOMPARE(removed.first().first().toString(), second);
        QVERIFY(!QFileInfo::exists(folder));
        QVERIFY(QFileInfo::exists(external.fileName()));
        QVERIFY(!s.store.removeProfile(".."));
    }

    void erasedHistoryCannotRestoreProgressOrListeningEvents() {
        Session s;
        QSignalSpy erased(&s.store, &Store::historyErased);
        auto song = video("first-track");
        song.kind = Kind::Song;
        s.store.save("history", song);
        s.store.setProgress(song, 9000);
        const auto event = [](const QString &id, const QString &trackId) {
            auto item = video(id);
            item.kind = Kind::Song;
            item.extra["text"] = QString::fromUtf8(QJsonDocument(QJsonObject{{"trackId", trackId}})
                                                       .toJson(QJsonDocument::Compact));
            return item;
        };
        s.store.save("musicListeningEvents", event("first", song.id));
        s.store.save("musicListeningEvents", event("second", "other-track"));
        s.store.save("musicListeningEvents", event("third", song.id));
        s.store.remove("history", song);
        QCOMPARE(s.store.progress(song), 0);
        QCOMPARE(s.store.count("musicListeningEvents"), 1);
        QCOMPARE(s.store.items("musicListeningEvents").first().id, "second");
        QCOMPARE(erased.size(), 0);
        const auto clip = video("first-video");
        s.store.save("history", clip);
        s.store.save("watchState", clip);
        s.store.save("watchState", video("unrelated"));
        s.store.setProgress(clip, 13000);
        s.store.remove("history", clip);
        QCOMPARE(erased.size(), 1);
        QCOMPARE(s.store.count("watchState"), 1);
        QVERIFY(!s.store.contains("watchState", clip));
        QCOMPARE(erased.first().first().toString(), clip.id);
        s.store.setProgress(clip, 15000);
        s.store.clear("history");
        QCOMPARE(s.store.progress(clip), 0);
        QCOMPARE(s.store.count("musicListeningEvents"), 0);
        QCOMPARE(s.store.count("watchState"), 0);
        QCOMPARE(erased.size(), 2);
        QVERIFY(erased.last().first().toString().isEmpty());
    }

    void watchStateIsUniqueAndRespectsManualOverrideUntilNextPlay() {
        Session s;
        auto item = video("first-video");
        item.extra["watchedAt"] = "2026-12-31T00:00:00.000Z";
        item.extra["positionMs"] = 2000;
        const auto status = [&] {
            const auto record = s.store.items("watchState").value(0);
            return QJsonDocument::fromJson(record.extra.value("text").toString().toUtf8()).object();
        };
        s.store.save("history", item);
        QVERIFY(status().value("localPlayback").toBool());
        QVERIFY(!status().value("completed").toBool());
        item.extra["positionMs"] = 54000;
        s.store.save("history", item);
        QCOMPARE(s.store.count("watchState"), 1);
        QVERIFY(status().value("completed").toBool());
        auto record = s.store.items("watchState").first();
        auto values = status();
        values["manualWatched"] = false;
        values["completed"] = false;
        record.extra["text"] = QString::fromUtf8(QJsonDocument(values).toJson(QJsonDocument::Compact));
        s.store.save("watchState", record);
        s.store.save("history", item);
        QCOMPARE(status().value("manualWatched"), QJsonValue(false));
        QVERIFY(!status().value("completed").toBool());
        item.extra["watchedAt"] = "2026-12-31T01:00:00.000Z";
        s.store.save("history", item);
        QVERIFY(!status().contains("manualWatched"));
        QVERIFY(status().value("completed").toBool());
        QCOMPARE(s.store.count("watchState"), 1);
    }

    void removingMusicByDateAndRecordingPreservesOtherHistory() {
        Session s;
        const auto movie = video("movie");
        s.store.save("history", movie);
        s.store.setProgress(movie, 8000);
        auto song = video("QAfixture01");
        song.kind = Kind::Song;
        for (int i = 1; i <= 3; ++i) {
            const auto playedAt = QDateTime::fromMSecsSinceEpoch(i * 1000).toUTC().toString(Qt::ISODateWithMs);
            song.extra = {{"watchedAt", playedAt}, {"playedMs", i * 500},
                          {"playlistId", QString("local:%1").arg(i)}, {"playlistTitle", "set"},
                          {"playlistOccurrence", i - 1}};
            s.store.save("history", song);
            auto event = video(QString::number(i));
            event.kind = Kind::Song;
            const QJsonObject data{{"trackId", song.id}, {"playedAt", playedAt}};
            event.extra["text"] = QString::fromUtf8(QJsonDocument(data).toJson(QJsonDocument::Compact));
            s.store.save("musicListeningEvents", event);
        }
        s.store.setProgress(song, 3000);
        s.store.removeMusicHistory(song.id, 2000);
        QCOMPARE(s.store.items("history").first().extra.value("musicPlays").toArray().size(), 1);
        QCOMPARE(s.store.count("musicListeningEvents"), 2);
        QCOMPARE(s.store.progress(song), 3000);
        s.store.removeMusicHistory(song.id, 3000);
        QCOMPARE(s.store.items("history").first().extra.value("playedMs").toInt(), 500);
        QCOMPARE(s.store.items("history").first().extra.value("playlistId").toString(), "local:1");
        QCOMPARE(s.store.items("history").first().extra.value("playlistOccurrence").toInt(-1), 0);
        QVERIFY(!s.store.items("history").first().extra.contains("playlistTitle"));
        const auto savedAt = QDateTime::currentMSecsSinceEpoch();
        s.store.save("favorites", song);
        QVERIFY(s.store.items("favorites").first().extra.value("savedAt").toInteger() >= savedAt);
        QCOMPARE(s.store.progress(song), 0);
        QCOMPARE(s.store.count("musicListeningEvents"), 1);
        s.store.removeMusicHistory();
        QCOMPARE(s.store.count("history"), 1);
        QCOMPARE(s.store.count("musicListeningEvents"), 0);
        QCOMPARE(s.store.progress(movie), 8000);
        QCOMPARE(s.store.items("history").first().id, movie.id);
    }

    void pausedMusicHistoryDoesNotResumeWritingMidSong() {
        Session s;
        s.allowRemote();
        auto song = video("QAfixture01");
        song.kind = Kind::Song;
        QSignalSpy records(&s.app, &App::musicListeningRecorded);
        s.store.setSetting("musicHistoryRecordingPaused", true);
        s.app.play(song);
        QTRY_VERIFY(!s.app.source().url.isEmpty());
        s.advance(5000);
        s.store.setSetting("musicHistoryRecordingPaused", false);
        s.advance(10000, PlaybackStatus::Paused);
        QCOMPARE(records.size(), 0);
        QCOMPARE(s.store.progress(song), 0);
        s.app.play(song);
        QTRY_VERIFY(!s.app.source().url.isEmpty());
        s.advance(1000);
        QCOMPARE(records.size(), 1);
        s.store.removeMusicHistory(song.id);
        s.advance(11000, PlaybackStatus::Paused);
        QCOMPARE(records.size(), 1);
        QCOMPARE(s.store.count("history"), 0);
        QCOMPARE(s.store.progress(song), 0);
    }

    void multipleProfileRestoreIsAtomicPrivateAndNeverSwitchesProfiles() {
        Session s;
        const auto first = s.store.profileId();
        s.store.save("watchLater", video("one"));
        s.store.setSetting("syncRemembered", true);
        s.store.setSetting("instances", "test placeholder");
        const auto second = s.store.addProfile("Work");
        QVERIFY(s.store.switchProfile(second));
        s.store.save("watchLater", video("two"));
        s.store.setSetting("musicHistoryRecordingPaused", true);
        const auto before = s.store.profiles();
        QSignalSpy switching(&s.store, &Store::profileAboutToChange);
        const auto rows = s.store.exportProfiles();
        QCOMPARE(rows.size(), 2);
        QVERIFY(!QJsonDocument(rows).toJson().contains("test placeholder"));
        QVERIFY(!QJsonDocument(rows).toJson().contains("syncRemembered"));
        for (const auto &row : rows) {
            const auto buckets = row.toObject().value("profile").toObject().value("collections").toObject();
            const auto item = buckets.value("watchLater").toArray().first().toObject();
            QVERIFY(!item.contains("url"));
            QVERIFY(!item.contains("thumbnail"));
            QVERIFY(!item.contains("live"));
            QCOMPARE(item.value("durationMs").toInteger(), 60000);
        }
        auto malformed = rows;
        auto entry = rows.at(1).toObject();
        entry["profile"] = QJsonObject{};
        malformed[1] = entry;
        QString reason;
        QVERIFY(!s.store.restoreProfiles(malformed, &reason));
        QVERIFY(!reason.isEmpty());
        QCOMPARE(s.store.profiles(), before);
        QVERIFY(!s.store.restoreProfiles({rows.first(), rows.first()}, &reason));
        QCOMPARE(s.store.profiles(), before);
        QVERIFY(s.store.restoreProfiles(rows, &reason));
        QVERIFY(reason.isEmpty());
        QCOMPARE(s.store.profiles().size(), 4);
        QCOMPARE(s.store.profileId(), second);
        QCOMPARE(switching.size(), 0);
        const auto profiles = s.store.profiles();
        for (auto it = profiles.cbegin(); it != profiles.cend(); ++it) {
            if (it.key() == first || it.key() == second)
                continue;
            QVERIFY(s.store.switchProfile(it.key()));
            const bool work = it.value() == "Work";
            QCOMPARE(s.store.items("watchLater").value(0).id, work ? "two" : "one");
            QCOMPARE(s.store.setting("musicHistoryRecordingPaused", false).toBool(), work);
        }
    }

    void searchRetentionIsBoundedPerProfileAndRevocable() {
        Session s;
        for (int i = 0; i < 31; ++i)
            s.store.save("searchHistory", video(QString::number(i)));
        QCOMPARE(s.store.count("searchHistory"), 12);
        s.store.setSetting("searchHistoryLimit", 3);
        QCOMPARE(s.store.count("searchHistory"), 3);
        QCOMPARE(s.store.items("searchHistory").last().id, "28");
        s.store.setSetting("incognito", true);
        s.store.save("searchHistory", video("private"));
        QCOMPARE(s.store.items("searchHistory").first().id, "30");
        s.store.setSetting("incognito", false);
        s.store.setSetting("rememberSearch", false);
        QCOMPARE(s.store.count("searchHistory"), 0);
        s.store.save("searchHistory", video("disabled"));
        QCOMPARE(s.store.count("searchHistory"), 0);
        s.store.setSetting("rememberSearch", true);
        QCOMPARE(s.store.count("searchHistory"), 0);
        QVERIFY_EXCEPTION_THROWN(s.store.setSetting("searchHistoryLimit", 31), std::invalid_argument);
    }

    void clearHistoryDropsPendingQueueAndActivePlaybackResume() {
        Session s;
        s.allowRemote();
        const auto original = s.store.profileId();
        auto item = video("movie");
        auto other = video("next");
        s.app.play(item);
        QTRY_VERIFY(!s.app.source().url.isEmpty());
        s.advance(18000);
        s.store.replace("playbackQueue", {item, other});
        s.store.setSetting("queueIndex", 1);
        s.app.enqueue(other);
        s.store.clear("history");
        s.advance(23000, PlaybackStatus::Paused);
        QVERIFY(s.store.switchProfile(s.store.addProfile("temp")));
        QVERIFY(s.store.switchProfile(original));
        QVERIFY(s.app.queue().isEmpty());
        QCOMPARE(s.store.count("history"), 0);
        QCOMPARE(s.store.count("playbackQueue"), 0);
        QVERIFY(!s.store.setting("queueIndex").isValid());
        QCOMPARE(s.store.progress(item), 0);
    }

    void availableDownloadsTakePrecedenceAndMatchedSongsKeepIdentity() {
        Session s;
        auto song = video("song");
        song.kind = Kind::Song;
        QTemporaryFile local(s.dir.filePath("local-XXXXXX"));
        QTemporaryFile copy(s.dir.filePath("saved-XXXXXX"));
        QVERIFY(local.open() && copy.open());
        auto match = track(local.fileName());
        auto saved = song;
        saved.url = QUrl::fromLocalFile(copy.fileName());
        saved.extra["downloaded"] = true;
        auto &sources = PlaybackSources::forApp(s.app);
        sources.localSong = [match](const MediaItem &) { return match; };
        sources.download = [saved](const MediaItem &) { return saved; };
        s.app.setLocalValidator([](const MediaItem &) { return true; });
        QSignalSpy remote(&s.app, &App::resolveRequested);
        s.app.play(song);
        QTRY_COMPARE(s.app.source().url, saved.url);
        QVERIFY(remote.isEmpty());
        sources.download = {};
        s.app.play(song);
        QTRY_COMPARE(s.app.source().url, match.url);
        QCOMPARE(s.app.source().item.id, song.id);
        QCOMPARE(s.app.source().extra.value("localTrack").toObject().value("id").toString(), match.id);
        s.app.setLocalValidator([](const MediaItem &) { return false; });
        s.app.play(song);
        QTRY_COMPARE(remote.size(), 1);
        s.app.setLocalValidator([](const MediaItem &) { return true; });
        s.app.resolve(song, true, true);
        QTRY_COMPARE(remote.size(), 2);
        QVERIFY(remote.last().at(3).toBool());
    }

    void editedDownloadProgressBelongsToOneSavedRevision() {
        Session s;
        const auto song = catalogSong();
        const auto edit = editedDownload(s.dir.filePath("download.opus"));
        QCOMPARE(edit.key(), song.key());
        s.store.setProgress(song, 18000);
        s.store.setProgress(edit, 3000);
        QCOMPARE(s.store.progress(edit), 0);
        s.store.save("downloads", edit);
        s.store.setProgress(edit, 7000);
        QCOMPARE(s.store.progress(edit), 7000);
        QCOMPARE(s.store.progress(Items{edit}).value(edit.key()), 7000);
        QCOMPARE(s.store.progress(Items{song}).value(song.key()), 18000);
        const auto positions = s.store.exportProfile().value("progress").toObject();
        QCOMPARE(positions.size(), 1);
        QCOMPARE(positions.value(song.key()).toInteger(), 18000);

        auto missingId = edit;
        missingId.extra.remove("sponsorEditId");
        s.store.setProgress(missingId, 11000);
        QCOMPARE(s.store.progress(missingId), 0);
        QCOMPARE(s.store.progress(edit), 7000);
        auto replacement = edit;
        replacement.extra["sponsorEditId"] = "7826deb3-d79d-4e69-9dcc-ef6d5af7dd47";
        s.store.save("downloads", replacement);
        QCOMPARE(s.store.progress(replacement), 0);
        s.store.setProgress(replacement, 9000);
        s.store.setProgress(edit, 12000);
        QCOMPARE(s.store.progress(edit), 0);
        QCOMPARE(s.store.progress(replacement), 9000);
        QCOMPARE(s.store.progress(song), 18000);
    }

    void editedHistoryPreservesOriginalTimelineOnDeletion() {
        Session s;
        const auto song = catalogSong();
        const auto edit = editedDownload(s.dir.filePath("download.opus"));
        s.store.save("downloads", edit);
        s.store.setProgress(song, 18000);
        s.store.setProgress(edit, 7000);
        auto record = [&](MediaItem item, int time) {
            item.extra["watchedAt"] = QDateTime::fromMSecsSinceEpoch(time).toUTC().toString(Qt::ISODateWithMs);
            item.extra["playedMs"] = 500;
            s.store.save("history", item);
        };
        record(song, 1000);
        record(edit, 2000);
        QVERIFY(!s.store.exportProfile().value("collections").toObject().contains("history"));
        s.store.removeMusicHistory(song.id, 2000);
        QCOMPARE(s.store.progress(song), 18000);
        QCOMPARE(s.store.progress(edit), 0);
        QCOMPARE(s.store.items("history").first().durationMs, song.durationMs);
        record(edit, 3000);
        record(song, 4000);
        const auto rows = s.store.exportProfile().value("collections").toObject().value("history").toArray();
        QCOMPARE(rows.size(), 1);
        const auto plays = rows.first().toObject().value("extra").toObject().value("musicPlays").toArray();
        QCOMPARE(plays.size(), 1);
        QCOMPARE(plays.first().toObject().value("timeMs").toInteger(), 1000);
    }

    void editedPlaybackNeverReadsOrPublishesSyncedPositions() {
        int reads = 0;
        Session s;
        QTemporaryFile copy(s.dir.filePath("edited-XXXXXX"));
        QVERIFY(copy.open());
        const auto song = catalogSong();
        const auto edit = editedDownload(copy.fileName());
        s.store.save("downloads", edit);
        s.store.setProgress(song, 18000);
        s.store.setProgress(edit, 7000);
        s.store.setSetting("autoplayNext", false);
        auto &sources = PlaybackSources::forApp(s.app);
        sources.download = [edit](const MediaItem &) { return edit; };
        sources.syncedPosition = [&reads](const MediaItem &item) -> std::optional<qint64> {
            ++reads;
            if (item.durationMs <= 0)
                return std::nullopt;
            return 13000;
        };
        QSignalSpy writes(&sources, &PlaybackSources::progressRecorded);
        QSignalSpy starts(&s.app, &App::playRequested);
        s.app.play(edit);
        QTRY_COMPARE(starts.size(), 1);
        QCOMPARE(starts.takeFirst().at(1).toLongLong(), 7000);
        s.advance(8000);
        s.advance(9700, PlaybackStatus::Paused);
        QCOMPARE(s.store.progress(edit), 9700);
        QCOMPARE(s.store.items("history").value(0).id, song.id);
        s.app.finished();
        QCOMPARE(s.store.progress(edit), 0);
        QCOMPARE(s.store.progress(song), 18000);

        auto unknownDuration = edit;
        unknownDuration.durationMs = 0;
        s.app.play(unknownDuration);
        QTRY_COMPARE(starts.size(), 1);
        QCOMPARE(starts.takeFirst().at(1).toLongLong(), 0);
        s.advance(2000);
        s.advance(2400, PlaybackStatus::Paused);
        QCOMPARE(s.store.progress(edit), 2400);
        s.advance(2600);
        s.store.remove("downloads", edit);
        QCOMPARE(s.store.progress(edit), 0);
        s.advance(3500, PlaybackStatus::Paused);
        s.app.stop();
        QCOMPARE(s.store.progress(edit), 0);
        QCOMPARE(s.store.progress(song), 18000);
        QCOMPARE(reads, 0);
        QVERIFY(writes.isEmpty());

        sources.download = {};
        s.allowRemote();
        s.app.play(video("control1234"));
        QTRY_COMPARE(starts.size(), 1);
        QCOMPARE(starts.first().at(1).toLongLong(), 13000);
        QCOMPARE(reads, 1);
        s.advance(13500);
        s.advance(14000, PlaybackStatus::Paused);
        QCOMPARE(writes.size(), 1);
    }

    void profileSwitchRetiresLiveRequestsAndProgress() {
        Session s;
        s.allowRemote();
        const auto original = s.store.profileId();
        const auto other = s.store.addProfile("Other");
        QSignalSpy cancel(&s.app, &App::cancelRequested);
        QSignalSpy stop(&s.app, &App::stopRequested);
        s.store.setInstances({{"one", "One", QUrl("https://example.org"), {}}});
        s.store.setSetting("palette", "gruvbox");
        s.app.play(video("a"));
        QTRY_VERIFY(!s.app.source().url.isEmpty());
        s.advance(10500);
        auto pending = s.app.query({});
        QVERIFY(s.store.switchProfile(other));
        QCOMPARE(s.app.state().status, PlaybackStatus::Stopped);
        QCOMPARE(s.app.queue().size(), 0);
        QVERIFY(s.app.source().url.isEmpty());
        QCOMPARE(stop.size(), 1);
        QCOMPARE(cancel.size(), 1);
        QCOMPARE(cancel.first().first().toULongLong(), pending);
        QCOMPARE(s.store.count("history"), 0);
        QVERIFY(s.store.instances().isEmpty());
        QCOMPARE(s.store.setting("palette", "purple").toString(), "purple");
        QVERIFY(s.store.switchProfile(original));
        QCOMPARE(s.store.progress(video("a")), 10500);
        QCOMPARE(s.app.state().positionMs, 10500);
        QCOMPARE(s.app.queue().size(), 1);
        QCOMPARE(s.store.items("history").first().id, "a");
        QCOMPARE(s.store.instances().first().name, "One");
        QCOMPARE(s.store.setting("palette").toString(), "gruvbox");
        QVERIFY(s.store.removeProfile(other));
        QVERIFY(!s.store.switchProfile(other));
    }

    void noLatePlaybackAfterStopOrReplacement() {
        Session s;
        QSignalSpy requests(&s.app, &App::resolveRequested);
        QSignalSpy starts(&s.app, &App::playRequested);
        s.app.play(video("old"));
        QTRY_COMPARE(requests.size(), 1);
        s.app.play(video("new"));
        QTRY_COMPARE(requests.size(), 2);
        Source stale;
        stale.url = QUrl("http://127.0.0.1/old");
        stale.item = video("old");
        emit s.app.resolved(requests.first().first().toULongLong(), stale);
        QVERIFY(starts.isEmpty());
        QCOMPARE(s.app.state().item.id, "new");
        s.app.toggle();
        emit s.app.resolved(requests.last().first().toULongLong(), stale);
        QVERIFY(starts.isEmpty());
        QCOMPARE(s.app.state().status, PlaybackStatus::Stopped);
        QCOMPARE(s.app.queue().size(), 1);
        QCOMPARE(s.app.state().item.id, "new");
    }

    void validateOpenFilesAndUpdateQueue() {
        Session s;
        QTemporaryFile original(s.dir.filePath("original-XXXXXX"));
        QTemporaryFile replacement(s.dir.filePath("new-XXXXXX"));
        QVERIFY(original.open());
        QVERIFY(replacement.open());
        const auto a = track(original.fileName());
        const auto b = track(replacement.fileName());
        QSignalSpy remote(&s.app, &App::resolveRequested);
        QSignalSpy play(&s.app, &App::playRequested);
        s.app.play(a);
        QTRY_COMPARE(s.app.state().status, PlaybackStatus::Error);
        s.app.setLocalValidator([](const MediaItem &) { return true; });
        auto cue = a;
        cue.extra["cuePath"] = s.dir.filePath("disc.cue");
        s.app.playQueue({a, cue, a});
        const auto snapshot = s.app.queue();
        QTRY_COMPARE(play.size(), 1);
        QVERIFY(s.app.queue().constData() == snapshot.constData());
        s.advance(2000);
        s.app.replaceLocalFile(a.url, b);
        QCOMPARE(s.app.queue().at(0).url, b.url);
        QCOMPARE(s.app.queue().at(1).url, a.url);
        QCOMPARE(s.app.queue().at(2).url, b.url);
        QCOMPARE(s.app.state().item.url, b.url);
        QCOMPARE(s.app.state().positionMs, 2000);
        QCOMPARE(s.app.state().status, PlaybackStatus::Playing);
        QCOMPARE(play.size(), 1);
        s.app.play(track(s.dir.filePath("missing")));
        QTRY_COMPARE(s.app.state().status, PlaybackStatus::Error);
        QVERIFY(remote.isEmpty());
    }

    void replacingLocalFileSkipsOtherRevisionsInTheSameQueue() {
        Session s;
        auto old = track(s.dir.filePath("song.flac"));
        old.extra["revision"] = "old";
        auto current = old;
        current.extra["revision"] = "current";
        const auto renamed = track(s.dir.filePath("renamed.flac"));
        s.app.setLocalValidator([](const MediaItem &) { return true; });
        s.app.playQueue({old, current, old});
        s.app.replaceLocalFile(current.url, renamed, [&](const MediaItem &row) {
            return row.extra.value("revision") == current.extra.value("revision");
        });
        QCOMPARE(s.app.queue().at(0).url, old.url);
        QCOMPARE(s.app.queue().at(1).url, renamed.url);
        QCOMPARE(s.app.queue().at(2).url, old.url);
        QCOMPARE(s.app.state().item.url, old.url);
    }

    void playbackPublishesOneCoherentQueueChange() {
        QStringList selections;
        Session s;
        s.allowRemote();
        QSignalSpy starts(&s.app, &App::playRequested);
        connect(&s.app, &App::queueChanged, this, [&] {
            const auto &queue = s.app.queue();
            QCOMPARE(s.app.state().status, PlaybackStatus::Loading);
            QCOMPARE(queue.value(s.app.currentIndex()).key(), s.app.state().item.key());
            selections.append(s.app.state().item.id);
        });
        s.app.play(video("first"));
        s.app.playQueue({video("next"), catalogSong(), video("last")}, 1);
        QTRY_COMPARE(starts.size(), 1);
        s.advance(4500);
        s.app.removeAt(1);
        QCOMPARE(s.store.progress(catalogSong()), 4500);
        QTRY_COMPARE(starts.size(), 2);
        QCOMPARE(selections, QStringList({"first", catalogSong().id, "last"}));
    }

    void resolvingDuringLoadNotificationStillOpensPlayer() {
        for (bool fromQueue : {true, false}) {
            Session s;
            s.allowRemote();
            QSignalSpy starts(&s.app, &App::playRequested);
            QSignalSpy navigations(&s.app, &App::navigationRequested);
            QSignalSpy states(&s.app, &App::stateChanged);
            connect(&s.app, &App::playRequested, &s.app, [&] { s.advance(0); });
            auto resolve = [] { QCoreApplication::processEvents(); };
            if (fromQueue)
                connect(&s.app, &App::queueChanged, &s.app, resolve, Qt::SingleShotConnection);
            else
                connect(&s.app, &App::stateChanged, &s.app, resolve, Qt::SingleShotConnection);
            s.app.play(video("nested"));
            QCOMPARE(starts.size(), 1);
            QCOMPARE(navigations.size(), 1);
            QCOMPARE(navigations.first().first().value<Page>(), Page::Player);
            QCOMPARE(navigations.first().at(1).value<MediaItem>().id, "nested");
            QCOMPARE(states.size(), fromQueue ? 1 : 2);
            QCOMPARE(states.last().first().value<PlayerState>().status, PlaybackStatus::Playing);
        }
    }

    void changingProfileOnPlaybackErrorSuppressesStaleNotice_data() {
        QTest::addColumn<QString>("event");
        QTest::newRow("resolver error") << QStringLiteral("resolve");
        QTest::newRow("player error") << QStringLiteral("play");
        QTest::newRow("saving position") << QStringLiteral("progress");
    }

    void changingProfileOnPlaybackErrorSuppressesStaleNotice() {
        QFETCH(QString, event);
        Session s;
        const auto other = s.store.addProfile("Other");
        QSignalSpy notices(&s.app, &App::notification);
        QSignalSpy positions(&PlaybackSources::forApp(s.app), &PlaybackSources::progressRecorded);
        if (event == "progress") {
            connect(&PlaybackSources::forApp(s.app), &PlaybackSources::progressRecorded, &s.app, [&] {
                QVERIFY(s.store.switchProfile(other));
            }, Qt::SingleShotConnection);
        } else {
            connect(&s.app, &App::stateChanged, &s.app, [&](const PlayerState &state) {
                if (state.status == PlaybackStatus::Error)
                    QVERIFY(s.store.switchProfile(other));
            });
        }
        if (event == "resolve") {
            connect(&s.app, &App::resolveRequested, &s.app, [&](quint64 id) {
                Source source;
                source.error = "Unable to resolve";
                emit s.app.resolved(id, source);
            });
        } else {
            s.allowRemote();
            connect(&s.app, &App::playRequested, &s.app, [&] {
                s.advance(1200);
                auto state = s.app.state();
                state.error = "Unable to play";
                state.status = PlaybackStatus::Error;
                s.app.updateState(state);
            });
        }
        s.app.play(video("previous"));
        QCoreApplication::processEvents();
        QCOMPARE(s.store.profileId(), other);
        QVERIFY(notices.isEmpty());
        QCOMPARE(positions.size(), event == "resolve" ? 0 : 1);
    }

    void changingProfileDuringLoadRetiresThePreviousRequest_data() {
        QTest::addColumn<QString>("event");
        QTest::newRow("queue changed") << QStringLiteral("queue");
        QTest::newRow("loading state") << QStringLiteral("loading");
        QTest::newRow("saved position") << QStringLiteral("queueIndex");
        QTest::newRow("stop previous") << QStringLiteral("stop");
        QTest::newRow("cancel previous") << QStringLiteral("cancel");
    }

    void changingProfileDuringLoadRetiresThePreviousRequest() {
        QFETCH(QString, event);
        Session s;
        const auto first = s.store.profileId();
        const auto other = s.store.addProfile("Other");
        s.store.replace("playbackQueue", {video("intro"), video("previous")});
        s.store.setSetting("queueIndex", 0);
        QVERIFY(s.store.switchProfile(other));
        s.store.replace("playbackQueue", {catalogSong()});
        QVERIFY(s.store.switchProfile(first));
        if (event == "stop" || event == "cancel")
            s.app.playIndex(0);
        QSignalSpy navigations(&s.app, &App::navigationRequested);
        QSignalSpy resolves(&s.app, &App::resolveRequested);
        auto switchProfile = [&] { QVERIFY(s.store.switchProfile(other)); };
        if (event == "queue")
            connect(&s.app, &App::queueChanged, &s.app, switchProfile, Qt::SingleShotConnection);
        else if (event == "loading")
            connect(&s.app, &App::stateChanged, &s.app, switchProfile, Qt::SingleShotConnection);
        else if (event == "stop")
            connect(&s.app, &App::stopRequested, &s.app, switchProfile, Qt::SingleShotConnection);
        else if (event == "cancel")
            connect(&s.app, &App::cancelRequested, &s.app, switchProfile, Qt::SingleShotConnection);
        else
            connect(&s.store, &Store::settingChanged, &s.app, [&](const QString &key) {
                if (key == "queueIndex")
                    switchProfile();
            }, Qt::SingleShotConnection);
        s.app.playIndex(1);
        QCoreApplication::processEvents();
        QCOMPARE(s.store.profileId(), other);
        QCOMPARE(s.app.queue().size(), 1);
        QCOMPARE(s.app.queue().first().key(), catalogSong().key());
        QCOMPARE(s.app.state().status, PlaybackStatus::Stopped);
        QVERIFY(resolves.isEmpty());
        QVERIFY(navigations.isEmpty());
    }

    void changingProfileInPlaybackCallbacksKeepsRestoredQueue_data() {
        QTest::addColumn<bool>("finishing");
        QTest::newRow("resolved duration") << false;
        QTest::newRow("completed playback") << true;
    }

    void changingProfileInPlaybackCallbacksKeepsRestoredQueue() {
        QFETCH(bool, finishing);
        Session s;
        const auto first = s.store.profileId();
        const auto other = s.store.addProfile("Other");
        QVERIFY(s.store.switchProfile(other));
        s.store.replace("playbackQueue", {catalogSong(), video("later")});
        QVERIFY(s.store.switchProfile(first));
        auto &sources = PlaybackSources::forApp(s.app);
        auto selected = video("previous");
        selected.durationMs = 0;
        QSignalSpy requests(&s.app, &App::resolveRequested);
        s.app.play(selected);
        QTRY_COMPARE(requests.size(), 1);
        if (!finishing)
            sources.syncedPosition = [&](const MediaItem &) -> std::optional<qint64> {
                s.store.switchProfile(other);
                return 1250;
            };
        Source source;
        source.url = QUrl("http://127.0.0.1/stream");
        source.item = video("previous");
        QSignalSpy starts(&s.app, &App::playRequested);
        emit s.app.resolved(requests.takeFirst().first().toULongLong(), source);
        if (finishing) {
            QCOMPARE(starts.size(), 1);
            starts.clear();
            auto playing = s.app.state();
            playing.status = PlaybackStatus::Playing;
            playing.durationMs = source.item.durationMs;
            playing.positionMs = 1200;
            s.app.updateState(playing);
            connect(&sources, &PlaybackSources::progressRecorded, &s.app, [&] {
                QVERIFY(s.store.switchProfile(other));
            }, Qt::SingleShotConnection);
            s.app.finished();
        }
        QCoreApplication::processEvents();
        QCOMPARE(s.store.profileId(), other);
        QCOMPARE(s.app.currentIndex(), 0);
        QCOMPARE(s.app.queue().at(0).key(), catalogSong().key());
        QCOMPARE(s.app.state().status, PlaybackStatus::Stopped);
        QVERIFY(starts.isEmpty());
        QVERIFY(requests.isEmpty());
        if (finishing) {
            QVERIFY(s.store.switchProfile(first));
            QCOMPARE(s.store.progress(source.item), 0);
            const auto history = s.store.items("history");
            QCOMPARE(history.size(), 1);
            QCOMPARE(history.first().extra["positionMs"].toInteger(), source.item.durationMs);
        }
    }

    void queueSelectionAndRowsBecomeVisibleTogether() {
        Session s;
        QList<int> observed;
        connect(&s.store, &Store::collectionChanged, &s.app, [&](const QString &name) {
            if (name == "playbackQueue")
                observed.append(s.store.setting("queueIndex", -1).toInt());
        });
        s.app.playQueue({video("a"), video("b"), video("c")}, 2);
        QTRY_COMPARE(observed.size(), 1);
        QCOMPARE(observed.first(), 2);
        s.app.move(2, 0);
        QTRY_COMPARE(observed.size(), 2);
        QCOMPARE(observed.last(), 0);
        s.app.clearQueue();
        QTRY_COMPARE(observed.size(), 3);
        QCOMPARE(observed.last(), -1);
    }

    void appendKeepsPreviouslyPersistedRows() {
        Session s;
        s.app.playQueue({video("a"), video("b"), video("a")}, 1);
        QTRY_COMPARE(s.store.count("playbackQueue"), 3);
        {
            auto monitor = QSqlDatabase::addDatabase("QSQLITE", "queueChanges");
            monitor.setDatabaseName(s.dir.filePath("videre.sqlite"));
            QVERIFY(monitor.open());
            QSqlQuery sql(monitor);
            QVERIFY(sql.exec("CREATE TABLE deletedRows(seq INTEGER)"));
            QVERIFY(sql.exec("CREATE TRIGGER observeDelete AFTER DELETE ON media "
                             "WHEN OLD.bucket='playbackQueue' BEGIN INSERT INTO deletedRows VALUES(OLD.seq); END"));
            QVERIFY(sql.exec("CREATE TABLE updatedRows(seq INTEGER)"));
            QVERIFY(sql.exec("CREATE TRIGGER observeUpdate AFTER UPDATE ON media "
                             "WHEN OLD.bucket='playbackQueue' BEGIN INSERT INTO updatedRows VALUES(OLD.seq); END"));
            s.app.enqueue({video("b"), video("e")});
            QTRY_COMPARE(s.store.count("playbackQueue"), 5);
            s.app.move(0, 1);
            s.app.move(2, 3);
            QTRY_COMPARE(s.store.items("playbackQueue").value(0).id, "b");
            QCOMPARE(s.store.items("playbackQueue").value(2).id, "b");
            QCOMPARE(s.store.setting("queueIndex").toInt(), 0);
            QVERIFY(sql.exec("SELECT count(*) FROM deletedRows"));
            QVERIFY(sql.next());
            QCOMPARE(sql.value(0).toInt(), 0);
            QVERIFY(sql.exec("SELECT count(*) FROM updatedRows"));
            QVERIFY(sql.next());
            QCOMPARE(sql.value(0).toInt(), 4);
        }
        QSqlDatabase::removeDatabase("queueChanges");
        s.app.enqueue(video("next"), true);
        s.app.move(0, 4);
        s.app.removeAt(5);
        s.app.enqueue(video("last"));
        QTRY_COMPARE(s.store.count("playbackQueue"), 6);
        const auto saved = s.store.items("playbackQueue");
        QCOMPARE(saved.size(), s.app.queue().size());
        for (int i = 0; i < saved.size(); ++i)
            QCOMPARE(saved.at(i).toJson(), s.app.queue().at(i).toJson());
        QCOMPARE(s.store.setting("queueIndex").toInt(), s.app.currentIndex());
    }

    void disabledQueueRetentionCancelsPendingSaveAndIndex() {
        QTemporaryDir directory;
        Store store(directory.path());
        {
            App app(store);
            store.setSetting("queueIndex", 2);
            app.playQueue({video("first"), video("second")}, 1);
            store.setSetting("rememberQueue", false);
            store.setSetting("rememberQueue", true);
            app.enqueue(video("another"));
            app.playIndex(0);
            QVERIFY(!store.setting("queueIndex").isValid());
        }
        QCOMPARE(store.count("playbackQueue"), 0);
        QVERIFY(!store.setting("queueIndex").isValid());
        {
            App app(store);
            app.play(video("new"));
        }
        QCOMPARE(store.items("playbackQueue").value(0).id, "new");
    }

    void transientQueueDoesNotPreventSavingNormalItems() {
        Session s;
        auto file = track("/tmp/transient");
        file.extra = {{"openedFile", true}};
        s.app.play(video("before"));
        QTRY_COMPARE(s.store.count("playbackQueue"), 1);
        s.app.play(file);
        QTRY_COMPARE(s.store.count("playbackQueue"), 0);
        s.app.enqueue(video("after"));
        s.app.removeAt(0);
        QTRY_COMPARE(s.store.items("playbackQueue").value(0).id, "after");
    }

    void runtimeOnlyResolutionUpdatesSharedQueue() {
        Session s;
        QSignalSpy requests(&s.app, &App::resolveRequested);
        QSignalSpy starts(&s.app, &App::playRequested);
        const auto selected = video("selected");
        s.app.playQueue({video("first"), selected}, 1);
        const auto snapshot = s.app.queue();
        QTRY_COMPARE(requests.size(), 1);
        Source source;
        source.item = selected;
        source.item.extra["captions"] = QJsonArray{QJsonObject{{"label", "English"}}};
        source.url = QUrl("https://example.invalid/video");
        QCOMPARE(storedPlaybackItem(selected).toJson(), storedPlaybackItem(source.item).toJson());
        emit s.app.resolved(requests.first().first().toULongLong(), source);
        QCOMPARE(starts.size(), 1);
        QVERIFY(s.app.queue().constData() != snapshot.constData());
        QCOMPARE(snapshot.at(1).toJson(), selected.toJson());
        QCOMPARE(s.app.queue().at(1).toJson(), source.item.toJson());
        QCOMPARE(s.app.state().item.toJson(), source.item.toJson());
    }

    void lateResolutionUpdatesOnlyTheStoredPlaybackOrigin() {
        Session s;
        auto item = video("late");
        item.isPublic = true;
        QSignalSpy requests(&s.app, &App::resolveRequested);
        s.app.play(item);
        QTRY_COMPARE(s.store.count("playbackQueue"), 1);
        QCOMPARE(requests.size(), 1);
        QVERIFY(s.store.items("playbackQueue").first().isPublic);
        Source source;
        source.item = item;
        source.item.extra["isPrivate"] = true;
        source.url = QUrl("https://example.invalid/video");
        emit s.app.resolved(requests.first().first().toULongLong(), source);
        QTRY_VERIFY(!s.store.items("playbackQueue").value(0).isPublic);
        QVERIFY(restrictedPlaybackOrigin(s.store.items("playbackQueue").first()));
    }

    void playlistVideoPositionSurvivesProfileTransfer() {
        Session s;
        auto selected = video("video123456");
        selected.isPublic = true;
        selected.extra = {{"playlistId", "PLvideos"}, {"playlistOccurrence", 1}};
        s.store.save("history", selected);
        s.store.setProgress(selected, 9000);
        Session restored;
        QString error;
        QVERIFY2(restored.store.importProfile(s.store.exportProfile(), true, &error), qPrintable(error));
        const auto saved = restored.store.items("history").first();
        QCOMPARE(saved.extra.value("playlistId").toString(), "PLvideos");
        QCOMPARE(saved.extra.value("playlistOccurrence").toInt(-1), 1);
        QCOMPARE(restored.store.progress(saved), 9000);
        selected.extra["playlistOccurrence"] = -1;
        s.store.save("history", selected);
        const auto rows = s.store.exportProfile().value("collections").toObject().value("history").toArray();
        QVERIFY(!rows.first().toObject().value("extra").toObject().contains("playlistOccurrence"));
    }

    void resolvedPlaylistRetainsTheSelectedOccurrenceOnlyForTheSamePublicSong() {
        Session s;
        auto selected = catalogSong();
        selected.extra = {{"playlistId", "local:mix"}, {"playlistTitle", "Mix"}, {"playlistOccurrence", 1}};
        QSignalSpy requests(&s.app, &App::resolveRequested);
        for (bool restricted : {false, true}) {
            s.app.play(selected);
            QTRY_COMPARE(requests.size(), 1);
            Source source;
            source.item = catalogSong();
            source.item.extra["authenticated"] = restricted;
            source.url = QUrl("https://example.invalid/music");
            emit s.app.resolved(requests.takeFirst().first().toULongLong(), source);
            s.advance(6000);
            const auto saved = s.store.items("history").first();
            QCOMPARE(saved.extra.value("playlistOccurrence").toInt(-1), restricted ? -1 : 1);
            QCOMPARE(saved.extra.contains("playlistId"), !restricted);
            s.app.stop();
        }
    }

    void replacingQueueWithSameStorageInvalidatesOldSelection() {
        Session s;
        s.app.enqueue({catalogSong(), video("next")});
        const auto before = s.app.queue();
        s.app.playQueue(before);
        QVERIFY(s.app.queue().constData() != before.constData());
        QCOMPARE(s.app.queue().at(0).key(), before.at(0).key());
    }

    void editingPrivateQueueKeepsThePlayingOccurrence() {
        Session s;
        s.allowRemote();
        auto first = catalogSong();
        first.extra = {{"playlistId", "PLsongs"}, {"playlistTitle", "Songs"}, {"playlistOccurrence", 0}};
        auto current = first;
        current.extra["playlistOccurrence"] = 1;
        s.store.setSetting("incognito", true);
        s.app.playQueue({first, current, video("old")}, 1);
        QTRY_VERIFY(!s.app.source().url.isEmpty());
        s.advance(12500);
        s.store.setSetting("incognito", false);
        const auto url = s.app.source().url;
        QSignalSpy changed(&s.app, &App::queueChanged);
        QSignalSpy stopped(&s.app, &App::stopRequested);
        QVERIFY(!s.app.editQueue({first, current}, 0));
        QVERIFY(changed.isEmpty());
        QVERIFY(s.app.editQueue({first, video("new"), current}, 2));
        QCOMPARE(changed.size(), 1);
        QVERIFY(stopped.isEmpty());
        QCOMPARE(s.app.currentIndex(), 2);
        QCOMPARE(s.app.queue().at(0).toJson(), first.toJson());
        QCOMPARE(s.app.queue().at(1).id, "new");
        QCOMPARE(s.app.queue().at(2).toJson(), current.toJson());
        QCOMPARE(s.app.source().url, url);
        QCOMPARE(s.app.source().item.toJson(), current.toJson());
        QCOMPARE(s.app.state().status, PlaybackStatus::Playing);
        QCOMPARE(s.app.state().positionMs, 12500);
        QVERIFY(!s.app.canSaveQueue());
        s.advance(15000, PlaybackStatus::Paused);
        QCOMPARE(s.store.progress(current), 0);
        QCOMPARE(s.store.count("history"), 0);
    }

    void invalidOrLockedQueueEditsAreAtomic() {
        Session s;
        const auto active = video("current");
        const auto other = video("other");
        auto channel = video("channel");
        channel.kind = Kind::Channel;
        s.app.enqueue({active, other});
        QSignalSpy changed(&s.app, &App::queueChanged);
        QVERIFY(!s.app.editQueue({active}, -1));
        QVERIFY(!s.app.editQueue({active}, 1));
        QVERIFY(!s.app.editQueue({other, active}, 0));
        QVERIFY(!s.app.editQueue({active, channel}, 0));
        QVERIFY(changed.isEmpty());
        s.store.setSetting("queueLocked", true);
        changed.clear();
        QVERIFY(!s.app.editQueue({other, active}, 1));
        QVERIFY(changed.isEmpty());
        QCOMPARE(s.app.currentIndex(), 0);
        QCOMPARE(s.app.queue().size(), 2);
        QCOMPARE(s.app.queue().first().id, active.id);
        QCOMPARE(s.app.queue().last().id, other.id);
    }

    void stoppedQueueEditRestoresTheSelectedDuplicate() {
        QTemporaryDir dir;
        Store store(dir.path());
        const auto song = catalogSong();
        {
            App app(store);
            app.enqueue({song, song, video("last")});
            QSignalSpy started(&app, &App::playRequested);
            QVERIFY(app.editQueue({video("first"), song, song}, 2));
            QVERIFY(started.isEmpty());
            QCOMPARE(app.state().status, PlaybackStatus::Stopped);
            QCOMPARE(app.currentIndex(), 2);
        }
        App restored(store);
        QCOMPARE(restored.currentIndex(), 2);
        QCOMPARE(restored.queue().size(), 3);
        QCOMPARE(restored.queue().first().id, "first");
        QCOMPARE(restored.queue().at(1).id, song.id);
        QCOMPARE(restored.queue().last().id, song.id);
        QCOMPARE(restored.state().item.id, song.id);
    }

    void videoSeekStepsBeforeDecoderAcknowledgement() {
        Session s;
        PlayerState state;
        state.item = video("first");
        state.status = PlaybackStatus::Paused;
        state.seekable = state.hasVideo = true;
        state.positionMs = 40000;
        state.durationMs = state.item.durationMs = 120000;
        s.app.updateState(state);
        QSignalSpy seeks(&s.app, &App::seekRequested);
        QCOMPARE(seekStepSeconds(s.app, true), 10);
        seekStep(s.app, true);
        seekStep(s.app, true);
        seekStep(s.app, true);
        QCOMPARE(seeks.size(), 3);
        QCOMPARE(seeks.takeFirst().first().toLongLong(), 50000);
        QCOMPARE(seeks.takeFirst().first().toLongLong(), 61000);
        QCOMPARE(seeks.takeFirst().first().toLongLong(), 73000);

        state.item.id = "second";
        s.app.updateState(state);
        seekStep(s.app, true);
        seekStep(s.app, false);
        QCOMPARE(seeks.size(), 2);
        QCOMPARE(seeks.takeFirst().first().toLongLong(), 50000);
        QCOMPARE(seeks.takeFirst().first().toLongLong(), 40000);

        state.item.id = "playing";
        state.status = PlaybackStatus::Playing;
        s.app.updateState(state);
        seekStep(s.app, true);
        state.positionMs = 50000;
        s.app.updateState(state);
        seekStep(s.app, true);
        seekStep(s.app, false);
        state.volume = 0.75;
        s.app.updateState(state);
        state.positionMs = 61000;
        s.app.updateState(state);
        seekStep(s.app, false);
        QCOMPARE(seeks.size(), 4);
        QCOMPARE(seeks.at(0).first().toLongLong(), 50000);
        QCOMPARE(seeks.at(1).first().toLongLong(), 61000);
        QCOMPARE(seeks.at(2).first().toLongLong(), 51000);
        QCOMPARE(seeks.at(3).first().toLongLong(), 40000);
    }

    void videoSeekStepResets() {
        Session s;
        PlayerState state;
        state.item = video("local");
        state.item.kind = Kind::LocalVideo;
        state.status = PlaybackStatus::Paused;
        state.seekable = state.hasVideo = true;
        state.positionMs = 40000;
        state.durationMs = state.item.durationMs = 120000;
        s.app.updateState(state);
        QSignalSpy seeks(&s.app, &App::seekRequested);
        seekStep(s.app, true);
        state.seekable = false;
        s.app.updateState(state);
        seekStep(s.app, true);
        QCOMPARE(seeks.size(), 1);
        state.seekable = true;
        s.app.updateState(state);
        seekStep(s.app, true);
        QCOMPARE(seeks.size(), 2);
        QCOMPARE(seeks.last().first().toLongLong(), 50000);

        emit s.app.seekRequested(20000);
        state.positionMs = 20000;
        s.app.updateState(state);
        seekStep(s.app, true);
        QCOMPARE(seeks.last().first().toLongLong(), 30000);
        s.store.setSetting("skipStep", 15);
        seekStep(s.app, true);
        seekStep(s.app, true);
        QCOMPARE(seeks.last().first().toLongLong(), 52000);
        s.store.setSetting("skipExponentially", false);
        seekStep(s.app, true);
        seekStep(s.app, true);
        QCOMPARE(seeks.last().first().toLongLong(), 50000);

        emit s.app.playRequested({}, 20000);
        const auto redirect = connect(&s.app, &App::seekRequested, &s.app, [&](qint64 position) {
            if (position == 35000)
                emit s.app.seekRequested(10000);
        });
        seekStep(s.app, true);
        disconnect(redirect);
        state.positionMs = 10000;
        s.app.updateState(state);
        seekStep(s.app, true);
        QCOMPARE(seeks.last().first().toLongLong(), 25000);
    }

    void seekStepLabelsAndBounds() {
        Session s;
        PlayerState state;
        state.item = video("limits");
        state.status = PlaybackStatus::Paused;
        state.seekable = state.hasVideo = true;
        state.durationMs = std::numeric_limits<qint64>::max();
        state.positionMs = state.durationMs - 1;
        s.app.updateState(state);
        for (int step : {5, 10, 15, 20, 30, 60}) {
            s.store.setSetting("skipStep", step);
            QCOMPARE(seekStepSeconds(s.app, false), step);
            QCOMPARE(seekStepSeconds(s.app, true), step);
        }
        QSignalSpy seeks(&s.app, &App::seekRequested);
        seekStep(s.app, true);
        QCOMPARE(seeks.size(), 1);
        QCOMPARE(seeks.last().first().toLongLong(), state.durationMs);
        state.item.id = "start";
        state.positionMs = 1;
        s.app.updateState(state);
        seekStep(s.app, false);
        QCOMPARE(seeks.size(), 2);
        QCOMPARE(seeks.last().first().toLongLong(), 0);
        s.store.setSetting("skipStep", 13);
        QCOMPARE(seekStepSeconds(s.app, true), 10);
    }

    void nonVideoSeekStepsStayFixed() {
        Session s;
        s.store.setSetting("skipStep", 60);
        for (auto kind : {Kind::Episode, Kind::Song, Kind::LocalAudio}) {
            PlayerState state;
            state.item.kind = kind;
            state.status = PlaybackStatus::Paused;
            state.seekable = true;
            state.positionMs = 40000;
            state.durationMs = 120000;
            s.app.updateState(state);
            const int back = kind == Kind::Episode ? 15 : 10;
            const int forward = kind == Kind::Episode ? 30 : 10;
            QCOMPARE(seekStepSeconds(s.app, false), back);
            QCOMPARE(seekStepSeconds(s.app, true), forward);
            QSignalSpy seeks(&s.app, &App::seekRequested);
            seekStep(s.app, false);
            state.positionMs -= back * 1000;
            s.app.updateState(state);
            seekStep(s.app, false);
            state.positionMs -= back * 1000;
            s.app.updateState(state);
            seekStep(s.app, true);
            QCOMPARE(seeks.size(), 3);
            QCOMPARE(seeks.at(0).first().toLongLong(), 40000 - back * 1000);
            QCOMPARE(seeks.at(1).first().toLongLong(), 40000 - back * 2000);
            QCOMPARE(seeks.at(2).first().toLongLong(), 40000 - back * 2000 + forward * 1000);
        }
    }

    void queueNavigationKeepsActiveIdentity() {
        Session s;
        s.allowRemote();
        s.app.playQueue({video("a"), video("b"), video("c")}, 1);
        QVERIFY(s.app.canGoNext() && s.app.canGoPrevious());
        s.app.move(1, 2);
        QCOMPARE(s.app.currentIndex(), 2);
        QCOMPARE(s.app.queue().at(2).id, "b");
        QVERIFY(!s.app.canGoNext());
        s.app.removeAt(0);
        QCOMPARE(s.app.currentIndex(), 1);
        s.app.enqueue(video("d"), true);
        QVERIFY(s.app.canGoNext());
        s.app.next();
        QCOMPARE(s.app.state().item.id, "d");
        s.app.setRepeat(Repeat::All);
        s.app.next();
        QCOMPARE(s.app.state().item.id, "c");
        s.app.setRepeat(Repeat::One);
        QTRY_VERIFY(!s.app.source().url.isEmpty());
        s.advance(59900);
        s.app.finished();
        QCOMPARE(s.app.state().item.id, "c");
        QCOMPARE(s.app.state().positionMs, 0);
        s.app.clearQueue();
        QVERIFY(!s.app.canGoNext() && !s.app.canGoPrevious());
        QCOMPARE(s.app.currentIndex(), -1);
    }

    void disablingAutoplayStopsEvenWhenRepeatingOneSong() {
        Session s;
        s.allowRemote();
        s.store.setSetting("autoplayNext", false);
        s.app.setRepeat(Repeat::One);
        s.app.playQueue({catalogSong(), video("next")});
        QTRY_VERIFY(!s.app.source().url.isEmpty());
        s.advance(59900);
        s.app.finished();
        QCOMPARE(s.app.state().status, PlaybackStatus::Stopped);
        QCOMPARE(s.app.currentIndex(), 0);
        QCOMPARE(s.store.progress(catalogSong()), 0);
        s.app.next();
        QCOMPARE(s.app.state().item.id, "next");
    }

    void sleepTimerCompletesProgressWithoutAdvancing() {
        Session s;
        s.allowRemote();
        s.app.playQueue({catalogSong(), video("next")});
        QTRY_VERIFY(!s.app.source().url.isEmpty());
        s.advance(59000);
        QElapsedTimer firstPlay;
        firstPlay.start();
        QTRY_VERIFY(firstPlay.elapsed() > 1);
        s.advance(60000, PlaybackStatus::Paused);
        QSignalSpy positions(&PlaybackSources::forApp(s.app), &PlaybackSources::progressRecorded);
        s.app.finished(false);
        QCOMPARE(positions.size(), 1);
        QVERIFY(positions.first().at(3).toBool());
        QCOMPARE(s.app.currentIndex(), 0);
        QCOMPARE(s.app.state().status, PlaybackStatus::Paused);
        QCOMPARE(s.store.progress(catalogSong()), 0);
        s.advance(0, PlaybackStatus::Loading);
        QElapsedTimer replay;
        replay.start();
        s.advance(0);
        s.advance(300, PlaybackStatus::Paused);
        const auto played = s.store.items("history").first().extra.value("playedMs").toInteger();
        QVERIFY(played <= replay.elapsed());
        s.app.stop();
        QCOMPARE(s.store.progress(catalogSong()), 300);
    }

    void shuffleDoesNotRepeatOrSkipHistory() {
        Session s;
        s.app.playQueue({video("a"), video("b"), video("c"), video("d")});
        s.app.setShuffle(true);
        QSet<QString> played{s.app.state().item.id};
        for (int i = 0; i < 3; ++i) {
            QVERIFY(s.app.canGoNext());
            s.app.next();
            played.insert(s.app.state().item.id);
        }
        QCOMPARE(played.size(), 4);
        QVERIFY(!s.app.canGoNext());
        const auto last = s.app.state().item.id;
        s.app.previous();
        QVERIFY(s.app.canGoNext());
        s.app.next();
        QCOMPARE(s.app.state().item.id, last);
    }

    void offlineRestartAndEphemeralFiles() {
        QTemporaryDir dir;
        QTemporaryFile file(dir.filePath("song-XXXXXX"));
        QVERIFY(file.open());
        auto local = track(file.fileName());
        auto transient = local;
        transient.id = "file:another";
        transient.extra = {{"openedFile", true}};
        {
            Store store(dir.path());
            App app(store);
            app.setLocalValidator([](const MediaItem &) { return true; });
            app.playQueue({transient, local, local}, 1);
            QTRY_VERIFY(!app.source().url.isEmpty());
            auto state = app.state();
            state.status = PlaybackStatus::Playing;
            state.positionMs = 14000;
            app.updateState(state);
        }
        Store store(dir.path());
        App app(store);
        QCOMPARE(app.queue().size(), 2);
        QCOMPARE(app.currentIndex(), 0);
        QCOMPARE(app.state().positionMs, 14000);
        QCOMPARE(app.state().status, PlaybackStatus::Stopped);
        QCOMPARE(store.count("history"), 1);
        QCOMPARE(store.progress(transient), 0);
        app.setLocalValidator([](const MediaItem &) { return true; });
        QSignalSpy starts(&app, &App::playRequested);
        app.toggle();
        QTRY_COMPARE(starts.size(), 1);
        QCOMPARE(starts.first().at(1).toLongLong(), 14000);
    }

    void profileKeepsCommunityExceptionsWithoutEnablingExternalRequests() {
        Session s;
        const QStringList exceptions{"@studio", "UCabcdefghijklmnopqrstuv"};
        s.store.setSetting("community-exceptions-aislist", exceptions);
        s.store.setSetting("community-exceptions-aimusic", QStringList{"@artist"});
        s.store.setSetting("community-actions", QVariantMap{{"music", "label"}});
        for (const QString key : {"discoveryMusic", "discoverySubscriptions", "discoveryRelated", "discoveryTopics"})
            s.store.setSetting(key, true);
        auto data = s.store.exportProfile();
        auto settings = data.value("settings").toObject();
        QCOMPARE(settings.size(), 2);
        QVERIFY(s.store.switchProfile(s.store.addProfile("Imported")));
        QString error;
        QVERIFY2(s.store.importProfile(data, true, &error), qPrintable(error));
        QCOMPARE(s.store.setting("community-exceptions-aislist").toStringList(), exceptions);
        QCOMPARE(s.store.setting("community-exceptions-aimusic").toStringList(), QStringList{"@artist"});
        QVERIFY(!s.store.setting("community-actions").isValid());
        settings.insert("community-exceptions-aimusic", QJsonArray{"https://example.org/@artist"});
        data["settings"] = settings;
        QVERIFY(!s.store.importProfile(data, true, &error));
        QCOMPARE(s.store.setting("community-exceptions-aimusic").toStringList(), QStringList{"@artist"});
    }

    void importingDisabledLearningWithoutATimelineProtectsEarlierPlays() {
        for (const QString key : {"recommendations", "rememberHistory", "watchLearningEnabled", "musicLearningEnabled"}) {
            Session s;
            auto data = s.store.exportProfile();
            data["settings"] = QJsonObject{{key, false}};
            QString error;
            QSignalSpy preferences(&s.store, &Store::settingChanged);
            QVERIFY2(s.store.importProfile(data, true, &error), qPrintable(error));
            const auto verify = [&] {
                for (bool music : {false, true}) {
                    const QString name = music ? "ranking/musicTimeline" : "ranking/watchTimeline";
                    const auto timeline = s.store.setting(name).toMap();
                    const bool unaffected = key == (music ? "watchLearningEnabled" : "musicLearningEnabled");
                    if (unaffected) {
                        QVERIFY(timeline.isEmpty());
                        continue;
                    }
                    QCOMPARE(timeline.value("pause").toLongLong(), 1);
                    QCOMPARE(timeline.value("reset").toLongLong(), 1);
                    QVERIFY(preferences.contains({name}));
                }
            };
            verify();
            const QJsonArray archive{QJsonObject{{"id", "older"}, {"name", "Imported"}, {"profile", data}}};
            QVERIFY2(s.store.restoreProfiles(archive, &error), qPrintable(error));
            const auto ids = s.store.profiles().keys("Imported");
            QCOMPARE(ids.size(), 1);
            QVERIFY(s.store.switchProfile(ids.first()));
            verify();
            const QJsonObject earlier{{"pause", 12000}, {"reset", 4000}};
            data["settings"] = QJsonObject{{key, false}, {"ranking/watchTimeline", earlier}};
            QVERIFY2(s.store.importProfile(data, true, &error), qPrintable(error));
            QCOMPARE(s.store.setting("ranking/watchTimeline").toMap(), earlier.toVariantMap());
        }
    }

    void importUsesPortableAllowListAndValidatesBeforeReplacing() {
        Session s;
        auto item = video("abc");
        item.instanceId = "private-instance";
        item.url = QUrl("https://example.org/?token=secret");
        item.thumbnail = QUrl("http://127.0.0.1/secret");
        item.extra = {{"auth", "secret"}, {"music", true}, {"portablePlaylistId", "local:abc"}};
        item.isPublic = true;
        s.store.setInstances({{"secret", "secret", QUrl("https://example.org"), {}}});
        s.store.setSetting("token", "secret");
        s.store.setSetting("theme", "light");
        s.store.setSetting("volume", .25);
        s.store.setSetting("recommendations", false);
        s.store.setSetting("blockedTopics", QStringList{"tennis", "motorcycles"});
        s.store.save("subscriptions", item);
        s.store.save("favorites", track("/secret/path"));
        s.store.save("downloads", item);
        s.store.setProgress(item, 4352);
        const auto backup = s.store.exportProfile();
        QVERIFY(!QJsonDocument(backup).toJson().contains("secret"));
        QVERIFY(!QJsonDocument(backup).toJson().contains("private-instance"));
        auto bad = backup;
        bad["settings"] = QJsonObject{{"volume", 5.0}};
        QString error;
        QVERIFY(!s.store.importProfile(bad, true, &error));
        QVERIFY(!error.isEmpty());
        QCOMPARE(s.store.count("subscriptions"), 1);
        QVERIFY(s.store.switchProfile(s.store.addProfile("Target")));
        s.store.setSetting("theme", "dark");
        s.store.save("subscriptions", video("existing"));
        QVERIFY(s.store.importProfile(backup, false, &error));
        QVERIFY(s.store.importProfile(backup, false, &error));
        QCOMPARE(s.store.count("subscriptions"), 2);
        QCOMPARE(s.store.items("subscriptions").at(0).id, "abc");
        QCOMPARE(s.store.setting("theme").toString(), "dark");
        QVERIFY(s.store.importProfile(backup, true, &error));
        QCOMPARE(s.store.count("subscriptions"), 1);
        QCOMPARE(s.store.count("downloads"), 0);
        QCOMPARE(s.store.setting("theme").toString(), "light");
        QCOMPARE(s.store.setting("blockedTopics").toStringList().size(), 2);
        QVERIFY(!s.store.setting("recommendations", true).toBool());
        QCOMPARE(s.store.progress(item), 4352);
        const auto restored = s.store.items("subscriptions").first();
        QVERIFY(!restored.isPublic);
        QVERIFY(restored.extra.value("music").toBool());
        QCOMPARE(restored.extra.value("portablePlaylistId").toString(), "local:abc");
        QVERIFY(restored.url.isEmpty() && restored.thumbnail.isEmpty());
    }

    void replacingPortableDataKeepsLocalRecords() {
        Session s;
        auto item = track("/tmp/example.ogg");
        s.store.save("favorites", item);
        s.store.save("favorites", video("old"));
        const QJsonObject blank{{"version", 1}, {"settings", QJsonObject{}},
                                {"collections", QJsonObject{}}, {"progress", QJsonObject{}}};
        QVERIFY(s.store.importProfile(blank, true, nullptr));
        QCOMPARE(s.store.count("favorites"), 1);
        QVERIFY(s.store.contains("favorites", item));
    }

    void privateListeningCannotLeakThroughDeferredWrite() {
        Session s;
        s.allowRemote();
        auto item = video("private");
        s.store.setSetting("incognito", true);
        s.app.play(item);
        QTRY_VERIFY(!s.app.source().url.isEmpty());
        s.advance(2000);
        s.store.setSetting("incognito", false);
        s.advance(4200);
        s.app.stop();
        const auto original = s.store.profileId();
        QVERIFY(s.store.switchProfile(s.store.addProfile("Second")));
        QVERIFY(s.store.switchProfile(original));
        QCOMPARE(s.store.progress(item), 0);
        QCOMPARE(s.store.count("history"), 0);
        QVERIFY(s.app.queue().isEmpty());
    }

    void completionUpdatesHistoryAndClearsResume() {
        Session s;
        s.allowRemote();
        auto item = video("finished");
        s.app.play(item);
        QTRY_VERIFY(!s.app.source().url.isEmpty());
        s.advance(200);
        s.advance(20200, PlaybackStatus::Paused);
        QCOMPARE(s.store.progress(item), 20200);
        s.advance(60000);
        s.app.finished();
        QCOMPARE(s.store.progress(item), 0);
        const auto saved = s.store.items("history").first();
        QCOMPARE(saved.extra.value("positionMs").toInteger(), 60000);
        QVERIFY(saved.extra.contains("playedMs"));
        QVERIFY(saved.extra.value("playedMs").toInteger() < 20000);
    }

    void changingProfileOnStreamFailureCancelsTheRetry() {
        Session s;
        const auto other = s.store.addProfile("Other");
        QSignalSpy requests(&s.app, &App::resolveRequested);
        Source source;
        source.item = catalogSong();
        source.url = QUrl("http://127.0.0.1/stream");
        source.instanceId = "source";
        source.retryable = [] { return true; };
        s.app.play(source.item);
        QTRY_COMPARE(requests.size(), 1);
        emit s.app.resolved(requests.takeFirst().first().toULongLong(), source);
        s.advance(1200);
        connect(&s.app, &App::stopRequested, &s.app, [&] {
            QVERIFY(s.store.switchProfile(other));
        }, Qt::SingleShotConnection);
        s.advance(1250, PlaybackStatus::Error);
        QCoreApplication::processEvents();
        QCOMPARE(s.store.profileId(), other);
        QVERIFY(s.app.queue().isEmpty());
        QCOMPARE(s.app.state().status, PlaybackStatus::Stopped);
        QVERIFY(requests.isEmpty());
    }

    void onlyTransientPublicStreamFailureAdvancesToBackup() {
        Session s;
        QSignalSpy requests(&s.app, &App::resolveRequested);
        auto item = video("public");
        item.isPublic = true;
        s.app.play(item);
        QTRY_COMPARE(requests.size(), 1);
        Source first;
        first.url = QUrl("http://127.0.0.1/stream");
        first.item = item;
        first.instanceId = "source2";
        first.extra["failedInstances"] = QJsonArray{"source1"};
        first.retryable = [] { return true; };
        emit s.app.resolved(requests.last().first().toULongLong(), first);
        s.advance(7000);
        s.advance(7150, PlaybackStatus::Error);
        QTRY_COMPARE_WITH_TIMEOUT(requests.size(), 2, 500);
        auto last = requests.last();
        const auto previous = last.at(1).value<MediaItem>().extra.value("failedInstances").toArray();
        QCOMPARE(previous, QJsonArray({"source1", "source2"}));
        Source second = first;
        second.instanceId = "source3";
        second.retryable = [] { return false; };
        QSignalSpy play(&s.app, &App::playRequested);
        emit s.app.resolved(last.first().toULongLong(), second);
        QCOMPARE(play.first().at(1).toLongLong(), 7150);
        s.advance(7500, PlaybackStatus::Error);
        QCOMPARE(s.app.state().status, PlaybackStatus::Error);
        auto priv = video("private");
        s.app.play(priv);
        QTRY_COMPARE(requests.size(), 3);
        first.item = priv;
        emit s.app.resolved(requests.last().first().toULongLong(), first);
        s.advance(20, PlaybackStatus::Error);
        QCOMPARE(s.app.state().status, PlaybackStatus::Error);
    }

    void communityChoicesFilterSuggestionsWithoutChangingTheLibrary() {
        Session s;
        auto candidate = video("sample12345");
        candidate.author = "Another";
        candidate.authorId = "Creator";
        candidate.durationMs = 480000;
        candidate.isPublic = true;
        s.store.save("favorites", candidate);
        s.store.setSetting("interests", QStringList{"Astronomy"});
        auto &filters = CommunityServices::forApp(s.app);
        QVERIFY(!s.app.recommend({candidate}, 1).isEmpty());
        filters.lookup = [](const MediaItem &item, bool music) {
            return CommunityView{!music && item.authorId == "Creator", {}};
        };
        QVERIFY(s.app.recommend({candidate}, 1).isEmpty());
        QCOMPARE(videoDiscoveryQueriesFor(s.app), QStringList{"Astronomy"});
        QCOMPARE(s.store.count("favorites"), 1);
        candidate.kind = Kind::Song;
        QVERIFY(!s.app.recommend({candidate}, 1).isEmpty());
        filters.lookup = [](const MediaItem &, bool music) {
            return CommunityView{music, {}};
        };
        QVERIFY(s.app.recommend({candidate}, 1).isEmpty());
        filters.lookup = [](const MediaItem &, bool) {
            return CommunityView{false, {"Label"}};
        };
        QVERIFY(!s.app.recommend({candidate}, 1).isEmpty());
    }

    void lateRelatedOnlyUpdatesActivePlayback_data() {
        QTest::addColumn<QString>("scenario");
        for (const char *scenario : {"playing", "paused", "loading", "ended", "profile", "replay",
                                     "incognito", "cleared", "hidden", "history", "personalization", "malformed",
                                     "unleased", "restricted", "wrong instance", "wrong item", "wrong stream",
                                     "explicit empty", "existing"})
            QTest::newRow(scenario) << QString(scenario);
    }

    void lateRelatedOnlyUpdatesActivePlayback() {
        QFETCH(QString, scenario);
        Session s;
        auto current = video("abcdefghijk");
        current.isPublic = true;
        current.instanceId = "fixture";
        auto next = current;
        next.id = "0123456789a";
        if (scenario == "restricted")
            current.extra["authenticated"] = true;
        connect(&s.app, &App::resolveRequested, &s.app, [&](quint64 id, const MediaItem &item) {
            Source source;
            source.item = item;
            source.url = QUrl("http://127.0.0.1/stream");
            source.instanceId = item.instanceId;
            if (scenario != "unleased")
                source.lease = std::make_shared<int>(1);
            if (scenario == "explicit empty")
                source.extra["recommendations"] = QJsonArray{};
            if (scenario == "existing")
                source.extra["recommendations"] = QJsonArray{video("original").toJson()};
            emit s.app.resolved(id, source);
        });
        s.app.play(current);
        QTRY_VERIFY(!s.app.source().url.isEmpty());
        auto snapshot = s.app.source();
        if (scenario != "loading")
            s.advance(1234);
        if (scenario == "replay" || scenario == "profile") {
            if (scenario == "profile")
                QVERIFY(s.store.switchProfile(s.store.addProfile("Other")));
            s.app.play(current);
            QTRY_VERIFY(s.app.source().lease && s.app.source().lease != snapshot.lease);
            s.advance(1234);
        } else if (scenario == "paused") {
            s.advance(1234, PlaybackStatus::Paused);
        } else if (scenario == "incognito") {
            s.store.setSetting("incognito", true);
            s.store.setSetting("incognito", false);
        } else if (scenario == "cleared") {
            s.store.save("playbackQueue", current);
            s.store.clear("playbackQueue");
            QVERIFY(!s.app.canSaveQueue());
        } else if (scenario == "hidden") {
            s.store.setSetting("showRelated", false);
        } else if (scenario == "history") {
            s.store.setSetting("rememberHistory", false);
        } else if (scenario == "personalization") {
            s.store.setSetting("recommendations", false);
        } else if (scenario == "malformed") {
            s.store.setSetting("showRelated", QString("true"));
        } else if (scenario == "ended") {
            s.app.finished(false);
        } else if (scenario == "wrong instance") {
            snapshot.instanceId = "other";
        } else if (scenario == "wrong item") {
            snapshot.item.id = next.id;
        } else if (scenario == "wrong stream") {
            snapshot.url.setPath("/other");
        }
        const bool allowed = scenario == "playing" || scenario == "paused";
        const bool stale = scenario == "replay" || scenario == "profile" || scenario.startsWith("wrong ");
        QCOMPARE(s.app.canSupplyRelated(), allowed || stale);
        const auto before = s.app.source();
        const auto position = s.app.state().positionMs;
        const auto queued = s.app.queue().first().toJson();
        QSignalSpy changed(&s.app, &App::relatedChanged);
        QSignalSpy played(&s.app, &App::playRequested);
        QSignalSpy stopped(&s.app, &App::stopRequested);
        QSignalSpy state(&s.app, &App::stateChanged);
        QSignalSpy queue(&s.app, &App::queueChanged);
        auto restricted = next;
        restricted.extra["isListed"] = false;
        auto other = next;
        other.instanceId = "other";
        auto file = next;
        file.url = QUrl::fromLocalFile(s.dir.filePath("video.mp4"));
        s.app.supplyRelated(snapshot, {current, restricted, other, file});
        QVERIFY(changed.isEmpty());
        QCOMPARE(s.app.source().extra, before.extra);
        s.app.supplyRelated(snapshot, {restricted, next, next});
        s.app.supplyRelated(snapshot, {next});
        QCOMPARE(changed.size(), allowed ? 1 : 0);
        QCOMPARE(s.app.canSupplyRelated(), stale);
        auto expected = before.extra;
        if (allowed)
            expected["recommendations"] = QJsonArray{next.toJson()};
        QCOMPARE(s.app.source().extra, expected);
        QVERIFY(played.isEmpty() && stopped.isEmpty() && state.isEmpty() && queue.isEmpty());
        QCOMPARE(s.app.state().positionMs, position);
        QCOMPARE(s.app.source().lease, before.lease);
        QCOMPARE(s.app.source().url, before.url);
        QCOMPARE(s.app.currentIndex(), 0);
        QCOMPARE(s.app.queue().size(), 1);
        QCOMPARE(s.app.queue().first().toJson(), queued);
    }

    void shuffleStopsAfterTheLastRecommendation() {
        Session s;
        auto a = video("a");
        auto b = video("b");
        a.isPublic = b.isPublic = true;
        b.author = "Another";
        b.authorId = "Creator";
        b.durationMs = 240000;
        s.store.setSetting("autoplayRecommendations", true);
        s.app.setShuffle(true);
        QObject::connect(&s.app, &App::resolveRequested, &s.app, [&](quint64 id, const MediaItem &item) {
            Source source;
            source.item = item;
            source.url = QUrl("http://127.0.0.1/" + item.id);
            if (item.id == a.id)
                source.extra["recommendations"] = QJsonArray{b.toJson()};
            emit s.app.resolved(id, source);
        });
        s.app.play(a);
        for (const auto &item : {a, b}) {
            QTRY_VERIFY(!s.app.source().url.isEmpty());
            QCOMPARE(s.app.state().item.id, item.id);
            s.advance(item.durationMs);
            s.app.finished();
        }
        QCOMPARE(s.app.state().status, PlaybackStatus::Stopped);
        QCOMPARE(s.app.state().item.id, b.id);
        QVERIFY(!s.app.canGoNext());
        QVERIFY(s.app.canGoPrevious());
        s.app.previous();
        QCOMPARE(s.app.state().item.id, a.id);
        s.app.next();
        QCOMPARE(s.app.state().item.id, b.id);
    }

    void optInAutoplayRespectsExistingQueueAndSkipsDuplicates() {
        Session s;
        const auto a = video("a");
        auto b = video("b");
        b.isPublic = true;
        auto c = video("c");
        c.isPublic = true;
        c.author = "Another";
        c.authorId = "Creator";
        c.durationMs = 480000;
        s.store.setSetting("autoplayRecommendations", true);
        QObject::connect(&s.app, &App::resolveRequested, &s.app, [&](quint64 id, const MediaItem &item) {
            Source source;
            source.item = item;
            source.url = QUrl("http://127.0.0.1/" + item.id);
            source.extra["recommendations"] = QJsonArray{b.toJson(), c.toJson()};
            emit s.app.resolved(id, source);
        });
        s.app.playQueue({a, b});
        QTRY_VERIFY(!s.app.source().url.isEmpty());
        s.advance(60000);
        s.app.finished();
        QTRY_COMPARE(s.app.state().item.id, "b");
        QTRY_VERIFY(!s.app.source().url.isEmpty());
        s.advance(60000);
        s.app.finished();
        QCOMPARE(s.app.queue().size(), 3);
        QCOMPARE(s.app.state().item.id, "c");
    }
};

QTEST_GUILESS_MAIN(CoreTest)
#include "core_test.moc"
