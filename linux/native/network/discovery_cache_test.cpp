#include "network/catalog.h"
#include "network/discovery_cache.h"

#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QTemporaryDir>
#include <QTest>

using namespace videre;

namespace {

struct Fixture {
    QTemporaryDir root;
    Store store{root.path()};
    DiscoveryCache cache{store};
    Instance instance{"selected", "Test", QUrl("https://site.example/path"), {}};
    Query query;
    Result result;

    Fixture() {
        store.setInstances({instance});
        query.type = QueryType::Popular;
        query.options["discoveryCache"] = true;
        MediaItem item;
        item.id = "abcdefghijk";
        item.title = "Fixture recording";
        item.author = "Author";
        item.instanceId = instance.id;
        item.isPublic = true;
        item.durationMs = 125000;
        item.extra = {{"isShort", true}, {"published", 1500}, {"viewCount", 90}};
        result.items = {item};
        result.instanceId = instance.id;
    }

    QDir dir() const { return QDir(store.profileDir() + "/discovery"); }

    void enable() { store.setSetting("discoveryCache", true); }

    QUrl relative() const {
        return catalog::request(query, store.setting("country", "US").toString(),
                                store.setting("network/language", "en").toString())
            .relative;
    }

    void save(qint64 lifetimeMs = 3600000) {
        cache.save(query, instance, relative(), result, QDateTime::currentMSecsSinceEpoch() + lifetimeMs);
    }

    Result read() const { return cache.read(query, instance, relative()); }

    void channel(int index) {
        query.type = QueryType::Channel;
        query.id = QString("UCfixture%1").arg(index);
        query.instanceId = instance.id;
        query.options = {{"discoveryCache", true}, {"tab", "videos"}, {"sort", "newest"}};
    }
};

QByteArray readFile(const QString &path) {
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        return {};
    return file.readAll();
}

bool replaceFile(const QString &path, const QByteArray &bytes) {
    QFile file(path);
    return file.open(QIODevice::WriteOnly) && file.write(bytes) == bytes.size();
}

}

class DiscoveryCacheTest final : public QObject {
    Q_OBJECT

  private slots:
    void optInAndPrivacy() {
        Fixture f;
        f.save();
        QVERIFY(!f.dir().exists());
        f.enable();
        f.query.options.remove("discoveryCache");
        f.save();
        QVERIFY(!f.dir().exists());
        f.query.options["discoveryCache"] = true;
        f.save();
        QCOMPARE(f.read().items.size(), 1);
        f.store.setSetting("incognito", true);
        QVERIFY(f.read().items.isEmpty());
        f.result.items.first().title = "Private";
        f.save();
        f.store.setSetting("incognito", false);
        QCOMPARE(f.read().items.value(0).title, QString("Fixture recording"));
        f.store.setSetting("discoveryCache", false);
        QVERIFY(f.read().items.isEmpty());
        QVERIFY(f.cache.clear());
        QVERIFY(f.dir().entryList(QDir::Files).isEmpty());
    }

    void malformedConsentCannotSaveOrRead() {
        Fixture f;
        f.enable();
        f.save();
        QCOMPARE(f.read().items.size(), 1);
        f.result.items.first().title = "Ignored";
        for (const auto &invalid : QVariantList{"off", "true", 1, 2.5}) {
            f.store.setSetting("discoveryCache", invalid);
            QVERIFY(f.read().items.isEmpty());
            f.save();
        }
        f.store.setSetting("discoveryCache", true);
        QCOMPARE(f.read().items.first().title, "Fixture recording");
    }

    void malformedProvenanceNeverCached() {
        Fixture f;
        f.enable();
        const auto valid = f.result;
        for (const auto *key : {"isListed", "authenticated"}) {
            for (const auto &invalid : QJsonArray{QJsonValue::Null, "true", 1}) {
                f.result = valid;
                f.result.items.first().extra.insert(key, invalid);
                f.save();
                QVERIFY(f.read().items.isEmpty());
            }
        }
    }

    void stripsRemoteFieldsAcrossRestart() {
        Fixture f;
        f.enable();
        auto &item = f.result.items.first();
        item.url = QUrl("https://site.example/videoplayback?private");
        item.thumbnail = QUrl("https://site.example/artwork");
        item.description = "private description";
        item.extra["custom"] = "private metadata";
        f.result.continuation = "private cursor";
        f.result.extra["untrusted"] = "private";
        const auto before = f.store.exportProfile();
        f.save();
        const auto path = f.dir().filePath("popular.json");
        const auto bytes = readFile(path);
        QVERIFY(!bytes.isEmpty());
        for (const auto *value :
             {"private", "site.example", "selected", "/api/v1", "artwork", "discoveryCache"})
            QVERIFY(!bytes.contains(value));
        QVERIFY(!(QFileInfo(path).permissions() & (QFileDevice::ReadOther | QFileDevice::ReadGroup)));
        QVERIFY(f.store.exportProfile() == before);

        Store reopened(f.root.path());
        DiscoveryCache cache(reopened);
        const auto result = cache.read(f.query, f.instance, f.relative());
        QCOMPARE(result.instanceId, f.instance.id);
        QVERIFY(result.extra.value("cachedAt").toInteger() > 0);
        QVERIFY(result.continuation.isEmpty());
        QCOMPARE(result.items.size(), 1);
        const auto &saved = result.items.first();
        QCOMPARE(saved.instanceId, item.instanceId);
        QCOMPARE(saved.title, item.title);
        QCOMPARE(saved.durationMs, item.durationMs);
        QCOMPARE(saved.extra.value("published").toInteger(), 1500);
        QVERIFY(saved.extra.value("isShort").toBool());
        QVERIFY(saved.url.isEmpty() && saved.thumbnail.isEmpty() && saved.description.isEmpty());
        QVERIFY(!saved.extra.contains("custom"));
    }

    void rejectsPersonalAndNonDiscoveryRequests() {
        Fixture f;
        f.enable();
        const auto original = f.query;
        for (const auto type : {QueryType::Search, QueryType::MusicSearch, QueryType::Feed,
                                QueryType::Subscriptions, QueryType::Playlist, QueryType::Video,
                                QueryType::Suggestions, QueryType::Artist, QueryType::Channel}) {
            f.query.type = type;
            f.save();
        }
        f.query = original;
        f.query.text = "private";
        f.save();
        f.query = original;
        f.query.page = 2;
        f.save();
        f.query = original;
        f.query.continuation = "cursor";
        f.save();
        f.query = original;
        f.query.options["authenticated"] = true;
        f.save();
        f.query = original;
        f.query.options["unknown"] = "private";
        f.save();
        f.query = original;
        f.cache.save(f.query, f.instance, QUrl("/api/v1/auth/feed"), f.result,
                     QDateTime::currentMSecsSinceEpoch() + 3600000);
        f.channel(1);
        f.query.options["sort"] = "oldest";
        f.save();
        f.query = original;
        f.instance.url = QUrl("https://invidious.nerdvpn.de");
        f.store.setInstances({f.instance});
        f.save();
        QVERIFY(!f.dir().exists());
    }

    void boundToLocaleInstanceProfileAndProxy() {
        Fixture f;
        f.enable();
        f.save();
        f.store.setSetting("network/language", "fr");
        QVERIFY(f.read().items.isEmpty());
        f.cache.discard(f.query, f.instance, f.relative());
        f.store.setSetting("network/language", "en");
        f.store.setSetting("country", "CA");
        QVERIFY(f.read().items.isEmpty());
        f.store.setSetting("country", "US");
        f.store.setSetting("network/proxyEnabled", true);
        QVERIFY(f.read().items.isEmpty());
        f.store.setSetting("network/proxyEnabled", false);
        QCOMPARE(f.read().items.size(), 1);
        const auto first = f.store.profileId();
        QVERIFY(f.store.switchProfile(f.store.addProfile("Second")));
        f.store.setInstances({f.instance});
        f.enable();
        QVERIFY(f.read().items.isEmpty());
        QVERIFY(f.store.switchProfile(first));
        QCOMPARE(f.read().items.size(), 1);
        const auto original = f.instance;
        f.instance.url.setPath("/other");
        f.store.setInstances({f.instance});
        QVERIFY(f.read().items.isEmpty());
        f.cache.discard(f.query, f.instance, f.relative());
        f.instance = original;
        QVERIFY(f.read().items.isEmpty());
        f.store.setInstances({f.instance});
        QCOMPARE(f.read().items.size(), 1);
        f.cache.discard(f.query, f.instance, f.relative());
        QVERIFY(f.read().items.isEmpty());
    }

    void privateAndEmptyResponsesDisplaceOlderSnapshots() {
        Fixture f;
        f.enable();
        const auto valid = f.result;
        const auto reject = [&](const Result &result) {
            f.result = valid;
            f.save();
            QCOMPARE(f.read().items.size(), 1);
            f.result = result;
            f.save();
            QVERIFY(f.read().items.isEmpty());
        };
        auto hidden = valid;
        hidden.items.clear();
        reject(hidden);
        hidden = valid;
        hidden.items.append(valid.items.first());
        hidden.items.last().isPublic = false;
        reject(hidden);
        hidden = valid;
        hidden.extra["restricted"] = true;
        reject(hidden);
        hidden = valid;
        hidden.extra["receivedCount"] = 2;
        reject(hidden);
        hidden = valid;
        hidden.items.first().extra["authenticated"] = true;
        reject(hidden);
        hidden = valid;
        hidden.items.first().live = true;
        reject(hidden);
    }

    void boundedRowsBytesAndFiles() {
        Fixture f;
        f.enable();
        const auto sample = f.result.items.first();
        f.result.items.clear();
        for (int i = 0; i < 100; ++i) {
            auto row = sample;
            row.id = QString::number(i).rightJustified(11, '0');
            f.result.items.append(row);
        }
        f.save();
        QCOMPARE(f.read().items.size(), 48);
        f.query.type = QueryType::Trending;
        for (auto &item : f.result.items)
            item.title = QString(512, QChar(0x4e00));
        f.save();
        QVERIFY(!f.read().items.isEmpty() && f.read().items.size() < 48);
        f.query.type = QueryType::MusicHome;
        f.query.options["music"] = true;
        auto song = sample;
        song.kind = Kind::Song;
        f.result.items = {song};
        f.save();
        QCOMPARE(f.read().items.value(0).kind, Kind::Song);
        f.result.items = {sample};
        for (int i = 0; i < 40; ++i) {
            f.channel(i);
            f.result.items.first().authorId = f.query.id;
            f.save();
            QCOMPARE(f.read().items.value(0).authorId, f.query.id);
        }
        const auto files = f.dir().entryInfoList(QDir::Files);
        QCOMPARE(files.size(), 35);
        for (const auto &file : files) {
            QVERIFY(file.size() <= 64 * 1024);
            QVERIFY(!file.fileName().contains("UCfixture"));
            QVERIFY(!readFile(file.filePath()).contains("UCfixture"));
        }
        QVERIFY(f.cache.clearChannels());
        QCOMPARE(f.dir().entryList(QDir::Files).size(), 3);
        QVERIFY(f.cache.clear());
        QVERIFY(f.dir().entryList(QDir::Files).isEmpty());
    }

    void expirationAndIdenticalData() {
        Fixture f;
        f.enable();
        constexpr qint64 day = 24 * 60 * 60 * 1000;
        f.save(day * 2);
        const auto path = f.dir().filePath("popular.json");
        const auto bytes = readFile(path);
        auto record = QJsonDocument::fromJson(bytes).object();
        const auto at = record.value("at").toInteger();
        QCOMPARE(record.value("expires").toInteger() - at, day);
        QFile file(path);
        QVERIFY(file.open(QIODevice::ReadWrite));
        const auto earlier = QDateTime::fromMSecsSinceEpoch(at - day);
        QVERIFY(file.setFileTime(earlier, QFileDevice::FileModificationTime));
        file.close();
        f.save(day * 2);
        QCOMPARE(QFileInfo(path).lastModified().toMSecsSinceEpoch(), earlier.toMSecsSinceEpoch());
        const auto shorter = QDateTime::currentMSecsSinceEpoch() + 3600000;
        f.cache.save(f.query, f.instance, f.relative(), f.result, shorter);
        QCOMPARE(QJsonDocument::fromJson(readFile(path)).object().value("expires").toInteger(), shorter);
        f.save(day * 2);
        QVERIFY(QJsonDocument::fromJson(readFile(path)).object().value("expires").toInteger() > shorter);
        record["expires"] = at - 1;
        QVERIFY(replaceFile(path, QJsonDocument(record).toJson()));
        QVERIFY(f.read().items.isEmpty());
        QVERIFY(!QFileInfo::exists(path));
        f.save();
        QCOMPARE(f.read().items.size(), 1);
        f.save(-1);
        QVERIFY(f.read().items.isEmpty());
    }

    void damagedOrOversizedFilesAreRejected() {
        Fixture f;
        f.enable();
        f.save();
        const auto path = f.dir().filePath("popular.json");
        auto record = QJsonDocument::fromJson(readFile(path)).object();
        auto row = record.value("items").toArray().first().toObject();
        row["url"] = "file:///fixture";
        record["items"] = QJsonArray{row};
        QVERIFY(replaceFile(path, QJsonDocument(record).toJson()));
        QVERIFY(f.read().items.isEmpty());
        QVERIFY(replaceFile(path, "{"));
        QVERIFY(f.read().items.isEmpty());
        QVERIFY(replaceFile(path, QByteArray(65537, ' ')));
        QVERIFY(f.read().items.isEmpty());
    }
};

QTEST_GUILESS_MAIN(DiscoveryCacheTest)
#include "discovery_cache_test.moc"
