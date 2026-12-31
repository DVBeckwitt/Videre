#include "core/modules.h"
#include "extras/transfer/files.h"
#include "extras/transfer/profiles_p.h"

#include <QApplication>
#include <QCheckBox>
#include <QDialog>
#include <QFileDialog>
#include <QJsonDocument>
#include <QLabel>
#include <QLineEdit>
#include <QPointer>
#include <QPushButton>
#include <QScreen>
#include <QSettings>
#include <QTemporaryDir>
#include <QTest>
#include <QUuid>

using namespace videre;
using namespace videre::transfer;

namespace {
const auto password = QStringLiteral("Synthetic Küste café 🌍. Pair 987");

QJsonObject row(const QString &key, const QJsonObject &value) {
    return {{"key", key}, {"value", value}};
}

QJsonObject setting(const QString &key, const QString &value) {
    return row(key, {{"name", key}, {"value", value}});
}

QJsonObject androidPayload() {
    const QJsonArray settings{
        setting("theme-mode", "dark"),
        setting("theme-palette", "classicPurple"),
        setting("music-history-recording-paused", "true"),
        setting("music-starter-artists-v1", R"(["Solo",{"id":"UCabcdefghijklmnopqrstuv","name":"Duo",
        "thumbnails":[{"url":"https://example.invalid/omit-this"}]}])"),
        setting("music-recording-ratings-v1", R"({"version":1,"ratings":{"abcdefghijk":4}})"),
        setting("local-playlists", R"([{"playlistId":"local:Road","title":"Road","videos":[]}])"),
        setting("saved-playlists-v1", R"({"version":1,"entries":[{"title":"Public list",
                              "reference":{"kind":"public","playlistId":"PLtest","profileId":"other"}},
                              {"title":"omit-this","reference":{"kind":"account","playlistId":"IVPprivate",
                              "profileId":"other","accountId":"omit-this"}}]})"),
        setting("unrelated-setting", "omit-this")};
    const QJsonArray searches{row("Earlier", {{"search", "Earlier"}, {"time", 1}}),
                              row("Later", {{"search", "Later"}, {"time", 2}})};
    const QJsonObject group{{"name", "Public channels"},
                            {"channelIds", QJsonArray{"UCabcdefghijklmnopqrstuv", "demo_2"}}};
    const QJsonObject stores{
        {"settings", settings},
        {"subscriptionGroups", QJsonArray{row("my_group-2", group), row("ungrouped", group)}},
        {"searchHistory", searches},
        {"serviers", QJsonArray{row("fixture", {{"unrelated", "omit-this"}})}},
        {"watchState",
         QJsonArray{row(
             "abcdefghijk",
             {{"manualWatched", true}, {"localPlayback", false}, {"completed", false}, {"revision", 2}})}}};
    const QJsonObject profile{{"id", "other"}, {"name", "Second profile"}, {"stores", stores}};
    return {{"activeProfileId", "other"},
            {"profiles", QJsonArray{profile}},
            {"gatewaySessions", QJsonArray{QJsonObject{{"unrelated", "omit-this"}}}}};
}

QPushButton *button(QWidget *parent, const QString &name) {
    for (auto *candidate : parent->findChildren<QPushButton *>())
        if (candidate->text() == name)
            return candidate;
    return nullptr;
}

MediaItem song() {
    MediaItem item;
    item.kind = Kind::Song;
    item.id = "abcdefghijk";
    item.title = "First song";
    item.author = "Artist";
    item.durationMs = 200000;
    item.extra = {{"watchedAt", "2026-01-01T00:00:00.000Z"}, {"playedMs", 12345}};
    return item;
}
}

class ProfilesTest final : public QObject {
    Q_OBJECT
    QTemporaryDir settingsDir;
private slots:
    void initTestCase() {
        QVERIFY(settingsDir.isValid());
        QSettings::setPath(QSettings::NativeFormat, QSettings::UserScope, settingsDir.path());
    }

    void roundTrip() {
        QTemporaryDir db;
        Store store(db.path());
        const auto active = store.profileId();
        const auto second = store.addProfile("Second");
        store.setSetting("theme", "dark");
        store.setSetting("palette", "purple");
        store.setSetting("musicHistoryRecordingPaused", true);
        store.setSetting("network/proxyHost", "omit-this");
        store.setSetting("localLyrics:device:fixture", "omit-this");
        store.setSetting("watch/optionalServices", QVariantMap{{"server", "omit-this"}});
        store.save("favorites", song());
        const auto original = store.items("favorites").first().toJson();
        store.save("history", song());
        store.save("playlist:Road", song());
        store.setProgress(song(), 3500);
        QVERIFY(store.switchProfile(second));
        store.setSetting("theme", "light");
        store.setSetting("language", "pt_BR");
        const auto records = store.exportProfiles();
        QCOMPARE(store.profileId(), second);
        const auto backup = saveProfiles(records, second, password);
        QVERIFY2(backup.error.isEmpty(), qPrintable(backup.error));
        QVERIFY(!backup.bytes.contains("Second"));
        QVERIFY(!backup.bytes.contains("First song"));
        const auto payload = unsealProfiles(backup.bytes, password);
        const auto text = QJsonDocument(payload).toJson();
        QVERIFY(!text.contains("omit-this"));
        QVERIFY(!text.contains("gatewaySessions"));
        QVERIFY(!text.contains("watch/optionalServices"));
        QVERIFY(!text.contains("localLyrics:"));
        QVERIFY(!text.contains("network/proxy"));
        QVERIFY(!text.contains("serviers"));
        QVERIFY(text.contains("music-history-recording-paused"));
        QVERIFY(text.contains("local-playlists"));
        QCOMPARE(payload.value("activeProfileId").toString(), second);
        const auto restored = openProfiles(backup.bytes, password);
        QVERIFY2(restored.error.isEmpty(), qPrintable(restored.error));
        QCOMPARE(restored.profiles.size(), 2);
        QCOMPARE(restored.accounts, 0);
        QCOMPARE(restored.sessions, 0);
        QString error;
        QVERIFY2(store.restoreProfiles(restored.profiles, &error), qPrintable(error));
        QCOMPARE(store.profileId(), second);
        auto profiles = store.profiles();
        QCOMPARE(profiles.size(), 4);
        profiles.remove(active);
        profiles.remove(second);
        QVERIFY(store.switchProfile(profiles.key("Default")));
        QCOMPARE(store.count("playlist:Road"), 1);
        QCOMPARE(store.items("favorites").first().toJson(), original);
        QCOMPARE(store.progress(song()), 3500);
        QCOMPARE(store.setting("theme").toString(), "dark");
        QVERIFY(store.setting("musicHistoryRecordingPaused").toBool());
        QVERIFY(store.switchProfile(profiles.key("Second")));
        QCOMPARE(store.setting("language").toString(), "pt_BR");
        QCOMPARE(store.count("favorites"), 0);
    }

    void readAndroid() {
        const auto archive = openProfiles(sealProfiles(androidPayload(), password), password);
        QVERIFY2(archive.error.isEmpty(), qPrintable(archive.error));
        QCOMPARE(archive.accounts, 1);
        QCOMPARE(archive.sessions, 1);
        QCOMPARE(archive.profiles.size(), 1);
        const auto clean = QJsonDocument(archive.profiles).toJson();
        QVERIFY(!clean.contains("omit-this"));
        QVERIFY(!clean.contains("IVPprivate"));
        QVERIFY(!clean.contains("serviers"));
        QTemporaryDir db;
        Store store(db.path());
        QString error;
        QVERIFY2(store.restoreProfiles(archive.profiles, &error), qPrintable(error));
        QVERIFY(store.switchProfile(store.profiles().key("Second profile")));
        QCOMPARE(store.count("playlists"), 2);
        QCOMPARE(store.count("watchState"), 1);
        const auto artists = store.setting("music-starter-artists-v1").toList();
        QCOMPARE(artists.size(), 2);
        QCOMPARE(artists.first().toString(), "Solo");
        QCOMPARE(artists.last().toMap().value("id").toString(), "UCabcdefghijklmnopqrstuv");
        const auto groups = store.items("subscriptionGroups");
        QCOMPARE(groups.size(), 2);
        QCOMPARE(groups.first().id, "my_group-2");
        QCOMPARE(groups.first().kind, Kind::Playlist);
        QCOMPARE(groups.first().extra.value("channelIds").toArray().last().toString(), "demo_2");
        QVERIFY(!QUuid(groups.last().id).isNull());
        const auto output = saveProfiles(store.exportProfiles(), store.profileId(), password);
        QVERIFY2(output.error.isEmpty(), qPrintable(output.error));
        const auto saved = unsealProfiles(output.bytes, password);
        QVERIFY(QJsonDocument(saved).toJson().contains("music-starter-artists-v1"));
        QVERIFY(!QJsonDocument(saved).toJson().contains("omit-this"));
        QJsonArray exported;
        for (const auto &profile : saved.value("profiles").toArray())
            if (profile.toObject().value("id") == store.profileId())
                exported =
                    profile.toObject().value("stores").toObject().value("subscriptionGroups").toArray();
        QCOMPARE(exported.size(), 2);
        QCOMPARE(exported.first().toObject().value("key").toString(), "my_group-2");
        QCOMPARE(exported.first().toObject().value("value").toObject().value("name").toString(),
                 "Public channels");
        QCOMPARE(store.items("searchHistory").first().title, "Later");
        QCOMPARE(store.setting("palette").toString(), "purple");
        QCOMPARE(
            store.setting("music-recording-ratings-v1").toMap()["ratings"].toMap()["abcdefghijk"].toInt(), 4);
        QVERIFY(store.setting("musicHistoryRecordingPaused").toBool());
        QVERIFY(store.instances().isEmpty());
    }

    void invalidArchives() {
        const auto valid = sealProfiles(androidPayload(), password);
        const auto failed = openProfiles(valid, "incorrect password");
        QVERIFY(!failed.error.isEmpty());
        QVERIFY(failed.profiles.isEmpty());
        for (const auto &field : {"format", "version", "tag", "nonce", "salt", "ciphertext"}) {
            auto root = QJsonDocument::fromJson(valid).object();
            root.insert(field, "unsupported");
            const auto invalid = openProfiles(QJsonDocument(root).toJson(), password);
            QVERIFY2(!invalid.error.isEmpty(), field);
            QVERIFY(invalid.profiles.isEmpty());
        }
        auto payload = androidPayload();
        const auto first = payload.value("profiles").toArray().first().toObject();
        payload.insert("profiles", QJsonArray{first, first});
        QVERIFY(!openProfiles(sealProfiles(payload, password), password).error.isEmpty());
        payload = androidPayload();
        payload.insert("activeProfileId", "missing");
        QVERIFY(!openProfiles(sealProfiles(payload, password), password).error.isEmpty());
        QTemporaryDir db;
        Store store(db.path());
        const auto id = store.profileId();
        QVERIFY(!saveProfiles(store.exportProfiles(), id, "too short").error.isEmpty());
        QVERIFY(!saveProfiles(store.exportProfiles(), id, QString(257, 'x')).error.isEmpty());
        QVERIFY(!openProfiles(QByteArray(documentLimit + 1, ' '), password).error.isEmpty());
    }

    void allOrNothing() {
        QTemporaryDir db;
        Store store(db.path());
        const auto original = store.profiles();
        auto rows = store.exportProfiles();
        auto invalid = rows.first().toObject();
        invalid.insert("id", "another");
        auto profile = invalid.value("profile").toObject();
        profile.insert("settings", QJsonObject{{"unsupported", "omit-this"}});
        invalid.insert("profile", profile);
        rows.append(invalid);
        QString error;
        QVERIFY(!store.restoreProfiles(rows, &error));
        QVERIFY(!error.isEmpty());
        QCOMPARE(store.profiles(), original);
    }

    void backupDialog() {
        QTemporaryDir db;
        Store store(db.path());
        App app(store);
        installTransfer(app);
        emit app.transferRequested();
        QTRY_VERIFY(QApplication::activeModalWidget());
        QPointer<QWidget> dialog(QApplication::activeModalWidget());
        auto *create = button(dialog, "Back up all profiles…");
        auto *restore = button(dialog, "Restore encrypted profiles…");
        QVERIFY(create && restore);
        auto select = [&](QPushButton *action, const QString &path) {
            QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
            action->click();
            auto *file = dialog->findChild<QFileDialog *>();
            QVERIFY(file);
            file->selectFile(path);
            static_cast<QDialog *>(file)->accept();
            QTRY_VERIFY(QApplication::activeModalWidget() != dialog && QApplication::activeModalWidget() &&
                        !qobject_cast<QFileDialog *>(QApplication::activeModalWidget()));
        };
        const auto active = store.profileId();
        store.save("favorites", song());
        const auto path = db.filePath("profiles.json");
        select(create, path);
        QPointer<QWidget> window(QApplication::activeModalWidget());
        QCOMPARE(window->windowTitle(), "Back up all profiles");
        QVERIFY(window->width() <= window->screen()->availableGeometry().width());
        QVERIFY(window->height() <= window->screen()->availableGeometry().height());
        auto fields = window->findChildren<QLineEdit *>();
        QCOMPARE(fields.size(), 2);
        QCOMPARE(fields.first()->echoMode(), QLineEdit::Password);
        QCOMPARE(fields.last()->echoMode(), QLineEdit::Password);
        auto *save = button(window, "Back up profiles");
        QVERIFY(save && !save->isEnabled());
        fields.first()->setText(password);
        QTest::keyClick(fields.first(), Qt::Key_Return);
        QVERIFY(window && window->isVisible());
        QCOMPARE(window->focusWidget(), fields.last());
        fields.last()->setText("not matching");
        QVERIFY(!save->isEnabled());
        fields.last()->setText(password);
        QVERIFY(save->isEnabled());
        QTest::keyClick(fields.last(), Qt::Key_Return);
        QVERIFY(fields.first()->text().isEmpty() && fields.last()->text().isEmpty());
        QTRY_VERIFY(QFile::exists(path));
        QVERIFY(!(QFileInfo(path).permissions() & (QFile::ReadOther | QFile::ReadGroup)));
        window->close();
        QTRY_VERIFY(!window);
        select(restore, path);
        window = QApplication::activeModalWidget();
        QCOMPARE(window->windowTitle(), "Restore encrypted profiles");
        auto *field = window->findChild<QLineEdit *>();
        auto *review = button(window, "Review profiles");
        QVERIFY(field && review);
        field->setText("incorrect password");
        QTest::keyClick(field, Qt::Key_Return);
        QVERIFY(window && window->isVisible());
        QTRY_VERIFY(field->isVisible());
        QCOMPARE(store.profiles().size(), 1);
        field->setText(password);
        review->click();
        QTRY_VERIFY(button(window, "Restore profiles"));
        QCOMPARE(store.profiles().size(), 1);
        window->close();
        QTRY_VERIFY(!window);
        QCOMPARE(store.profiles().size(), 1);

        QString error;
        const auto android = db.filePath("android.json");
        QVERIFY(saveDocument(android, sealProfiles(androidPayload(), password), [] { return true; }, error));
        select(restore, android);
        window = QApplication::activeModalWidget();
        field = window->findChild<QLineEdit *>();
        QVERIFY(field);
        field->setText(password);
        button(window, "Review profiles")->click();
        QTRY_VERIFY(button(window, "Restore profiles"));
        auto *confirm = button(window, "Restore profiles");
        auto *skip = window->findChild<QCheckBox *>();
        QVERIFY(skip && skip->isVisible());
        QVERIFY(!skip->isChecked());
        QVERIFY(!confirm->isEnabled());
        bool disclosed = false;
        for (auto *label : window->findChildren<QLabel *>()) {
            QVERIFY(!label->text().contains("omit-this"));
            disclosed |= label->text().contains("Accounts excluded · 1. Login sessions excluded · 1.");
        }
        QVERIFY(disclosed);
        confirm->click();
        QCOMPARE(store.profiles().size(), 1);
        skip->setChecked(true);
        QVERIFY(confirm->isEnabled());
        confirm->click();
        QCOMPARE(store.profiles().size(), 2);
        QCOMPARE(store.profileId(), active);
        QCOMPARE(store.count("favorites"), 1);
        window->close();
        QTRY_VERIFY(!window);

        select(restore, path);
        window = QApplication::activeModalWidget();
        field = window->findChild<QLineEdit *>();
        QVERIFY(field);
        field->setText(password);
        button(window, "Review profiles")->click();
        QVERIFY(store.switchProfile(store.profiles().key("Second profile")));
        QTRY_VERIFY(!window && !dialog);
        QCOMPARE(store.profiles().size(), 2);
        QVERIFY(store.instances().isEmpty());
        QCOMPARE(store.count("favorites"), 0);
    }
};

QTEST_MAIN(ProfilesTest)
#include "profiles_test.moc"
