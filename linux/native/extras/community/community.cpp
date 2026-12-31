#include "community.h"
#include "core/community.h"
#include "settings.h"

#include <QApplication>
#include <QDialog>
#include <QDialogButtonBox>
#include <QLabel>
#include <QPointer>
#include <QPushButton>
#include <QScopedValueRollback>
#include <QVBoxLayout>
#include <stdexcept>

namespace videre::community {
namespace {

QString actionName(Action action) {
    switch (action) {
    case Action::Off:
        return "off";
    case Action::Label:
        return "label";
    case Action::Hide:
        return "hide";
    }
    return {};
}

Action savedAction(const QVariant &value) {
    const auto name = value.toString();
    return name == "label" ? Action::Label : name == "hide" ? Action::Hide : Action::Off;
}

QString exceptionsKey(List source) {
    return source == List::Aislist ? "community-exceptions-aislist" : "community-exceptions-aimusic";
}

QSet<QString> savedExceptions(const Store &store, List source) {
    const auto values = QJsonValue::fromVariant(store.setting(exceptionsKey(source)));
    if (!values.isArray())
        return {};
    return parseExceptions(values.toArray()).value_or(QSet<QString>{});
}

QString label(const Match &match) {
    if (match.source == List::Aimusic)
        return QObject::tr("Listed by Flow AI music");
    return match.warning ? QObject::tr("Warning from AiSList") : QObject::tr("Listed by AiSList");
}

void showMatches(Community &service, const MediaItem &item, bool music) {
    const auto matches = service.matches(item, music);
    if (matches.isEmpty())
        return;
    auto *dialog = new QDialog(QApplication::activeWindow());
    dialog->setObjectName("communityMatches");
    dialog->setWindowTitle(QObject::tr("AI content filters"));
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    auto *layout = new QVBoxLayout(dialog);
    auto *failure = new QLabel(
        QObject::tr("Could not save the exception. Each list allows up to %1 channels.").arg(maxExceptions));
    failure->setWordWrap(true);
    failure->hide();
    for (const auto &match : matches) {
        auto *text = new QLabel(label(match) + "\n" + match.identity);
        text->setTextFormat(Qt::PlainText);
        text->setWordWrap(true);
        layout->addWidget(text);
        const bool video = match.source == List::Aislist;
        auto *allow =
            new QPushButton(video ? QObject::tr("Allow on AiSList") : QObject::tr("Allow on Flow AI music"));
        allow->setObjectName(video ? "aislistAllow" : "aimusicAllow");
        allow->setAutoDefault(false);
        layout->addWidget(allow);
        QObject::connect(allow, &QPushButton::clicked, dialog, [&service, dialog, match, failure] {
            if (dialog->isVisible() && !service.addException(match.source, match.identity))
                failure->show();
        });
    }
    layout->addWidget(failure);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close);
    layout->addWidget(buttons);
    QObject::connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    QObject::connect(&service, &Community::filtersChanged, dialog, &QDialog::reject);
    QObject::connect(&service, &QObject::destroyed, dialog, &QDialog::reject);
    dialog->show();
}

}

Community::Community(Store &store, QObject *parent, QNetworkAccessManager *manager, Feeds::Verifier verifier)
    : QObject(parent), store_(store), feeds_(store, nullptr, manager, std::move(verifier)) {
    connect(&feeds_, &Feeds::changed, this, [this](List source) {
        const auto snapshot = feeds_.snapshot(source);
        auto &version = source == List::Aislist ? youtubeVersion_ : musicVersion_;
        const qint64 current = snapshot ? snapshot->version : 0;
        if (feeds_.busy(source) || !enabled(source))
            (source == List::Aislist ? youtubeFailed_ : musicFailed_) = false;
        if (version != current) {
            version = current;
            matcher_.setSnapshot(source, snapshot.value_or(Snapshot{}));
            if (!updating_)
                emit filtersChanged();
        }
        if (!updating_)
            emit changed();
    });
    connect(&feeds_, &Feeds::failed, this, [this](List source) {
        (source == List::Aislist ? youtubeFailed_ : musicFailed_) = true;
        emit changed();
    });
    connect(&store_, &Store::profileAboutToChange, this, [this] {
        profile_.clear();
        matcher_ = {};
        youtubeVersion_ = musicVersion_ = 0;
        youtubeFailed_ = musicFailed_ = false;
        emit filtersChanged();
    });
    connect(&store_, &Store::profileChanged, this, &Community::reload);
    connect(&store_, &Store::settingChanged, this, [this](const QString &key) {
        if (key == "incognito" && (enabled(List::Aislist) || enabled(List::Aimusic))) {
            matcher_.clearAliases();
            emit filtersChanged();
        }
        if (!updating_ && key.startsWith("community-"))
            reload();
    });
    reload();
}

void Community::reload() {
    profile_ = store_.profileId();
    auto &rules = matcher_.rules;
    const auto settings = store_.setting("community-actions").toMap();
    rules.youtubeBlock = savedAction(settings.value("youtubeBlock"));
    rules.youtubeWarn = savedAction(settings.value("youtubeWarn"));
    rules.music = savedAction(settings.value("music"));
    rules.youtubeExceptions = savedExceptions(store_, List::Aislist);
    rules.musicExceptions = savedExceptions(store_, List::Aimusic);
    if (!enabled(List::Aislist) && !enabled(List::Aimusic))
        matcher_.clearAliases();
    {
        QScopedValueRollback guard(updating_, true);
        for (const auto source : {List::Aislist, List::Aimusic})
            feeds_.setEnabled(source, enabled(source));
    }
    emit filtersChanged();
    emit changed();
}

Action Community::action(Rule rule) const {
    switch (rule) {
    case Rule::YoutubeBlock:
        return matcher_.rules.youtubeBlock;
    case Rule::YoutubeWarn:
        return matcher_.rules.youtubeWarn;
    case Rule::Music:
        return matcher_.rules.music;
    }
    return Action::Off;
}

bool Community::saveActions(const Rules &rules) {
    if (profile_ != store_.profileId())
        return false;
    const QVariantMap settings{{"youtubeBlock", actionName(rules.youtubeBlock)},
                               {"youtubeWarn", actionName(rules.youtubeWarn)},
                               {"music", actionName(rules.music)}};
    try {
        store_.setSetting("community-actions", settings);
        return true;
    } catch (const std::runtime_error &) {
        return false;
    }
}

bool Community::setAction(Rule rule, Action next) {
    if (actionName(next).isEmpty())
        return false;
    auto rules = matcher_.rules;
    switch (rule) {
    case Rule::YoutubeBlock:
        rules.youtubeBlock = next;
        break;
    case Rule::YoutubeWarn:
        rules.youtubeWarn = next;
        break;
    case Rule::Music:
        rules.music = next;
        break;
    default:
        return false;
    }
    return saveActions(rules);
}

bool Community::useRecommended() {
    auto rules = matcher_.rules;
    rules.youtubeBlock = Action::Hide;
    rules.youtubeWarn = Action::Label;
    return saveActions(rules);
}

bool Community::enabled(List source) const {
    return matcher_.rules.enabled(source);
}

Status Community::status(List source) const {
    const auto snapshot = feeds_.snapshot(source);
    return {feeds_.busy(source), source == List::Aislist ? youtubeFailed_ : musicFailed_,
            snapshot.has_value(), snapshot ? snapshot->checkedAt.toMSecsSinceEpoch() : 0,
            snapshot ? snapshot->version : 0};
}

QStringList Community::exceptions(List source) const {
    const auto &rules = matcher_.rules;
    auto values = (source == List::Aislist ? rules.youtubeExceptions : rules.musicExceptions).values();
    values.sort();
    return values;
}

bool Community::updateExceptions(List source, const QStringList &values) {
    if (profile_ != store_.profileId() || !parseExceptions(QJsonArray::fromStringList(values)))
        return false;
    try {
        store_.setSetting(exceptionsKey(source), values);
        return true;
    } catch (const std::runtime_error &) {
        return false;
    }
}

bool Community::addException(List source, const QString &identity) {
    auto values = exceptions(source);
    if (values.contains(identity))
        return true;
    values.append(identity);
    values.sort();
    return updateExceptions(source, values);
}

bool Community::removeException(List source, const QString &identity) {
    auto values = exceptions(source);
    return values.removeOne(identity) && updateExceptions(source, values);
}

void Community::refresh(List source) {
    if (enabled(source) && !store_.setting("incognito").toBool())
        feeds_.refresh(source, true);
}

QList<Match> Community::matches(const MediaItem &item, bool music) {
    return matcher_.match(item, music);
}

void Community::attach(App &app) {
    auto &services = CommunityServices::forApp(app);
    const auto sync = [this, &services] {
        if (!enabled(List::Aislist) && !enabled(List::Aimusic)) {
            services.lookup = {};
        } else {
            services.lookup = [this](const MediaItem &item, bool music) {
                CommunityView view;
                const auto results = matches(item, music);
                for (const auto &match : results) {
                    view.hidden |= match.action == Action::Hide;
                    view.labels.append(label(match));
                }
                return view;
            };
        }
        emit services.changed();
    };
    connect(this, &Community::filtersChanged, &services, sync);
    connect(this, &QObject::destroyed, &services, [&services] { services.lookup = {}; });
    connect(&services, &CommunityServices::settingsRequested, this,
            [this, &app, dialog = QPointer<QDialog>{}]() mutable {
                if (!dialog || !dialog->isVisible()) {
                    dialog = openSettings(app, *this);
                    return;
                }
                dialog->raise();
                dialog->activateWindow();
            });
    connect(&services, &CommunityServices::itemSettingsRequested, this,
            [this](const MediaItem &item, bool music) { showMatches(*this, item, music); });
    sync();
}

}

namespace videre {

void installCommunity(App &app) {
    auto *service = new community::Community(app.store(), &app);
    service->attach(app);
}

}
