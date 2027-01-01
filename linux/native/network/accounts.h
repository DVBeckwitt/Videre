#pragma once

#include "network/proxy.h"
#include "network/remembered_sessions.h"
#include "network/streams.h"

class QWidget;

namespace videre {

class Transport;

QUrl normalizedInstance(QString address);

class Accounts final : public QObject {
    Q_OBJECT
public:
    explicit Accounts(Store &store, QObject *parent = nullptr, SessionVault &vault = desktopSessionVault(),
                      RememberedSessions::Factory factory = {});
    Instance instance(const QString &id) const;
    QList<Instance> routes(bool music, bool publicContent) const;
    QList<Instance> downloadRoutes(bool publicContent) const;
    bool ranked(bool music) const;
    QNetworkProxy proxy() const;
    PlaybackQuality playbackQuality() const;
    QString region() const;
    QString language() const;
    Headers headers(const Instance &instance) const;
    bool needsProviderKey(const Instance &instance) const;
    bool restoring(const QString &id) const;
    AccountClient *authenticatedClient(const Instance &instance) const;
    void edit(QWidget *parent, Transport *transport = nullptr, const QString &presetKey = {});

signals:
    void changed();
    void accessChanged();
    void discoveryCleared();
    void warning(const QString &message);
    void sessionChanged(const QString &instanceId, bool signedIn);

private:
    struct Session {
        QUrl base;
        Headers headers;
        QByteArray providerKey;
        AccountClient *client = nullptr;
    };

    QList<Instance> approved(const QString &activity, bool publicContent) const;
    void clearSessions();
    bool clearDiscovery();
    void reload();
    bool refreshSettings();
    void applyProvider(const Instance &instance, const QByteArray &key);
    void activate(const Instance &instance, AccountClient *client);
    void signIn(const Instance &instance, QWidget *parent);
    void signInWithToken(const Instance &instance, QWidget *parent);
    void signOut(const QString &id);

    Store &store;
    RememberedSessions saved;
    QList<Instance> instances;
    QHash<QString, Session> sessions;
    QNetworkProxy currentProxy;
    PlaybackQuality quality;
    QString selectedRegion;
    QString selectedLanguage;
    bool rankWatch = false;
    bool rankMusic = false;
    bool validProxy = false;
    bool saving = false;
};

}
