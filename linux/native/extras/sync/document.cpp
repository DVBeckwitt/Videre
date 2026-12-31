#include "document.h"

#include <QJsonArray>
#include <QJsonDocument>
#include <QRegularExpression>
#include <QUuid>
#include <algorithm>
#include <memory>
#include <openssl/evp.h>
#include <openssl/rand.h>

namespace videre::sync {
namespace {

constexpr qint64 maxRevision = (qint64{1} << 52) - 1;
constexpr qsizetype maxAuthors = 100;
constexpr qsizetype maxAlternatives = 100;
constexpr int nonceSize = 12;
constexpr int tagSize = 16;
constexpr int keySize = 32;
constexpr int overhead = 1 + nonceSize + tagSize;
constexpr char format = 1;

bool identifier(const QString &id) {
    static const QRegularExpression token(R"(\A[A-Za-z0-9_-]{1,128}\z)");
    return token.match(id).hasMatch();
}

bool valid(const Point &p) {
    if (p.position < 0 || p.duration < p.position || p.duration > maxDurationMs ||
        p.intent < Intent::Position || p.intent > Intent::Reset ||
        (!p.duration && p.intent != Intent::Reset) || (p.position && p.intent != Intent::Position) ||
        p.revision.isEmpty() || p.revision.size() > maxAuthors)
        return false;
    for (auto it = p.revision.cbegin(); it != p.revision.cend(); ++it)
        if (!identifier(it.key()) || it.value() < 1 || it.value() > maxRevision)
            return false;
    return true;
}

using Context = std::unique_ptr<EVP_CIPHER_CTX, decltype(&EVP_CIPHER_CTX_free)>;

Context setup(const Pairing &pair, const unsigned char *nonce, bool encrypt) {
    Context context(EVP_CIPHER_CTX_new(), &EVP_CIPHER_CTX_free);
    if (!context || pair.key.size() != keySize || pair.collection.size() != 36 ||
        !identifier(pair.collection))
        return {nullptr, &EVP_CIPHER_CTX_free};
    const auto associated = "videre-playback-v1:" + pair.collection.toLatin1();
    int length = 0;
    const auto *key = reinterpret_cast<const unsigned char *>(pair.key.constData());
    const auto *aad = reinterpret_cast<const unsigned char *>(associated.constData());
    if (EVP_CipherInit_ex(context.get(), EVP_aes_256_gcm(), nullptr, key, nonce, encrypt) != 1 ||
        EVP_CipherUpdate(context.get(), nullptr, &length, aad, int(associated.size())) != 1)
        context.reset();
    return context;
}

}

bool validKey(const QString &key) {
    return (key.startsWith("watch:") || key.startsWith("podcast:")) &&
           identifier(key.mid(key.indexOf(':') + 1));
}

bool Point::samePosition(const Point &other) const {
    return position == other.position && duration == other.duration && intent == other.intent;
}

bool Point::includes(const Point &other) const {
    for (auto it = other.revision.cbegin(); it != other.revision.cend(); ++it)
        if (revision.value(it.key()) < it.value())
            return false;
    return true;
}

bool Point::matches(qint64 durationMs) const {
    return intent == Intent::Reset ||
           (durationMs > 0 && durationMs <= maxDurationMs && qAbs(duration - durationMs) <= 1000);
}

QJsonObject Point::encode() const {
    QJsonObject revisions;
    for (auto it = revision.cbegin(); it != revision.cend(); ++it)
        revisions.insert(it.key(), it.value());
    return {{"position", position}, {"duration", duration},
            {"intent", static_cast<int>(intent)}, {"revision", revisions}};
}

std::optional<Point> Point::decode(const QJsonObject &data) {
    Point p;
    p.position = data.value("position").toInteger(-1);
    p.duration = data.value("duration").toInteger(-1);
    p.intent = static_cast<Intent>(data.value("intent").toInt(-1));
    const auto revisions = data.value("revision").toObject();
    if (revisions.size() > maxAuthors)
        return std::nullopt;
    for (auto it = revisions.begin(); it != revisions.end(); ++it)
        p.revision.insert(it.key(), it.value().toInteger(-1));
    return valid(p) ? std::optional<Point>(p) : std::nullopt;
}

bool insert(Alternatives &points, const Point &point) {
    if (!valid(point))
        return false;
    for (const auto &old : std::as_const(points)) {
        if (old.revision == point.revision)
            return old.samePosition(point);
        if (old.includes(point))
            return true;
    }
    points.removeIf([&](const Point &old) { return point.includes(old); });
    if (points.size() >= maxAlternatives)
        return false;
    points.append(point);
    return true;
}

bool conflict(const Alternatives &points) {
    return points.size() > 1 && std::any_of(points.cbegin() + 1, points.cend(),
        [&](const Point &p) { return !points.first().samePosition(p); });
}

std::optional<Point> resume(const Alternatives &points, qint64 durationMs,
                            const std::optional<Point> &base) {
    Alternatives matching;
    for (const auto &point : points)
        if (point.matches(durationMs))
            matching.append(point);
    if (matching.isEmpty())
        return std::nullopt;
    if (conflict(matching)) {
        if (base && matching.contains(*base))
            return base;
        return std::nullopt;
    }
    auto selected = matching.first();
    for (const auto &point : std::as_const(matching))
        for (auto it = point.revision.cbegin(); it != point.revision.cend(); ++it)
            selected.revision[it.key()] = qMax(it.value(), selected.revision.value(it.key()));
    return valid(selected) ? std::optional<Point>(selected) : std::nullopt;
}

std::optional<Document> decode(const QByteArray &bytes) {
    if (bytes.isEmpty() || bytes.size() > maxDocumentBytes - overhead)
        return std::nullopt;
    const auto root = QJsonDocument::fromJson(bytes).object();
    if (root.value("version").toInt() != 1 || !root.value("items").isObject())
        return std::nullopt;
    const auto entries = root.value("items").toObject();
    if (entries.size() > maxItems)
        return std::nullopt;
    Document result;
    for (auto it = entries.begin(); it != entries.end(); ++it) {
        const auto alternatives = it.value().toArray();
        if (!validKey(it.key()) || alternatives.isEmpty() || alternatives.size() > maxAlternatives)
            return std::nullopt;
        auto &points = result[it.key()];
        for (const auto &entry : alternatives) {
            const auto point = Point::decode(entry.toObject());
            if (!point || !insert(points, *point))
                return std::nullopt;
        }
    }
    return result;
}

std::optional<QByteArray> encode(const Document &document) {
    if (document.size() > maxItems)
        return std::nullopt;
    QJsonObject rows;
    for (auto it = document.cbegin(); it != document.cend(); ++it) {
        if (!validKey(it.key()) || it.value().isEmpty() || it.value().size() > maxAlternatives)
            return std::nullopt;
        QJsonArray list;
        for (const auto &point : it.value()) {
            if (!valid(point))
                return std::nullopt;
            list.append(point.encode());
        }
        rows.insert(it.key(), list);
    }
    const auto bytes = QJsonDocument(QJsonObject{{"version", 1}, {"items", rows}})
                           .toJson(QJsonDocument::Compact);
    if (bytes.size() > maxDocumentBytes - overhead)
        return std::nullopt;
    return bytes;
}

std::optional<Document> merge(const Document &local, const Document &incoming) {
    Document merged = local;
    for (auto it = incoming.cbegin(); it != incoming.cend(); ++it) {
        for (const auto &point : it.value())
            if (!insert(merged[it.key()], point))
                return std::nullopt;
        if (merged.size() > maxItems)
            return std::nullopt;
    }
    return merged;
}

bool equivalent(const Document &left, const Document &right) {
    if (left.size() != right.size())
        return false;
    for (auto it = left.cbegin(); it != left.cend(); ++it) {
        const auto other = right.constFind(it.key());
        if (other == right.cend() || it.value().size() != other.value().size())
            return false;
        for (const auto &point : it.value())
            if (!other.value().contains(point))
                return false;
    }
    return true;
}

std::optional<Pairing> Pairing::create() {
    QByteArray key(keySize, Qt::Uninitialized);
    if (RAND_bytes(reinterpret_cast<unsigned char *>(key.data()), keySize) != 1)
        return std::nullopt;
    return Pairing{QUuid::createUuid().toString(QUuid::WithoutBraces), key};
}

std::optional<Pairing> Pairing::parse(const QString &encoded) {
    const auto values = encoded.trimmed().split('.');
    if (values.size() != 3 || values[0] != "v1" || values[1].size() != 36 ||
        !identifier(values[1]) || values[2].size() != 43 || !identifier(values[2]))
        return std::nullopt;
    const auto key = QByteArray::fromBase64(values[2].toLatin1(), QByteArray::Base64UrlEncoding |
                                                                   QByteArray::AbortOnBase64DecodingErrors);
    Pairing result{values[1], key};
    if (key.size() != keySize || result.value() != encoded.trimmed())
        return std::nullopt;
    return result;
}

QString Pairing::value() const {
    return "v1." + collection + '.' + QString::fromLatin1(
        key.toBase64(QByteArray::Base64UrlEncoding | QByteArray::OmitTrailingEquals));
}

std::optional<QByteArray> Pairing::seal(const QByteArray &plain) const {
    if (plain.isEmpty() || plain.size() > maxDocumentBytes - overhead)
        return std::nullopt;
    QByteArray bytes(plain.size() + overhead, Qt::Uninitialized);
    auto *out = reinterpret_cast<unsigned char *>(bytes.data());
    out[0] = format;
    if (RAND_bytes(out + 1, nonceSize) != 1)
        return std::nullopt;
    auto context = setup(*this, out + 1, true);
    int done = 0;
    int tail = 0;
    auto *payload = out + 1 + nonceSize;
    if (!context || EVP_CipherUpdate(context.get(), payload, &done,
            reinterpret_cast<const unsigned char *>(plain.constData()), int(plain.size())) != 1 ||
        EVP_CipherFinal_ex(context.get(), payload + done, &tail) != 1 ||
        done + tail != plain.size() ||
        EVP_CIPHER_CTX_ctrl(context.get(), EVP_CTRL_GCM_GET_TAG, tagSize, payload + done + tail) != 1)
        return std::nullopt;
    return bytes;
}

std::optional<QByteArray> Pairing::open(const QByteArray &bytes) const {
    if (bytes.size() <= overhead || bytes.size() > maxDocumentBytes || bytes.front() != format)
        return std::nullopt;
    const auto *in = reinterpret_cast<const unsigned char *>(bytes.constData());
    auto context = setup(*this, in + 1, false);
    const int size = int(bytes.size() - overhead);
    QByteArray plain(size + EVP_MAX_BLOCK_LENGTH, Qt::Uninitialized);
    auto *out = reinterpret_cast<unsigned char *>(plain.data());
    int done = 0;
    int tail = 0;
    auto tag = bytes.right(tagSize);
    if (!context || EVP_CipherUpdate(context.get(), out, &done, in + 1 + nonceSize, size) != 1 ||
        EVP_CIPHER_CTX_ctrl(context.get(), EVP_CTRL_GCM_SET_TAG, tagSize, tag.data()) != 1 ||
        EVP_CipherFinal_ex(context.get(), out + done, &tail) != 1 || done + tail != size) {
        OPENSSL_cleanse(plain.data(), size_t(plain.size()));
        return std::nullopt;
    }
    plain.resize(size);
    return plain;
}

std::optional<Config> Config::parse(const QJsonObject &object) {
    const auto url = object.value("url").toString().trimmed();
    QUrl directory(url, QUrl::StrictMode);
    const auto user = object.value("username").toString();
    const auto password = object.value("password").toString();
    const auto pair = Pairing::parse(object.value("pairing").toString());
    if (!pair || !directory.isValid() || directory.scheme() != "https" || directory.host().isEmpty() ||
        directory.hasQuery() || directory.hasFragment() || directory.authority().contains('@') ||
        url.size() > 4096 || directory.port() == 0 || user.size() > 1024 || user.contains(':') ||
        password.size() > 4096 || !object.value("username").isString() || !object.value("password").isString())
        return std::nullopt;
    if (!directory.path().endsWith('/'))
        directory = QUrl::fromEncoded(directory.toEncoded() + '/');
    return Config{directory, user, password, *pair};
}

QJsonObject Config::encode() const {
    return {{"url", directory.toString(QUrl::FullyEncoded)}, {"username", user},
            {"password", password}, {"pairing", pairing.value()}};
}

QUrl Config::document() const {
    return directory.resolved(QUrl("videre-playback-" + pairing.collection + ".bin"));
}

}
