#pragma once

#include "core/app.h"
#include "engine.h"

#include <QMenu>
#include <QPointer>
#include <QRegularExpression>
#include <utility>

namespace videre {

inline Stream preferredCaption(const QList<Stream> &streams, const QString &label, const QString &language) {
    Stream exact, candidate;
    int labels = 0, languages = 0;
    for (const auto &stream : streams) {
        const bool sameLanguage = !language.isEmpty() &&
                                  stream.language.compare(language, Qt::CaseInsensitive) == 0;
        if (!label.isEmpty() && stream.label == label && (language.isEmpty() || sameLanguage)) {
            exact = stream;
            ++labels;
        }
        if (sameLanguage) {
            candidate = stream;
            ++languages;
        }
    }
    if (labels)
        return labels == 1 ? exact : Stream{};
    return languages == 1 ? candidate : Stream{};
}

class Captions final : public QObject {
public:
    explicit Captions(App &app) : store_(app.store()) {
        connect(&store_, &Store::profileAboutToChange, this, &Captions::clear);
    }

    void clear() {
        video_ = initial_ = quality_ = disabled_ = false;
        lease_.reset();
        streams_.clear();
        selected_ = {};
        local_.clear();
    }

    void begin(const Source &source) {
        clear();
        video_ = initial_ = !source.item.isAudio();
        if (video_ && source.lease) {
            lease_ = source.lease;
            streams_ = source.subtitles;
        }
    }

    void qualityChanged() { quality_ = true; }

    void loaded(Engine &engine) {
        if (!video_)
            return;
        const auto values = settings();
        engine.setSubtitleBackground(values.value("background").toBool());
        const bool first = std::exchange(initial_, false);
        const bool quality = std::exchange(quality_, false);
        if (disabled_)
            return engine.setSubtitleTrack(0);
        if (quality && !local_.isEmpty())
            return engine.addSubtitle(local_);
        if (lease_.expired())
            return;
        if (first && values.value("remember").toBool())
            selected_ = preferredCaption(streams_, values.value("label").toString(),
                                         values.value("language").toString());
        if ((first || quality) && !selected_.url.isEmpty())
            engine.addSubtitle(selected_.url);
    }

    void off(Engine &engine) {
        chooseTrack(0, engine);
        saveSelection();
    }

    void chooseTrack(int id, Engine &engine) {
        selected_ = {};
        local_.clear();
        disabled_ = id == 0;
        engine.setSubtitleTrack(id);
    }

    void select(const Stream &stream, Engine &engine) {
        if (lease_.expired() || stream.url.isEmpty())
            return;
        for (const auto &approved : std::as_const(streams_)) {
            if (approved.url != stream.url)
                continue;
            selected_ = approved;
            disabled_ = false;
            local_.clear();
            saveSelection();
            engine.addSubtitle(approved.url);
            return;
        }
    }

    void local(const QUrl &url, Engine &engine) {
        if (!video_ || !url.isLocalFile() || !url.authority().isEmpty())
            return;
        local_ = url;
        selected_ = {};
        disabled_ = false;
        engine.addSubtitle(url);
    }

    void addPreferences(QMenu *menu, Engine &engine) {
        const auto values = settings();
        auto *language = menu->addAction(tr("Remember subtitle language"));
        language->setObjectName("rememberSubtitleLanguage");
        language->setCheckable(true);
        language->setChecked(values.value("remember").toBool());
        const auto profile = store_.profileId();
        connect(language, &QAction::triggered, this, [this, profile](bool checked) {
            if (profile != store_.profileId())
                return;
            auto values = settings();
            values.insert("remember", checked);
            remember(values);
        });
        auto *background = menu->addAction(tr("Black subtitle background"));
        background->setObjectName("subtitleBackground");
        background->setCheckable(true);
        background->setChecked(values.value("background").toBool());
        connect(background, &QAction::triggered, this, [this, profile, player = QPointer<Engine>(&engine)](bool checked) {
            if (profile != store_.profileId())
                return;
            auto values = settings();
            values.insert("background", checked);
            store_.setSetting("playbackCaptions", values);
            if (player)
                player->setSubtitleBackground(checked);
        });
    }

private:
    QVariantMap settings() const { return store_.setting("playbackCaptions").toMap(); }

    void saveSelection() {
        const auto values = settings();
        if (values.value("remember").toBool())
            remember(values);
    }

    void remember(QVariantMap values) {
        values.remove("label");
        values.remove("language");
        if (values.value("remember").toBool()) {
            static const QRegularExpression tag(QStringLiteral(R"(\A[A-Za-z0-9-]{1,35}\z)"));
            if (tag.match(selected_.language).hasMatch())
                values.insert("language", selected_.language);
            const auto &label = selected_.label;
            if (!label.isEmpty() && label.size() <= 128 && !label.contains('/') &&
                !label.contains('\\') && !label.contains(':'))
                values.insert("label", label);
        }
        store_.setSetting("playbackCaptions", values);
    }

    Store &store_;
    std::weak_ptr<void> lease_;
    QList<Stream> streams_;
    Stream selected_;
    QUrl local_;
    bool video_ = false;
    bool initial_ = false;
    bool quality_ = false;
    bool disabled_ = false;
};

}
