#include "rules.h"

#include <QTest>

using namespace videre;
using namespace videre::community;

namespace {

QString channel(int number) {
    return "UC" + QString::number(number).rightJustified(22, '0');
}

const auto blocked = channel(1);
const auto warned = channel(2);
const auto song = channel(3);

Matcher fixture() {
    Matcher matcher;
    Snapshot youtube;
    youtube.blockIds = {blocked};
    youtube.warnIds = {warned};
    youtube.blockHandles = {"café"};
    youtube.warnHandles = {"warn"};
    matcher.setSnapshot(List::Aislist, youtube);
    Snapshot music;
    music.blockIds = {blocked, song};
    matcher.setSnapshot(List::Aimusic, music);
    matcher.rules.youtubeBlock = Action::Hide;
    matcher.rules.youtubeWarn = Action::Label;
    matcher.rules.music = Action::Label;
    return matcher;
}

}

class RulesTest final : public QObject {
    Q_OBJECT

  private slots:
    void canonicalIds() {
        const auto path = "/channel/" + blocked;
        QCOMPARE(normalizeChannelId(blocked), blocked);
        QCOMPARE(normalizeChannelId(path), blocked);
        QCOMPARE(normalizeChannelId("UC_-0123456789abcdefGHIJ"), "UC_-0123456789abcdefGHIJ");
        QVERIFY(normalizeChannelId(blocked.toLower()).isEmpty());
        QVERIFY(normalizeChannelId(blocked.chopped(1)).isEmpty());
        QVERIFY(normalizeChannelId(blocked + '\n').isEmpty());
        QVERIFY(normalizeChannelId(blocked.chopped(1) + '.').isEmpty());
        QCOMPARE(canonicalAuthorUrl(path), path);
        for (const auto *host : {"youtube.com", "wWw.YouTube.Com", "m.youtube.com", "music.youtube.com"})
            QCOMPARE(canonicalAuthorUrl(QString("https://") + host + path), path);
        for (const QString &input : QStringList{
                 blocked, "http://youtube.com" + path, "https://youtube.com.example" + path,
                 "https://youtube.com:443" + path, "https://other@youtube.com" + path,
                 "https://@youtube.com" + path, "//youtube.com" + path, "/other/.." + path,
                 "/CHANNEL/" + blocked, path + "/more", path + "?from=elsewhere", path + "#tag", path + '\n'})
            QVERIFY2(canonicalAuthorUrl(input).isEmpty(), qPrintable(input));
    }

    void canonicalHandles() {
        QCOMPARE(normalizeChannelHandle("@CAFE\u0301"), QStringLiteral("café"));
        QCOMPARE(normalizeChannelHandle("Café"), QStringLiteral("café"));
        const QString emoji = QString::fromUtf8("🐦");
        QCOMPARE(normalizeChannelHandle(emoji.repeated(64)), emoji.repeated(64));
        QVERIFY(normalizeChannelHandle(emoji.repeated(65)).isEmpty());
        QVERIFY(normalizeChannelHandle(QString(65, 'a')).isEmpty());
        QVERIFY(normalizeChannelHandle(QString(1, QChar(0xd800))).isEmpty());
        for (const auto *input : {"", "@", "a b", "a\tb", "a\u2003b", "a\ufeffb", "a/b", "a?b", "a#b", "a\\b",
                                  "@@x", "a@b", "a\177b"})
            QVERIFY2(normalizeChannelHandle(input).isEmpty(), input);
        for (const auto *input : {"@Café", "/@Caf%C3%A9", "https://music.youtube.com/@CAFE%CC%81?x=1#tag"})
            QCOMPARE(canonicalAuthorUrl(input), "/@caf%C3%A9");
        QCOMPARE(canonicalAuthorUrl("/@encoded%252f"), "/@encoded%252f");
        for (const auto *input : {"Café", "/@foo%2Fbar", "/@a%3Fb", "/@a%00b", "/@a%40b", "/@%ff", "/@%",
                                  "/@foo/bar", "//youtube.com/@foo", "https://example.com/@foo",
                                  "https://youtube.com:443/@foo", "https://example@youtube.com/@foo"})
            QVERIFY2(canonicalAuthorUrl(input).isEmpty(), input);
        QVERIFY(canonicalAuthorUrl("/@name?" + QString(2048, 'x')).isEmpty());
    }

    void normalizedHandlesMustStillFit() {
        const QString dottedI(QChar(0x0130));
        const auto canonical = canonicalAuthorUrl("/@" + dottedI.repeated(32));
        QVERIFY(!canonical.isEmpty());
        QCOMPARE(canonicalAuthorUrl(canonical), canonical);
        QVERIFY(normalizeChannelHandle(dottedI.repeated(33)).isEmpty());
        QVERIFY(canonicalAuthorUrl("/@" + dottedI.repeated(33)).isEmpty());
    }

    void exceptionsAreCanonicalAndBounded() {
        const auto valid = parseExceptions({blocked, "@café", blocked});
        QVERIFY(valid);
        QCOMPARE(valid->size(), 2);
        QVERIFY(valid->contains(blocked));
        QVERIFY(valid->contains("@café"));
        QVERIFY(parseExceptions({}).has_value());
        for (const auto &invalid : QJsonArray{"@Café", "@cafe\u0301", "café", "/channel/" + blocked, " ", "@",
                                              "", false, 1, QJsonObject{}, QJsonArray{}})
            QVERIFY(!parseExceptions({blocked, invalid}));
        QJsonArray ids, handles;
        const auto longHandle = "@" + QString::fromUtf8("🐦").repeated(64);
        for (int i = 0; i < 250; ++i) {
            ids.append(channel(i));
            handles.append(longHandle);
        }
        QVERIFY(parseExceptions(ids));
        QVERIFY(!parseExceptions(handles));
        ids.append(blocked);
        QVERIFY(!parseExceptions(ids));
    }

    void actionsAndListScope() {
        auto matcher = fixture();
        QVERIFY(matcher.rules.enabled(List::Aislist));
        QVERIFY(matcher.rules.enabled(List::Aimusic));
        const auto both = matcher.match(blocked, {}, true);
        QCOMPARE(both.size(), 2);
        QCOMPARE(both[0].source, List::Aislist);
        QCOMPARE(both[0].action, Action::Hide);
        QVERIFY(!both[0].warning);
        QCOMPARE(both[0].identity, blocked);
        QCOMPARE(both[1].source, List::Aimusic);
        QCOMPARE(both[1].action, Action::Label);
        QVERIFY(!both[1].warning);
        QVERIFY(matcher.match(song, {}).isEmpty());
        QCOMPARE(matcher.match(song, {}, true).size(), 1);
        const auto warning = matcher.match(warned, "/channel/" + blocked);
        QCOMPARE(warning.size(), 1);
        QVERIFY(warning.first().warning);
        QCOMPARE(warning.first().identity, warned);
        QCOMPARE(warning.first().action, Action::Label);
        matcher.rules.youtubeBlock = Action::Off;
        QVERIFY(matcher.match(blocked, "@warn").isEmpty());
        QVERIFY(matcher.match(warned, "@café").isEmpty());
        matcher.rules = {};
        QVERIFY(!matcher.rules.enabled(List::Aislist));
        QVERIFY(!matcher.rules.enabled(List::Aimusic));
        QVERIFY(matcher.match(blocked, {}, true).isEmpty());
        matcher.rules.music = Action::Hide;
        matcher.setSnapshot(List::Aimusic, {});
        QVERIFY(matcher.match(blocked, {}, true).isEmpty());
    }

    void aliasExceptionsAndProfileReset() {
        auto matcher = fixture();
        const auto handle = matcher.match(QString{}, "/@CAFE%CC%81");
        QCOMPARE(handle.size(), 1);
        QCOMPARE(handle.first().identity, QStringLiteral("@café"));
        QVERIFY(matcher.match(QString{}, "/@CAFE%CC%81-more").isEmpty());
        matcher.rules.youtubeExceptions.insert("@café");
        const auto music = matcher.match(song, "/@Caf%C3%A9", true);
        QCOMPARE(music.size(), 1);
        QCOMPARE(music.first().source, List::Aimusic);
        QVERIFY(matcher.match(song, {}).isEmpty());
        matcher.rules.youtubeExceptions.clear();
        matcher.rules.musicExceptions.insert(song);
        const auto youtube = matcher.match(QString{}, "@café", true);
        QCOMPARE(youtube.size(), 1);
        QCOMPARE(youtube.first().source, List::Aislist);
        QCOMPARE(youtube.first().identity, song);
        matcher.clearAliases();
        QVERIFY(matcher.match(song, {}).isEmpty());
        QVERIFY(matcher.match(QString{}, "/channel/" + song, true).isEmpty());
        matcher.rules = {};
        QVERIFY(matcher.match(song, "@café").isEmpty());
        matcher.rules.youtubeBlock = Action::Hide;
        QVERIFY(matcher.match(song, {}).isEmpty());
    }

    void movesAndEvictsAliasesInBothDirections() {
        auto matcher = fixture();
        QCOMPARE(matcher.match(blocked, "@first").size(), 1);
        QCOMPARE(matcher.match(QString{}, "@first").size(), 1);
        QCOMPARE(matcher.match(song, "@café").size(), 1);
        QCOMPARE(matcher.match(blocked, "@café").size(), 1);
        QVERIFY(matcher.match(QString{}, "@first").isEmpty());
        QVERIFY(matcher.match(song, {}).isEmpty());
        matcher.clearAliases();
        QCOMPARE(matcher.match(blocked, "@first").size(), 1);
        QCOMPARE(matcher.match(song, "@café").size(), 1);
        for (int i = 0; i < 4094; ++i)
            matcher.match(channel(10 + i), "@handle" + QString::number(i));
        QCOMPARE(matcher.match(blocked, "@first").size(), 1);
        matcher.match(channel(5000), "@other");
        QVERIFY(matcher.match(QString{}, "@first").isEmpty());
        QCOMPARE(matcher.match(song, {}).size(), 1);
        matcher.match(channel(5001), "@last");
        QVERIFY(matcher.match(song, {}).isEmpty());
    }

    void matchesUploaderMetadataOnly() {
        auto matcher = fixture();
        MediaItem item;
        item.id = blocked;
        item.title = item.author = "@café";
        QVERIFY(matcher.match(item).isEmpty());
        item.extra["authorUrl"] = "/channel/" + blocked;
        QCOMPARE(matcher.match(item).size(), 1);
        item.extra = {};
        item.authorId = song;
        QVERIFY(matcher.match(item).isEmpty());
        QCOMPARE(matcher.match(item, true).size(), 1);
        item.kind = Kind::Song;
        QCOMPARE(matcher.match(item).size(), 1);
        item.kind = Kind::Artist;
        QCOMPARE(matcher.match(item).size(), 2);
        item.kind = Kind::Channel;
        QCOMPARE(matcher.match(item).size(), 1);
        for (const auto kind :
             {Kind::LocalAudio, Kind::LocalVideo, Kind::Podcast, Kind::Episode, Kind::Comment}) {
            item.kind = kind;
            QVERIFY(matcher.match(item, true).isEmpty());
        }
    }
};

QTEST_APPLESS_MAIN(RulesTest)
#include "rules_test.moc"
