#include "network/backup_checks.h"
#include "network/accounts.h"
#include "network/provider.h"
#include "network/transport.h"

#include <QApplication>
#include <QDialog>
#include <QDialogButtonBox>
#include <QJsonDocument>
#include <QLabel>
#include <QListWidget>
#include <QPushButton>
#include <QVBoxLayout>
#include <algorithm>

namespace videre {
namespace {

struct Target {
    Instance instance;
    QStringList activities;
};

QList<Target> savedBackups(const Accounts &accounts) {
    QList<Target> targets;
    for (const bool music : {false, true}) {
        const auto routes = accounts.routes(music, true);
        for (qsizetype i = 1; i < routes.size(); ++i) {
            const auto &backup = routes.at(i);
            if (providerInstance(backup))
                continue;
            const auto activity = music ? QObject::tr("Music") : QObject::tr("Watch");
            auto prior = std::find_if(targets.begin(), targets.end(),
                                      [&](const Target &entry) { return entry.instance.url == backup.url; });
            if (prior == targets.end())
                targets.append({backup, {activity}});
            else
                prior->activities.append(activity);
        }
    }
    return targets;
}

class BackupChecks final : public QDialog {
public:
    BackupChecks(Accounts &accounts, Store &store, Transport &transport, QWidget *parent)
        : QDialog(parent), transport(&transport), targets(savedBackups(accounts)) {
        setObjectName("backupChecks");
        client.setProxy(accounts.proxy());
        setWindowTitle(tr("Check saved backups"));
        setAttribute(Qt::WA_DeleteOnClose);
        auto *layout = new QVBoxLayout(this);
        auto *description = new QLabel;
        description->setWordWrap(true);
        const bool paused = store.setting("incognito").toBool();
        if (paused)
            description->setText(tr("Backup checks are paused in incognito mode."));
        else if (targets.isEmpty())
            description->setText(tr("Apply a Watch or Music backup that supports public access first."));
        else
            description->setText(tr("Check the public Invidious API on these saved Watch and Music backups "
                                    "using your active proxy settings. No account information or viewing "
                                    "history is sent. This check does not test media playback or change "
                                    "your preferred order. Instances requiring an API key are skipped."));
        layout->addWidget(description);
        results = new QListWidget;
        results->setObjectName("backupList");
        results->setAccessibleName(tr("Saved backups"));
        results->setWordWrap(true);
        layout->addWidget(results);
        for (int i = 0; i < targets.size(); ++i) {
            results->addItem(new QListWidgetItem);
            updateRow(i, "pending", tr("Ready"));
        }
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close);
        start = buttons->addButton(tr("Start checks"), QDialogButtonBox::ActionRole);
        start->setObjectName("startChecks");
        start->setAutoDefault(false);
        start->setEnabled(!paused && !targets.isEmpty());
        layout->addWidget(buttons);
        connect(start, &QPushButton::clicked, this, [this] {
            if (!isVisible() || active || !this->transport)
                return;
            start->setEnabled(false);
            for (int i = 0; i < targets.size(); ++i)
                updateRow(i, "pending", tr("Waiting"));
            check(0);
        });
        connect(buttons, &QDialogButtonBox::rejected, this, &QDialog::reject);
        connect(&transport, &QObject::destroyed, this, &QDialog::reject);
        connect(&store, &Store::profileAboutToChange, this, &QDialog::reject);
        connect(&store, &Store::instancesChanged, this, &QDialog::reject);
        connect(&accounts, &Accounts::changed, this, &QDialog::reject);
        connect(&accounts, &Accounts::sessionChanged, this, &QDialog::reject);
        connect(&store, &Store::settingChanged, this, [this](const QString &key) {
            if (key == "incognito" || key.startsWith("network/proxy"))
                reject();
        });
        resize(500, 355);
    }

    ~BackupChecks() override { cancel(); }

    bool uses(const Transport &owner) const { return transport == &owner; }

    void hideEvent(QHideEvent *event) override {
        if (active) {
            cancel();
            start->setEnabled(true);
        }
        QDialog::hideEvent(event);
    }

private:
    // App request IDs start at one. A single window-modal check owns zero.
    static constexpr quint64 checkId = 0;
    static constexpr int maxStatsBytes = 64 * 1024;

    QPointer<Transport> transport;
    QList<Target> targets;
    QListWidget *results;
    QPushButton *start;
    QNetworkAccessManager client;
    bool active = false;

    void cancel() {
        if (active && transport)
            transport->cancel(checkId);
        active = false;
    }

    void updateRow(int index, const QString &state, const QString &message) {
        const auto &entry = targets.at(index);
        auto *row = results->item(index);
        row->setData(Qt::UserRole, state);
        row->setText(entry.activities.join(" / ") + "  ·  " + entry.instance.url.toDisplayString() + "\n" +
                     message);
    }

    void check(int index) {
        if (!isVisible() || !transport)
            return;
        if (index == targets.size()) {
            start->setText(tr("Check again"));
            start->setEnabled(true);
            return;
        }
        const auto &instance = targets.at(index).instance;
        auto url = instance.url;
        url.setPath(url.path() + "/api/v1/stats");
        updateRow(index, "checking", tr("Checking…"));
        active = true;
        transport->get(
            checkId, client, instance, url, {}, false, false, Transport::deadlineMs,
            [this, index](quint64, const Response &response) {
                active = false;
                auto error = response.error;
                if (error.isEmpty()) {
                    const auto object = QJsonDocument::fromJson(response.body).object();
                    if (object.contains("error") ||
                        object.value("software").toObject().value("name").toString() != "invidious")
                        error = tr("Invalid Invidious API response.");
                }
                const auto status = error.isEmpty() ? tr("API responded") : error;
                updateRow(index, error.isEmpty() ? "ok" : "failed",
                          tr("%1  ·  %2 ms").arg(status).arg(response.elapsedMs));
                check(index + 1);
            },
            0, maxStatsBytes);
    }
};

}

QDialog *showBackupChecks(Accounts &accounts, Store &store, Transport &transport, QWidget *parent) {
    for (auto *window : QApplication::topLevelWidgets()) {
        auto *current = dynamic_cast<BackupChecks *>(window);
        if (current && current->isVisible() && current->uses(transport)) {
            current->raise();
            current->activateWindow();
            return current;
        }
    }
    auto *dialog = new BackupChecks(accounts, store, transport, parent);
    dialog->open();
    return dialog;
}

}
