#include "Subscriptions.h"
#include "Catalog.h"
#include "core/durable.h"
#include "platform/notification_target.h"
#include "recommendations/learning.h"

#include <QComboBox>
#include <QDateTime>
#include <QDialog>
#include <QDialogButtonBox>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QMenu>
#include <QMessageBox>
#include <QPushButton>
#include <QRegularExpression>
#include <QUuid>
#include <QVBoxLayout>
#include <algorithm>
#include <utility>

namespace videre {

namespace {

constexpr int concurrentChannels = 4;
constexpr int pageSize = 50;

QSet<QString> channelIds(const MediaItem &group) {
    QSet<QString> ids;
    const auto members = group.extra.value("channelIds").toArray();
    for (const auto &member : members) {
        if (!member.toString().isEmpty())
            ids.insert(member.toString());
    }
    return ids;
}

Items subscriptions(const Store &store) {
    Items channels;
    QHash<QString, qsizetype> indices;
    static const QRegularExpression identifier(R"(\A[A-Za-z0-9_-]{1,128}\z)");
    const auto rows = store.items("subscriptions");
    for (const auto &row : rows) {
        if ((row.kind != Kind::Channel && row.kind != Kind::Artist) || !identifier.match(row.id).hasMatch())
            continue;
        if (const auto it = indices.constFind(row.id); it != indices.cend()) {
            auto &existing = channels[*it];
            if (restrictedPlaybackOrigin(row) && existing.instanceId != row.instanceId)
                existing.instanceId = restrictedPlaybackOrigin(existing) ? QString{} : row.instanceId;
            preserveOrigin(existing, row);
            continue;
        }
        indices.insert(row.id, channels.size());
        channels.append(row);
    }
    return channels;
}

}

MediaItem creatorFor(const MediaItem &item) {
    MediaItem creator;
    creator.kind = item.isAudio() ? Kind::Artist : Kind::Channel;
    creator.id = item.authorId;
    creator.title = item.author.isEmpty() ? item.authorId : item.author;
    creator.instanceId = item.instanceId;
    creator.isPublic = item.isPublic && (item.kind == Kind::Video || item.kind == Kind::Song)
        && item.url.isEmpty() && !preferences::restrictedSuggestion(item);
    preserveOrigin(creator, item);
    return creator;
}

Subscriptions::Subscriptions(App &app, Catalog *view) : QObject(view), app_(app), view_(view) {
    connect(&app_, &App::queryFinished, this, &Subscriptions::receive);
    connect(&app_.store(), &Store::profileAboutToChange, this, [this] {
        if (editor_)
            editor_->reject();
        if (!profile_.isEmpty()) {
            cancel();
            view_->setPage({}, {}, {});
        }
    });
    auto invalidate = [this] {
        if (!profile_.isEmpty()) {
            cancel();
            view_->setMessage(tr("On-device feed"), tr("The feed changed. Refresh to see the latest videos."), true);
        }
    };
    connect(&app_.store(), &Store::instancesChanged, this, invalidate);
    connect(&app_.store(), &Store::settingChanged, this, [invalidate](const QString &key) {
        if (key == "discoveryCache" || key == "incognito")
            invalidate();
    });
    connect(&app_.store(), &Store::collectionChanged, this, [invalidate](const QString &collection) {
        if (collection == "subscriptions" || collection == "subscriptionGroups")
            invalidate();
    });
}

Subscriptions::~Subscriptions() {
    cancel();
}

QList<QPair<QString, QString>> Subscriptions::groups(const Store &store) {
    QList<QPair<QString, QString>> choices = {{"", tr("All subscriptions")}, {"ungrouped", tr("Ungrouped")}};
    const auto saved = store.items("subscriptionGroups");
    for (const auto &group : saved) {
        if (!group.id.isEmpty() && group.id != "ungrouped" && !group.title.isEmpty())
            choices.append({group.id, group.title});
    }
    return choices;
}

void Subscriptions::addNotificationAction(QMenu &menu, App &app, const MediaItem &item) {
    const auto target = notificationTarget(app.store(), item);
    if (!target)
        return;
    auto *action = menu.addAction(tr("Notify about new videos"));
    action->setCheckable(true);
    action->setChecked(notificationEnabled(app.store(), *target));
    connect(action, &QAction::triggered, &app, [&app, target, profile = app.store().profileId()](bool enabled) {
        if (app.store().profileId() != profile)
            return;
        try {
            if (!setNotificationEnabled(app.store(), *target, enabled))
                app.notice(tr("The selected instance or privacy setting changed. Reopen the menu and try again."));
        } catch (const std::exception &error) {
            app.notice(tr("Could not change notifications. %1").arg(QString::fromUtf8(error.what())));
        }
    });
}

void Subscriptions::manage() {
    if (editor_) {
        editor_->raise();
        editor_->activateWindow();
        return;
    }
    auto *dialog = new QDialog(view_);
    editor_ = dialog;
    connect(dialog, &QDialog::finished, this, [this] { editor_.clear(); });
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    dialog->setWindowTitle(tr("Subscription groups"));
    dialog->resize(440, 460);
    auto *layout = new QVBoxLayout(dialog);
    auto *groups = new QComboBox;
    groups->setAccessibleName(tr("Subscription group"));
    groups->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
    groups->addItem(tr("New group"));
    const auto saved = app_.store().items("subscriptionGroups");
    for (const auto &group : saved)
        groups->addItem(group.title, group.id);
    layout->addWidget(groups);
    auto *name = new QLineEdit;
    name->setPlaceholderText(tr("Group name"));
    name->setAccessibleName(name->placeholderText());
    layout->addWidget(name);
    auto *filter = new QLineEdit;
    filter->setPlaceholderText(tr("Find a channel"));
    filter->setAccessibleName(filter->placeholderText());
    layout->addWidget(filter);
    auto *members = new QListWidget;
    members->setAccessibleName(tr("On-device subscriptions"));
    layout->addWidget(members);
    auto *error = new QLabel;
    error->setWordWrap(true);
    error->setTextFormat(Qt::PlainText);
    error->hide();
    layout->addWidget(error);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Save | QDialogButtonBox::Cancel);
    auto *remove = buttons->addButton(tr("Delete group"), QDialogButtonBox::DestructiveRole);
    layout->addWidget(buttons);
    const auto profile = app_.store().profileId();
    const auto channels = subscriptions(app_.store());
    const auto select = [=](int index) {
        const auto group = saved.value(index - 1);
        remove->setVisible(index > 0);
        error->hide();
        name->setText(group.title);
        filter->clear();
        members->clear();
        auto ids = channelIds(group);
        const auto add = [members](const QString &id, const QString &title, bool selected) {
            auto *row = new QListWidgetItem(title, members);
            row->setData(Qt::UserRole, id);
            row->setCheckState(selected ? Qt::Checked : Qt::Unchecked);
        };
        for (const auto &channel : channels)
            add(channel.id, channel.title.isEmpty() ? channel.id : channel.title, ids.remove(channel.id));
        for (const auto &id : std::as_const(ids))
            add(id, tr("%1 (not subscribed)").arg(id), true);
    };
    connect(filter, &QLineEdit::textChanged, dialog, [members](const QString &text) {
        for (int i = 0; i < members->count(); ++i) {
            auto *row = members->item(i);
            row->setHidden(!row->text().contains(text, Qt::CaseInsensitive));
        }
    });
    connect(groups, &QComboBox::currentIndexChanged, dialog, select);
    auto *save = buttons->button(QDialogButtonBox::Save);
    save->setEnabled(false);
    connect(name, &QLineEdit::textChanged, dialog, [save](const QString &text) {
        save->setEnabled(!text.trimmed().isEmpty());
    });
    const auto commit = [=, this](bool deleting) {
        if (!dialog->isVisible() || app_.store().profileId() != profile)
            return;
        const auto title = name->text().trimmed();
        auto group = saved.value(groups->currentIndex() - 1);
        try {
            if (deleting) {
                app_.store().remove("subscriptionGroups", group);
            } else {
                if (title.isEmpty())
                    return;
                for (const auto &entry : Subscriptions::groups(app_.store())) {
                    if ((group.id.isEmpty() || entry.first != group.id) && !title.compare(entry.second, Qt::CaseInsensitive)) {
                        error->setText(tr("Choose a different group name."));
                        error->show();
                        return;
                    }
                }
                if (group.id.isEmpty())
                    group.id = QUuid::createUuid().toString(QUuid::WithoutBraces);
                group.title = title;
                group.kind = Kind::Playlist;
                QJsonArray ids;
                for (int i = 0; i < members->count(); ++i) {
                    const auto *row = members->item(i);
                    if (row->checkState() == Qt::Checked) {
                        ids.append(row->data(Qt::UserRole).toString());
                        if (i < channels.size())
                            preserveOrigin(group, channels.at(i));
                    }
                }
                group.extra["channelIds"] = ids;
                app_.store().save("subscriptionGroups", group);
            }
            dialog->accept();
        } catch (const std::exception &failure) {
            error->setText(tr("Could not update the group. %1").arg(QString::fromUtf8(failure.what())));
            error->show();
        }
    };
    connect(buttons, &QDialogButtonBox::accepted, dialog, [commit] { commit(false); });
    connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    connect(remove, &QPushButton::clicked, dialog, [=] {
        auto *confirm = new QMessageBox(QMessageBox::Question, tr("Delete group"),
                                        tr("Delete this group? Your subscriptions will be kept."),
                                        QMessageBox::Yes | QMessageBox::Cancel, dialog);
        confirm->setAttribute(Qt::WA_DeleteOnClose);
        confirm->setDefaultButton(QMessageBox::Cancel);
        connect(confirm, &QMessageBox::finished, dialog, [commit](int result) {
            if (result == QMessageBox::Yes)
                commit(true);
        });
        confirm->open();
    });
    select(0);
    dialog->open();
    name->setFocus();
}

void Subscriptions::open(const QString &groupId) {
    cancel();
    const auto &store = app_.store();
    profile_ = store.profileId();
    title_ = tr("On-device feed");
    QSet<QString> selected;
    MediaItem groupOrigin;
    const bool ungrouped = groupId == "ungrouped";
    if (!groupId.isEmpty()) {
        bool found = ungrouped;
        const auto saved = store.items("subscriptionGroups");
        for (const auto &group : saved) {
            if (ungrouped)
                selected.unite(channelIds(group));
            else if (group.id == groupId) {
                selected = channelIds(group);
                preserveOrigin(groupOrigin, group);
                title_ = group.title;
                found = true;
                break;
            }
        }
        if (!found) {
            view_->setMessage(title_, tr("This group no longer exists."));
            return;
        }
        if (ungrouped)
            title_ = tr("Ungrouped");
    }
    const auto instances = store.instances();
    const auto channels = subscriptions(store);
    const bool cache = store.setting("discoveryCache", false).toBool() && !store.setting("incognito", false).toBool();
    for (const auto &channel : channels) {
        if (!groupId.isEmpty() && selected.contains(channel.id) == ungrouped)
            continue;
        auto origin = groupOrigin;
        preserveOrigin(origin, channel);
        if (restrictedPlaybackOrigin(origin) && channel.instanceId.isEmpty()) {
            missingSource_ = true;
            continue;
        }
        Query query;
        query.type = QueryType::Channel;
        query.id = channel.id;
        query.instanceId = channel.instanceId.isEmpty() ? instances.value(0).id : channel.instanceId;
        query.options = {{"tab", "videos"}, {"sort", "newest"}};
        if (restrictedPlaybackOrigin(origin))
            restrictedOrigins_.insert(channel.id, origin);
        else if (cache && channel.kind == Kind::Channel && channel.isPublic && channel.url.isEmpty())
            query.options["discoveryCache"] = true;
        remaining_.append(query);
    }
    if (remaining_.isEmpty() && missingSource_) {
        view_->setMessage(title_, tr("These channels need their original instance."));
        return;
    }
    if (remaining_.isEmpty()) {
        view_->setMessage(title_, groupId.isEmpty() ? tr("Subscribe to channels on this device to see their uploads.")
                                                    : tr("No on-device subscriptions in this group."));
        return;
    }
    if (instances.isEmpty()) {
        remaining_.clear();
        view_->setMessage(title_, tr("Connect an instance to load channel uploads."), false, true);
        return;
    }
    view_->setLoading(title_);
    more();
}

void Subscriptions::cancel() {
    profile_.clear();
    oldestCacheMs_ = 0;
    missingSource_ = false;
    refreshError_.clear();
    const auto pending = std::exchange(pending_, {});
    remaining_.clear();
    restrictedOrigins_.clear();
    errors_.clear();
    cursors_.clear();
    seen_.clear();
    page_.clear();
    first_ = true;
    for (auto it = pending.cbegin(); it != pending.cend(); ++it)
        app_.cancel(it.key());
}

void Subscriptions::more() {
    if (!pending_.isEmpty() || remaining_.isEmpty() || profile_ != app_.store().profileId())
        return;
    errors_.clear();
    page_.clear();
    eligible_ = remaining_.size();
    nextBatch();
}

void Subscriptions::nextBatch() {
    while (eligible_ > 0 && pending_.size() < concurrentChannels && page_.size() < pageSize && errors_.isEmpty()) {
        auto query = remaining_.takeFirst();
        --eligible_;
        pending_.insert(app_.query(query), query);
    }
    if (!pending_.isEmpty())
        return;
    std::stable_sort(page_.begin(), page_.end(), [](const MediaItem &a, const MediaItem &b) {
        return a.extra.value("published").toInteger() > b.extra.value("published").toInteger();
    });
    auto status = tr("On-device subscriptions");
    if (oldestCacheMs_) {
        const auto saved = QDateTime::fromMSecsSinceEpoch(oldestCacheMs_);
        status = tr("Offline copies · oldest saved %1").arg(view_->locale().toString(saved, QLocale::ShortFormat));
        if (!refreshError_.isEmpty())
            status += " · " + refreshError_;
    }
    if (missingSource_)
        status += " · " + tr("Some channels need their original instance.");
    if (first_) {
        view_->setPage(title_, status, page_);
    } else {
        view_->appendItems(page_);
        view_->setSubtitle(status);
    }
    page_.clear();
    first_ = false;
    if (!errors_.isEmpty())
        view_->setMoreError(errors_.join("\n"));
    else
        view_->setHasMore(!remaining_.isEmpty());
}

void Subscriptions::receive(quint64 id, const Result &result) {
    if (!pending_.contains(id) || profile_ != app_.store().profileId())
        return;
    auto query = pending_.take(id);
    if (!result.error.isEmpty() || (!result.instanceId.isEmpty() && result.instanceId != query.instanceId)) {
        errors_.append(tr("Could not load %1. %2").arg(query.id, result.error.isEmpty()
            ? tr("The instance changed.") : result.error));
        remaining_.append(query);
    } else {
        const auto cachedAt = result.extra.value("cachedAt").toInteger();
        if (cachedAt > 0 && (!oldestCacheMs_ || cachedAt < oldestCacheMs_)) {
            oldestCacheMs_ = cachedAt;
            refreshError_ = result.extra.value("refreshError").toString();
        }
        const auto origin = restrictedOrigins_.constFind(query.id);
        for (auto row : result.items) {
            if (row.kind != Kind::Video || row.id.isEmpty() || seen_.contains(row.id)
                || (!row.authorId.isEmpty() && row.authorId != query.id)
                || (!row.instanceId.isEmpty() && row.instanceId != query.instanceId))
                continue;
            if (origin != restrictedOrigins_.cend())
                preserveOrigin(row, *origin);
            row.authorId = query.id;
            row.instanceId = query.instanceId;
            if (cachedAt > 0)
                row.extra["cachedAt"] = result.extra.value("cachedAt");
            seen_.insert(row.id);
            page_.append(row);
        }
        if (cachedAt <= 0 && !result.continuation.isEmpty()) {
            auto &cursors = cursors_[query.id];
            if (cursors.contains(result.continuation)) {
                app_.notice(tr("No further uploads were returned for %1.").arg(query.id));
            } else {
                cursors.insert(result.continuation);
                query.continuation = result.continuation;
                query.options.remove("discoveryCache");
                ++query.page;
                remaining_.append(query);
            }
        }
    }
    nextBatch();
}

}
