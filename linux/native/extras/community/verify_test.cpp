#include "verify.h"

#include <QCryptographicHash>
#include <QJsonDocument>
#include <QTest>
#include <memory>
#include <openssl/evp.h>

using namespace videre::community;

namespace {
const QString first = "UC" + QString(22, 'a');
const QString second = "UC" + QString(22, 'b');
const QString keyId = "fixture";
const QString timestamp = "2026-02-01T12:34:56.123Z";
const QDateTime generatedAt = QDateTime::fromString(timestamp, Qt::ISODateWithMs);
const QDateTime checkedAt = generatedAt.addSecs(7200);

QByteArray json(const QJsonObject &data) { return QJsonDocument(data).toJson(QJsonDocument::Compact); }

QByteArray digest(const QByteArray &data) {
    return QCryptographicHash::hash(data, QCryptographicHash::Sha256).toHex();
}

QJsonObject content(List list = List::Aislist) {
    const bool music = list == List::Aimusic;
    const QJsonObject block{{"ids", QJsonArray{first}},
                            {"handles", music ? QJsonArray{} : QJsonArray{"café"}}};
    const QJsonObject warn{{"ids", music ? QJsonArray{} : QJsonArray{second}},
                           {"handles", music ? QJsonArray{} : QJsonArray{"example"}}};
    return {{"schema", 1},
            {"list", music ? "aimusic" : "aislist"},
            {"version", 7},
            {"block", block},
            {"warn", warn}};
}

int count(const QJsonObject &data, const QString &tier, const QString &field) {
    return int(data.value(tier).toObject().value(field).toArray().size());
}

Manifest describes(const QJsonObject &data) {
    const auto bytes = json(data);
    return Manifest{7,
                    generatedAt,
                    int(bytes.size()),
                    digest(bytes),
                    count(data, "block", "ids"),
                    count(data, "block", "handles"),
                    count(data, "warn", "ids"),
                    count(data, "warn", "handles")};
}

QJsonObject payload(List list = List::Aislist) {
    const auto manifest = describes(content(list));
    const QJsonObject counts{{"block_ids", manifest.blockIds},
                             {"block_handles", manifest.blockHandles},
                             {"warn_ids", manifest.warnIds},
                             {"warn_handles", manifest.warnHandles}};
    const QJsonObject snapshot{{"path", "snapshot/7.json"},
                               {"bytes", manifest.size},
                               {"sha256", QString::fromLatin1(manifest.hash)}};
    return {{"schema", 1},          {"list", list == List::Aislist ? "aislist" : "aimusic"},
            {"version", 7},         {"generated_at", timestamp},
            {"snapshot", snapshot}, {"counts", counts}};
}

QJsonObject replacing(QJsonObject data, const QString &field, const QString &key, const QJsonValue &value) {
    auto nested = data.value(field).toObject();
    nested[key] = value;
    data[field] = nested;
    return data;
}
}

class VerificationTest final : public QObject {
    Q_OBJECT

    std::unique_ptr<EVP_PKEY, decltype(&EVP_PKEY_free)> key{nullptr, EVP_PKEY_free};
    QByteArray publicKey;

    QJsonObject sign(const QByteArray &message) const {
        std::unique_ptr<EVP_MD_CTX, decltype(&EVP_MD_CTX_free)> context(EVP_MD_CTX_new(), EVP_MD_CTX_free);
        QByteArray signature(64, Qt::Uninitialized);
        size_t size = signature.size();
        if (!context || EVP_DigestSignInit(context.get(), nullptr, nullptr, nullptr, key.get()) != 1 ||
            EVP_DigestSign(context.get(), reinterpret_cast<unsigned char *>(signature.data()), &size,
                           reinterpret_cast<const unsigned char *>(message.constData()),
                           message.size()) != 1 ||
            size != 64)
            return {};
        return {{"key_id", keyId},
                {"payload", QString::fromLatin1(message.toBase64())},
                {"sig", QString::fromLatin1(signature.toBase64())}};
    }

private slots:
    void initTestCase() {
        std::unique_ptr<EVP_PKEY_CTX, decltype(&EVP_PKEY_CTX_free)> context(
            EVP_PKEY_CTX_new_id(EVP_PKEY_ED25519, nullptr), EVP_PKEY_CTX_free);
        QVERIFY(context && EVP_PKEY_keygen_init(context.get()) == 1);
        EVP_PKEY *generated = nullptr;
        QVERIFY(EVP_PKEY_keygen(context.get(), &generated) == 1);
        key.reset(generated);
        publicKey.resize(32);
        size_t size = publicKey.size();
        QVERIFY(EVP_PKEY_get_raw_public_key(key.get(), reinterpret_cast<unsigned char *>(publicKey.data()),
                                            &size) == 1);
        QCOMPARE(size, size_t(32));
    }

    void signedListRoundTrip() {
        for (const auto list : {List::Aislist, List::Aimusic}) {
            const auto envelope = json(sign(json(payload(list))));
            QVERIFY(!verifyManifest(envelope, list));
            const auto manifest = verifySignedManifest(envelope, list, keyId, publicKey);
            QVERIFY(manifest);
            QCOMPARE(manifest->version, 7);
            QCOMPARE(manifest->generatedAt, generatedAt);
            const auto bytes = json(content(list));
            QCOMPARE(manifest->size, bytes.size());
            QCOMPARE(manifest->hash, digest(bytes));
            const auto snapshot = verifySnapshot(bytes, list, *manifest, checkedAt);
            QVERIFY(snapshot);
            QCOMPARE(snapshot->checkedAt, checkedAt);
            QCOMPARE(snapshot->generatedAt, generatedAt);
            QCOMPARE(snapshot->version, manifest->version);
            QCOMPARE(snapshot->blockIds, QSet<QString>{first});
            const bool youtube = list == List::Aislist;
            QCOMPARE(snapshot->blockHandles.contains("café"), youtube);
            QCOMPARE(snapshot->warnHandles.contains("example"), youtube);
            QCOMPARE(snapshot->warnIds.contains(second), youtube);
        }
    }

    void invalidEnvelope() {
        const auto wrapper = sign(json(payload()));
        const auto encoded = json(wrapper);
        QVERIFY(verifySignedManifest(encoded, List::Aislist, keyId, publicKey));
        QVERIFY(!verifySignedManifest(encoded, List::Aimusic, keyId, publicKey));
        QVERIFY(!verifySignedManifest(encoded, List::Aislist, "another", publicKey));
        QVERIFY(!verifySignedManifest(encoded, List::Aislist, keyId, publicKey.chopped(1)));
        for (const auto &bad :
             QList<QByteArray>{"", "[]", encoded.chopped(1), encoded + QByteArray(manifestLimit, ' '),
                               json(sign("not json")), json(sign("[]"))})
            QVERIFY(!verifySignedManifest(bad, List::Aislist, keyId, publicKey));
        for (const auto *field : {"key_id", "payload", "sig"}) {
            auto missing = wrapper;
            missing.remove(field);
            QVERIFY(!verifySignedManifest(json(missing), List::Aislist, keyId, publicKey));
            for (const auto &bad : QJsonArray{false, "", "!", "YQ=="}) {
                auto changed = wrapper;
                changed[field] = bad;
                QVERIFY(!verifySignedManifest(json(changed), List::Aislist, keyId, publicKey));
            }
        }
        auto modified = wrapper;
        auto signature = QByteArray::fromBase64(wrapper.value("sig").toString().toLatin1());
        signature[0] ^= 1;
        modified["sig"] = QString::fromLatin1(signature.toBase64());
        QVERIFY(!verifySignedManifest(json(modified), List::Aislist, keyId, publicKey));
        modified = wrapper;
        modified["payload"] = QString::fromLatin1((json(payload()) + ' ').toBase64());
        QVERIFY(!verifySignedManifest(json(modified), List::Aislist, keyId, publicKey));
    }

    void invalidSignedMetadata() {
        const auto reject = [&](const QJsonObject &data) {
            const auto envelope = sign(json(data));
            QVERIFY(!envelope.isEmpty());
            QVERIFY(!verifySignedManifest(json(envelope), List::Aislist, keyId, publicKey));
        };
        const auto original = payload();
        for (const auto *field : {"schema", "list", "version", "generated_at", "snapshot", "counts"}) {
            auto missing = original;
            missing.remove(field);
            reject(missing);
        }
        for (const auto &value : QJsonArray{0, -1, 1.5, "7"}) {
            auto changed = original;
            changed["version"] = value;
            reject(changed);
        }
        for (const auto &value : QJsonArray{"2026-02-01T12:34:56", "2026-02-30T12:34:56Z", 42}) {
            auto changed = original;
            changed["generated_at"] = value;
            reject(changed);
        }
        for (const auto &value : QJsonArray{"snapshot/8.json", "/snapshot/7.json", "../snapshot/7.json"})
            reject(replacing(original, "snapshot", "path", value));
        for (const auto &value : QJsonArray{0, 1.5, snapshotLimit + 1, "1024"})
            reject(replacing(original, "snapshot", "bytes", value));
        for (const auto &value : QJsonArray{QString(64, 'A'), QString(64, 'z'), "abc", false})
            reject(replacing(original, "snapshot", "sha256", value));
        for (const auto *key : {"block_ids", "block_handles", "warn_ids", "warn_handles"})
            for (const auto &value : QJsonArray{-1, 250001, 0.5, "0", false})
                reject(replacing(original, "counts", key, value));
    }

    void snapshotBinding() {
        const auto data = content();
        const auto bytes = json(data);
        const auto valid = describes(data);
        auto wrong = valid;
        ++wrong.size;
        QVERIFY(!verifySnapshot(bytes, List::Aislist, wrong, checkedAt));
        wrong = valid;
        wrong.hash = digest("other");
        QVERIFY(!verifySnapshot(bytes, List::Aislist, wrong, checkedAt));
        wrong = valid;
        ++wrong.blockIds;
        QVERIFY(!verifySnapshot(bytes, List::Aislist, wrong, checkedAt));
        const auto excessive = bytes + QByteArray(snapshotLimit, ' ');
        wrong = valid;
        wrong.size = int(excessive.size());
        wrong.hash = digest(excessive);
        QVERIFY(!verifySnapshot(excessive, List::Aislist, wrong, checkedAt));
        for (const auto *field : {"version", "schema", "list", "block", "warn"}) {
            auto changed = data;
            changed[field] = 2;
            QVERIFY(!verifySnapshot(json(changed), List::Aislist, describes(changed), checkedAt));
        }
    }

    void invalidEntriesAndTierOverlap() {
        const auto reject = [](List list, const QJsonObject &data) {
            QVERIFY(!verifySnapshot(json(data), list, describes(data), checkedAt));
        };
        const auto youtube = content();
        for (const auto &value : QJsonArray{"UCshort", "/channel/" + first, "", 23, first})
            reject(List::Aislist, replacing(youtube, "block", "ids", QJsonArray{first, value}));
        for (const auto &value : QJsonArray{"", "@handle", "MixedCase", "a b", "cafe\u0301", true, "café"})
            reject(List::Aislist, replacing(youtube, "block", "handles", QJsonArray{"café", value}));
        reject(List::Aislist, replacing(youtube, "warn", "ids", QJsonArray{first}));
        reject(List::Aislist, replacing(youtube, "warn", "handles", QJsonArray{"café"}));
        const auto music = content(List::Aimusic);
        reject(List::Aimusic, replacing(music, "block", "handles", QJsonArray{"solo"}));
        reject(List::Aimusic, replacing(music, "warn", "ids", QJsonArray{second}));
        reject(List::Aimusic, replacing(music, "warn", "handles", QJsonArray{"solo"}));
    }
};

QTEST_GUILESS_MAIN(VerificationTest)
#include "verify_test.moc"
