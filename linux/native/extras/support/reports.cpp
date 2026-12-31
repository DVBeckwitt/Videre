#include "models.h"

#include <QBuffer>
#include <QFileInfo>
#include <QImageReader>
#include <QPainter>
#include <QRegularExpression>
#include <QSaveFile>

namespace videre::support {
namespace {

bool validId(const QString &id) {
    const QUuid uuid(id);
    return uuid.version() == QUuid::Random && uuid.variant() == QUuid::DCE &&
           uuid.toString(QUuid::WithoutBraces) == id;
}

bool validText(const QString &text, int limit) {
    static const QRegularExpression control(R"([\x00-\x08\x0b\x0c\x0e-\x1f\x7f])");
    return text.size() <= limit && !text.contains(control);
}

bool validKind(const QString &kind) {
    return kind == "bug" || kind == "suggestion";
}

bool validDiagnostics(const QJsonObject &data) {
    if (data.isEmpty())
        return true;
    static const QRegularExpression version(R"(\A[0-9A-Za-z.+-]{1,64}\z)");
    const auto player = data.value("playerType").toString();
    return data.size() == 3 && version.match(data.value("appVersion").toString()).hasMatch() &&
           data.value("proxyEnabled").isBool() &&
           (player == "none" || player == "audio" || player == "video");
}

bool validPicture(QByteArray bytes) {
    if (bytes.isEmpty() || bytes.size() > pictureLimit)
        return false;
    QBuffer buffer(&bytes);
    buffer.open(QIODevice::ReadOnly);
    QImageReader reader(&buffer, "PNG");
    const auto size = reader.size();
    return !size.isEmpty() && size.width() <= pictureSide && size.height() <= pictureSide &&
           !reader.read().isNull();
}

std::optional<Draft> readDraft(QJsonObject json) {
    Draft draft;
    draft.id = json.value("submissionId").toString();
    draft.kind = json.value("kind").toString();
    draft.title = json.value("title").toString();
    draft.description = json.value("description").toString();
    draft.diagnostics = json.value("diagnostics").toObject();
    auto attempted = json.take("attempted");
    draft.attempted = attempted.toBool();
    if (!attempted.isBool() || !validId(draft.id) || !validKind(draft.kind) ||
        !validText(draft.title, titleLimit) || !validText(draft.description, descriptionLimit) ||
        !validDiagnostics(draft.diagnostics))
        return std::nullopt;
    if (json.contains("screenshot")) {
        const auto image = json.value("screenshot").toObject();
        draft.picture = QByteArray::fromBase64(image.value("base64").toString().toLatin1(),
                                               QByteArray::AbortOnBase64DecodingErrors);
        if (!validPicture(draft.picture))
            return std::nullopt;
    }
    if (json != draft.request() || (draft.attempted && !draft.ready()))
        return std::nullopt;
    return draft;
}

bool validIssue(const QJsonObject &value) {
    const int number = value.value("issueNumber").toInt();
    const auto url = QUrl(value.value("issueUrl").toString(), QUrl::StrictMode);
    auto expected = issueUrl(number);
    if (url.port() == 443)
        expected.setPort(443);
    return number > 0 && url == expected;
}

bool validReceipt(const QJsonObject &receipt) {
    return receipt.size() == 6 && validIssue(receipt) && validId(receipt.value("submissionId").toString()) &&
           validKind(receipt.value("kind").toString()) &&
           !receipt.value("title").toString().trimmed().isEmpty() &&
           validText(receipt.value("title").toString(), titleLimit) &&
           QDateTime::fromString(receipt.value("createdAt").toString(), Qt::ISODateWithMs).isValid();
}

}

QByteArray encodePicture(const QImage &image) {
    if (image.isNull())
        return {};
    auto size = image.size();
    if (qMax(size.width(), size.height()) > pictureSide)
        size.scale(pictureSide, pictureSide, Qt::KeepAspectRatio);
    if (size.isEmpty())
        return {};
    QImage clean(size, QImage::Format_RGB32);
    clean.fill(Qt::black);
    QPainter painter(&clean);
    painter.setRenderHint(QPainter::SmoothPixmapTransform);
    painter.drawImage(clean.rect(), image);
    painter.end();
    QByteArray bytes;
    QBuffer out(&bytes);
    if (!out.open(QIODevice::WriteOnly) || !clean.save(&out, "PNG") || bytes.size() > pictureLimit)
        return {};
    return bytes;
}

QUrl issueUrl(int number) {
    if (number <= 0)
        return {};
    return QUrl(QStringLiteral("https://github.com/DVBeckwitt/Videre/issues/%1").arg(number));
}

bool Draft::setText(const QString &headline, const QString &body) {
    if (!validText(headline, titleLimit) || !validText(body, descriptionLimit))
        return false;
    title = headline;
    description = body;
    return true;
}

bool Draft::ready() const {
    return validId(id) && validKind(kind) && !title.trimmed().isEmpty() && !description.trimmed().isEmpty() &&
           validText(title, titleLimit) && validText(description, descriptionLimit) &&
           validDiagnostics(diagnostics) && picture.size() <= pictureLimit;
}

bool Draft::empty() const {
    return title.isEmpty() && description.isEmpty() && diagnostics.isEmpty() && picture.isEmpty();
}

QJsonObject Draft::request() const {
    QJsonObject body{{"schemaVersion", 1},
                     {"submissionId", id},
                     {"kind", kind},
                     {"title", title},
                     {"description", description}};
    if (!diagnostics.isEmpty())
        body.insert("diagnostics", diagnostics);
    if (!picture.isEmpty())
        body.insert("screenshot", QJsonObject{{"mimeType", "image/png"},
                                              {"base64", QString::fromLatin1(picture.toBase64())}});
    return body;
}

std::optional<Reports> Reports::load(const QString &path) {
    QFileInfo info(path);
    if (info.isSymLink())
        return std::nullopt;
    if (!info.exists())
        return Reports{};
    QFile file(path);
    if (!info.isFile() || info.size() > reportLimit || !file.open(QIODevice::ReadOnly))
        return std::nullopt;
    const auto bytes = file.read(reportLimit + 1);
    if (file.error() != QFile::NoError || bytes.size() > reportLimit)
        return std::nullopt;
    const auto root = QJsonDocument::fromJson(bytes).object();
    if (root.value("schemaVersion") != 1 || !root.value("receipts").isArray())
        return std::nullopt;
    Reports result;
    if (!root.value("draft").isNull()) {
        auto saved = readDraft(root.value("draft").toObject());
        if (!saved)
            return std::nullopt;
        result.draft = *saved;
    }
    result.receipts = root.value("receipts").toArray();
    if (result.receipts.size() > maxReceipts)
        return std::nullopt;
    for (const auto &entry : std::as_const(result.receipts))
        if (!validReceipt(entry.toObject()))
            return std::nullopt;
    return result;
}

bool Reports::save(const QString &path) const {
    const QFileInfo info(path);
    if (info.isSymLink() || (info.exists() && !info.isFile()))
        return false;
    if (draft.empty() && receipts.isEmpty())
        return !info.exists() || QFile::remove(path);
    QJsonValue saved = QJsonValue::Null;
    if (!draft.empty()) {
        auto json = draft.request();
        json.insert("attempted", draft.attempted);
        saved = json;
    }
    const QJsonObject root{{"schemaVersion", 1}, {"draft", saved}, {"receipts", receipts}};
    const auto bytes = QJsonDocument(root).toJson(QJsonDocument::Compact);
    QSaveFile file(path);
    return bytes.size() <= reportLimit && file.open(QIODevice::WriteOnly) &&
           file.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner) &&
           file.write(bytes) == bytes.size() && file.commit();
}

bool Reports::confirm(const QJsonObject &response) {
    if (!draft.attempted || response.value("status") != "created" || !validIssue(response))
        return false;
    const int number = response.value("issueNumber").toInt();
    const QJsonObject receipt{{"issueNumber", number},
                              {"issueUrl", issueUrl(number).toString()},
                              {"createdAt", QDateTime::currentDateTimeUtc().toString(Qt::ISODateWithMs)},
                              {"submissionId", draft.id},
                              {"kind", draft.kind},
                              {"title", draft.title}};
    for (auto i = receipts.size(); i > 0; --i)
        if (receipts.at(i - 1).toObject().value("submissionId") == draft.id)
            receipts.removeAt(i - 1);
    receipts.prepend(receipt);
    while (receipts.size() > maxReceipts)
        receipts.removeLast();
    draft = Draft{};
    return true;
}

}
