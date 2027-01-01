#include "remembered_sessions.h"
#include "account_client.h"
#include "provider.h"
#include "proxy.h"

#include <QCryptographicHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QNetworkReply>
#include <utility>

namespace videre {
namespace {

constexpr auto bindingSetting = "accountSessionBindings";
constexpr auto keyringUsed = "hasAccountSessions";

QString digest(const QJsonArray &parts) {
    const auto bytes = QJsonDocument(parts).toJson(QJsonDocument::Compact);
    return QString::fromLatin1(QCryptographicHash::hash(bytes, QCryptographicHash::Sha256).toHex());
}

}

RememberedSessions::RememberedSessions(Store &store, SessionVault &vault, Factory factory)
    : store(store), vault(vault), factory(std::move(factory)) {
    connect(&store, &Store::profileAboutToChange, this, [this] {
        pause();
        profile.clear();
        bindings.clear();
        accounts.clear();
    });
    connect(&store, &Store::profileRemoved, this, [this](const QString &id, const QStringList &enabled) {
        if (!enabled.contains(keyringUsed))
            return;
        this->vault.request(
            SessionVault::Action::RemoveProfile, profileKey(id), {}, {}, this,
            [this](bool ok, const QByteArray &) {
                if (!ok)
                    emit warning(
                        tr("Could not remove the deleted profile’s sign-ins from the desktop keyring."));
            });
    });
    connect(&store, &Store::settingChanged, this, [this](const QString &key) {
        if (key != "incognito")
            return;
        if (this->store.setting(key).toBool())
            pause();
        else
            restore();
        emit statusChanged();
    });
}

RememberedSessions::~RememberedSessions() { pause(); }

QString RememberedSessions::profileKey(const QString &id) const { return digest({store.root(), id}); }

QString RememberedSessions::entryKey(const Instance &instance) const {
    const auto proxy = profileProxy(store);
    if (!proxy || instance.id.isEmpty() || !instance.url.isValid() ||
        (instance.url.scheme() != "https" && !providerInstance(instance)) || instance.url.host().isEmpty() ||
        instance.url.authority().contains('@') || instance.url.hasQuery() || instance.url.hasFragment() ||
        (instance.url.host().endsWith(".onion") && proxy->type() != QNetworkProxy::Socks5Proxy))
        return {};
    return digest({profile, instance.id, instance.url.toString(QUrl::FullyEncoded), int(proxy->type()),
                   proxy->hostName(), proxy->port()});
}

void RememberedSessions::update(const QList<Instance> &instances) {
    if (profile.isEmpty()) {
        profile = profileKey(store.profileId());
        bindings = store.setting(bindingSetting).toMap();
    }
    const auto previous = std::exchange(accounts, {});
    QSet<QString> ids;
    for (const auto &instance : instances) {
        if (ids.contains(instance.id))
            accounts.remove(instance.id);
        else
            accounts.insert(instance.id, instance);
        ids.insert(instance.id);
    }
    const auto active = operations.keys();
    for (const auto &id : active) {
        const auto key = entryKey(accounts.value(id));
        const auto saving = operations.value(id).saving;
        if (previous.value(id).url != accounts.value(id).url || (!saving.isEmpty() && key != saving))
            cancel(id);
    }
    const auto saved = bindings.keys();
    for (const auto &id : saved) {
        const auto key = entryKey(accounts.value(id));
        if (key.isEmpty() || bindings.value(id).toString() != key)
            forget(id);
    }
    restore();
}

void RememberedSessions::pause() {
    const auto active = operations.keys();
    for (const auto &id : active)
        cancel(id);
    checked.clear();
    messages.clear();
}

void RememberedSessions::cancel(const QString &id) {
    const auto operation = operations.take(id);
    if (!operation.saving.isEmpty())
        remove(operation.saving);
    if (auto *client = operation.client.data()) {
        const auto replies = client->findChildren<QNetworkReply *>();
        for (auto *reply : replies)
            if (reply->isRunning())
                reply->abort();
        client->deleteLater();
    }
}

bool RememberedSessions::saveBindings() {
    try {
        store.setSetting(bindingSetting, bindings.isEmpty() ? QVariant{} : QVariant(bindings));
        return true;
    } catch (const std::exception &) {
        emit warning(tr("Could not update saved sign-in preferences for this profile."));
        return false;
    }
}

void RememberedSessions::remove(const QString &key) {
    if (key.isEmpty())
        return;
    vault.request(SessionVault::Action::Remove, profile, key, {}, this, [this](bool ok, const QByteArray &) {
        if (!ok)
            emit warning(
                tr("Could not erase a saved sign-in. Unlock the desktop keyring and remove it there."));
    });
}

void RememberedSessions::forget(const QString &id) {
    cancel(id);
    checked.remove(id);
    messages.remove(id);
    if (bindings.contains(id)) {
        const auto key = bindings.take(id).toString();
        saveBindings();
        remove(key);
    }
    emit statusChanged();
}

bool RememberedSessions::remembered(const QString &id) const { return bindings.contains(id); }

bool RememberedSessions::pending(const QString &id) const { return operations.contains(id); }

QString RememberedSessions::status(const QString &id) const { return messages.value(id); }

void RememberedSessions::finished(const QString &id, const QString &message) {
    operations.remove(id);
    messages.insert(id, message);
    emit statusChanged();
}

void RememberedSessions::remember(const Instance &instance, const QByteArray &payload) {
    const auto id = instance.id;
    const auto key = entryKey(instance);
    if (key.isEmpty() || accounts.value(id).url != instance.url || store.setting("incognito").toBool())
        return;
    forget(id);
    if (payload.isEmpty()) {
        finished(id, tr("Signed in for this session. This instance did not issue a persistent sign-in."));
        return;
    }
    auto session = QJsonDocument::fromJson(payload).object();
    const bool provider = providerInstance(instance) && !session.contains("token");
    QByteArray record = payload;
    if (provider) {
        if (!providerKeyValid(payload))
            return finished(id, tr("Check the API key in NerdVPN preferences."));
        record = QJsonDocument(QJsonObject{{"binding", key}, {"key", QString::fromLatin1(payload)}})
                     .toJson(QJsonDocument::Compact);
    } else if (session.contains("token")) {
        session.insert("binding", key);
        record = QJsonDocument(session).toJson(QJsonDocument::Compact);
    }
    const bool alreadyUsed = store.setting(keyringUsed).toBool();
    try {
        if (!alreadyUsed)
            store.setSetting(keyringUsed, true);
    } catch (const std::exception &) {
        const auto message = tr("Could not save this choice. Access lasts for this session only.");
        finished(id, message);
        emit warning(message);
        return;
    }
    const auto token = ++serial;
    operations.insert(id, {token, key, {}});
    messages.insert(id, provider ? tr("Saving API key to the desktop keyring…")
                                 : tr("Saving sign-in to the desktop keyring…"));
    vault.request(SessionVault::Action::Save, profile, key, record, this,
                  [this, id, key, token, alreadyUsed, provider](bool ok, const QByteArray &) {
                      if (operations.value(id).serial != token)
                          return;
                      if (ok) {
                          bindings.insert(id, key);
                          if (saveBindings()) {
                              checked.insert(id);
                              return finished(id, provider ? tr("API key saved in the desktop keyring.")
                                                           : tr("Sign-in saved in the desktop keyring."));
                          }
                          bindings.remove(id);
                          remove(key);
                      } else if (!alreadyUsed && bindings.isEmpty() && operations.size() == 1) {
                          try {
                              store.setSetting(keyringUsed, {});
                          } catch (const std::exception &) {
                              emit warning(tr("Could not update sign-in preferences for this profile."));
                          }
                      }
                      const auto message =
                          provider
                              ? tr("API key available for this session only. The key could not be saved.")
                              : tr("Signed in for this session only. The sign-in could not be saved.");
                      finished(id, message);
                      emit warning(message);
                  });
    emit statusChanged();
}

void RememberedSessions::restore() {
    if (store.setting("incognito").toBool())
        return;
    const auto ids = bindings.keys();
    for (const auto &id : ids)
        if (!checked.contains(id))
            retry(id);
}

void RememberedSessions::retry(const QString &id) {
    if (!remembered(id) || pending(id) || store.setting("incognito").toBool())
        return;
    const auto key = entryKey(accounts.value(id));
    if (key.isEmpty() || key != bindings.value(id).toString())
        return;
    checked.insert(id);
    const auto token = ++serial;
    operations.insert(id, {token, {}, {}});
    messages.insert(id, tr("Restoring sign-in…"));
    vault.request(SessionVault::Action::Read, profile, key, {}, this,
                  [this, id, token](bool ok, const QByteArray &value) { received(id, token, ok, value); });
    emit statusChanged();
}

AccountClient *RememberedSessions::createClient(const Instance &instance, QObject *parent) {
    return factory ? factory(instance, parent) : new AccountClient(instance, parent);
}

void RememberedSessions::received(const QString &id, quint64 token, bool available, const QByteArray &value) {
    if (operations.value(id).serial != token)
        return;
    if (!available)
        return finished(id, tr("Could not open the desktop keyring. Unlock it and try again."));
    const auto account = accounts.value(id);
    const auto proxy = profileProxy(store);
    if (!proxy || entryKey(account) != bindings.value(id).toString())
        return forget(id);
    auto record = QJsonDocument::fromJson(value).object();
    QByteArray payload = value;
    if (record.contains("token")) {
        if (record.take("binding").toString() != bindings.value(id).toString()) {
            forget(id);
            return finished(id, tr("Saved sign-in does not match this account. Sign in again."));
        }
        payload = QJsonDocument(record).toJson(QJsonDocument::Compact);
    } else if (providerInstance(account)) {
        const auto key = record.value("key").toString().toLatin1();
        if (record.value("binding").toString() != bindings.value(id).toString() || !providerKeyValid(key)) {
            forget(id);
            return finished(id, tr("Saved API key unavailable. Enter it again."));
        }
        operations.remove(id);
        messages.remove(id);
        emit providerReady(account, key);
        emit statusChanged();
        return;
    }
    auto *client = createClient(account, this);
    if (payload.isEmpty() || !client->restoreSession(payload)) {
        client->deleteLater();
        forget(id);
        return finished(id, tr("Saved sign-in unavailable or expired. Sign in again."));
    }
    operations[id].client = client;
    client->setProxy(*proxy);
    client->verify({}, [this, client, account, id, token](bool verified, bool expired) {
        if (operations.value(id).serial != token)
            return;
        if (verified && entryKey(account) == bindings.value(id).toString()) {
            operations.remove(id);
            messages.remove(id);
            emit this->verified(account, client);
            emit statusChanged();
            return;
        }
        client->deleteLater();
        if (expired) {
            forget(id);
            return finished(id, tr("Your saved sign-in expired. Sign in again."));
        }
        finished(id, tr("Could not verify the saved sign-in. Check the connection and try again."));
    });
}

}
