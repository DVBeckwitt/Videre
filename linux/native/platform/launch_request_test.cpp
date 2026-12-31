#include "platform/launch_request.h"

#include <QFile>
#include <QTemporaryDir>
#include <QtTest>

using namespace videre;
using Action = LaunchRequest::Kind;

class LaunchRequestTest : public QObject {
    Q_OBJECT
private slots:
    void shortcutNeedsOneExactArgument() {
        QCOMPARE(parseLaunchRequests({}).first().kind, Action::Activate);
        QCOMPARE(parseLaunchRequests({"--music-home"}).first().kind, Action::MusicHome);
        QCOMPARE(parseLaunchRequests({"--music-search"}).first().kind, Action::MusicSearch);
        QCOMPARE(parseLaunchRequests({"--music-library"}).first().kind, Action::MusicLibrary);
        QCOMPARE(parseLaunchRequests({"--shuffle-local-music"}).first().kind, Action::ShuffleLocal);
        QVERIFY(parseLaunchRequests({"--music-search", "--shuffle-local-music"}).isEmpty());
        QVERIFY(parseLaunchRequests({"https://youtube.com/--music-search"}).isEmpty());
        QVERIFY(parseLaunchRequests(normalizeArguments({"--music-search", "--ignore"})).isEmpty());
    }

    void localFiles() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        QFile file(dir.filePath("New #1 % 🎶.FLAC"));
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.close();
        const auto relative = QDir::current().relativeFilePath(file.fileName());
        const auto url = QUrl::fromLocalFile(file.fileName()).toString(QUrl::FullyEncoded);
        QCOMPARE(normalizeArguments({relative}), QStringList{url});
        const auto batch = parseLaunchRequests({url});
        QCOMPARE(batch.size(), 1);
        QCOMPARE(batch.first().kind, Action::LocalFile);
        QCOMPARE(batch.first().value, file.fileName());
        QVERIFY(batch.first().music);
        auto disguised = url;
        disguised.replace(disguised.lastIndexOf('/'), 1, "%2F");
        QVERIFY(parseLaunchRequests({disguised}).isEmpty());
        QVERIFY(parseLaunchRequests({url + "#start"}).isEmpty());
        QVERIFY(parseLaunchRequests({url + "?other"}).isEmpty());
        QVERIFY(parseLaunchRequests({"file://server" + file.fileName()}).isEmpty());
        QVERIFY(parseLaunchRequests({"file:track.flac"}).isEmpty());
        QVERIFY(parseLaunchRequests({"file:///tmp/ignored%00.mp3"}).isEmpty());
        QVERIFY(parseLaunchRequests({"file:///tmp/invalid%XY.flac"}).isEmpty());
        QVERIFY(parseLaunchRequests({QUrl::fromLocalFile(dir.path()).toString()}).isEmpty());
        QVERIFY(file.remove());
        QVERIFY(parseLaunchRequests({url}).isEmpty());
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.close();
        QVERIFY(file.rename(dir.filePath("not-media.m3u")));
        QVERIFY(parseLaunchRequests({QUrl::fromLocalFile(file.fileName()).toString()}).isEmpty());
    }

    void incomingLinks() {
        const auto batch = parseLaunchRequests({
            "https://youtu.be/ABCDEFGHIJK?t=1h5m4s",
            "https://www.youtube.com/shorts/ABC_def-123?start=9",
            "https://music.youtube.com/watch?v=ABCDEFGHIJK#t=25",
        });
        QCOMPARE(batch.size(), 3);
        QCOMPARE(batch.at(0).kind, Action::Video);
        QCOMPARE(batch.at(0).startSeconds, 25);
        QVERIFY(batch.at(0).music);
        QCOMPARE(batch.at(1).value, "ABC_def-123");
        QCOMPARE(batch.at(1).startSeconds, 9);
        QCOMPARE(batch.at(2).startSeconds, 3904);
        const auto wrapped = parseLaunchRequests(
            {"https://youtube.com/attribution_link?u=%2Fwatch%3Fv%3DABCDEFGHIJK%26t%3D0"});
        QCOMPARE(wrapped.size(), 1);
        QCOMPARE(wrapped.first().startSeconds, 0);
        const auto ambiguous = parseLaunchRequests({"https://youtu.be/ABCDEFGHIJK?t=forever"});
        QCOMPARE(ambiguous.first().startSeconds, -1);
    }

    void contentRoutes() {
        const auto batch = parseLaunchRequests({
            "https://m.youtube.com/channel/UCabcdefghijklmnopqrstuv/videos",
            "https://music.youtube.com/browse/VLPL_123",
            "https://www.youtube.com/playlist?list=PLAb_23",
            "https://music.youtube.com/search?q=one+two%2B3",
        });
        QCOMPARE(batch.size(), 4);
        QCOMPARE(batch.at(0).kind, Action::Search);
        QCOMPARE(batch.at(0).value, "one two+3");
        QCOMPARE(batch.at(1).kind, Action::Playlist);
        QCOMPARE(batch.at(1).value, "PLAb_23");
        QCOMPARE(batch.at(2).value, "VLPL_123");
        QVERIFY(batch.at(2).music);
        QCOMPARE(batch.at(3).kind, Action::Channel);
    }

    void instanceScope() {
        const auto root = parseLaunchRequests({"https://media.example/watch?v=ABCDEFGHIJK"},
                                              QUrl("https://media.example/"));
        QCOMPARE(root.size(), 1);
        QCOMPARE(root.first().value, "ABCDEFGHIJK");
        const QUrl server("https://media.example:8443/iv/");
        const auto found = parseLaunchRequests(
            {
                "https://media.example:8443/iv/watch?v=ABCDEFGHIJK&t=30",
                "https://media.example:8443/iv-other/watch?v=ABCDEFGHIJK",
                "http://media.example:8443/iv/watch?v=ABCDEFGHIJK",
                "https://media.example/iv/watch?v=ABCDEFGHIJK",
                "https://media.example:8443/watch?v=ABCDEFGHIJK",
                "https://user@media.example:8443/iv/watch?v=ABCDEFGHIJK",
            },
            server);
        QCOMPARE(found.size(), 1);
        QCOMPARE(found.first().value, "ABCDEFGHIJK");
        QCOMPARE(found.first().startSeconds, 30);
    }

    void malformedLinks() {
        const QStringList invalid = {
            "https://bad.example/https://youtu.be/ABCDEFGHIJK",
            "https://youtube.com.evil.example/watch?v=ABCDEFGHIJK",
            "https://@youtu.be/ABCDEFGHIJK",
            "https://user:pass@youtube.com/watch?v=ABCDEFGHIJK",
            "https://youtube.com:8443/watch?v=ABCDEFGHIJK",
            "https://youtube.com/user/name/watch?v=ABCDEFGHIJK",
            "http://youtube.com/watch?v=a",
            "https://youtu.be/ABC%2Fdef-123",
            "https://youtube.com/attribution_link?u=%2F%2Fbad.example%2Fwatch%3Fv%3DABCDEFGHIJK",
            "https://youtube.com/redirect?q=https://youtu.be/ABCDEFGHIJK",
            "https://youtube.com/watch?v=ABCDEFGHIJK\\invalid",
            "https://youtube.com/watch?v=ABCDEFGHIJK&x=%XY",
            "https://youtu.be/ABCDEFGHIJK?" + QString(maxLaunchArgumentSize, 'x'),
        };
        for (const auto &arg : invalid)
            QVERIFY2(parseLaunchRequests({arg}).isEmpty(), qPrintable(arg.left(80)));
    }

    void boundedDelivery() {
        QStringList links;
        for (int i = 0; i < maxLaunchArguments * 2; ++i)
            links.append("https://youtube.com/search?q=" + QString::number(i));
        const auto expanded = normalizeArguments({QString(maxLaunchArgumentSize, '#')});
        QVERIFY(expanded.size() == 1 && expanded.first().size() <= maxLaunchArgumentSize);
        QCOMPARE(normalizeArguments(links).size(), maxLaunchArguments);
        const auto batch = parseLaunchRequests(links);
        QCOMPARE(batch.size(), maxLaunchArguments);
        QCOMPARE(batch.first().value, QString::number(links.size() - 1));
    }
};

QTEST_GUILESS_MAIN(LaunchRequestTest)
#include "launch_request_test.moc"
