#include "profiles_p.h"
#include "files.h"

#include <openssl/evp.h>
#include <openssl/rand.h>
#include <QJsonDocument>
#include <QObject>
#include <memory>

namespace videre::transfer {
namespace {

constexpr auto format = "videre-full-backup";
constexpr QByteArrayView associatedData("videre-full-backup-v1");
constexpr int saltBytes = 16;
constexpr int nonceBytes = 12;
constexpr int keyBytes = 32;
constexpr int tagBytes = 16;
constexpr int iterations = 600000;
constexpr int payloadLimit = documentLimit * 3 / 4 - 512;

struct Sensitive {
    QByteArray data;
    ~Sensitive() { OPENSSL_cleanse(data.data(), data.size()); }
};

void require(bool valid) {
    if (!valid)
        throw Invalid{QObject::tr("Choose a valid encrypted Videre profile backup.")};
}

void checkOperation(bool success) {
    if (!success)
        throw Invalid{QObject::tr("Could not process the encrypted profile backup.")};
}

void checkSize(bool fits) {
    if (!fits)
        throw Invalid{QObject::tr("The encrypted profile backup exceeds the 10 MiB limit.")};
}

unsigned char *buffer(QByteArray &data) {
    return reinterpret_cast<unsigned char *>(data.data());
}

const unsigned char *buffer(QByteArrayView data) {
    return reinterpret_cast<const unsigned char *>(data.data());
}

QByteArray randomBytes(int count) {
    QByteArray data(count, Qt::Uninitialized);
    checkOperation(RAND_bytes(buffer(data), count) == 1);
    return data;
}

QByteArray decodeField(const QJsonObject &root, const QString &key, int count = 0) {
    const auto value = root.value(key).toString();
    require(!value.isEmpty() && (!count || value.size() == ((count + 2) / 3) * 4));
    auto decoded = QByteArray::fromBase64Encoding(value.toLatin1(), QByteArray::AbortOnBase64DecodingErrors);
    require(decoded && (!count || decoded.decoded.size() == count));
    return std::move(decoded.decoded);
}

enum class Operation { Encrypt, Decrypt };

void transform(Operation operation, const QString &password, const QByteArray &salt, const QByteArray &nonce,
               QByteArray &tag, const QByteArray &input, QByteArray &output) {
    const bool encrypt = operation == Operation::Encrypt;
    Sensitive passphrase{password.toUtf8()};
    Sensitive key{QByteArray(keyBytes, Qt::Uninitialized)};
    checkOperation(PKCS5_PBKDF2_HMAC(passphrase.data.constData(), passphrase.data.size(), buffer(salt),
                                     saltBytes, iterations, EVP_sha256(), keyBytes, buffer(key.data)) == 1);
    using Context = std::unique_ptr<EVP_CIPHER_CTX, decltype(&EVP_CIPHER_CTX_free)>;
    Context context(EVP_CIPHER_CTX_new(), EVP_CIPHER_CTX_free);
    checkOperation(context && EVP_CipherInit_ex(context.get(), EVP_aes_256_gcm(), nullptr, buffer(key.data),
                                                buffer(nonce), encrypt) == 1);
    int used = 0;
    checkOperation(
        EVP_CipherUpdate(context.get(), nullptr, &used, buffer(associatedData), associatedData.size()) == 1);
    output.resize(input.size() + EVP_MAX_BLOCK_LENGTH);
    checkOperation(EVP_CipherUpdate(context.get(), buffer(output), &used, buffer(input), input.size()) == 1);
    if (!encrypt)
        checkOperation(EVP_CIPHER_CTX_ctrl(context.get(), EVP_CTRL_GCM_SET_TAG, tagBytes, tag.data()) == 1);
    int finalBytes = 0;
    if (EVP_CipherFinal_ex(context.get(), buffer(output) + used, &finalBytes) != 1)
        throw Invalid{QObject::tr("Could not open this backup. Check the password and the selected file.")};
    output.truncate(used + finalBytes);
    if (encrypt)
        checkOperation(EVP_CIPHER_CTX_ctrl(context.get(), EVP_CTRL_GCM_GET_TAG, tagBytes, tag.data()) == 1);
}

}

QByteArray sealProfiles(const QJsonObject &payload, const QString &password) {
    if (password.size() < minimumPasswordLength || password.size() > maximumPasswordLength)
        throw Invalid{QObject::tr("Use a password of 12 to 256 characters.")};
    Sensitive plain{QJsonDocument(payload).toJson(QJsonDocument::Compact)};
    checkSize(plain.data.size() <= payloadLimit);
    const auto salt = randomBytes(saltBytes);
    const auto nonce = randomBytes(nonceBytes);
    QByteArray tag(tagBytes, Qt::Uninitialized);
    QByteArray ciphertext;
    transform(Operation::Encrypt, password, salt, nonce, tag, plain.data, ciphertext);
    const QJsonObject root{{"format", format},
                           {"version", 1},
                           {"salt", QString::fromLatin1(salt.toBase64())},
                           {"nonce", QString::fromLatin1(nonce.toBase64())},
                           {"ciphertext", QString::fromLatin1(ciphertext.toBase64())},
                           {"tag", QString::fromLatin1(tag.toBase64())}};
    const auto result = QJsonDocument(root).toJson(QJsonDocument::Compact);
    checkSize(result.size() <= documentLimit);
    return result;
}

QJsonObject unsealProfiles(const QByteArray &data, const QString &password) {
    checkSize(data.size() <= documentLimit);
    require(!password.isEmpty() && password.size() <= maximumPasswordLength);
    const auto root = QJsonDocument::fromJson(data).object();
    require(root.value("format") == format);
    if (root.value("version").toInt() != 1)
        throw Invalid{QObject::tr("This encrypted backup version is unsupported.")};
    const auto salt = decodeField(root, "salt", saltBytes);
    const auto nonce = decodeField(root, "nonce", nonceBytes);
    auto tag = decodeField(root, "tag", tagBytes);
    const auto ciphertext = decodeField(root, "ciphertext");
    checkSize(ciphertext.size() <= payloadLimit);
    Sensitive plain;
    transform(Operation::Decrypt, password, salt, nonce, tag, ciphertext, plain.data);
    const auto payload = QJsonDocument::fromJson(plain.data).object();
    require(!payload.isEmpty());
    return payload;
}

}
