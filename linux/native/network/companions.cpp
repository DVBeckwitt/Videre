#include "network/companions.h"
#include "core/app.h"

#include <QApplication>
#include <QDialog>
#include <QDialogButtonBox>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QMessageBox>
#include <QPointer>
#include <QPushButton>
#include <QVBoxLayout>
#include <algorithm>

namespace videre {
namespace {

QString tr(const char *text) {
    return QCoreApplication::translate("MediaCompanions", text);
}

}

QList<QUrl> suggestedCompanions(const QUrl &base) {
    const auto frontend = mediaCompanionOrigin(base.toString(QUrl::FullyEncoded));
    QString region;
    if (frontend == QUrl("https://eu.yt.chocolatemoo53.com"))
        region = "eu.";
    else if (frontend != QUrl("https://yt.chocolatemoo53.com"))
        return {};
    QList<QUrl> candidates;
    for (int index = 1; index <= 6; ++index)
        candidates.append(QUrl(QString("https://%1yt-comp%2.chocolatemoo53.com").arg(region).arg(index)));
    return candidates;
}

namespace {

struct PlaybackRequest {
    App &app;
    QUrl origin;
    QString profile;
    QString account;
    std::weak_ptr<void> lease;
    QString unresolvedItem;

    bool current() const {
        if (app.store().profileId() != profile || app.state().status != PlaybackStatus::Error)
            return false;
        if (!unresolvedItem.isEmpty())
            return !app.source().lease && app.state().item.key() == unresolvedItem;
        return app.source().instanceId == account && app.source().lease && lease.lock() == app.source().lease;
    }

    void guard(QDialog &dialog) const {
        QObject::connect(&app.store(), &Store::profileAboutToChange, &dialog, &QDialog::reject);
        QObject::connect(&app.store(), &Store::instancesChanged, &dialog, &QDialog::reject);
        if (!unresolvedItem.isEmpty())
            QObject::connect(&app, &App::accountSessionChanged, &dialog, [this, &dialog](const QString &id) {
                if (id == account)
                    dialog.reject();
            });
        QObject::connect(&app, &App::stateChanged, &dialog, [this, &dialog] {
            if (!current())
                dialog.reject();
        });
    }
};

bool editHosts(Instance &instance, QWidget *parent, const PlaybackRequest *request) {
    const auto frontend = companionFrontend(instance);
    if (frontend.isEmpty())
        return false;
    const auto approved = approvedCompanions(instance);
    QDialog dialog(parent);
    dialog.setObjectName("mediaCompanions");
    dialog.setWindowTitle(tr("Media hosts"));
    dialog.resize(580, 480);
    if (request)
        request->guard(dialog);
    auto *layout = new QVBoxLayout(&dialog);
    auto *site = new QLabel(instance.url.toString(QUrl::FullyEncoded));
    site->setTextFormat(Qt::PlainText);
    site->setWordWrap(true);
    layout->addWidget(site);
    auto *description =
        new QLabel(tr("Choose hosts you trust to serve Watch and Music playback for this account. "
                      "They can see your IP address and the playback URL. "
                      "Videre sends no sign-in credentials, cookies or account headers. "
                      "This permission excludes downloads."));
    description->setWordWrap(true);
    layout->addWidget(description);

    auto *list = new QListWidget;
    list->setObjectName("companionList");
    list->setAccessibleName(tr("Allowed playback hosts"));
    layout->addWidget(list, 1);
    auto append = [list](const QUrl &origin, Qt::CheckState state) {
        auto *row = new QListWidgetItem(origin.toString(QUrl::FullyEncoded), list);
        row->setFlags(row->flags() | Qt::ItemIsUserCheckable);
        row->setCheckState(state);
        return row;
    };
    for (const auto &origin : approved)
        append(origin, Qt::Checked);
    const auto suggested = suggestedCompanions(instance.url);
    for (const auto &origin : suggested)
        if (!approved.contains(origin))
            append(origin, Qt::Unchecked);

    QString required;
    if (request) {
        required = request->origin.toString(QUrl::FullyEncoded);
        const auto matches = list->findItems(required, Qt::MatchExactly);
        if (matches.size() != 1)
            return false;
        auto *row = matches.first();
        auto font = row->font();
        font.setBold(true);
        row->setFont(font);
        list->setCurrentItem(row);
        list->setFocus();
    }

    auto *line = new QHBoxLayout;
    auto *entry = new QLineEdit;
    entry->setObjectName("companionOrigin");
    entry->setAccessibleName(tr("HTTPS origin"));
    entry->setPlaceholderText("https://media.example");
    auto *add = new QPushButton(tr("Add"));
    add->setObjectName("addCompanion");
    auto *remove = new QPushButton(tr("Remove"));
    remove->setObjectName("removeCompanion");
    line->addWidget(entry, 1);
    line->addWidget(add);
    line->addWidget(remove);
    if (request) {
        entry->hide();
        add->hide();
        remove->hide();
        auto *rotation = new QLabel(tr("Choco can switch servers on each attempt. Select only the hosts you trust."));
        rotation->setWordWrap(true);
        auto *all = new QPushButton(tr("Select all %1 Choco hosts").arg(suggested.size()));
        all->setObjectName("selectChocoHosts");
        all->setAutoDefault(false);
        QObject::connect(all, &QPushButton::clicked, &dialog, [list, suggested] {
            for (int i = 0; i < list->count(); ++i) {
                auto *row = list->item(i);
                if (suggested.contains(QUrl(row->text())))
                    row->setCheckState(Qt::Checked);
            }
        });
        line->addWidget(rotation, 1);
        line->addWidget(all);
    }
    layout->addLayout(line);
    auto *status = new QLabel;
    status->setWordWrap(true);
    status->setTextFormat(Qt::PlainText);
    layout->addWidget(status);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Cancel);
    auto *apply = buttons->addButton(request ? tr("Save and retry") : tr("Apply selection"),
                                     QDialogButtonBox::AcceptRole);
    apply->setObjectName("applyCompanions");
    apply->setAutoDefault(false);
    remove->setAutoDefault(false);
    if (request)
        buttons->button(QDialogButtonBox::Cancel)->setDefault(true);
    else
        add->setDefault(true);
    layout->addWidget(buttons);

    const auto selection = [list] {
        QJsonArray origins;
        for (int index = 0; index < list->count(); ++index) {
            const auto *row = list->item(index);
            if (row->checkState() == Qt::Checked)
                origins.append(row->text());
        }
        return origins;
    };
    const auto previous = instance.options.value("mediaCompanionOrigins").toArray();
    const auto refresh = [&] {
        const auto chosen = selection();
        const auto pending = !entry->text().trimmed().isEmpty();
        const auto withinLimit = chosen.size() <= maxMediaCompanions;
        const bool missing = request && !chosen.contains(required);
        apply->setEnabled(!pending && !missing && withinLimit && chosen != previous);
        add->setEnabled(pending);
        remove->setEnabled(list->currentItem() && list->currentItem()->text() != required);
        if (!withinLimit)
            status->setText(tr("Select at most %1 media hosts.").arg(maxMediaCompanions));
        else if (pending)
            status->setText(tr("Add the address or clear the field before applying your selection."));
        else if (missing)
            status->setText(tr("Check the box next to %1 if you trust it, then choose Save and retry.")
                                .arg(request->origin.host()));
        else
            status->setText(tr("%1 of %2 hosts allowed. Uncheck a host to revoke access.")
                                .arg(chosen.size())
                                .arg(maxMediaCompanions));
    };
    QObject::connect(list, &QListWidget::itemChanged, &dialog, refresh);
    QObject::connect(list, &QListWidget::currentRowChanged, &dialog, refresh);
    QObject::connect(entry, &QLineEdit::textChanged, &dialog, refresh);
    QObject::connect(add, &QPushButton::clicked, &dialog, [&] {
        const auto origin = mediaCompanionOrigin(entry->text());
        if (origin.isEmpty() || origin == frontend) {
            status->setText(tr("Enter a different public HTTPS host with an optional port and no path."));
            entry->setFocus();
            return;
        }
        const auto matches = list->findItems(origin.toString(QUrl::FullyEncoded), Qt::MatchExactly);
        auto *row = matches.isEmpty() ? append(origin, Qt::Checked) : matches.first();
        row->setCheckState(Qt::Checked);
        list->setCurrentItem(row);
        entry->clear();
    });
    QObject::connect(remove, &QPushButton::clicked, &dialog, [&] {
        delete list->takeItem(list->currentRow());
        refresh();
    });
    QObject::connect(buttons, &QDialogButtonBox::accepted, &dialog, &QDialog::accept);
    QObject::connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
    refresh();
    if (dialog.exec() != QDialog::Accepted || !apply->isEnabled())
        return false;
    const auto chosen = selection();
    if (chosen.isEmpty())
        instance.options.remove("mediaCompanionOrigins");
    else
        instance.options.insert("mediaCompanionOrigins", chosen);
    return true;
}

}

bool editCompanions(Instance &instance, QWidget *parent) {
    return editHosts(instance, parent, nullptr);
}

static void reviewPlaybackHost(const PlaybackRequest &request, QWidget *parent) {
    auto &app = request.app;
    const auto &origin = request.origin;
    if (!request.current() || request.account.isEmpty())
        return;
    auto instances = app.store().instances();
    const auto match = [&](const Instance &instance) { return instance.id == request.account; };
    auto selected = std::find_if(instances.begin(), instances.end(), match);
    if (selected == instances.end() || !suggestedCompanions(selected->url).contains(origin) ||
        approvedCompanions(*selected).contains(origin))
        return;

    QPointer<QWidget> owner(parent);
    QMessageBox warning(QMessageBox::Warning, tr("Playback permission needed"), {}, QMessageBox::Cancel, parent);
    warning.setObjectName("playbackHostWarning");
    warning.setTextFormat(Qt::PlainText);
    warning.setText(tr("%1 needs permission to play media from %2.").arg(selected->url.host(), origin.host()));
    warning.setInformativeText(tr("Only allow this host if you trust it. It can see your IP address and the "
                                  "playback URL, which may reveal what you watch or listen to. Your choice "
                                  "will be saved for this account. Opening settings grants no access."));
    auto *review = warning.addButton(tr("Open settings…"), QMessageBox::ActionRole);
    review->setObjectName("reviewPlaybackHost");
    warning.setDefaultButton(QMessageBox::Cancel);
    warning.setEscapeButton(QMessageBox::Cancel);
    request.guard(warning);
    warning.exec();
    if (warning.clickedButton() != review || !request.current())
        return;

    auto draft = *selected;
    if (!editHosts(draft, owner, &request) || !request.current() ||
        !approvedCompanions(draft).contains(origin))
        return;
    auto current = app.store().instances();
    const auto target = std::find_if(current.begin(), current.end(), match);
    if (target == current.end() || target->url != selected->url ||
        target->options.value("mediaCompanionOrigins") != selected->options.value("mediaCompanionOrigins"))
        return;
    target->options["mediaCompanionOrigins"] = draft.options.value("mediaCompanionOrigins");
    try {
        app.store().setInstances(current);
    } catch (const std::exception &) {
        app.notice(tr("Could not save media host permissions. Check the profile and try again."));
        return;
    }
    if (request.current())
        app.toggle();
}

void offerPlaybackHost(App &app, const QUrl &origin, QWidget *parent) {
    reviewPlaybackHost({app, origin, app.store().profileId(), app.source().instanceId, app.source().lease, {}},
                       parent);
}

void reportBlockedPlaybackHost(App &app, quint64 id, const Source &blocked) {
    const auto origin = mediaCompanionOrigin(blocked.extra.value("requestedPlaybackHost").toString());
    const PlaybackRequest request{app, origin, app.store().profileId(), blocked.instanceId, {},
                                  blocked.item.key()};
    const bool loading = app.state().status == PlaybackStatus::Loading && !app.source().lease &&
                         app.state().item.key() == request.unresolvedItem;
    Source failure;
    failure.error = blocked.error;
    emit app.resolved(id, failure);
    if (loading && request.current() && app.state().error == failure.error &&
        qobject_cast<QApplication *>(QCoreApplication::instance()))
        reviewPlaybackHost(request, QApplication::activeWindow());
}

}
