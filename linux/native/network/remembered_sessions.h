#pragma once

#include "account_client.h"
#include "core/store.h"
#include "session_vault.h"

#include <QHash>
#include <QPointer>
#include <QSet>

namespace videre {

class RememberedSessions final : public QObject {
    Q_OBJECT
public:
    using Factory = std::function<AccountClient *(const Instance &, QObject *)>;
    explicit RememberedSessions(Store &store, SessionVault &vault = desktopSessionVault(),
                                Factory factory = {});
    ~RememberedSessions() override;

    void update(const QList<Instance> &instances);
    void remember(const Instance &instance, const QByteArray &payload);
    AccountClient *createClient(const Instance &instance, QObject *parent);
    void forget(const QString &id);
    bool remembered(const QString &id) const;
    bool pending(const QString &id) const;
    QString status(const QString &id) const;
    void retry(const QString &id);

signals:
    void verified(const Instance &instance, AccountClient *client);
    void providerReady(const Instance &instance, const QByteArray &key);
    void statusChanged();
    void warning(const QString &message);

private:
    struct Operation {
        quint64 serial = 0;
        QString saving;
        QPointer<AccountClient> client;
    };

    QString profileKey(const QString &profile) const;
    QString entryKey(const Instance &instance) const;
    void remove(const QString &key);
    void pause();
    void cancel(const QString &id);
    void restore();
    void received(const QString &id, quint64 serial, bool available, const QByteArray &value);
    void finished(const QString &id, const QString &message);
    bool saveBindings();

    Store &store;
    SessionVault &vault;
    Factory factory;
    QString profile;
    QVariantMap bindings;
    QHash<QString, Instance> accounts;
    QHash<QString, Operation> operations;
    QHash<QString, QString> messages;
    QSet<QString> checked;
    quint64 serial = 0;
};

}
