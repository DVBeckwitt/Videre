#include "VideoFilters.h"

#include <QJsonArray>
#include <QJsonDocument>

namespace videre {
namespace {

QStringView channelId(QStringView id) {
    constexpr auto prefix = u"/channel/";
    return id.startsWith(prefix) ? id.sliced(QStringView(prefix).size()) : id;
}

int clockSeconds(const QJsonValue &value, const QTime &fallback) {
    if (!value.isString())
        return -1;
    const auto text = value.toString();
    const auto time = text.isEmpty() ? fallback : QTime::fromString(text, "HH:mm:ss");
    if (!time.isValid() || (!text.isEmpty() && text.size() != 8))
        return -1;
    return time.msecsSinceStartOfDay() / 1000;
}

}

VideoFilters::VideoFilters(const Items &filters) {
    for (const auto &item : filters) {
        const auto data = QJsonDocument::fromJson(item.extra.value("text").toString().toUtf8()).object();
        Rule rule;
        rule.start = clockSeconds(data.value("startTime"), QTime(0, 0));
        rule.end = clockSeconds(data.value("endTime"), QTime(23, 59, 59));
        if (rule.start < 0 || rule.end < rule.start || !data.value("daysOfWeek").isArray())
            continue;
        const auto days = data.value("daysOfWeek").toArray();
        if (days.isEmpty())
            rule.days.set();
        for (const auto day : days) {
            const auto number = day.toInt();
            if (number < 1 || number > 7) {
                rule.days.reset();
                break;
            }
            rule.days.set(number - 1);
        }
        if (rule.days.none())
            continue;
        rule.hideFromFeed = data.value("hideFromFeed").toBool();
        const auto channel = data.value("channelId");
        if (channel.isString())
            rule.channel = channelId(channel.toString()).toString();
        else if (!channel.isUndefined() && !channel.isNull())
            continue;
        if (rule.channel && data.value("filterAll").toBool()) {
            rules_.append(rule);
            continue;
        }
        const auto type = data.value("type").toString(data.value("dbType").toString());
        const auto operation = data.value("operation").toString(data.value("dbOperation").toString());
        const auto value = data.value("value");
        if (!value.isString() && !value.isNull() && !value.isUndefined())
            continue;
        if (type == "length") {
            if (operation != "lowerThan" && operation != "higherThan")
                continue;
            bool valid;
            rule.seconds = value.toString("0").toLongLong(&valid);
            if (!valid)
                continue;
            rule.target = Target::Duration;
            rule.longer = operation == "higherThan";
        } else {
            if ((type != "title" && type != "channelName") ||
                (operation != "contain" && operation != "notContain"))
                continue;
            rule.target = type == "title" ? Target::Title : Target::Author;
            rule.negate = operation == "notContain";
            // Bound per-row backtracking and nesting for imported expressions.
            const auto pattern = QStringLiteral("(*LIMIT_MATCH=100000)(*LIMIT_DEPTH=512)") + value.toString();
            rule.expression = QRegularExpression(pattern, QRegularExpression::CaseInsensitiveOption);
            if (!rule.expression.isValid())
                continue;
        }
        rules_.append(rule);
    }
}

bool VideoFilters::Rule::matches(const MediaItem &video) const {
    if (channel && *channel != channelId(video.authorId))
        return false;
    if (target == Target::Channel)
        return true;
    if (target == Target::Duration) {
        if (video.durationMs <= 0)
            return false;
        const auto length = video.durationMs / 1000;
        return longer ? length > seconds : length < seconds;
    }
    if (target == Target::Author && video.author.isNull())
        return true;
    const auto match = expression.match(target == Target::Title ? video.title : video.author);
    return match.isValid() && match.hasMatch() != negate;
}

VideoFilters::Visibility VideoFilters::visibility(const MediaItem &video, const QDateTime &now) const {
    if (rules_.isEmpty() || !now.isValid())
        return Visibility::Show;
    const int day = now.date().dayOfWeek() - 1;
    const int second = now.time().msecsSinceStartOfDay() / 1000;
    auto result = Visibility::Show;
    for (const auto &rule : rules_) {
        if (!rule.days[day] || second < rule.start || second > rule.end)
            continue;
        if ((result == Visibility::Mask && !rule.hideFromFeed) || !rule.matches(video))
            continue;
        if (rule.hideFromFeed)
            return Visibility::Hide;
        result = Visibility::Mask;
    }
    return result;
}

}
