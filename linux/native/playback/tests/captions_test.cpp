#include "playback/captions.h"

#include <QFile>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <clocale>

using namespace videre;

class CaptionsTest final : public QObject {
    Q_OBJECT

    const Stream english{QUrl("http://127.0.0.1:9999/en.vtt"), "English", "text/vtt", "en",
                         0, false, false, {}};
    const Stream automatic{QUrl("http://127.0.0.1:9999/auto.vtt"), "Automatic", "text/vtt", "en",
                           0, false, false, {}};

private slots:
    void initTestCase() { std::setlocale(LC_NUMERIC, "C"); }

    void matching() {
        const QList<Stream> streams{automatic, english};
        QCOMPARE(preferredCaption(streams, "English", "en").url, english.url);
        QVERIFY(preferredCaption(streams, "Unavailable", "en").url.isEmpty());
        QCOMPARE(preferredCaption({english}, "Unavailable", "EN").url, english.url);
        QVERIFY(preferredCaption(streams, {}, {}).url.isEmpty());
        QVERIFY(preferredCaption({english, english}, "English", "en").url.isEmpty());
        QVERIFY(preferredCaption({english}, "English", "fr").url.isEmpty());
    }

    void profileAndLease() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        Store store(profile.path());
        App app(store);
        Engine player(nullptr);
        Captions captions(app);
        Source source;
        source.lease = std::make_shared<int>(1);
        source.subtitles = {english};
        captions.begin(source);
        QMenu menu;
        captions.addPreferences(&menu, player);
        auto *remember = menu.findChild<QAction *>("rememberSubtitleLanguage");
        auto *background = menu.findChild<QAction *>("subtitleBackground");
        QVERIFY(remember && background);
        QVERIFY(!remember->isChecked() && !background->isChecked());
        remember->trigger();
        background->trigger();
        captions.select(automatic, player);
        QVERIFY(!store.setting("playbackCaptions").toMap().contains("label"));
        captions.select(english, player);
        const QVariantMap expected{{"remember", true}, {"background", true},
                                   {"language", "en"}, {"label", "English"}};
        QCOMPARE(store.setting("playbackCaptions").toMap(), expected);
        captions.local(QUrl::fromLocalFile(profile.filePath("private.vtt")), player);
        QCOMPARE(store.setting("playbackCaptions").toMap(), expected);
        captions.off(player);
        QVERIFY(!store.setting("playbackCaptions").toMap().contains("label"));
        source.lease.reset();
        captions.select(english, player);
        QVERIFY(!store.setting("playbackCaptions").toMap().contains("language"));
        const auto next = store.addProfile("Other");
        QVERIFY(store.switchProfile(next));
        remember->trigger();
        background->trigger();
        QVERIFY(store.setting("playbackCaptions").toMap().isEmpty());
        QMenu other;
        captions.addPreferences(&other, player);
        for (auto *action : other.actions())
            QVERIFY(!action->isChecked());
    }

    void retainLocalOnlyForQualityChange() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        Store store(profile.path());
        App app(store);
        Engine player(nullptr);
        Captions captions(app);
        Source source;
        QFile pattern(profile.filePath("pattern.y4m"));
        QVERIFY(pattern.open(QIODevice::WriteOnly));
        pattern.write("YUV4MPEG2 W64 H48 F25:1 Ip A1:1 C420jpeg\n");
        for (int i = 0; i < 25; ++i) {
            pattern.write("FRAME\n");
            pattern.write(QByteArray(64 * 72, char(128)));
        }
        pattern.close();
        source.url = QUrl::fromLocalFile(pattern.fileName());
        captions.begin(source);
        QFile file(profile.filePath("local.vtt"));
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.write("WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nCaption\n");
        file.close();
        const auto url = QUrl::fromLocalFile(file.fileName());
        QSignalSpy loaded(&player, &Engine::fileLoaded);
        QSignalSpy warnings(&player, &Engine::warning);
        connect(&player, &Engine::fileLoaded, &captions, [&] { captions.loaded(player); });
        player.open(source.url, false, 0, false);
        QTRY_COMPARE(loaded.count(), 1);
        captions.local(url, player);
        QTRY_VERIFY(player.subtitleTracks().size() == 1 && player.subtitleTracks().first().selected);
        captions.qualityChanged();
        player.open(source.url, false, 0, false);
        QTRY_COMPARE(loaded.count(), 2);
        QTRY_VERIFY(player.subtitleTracks().size() == 1 && player.subtitleTracks().first().selected);
        captions.qualityChanged();
        captions.begin(source);
        player.open(source.url, false, 0, false);
        QTRY_COMPARE(loaded.count(), 3);
        QVERIFY(player.subtitleTracks().isEmpty());
        QVERIFY(warnings.isEmpty());
        QVERIFY(!store.setting("playbackCaptions").isValid());
    }
};

QTEST_MAIN(CaptionsTest)
#include "captions_test.moc"
