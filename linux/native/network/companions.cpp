#include "network/companions.h"

#include <QCoreApplication>
#include <QDialog>
#include <QDialogButtonBox>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QPushButton>
#include <QVBoxLayout>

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

bool editCompanions(Instance &instance, QWidget *parent) {
    const auto frontend = companionFrontend(instance);
    if (frontend.isEmpty())
        return false;
    const auto approved = approvedCompanions(instance);
    QDialog dialog(parent);
    dialog.setObjectName("mediaCompanions");
    dialog.setWindowTitle(tr("Media hosts"));
    dialog.resize(580, 480);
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
    for (const auto &origin : suggestedCompanions(instance.url))
        if (!approved.contains(origin))
            append(origin, Qt::Unchecked);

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
    layout->addLayout(line);
    auto *status = new QLabel;
    status->setWordWrap(true);
    status->setTextFormat(Qt::PlainText);
    layout->addWidget(status);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Cancel);
    auto *apply = buttons->addButton(tr("Apply selection"), QDialogButtonBox::AcceptRole);
    apply->setObjectName("applyCompanions");
    apply->setAutoDefault(false);
    remove->setAutoDefault(false);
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
        apply->setEnabled(!pending && withinLimit && chosen != previous);
        add->setEnabled(pending);
        remove->setEnabled(list->currentRow() >= 0);
        if (!withinLimit)
            status->setText(tr("Select at most %1 media hosts.").arg(maxMediaCompanions));
        else if (pending)
            status->setText(tr("Add the address or clear the field before applying your selection."));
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
