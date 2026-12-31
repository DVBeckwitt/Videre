#pragma once

#include "core/app.h"

#include <QJsonArray>
#include <QMap>
#include <QRegularExpression>
#include <QStringList>
#include <algorithm>
#include <optional>
#include <utility>

namespace videre {

enum class SponsorPolicy { Off, Prompt, Skip };

struct SponsorCategory {
    QString id;
    QString title;
    QString description;
};

inline const QList<SponsorCategory> &sponsorCategories() {
    static const QList<SponsorCategory> categories{
        {"sponsor", QObject::tr("Sponsor"), QObject::tr("Paid promotions, referrals and advertisements.")},
        {"selfpromo", QObject::tr("Self-promotion"),
         QObject::tr("Unpaid promotions, merchandise and donation requests.")},
        {"interaction", QObject::tr("Interaction reminders"),
         QObject::tr("Requests to like, subscribe or follow.")},
        {"intro", QObject::tr("Intro or intermission"),
         QObject::tr("Opening animations, pauses and repeated transitions.")},
        {"outro", QObject::tr("Credits and end cards"), QObject::tr("Closing credits and end screens.")},
        {"preview", QObject::tr("Preview or recap"),
         QObject::tr("Clips repeated elsewhere in the video or series.")},
        {"music_offtopic", QObject::tr("Non-music sections"),
         QObject::tr("Scenes without music in music videos.")},
        {"filler", QObject::tr("Filler"), QObject::tr("Tangents and jokes unrelated to the main topic.")}};
    return categories;
}

inline SponsorPolicy defaultSponsorPolicy(const QString &id) {
    return id == "sponsor" || id == "music_offtopic" ? SponsorPolicy::Skip : SponsorPolicy::Off;
}

inline QMap<QString, SponsorPolicy> sponsorPolicies(const Store &store) {
    const auto savedPolicies = store.setting("sponsorBlockPolicies", QVariantMap{});
    const auto settings = savedPolicies.toMap();
    QMap<QString, SponsorPolicy> policies;
    for (const auto &category : sponsorCategories()) {
        const auto saved = settings.constFind(category.id);
        auto policy = SponsorPolicy::Off;
        if (saved == settings.cend()) {
            if (savedPolicies.canConvert<QVariantMap>())
                policy = defaultSponsorPolicy(category.id);
        } else if (saved->toString() == "skip") {
            policy = SponsorPolicy::Skip;
        } else if (saved->toString() == "prompt") {
            policy = SponsorPolicy::Prompt;
        }
        policies.insert(category.id, policy);
    }
    return policies;
}

inline SponsorPolicy sponsorPolicy(const Store &store, const QString &id) {
    return sponsorPolicies(store).value(id, SponsorPolicy::Off);
}

inline void setSponsorPolicies(Store &store, const QMap<QString, SponsorPolicy> &policies) {
    QVariantMap settings;
    for (const auto &category : sponsorCategories()) {
        const auto fallback = defaultSponsorPolicy(category.id);
        const auto policy = policies.value(category.id, fallback);
        if (policy != fallback)
            settings.insert(category.id, policy == SponsorPolicy::Skip ? "skip"
                                         : policy == SponsorPolicy::Prompt ? "prompt"
                                                                           : "off");
    }
    store.setSetting("sponsorBlockPolicies", settings);
}

inline void setSponsorPolicy(Store &store, const QString &id, SponsorPolicy policy) {
    auto policies = sponsorPolicies(store);
    if (policies.contains(id) && policies.value(id) != policy) {
        policies[id] = policy;
        setSponsorPolicies(store, policies);
    }
}

struct SponsorAction {
    SponsorPolicy policy = SponsorPolicy::Off;
    QString title;
    qint64 startMs = -1;
    qint64 endMs = -1;
    quint64 generation = 0;
};

class SponsorSegments final : public QObject {
public:
    explicit SponsorSegments(App &app) : app_(app) {
        connect(&app_.store(), &Store::profileAboutToChange, this, &SponsorSegments::clear);
        connect(&app_.store(), &Store::settingChanged, this, [this](const QString &key) {
            if (key == "sponsorBlock" || key == "incognito" || key == "sponsorBlockPolicies")
                refresh();
        });
        connect(&app_, &App::queryFinished, this, [this](quint64 id, const Result &result) {
            if (!id || id != request_)
                return;
            request_ = 0;
            if (!result.error.isEmpty()) {
                if (selection() == selected_)
                    app_.notice(result.error);
                return;
            }
            entries_ = result.extra["segments"].toArray();
            rebuild();
        });
    }

    void load(const Source &source) {
        clear();
        static const QRegularExpression videoId(R"(\A[A-Za-z0-9_-]{11}\z)");
        const auto &item = source.item;
        if (!source.lease || !item.isPublic || item.live ||
            (item.kind != Kind::Video && item.kind != Kind::Song) || !videoId.match(item.id).hasMatch())
            return;
        id_ = item.id;
        durationMs_ = item.durationMs;
        refresh();
    }

    void clear() {
        id_.clear();
        durationMs_ = 0;
        refresh();
    }

    void seeked() {
        skippedThrough_ = lastPrompt_ = -1;
        replay_ = {};
        replayEntered_ = false;
    }

    bool valid(const SponsorAction &action) const {
        return action.generation == generation_ && action.policy != SponsorPolicy::Off &&
               action.startMs >= 0 && action.endMs > action.startMs;
    }

    bool active(const SponsorAction &action, qint64 position) const {
        return valid(action) && position >= action.startMs && position < action.endMs;
    }

    void allowOnce(const SponsorAction &action) {
        if (valid(action)) {
            replay_ = action;
            replayEntered_ = false;
        }
    }

    SponsorAction actionAt(qint64 position, qint64 duration) {
        if (active(replay_, position)) {
            replayEntered_ = true;
            return {};
        }
        if (replayEntered_)
            seeked();
        if (position < skippedThrough_)
            return {};
        if (const auto *skip = find(skips_, position, duration)) {
            skippedThrough_ = skip->endMs;
            lastPrompt_ = -1;
            return *skip;
        }
        const auto *prompt = find(prompts_, position, duration);
        if (!prompt) {
            lastPrompt_ = -1;
            return {};
        }
        if (lastPrompt_ == prompt->endMs)
            return {};
        lastPrompt_ = prompt->endMs;
        return *prompt;
    }

private:
    static const SponsorAction *find(const QList<SponsorAction> &ranges, qint64 position, qint64 duration) {
        const auto it = std::lower_bound(ranges.cbegin(), ranges.cend(), position,
            [](const SponsorAction &range, qint64 pos) { return range.endMs <= pos; });
        if (it == ranges.cend() || it->startMs > position || it->endMs > duration)
            return nullptr;
        return &*it;
    }

    QJsonArray selection() {
        QJsonArray selected;
        const auto &store = app_.store();
        if (!id_.isEmpty() && store.setting("sponsorBlock", false).toBool() &&
            !store.setting("incognito", false).toBool()) {
            policies_ = sponsorPolicies(store);
            for (const auto &category : sponsorCategories())
                if (policies_.value(category.id) != SponsorPolicy::Off)
                    selected.append(category.id);
        }
        return selected;
    }

    void refresh() {
        ++generation_;
        seeked();
        skips_.clear();
        prompts_.clear();
        const auto selected = selection();
        if (selected == selected_ && !selected.isEmpty() && (entries_ || request_)) {
            rebuild();
            return;
        }
        if (request_)
            app_.cancel(std::exchange(request_, 0));
        entries_.reset();
        selected_ = selected;
        if (selected.isEmpty())
            return;
        Query query;
        query.type = QueryType::SponsorSegments;
        query.id = id_;
        query.options.insert("categories", selected);
        if (durationMs_ > 0)
            query.options.insert("durationMs", durationMs_);
        request_ = app_.query(query);
    }

    void rebuild() {
        if (!entries_)
            return;
        for (const auto &value : std::as_const(*entries_)) {
            const auto row = value.toObject();
            const auto start = row.value("startMs").toInteger(-1);
            const auto end = row.value("endMs").toInteger(-1);
            const auto id = row.value("category").toString();
            const auto policy = policies_.value(id, SponsorPolicy::Off);
            if (policy == SponsorPolicy::Off || start < 0 || end <= start ||
                (durationMs_ > 0 && end > durationMs_) ||
                (row.contains("actionType") && row.value("actionType") != "skip"))
                continue;
            auto &ranges = policy == SponsorPolicy::Skip ? skips_ : prompts_;
            ranges.append({policy, id, start, end, generation_});
        }
        merge(skips_);
        merge(prompts_);
    }

    static void merge(QList<SponsorAction> &ranges) {
        std::sort(ranges.begin(), ranges.end(), [](const auto &a, const auto &b) {
            return a.startMs < b.startMs;
        });
        QList<SponsorAction> merged;
        QStringList ids;
        for (const auto &range : std::as_const(ranges)) {
            if (merged.isEmpty() || range.startMs > merged.last().endMs) {
                merged.append(range);
                ids.clear();
            } else {
                merged.last().endMs = qMax(merged.last().endMs, range.endMs);
            }
            if (ids.contains(range.title))
                continue;
            ids.append(range.title);
            QStringList labels;
            for (const auto &category : sponsorCategories())
                if (ids.contains(category.id))
                    labels.append(category.title);
            merged.last().title = labels.join(", ");
        }
        ranges = std::move(merged);
    }

    App &app_;
    QString id_;
    qint64 durationMs_ = 0;
    quint64 generation_ = 0;
    quint64 request_ = 0;
    QMap<QString, SponsorPolicy> policies_;
    QJsonArray selected_;
    std::optional<QJsonArray> entries_;
    QList<SponsorAction> skips_;
    QList<SponsorAction> prompts_;
    qint64 skippedThrough_ = -1;
    qint64 lastPrompt_ = -1;
    SponsorAction replay_;
    bool replayEntered_ = false;
};

} // namespace videre
