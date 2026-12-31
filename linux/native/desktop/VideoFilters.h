#pragma once

#include "core/models.h"
#include <QDateTime>
#include <QRegularExpression>
#include <bitset>
#include <optional>

namespace videre {

class VideoFilters final {
public:
    explicit VideoFilters(const Items &filters);
    enum class Visibility { Show, Mask, Hide };
    Visibility visibility(const MediaItem &video, const QDateTime &now = QDateTime::currentDateTime()) const;

private:
    enum class Target { Channel, Title, Author, Duration };
    struct Rule {
        Target target = Target::Channel;
        std::optional<QString> channel;
        std::bitset<7> days;
        int start;
        int end;
        bool hideFromFeed;
        bool negate = false;
        bool longer = false;
        qint64 seconds = 0;
        QRegularExpression expression;
        bool matches(const MediaItem &video) const;
    };
    QList<Rule> rules_;
};

}
