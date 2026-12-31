#pragma once

#include "ledger.h"
#include "remote.h"
#include "vault.h"

#include <QTimer>

class QMainWindow;

namespace videre {

class App;
void installSync(App &app, QMainWindow &window);

namespace sync {

class Controller final : public QObject {
    Q_OBJECT
public:
    explicit Controller(App &app, QObject *parent = nullptr);
    ~Controller() override;
    const std::optional<Config> &configuration() const;
    bool remembered() const;
    bool busy() const;
    bool enabled() const;
    bool privateMode() const;
    const QString &status() const;
    void pair(const Config &config, bool remember);
    void disable();
    void synchronize();
    void resetWatch();
    Document conflicts() const;
    void choose(const QString &key, const Point &selected, const Alternatives &shown);
    void forgetProfile(const QString &profileId);

signals:
    void changed();

private:
    Store &store;
    Vault vault;
    Ledger ledger;
    QTimer scheduled;
    QTimer periodic;
    QNetworkAccessManager *client = nullptr;
    Remote *remote = nullptr;
    std::optional<Config> activeConfig;
    quint64 generation = 0;
    bool pending = false;
    bool needsSync = false;
    QString pendingNewCredential;
    QString message;
    QString vaultKey(const QString &profile) const;
    void restore();
    void clear();
    void schedule();
    void resetNetwork();
    void notify(const QString &text);
    bool activate(const Config &config);
    void updateCredentials(const std::optional<Config> &config, bool remember);
    Remote *connectRemote(const Config &config);
};

}
}
