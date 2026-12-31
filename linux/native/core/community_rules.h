#pragma once

#include <QJsonArray>
#include <QJsonDocument>
#include <QSet>
#include <QString>
#include <QUrl>
#include <optional>

namespace videre::community {

inline constexpr int maxExceptions = 250;
inline constexpr int maxExceptionText = 32768;
inline constexpr int maxAuthorUrl = 2048;
inline constexpr int maxHandleLength = 64;

inline QString normalizeChannelId(const QString &input) {
    if (input.size() != 24 && input.size() != 33)
        return {};
    const auto id = input.startsWith("/channel/") ? input.mid(9) : input;
    if (id.size() != 24 || !id.startsWith("UC"))
        return {};
    for (const auto character : id) {
        if ((character < 'A' || character > 'Z') && (character < 'a' || character > 'z') &&
            (character < '0' || character > '9') && character != '-' && character != '_')
            return {};
    }
    return id;
}

inline QString normalizeChannelHandle(const QString &input) {
    if (input.isEmpty() || input.size() > 2 * maxHandleLength + 1 || !input.isValidUtf16())
        return {};
    const auto value = input.startsWith('@') ? input.mid(1) : input;
    int length = 0;
    for (const auto character : value) {
        if (character.isSpace() || character.unicode() == 0xfeff || character.unicode() < 0x20 ||
            character.unicode() == 0x7f || character == '/' || character == '@' || character == '?' ||
            character == '#' || character == '\\')
            return {};
        if (!character.isLowSurrogate() && ++length > maxHandleLength)
            return {};
    }
    const auto normalized = value.normalized(QString::NormalizationForm_C).toLower();
    if (normalized.size() > maxHandleLength && normalized.toUcs4().size() > maxHandleLength)
        return {};
    return normalized;
}

struct Author {
    QString id;
    QString handle;
};

inline Author parseAuthorUrl(const QString &input) {
    if (input.isEmpty() || input.size() > maxAuthorUrl)
        return {};
    if (input.startsWith('@'))
        return {{}, normalizeChannelHandle(input)};

    auto path = input;
    if (input.startsWith("https://", Qt::CaseInsensitive)) {
        const auto slash = input.indexOf('/', 8);
        if (slash < 0)
            return {};
        const auto host = input.mid(8, slash - 8).toLower();
        if (host != "youtube.com" && host != "www.youtube.com" && host != "m.youtube.com" &&
            host != "music.youtube.com")
            return {};
        path = input.mid(slash);
    }
    if (path.startsWith("/channel/"))
        return {normalizeChannelId(path), {}};
    if (!path.startsWith('/') || path.startsWith("//"))
        return {};
    const QUrl url(path, QUrl::StrictMode);
    if (!url.isValid())
        return {};
    const auto bytes = QByteArray::fromPercentEncoding(url.path(QUrl::FullyEncoded).toLatin1());
    if (!bytes.startsWith("/@") || !bytes.isValidUtf8())
        return {};
    return {{}, normalizeChannelHandle(QString::fromUtf8(bytes.constData() + 1, bytes.size() - 1))};
}

inline QString canonicalAuthorUrl(const QString &input) {
    const auto author = parseAuthorUrl(input);
    if (!author.id.isEmpty())
        return "/channel/" + author.id;
    if (!author.handle.isEmpty())
        return "/@" + QString::fromLatin1(QUrl::toPercentEncoding(author.handle));
    return {};
}

inline std::optional<QSet<QString>> parseExceptions(const QJsonArray &values) {
    if (values.size() > maxExceptions)
        return std::nullopt;
    QSet<QString> result;
    for (const auto &entry : values) {
        const auto value = entry.toString();
        if (value.startsWith('@')) {
            const auto handle = normalizeChannelHandle(value);
            if (handle.isEmpty() || value != '@' + handle)
                return std::nullopt;
        } else if (value.isEmpty() || value != normalizeChannelId(value)) {
            return std::nullopt;
        }
        result.insert(value);
    }
    if (QString::fromUtf8(QJsonDocument(values).toJson(QJsonDocument::Compact)).size() > maxExceptionText)
        return std::nullopt;
    return result;
}

}
