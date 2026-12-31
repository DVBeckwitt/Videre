#include "verify.h"

#include <QCryptographicHash>
#include <QJsonDocument>
#include <QJsonObject>
#include <memory>
#include <openssl/evp.h>

namespace videre::community {
namespace {

constexpr int maxEntries = 250000;

bool describes(const QJsonObject &object, List list, qint64 version) {
    return version > 0 && object.value("schema").toInteger() == 1 &&
           object.value("list").toString() == (list == List::Aislist ? "aislist" : "aimusic") &&
           object.value("version").toInteger() == version;
}

QByteArray decodeField(const QJsonValue &value) {
    const auto text = value.toString().toLatin1();
    const auto result = QByteArray::fromBase64Encoding(text, QByteArray::AbortOnBase64DecodingErrors);
    return result && result.decoded.toBase64() == text ? result.decoded : QByteArray{};
}

bool authentic(const QByteArray &payload, const QByteArray &signature, const QByteArray &publicKey) {
    if (payload.isEmpty() || signature.size() != 64 || publicKey.size() != 32)
        return false;
    const auto bytes = [](const QByteArray &data) {
        return reinterpret_cast<const unsigned char *>(data.constData());
    };
    std::unique_ptr<EVP_PKEY, decltype(&EVP_PKEY_free)> key(
        EVP_PKEY_new_raw_public_key(EVP_PKEY_ED25519, nullptr, bytes(publicKey), publicKey.size()),
        EVP_PKEY_free);
    std::unique_ptr<EVP_MD_CTX, decltype(&EVP_MD_CTX_free)> context(EVP_MD_CTX_new(), EVP_MD_CTX_free);
    return key && context && EVP_DigestVerifyInit(context.get(), nullptr, nullptr, nullptr, key.get()) == 1 &&
           EVP_DigestVerify(context.get(), bytes(signature), signature.size(), bytes(payload),
                            payload.size()) == 1;
}

bool entries(QSet<QString> &target, const QJsonValue &data, int expected,
             QString (*normalize)(const QString &)) {
    if (!data.isArray() || expected < 0 || expected > maxEntries)
        return false;
    const auto array = data.toArray();
    if (array.size() != expected)
        return false;
    target.reserve(expected);
    for (const auto &entry : array) {
        const auto value = entry.toString();
        if (value.isEmpty() || normalize(value) != value)
            return false;
        target.insert(value);
    }
    return target.size() == expected;
}

}

std::optional<Manifest> verifyManifest(const QByteArray &envelope, List list) {
    // Flow's published Ed25519 key, also pinned by lib/content_filter/flow_list_repository.dart.
    static const auto publicKey = QByteArray::fromBase64("xak9y4JaDG+UjKfl7cDwiaJs+7FjrOM+urMW1YfSuc0=");
    return verifySignedManifest(envelope, list, "2026-11", publicKey);
}

std::optional<Manifest> verifySignedManifest(const QByteArray &envelope, List list, const QString &keyId,
                                             const QByteArray &rawPublicKey) {
    if (envelope.size() > manifestLimit || !envelope.isValidUtf8())
        return {};
    const auto wrapper = QJsonDocument::fromJson(envelope).object();
    if (wrapper.value("key_id").toString() != keyId || keyId.isEmpty())
        return {};
    const auto payload = decodeField(wrapper.value("payload"));
    if (!authentic(payload, decodeField(wrapper.value("sig")), rawPublicKey) || !payload.isValidUtf8())
        return {};

    const auto object = QJsonDocument::fromJson(payload).object();
    const auto version = object.value("version").toInteger();
    const auto time = QDateTime::fromString(object.value("generated_at").toString(), Qt::ISODateWithMs);
    const auto file = object.value("snapshot").toObject();
    const auto size = file.value("bytes").toInt();
    const auto hash = file.value("sha256").toString().toLatin1();
    if (!describes(object, list, version) || !time.isValid() || time.timeSpec() == Qt::LocalTime ||
        file.value("path").toString() != QString("snapshot/%1.json").arg(version) || size <= 0 ||
        size > snapshotLimit || hash.size() != 64 || QByteArray::fromHex(hash).toHex() != hash)
        return {};

    const auto counts = object.value("counts").toObject();
    Manifest manifest{version,
                      time.toUTC(),
                      size,
                      hash,
                      counts.value("block_ids").toInt(-1),
                      counts.value("block_handles").toInt(-1),
                      counts.value("warn_ids").toInt(-1),
                      counts.value("warn_handles").toInt(-1)};
    for (const auto count :
         {manifest.blockIds, manifest.blockHandles, manifest.warnIds, manifest.warnHandles})
        if (count < 0 || count > maxEntries)
            return {};
    return manifest;
}

std::optional<Snapshot> verifySnapshot(const QByteArray &bytes, List list, const Manifest &manifest,
                                       QDateTime checkedAt) {
    if (bytes.size() != manifest.size || bytes.size() > snapshotLimit ||
        QCryptographicHash::hash(bytes, QCryptographicHash::Sha256).toHex() != manifest.hash ||
        !bytes.isValidUtf8() ||
        (list == List::Aimusic && (manifest.warnIds || manifest.blockHandles || manifest.warnHandles)))
        return {};
    const auto data = QJsonDocument::fromJson(bytes).object();
    if (!describes(data, list, manifest.version))
        return {};
    const auto block = data.value("block").toObject();
    const auto warn = data.value("warn").toObject();
    Snapshot snapshot;
    if (!entries(snapshot.blockIds, block.value("ids"), manifest.blockIds, normalizeChannelId) ||
        !entries(snapshot.warnIds, warn.value("ids"), manifest.warnIds, normalizeChannelId) ||
        !entries(snapshot.blockHandles, block.value("handles"), manifest.blockHandles,
                 normalizeChannelHandle) ||
        !entries(snapshot.warnHandles, warn.value("handles"), manifest.warnHandles, normalizeChannelHandle) ||
        snapshot.blockIds.intersects(snapshot.warnIds) ||
        snapshot.blockHandles.intersects(snapshot.warnHandles))
        return {};
    snapshot.version = manifest.version;
    snapshot.generatedAt = manifest.generatedAt;
    snapshot.checkedAt = checkedAt;
    return snapshot;
}

}
