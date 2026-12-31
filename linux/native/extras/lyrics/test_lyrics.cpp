#include "dialog.h"
#include "lrclib.h"
#include "transcript.h"

#include "core/modules.h"
#include "core/sources.h"
#include "library/CompactLyrics.h"
#include "library/LyricsDialog.h"
#include <QApplication>
#include <QCheckBox>
#include <QClipboard>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFileDialog>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QPlainTextEdit>
#include <QPointer>
#include <QPushButton>
#include <QScreen>
#include <QSignalSpy>
#include <QSpinBox>
#include <QTemporaryDir>
#include <QTest>
#include <cstring>

using namespace videre;
using namespace videre::lyrics;

namespace {

class FixtureReply final : public QNetworkReply {
public:
    explicit FixtureReply(QObject *parent) : QNetworkReply(parent) {
        open(QIODevice::ReadOnly | QIODevice::Unbuffered);
    }

    void abort() override {
        aborted = true;
        setFinished(true);
        emit finished();
    }

    void send(const QByteArray &body, int code = 200, QByteArray mime = "application/json; charset=utf-8") {
        setAttribute(QNetworkRequest::HttpStatusCodeAttribute, code);
        setRawHeader("Content-Type", mime);
        setRawHeader("Retry-After", "10");
        bytes = body;
        emit readyRead();
        if (!aborted) {
            setFinished(true);
            emit finished();
        }
    }

    qint64 bytesAvailable() const override { return bytes.size() + QNetworkReply::bytesAvailable(); }
    bool aborted = false;

private:
    QByteArray bytes;
    qint64 readData(char *data, qint64 length) override {
        const auto count = std::min<qint64>(bytes.size(), length);
        if (!count)
            return -1;
        std::memcpy(data, bytes.constData(), count);
        bytes.remove(0, count);
        return count;
    }
};

class Fixtures final : public QNetworkAccessManager {
public:
    QList<QNetworkRequest> requests;
    FixtureReply *reply = nullptr;
    Operation operation = UnknownOperation;

protected:
    QNetworkReply *createRequest(Operation op, const QNetworkRequest &request, QIODevice *) override {
        operation = op;
        requests.append(request);
        reply = new FixtureReply(this);
        return reply;
    }
};

QByteArray results() {
    return R"([
        {"id":1,"duration":40,"trackName":"Other","artistName":"Fixture","instrumental":false,"plainLyrics":"Unmatched test text",
         "syncedLyrics":"[00:01.00]Ignore this timing"},
        {"id":2,"duration":20.2,"trackName":"Sample","artistName":"Fixture","albumName":"Data","instrumental":false,
         "plainLyrics":"Generated A\nGenerated B","syncedLyrics":"[00:01.00]Generated A\n[00:03.25]Generated B"},
        {"id":2,"duration":20.2,"trackName":"Duplicate","artistName":"Fixture","instrumental":false,"plainLyrics":"Skip"},
        {"id":3,"duration":20.2,"trackName":"Instrumental","artistName":"Other","instrumental":true},
        {"id":4,"duration":39,"name":"Last","artistName":"Other","instrumental":false,"syncedLyrics":"[00:01]Only text"},
        {"id":5,"duration":-40,"trackName":"Invalid","artistName":"Other","instrumental":false,"plainLyrics":"Skip"},
        {"id":6,"duration":20,"trackName":"Missing artist","instrumental":false,"plainLyrics":"Skip"},
        {"id":7,"duration":20,"trackName":"Invalid flag","artistName":"Other","instrumental":1,"plainLyrics":"Skip"}
    ])";
}

MediaItem local() {
    MediaItem item;
    item.id = "device:private-fixture";
    item.kind = Kind::LocalAudio;
    item.url = QUrl::fromLocalFile("/private/folder/test.wav");
    item.extra = {{"libraryPath", true}, {"revision", "private"}};
    item.title = "Private title";
    item.author = "Private artist";
    item.album = "Private album";
    item.durationMs = 20000;
    return item;
}

QDialog *dialog(const QString &name) {
    for (auto *widget : QApplication::topLevelWidgets())
        if (widget->isVisible() && widget->objectName() == name)
            return qobject_cast<QDialog *>(widget);
    return nullptr;
}

QJsonArray generatedLines() {
    return {QJsonObject{{"startMs", 1250}, {"endMs", 3500}, {"text", " Test & <fixture> "}},
            QJsonObject{{"startMs", 3500}, {"endMs", 4500}, {"text", "Test & <fixture>"}},
            QJsonObject{{"startMs", 4500}, {"endMs", 5000}, {"text", "Final   test"}}};
}

}

class LyricsTest final : public QObject {
    Q_OBJECT
    QTemporaryDir preferences;
private slots:
    void initTestCase() {
        QVERIFY(preferences.isValid());
        qputenv("XDG_CONFIG_HOME", preferences.path().toUtf8());
        qputenv("XDG_CACHE_HOME", preferences.path().toUtf8());
        QApplication::setAttribute(Qt::AA_DontUseNativeDialogs);
    }

    void preventConcurrentOverwrite() {
        QTemporaryDir data;
        Store store(data.path());
        App app(store);
        Fixtures network;
        const auto item = local();
        const auto key = "localLyrics:" + item.id;
        QPointer<QDialog> ui = openLyrics(app, item, &network);
        const auto bounds = ui->screen()->availableGeometry();
        QVERIFY(ui->height() <= bounds.height());
        QVERIFY(ui->width() <= bounds.width());
        ui->findChild<QLineEdit *>("lyricsTitle")->setText("Sample");
        ui->findChild<QCheckBox *>("lyricsConsent")->click();
        auto *query = ui->findChild<QPushButton *>("lyricsSearch");
        query->click();
        network.reply->send(results());
        store.setSetting(key, "A new local draft");
        ui->findChild<QPushButton *>("saveLyrics")->click();
        QCOMPARE(store.setting(key).toString(), "A new local draft");
        QVERIFY(ui->findChild<QLabel *>("lyricsStatus")->text().contains("another window"));
        query->click();
        network.reply->send("{}", 500);
        QCOMPARE(store.setting(key).toString(), "A new local draft");
        query->click();
        ui->findChild<QCheckBox *>("lyricsConsent")->click();
        QVERIFY(network.reply->aborted);
        QVERIFY(!query->isEnabled());
        ui->close();
        QTRY_VERIFY(ui.isNull());
    }

    void searchConsentPrivacyAndCancellation() {
        QTemporaryDir data;
        QVERIFY(data.isValid());
        Store store(data.path());
        Fixtures network;
        Lookup lookup(store, network, nullptr);
        const Recording track{"A+B & C", "Test", "Album", 20000};
        QSignalSpy complete(&lookup, &Lookup::completed);
        lookup.search(track);
        QVERIFY(network.requests.isEmpty());
        store.setSetting("network/proxyEnabled", true);
        store.setSetting("network/proxyHost", "invalid proxy");
        lookup.consent(true);
        lookup.search(track);
        QVERIFY(network.requests.isEmpty());
        store.setSetting("network/proxyHost", "127.0.0.1");
        lookup.search(track);
        QVERIFY(network.requests.isEmpty());
        lookup.consent(true);
        lookup.search(track);
        QCOMPARE(network.requests.size(), 1);
        QCOMPARE(network.operation, QNetworkAccessManager::GetOperation);
        const auto request = network.requests.first();
        QCOMPARE(
            request.url().toEncoded(),
            "https://lrclib.net/api/search?track_name=A%2BB%20%26%20C&artist_name=Test&album_name=Album");
        QCOMPARE(request.attribute(QNetworkRequest::RedirectPolicyAttribute).toInt(),
                 int(QNetworkRequest::ManualRedirectPolicy));
        for (const auto attribute :
             {QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::CookieSaveControlAttribute,
              QNetworkRequest::AuthenticationReuseAttribute})
            QCOMPARE(request.attribute(attribute).toInt(), int(QNetworkRequest::Manual));
        QVERIFY(!request.hasRawHeader("Referer"));
        QVERIFY(!request.hasRawHeader("Cookie"));
        QVERIFY(!request.hasRawHeader("Authorization"));
        QCOMPARE(network.proxy().type(), QNetworkProxy::Socks5Proxy);
        QCOMPARE(network.proxy().port(), 9050);
        lookup.search(track);
        QCOMPARE(network.requests.size(), 1);
        lookup.consent(false);
        QVERIFY(network.reply->aborted);
        QVERIFY(!lookup.busy());
        lookup.consent(true);
        lookup.search(track);
        store.setSetting("incognito", true);
        QVERIFY(network.reply->aborted);
        lookup.consent(true);
        lookup.search(track);
        QCOMPARE(network.requests.size(), 2);
        store.setSetting("incognito", false);
        lookup.consent(true);
        lookup.search(track);
        store.setSetting("network/proxyPort", 1080);
        QVERIFY(network.reply->aborted);
        lookup.consent(true);
        lookup.search(track);
        QCOMPARE(network.proxy().port(), 1080);
        const auto profile = store.addProfile("Another");
        QVERIFY(store.switchProfile(profile));
        QVERIFY(network.reply->aborted);
        QVERIFY(complete.isEmpty());
        lookup.search(track);
        QCOMPARE(network.requests.size(), 4);
    }

    void responsesAndSyncConfidence() {
        QTemporaryDir data;
        Store store(data.path());
        Fixtures network;
        Lookup lookup(store, network, nullptr);
        const Recording track{"Sample", "Fixture", "Data", 20000};
        QList<Match> matches;
        QString problem;
        connect(&lookup, &Lookup::completed, this, [&](const QList<Match> &found, const QString &error) {
            matches = found;
            problem = error;
        });
        lookup.consent(true);
        lookup.search(track);
        network.reply->send(results());
        QVERIFY(problem.isEmpty());
        QCOMPARE(matches.size(), 4);
        QCOMPARE(matches.first().recording.title, "Sample");
        QVERIFY(matches.first().synced);
        QCOMPARE(matches.first().text, "[00:01.00]Generated A\n[00:03.25]Generated B");
        QVERIFY(!matches.at(1).synced);
        QCOMPARE(matches.at(1).text, "Unmatched test text");
        QVERIFY(matches.at(2).instrumental);
        QCOMPARE(matches.last().text, "Only text");
        auto unknown = track;
        unknown.durationMs = 0;
        lookup.search(unknown);
        network.reply->send(results());
        QCOMPARE(matches.first().text, "Generated A\nGenerated B");
        QVERIFY(!matches.first().synced);
        lookup.search(track);
        network.reply->send(results(), 302);
        QVERIFY(!problem.isEmpty() && matches.isEmpty());
        lookup.search(track);
        network.reply->send(results(), 200, "text/html");
        QVERIFY(!problem.isEmpty() && matches.isEmpty());
        lookup.search(track);
        network.reply->send("not JSON");
        QVERIFY(!problem.isEmpty() && matches.isEmpty());
        lookup.search(track);
        network.reply->send("[]", 404);
        QVERIFY(problem.isEmpty() && matches.isEmpty());
        lookup.search(track);
        network.reply->send(QByteArray(2 * 1024 * 1024 + 1, ' '));
        QVERIFY(network.reply->aborted);
        QVERIFY(!problem.isEmpty() && matches.isEmpty());
        lookup.search(track);
        network.reply->send("[]", 429);
        const auto count = network.requests.size();
        lookup.search(track);
        QCOMPARE(network.requests.size(), count);
        QVERIFY(!problem.isEmpty() && matches.isEmpty());
    }

    void manualSearchAndOfflineRestart() {
        QTemporaryDir data;
        QVERIFY(data.isValid());
        const auto item = local();
        const QString key = "localLyrics:" + item.id;
        {
            Store store(data.path());
            App app(store);
            Fixtures network;
            QPointer<QDialog> ui = openLyrics(app, item, &network);
            auto *title = ui->findChild<QLineEdit *>("lyricsTitle");
            auto *artist = ui->findChild<QLineEdit *>("lyricsArtist");
            auto *album = ui->findChild<QLineEdit *>("lyricsAlbum");
            auto *consent = ui->findChild<QCheckBox *>("lyricsConsent");
            auto *search = ui->findChild<QPushButton *>("lyricsSearch");
            auto *save = ui->findChild<QPushButton *>("saveLyrics");
            auto *timed = ui->findChild<QListWidget *>();
            QVERIFY(title && artist && album && consent && search && save && timed);
            QVERIFY(title->text().isEmpty() && artist->text().isEmpty() && album->text().isEmpty());
            QVERIFY(!consent->isChecked() && network.requests.isEmpty());
            title->setText("Sample");
            QVERIFY(!search->isEnabled());
            consent->click();
            QVERIFY(network.requests.isEmpty());
            search->click();
            QCOMPARE(network.requests.size(), 1);
            QCOMPARE(network.requests.first().url().toString(),
                     "https://lrclib.net/api/search?track_name=Sample");
            network.reply->send(results());
            QCOMPARE(timed->count(), 2);
            QVERIFY(!store.setting(key).isValid());
            PlayerState state;
            state.item = item;
            state.status = PlaybackStatus::Paused;
            state.seekable = true;
            state.positionMs = 3300;
            app.updateState(state);
            QCOMPARE(timed->currentRow(), 1);
            QCOMPARE(timed->objectName(), "timedLyrics");
            auto *share = ui->findChild<QPushButton *>("shareLyrics");
            QVERIFY(share && !share->isEnabled());
            QSignalSpy shares(&app, &App::shareRequested);
            timed->item(0)->setSelected(true);
            QVERIFY(share->isEnabled());
            state.positionMs = 3600;
            app.updateState(state);
            share->click();
            QCOMPARE(shares.size(), 1);
            const auto excerpt = shares.first().first().value<MediaItem>();
            QCOMPARE(excerpt.extra["shareText"].toString(), "Generated A");
            QVERIFY(excerpt.extra["shareAsLyrics"].toBool());
            QVERIFY(excerpt.url.isEmpty() && excerpt.id.isEmpty() && !excerpt.extra.contains("revision"));
            QCOMPARE(excerpt.title, "Sample");
            QSignalSpy seek(&app, &App::seekRequested);
            emit timed->itemActivated(timed->item(0));
            QCOMPARE(seek.size(), 1);
            QCOMPARE(seek.at(0).first().toLongLong(), 1000);
            state.item.id = "different";
            app.updateState(state);
            emit timed->itemActivated(timed->item(1));
            QCOMPARE(seek.size(), 1);
            QVERIFY(save->isEnabled());
            save->click();
            QVERIFY(store.setting(key).toString().contains("[00:03.25]Generated B"));
            QVERIFY(!store.exportProfile()["settings"].toObject().contains(key));
            search->click();
            QVERIFY(network.reply && !network.reply->aborted);
            ui->close();
            QVERIFY(network.reply->aborted);
            QTRY_VERIFY(ui.isNull());
        }
        Store reopened(data.path());
        App app(reopened);
        installLyrics(app);
        reopened.setSetting("incognito", true);
        emit PlaybackSources::forApp(app).lyricsRequested(item);
        QPointer<QDialog> ui = dialog("onlineLyrics");
        QVERIFY(ui);
        QCOMPARE(ui->findChild<QListWidget *>()->count(), 2);
        QVERIFY(!ui->findChild<QCheckBox *>("lyricsConsent")->isEnabled());
        QVERIFY(!ui->findChild<QPushButton *>("removeLyrics")->isEnabled());
        reopened.setSetting("incognito", false);
        QVERIFY(ui->findChild<QCheckBox *>("lyricsConsent")->isEnabled());
        QVERIFY(!ui->findChild<QCheckBox *>("lyricsConsent")->isChecked());
        const auto profile = reopened.addProfile("Second");
        QVERIFY(reopened.switchProfile(profile));
        QTRY_VERIFY(ui.isNull());
        QVERIFY(!reopened.setting(key).isValid());
    }

    void preferencesCannotCrossProfilesDuringSave() {
        QTemporaryDir data;
        QVERIFY(data.isValid());
        Store store(data.path());
        App app(store);
        const auto next = store.addProfile("Another");
        QPointer<QDialog> prefs = library::lyricPreferences(nullptr, app, "Fixture");
        prefs->open();
        prefs->findChild<QComboBox *>("lyricsTextSize")->setCurrentIndex(2);
        prefs->findChild<QCheckBox *>("centerLyrics")->click();
        prefs->findChild<QSpinBox *>("lyricsOffset")->setValue(700);
        connect(&store, &Store::settingChanged, this, [&](const QString &key) {
            if (key == "music-lyrics-text-size")
                QVERIFY(store.switchProfile(next));
        });
        prefs->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Save)->click();
        QTRY_VERIFY(prefs.isNull());
        QCOMPARE(store.profileId(), next);
        QVERIFY(!store.setting("music-lyrics-text-alignment").isValid());
        QVERIFY(!store.setting("music-lyrics-multiline").isValid());
        QVERIFY(!store.setting("music-lyrics-trim").isValid());
        QVERIFY(!store.setting("music-lyrics-timing-Fixture").isValid());
    }

    void searchPrefillRequiresPublicRecording() {
        QTemporaryDir data;
        QVERIFY(data.isValid());
        Store store(data.path());
        App app(store);
        Fixtures network;
        MediaItem item;
        item.kind = Kind::Song;
        item.id = "ExampleA090";
        item.title = "Fixture";
        item.author = "Test author";
        item.album = "Test album";
        item.isPublic = true;
        auto check = [&](bool publicSong) {
            QPointer<QDialog> ui = openLyrics(app, item, &network);
            QCOMPARE(ui->findChild<QLineEdit *>("lyricsTitle")->text(), publicSong ? item.title : QString());
            QCOMPARE(ui->findChild<QLineEdit *>("lyricsArtist")->text(),
                     publicSong ? item.author : QString());
            QCOMPARE(ui->findChild<QLineEdit *>("lyricsAlbum")->text(), publicSong ? item.album : QString());
            QVERIFY(!ui->findChild<QCheckBox *>("lyricsConsent")->isChecked());
            QVERIFY(network.requests.isEmpty());
            ui->close();
            QTRY_VERIFY(ui.isNull());
        };
        check(true);
        item.extra["isListed"] = false;
        check(false);
        item.extra = {{"authenticated", true}};
        check(false);
        item.extra = {};
        item.url = QUrl("https://example.invalid/test");
        check(false);
        item.url = QUrl();
        item.isPublic = false;
        check(false);
    }

    void manualEditingAndReadingPreferences() {
        QTemporaryDir data;
        QVERIFY(data.isValid());
        MediaItem item;
        item.kind = Kind::Song;
        item.id = "ExampleA090";
        item.title = "Fixture";
        item.isPublic = true;
        item.durationMs = 20000;
        Fixtures network;
        {
            Store store(data.path());
            App app(store);
            PlayerState state;
            state.item = item;
            state.durationMs = item.durationMs;
            state.positionMs = 2100;
            state.status = PlaybackStatus::Paused;
            state.seekable = true;
            app.updateState(state);
            QPointer<QDialog> ui = openLyrics(app, item, &network);
            auto *edit = ui->findChild<QPushButton *>("editLyrics");
            QVERIFY(edit && edit->isVisible() && edit->isEnabled());
            edit->click();
            QPointer<QDialog> editor = ui->findChild<QDialog *>("editSongLyrics");
            QVERIFY(editor && editor->isVisible());
            const auto bounds = editor->screen()->availableGeometry();
            QVERIFY(editor->height() <= bounds.height() && editor->width() <= bounds.width());
            auto *text = editor->findChild<QPlainTextEdit *>();
            auto *stamp = editor->findChild<QPushButton *>("stampLyrics");
            auto *save = editor->findChild<QPushButton *>("saveEditedLyrics");
            QVERIFY(text && stamp && save && !save->isEnabled());
            text->setPlainText("   ");
            save->click();
            QVERIFY(editor->isVisible());
            text->setPlainText("[00:00.000]Fixture A\n[00:04.000]Fixture B");
            text->moveCursor(QTextCursor::Start);
            stamp->click();
            QCOMPARE(text->toPlainText(), "[00:02.100]Fixture A\n[00:04.000]Fixture B");
            QCOMPARE(text->textCursor().blockNumber(), 1);
            state.item.id = "Different";
            app.updateState(state);
            QVERIFY(!stamp->isEnabled());
            state.item = item;
            app.updateState(state);
            save->click();
            QTRY_VERIFY(editor.isNull());
            auto *timed = ui->findChild<QListWidget *>("timedLyrics");
            QVERIFY(timed && timed->isVisible());
            QCOMPARE(timed->count(), 2);
            QCOMPARE(timed->currentRow(), 0);
            ui->findChild<QPushButton *>("lyricsSettings")->click();
            QPointer<QDialog> prefs = ui->findChild<QDialog *>("lyricsAppearance");
            QVERIFY(prefs && prefs->isVisible());
            QVERIFY(prefs->height() <= bounds.height() && prefs->width() <= bounds.width());
            prefs->findChild<QComboBox *>("lyricsTextSize")->setCurrentIndex(2);
            prefs->findChild<QCheckBox *>("centerLyrics")->click();
            prefs->findChild<QSpinBox *>("lyricsOffset")->setValue(500);
            prefs->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Save)->click();
            QTRY_VERIFY(prefs.isNull());
            QCOMPARE(timed->font().pixelSize(), 26);
            QVERIFY(timed->item(0)->textAlignment() & Qt::AlignHCenter);
            QCOMPARE(timed->currentRow(), -1);
            state.positionMs = 2700;
            app.updateState(state);
            QCOMPARE(timed->currentRow(), 0);
            QSignalSpy seek(&app, &App::seekRequested);
            emit timed->itemActivated(timed->item(0));
            QCOMPARE(seek.size(), 1);
            QCOMPARE(seek.first().first().toLongLong(), 2600);
            edit->click();
            editor = ui->findChild<QDialog *>("editSongLyrics");
            QVERIFY(editor);
            text = editor->findChild<QPlainTextEdit *>();
            text->moveCursor(QTextCursor::Start);
            editor->findChild<QPushButton *>("stampLyrics")->click();
            QVERIFY(text->toPlainText().startsWith("[00:02.200]"));
            text->setPlainText("[offset:+1000]\n[00:01.000]Second cue");
            text->moveCursor(QTextCursor::End);
            editor->findChild<QPushButton *>("stampLyrics")->click();
            QCOMPARE(text->toPlainText(), "[offset:+1000]\n[00:03.200]Second cue");
            text->setPlainText("[offset:-3000]\nToo early");
            text->moveCursor(QTextCursor::End);
            editor->findChild<QPushButton *>("stampLyrics")->click();
            QCOMPARE(text->toPlainText(), "[offset:-3000]\nToo early");
            store.setSetting("incognito", true);
            QTRY_VERIFY(editor.isNull());
            QVERIFY(!edit->isEnabled());
            QVERIFY(!ui->findChild<QPushButton *>("lyricsSettings")->isEnabled());
            store.setSetting("incognito", false);
            ui->close();
            QTRY_VERIFY(ui.isNull());
        }
        Store reopened(data.path());
        App app(reopened);
        QPointer<QDialog> ui = openLyrics(app, item, &network);
        auto *timed = ui->findChild<QListWidget *>("timedLyrics");
        QCOMPARE(timed->count(), 2);
        QCOMPARE(timed->font().pixelSize(), 26);
        QVERIFY(!ui->findChild<QPushButton *>("findLyrics")->isChecked());
        QVERIFY(!ui->findChild<QCheckBox *>("lyricsConsent")->isVisible());
        ui->findChild<QPushButton *>("editLyrics")->click();
        QPointer<QDialog> editor = ui->findChild<QDialog *>("editSongLyrics");
        QVERIFY(editor);
        QCOMPARE(editor->findChild<QPlainTextEdit *>()->toPlainText(),
                 "[00:02.100]Fixture A\n[00:04.000]Fixture B");
        const auto other = reopened.addProfile("New");
        QVERIFY(reopened.switchProfile(other));
        QTRY_VERIFY(ui.isNull() && editor.isNull());
        ui = openLyrics(app, item, &network);
        QCOMPARE(ui->findChild<QListWidget *>("timedLyrics")->count(), 0);
        QVERIFY(ui->findChild<QPushButton *>("findLyrics")->isChecked());
        QVERIFY(network.requests.isEmpty());
        ui->close();
        QTRY_VERIFY(ui.isNull());
    }

    void compactAndMiniPlayer() {
        QTemporaryDir data;
        QVERIFY(data.isValid());
        Store store(data.path());
        App app(store);
        installLyrics(app);
        auto &sources = PlaybackSources::forApp(app);
        QSignalSpy inlineLines(&sources, &PlaybackSources::lyricLineChanged);
        PlayerState state;
        state.item.kind = Kind::Song;
        state.item.id = "Synthetic01";
        state.item.title = "Test recording";
        state.status = PlaybackStatus::Playing;
        state.durationMs = 20000;
        state.positionMs = 500;
        const auto song = state.item;
        const auto key = library::lyricStorageKey(song);
        store.setSetting(key, "[00:00.100]Cue A\n[00:02.000]Cue B");
        app.updateState(state);
        QVERIFY(!dialog("compactLyrics"));
        QVERIFY(inlineLines.isEmpty());
        emit app.windowRequested("mini-lyrics-show");
        QVERIFY(inlineLines.isEmpty());
        store.setSetting("miniPlayerLyrics", true);
        QCOMPARE(inlineLines.size(), 1);
        QCOMPARE(inlineLines.first().first().toString(), song.key());
        QCOMPARE(inlineLines.first().last().toString(), "Cue A");
        for (int i = 0; i < 100; ++i) {
            state.positionMs += 10;
            app.updateState(state);
        }
        QCOMPARE(inlineLines.size(), 1);
        state.positionMs = 2200;
        app.updateState(state);
        QCOMPARE(inlineLines.size(), 2);
        QCOMPARE(inlineLines.last().last().toString(), "Cue B");
        emit app.windowRequested("mini-lyrics-hide");
        QVERIFY(inlineLines.last().last().toString().isEmpty());
        inlineLines.clear();
        state.positionMs = 1800;
        app.updateState(state);
        QVERIFY(inlineLines.isEmpty());
        emit app.windowRequested("compact-lyrics");
        QPointer<QDialog> widget = dialog("compactLyrics");
        QVERIFY(widget && !widget->parentWidget());
        QVERIFY(!widget->testAttribute(Qt::WA_QuitOnClose));
        QVERIFY(widget->windowFlags().testFlag(Qt::WindowStaysOnTopHint));
        auto *line = widget->findChild<QLabel *>("timedLyrics");
        auto *plain = widget->findChild<QPlainTextEdit *>("plainLyrics");
        auto *toggle = widget->findChild<QPushButton *>("compactToggle");
        auto *restore = widget->findChild<QPushButton *>("compactRestore");
        QVERIFY(line && plain && toggle && restore);
        QCOMPARE(line->text(), "Cue A");
        QCOMPARE(line->accessibleDescription(), "Cue A");
        QVERIFY(line->isVisible() && !plain->isVisible());
        QVERIFY(toggle->isEnabled() && restore->isEnabled());
        emit app.windowRequested("compact-lyrics");
        QCOMPARE(widget.data(), dialog("compactLyrics"));
        QSignalSpy pauses(&app, &App::pauseRequested);
        toggle->click();
        QCOMPARE(pauses.size(), 1);
        QCOMPARE(pauses.first().first().toBool(), true);
        state.status = PlaybackStatus::Paused;
        state.positionMs = 2200;
        app.updateState(state);
        QCOMPARE(line->text(), "Cue B");
        store.setSetting("music-lyrics-timing-" + key, 500);
        QTRY_COMPARE(line->text(), "Cue A");
        emit app.windowRequested("mini-lyrics-show");
        QCOMPARE(inlineLines.last().last().toString(), "Cue A");
        widget->hide();
        QCoreApplication::processEvents();
        state.positionMs = 2700;
        app.updateState(state);
        QCOMPARE(inlineLines.last().last().toString(), "Cue B");
        widget->show();
        QTRY_COMPARE(line->text(), "Cue B");
        state.positionMs = 2200;
        state.item.id = "Synthetic02";
        state.item.title = "Another song";
        app.updateState(state);
        QVERIFY(!line->isVisible() && line->text().isEmpty());
        QVERIFY(line->accessibleDescription().isEmpty());
        QVERIFY(!plain->isVisible());
        QCOMPARE(inlineLines.last().first().toString(), state.item.key());
        QVERIFY(inlineLines.last().last().toString().isEmpty());
        const auto other = library::lyricStorageKey(state.item);
        store.setSetting(other, "Untimed text");
        QTRY_COMPARE(plain->toPlainText(), "Untimed text");
        QVERIFY(plain->isVisible());
        QVERIFY(inlineLines.last().last().toString().isEmpty());
        store.setSetting(other, QVariant());
        QTRY_VERIFY(plain->toPlainText().isEmpty());
        state.item = song;
        app.updateState(state);
        QCOMPARE(line->text(), "Cue A");
        state.item.kind = Kind::Video;
        app.updateState(state);
        QVERIFY(line->text().isEmpty() && !restore->isEnabled() && !toggle->isEnabled());
        state.item = song;
        app.updateState(state);
        QCOMPARE(line->text(), "Cue A");
        Source replacement;
        replacement.item = song;
        const auto updates = inlineLines.size();
        emit app.playRequested(replacement, state.positionMs);
        emit sources.localVideoChanged();
        QTRY_VERIFY(inlineLines.size() > updates);
        QCOMPARE(inlineLines.last().last().toString(), "Cue A");
        emit sources.localVideoChanged();
        state.status = PlaybackStatus::Stopped;
        app.updateState(state);
        QCoreApplication::processEvents();
        QVERIFY(line->text().isEmpty() && !restore->isEnabled() && !toggle->isEnabled());
        state.status = PlaybackStatus::Paused;
        app.updateState(state);
        QCOMPARE(line->text(), "Cue A");
        store.setSetting("incognito", true);
        QTRY_VERIFY(widget.isNull());
        QVERIFY(inlineLines.last().last().toString().isEmpty());
        inlineLines.clear();
        emit app.windowRequested("compact-lyrics");
        emit app.windowRequested("mini-lyrics-show");
        state.positionMs = 3800;
        app.updateState(state);
        QVERIFY(!dialog("compactLyrics") && inlineLines.isEmpty());
        store.setSetting("incognito", false);
        emit app.windowRequested("compact-lyrics");
        widget = dialog("compactLyrics");
        QVERIFY(widget);
        const auto next = store.addProfile("Other");
        QVERIFY(store.switchProfile(next));
        QTRY_VERIFY(widget.isNull());
        QVERIFY(!store.setting(key).isValid());
        QVERIFY(!inlineLines.isEmpty() && inlineLines.last().last().toString().isEmpty());
    }

    void compactWindowClosesWithApp() {
        QTemporaryDir folder;
        Store store(folder.path());
        QPointer<QDialog> compact;
        {
            App app(store);
            installLyrics(app);
            PlayerState state;
            state.item.kind = Kind::Song;
            state.item.id = "Synthetic01";
            state.status = PlaybackStatus::Paused;
            store.setSetting(library::lyricStorageKey(state.item), "[00:00.000]Fixture");
            store.setSetting("miniPlayerLyrics", true);
            app.updateState(state);
            emit app.windowRequested("mini-lyrics-show");
            emit app.windowRequested("compact-lyrics");
            compact = dialog("compactLyrics");
            QVERIFY(compact && compact->isVisible());
        }
        QTRY_VERIFY(compact.isNull());
    }

    void editedDownloadUsesOriginalTextWithoutTiming() {
        QTemporaryDir folder;
        Store store(folder.path());
        App app(store);
        installLyrics(app);
        auto &sources = PlaybackSources::forApp(app);
        PlayerState state;
        state.item.kind = Kind::Song;
        state.item.id = "Synthetic01";
        state.status = PlaybackStatus::Playing;
        state.positionMs = 2750;
        state.durationMs = 30000;
        state.seekable = true;
        const auto key = library::lyricStorageKey(state.item);
        const auto original = QStringLiteral("[00:00.000]First cue\n[00:02.000]Second cue");
        store.setSetting(key, original);
        store.setSetting("miniPlayerLyrics", true);
        app.updateState(state);
        QSignalSpy lines(&sources, &PlaybackSources::lyricLineChanged);
        QSignalSpy seeks(&app, &App::seekRequested);
        emit app.windowRequested("mini-lyrics-show");
        emit sources.lyricsRequested(state.item);
        QPointer<QDialog> reader = dialog("onlineLyrics");
        QVERIFY(reader);
        auto *timed = reader->findChild<QListWidget *>("timedLyrics");
        QVERIFY(timed);
        QCOMPARE(timed->currentRow(), 1);
        emit app.windowRequested("compact-lyrics");
        QPointer<QDialog> widget = dialog("compactLyrics");
        QVERIFY(widget);
        auto *cue = widget->findChild<QLabel *>("timedLyrics");
        auto *plain = widget->findChild<QPlainTextEdit *>("plainLyrics");
        QVERIFY(cue && plain);
        QCOMPARE(cue->text(), "Second cue");
        state.item.extra["downloaded"] = true;
        state.item.extra["sponsorSegmentsRemoved"] = true;
        app.updateState(state);
        QCOMPARE(timed->currentRow(), -1);
        auto *notice = reader->findChild<QLabel *>("editedLyricsNotice");
        QVERIFY(notice && notice->isVisible());
        QVERIFY(!cue->isVisible() && cue->text().isEmpty());
        QVERIFY(plain->isVisible() && plain->toPlainText().contains("First cue"));
        QVERIFY(!plain->toPlainText().contains("[00:"));
        QVERIFY(lines.last().last().toString().isEmpty());
        emit timed->itemActivated(timed->item(0));
        QVERIFY(seeks.isEmpty());
        reader->findChild<QPushButton *>("editLyrics")->click();
        QPointer<QDialog> editor = reader->findChild<QDialog *>("editSongLyrics");
        QVERIFY(editor);
        auto *stamp = editor->findChild<QPushButton *>("stampLyrics");
        QVERIFY(stamp && !stamp->isEnabled());
        state.item.extra = {};
        app.updateState(state);
        QCOMPARE(timed->currentRow(), 1);
        QVERIFY(!notice->isVisible());
        QCOMPARE(cue->text(), "Second cue");
        QCOMPARE(lines.last().last().toString(), "Second cue");
        QVERIFY(stamp->isEnabled());
        editor->reject();
        emit timed->itemActivated(timed->item(0));
        QCOMPARE(seeks.size(), 1);
        QCOMPARE(store.setting(key).toString(), original);
        reader->close();
        widget->close();
        QTRY_VERIFY(reader.isNull() && widget.isNull());
    }

    void compactReaderRequiresAuthorizedLocalTrack() {
        QTemporaryDir data;
        QVERIFY(data.isValid());
        Store store(data.path());
        App app(store);
        installLyrics(app);
        PlayerState state;
        state.item = local();
        state.status = PlaybackStatus::Paused;
        state.positionMs = 500;
        store.setSetting("localLyrics:" + state.item.id, "[00:00.000]Revoked draft");
        app.updateState(state);
        auto &sources = PlaybackSources::forApp(app);
        QSignalSpy requests(&sources, &PlaybackSources::lyricsRequested);
        emit app.windowRequested("compact-lyrics");
        QPointer<QDialog> widget = dialog("compactLyrics");
        QVERIFY(widget);
        QVERIFY(widget->findChild<QLabel *>("timedLyrics")->text().isEmpty());
        QVERIFY(widget->findChild<QPlainTextEdit *>("plainLyrics")->toPlainText().isEmpty());
        QSignalSpy windows(&app, &App::windowRequested);
        widget->findChild<QPushButton *>("compactRestore")->click();
        QTRY_VERIFY(widget.isNull());
        QTRY_VERIFY(!windows.isEmpty() || !requests.isEmpty());
        QVERIFY(requests.isEmpty());
        QCOMPARE(windows.last().first().toString(), "local-lyrics");
        QVERIFY(!dialog("onlineLyrics"));
    }

    void compactReaderRestoration() {
        QTemporaryDir data;
        QVERIFY(data.isValid());
        Store store(data.path());
        App app(store);
        installLyrics(app);
        PlayerState state;
        state.item.kind = Kind::Song;
        state.item.id = "Fixture0001";
        state.status = PlaybackStatus::Playing;
        state.positionMs = 2500;
        app.updateState(state);
        auto &sources = PlaybackSources::forApp(app);
        QSignalSpy requests(&sources, &PlaybackSources::lyricsRequested);
        emit sources.lyricsRequested(state.item);
        QPointer<QDialog> first = dialog("onlineLyrics");
        QVERIFY(first);
        auto *pop = first->findChild<QPushButton *>("popOutLyrics");
        QVERIFY(pop && pop->isEnabled());
        pop->click();
        QPointer<QDialog> widget = dialog("compactLyrics");
        QVERIFY(widget);
        auto *restore = widget->findChild<QPushButton *>("compactRestore");
        QVERIFY(restore);
        restore->click();
        QTRY_VERIFY(widget.isNull());
        QCOMPARE(requests.count(), 1);
        QCOMPARE(dialog("onlineLyrics"), first.data());
        pop->click();
        widget = dialog("compactLyrics");
        QVERIFY(widget);
        first->close();
        QTRY_VERIFY(first.isNull());
        QVERIFY(widget->isVisible());
        const auto size = widget->screen()->availableGeometry().size();
        QCOMPARE(widget->size(), widget->size().boundedTo(size));
        state.item.id = "Fixture0002";
        app.updateState(state);
        widget->findChild<QPushButton *>("compactRestore")->click();
        QTRY_COMPARE(requests.count(), 2);
        QCOMPARE(requests.last().first().value<MediaItem>().id, state.item.id);
        QTRY_VERIFY(widget.isNull());
        QPointer<QDialog> restored = dialog("onlineLyrics");
        QVERIFY(restored);
        QVERIFY(!restored->findChild<QCheckBox *>("lyricsConsent")->isChecked());
        restored->close();
        QTRY_VERIFY(restored.isNull());
    }

    void transcriptActions() {
        QTemporaryDir data;
        Store store(data.path());
        App app(store);
        installLyrics(app);
        MediaItem item;
        item.title = "Fixture";
        emit PlaybackSources::forApp(app).transcriptExportRequested(item, generatedLines(), "Test");
        QPointer<QDialog> ui = dialog("transcriptExport");
        QVERIFY(ui);
        ui->findChild<QComboBox *>()->setCurrentIndex(1);
        ui->findChild<QPushButton *>("copyTranscript")->click();
        QCOMPARE(QApplication::clipboard()->text(), formatTranscript(generatedLines(), Format::Plain));
        ui->findChild<QComboBox *>()->setCurrentIndex(2);
        ui->findChild<QPushButton *>("saveTranscript")->click();
        auto *picker = ui->findChild<QFileDialog *>();
        QVERIFY(picker);
        const auto path = data.filePath("generated.vtt");
        picker->selectFile(path);
        QVERIFY(QMetaObject::invokeMethod(picker, "accept", Qt::DirectConnection));
        QFile exported(path);
        QTRY_VERIFY(exported.exists());
        QVERIFY(!(exported.permissions() & (QFileDevice::ReadGroup | QFileDevice::WriteGroup |
                                            QFileDevice::ReadOther | QFileDevice::WriteOther)));
        QVERIFY(exported.open(QIODevice::ReadOnly));
        QCOMPARE(exported.readAll(), formatTranscript(generatedLines(), Format::WebVtt).toUtf8());
        QVERIFY(store.switchProfile(store.addProfile("Other profile")));
        QTRY_VERIFY(ui.isNull());
    }

    void formats() {
        const auto lines = generatedLines();
        QCOMPARE(formatTranscript(lines, Format::Plain), "Test & <fixture>\nFinal test");
        QCOMPARE(
            formatTranscript(lines, Format::Timed),
            "[00:00:01.250] Test & <fixture>\n[00:00:03.500] Test & <fixture>\n[00:00:04.500] Final test");
        QVERIFY(formatTranscript(lines, Format::WebVtt)
                    .startsWith("WEBVTT\n\n00:00:01.250 --> 00:00:03.500\nTest &amp; &lt;fixture&gt;"));
        QVERIFY(formatTranscript(lines, Format::SubRip)
                    .endsWith("\n\n3\n00:00:04,500 --> 00:00:05,000\nFinal test"));
        const QJsonArray missingEnd{QJsonObject{{"startMs", 125}, {"text", "No end"}}};
        QVERIFY(formatTranscript(missingEnd, Format::WebVtt).isEmpty());
        QCOMPARE(formatTranscript(missingEnd, Format::Timed), "[00:00:00.125] No end");
        const QJsonArray quotes{QJsonObject{{"startMs", 10}, {"endMs", 20}, {"text", "\"Fixture\""}}};
        QVERIFY(formatTranscript(quotes, Format::WebVtt).endsWith("\"Fixture\""));
        QCOMPARE(transcriptName("...Test / name", "en:GB"), "Test _ name - en_GB");
    }
};

QTEST_MAIN(LyricsTest)
#include "test_lyrics.moc"
