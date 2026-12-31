#pragma once

#include <QJsonObject>
#include <QMap>
#include <QUrl>
#include <optional>

namespace videre::sync {

constexpr qsizetype maxDocumentBytes = 8 * 1024 * 1024;
constexpr qsizetype maxItems = 10000;
constexpr qint64 maxDurationMs = 7 * 24 * 60 * 60 * 1000;

enum class Intent { Position, Completed, Reset };

struct Point {
    qint64 position = 0;
    qint64 duration = 0;
    Intent intent = Intent::Position;
    QMap<QString, qint64> revision;
    bool operator==(const Point &) const = default;
    bool samePosition(const Point &other) const;
    bool includes(const Point &other) const;
    bool matches(qint64 durationMs) const;
    QJsonObject encode() const;
    static std::optional<Point> decode(const QJsonObject &data);
};

using Alternatives = QList<Point>;
using Document = QMap<QString, Alternatives>;

std::optional<Document> decode(const QByteArray &bytes);
std::optional<QByteArray> encode(const Document &document);
std::optional<Document> merge(const Document &local, const Document &incoming);
std::optional<Point> resume(const Alternatives &points, qint64 durationMs,
                            const std::optional<Point> &base = {});
bool insert(Alternatives &points, const Point &point);
bool conflict(const Alternatives &points);
bool validKey(const QString &key);
bool equivalent(const Document &left, const Document &right);

struct Pairing {
    QString collection;
    QByteArray key;
    static std::optional<Pairing> create();
    static std::optional<Pairing> parse(const QString &encoded);
    QString value() const;
    std::optional<QByteArray> seal(const QByteArray &plain) const;
    std::optional<QByteArray> open(const QByteArray &bytes) const;
};

struct Config {
    QUrl directory;
    QString user;
    QString password;
    Pairing pairing;
    static std::optional<Config> parse(const QJsonObject &object);
    QJsonObject encode() const;
    QUrl document() const;
};

}
