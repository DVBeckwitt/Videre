#include "controller.h"
#include "core/sources.h"
#include "network/proxy.h"

#include <QCryptographicHash>
#include <QDateTime>

namespace videre::sync {
namespace {

constexpr auto saved = "syncRemembered";
constexpr auto syncInterval = std::chrono::minutes(5);
constexpr auto saveInterval = std::chrono::seconds(15);

QString problemText(Remote::Problem result) {
    switch (result) {
    case Remote::Problem::Preconditions:
        return Controller::tr("The server must support strong ETags and conditional writes.");
    case Remote::Problem::InvalidDocument:
        return Controller::tr("Could not read playback data. Check the pairing key and collection.");
    case Remote::Problem::Busy:
        return Controller::tr("Another device is updating playback. Please try again.");
    case Remote::Problem::Connection:
        return Controller::tr("Could not connect to the WebDAV folder. Check its address and sign-in details.");
    case Remote::Problem::Cleanup:
        return Controller::tr("The server did not confirm removal of the temporary test file.");
    case Remote::Problem::None:
        return {};
    }
    return {};
}

}

Controller::Controller(App &app, QObject *parent)
    : QObject(parent), store(app.store()), ledger(store) {
    scheduled.setSingleShot(true);
    scheduled.setInterval(saveInterval);
    periodic.setInterval(syncInterval);
    periodic.setTimerType(Qt::VeryCoarseTimer);
    connect(&scheduled, &QTimer::timeout, this, &Controller::synchronize);
    connect(&periodic, &QTimer::timeout, this, &Controller::synchronize);
    connect(&store, &Store::profileAboutToChange, this, &Controller::clear);
    connect(&store, &Store::profileChanged, this, &Controller::restore);
    connect(&store, &Store::profileRemoved, this, [this](const QString &id, const QStringList &enabled) {
        if (enabled.contains(saved))
            forgetProfile(id);
    });
    connect(&store, &Store::historyErased, this, [this](const QString &videoId, bool portable) {
        if (!portable)
            return;
        const auto collection = store.setting("syncCollection").toString();
        if (collection.isEmpty())
            return;
        if ((!enabled() && !ledger.load(collection)) || !ledger.resetWatch(videoId)) {
            notify(tr("The synced playback history could not be reset."));
            return;
        }
        if (enabled() && !privateMode())
            schedule();
    });
    connect(&store, &Store::settingChanged, this, [this](const QString &name) {
        if (name == "incognito" || name == "rememberHistory" || name.startsWith("network/proxy")) {
            resetNetwork();
            scheduled.stop();
            periodic.stop();
            if (privateMode()) {
                notify(tr("Sync is paused while playback history is private."));
            } else if (enabled()) {
                periodic.start();
                schedule();
                notify(tr("Playback sync is ready."));
            } else if (remembered() && !busy()) {
                restore();
            } else {
                notify(tr("Playback sync is off."));
            }
        }
    });
    auto &playback = PlaybackSources::forApp(app);
    playback.syncedPosition = [self = QPointer<Controller>(this)](const MediaItem &item) {
        if (!self || !self->enabled() || self->privateMode())
            return std::optional<qint64>{};
        return self->ledger.position(item);
    };
    connect(&playback, &PlaybackSources::progressRecorded, this,
            [this](const MediaItem &item, qint64 position, qint64 duration, bool completed) {
        if (enabled() && !privateMode() && ledger.record(item, position, duration, completed))
            schedule();
    });
    restore();
}

Controller::~Controller() { clear(); }

const std::optional<Config> &Controller::configuration() const { return activeConfig; }
bool Controller::remembered() const { return store.setting(saved, false).toBool(); }
bool Controller::busy() const { return pending || remote; }
bool Controller::enabled() const { return activeConfig.has_value(); }
bool Controller::privateMode() const {
    return store.setting("incognito", false).toBool() || !store.setting("rememberHistory", true).toBool();
}
const QString &Controller::status() const { return message; }

QString Controller::vaultKey(const QString &profile) const {
    const auto data = store.root().toUtf8() + '\n' + profile.toUtf8();
    return QString::fromLatin1(QCryptographicHash::hash(data, QCryptographicHash::Sha256).toHex());
}

void Controller::notify(const QString &text) {
    message = text;
    emit changed();
}

void Controller::resetNetwork() {
    if (remote) {
        remote->disconnect(this);
        remote->cancel();
        remote->deleteLater();
        remote = nullptr;
    }
    if (client) {
        client->deleteLater();
        client = nullptr;
    }
}

void Controller::clear() {
    ++generation;
    if (!pendingNewCredential.isEmpty()) {
        forgetProfile(pendingNewCredential);
        pendingNewCredential.clear();
    }
    resetNetwork();
    scheduled.stop();
    periodic.stop();
    activeConfig.reset();
    pending = false;
    needsSync = false;
}

void Controller::restore() {
    clear();
    if (!remembered())
        return notify(tr("Playback sync is off."));
    if (privateMode())
        return notify(tr("Sync is paused while playback history is private."));
    pending = true;
    notify(tr("Opening the desktop keyring…"));
    vault.request(Vault::Action::Read, vaultKey(store.profileId()), {},
                  [this, id = generation](bool ok, const std::optional<Config> &config) {
        if (generation != id)
            return;
        pending = false;
        if (!ok || !config)
            return notify(tr("Could not open the saved connection. Unlock the desktop keyring or reconnect."));
        if (activate(*config) && !privateMode())
            synchronize();
    });
}

bool Controller::activate(const Config &config) {
    if (!ledger.load(config.pairing.collection)) {
        activeConfig.reset();
        notify(tr("Playback records could not be loaded. No data was sent."));
        return false;
    }
    activeConfig = config;
    if (!privateMode())
        periodic.start();
    return true;
}

void Controller::schedule() {
    if (busy())
        needsSync = true;
    else if (!scheduled.isActive() && !privateMode())
        scheduled.start();
}

Remote *Controller::connectRemote(const Config &config) {
    if (privateMode()) {
        notify(tr("Sync is paused while playback history is private."));
        return nullptr;
    }
    const auto proxy = profileProxy(store);
    if (!proxy) {
        notify(tr("Correct the proxy settings before syncing."));
        return nullptr;
    }
    client = new QNetworkAccessManager(this);
    client->setProxy(*proxy);
    remote = new Remote(config, *client, this);
    return remote;
}

void Controller::synchronize() {
    if (!enabled() || privateMode())
        return;
    if (busy()) {
        needsSync = true;
        return;
    }
    scheduled.stop();
    needsSync = false;
    if (!connectRemote(*activeConfig))
        return;
    const auto operation = ledger.pendingClear();
    connect(remote, &Remote::finished, this, [this, operation](Remote::Problem result, const Document &data) {
        resetNetwork();
        if (operation != ledger.pendingClear())
            needsSync = true;
        else if (result != Remote::Problem::None)
            notify(problemText(result));
        else if (!ledger.apply(data, operation))
            notify(tr("The merged playback records could not be saved."));
        else
            notify(tr("Last synced at %1").arg(QTime::currentTime().toString(Qt::ISODate)));
        if (needsSync)
            schedule();
    });
    notify(tr("Syncing playback…"));
    remote->synchronize(ledger.document(), [this, operation](const Document &remoteData) {
        return ledger.prepare(remoteData, operation);
    });
}

void Controller::updateCredentials(const std::optional<Config> &config, bool remember) {
    auto done = [this, id = generation, remember, config](bool ok, const std::optional<Config> &) {
        if (id != generation)
            return;
        pending = false;
        pendingNewCredential.clear();
        if (!ok)
            return notify(tr("The desktop keyring could not be updated. Check that it is unlocked."));
        clear();
        store.setSetting(saved, remember);
        if (!config)
            return notify(tr("Playback sync is off. Data on your WebDAV server was kept."));
        if (activate(*config)) {
            if (!privateMode())
                synchronize();
            else
                notify(tr("Sync is paused while playback history is private."));
        }
    };
    if (!remember && !remembered())
        return done(true, {});
    if (remember && !remembered())
        pendingNewCredential = store.profileId();
    pending = true;
    notify(tr("Updating the desktop keyring…"));
    vault.request(remember ? Vault::Action::Save : Vault::Action::Remove, vaultKey(store.profileId()),
                  config, std::move(done));
}

void Controller::pair(const Config &config, bool remember) {
    if (busy())
        return;
    if (!Config::parse(config.encode()))
        return notify(tr("Enter a valid HTTPS folder and pairing key."));
    if (!connectRemote(config))
        return;
    connect(remote, &Remote::finished, this, [this, config, remember](Remote::Problem result) {
        if (result != Remote::Problem::None) {
            resetNetwork();
            return notify(problemText(result));
        }
        remote->disconnect(this);
        connect(remote, &Remote::finished, this, [this, config, remember](Remote::Problem result) {
            resetNetwork();
            if (result != Remote::Problem::None)
                return notify(problemText(result));
            updateCredentials(config, remember);
        });
        remote->synchronize({});
    });
    notify(tr("Testing the server and checking the pairing key…"));
    remote->test();
}

void Controller::disable() {
    if (pending)
        return;
    resetNetwork();
    scheduled.stop();
    periodic.stop();
    activeConfig.reset();
    updateCredentials({}, false);
}

void Controller::forgetProfile(const QString &profileId) {
    vault.request(Vault::Action::Remove, vaultKey(profileId), {}, [this](bool ok, auto) {
        if (!ok)
            notify(tr("The old profile’s connection could not be removed from the desktop keyring."));
    });
}

Document Controller::conflicts() const {
    Document conflicts;
    if (!enabled())
        return conflicts;
    const auto &document = ledger.document();
    for (auto it = document.cbegin(); it != document.cend(); ++it)
        if (conflict(it.value()))
            conflicts.insert(it.key(), it.value());
    return conflicts;
}

void Controller::choose(const QString &key, const Point &selected, const Alternatives &shown) {
    if (!busy() && enabled() && !privateMode() && ledger.choose(key, selected, shown))
        synchronize();
    else
        notify(tr("The playback choices changed. Review them again."));
}

void Controller::resetWatch() {
    if (!busy() && enabled() && !privateMode() && ledger.resetWatch())
        synchronize();
    else
        notify(tr("The synced playback history could not be reset."));
}

}
