#pragma once

#include "core/models.h"
#include <optional>

namespace videre::mixes {

constexpr int maxSongs = 10000;
constexpr int maxRuleSeconds = 7 * 24 * 60 * 60;

QString folded(const QString &text);
bool validName(const QString &name, int maxLength = 120);

struct Rule {
    enum class Order { Saved, Title, Artist, Album, Duration };
    QString name;
    QString title;
    QString artist;
    QString album;
    int minimum = -1;
    int maximum = -1;
    int rating = 0;
    int limit = 0;
    Order order = Order::Saved;
    bool descending = false;

    bool valid() const;
    MediaItem toRow(const QString &id) const;
    static std::optional<Rule> fromRow(const MediaItem &row);
    Items resolve(const Items &bookmarks, const QMap<QString, int> &ratings) const;
    bool operator==(const Rule &) const = default;
};

bool validFolder(const QString &folder);

}
