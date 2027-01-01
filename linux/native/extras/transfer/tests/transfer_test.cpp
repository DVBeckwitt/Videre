#include "core/modules.h"
#include "extras/transfer/files.h"
#include "extras/transfer/portable.h"
#include "extras/transfer/sharing.h"

#include <QApplication>
#include <QCheckBox>
#include <QClipboard>
#include <QComboBox>
#include <QDialog>
#include <QFileDialog>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLabel>
#include <QLineEdit>
#include <QMessageBox>
#include <QPushButton>
#include <QScreen>
#include <QScrollArea>
#include <QScrollBar>
#include <QSettings>
#include <QTemporaryDir>
#include <QTest>

using namespace videre;
using namespace videre::transfer;

namespace {
MediaItem sample(Kind kind, const QString &id = "abcdefghijk") {
    MediaItem item;
    item.id = id;
    item.title = "Café & 雨";
    item.author = "Example";
    item.kind = kind;
    item.durationMs = 123000;
    item.isPublic = true;
    item.thumbnail = QUrl("https://images.example/private.jpg?request=test");
    item.url = QUrl("https://media.example/stream?parameter=local");
    item.instanceId = "this-device";
    item.extra = {{"watchedAt", "2026-01-02T15:40:12.123Z"}, {"unrelated", "not-portable"}};
    return item;
}

Import androidSetting(const QString &name, const QString &value) {
    QJsonObject source{{"format", "videre"},
                       {"version", 1},
                       {"subscriptions", QJsonArray{}},
                       {"playlists", QJsonArray{}},
                       {"history", QJsonArray{}},
                       {"filters", QJsonArray{}},
                       {"progress", QJsonArray{}},
                       {"settings", QJsonArray{QJsonObject{{"name", name}, {"value", value}}}}};
    return decode(QJsonDocument(source).toJson());
}

QPushButton *button(QWidget *parent, const QString &text) {
    for (auto *candidate : parent->findChildren<QPushButton *>())
        if (candidate->text() == text)
            return candidate;
    return nullptr;
}
}

class TransferTest : public QObject {
    Q_OBJECT
    QTemporaryDir settingsDir;
private slots:
    void initTestCase() {
        QVERIFY(settingsDir.isValid());
        QSettings::setPath(QSettings::NativeFormat, QSettings::UserScope, settingsDir.path());
    }

    void publicLinks() {
        const QUrl base("https://name:sample@instance.example:8443/app/?q=ignored#fragment");
        auto item = sample(Kind::Song);
        QCOMPARE(shareLink(item, base, false, 83).toString(),
                 "https://instance.example:8443/app/watch?v=abcdefghijk&t=83");
        QCOMPARE(shareLink(item, base, true).toString(), "https://www.youtube.com/watch?v=abcdefghijk");
        QVERIFY(shareLink(item, QUrl("https://www.youtube.com"), false).isEmpty());
        QVERIFY(shareLink(item, QUrl("file:///tmp/file"), false).isEmpty());
        item.isPublic = false;
        QVERIFY(shareLink(item, base, true).isEmpty());
        QVERIFY(shareLink(sample(Kind::LocalAudio), base, false).isEmpty());
        QVERIFY(shareLink(sample(Kind::Playlist, "IVPrivate"), base, true).isEmpty());
        QCOMPARE(shareLink(sample(Kind::Playlist, "PLdemo"), base, true, 42).toString(),
                 "https://www.youtube.com/playlist?list=PLdemo");
        QCOMPARE(shareLink(sample(Kind::Channel, "UCabcdefghijklmnopqrstuv"), base, false, 56).toString(),
                 "https://instance.example:8443/app/channel/UCabcdefghijklmnopqrstuv");
    }

    void importNewPipe() {
        const QJsonObject sub{{"service_id", 0},
                              {"name", "Example"},
                              {"url", "https://m.youtube.com/channel/UCabcdefghijklmnopqrstuv"}};
        auto parse = [](QJsonArray items) {
            return decode(QJsonDocument(QJsonObject{{"subscriptions", items}}).toJson());
        };
        const auto result = parse({sub, sub});
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        QCOMPARE(result.count, 1);
        QCOMPARE(result.format, Format::NewPipe);
        const auto groups = result.profile.value("collections").toObject();
        QCOMPARE(groups.keys(), QStringList{"subscriptions"});
        const auto imported = MediaItem::fromJson(groups.value("subscriptions").toArray().first().toObject());
        QCOMPARE(imported.id, "UCabcdefghijklmnopqrstuv");
        QCOMPARE(imported.kind, Kind::Channel);
        QVERIFY(imported.url.isEmpty());
        QVERIFY(!parse({sub, QJsonObject{}}).error.isEmpty());
        QVERIFY(parse({sub, QJsonObject{}}).profile.isEmpty());
        QVERIFY(!parse({}).error.isEmpty());
    }

    void profileRoundTrip() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        const auto first = store.profileId();
        const auto second = store.addProfile("Second");
        const auto song = sample(Kind::Song);
        const auto channel = sample(Kind::Channel, "UCabcdefghijklmnopqrstuv");
        store.setSetting("theme", "dark");
        store.setSetting("palette", "purple");
        store.setSetting("rememberSearch", false);
        store.setSetting("country", "CA");
        store.setSetting("language", "pt_BR");
        store.setSetting("sponsorBlock", true);
        store.setSetting("rememberQueue", false);
        store.setSetting("searchHistoryLimit", 17);
        store.setSetting("repeatMode", 2);
        store.setSetting("rate", 1.75);
        store.setSetting("showRelated", true);
        store.setSetting("showComments", false);
        store.setSetting("hideCommentsByDefault", false);
        store.setSetting("musicHistoryRecordingPaused", true);
        store.setSetting("music-recording-ratings-v1",
                         QVariantMap{{"version", 1}, {"ratings", QVariantMap{{"abcdefghijk", 4}}}});
        store.setSetting("nonportable", "excluded-preference");
        store.save("history", song);
        store.save("watchLater", sample(Kind::Video));
        store.save("playlist:Road", song);
        auto empty = sample(Kind::Playlist, "playlist:Empty");
        empty.title = "Empty";
        store.save("playlists", empty);
        store.save("favorites", song);
        store.save("subscriptions", channel);
        store.save("downloads", sample(Kind::LocalAudio, "local-track"));
        store.setProgress(song, 42000);
        const auto profile = store.exportProfile();
        QString error;
        QStringList skipped;
        const auto linuxData = encode(profile, Format::Native, error, skipped);
        QVERIFY2(error.isEmpty(), qPrintable(error));
        QCOMPARE(decode(linuxData).profile, profile);
        const auto android = encode(profile, Format::Android, error, skipped);
        QVERIFY2(error.isEmpty(), qPrintable(error));
        for (const auto &data : {linuxData, android}) {
            for (const auto *excluded : {"not-portable", "this-device", "images.example", "media.example",
                                         "excluded-preference", "local-track"})
                QVERIFY(!data.contains(excluded));
        }
        const auto androidRoot = QJsonDocument::fromJson(android).object();
        QCOMPARE(androidRoot.value("format").toString(), "videre");
        QVERIFY(!android.contains("music-recording-ratings-v1"));
        QVERIFY(!android.contains("musicHistoryRecordingPaused"));
        QJsonObject preferences;
        for (const auto &setting : androidRoot.value("settings").toArray()) {
            const auto row = setting.toObject();
            preferences.insert(row.value("name").toString(), row.value("value"));
        }
        QCOMPARE(preferences.value("hide-suggested-videos").toString(), "false");
        QCOMPARE(preferences.value("hide-comments-by-default").toString(), "true");
        QCOMPARE(preferences.value("music-remember-queue-after-restart").toString(), "false");
        QCOMPARE(preferences.value("player-repeat").toString(), "2");
        QCOMPARE(preferences.value("locale").toString(), "pt_BR");
        QCOMPARE(androidRoot.value("musicHistory").toArray().size(), 1);
        const auto imported = decode(android);
        QVERIFY2(imported.error.isEmpty(), qPrintable(imported.error));
        QCOMPARE(imported.format, Format::Android);
        QVERIFY(store.switchProfile(second));
        store.setSetting("theme", "light");
        QVERIFY2(store.importProfile(imported.profile, false, &error), qPrintable(error));
        QCOMPARE(store.setting("theme").toString(), "light");
        QCOMPARE(store.setting("palette").toString(), "purple");
        QCOMPARE(store.setting("rememberSearch").toBool(), false);
        QCOMPARE(store.setting("country").toString(), "CA");
        QCOMPARE(store.setting("language").toString(), "pt_BR");
        QVERIFY(store.setting("sponsorBlock").toBool());
        QVERIFY(!store.setting("rememberQueue", true).toBool());
        QCOMPARE(store.setting("searchHistoryLimit").toInt(), 17);
        QCOMPARE(store.setting("repeatMode").toInt(), 2);
        QCOMPARE(store.setting("rate").toDouble(), 1.75);
        QVERIFY(store.setting("showRelated").toBool());
        QVERIFY(!store.setting("showComments").isValid());
        QVERIFY(store.setting("hideCommentsByDefault").toBool());
        QCOMPARE(store.items("history").first().extra.value("watchedAt"), song.extra.value("watchedAt"));
        QCOMPARE(store.items("playlist:Road").first().title, song.title);
        QVERIFY(store.contains("playlists", empty));
        QVERIFY(store.contains("playlists", sample(Kind::Playlist, "playlist:Road")));
        QCOMPARE(store.items("watchLater").size(), 1);
        QCOMPARE(store.items("subscriptions").first().id, channel.id);
        QCOMPARE(store.items("favorites").first().id, song.id);
        QCOMPARE(store.progress(song), 42000);
        QCOMPARE(store.count("downloads"), 0);
        QVERIFY(store.importProfile(imported.profile, false, &error));
        QCOMPARE(store.count("history"), 1);
        QCOMPARE(store.count("subscriptions"), 1);
        auto bad = imported.profile;
        bad.insert("settings", QJsonObject{{"theme", "unsupported"}});
        QVERIFY(!store.importProfile(bad, true, &error));
        QCOMPARE(store.items("playlist:Road").first().id, song.id);
        QVERIFY(store.importProfile(decode(linuxData).profile, true, &error));
        QCOMPARE(store.setting("theme").toString(), "dark");
        QVERIFY(!store.setting("showComments", true).toBool());
        QVERIFY(!store.setting("hideCommentsByDefault", true).toBool());
        QVERIFY(store.switchProfile(first));
        QCOMPARE(store.count("downloads"), 1);
        QCOMPARE(store.setting("nonportable").toString(), "excluded-preference");
    }

    void androidCommentCoverDoesNotChangeCommentAccess() {
        QTemporaryDir dir;
        Store store(dir.path());
        store.setSetting("showComments", false);
        QString error;
        QStringList skipped;
        const auto disabled = decode(encode(store.exportProfile(), Format::Android, error, skipped));
        QVERIFY2(disabled.error.isEmpty(), qPrintable(disabled.error));
        QCOMPARE(disabled.profile.value("settings").toObject().value("hideCommentsByDefault"), QJsonValue(true));
        for (const bool covered : {false, true}) {
            const auto imported = androidSetting("hide-comments-by-default", covered ? "true" : "false");
            QVERIFY2(imported.error.isEmpty(), qPrintable(imported.error));
            const auto settings = imported.profile.value("settings").toObject();
            QVERIFY(!settings.contains("showComments"));
            QCOMPARE(settings.value("hideCommentsByDefault"), QJsonValue(covered));
            QVERIFY2(store.importProfile(imported.profile, false, &error), qPrintable(error));
            QVERIFY(!store.setting("showComments", true).toBool());
            const auto restored = decode(encode(imported.profile, Format::Android, error, skipped));
            QVERIFY2(restored.error.isEmpty(), qPrintable(restored.error));
            QCOMPARE(restored.profile.value("settings").toObject(), settings);
        }
    }

    void portableVideoSeekSettings() {
        QTemporaryDir dir;
        Store store(dir.path());
        QString error;
        QStringList skipped;
        for (const int step : {5, 10, 15, 20, 30, 60}) {
            const bool exponential = step > 15;
            store.setSetting("skipStep", step);
            store.setSetting("skipExponentially", exponential);
            const auto profile = store.exportProfile();
            const auto android = encode(profile, Format::Android, error, skipped);
            QVERIFY2(error.isEmpty(), qPrintable(error));
            const auto rows = QJsonDocument::fromJson(android).object().value("settings").toArray();
            QVERIFY(rows.contains(QJsonObject{{"name", "skip-step"}, {"value", QString::number(step)}}));
            QVERIFY(rows.contains(QJsonObject{{"name", "skip-exponentially"},
                                              {"value", exponential ? "true" : "false"}}));
            const auto restored = decode(android);
            QVERIFY2(restored.error.isEmpty(), qPrintable(restored.error));
            const auto settings = restored.profile.value("settings").toObject();
            QCOMPARE(settings.value("skipStep"), QJsonValue(step));
            QCOMPARE(settings.value("skipExponentially"), QJsonValue(exponential));
            QCOMPARE(profile.value("settings").toObject(), settings);
        }
        auto invalid = store.exportProfile();
        for (const auto &value : QJsonArray{13, 10.5, "10", true}) {
            invalid["settings"] = QJsonObject{{"skipStep", value}};
            QVERIFY(!store.importProfile(invalid, true, &error));
        }
        for (const auto *toggle : {"hideCommentsByDefault", "skipExponentially"}) {
            invalid["settings"] = QJsonObject{{toggle, "true"}};
            QVERIFY(!store.importProfile(invalid, true, &error));
        }
        QCOMPARE(store.setting("skipStep").toInt(), 60);
        for (const auto *invalidStep : {"0", "601", "10.5", "bad"})
            QVERIFY(!androidSetting("skip-step", invalidStep).error.isEmpty());
        QVERIFY(!androidSetting("skip-exponentially", "yes").error.isEmpty());
        auto android = QJsonDocument::fromJson(encode(store.exportProfile(), Format::Android, error, skipped)).object();
        android["settings"] = QJsonArray{QJsonObject{{"name", "skip-step"}, {"value", "13"}},
                                         QJsonObject{{"name", "skip-exponentially"}, {"value", "false"}}};
        const auto custom = decode(QJsonDocument(android).toJson());
        QVERIFY2(custom.error.isEmpty(), qPrintable(custom.error));
        QVERIFY(!custom.skipped.isEmpty());
        const auto saved = custom.profile.value("settings").toObject();
        QVERIFY(!saved.contains("skipStep"));
        QCOMPARE(saved.value("skipExponentially"), QJsonValue(false));
    }

    void androidPlaybackSettings() {
        QTemporaryDir dir;
        Store store(dir.path());
        store.setSetting("blackBackground", true);
        store.setSetting("pauseAtZero", true);
        store.setSetting("resumeOnRise", false);
        store.setSetting("playbackSound", QVariantMap{{"transition", 3}, {"transitionSeconds", 4}});
        store.setSetting("sponsorBlockPolicies",
                         QVariantMap{{"intro", "skip"}, {"music_offtopic", "off"}, {"sponsor", "prompt"}});
        store.setSetting("network/videoHeight", 1080);
        store.setSetting("network/audioKbps", -1);
        QString error;
        QStringList warnings;
        const auto bytes = encode(store.exportProfile(), Format::Android, error, warnings);
        QVERIFY2(error.isEmpty(), qPrintable(error));
        QVERIFY(!warnings.isEmpty());
        QVERIFY(bytes.contains("sponsor-block-musicOffTopic"));
        QVERIFY(bytes.contains("black-background"));
        const auto restored = decode(bytes);
        QVERIFY2(restored.error.isEmpty(), qPrintable(restored.error));
        const auto saved = restored.profile.value("settings").toObject();
        QCOMPARE(saved.value("network/videoHeight").toInt(), 1080);
        QCOMPARE(saved.value("network/audioKbps").toInt(), -1);
        QVERIFY(saved.value("blackBackground").toBool());
        QCOMPARE(saved.value("pauseAtZero"), QJsonValue(true));
        QCOMPARE(saved.value("resumeOnRise"), QJsonValue(false));
        const auto sound = saved.value("playbackSound").toObject();
        QCOMPARE(sound.value("transition").toInt(), 3);
        QCOMPARE(sound.value("transitionSeconds").toInt(), 4);
        QVERIFY(bytes.contains("music-song-transition"));
        QVERIFY(bytes.contains("crossfade"));
        const auto policies = saved.value("sponsorBlockPolicies").toObject();
        QCOMPARE(policies.value("music_offtopic").toString(), "off");
        QCOMPARE(policies.value("sponsor").toString(), "off");
        QCOMPARE(policies.value("intro").toString(), "skip");
        const auto native = decode(encode(store.exportProfile(), Format::Native, error, warnings));
        const auto preserved =
            native.profile.value("settings").toObject().value("sponsorBlockPolicies").toObject();
        QCOMPARE(preserved.value("sponsor").toString(), "prompt");
    }

    void androidSoundPreferences() {
        QTemporaryDir dir;
        Store store(dir.path());
        store.setSetting("playbackSound", QVariantMap{{"pitch", -5}, {"subtitleScale", 1.5}});
        QString error;
        QStringList warnings;
        const auto bytes = encode(store.exportProfile(), Format::Android, error, warnings);
        QVERIFY2(error.isEmpty(), qPrintable(error));
        const auto restored = decode(bytes);
        QVERIFY2(restored.error.isEmpty(), qPrintable(restored.error));
        const auto sound = restored.profile.value("settings").toObject().value("playbackSound").toObject();
        QCOMPARE(sound.value("pitch").toInt(), -5);
        QCOMPARE(sound.value("subtitleScale").toDouble(), 1.5);
        QVERIFY(bytes.contains("music-playback-pitch"));
        QVERIFY(bytes.contains("video-playback-pitch"));
        auto android = QJsonDocument::fromJson(bytes).object();
        android.insert("settings", QJsonArray{QJsonObject{{"name", "theme-mode"}, {"value", "dark"}},
                                              QJsonObject{{"name", "video-playback-pitch"}, {"value", "2"}},
                                              QJsonObject{{"name", "music-playback-pitch"}, {"value", "5"}},
                                              QJsonObject{{"name", "subtitles-size"}, {"value", "120"}}});
        const auto conflict = decode(QJsonDocument(android).toJson());
        QVERIFY2(conflict.error.isEmpty(), qPrintable(conflict.error));
        QVERIFY(!conflict.profile.value("settings").toObject().contains("playbackSound"));
        QVERIFY(!conflict.skipped.isEmpty());
    }

    void androidLibraryOptions() {
        QTemporaryDir dir;
        Store store(dir.path());
        const QStringList video{"@café", "UCabcdefghijklmnopqrstuv"};
        const QStringList music{"@例子"};
        store.setSetting("localMusicArtwork", false);
        store.setSetting("downloadWifiOnly", true);
        store.setSetting("community-exceptions-aislist", video);
        store.setSetting("community-exceptions-aimusic", music);
        store.setSetting("community-actions", QVariantMap{{"music", "hide"}});
        QString error;
        QStringList warnings;
        for (const auto &format : {"mp3", "m4a", "opus"}) {
            store.setSetting("downloadMusicFormat", format);
            const auto bytes = encode(store.exportProfile(), Format::Android, error, warnings);
            QVERIFY2(error.isEmpty(), qPrintable(error));
            QVERIFY(bytes.contains("music-download-output-format"));
            QVERIFY(bytes.contains("device-music-artwork-loading"));
            QVERIFY(bytes.contains("downloads-wifi-only"));
            QVERIFY(!bytes.contains("community-actions"));
            QVERIFY(!bytes.contains("community-music"));
            const auto restored = decode(bytes);
            QVERIFY2(restored.error.isEmpty(), qPrintable(restored.error));
            const auto settings = restored.profile.value("settings").toObject();
            QCOMPARE(settings.value("localMusicArtwork"), QJsonValue(false));
            QCOMPARE(settings.value("downloadWifiOnly"), QJsonValue(true));
            QCOMPARE(settings.value("downloadMusicFormat").toString(), QString::fromLatin1(format));
            QCOMPARE(settings.value("community-exceptions-aislist").toArray(),
                     QJsonArray::fromStringList(video));
            QCOMPARE(settings.value("community-exceptions-aimusic").toArray(),
                     QJsonArray::fromStringList(music));
        }
        store.setSetting("downloadMusicFormat", "original");
        const auto original = encode(store.exportProfile(), Format::Android, error, warnings);
        QVERIFY2(error.isEmpty(), qPrintable(error));
        QVERIFY(!original.contains("music-download-output-format"));
        QVERIFY(!warnings.isEmpty());
        QVERIFY(!androidSetting("music-download-output-format", "original").error.isEmpty());
        QVERIFY(!androidSetting("device-music-artwork-loading", "enabled").error.isEmpty());
        QVERIFY(!androidSetting("downloads-wifi-only", "1").error.isEmpty());
    }

    void exceptionLists() {
        const QString key = "community-exceptions-aimusic";
        auto preferences = [&](const QString &value) { return androidSetting(key, value); };
        for (const auto &invalid :
             {"{}", "null", "[1]", "[\"@Unnormalized\"]", "[\"https://example.invalid\"]", "[\"@\"]"})
            QVERIFY2(!preferences(invalid).error.isEmpty(), invalid);
        QJsonArray handles;
        for (int i = 0; i < 250; ++i)
            handles.append("@channel" + QString::number(i));
        auto readHandles = [&] {
            return preferences(QString::fromUtf8(QJsonDocument(handles).toJson(QJsonDocument::Compact)));
        };
        const auto supported = readHandles();
        QVERIFY2(supported.error.isEmpty(), qPrintable(supported.error));
        QCOMPARE(supported.profile.value("settings").toObject().value(key).toArray(), handles);
        handles.append("@extra");
        QVERIFY(!readHandles().error.isEmpty());
        QVERIFY(!preferences(QString(32768, ' ') + "[]").error.isEmpty());
        const auto none = preferences("[]");
        QVERIFY2(none.error.isEmpty(), qPrintable(none.error));
        QCOMPARE(none.profile.value("settings").toObject().value(key), QJsonValue(QJsonArray{}));
    }

    void keepDownloadRestrictions() {
        QTemporaryDir dir;
        Store store(dir.path());
        store.setSetting("downloadWifiOnly", true);
        const auto backup = androidSetting("downloads-wifi-only", "false");
        QVERIFY2(backup.error.isEmpty(), qPrintable(backup.error));
        QCOMPARE(backup.profile.value("settings").toObject().value("downloadWifiOnly"), QJsonValue(false));
        QString error;
        QVERIFY2(store.importProfile(backup.profile, false, &error), qPrintable(error));
        QVERIFY(store.setting("downloadWifiOnly").toBool());
        QVERIFY2(store.importProfile(backup.profile, true, &error), qPrintable(error));
        QVERIFY(store.setting("downloadWifiOnly").toBool());
        const auto legacy = androidSetting("theme-mode", "dark");
        QVERIFY2(store.importProfile(legacy.profile, true, &error), qPrintable(error));
        QVERIFY(store.setting("downloadWifiOnly").toBool());
        store.setSetting("downloadWifiOnly", false);
        QVERIFY(!store.setting("downloadWifiOnly").toBool());
    }

    void androidNavigation() {
        QTemporaryDir dir;
        Store store(dir.path());
        store.setSetting("startupPage", "music");
        store.setSetting("sidebarOrder",
                         QStringList{"music", "subscriptions", "home", "history", "playlists", "downloads"});
        store.setSetting("hiddenSidebarItems", QStringList{"trending"});
        store.setSetting("homeSections", QStringList{"continueWatching", "topics"});
        QString error;
        QStringList warnings;
        const auto bytes = encode(store.exportProfile(), Format::Android, error, warnings);
        QVERIFY2(error.isEmpty(), qPrintable(error));
        QVERIFY(bytes.contains("phone-navigation"));
        QVERIFY(bytes.contains("home-tabs-layout"));
        const auto restored = decode(bytes);
        QVERIFY2(restored.error.isEmpty(), qPrintable(restored.error));
        const auto prefs = restored.profile.value("settings").toObject();
        QCOMPARE(prefs.value("startupPage").toString(), "music");
        QCOMPARE(prefs.value("sidebarOrder").toArray().toVariantList(),
                 store.setting("sidebarOrder").toList());
        QCOMPARE(prefs.value("hiddenSidebarItems").toArray(), QJsonArray{"trending"});
        QCOMPARE(prefs.value("homeSections").toArray().toVariantList(),
                 store.setting("homeSections").toList());
        auto source = QJsonDocument::fromJson(bytes).object();
        source.insert("settings",
                      QJsonArray{QJsonObject{{"name", "on-open"}, {"value", "2"}},
                                 QJsonObject{{"name", "app-layout"}, {"value", "home,history,playlist"}}});
        const auto legacy = decode(QJsonDocument(source).toJson());
        QVERIFY2(legacy.error.isEmpty(), qPrintable(legacy.error));
        QCOMPARE(legacy.profile.value("settings").toObject().value("startupPage").toString(), "playlists");
        source.insert(
            "settings",
            QJsonArray{QJsonObject{
                {"name", "phone-navigation"},
                {"value", R"({"version":2,"bottom":["music","home"],"top":["home"],"startup":"music"})"}}});
        QVERIFY(!decode(QJsonDocument(source).toJson()).error.isEmpty());
    }

    void legacyMusicPosition() {
        auto readOrder = [](const QString &value) {
            const auto result = androidSetting("phone-navigation", value);
            return result.profile.value("settings").toObject().value("sidebarOrder").toArray();
        };
        QCOMPARE(
            readOrder(R"({"bottom":["home","search","history"],"top":["subscription"],"startup":"home"})"),
            (QJsonArray{"home", "music", "history", "subscriptions"}));
        QCOMPARE(
            readOrder(
                R"({"version":null,"bottom":["home","history","downloads","queue","trending"],"top":["search","subscription"],"startup":"home"})"),
            (QJsonArray{"home", "history", "downloads", "trending", "music", "subscriptions"}));
    }

    void androidHomeTabs() {
        auto readTabs = [](const QJsonValue &order) {
            const QJsonObject tabs{{"version", 1}, {"continueWatching", true}, {"enabledOrder", order}};
            const auto value = QString::fromUtf8(QJsonDocument(tabs).toJson(QJsonDocument::Compact));
            return androidSetting("home-tabs-layout", value);
        };
        const auto none = readTabs(QJsonArray{});
        QVERIFY2(none.error.isEmpty(), qPrintable(none.error));
        const auto sections = none.profile.value("settings").toObject().value("homeSections").toArray();
        QCOMPARE(sections, QJsonArray{"continueWatching"});
        QVERIFY(none.skipped.isEmpty());
        QString error;
        QStringList warnings;
        const auto restored = decode(encode(none.profile, Format::Android, error, warnings));
        QVERIFY2(error.isEmpty(), qPrintable(error));
        QCOMPARE(restored.profile.value("settings").toObject().value("homeSections").toArray(), sections);
        const auto some = readTabs(QJsonArray{"forYou", "discover", "yourFeeds", "topic:abc"});
        QVERIFY2(some.error.isEmpty(), qPrintable(some.error));
        QVERIFY(!some.skipped.isEmpty());
        QVERIFY(!readTabs("abc").error.isEmpty());
        QVERIFY(!readTabs(QJsonArray{"topic:"}).error.isEmpty());
        QVERIFY(!readTabs(QJsonArray{QJsonValue(false)}).error.isEmpty());
        QVERIFY(!readTabs(QJsonArray{"topic:" + QString(513, 'a')}).error.isEmpty());
        QJsonArray tooMany;
        for (int i = 0; i < 101; ++i)
            tooMany.append("topic:" + QString::number(i));
        QVERIFY(!readTabs(tooMany).error.isEmpty());
    }

    void androidRecommendationSettings() {
        const QJsonObject settings{{"watchLearningEnabled", false},
                                   {"musicLearningEnabled", true},
                                   {"musicVariety", "newArtists"},
                                   {"watchSubscriptionInterests", QJsonArray{"Rock climbing"}},
                                   {"musicSubscriptionInterests", QJsonArray{"Jazz"}},
                                   {"musicInterests", QJsonArray{"Piano"}},
                                   {"interests", QJsonArray{"Hiking", "Birds"}}};
        auto ignored = sample(Kind::Song);
        ignored.author = "Original https://example.invalid/private";
        const auto hidden = sample(Kind::Video, "hide1234567");
        const auto blocked = sample(Kind::Channel, "UCabcdefghijklmnopqrstuv");
        const QJsonObject collections{{"ignoredMusic", QJsonArray{ignored.toJson()}},
                                      {"hidden", QJsonArray{hidden.toJson()}},
                                      {"blockedChannels", QJsonArray{blocked.toJson()}}};
        QJsonObject profile{{"version", 1},
                            {"settings", settings},
                            {"collections", collections},
                            {"progress", QJsonObject{}}};
        QString error;
        QStringList warnings;
        const auto bytes = encode(profile, Format::Android, error, warnings);
        QVERIFY2(error.isEmpty(), qPrintable(error));
        QVERIFY(bytes.contains("recommendations-music-v1"));
        QVERIFY(bytes.contains("recommendations-video-v1"));
        QVERIFY(!bytes.contains("private"));
        const auto restored = decode(bytes);
        QVERIFY2(restored.error.isEmpty(), qPrintable(restored.error));
        QCOMPARE(restored.profile.value("settings").toObject(), settings);
        const auto lists = restored.profile.value("collections").toObject();
        const auto blocks = lists.value("blockedChannels").toArray();
        QCOMPARE(blocks.size(), 1);
        QCOMPARE(blocks.first().toObject().value("id").toString(), blocked.id);
        QCOMPARE(blocks.first().toObject().value("title").toString(), blocked.title);
        QCOMPARE(lists.value("hidden").toArray().first().toObject().value("id").toString(), hidden.id);
        const auto rows = lists.value("ignoredMusic").toArray();
        QCOMPARE(rows.size(), 1);
        const auto item = MediaItem::fromJson(rows.first().toObject());
        QCOMPARE(item.id, ignored.id);
        QCOMPARE(item.title, ignored.title);
        QCOMPARE(item.author, "Original");
        auto paused = settings;
        paused.insert("recommendations", false);
        profile.insert("settings", paused);
        const auto disabled = decode(encode(profile, Format::Android, error, warnings));
        QVERIFY2(disabled.error.isEmpty(), qPrintable(disabled.error));
        const auto prefs = disabled.profile.value("settings").toObject();
        QCOMPARE(prefs.value("musicLearningEnabled"), QJsonValue(false));
        QCOMPARE(prefs.value("watchLearningEnabled"), QJsonValue(false));
        const auto values = QJsonDocument::fromJson(bytes).object().value("settings").toArray();
        for (const auto &entry : values) {
            const auto row = entry.toObject();
            const auto data = QJsonDocument::fromJson(row.value("value").toString().toUtf8()).object();
            QVERIFY(data.value("blockedIds").toArray().contains(hidden.id));
            if (row.value("name") == "recommendations-music-v1") {
                QVERIFY(data.value("blockedCreators").toArray().contains("artist:" + blocked.id));
                QVERIFY(data.value("blockedCreators").toArray().contains("uploader:" + blocked.id));
            }
        }
        auto invalid = QJsonDocument::fromJson(bytes).object();
        invalid.insert("settings", QJsonArray{QJsonObject{{"name", "recommendations-music-v1"},
                                                          {"value", R"({"version":1,"enabled":"true"})"}}});
        QVERIFY(!decode(QJsonDocument(invalid).toJson()).error.isEmpty());
    }

    void androidDismissals() {
        const QByteArray source = R"({"version":1,"format":"videre","settings":[],"subscriptions":[],
                "filters":[],"history":[],"playlists":[],"progress":[]})";
        auto backup = QJsonDocument::fromJson(source).object();
        const QJsonObject watch{{"name", "recommendations-video-v1"},
                                {"value", R"({"version":1,"enabled":true,"revision":3,
                        "state":{"suppressedVideoIds":{"abcdefghijk":1650000001000}},
                        "eventIds":[],"blockedIds":["device:local"],"blockedCreators":[]})"}};
        const QJsonObject music{{"name", "recommendations-music-v1"},
                                {"value", R"({"version":1,"enabled":false,"revision":5,
                        "state":{},"eventIds":[],"blockedIds":[],
                        "ignoredMusicSongs":[[["trackabc123","trackabc124",null,null],"Song","Artist",3]],
                        "blockedCreators":["uploader:UCabcdefghijklmnopqrstuv"],
                        "blockedMusicRecordings":{"second12345":"uploader:UCabcdefghijklmnopqrstuv"}})"}};
        backup.insert("settings", QJsonArray{watch, music});
        const auto decoded = decode(QJsonDocument(backup).toJson());
        QVERIFY2(decoded.error.isEmpty(), qPrintable(decoded.error));
        const auto hidden = decoded.profile.value("collections").toObject().value("hidden").toArray();
        QCOMPARE(hidden.size(), 2);
        QCOMPARE(hidden.first().toObject().value("id").toString(), "abcdefghijk");
        QCOMPARE(hidden.last().toObject().value("id").toString(), "second12345");
        const auto ignored = decoded.profile.value("collections").toObject().value("ignoredMusic").toArray();
        QCOMPARE(ignored.size(), 1);
        QCOMPARE(ignored.first().toObject().value("id").toString(), "trackabc123");
        QVERIFY(decoded.skipped.join(' ').contains("alternate recordings"));
    }

    void invalidFiles() {
        for (
            const auto &bytes : QList<QByteArray>{
                "", "[]", "{", R"({"format":"videre","version":2})",
                R"({"format":"videre-full-backup","version":1})",
                R"({"format":"videre","version":1,"settings":[],"subscriptions":[],"progress":[],"history":[],"playlists":[],"filters":[]})",
                QByteArray(documentLimit + 1, ' ')}) {
            const auto decoded = decode(bytes);
            QVERIFY(!decoded.error.isEmpty());
            QVERIFY(decoded.profile.isEmpty());
        }
    }

    void unsupportedSelectionsDoNotProduceEmptyBackups() {
        QTemporaryDir dir;
        Store store(dir.path());
        store.save("notes", sample(Kind::Video));
        QString error;
        QStringList skipped;
        const auto portable = encode(store.exportProfile(), Format::Android, error, skipped);
        QVERIFY(portable.isEmpty());
        QVERIFY(!error.isEmpty());
        const auto linuxData = encode(store.exportProfile(), Format::Native, error, skipped);
        QVERIFY2(!linuxData.isEmpty(), qPrintable(error));
    }

    void preserveAndroidRecords() {
        QTemporaryDir dir;
        Store store(dir.path());
        const auto input = QByteArray(R"({
          "format":"videre","version":1,
          "subscriptions":[],"settings":[],"history":[],"progress":[],
          "playlists":[
            {"playlistId":"local:Road","title":"Road","author":"","videoCount":0,"videos":[]},
            {"playlistId":"local:Road2","title":"ROAD","author":"","videoCount":0,"videos":[]}
          ],
          "filters":[{"uuid":"filter-a","type":"title","value":"example","operation":"contain",
            "filterAll":false,"hideFromFeed":true,"daysOfWeek":[1,5],
            "startTime":"09:00:00","endTime":"18:00:00","privateValue":"omit-this"}],
          "watchState":[{"videoId":"abcdefghijk","localPlayback":true,"completed":false,
            "manualWatched":true,"serverValue":"omit-this"}],
          "musicListeningEvents":[
            {"id":"71234567-0123-4123-8123-456789abcdef","trackId":"abcdefghijk",
             "playedAt":"2026-01-02T15:40:12.123Z","source":"download","elapsedMicroseconds":87654,
             "playlist":{"kind":"public","playlistId":"PLRoad", "profileId":"omit-this","displayTitle":"Road"},
             "entry":{"videoId":"abcdefghijk","title":"Title","author":"Artist","thumbnail":"omit-this",
                      "authorId":"UCabcdefghijklmnopqrstuv",
                      "musicMetadata":{"title":"Title","artist":"Artist","album":"Record","albumPlaylistId":"OLAK5uy_demo",
                        "artistCredits":[{"name":"Example","id":"UCabcdefghijklmnopqrstuv","other":"omit-this"},
                                         {"name":"Second","id":"omit-this"}],"thumbnails":["omit-this"]},
                      "downloadAccountId":"omit-this","created":"2026-01-02T15:40:12.123Z"}},
            {"id":"71234567-0123-4123-8123-456789abcdff","trackId":"abcdefghijk",
             "playedAt":"2026-01-02T15:42:12.123Z","source":"catalog","elapsedMicroseconds":1234567,
             "playlist":{"kind":"account","playlistId":"IVPprivate", "profileId":"omit-this","accountId":"omit-this"},
             "entry":{"videoId":"abcdefghijk","title":"Title, new","author":"Artist","thumbnail":"",
                      "created":"2026-01-02T15:42:12.123Z"}}]
        })");
        const auto incoming = decode(input);
        QVERIFY2(incoming.error.isEmpty(), qPrintable(incoming.error));
        QVERIFY(!QJsonDocument(incoming.profile).toJson().contains("omit-this"));
        QString error;
        QVERIFY2(store.importProfile(incoming.profile, false, &error), qPrintable(error));
        QCOMPARE(store.count("history"), 1);
        QCOMPARE(store.items("history").first().extra.value("playedMs").toInteger(-1), 1234);
        QCOMPARE(store.count("musicListeningEvents"), 2);
        QCOMPARE(store.count("playlists"), 2);
        QVERIFY(store.contains("playlists", sample(Kind::Playlist, "playlist:ROAD (2)")));
        QStringList warnings;
        const auto data = store.exportProfile();
        const auto exported = encode(data, Format::Android, error, warnings);
        QVERIFY2(error.isEmpty(), qPrintable(error));
        QVERIFY(exported.contains("local:Road2"));
        const auto json = QJsonDocument::fromJson(exported).object();
        QCOMPARE(json.value("watchState").toArray().first().toObject().value("manualWatched").toBool(), true);
        QCOMPARE(json.value("filters").toArray().first().toObject().value("uuid").toString(), "filter-a");
        const auto listening = json.value("musicListeningEvents").toArray();
        QCOMPARE(listening.size(), 2);
        const auto firstEvent = listening.first().toObject();
        const auto firstEntry = firstEvent.value("entry").toObject();
        QCOMPARE(firstEntry.value("authorId").toString(), "UCabcdefghijklmnopqrstuv");
        const auto metadata = firstEntry.value("musicMetadata").toObject();
        QCOMPARE(metadata.value("albumPlaylistId").toString(), "OLAK5uy_demo");
        const auto credits = metadata.value("artistCredits").toArray();
        QCOMPARE(credits.size(), 2);
        QCOMPARE(credits.first().toObject().value("id").toString(), "UCabcdefghijklmnopqrstuv");
        QVERIFY(!credits.last().toObject().contains("id"));
        const auto playlist = firstEvent.value("playlist").toObject();
        QCOMPARE(playlist.value("profileId").toString(), "portable");
        QCOMPARE(playlist.value("playlistId").toString(), "PLRoad");
        QCOMPARE(playlist.value("displayTitle").toString(), "Road");
        QVERIFY(!listening.last().toObject().contains("playlist"));
        const auto history = encode(data, Format::MusicHistory, error, warnings);
        QVERIFY2(error.isEmpty(), qPrintable(error));
        const auto decoded = decode(history);
        QVERIFY2(decoded.error.isEmpty(), qPrintable(decoded.error));
        QCOMPARE(decoded.format, Format::MusicHistory);
        QCOMPARE(
            decoded.profile.value("collections").toObject().value("musicListeningEvents").toArray().size(),
            2);
        const auto csv = encode(data, Format::PlayCounts, error, warnings);
        QCOMPARE(
            csv,
            QByteArray("trackId,title,artist,playCount\r\n\"abcdefghijk\",\"Title, new\",\"Artist\",2\r\n"));
        for (const auto &[before, after] :
             QList<QPair<QByteArray, QByteArray>>{{"09:00:00", "91:00:00"},
                                                  {"[1,5]", "[1,8]"},
                                                  {"\"manualWatched\":true", "\"manualWatched\":123"},
                                                  {"\"source\":\"download\"", "\"source\":\"device\""},
                                                  {"87654", "-20"}}) {
            const auto bad = decode(QByteArray(input).replace(before, after));
            QVERIFY(!bad.error.isEmpty());
            QVERIFY(bad.profile.isEmpty());
        }
    }

    void recentMusicHistory() {
        QTemporaryDir dir;
        Store store(dir.path());
        auto song = sample(Kind::Song);
        song.extra.insert("playedMs", 0);
        store.save("history", song);
        QString error;
        QStringList skipped;
        const auto data = encode(store.exportProfile(), Format::MusicHistory, error, skipped);
        QVERIFY2(error.isEmpty(), qPrintable(error));
        const auto incoming = decode(data);
        QVERIFY2(incoming.error.isEmpty(), qPrintable(incoming.error));
        const auto collection = incoming.profile.value("collections").toObject();
        QCOMPARE(collection.value("musicListeningEvents").toArray().size(), 1);
        QCOMPARE(collection.value("history").toArray().size(), 1);
        const auto latest = collection.value("history").toArray().first().toObject();
        QCOMPARE(latest.value("extra").toObject().value("playedMs").toInteger(-1), 0);
        QVERIFY(data.contains("legacy:abcdefghijk:"));
    }

    void retainedLinuxPlays() {
        QTemporaryDir dir;
        Store store(dir.path());
        auto song = sample(Kind::Song);
        song.extra.insert("playedMs", 12345);
        store.save("history", song);
        song.extra.insert("watchedAt", "2026-01-02T15:42:12.123Z");
        song.extra.insert("playedMs", 32345);
        store.save("history", song);
        const auto profile = store.exportProfile();
        const auto history = profile.value("collections").toObject().value("history").toArray();
        QCOMPARE(history.size(), 1);
        const auto plays = history.first().toObject().value("extra").toObject().value("musicPlays").toArray();
        QCOMPARE(plays.size(), 1);
        QString error;
        QStringList skipped;
        const auto music = encode(profile, Format::MusicHistory, error, skipped);
        QVERIFY2(error.isEmpty(), qPrintable(error));
        const auto root = QJsonDocument::fromJson(music).object();
        const auto events = root.value("events").toArray();
        QCOMPARE(events.size(), 2);
        QCOMPARE(events.first().toObject().value("elapsedMicroseconds").toInteger(), 32345000);
        QCOMPARE(events.last().toObject().value("elapsedMicroseconds").toInteger(), 12345000);
        QCOMPARE(events.last().toObject().value("playedAt").toString(), "2026-01-02T15:40:12.123Z");
        QCOMPARE(root.value("playCounts").toArray().first().toObject().value("playCount").toInt(), 2);
        QVERIFY(encode(profile, Format::PlayCounts, error, skipped).endsWith(",2\r\n"));
        const auto android = encode(profile, Format::Android, error, skipped);
        QVERIFY2(error.isEmpty(), qPrintable(error));
        QCOMPARE(QJsonDocument::fromJson(android).object().value("musicListeningEvents").toArray().size(), 2);
        auto imported = decode(android);
        QVERIFY2(imported.error.isEmpty(), qPrintable(imported.error));
        QVERIFY2(store.importProfile(imported.profile, true, &error), qPrintable(error));
        song.extra.insert("watchedAt", "2026-01-02T15:45:12.123Z");
        store.save("history", song);
        const auto merged = encode(store.exportProfile(), Format::MusicHistory, error, skipped);
        QVERIFY2(error.isEmpty(), qPrintable(error));
        const auto playsAfterMerge = QJsonDocument::fromJson(merged).object().value("events").toArray();
        QCOMPARE(playsAfterMerge.size(), 3);
        song.extra.insert("watchedAt", "2026-01-02T15:47:12.123Z");
        store.save("history", song);
        const auto mixedCounts = encode(store.exportProfile(), Format::PlayCounts, error, skipped);
        QVERIFY2(error.isEmpty(), qPrintable(error));
        QVERIFY(mixedCounts.endsWith(",4\r\n"));
    }

    void largePortablePlaylist() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        constexpr int size = 5000;
        Items songs;
        songs.reserve(size);
        for (int i = 0; i < size; ++i) {
            auto item = sample(Kind::Song, QString::number(i).rightJustified(11, '0'));
            item.title = QString("Track %1").arg(i);
            songs.append(item);
        }
        const auto id = QStringLiteral("playlist:Generated");
        store.replace(id, songs);
        songs.clear();
        QString error;
        QStringList skipped;
        const auto data = encode(store.exportProfile(), Format::Android, error, skipped);
        QVERIFY2(error.isEmpty(), qPrintable(error));
        QVERIFY(skipped.isEmpty());
        QCOMPARE(store.count(id), size);
        const auto loaded = decode(data);
        QVERIFY2(loaded.error.isEmpty(), qPrintable(loaded.error));
        QVERIFY(store.switchProfile(store.addProfile("Import")));
        QVERIFY2(store.importProfile(loaded.profile, false, &error), qPrintable(error));
        QCOMPARE(store.count(id), size);
        const auto restored = store.items(id);
        for (int i = 0; i < size; ++i)
            QCOMPARE(restored.at(i).title, QString("Track %1").arg(i));
    }

    void exportPermissions() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        constexpr auto owner = QFileDevice::ReadOwner | QFileDevice::WriteOwner;
        constexpr auto access = owner | QFileDevice::ReadGroup | QFileDevice::WriteGroup |
                                QFileDevice::ReadOther | QFileDevice::WriteOther;
        const QList<QFileDevice::Permissions> modes{
            owner, owner | QFileDevice::ReadGroup, QFileDevice::ReadOwner, QFileDevice::WriteOwner, {}};
        const auto current = [] { return true; };
        QImage sample(8, 8, QImage::Format_RGB32);
        sample.fill(Qt::black);
        QString error;
        for (bool image : {false, true}) {
            for (const auto mode : modes) {
                const auto path = dir.filePath(QString::number(mode.toInt()) + (image ? ".png" : ".json"));
                QVERIFY(saveDocument(path, "original", current, error));
                QVERIFY(QFile::setPermissions(path, mode));
                const bool saved = image ? savePng(path, sample, current, error)
                                         : saveDocument(path, "updated", current, error);
                const bool writable = mode.testFlag(QFileDevice::WriteOwner);
                QCOMPARE(saved, writable);
                QCOMPARE(error.isEmpty(), writable);
                QCOMPARE(QFile::permissions(path) & access, writable ? (mode & owner) : mode);
                QVERIFY(QFile::setPermissions(path, owner));
                if (!writable)
                    QCOMPARE(readDocument(path, error), "original");
                else if (image)
                    QCOMPARE(QImage(path), sample);
                else
                    QCOMPARE(readDocument(path, error), "updated");
            }
        }
        const auto path = dir.filePath("changed.json");
        QVERIFY(saveDocument(path, "before", current, error));
        int calls = 0;
        auto changed = [&] { return ++calls != 2 || QFile::setPermissions(path, QFileDevice::ReadOwner); };
        QVERIFY(!saveDocument(path, "after", changed, error));
        QCOMPARE(QFile::permissions(path) & access, QFileDevice::Permissions(QFileDevice::ReadOwner));
        QCOMPARE(readDocument(path, error), "before");
    }

    void filesAndArtwork() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto path = dir.filePath("profile.json");
        QString error;
        auto current = [] { return true; };
        QVERIFY(saveDocument(path, "existing", current, error));
        int checks = 0;
        QVERIFY(!saveDocument(path, "changed", [&checks] { return ++checks == 1; }, error));
        QCOMPARE(readDocument(path, error), "existing");
        checks = 0;
        auto changeTarget = [&] {
            if (++checks == 2) {
                QFile target(path);
                return target.open(QIODevice::WriteOnly) && target.write("other") == 5;
            }
            return true;
        };
        QVERIFY(!saveDocument(path, "staged", changeTarget, error));
        QCOMPARE(readDocument(path, error), "other");
        QVERIFY(saveDocument(path, "existing", current, error));
        QCOMPARE(QDir(dir.path()).entryList(QDir::Files | QDir::Hidden).size(), 1);
        QVERIFY(!QFile::permissions(path).testFlag(QFileDevice::ReadOther));
        QVERIFY(!saveDocument(path, QByteArray(documentLimit + 1, 'x'), current, error));
        QCOMPARE(readDocument(path, error), "existing");
        auto image = renderCard("Example text", "Title · Name", 0);
        QCOMPARE(image.size(), QSize(1080, 1080));
        QCOMPARE(image.pixelColor(0, 0), QColor("#221733"));
        QCOMPARE(renderCard("Example text", "Title · Name", 3).pixelColor(0, 0), QColor("#fff0d6"));
        QVERIFY(renderCard(QString(4200, 'A'), "Title", 0).isNull());
        const auto png = dir.filePath("card.png");
        QVERIFY(savePng(png, image, current, error));
        QCOMPARE(QImage(png), image);
        QVERIFY(!savePng(png, {}, current, error));
        QCOMPARE(QImage(png), image);
    }

    void sharingDialog() {
        QTemporaryDir dir;
        Store store(dir.path());
        App app(store);
        installTransfer(app);
        auto item = sample(Kind::Song);
        item.extra.insert("shareAsLyrics", true);
        item.extra.insert("shareText", "Original sample");
        emit app.shareRequested(item);
        QTRY_VERIFY(QApplication::activeModalWidget());
        QPointer<QWidget> dialog(QApplication::activeModalWidget());
        auto *copy = button(dialog, "Copy text");
        auto *create = button(dialog, "Create image");
        QVERIFY(copy && create);
        QVERIFY(!copy->isEnabled());
        QVERIFY(!create->isEnabled());
        for (auto *permission : dialog->findChildren<QCheckBox *>())
            if (permission->text().contains("permission"))
                permission->click();
        QVERIFY(copy->isEnabled());
        copy->click();
        QCOMPARE(QApplication::clipboard()->text(), "Original sample\n\nCafé & 雨 · Example");
        create->click();
        QVERIFY(dialog->width() <= dialog->screen()->availableGeometry().width());
        QVERIFY(dialog->height() <= dialog->screen()->availableGeometry().height());
        dialog->resize(470, 300);
        auto *panel = dialog->findChild<QScrollArea *>();
        QVERIFY(panel);
        QTRY_VERIFY(panel->verticalScrollBar()->maximum() > 0);
        QCOMPARE(dialog->height(), 300);
        auto *copyImage = button(dialog, "Copy image");
        QVERIFY(copyImage && copyImage->isEnabled());
        copyImage->click();
        QCOMPARE(QApplication::clipboard()->image().size(), QSize(1080, 1080));
        auto *save = button(dialog, "Save image…");
        QVERIFY(save);
        save->click();
        auto *chooser = dialog->findChild<QFileDialog *>();
        QVERIFY(chooser);
        chooser->reject();
        QVERIFY(dialog && dialog->isVisible());
        QVERIFY(store.switchProfile(store.addProfile("Another")));
        QTRY_VERIFY(!dialog || !dialog->isVisible());
    }

    void takeoutDialog() {
        QTemporaryDir dir;
        Store store(dir.path());
        App app(store);
        installTransfer(app);
        emit app.transferRequested();
        QTRY_VERIFY(QApplication::activeModalWidget());
        QPointer<QWidget> dialog(QApplication::activeModalWidget());
        auto *choose = button(dialog, "Import Google Takeout…");
        QVERIFY(choose);
        auto fixture = dir.filePath("Liked Music-videos.csv");
        QString error;
        QVERIFY(saveDocument(
            fixture,
            "Video ID,Song Title,Artist Name\nabcdefghijk,Track,Artist\n"
            "zyxwvutsrqp,Other,Example\n01234567890,Third,\ninvalid,Skip,\nabcdefghijk,Repeated,\n",
            [] { return true; }, error));
        auto preview = [&] {
            QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
            choose->click();
            auto *chooser = dialog->findChild<QFileDialog *>();
            QVERIFY(chooser);
            chooser->selectFile(fixture);
            static_cast<QDialog *>(chooser)->accept();
            QTRY_VERIFY(button(dialog, "Import songs"));
        };
        preview();
        auto *review = qobject_cast<QDialog *>(QApplication::activeModalWidget());
        QVERIFY(review);
        QCOMPARE(review->windowTitle(), "Review Google Takeout");
        QVERIFY(review->width() <= review->screen()->availableGeometry().width());
        QVERIFY(review->height() <= review->screen()->availableGeometry().height());
        review->resize(390, 180);
        auto *panel = review->findChild<QScrollArea *>();
        QVERIFY(panel);
        QTRY_VERIFY(panel->verticalScrollBar()->maximum() > 0);
        QCOMPARE(review->height(), 180);
        QVERIFY(button(review, "Import songs")->isVisibleTo(review));
        QVERIFY(store.collections().isEmpty());
        review->reject();
        QVERIFY(store.collections().isEmpty());
        preview();
        auto *name = dialog->findChild<QLineEdit *>();
        QVERIFY(name);
        QCOMPARE(name->text(), "Liked Music");
        name->clear();
        auto *save = button(dialog, "Import songs");
        QVERIFY(save && !save->isEnabled());
        name->setText("Imported");
        QVERIFY(save->isEnabled());
        save->click();
        QCOMPARE(store.count("playlist:Imported"), 3);
        QCOMPARE(store.items("playlists").first().title, "Imported");
        preview();
        name = dialog->findChild<QLineEdit *>();
        QVERIFY(name);
        name->setText("imported");
        button(dialog, "Import songs")->click();
        QCOMPARE(store.count("playlist:Imported"), 3);
        QCOMPARE(store.count("playlist:imported"), 0);
        QCOMPARE(store.count("playlists"), 1);
        auto hasNotice = [&](const QString &message) {
            for (auto *label : dialog->findChildren<QLabel *>())
                if (label->text().contains(message))
                    return true;
            return false;
        };
        QVERIFY(hasNotice("Songs added · 0. Already saved · 3."));
        const auto library = dir.filePath("music-library-songs.csv");
        QVERIFY(QFile::copy(fixture, library));
        fixture = library;
        preview();
        QComboBox *destination = nullptr;
        for (auto *combo : dialog->findChildren<QComboBox *>())
            if (combo->accessibleName() == "Import into")
                destination = combo;
        QVERIFY(destination);
        QCOMPARE(destination->currentText(), "Local playlist");
        QVERIFY(hasNotice("haven’t liked"));
        destination->setCurrentIndex(destination->findText("Favorites"));
        button(dialog, "Import songs")->click();
        QCOMPARE(store.count("favorites"), 3);
        QCOMPARE(store.count("playlists"), 1);
        QVERIFY(hasNotice("Songs added · 3. Already saved · 0."));
        fixture = dir.filePath("Liked Videos.csv");
        QVERIFY(QFile::copy(library, fixture));
        preview();
        QVERIFY(hasNotice("non-music"));
        const auto profile = store.profileId();
        QVERIFY(store.switchProfile(store.addProfile("Other")));
        QTRY_VERIFY(!dialog);
        QVERIFY(store.collections().isEmpty());
        QVERIFY(store.switchProfile(profile));
        QCOMPARE(store.count("playlists"), 1);
        QCOMPARE(store.count("favorites"), 3);
    }

    void transferDialog() {
        QTemporaryDir dir;
        Store store(dir.path());
        App app(store);
        installTransfer(app);
        emit app.transferRequested();
        QTRY_VERIFY(QApplication::activeModalWidget());
        QPointer<QWidget> dialog(QApplication::activeModalWidget());
        auto *choose = button(dialog, "Choose JSON file…");
        QVERIFY(choose);
        QVERIFY(dialog->width() <= dialog->screen()->availableGeometry().width());
        QVERIFY(dialog->height() <= dialog->screen()->availableGeometry().height());
        dialog->resize(470, 300);
        auto *panel = dialog->findChild<QScrollArea *>();
        QVERIFY(panel);
        QTRY_VERIFY(panel->verticalScrollBar()->maximum() > 0);
        QCOMPARE(dialog->height(), 300);
        choose->click();
        auto *chooser = dialog->findChild<QFileDialog *>();
        QVERIFY(chooser);
        chooser->reject();
        QVERIFY(store.collections().isEmpty());
        QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
        const auto fixture = dir.filePath("newpipe.json");
        QString error;
        QVERIFY(saveDocument(
            fixture,
            R"({"subscriptions":[{"name":"Demo","url":"https://youtube.com/channel/UCabcdefghijklmnopqrstuv","service_id":0}]})",
            [] { return true; }, error));
        choose->click();
        chooser = dialog->findChild<QFileDialog *>();
        QVERIFY(chooser);
        chooser->selectFile(fixture);
        static_cast<QDialog *>(chooser)->accept();
        QTRY_VERIFY(dialog->findChild<QMessageBox *>());
        auto *review = dialog->findChild<QMessageBox *>();
        QVERIFY(!button(review, "Replace…"));
        auto *merge = button(review, "Merge");
        QVERIFY(merge);
        QVERIFY(store.collections().isEmpty());
        merge->click();
        QCOMPARE(store.items("subscriptions").size(), 1);
        QCOMPARE(store.items("subscriptions").first().title, "Demo");
        auto visibleMessage = [&](const QString &message) {
            for (auto *label : panel->widget()->findChildren<QLabel *>())
                if (label->text().contains(message))
                    return !label->visibleRegion().isEmpty();
            return false;
        };
        QTRY_VERIFY(visibleMessage("Library data merged."));
        QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
        auto *backup = button(dialog, "Export JSON…");
        QVERIFY(backup);
        backup->click();
        chooser = dialog->findChild<QFileDialog *>();
        QVERIFY(chooser);
        const auto destination = dir.filePath("linux.json");
        chooser->selectFile(destination);
        static_cast<QDialog *>(chooser)->accept();
        QTRY_VERIFY(QFile::exists(destination));
        QTRY_VERIFY(visibleMessage("Backup saved."));
        const auto saved = decode(readDocument(destination, error));
        QCOMPARE(saved.format, Format::Native);
        QCOMPARE(saved.count, 1);
        auto song = sample(Kind::Song);
        const QJsonArray previous{QJsonObject{{"timeMs", 1715000000000LL},
                                              {"durationMs", song.durationMs},
                                              {"playedMs", 10000},
                                              {"isListed", false}},
                                  QJsonObject{{"timeMs", 1716000000000LL},
                                              {"durationMs", song.durationMs},
                                              {"playedMs", 13000},
                                              {"authenticated", true}}};
        song.extra.insert("musicPlays", previous);
        song.extra.insert("playedMs", 8000);
        store.save("history", song);
        song.extra.insert("watchedAt", "2026-01-02T15:42:12.123Z");
        store.save("history", song);
        auto privateSong = sample(Kind::Song, "private1234");
        privateSong.extra.insert("authenticated", true);
        store.save("history", privateSong);
        auto privateChannel = sample(Kind::Channel, "UCabcdefghijklmnopqrstu0");
        privateChannel.extra.insert("isListed", false);
        store.save("subscriptions", privateChannel);
        MediaItem event;
        event.kind = Kind::Song;
        event.id = "71234567-0123-4123-8123-456789abcdff";
        event.extra.insert("authenticated", true);
        event.extra.insert("text", R"({"id":"71234567-0123-4123-8123-456789abcdff","trackId":"private1235",
            "playedAt":"2026-01-03T15:42:12.123Z","source":"catalog","elapsedMicroseconds":1234567,
            "entry":{"videoId":"private1235","title":"Hidden","author":"Artist","thumbnail":"",
                     "created":"2026-01-03T15:42:12.123Z"}})");
        store.save("musicListeningEvents", event);
        auto *format = dialog->findChild<QComboBox *>();
        QVERIFY(format);
        for (auto type : {Format::NewPipe, Format::MusicHistory, Format::PlayCounts}) {
            QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
            format->setCurrentIndex(format->findData(static_cast<int>(type)));
            const auto file = dir.filePath(type == Format::NewPipe        ? "subscriptions.json"
                                           : type == Format::MusicHistory ? "plays.json"
                                                                          : "counts.csv");
            backup->click();
            chooser = dialog->findChild<QFileDialog *>();
            QVERIFY(chooser);
            chooser->selectFile(file);
            static_cast<QDialog *>(chooser)->accept();
            QTRY_VERIFY(QFile::exists(file));
            const auto bytes = readDocument(file, error);
            QVERIFY2(error.isEmpty(), qPrintable(error));
            QVERIFY(!bytes.contains("UCabcdefghijklmnopqrstu0"));
            QVERIFY(!bytes.contains("private1234"));
            QVERIFY(!bytes.contains("private1235"));
            if (type == Format::PlayCounts) {
                QVERIFY(bytes.startsWith("trackId,title,artist,playCount"));
                QVERIFY(bytes.endsWith(",2\r\n"));
            } else {
                QCOMPARE(decode(bytes).format, type);
                if (type == Format::MusicHistory)
                    QCOMPARE(QJsonDocument::fromJson(bytes).object().value("events").toArray().size(), 2);
            }
            QCOMPARE(bytes.contains("UCabcdefghijklmnopqrstuv"), type == Format::NewPipe);
            QCOMPARE(bytes.contains("Café"), type != Format::NewPipe);
        }
        QVERIFY(store.switchProfile(store.addProfile("Another")));
        QCOMPARE(store.count("subscriptions"), 0);
        QTRY_VERIFY(!dialog || !dialog->isVisible());
    }
};

QTEST_MAIN(TransferTest)
#include "transfer_test.moc"
