#include "network/accounts.h"
#include "core/instance_presets.h"
#include "network/account_client.h"
#include "network/backup_checks.h"
#include "network/browser_sign_in.h"
#include "network/companions.h"
#include "network/discovery_cache.h"
#include "network/provider.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDesktopServices>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFormLayout>
#include <QGridLayout>
#include <QGroupBox>
#include <QKeyEvent>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QPointer>
#include <QPushButton>
#include <QRegularExpression>
#include <QRegularExpressionValidator>
#include <QScopedValueRollback>
#include <QSet>
#include <QSignalBlocker>
#include <QSpinBox>
#include <QTabWidget>
#include <QUuid>
#include <QVBoxLayout>
#include <algorithm>
#include <array>
#include <tuple>
#include <utility>

namespace videre {
namespace {

constexpr auto videoPreference = "network/videoHeight";
constexpr auto audioPreference = "network/audioKbps";
const QList<int> videoHeights{144, 240, 360, 480, 720, 1080, 1440, 2160, 4320};
const QList<int> audioRates{48, 64, 96, 128, 160, 192, 256, 320};

int preference(const Store &store, const QString &key, const QList<int> &choices) {
    const int value = store.setting(key, 0).toInt();
    return value == PlaybackQuality::dataSaver || choices.contains(value) ? value : 0;
}

int effectivePort(const QUrl &url) { return url.port(url.scheme() == "https" ? 443 : 80); }

bool sameOrigin(const QUrl &a, const QUrl &b) {
    return a.scheme() == b.scheme() && effectivePort(a) == effectivePort(b) &&
           canonicalHost(a.host()) == canonicalHost(b.host());
}

bool sameInstances(const QList<Instance> &left, const QList<Instance> &right) {
    return std::equal(left.cbegin(), left.cend(), right.cbegin(), right.cend(),
                      [](const auto &a, const auto &b) {
                          return a.id == b.id && a.name == b.name && a.url == b.url && a.options == b.options;
                      });
}

bool validRegion(const QString &region) {
    static const QRegularExpression territory("^[A-Z]{2}$");
    return region.size() == 2 && territory.match(region).hasMatch();
}

bool validLanguage(const QString &language) {
    static const QRegularExpression locale("^[a-z]{2,3}(?:-[A-Za-z0-9]{2,8}){0,2}\\z");
    return locale.match(language).hasMatch();
}

void retire(QNetworkAccessManager *client) {
    if (!client)
        return;
    const auto replies = client->findChildren<QNetworkReply *>();
    for (auto *reply : replies)
        if (reply->isRunning())
            reply->abort();
    client->deleteLater();
}

}

QUrl normalizedInstance(QString address) {
    address = address.trimmed();
    if (address.isEmpty() || address.contains('\\'))
        return {};
    if (!address.contains("://"))
        address.prepend("https://");
    QUrl url(address, QUrl::StrictMode);
    if (!url.isValid() || (url.scheme() != "https" && url.scheme() != "http") || url.host().isEmpty() ||
        url.authority().contains('@') || url.hasQuery() || url.hasFragment() || effectivePort(url) <= 0 ||
        isRestrictedHost(url.host()))
        return {};
    QString path = url.path(QUrl::FullyEncoded);
    if (path.contains('%') || path.contains("//"))
        return {};
    for (const auto &segment : path.split('/'))
        if (segment == "." || segment == "..")
            return {};
    if (path.endsWith('/'))
        path.chop(1);
    url.setPath(path);
    if (effectivePort(url) == (url.scheme() == "https" ? 443 : 80))
        url.setPort(-1);
    url.setHost(canonicalHost(url.host()));
    return url;
}

Accounts::Accounts(Store &store, QObject *parent, SessionVault &vault, RememberedSessions::Factory factory)
    : QObject(parent), store(store), saved(store, vault, std::move(factory)) {
    connect(&saved, &RememberedSessions::providerReady, this, &Accounts::applyProvider);
    connect(&saved, &RememberedSessions::statusChanged, this, &Accounts::accessChanged);
    connect(&saved, &RememberedSessions::warning, this, &Accounts::warning);
    connect(&saved, &RememberedSessions::verified, this, &Accounts::activate);
    connect(&store, &Store::profileAboutToChange, this, [this] {
        instances.clear();
        validProxy = false;
        clearSessions();
        emit changed();
    });
    connect(&store, &Store::profileChanged, this, [this] {
        clearSessions();
        reload();
    });
    connect(&store, &Store::instancesChanged, this, &Accounts::reload);
    connect(&store, &Store::settingChanged, this, [this](const QString &key) {
        if (key == "incognito" && this->store.setting(key).toBool()) {
            const bool activeHeaders =
                std::any_of(sessions.cbegin(), sessions.cend(), [](const Session &session) {
                    return !session.providerKey.isEmpty() || !session.headers.isEmpty();
                });
            clearSessions();
            if (activeHeaders)
                emit changed();
        }
        if (key == "discoveryCache" && !discoveryCacheEnabled(this->store) && !clearDiscovery())
            emit warning(tr("Could not remove all saved discovery pages. Check your profile folder."));
        if (key == "country" || key.startsWith("network/"))
            reload();
    });
    reload();
}

bool Accounts::clearDiscovery() {
    const bool cleared = DiscoveryCache(store).clear();
    emit discoveryCleared();
    return cleared;
}

void Accounts::clearSessions() {
    const auto old = std::exchange(sessions, {});
    for (auto it = old.cbegin(); it != old.cend(); ++it) {
        if (!it->client)
            continue;
        retire(it->client);
        emit sessionChanged(it.key(), false);
    }
}

void Accounts::reload() {
    if (!saving && refreshSettings())
        emit changed();
}

bool Accounts::refreshSettings() {
    const bool hadConnection = validProxy;
    const auto configured = profileProxy(store);
    const auto previous =
        std::make_tuple(currentProxy, validProxy, selectedRegion, selectedLanguage, rankWatch, rankMusic);
    const auto previousInstances = instances;
    validProxy = configured.has_value();
    currentProxy = configured.value_or(QNetworkProxy(QNetworkProxy::Socks5Proxy, QString(), 0));
    if (currentProxy != std::get<0>(previous) || !validProxy)
        clearSessions();
    selectedRegion = store.setting("country", "US").toString().toUpper();
    if (!validRegion(selectedRegion))
        selectedRegion = "US";
    selectedLanguage = store.setting("network/language").toString();
    if (!validLanguage(selectedLanguage))
        selectedLanguage = "en";
    rankWatch = QJsonValue::fromVariant(store.setting("network/rankWatch")).toBool();
    rankMusic = QJsonValue::fromVariant(store.setting("network/rankMusic")).toBool();
    quality.videoHeight = preference(store, videoPreference, videoHeights);
    quality.audioKbps = preference(store, audioPreference, audioRates);
    instances = store.instances();
    for (auto &instance : instances)
        instance.url = normalizedInstance(instance.url.toString(QUrl::FullyEncoded));
    if (hadConnection &&
        (currentProxy != std::get<0>(previous) || !validProxy ||
         !sameInstances(previousInstances, instances)) &&
        discoveryCacheEnabled(store) && !clearDiscovery())
        emit warning(tr("Could not remove all saved discovery pages. Check your profile folder."));
    saved.update(instances);
    if (previous ==
            std::tie(currentProxy, validProxy, selectedRegion, selectedLanguage, rankWatch, rankMusic) &&
        sameInstances(previousInstances, instances))
        return false;
    const auto ids = sessions.keys();
    for (const auto &id : ids) {
        const auto session = sessions.value(id);
        if (std::none_of(instances.cbegin(), instances.cend(), [&](const Instance &instance) {
                return instance.id == id && instance.url == session.base;
            })) {
            sessions.remove(id);
            if (session.client) {
                retire(session.client);
                emit sessionChanged(id, false);
            }
        }
    }
    return true;
}

Instance Accounts::instance(const QString &id) const {
    if (!validProxy || instances.isEmpty())
        return {};
    const auto key = id.isEmpty() ? instances.first().id : id;
    if (key.trimmed().isEmpty())
        return {};
    const Instance *match = nullptr;
    for (const auto &candidate : instances) {
        if (candidate.id != key)
            continue;
        if (match || candidate.url.isEmpty() ||
            (candidate.url.host().endsWith(".onion") && currentProxy.type() != QNetworkProxy::Socks5Proxy))
            return {};
        match = &candidate;
    }
    return match ? *match : Instance{};
}

QList<Instance> Accounts::approved(const QString &activity, bool publicContent) const {
    if (!validProxy || instances.isEmpty())
        return {};
    const Instance *primary = nullptr;
    std::array<const Instance *, 2> backups{};
    std::array<bool, 2> claimed{};
    const auto primaryKey = activity + "Primary";
    const auto backupKey = activity + "Backup";
    QSet<QString> ids;
    for (const auto &instance : instances) {
        if (instance.id.trimmed().isEmpty() || ids.contains(instance.id))
            return {};
        ids.insert(instance.id);
        const auto selected = instance.options.value(primaryKey);
        if (!selected.isUndefined() && !selected.isBool())
            return {};
        if (selected.toBool()) {
            if (primary)
                return {};
            primary = &instance;
        }
        if (publicContent) {
            const auto slot = instance.options.value(backupKey).toInt();
            if (slot == 1 || slot == 2) {
                backups[slot - 1] = claimed[slot - 1] ? nullptr : &instance;
                claimed[slot - 1] = true;
            }
        }
    }
    const auto admitted = [this](const Instance &instance) {
        return !instance.url.isEmpty() &&
               (!instance.url.host().endsWith(".onion") || currentProxy.type() == QNetworkProxy::Socks5Proxy);
    };
    if (!primary) {
        if (instances.first().options.contains(backupKey))
            return {};
        primary = &instances.first();
    }
    if (!admitted(*primary))
        return {};
    QList<Instance> result{*primary};
    for (auto *backup : backups) {
        if (backup && admitted(*backup) &&
            std::none_of(result.cbegin(), result.cend(),
                         [&](const Instance &prior) { return sameOrigin(prior.url, backup->url); }))
            result.append(*backup);
    }
    return result;
}

QList<Instance> Accounts::routes(bool music, bool publicContent) const {
    return approved(music ? "music" : "watch", publicContent);
}

QList<Instance> Accounts::downloadRoutes(bool publicContent) const {
    return approved("download", publicContent);
}

bool Accounts::ranked(bool music) const { return music ? rankMusic : rankWatch; }

QNetworkProxy Accounts::proxy() const { return currentProxy; }
PlaybackQuality Accounts::playbackQuality() const { return quality; }
QString Accounts::region() const { return selectedRegion; }
QString Accounts::language() const { return selectedLanguage; }

Headers Accounts::headers(const Instance &instance) const {
    const auto session = sessions.constFind(instance.id);
    if (!validProxy || session == sessions.cend() || session->base != instance.url)
        return {};
    auto result = session->headers;
    if (!session->providerKey.isEmpty())
        result.insert(providerHeaders(instance, session->providerKey));
    return result;
}

bool Accounts::needsProviderKey(const Instance &instance) const {
    if (!providerInstance(instance))
        return false;
    const auto session = sessions.constFind(instance.id);
    return !validProxy || session == sessions.cend() || session->base != instance.url ||
           !providerKeyValid(session->providerKey);
}

bool Accounts::restoring(const QString &id) const { return saved.pending(id); }

void Accounts::applyProvider(const Instance &instance, const QByteArray &key) {
    if (this->instance(instance.id).url != instance.url || store.setting("incognito").toBool() ||
        !providerInstance(instance) || !providerKeyValid(key))
        return;
    auto &session = sessions[instance.id];
    session.base = instance.url;
    session.providerKey = key;
}

AccountClient *Accounts::authenticatedClient(const Instance &instance) const {
    const auto session = sessions.constFind(instance.id);
    return validProxy && session != sessions.cend() && session->base == instance.url ? session->client
                                                                                     : nullptr;
}

void Accounts::activate(const Instance &instance, AccountClient *client) {
    if (store.setting("incognito").toBool() || this->instance(instance.id).url != instance.url ||
        authenticatedClient(instance)) {
        retire(client);
        return;
    }
    client->setParent(this);
    auto &session = sessions[instance.id];
    session.base = instance.url;
    session.client = client;
    if (!client->providerKey().isEmpty())
        session.providerKey = client->providerKey();
    connect(client, &QNetworkAccessManager::finished, this, [this, client, instance](QNetworkReply *reply) {
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        if (status != 401 && status != 403)
            return;
        QMetaObject::invokeMethod(
            client,
            [this, client, instance] {
                if (authenticatedClient(instance) == client) {
                    signOut(instance.id);
                    emit warning(tr("Your sign-in expired. Sign in again to access this account."));
                }
            },
            Qt::QueuedConnection);
    });
    emit sessionChanged(instance.id, true);
}

void Accounts::signOut(const QString &id) {
    saved.forget(id);
    auto session = sessions.find(id);
    if (session == sessions.end())
        return;
    const bool hadKey = !session->providerKey.isEmpty();
    session->providerKey.clear();
    auto *client = std::exchange(session->client, nullptr);
    if (session->headers.isEmpty())
        sessions.erase(session);
    if (client) {
        retire(client);
        emit sessionChanged(id, false);
    }
    if (hadKey)
        emit changed();
}

namespace {

QUrl endpoint(const Instance &instance, const QString &path) {
    QUrl url = instance.url;
    url.setPath(url.path() + path);
    return url;
}

class NewAccountField final : public QLineEdit {
protected:
    void keyPressEvent(QKeyEvent *event) override {
        if (event->key() == Qt::Key_Return || event->key() == Qt::Key_Enter) {
            event->accept();
            if (!event->isAutoRepeat())
                emit returnPressed();
            return;
        }
        QLineEdit::keyPressEvent(event);
    }
};

}

void Accounts::signIn(const Instance &instance, QWidget *parent) {
    if (!validProxy || providerInstance(instance) || instance.url.scheme() != "https" ||
        authenticatedClient(instance) || store.setting("incognito").toBool() || saved.pending(instance.id) ||
        this->instance(instance.id).url != instance.url)
        return;
    QDialog dialog(parent);
    dialog.setWindowTitle(tr("Sign in to Invidious"));
    dialog.setMinimumWidth(360);
    auto *layout = new QVBoxLayout(&dialog);
    auto *site = new QLabel(instance.url.toDisplayString());
    site->setTextFormat(Qt::PlainText);
    site->setWordWrap(true);
    layout->addWidget(site);
    auto *description = new QLabel(tr("Sign in to this Invidious instance for the current session. "
                                      "Your password is never saved."));
    description->setWordWrap(true);
    layout->addWidget(description);
    auto *fields = new QFormLayout;
    auto *user = new QLineEdit;
    auto *password = new QLineEdit;
    password->setEchoMode(QLineEdit::Password);
    password->setInputMethodHints(Qt::ImhHiddenText | Qt::ImhNoPredictiveText | Qt::ImhSensitiveData);
    fields->addRow(tr("&Username"), user);
    fields->addRow(tr("&Password"), password);
    layout->addLayout(fields);
    auto *remember = new QCheckBox(tr("Remember this sign-in in the desktop keyring"));
    remember->setObjectName("rememberSignIn");
    layout->addWidget(remember);
    auto *details =
        new QLabel(tr("When enabled, Videre can reconnect to this instance when this profile opens. "
                      "Only a secure, persistent session issued by the instance can be saved."));
    details->setWordWrap(true);
    layout->addWidget(details);
    auto *status = new QLabel;
    status->setWordWrap(true);
    layout->addWidget(status);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Cancel);
    auto *submit = buttons->addButton(tr("Sign in"), QDialogButtonBox::AcceptRole);
    submit->setObjectName("submitLogin");
    submit->setDefault(true);
    submit->setEnabled(false);
    layout->addWidget(buttons);
    const auto validate = [=] {
        submit->setEnabled(user->isEnabled() && !user->text().trimmed().isEmpty() &&
                           !password->text().isEmpty());
    };
    connect(user, &QLineEdit::textChanged, &dialog, validate);
    connect(password, &QLineEdit::textChanged, &dialog, validate);
    connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
    connect(this, &Accounts::changed, &dialog, &QDialog::reject);
    connect(&store, &Store::settingChanged, &dialog, [&](const QString &key) {
        if (key == "incognito" && store.setting(key).toBool())
            dialog.reject();
    });
    const auto accountRequest = [&](const QUrl &url) {
        QNetworkRequest request(url);
        const auto values = headers(instance);
        for (auto it = values.cbegin(); it != values.cend(); ++it)
            request.setRawHeader(it.key(), it.value());
        return request;
    };
    QPointer<AccountClient> client;
    connect(submit, &QPushButton::clicked, &dialog, [&] {
        submit->setEnabled(false);
        user->setEnabled(false);
        password->setEnabled(false);
        remember->setEnabled(false);
        status->setText(tr("Signing in…"));
        client = new AccountClient(instance, &dialog);
        client->setProxy(proxy());
        auto url = endpoint(instance, "/login");
        url.setQuery("type=invidious");
        auto request = accountRequest(url);
        request.setHeader(QNetworkRequest::ContentTypeHeader, "application/x-www-form-urlencoded");
        auto *reply = client->post(request, "email=" + QUrl::toPercentEncoding(user->text().trimmed()) +
                                                "&password=" + QUrl::toPercentEncoding(password->text()));
        password->clear();
        const auto failed = [&] {
            retire(client);
            client.clear();
            status->setText(
                tr("Could not confirm sign-in. Check the instance, connection and account details."));
            user->setEnabled(true);
            password->setEnabled(true);
            remember->setEnabled(true);
            password->setFocus();
        };
        AccountClient::bound(reply);
        connect(reply, &QNetworkReply::finished, &dialog, [&, reply, failed] {
            reply->deleteLater();
            if (reply->error() != QNetworkReply::NoError ||
                reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt() != 302) {
                failed();
                return;
            }
            client->verify(headers(instance), [&, failed](bool verified, bool) {
                if (verified)
                    dialog.accept();
                else
                    failed();
            });
        });
    });
    if (dialog.exec() != QDialog::Accepted || !client || !validProxy || store.setting("incognito").toBool() ||
        this->instance(instance.id).url != instance.url)
        return;
    if (remember->isChecked())
        saved.remember(instance, client->savedSession());
    else
        saved.forget(instance.id);
    activate(instance, client);
}

void Accounts::signInWithToken(const Instance &instance, QWidget *parent) {
    const auto profile = store.profileId();
    const auto connection = proxy();
    const auto current = [&] {
        return validProxy && instance.url.scheme() == "https" && !authenticatedClient(instance) &&
               !store.setting("incognito").toBool() && !saved.pending(instance.id) &&
               store.profileId() == profile && proxy() == connection && this->instance(instance.id).url == instance.url;
    };
    if (!current())
        return;
    const bool provider = providerInstance(instance);
    QDialog dialog(parent);
    dialog.setWindowTitle(provider ? tr("Sign in to NerdVPN") : tr("Sign in with token"));
    dialog.setMinimumWidth(380);
    auto *layout = new QVBoxLayout(&dialog);
    auto *site = new QLabel(instance.url.toDisplayString());
    site->setTextFormat(Qt::PlainText);
    site->setWordWrap(true);
    layout->addWidget(site);
    auto *scope = new QLabel(provider
        ? tr("Authorize your Invidious account and API access. Videre will request your NerdVPN API key for playback.")
        : tr("Authorize Videre to access your feed, subscriptions, playlists and history."));
    scope->setWordWrap(true);
    layout->addWidget(scope);
    const bool direct = connection.type() == QNetworkProxy::NoProxy && !instance.url.host().endsWith(".onion");
    auto *browser = new QPushButton(tr("Open browser"));
    browser->setObjectName("browserSignIn");
    browser->setAutoDefault(false);
    auto *hint = new QLabel(direct
        ? tr("Your browser uses its own connection and cookies. Approve access there or paste an account token below.")
        : tr("Browser sign-in is unavailable with a proxy. Paste an account token for this address."));
    hint->setWordWrap(true);
    layout->addWidget(hint);
    layout->addWidget(browser);
    browser->setVisible(direct);
    auto *entry = new QLineEdit;
    entry->setObjectName("accountToken");
    entry->setMaxLength(AccountClient::maxTokenBytes + 1);
    entry->setEchoMode(QLineEdit::Password);
    entry->setInputMethodHints(Qt::ImhHiddenText | Qt::ImhNoPredictiveText | Qt::ImhSensitiveData);
    auto *label = new QLabel(tr("Invidious account token"));
    label->setBuddy(entry);
    layout->addWidget(label);
    layout->addWidget(entry);
    auto *remember = new QCheckBox(tr("Remember this sign-in in the desktop keyring"));
    remember->setObjectName("rememberSignIn");
    layout->addWidget(remember);
    if (saved.remembered(instance.id)) {
        auto *replacement = new QLabel(tr("Signing in replaces the saved credentials for this instance. "
                                           "Leave this unchecked to remove them from the keyring."));
        replacement->setWordWrap(true);
        layout->addWidget(replacement);
    }
    auto *status = new QLabel;
    status->setTextFormat(Qt::PlainText);
    status->setWordWrap(true);
    layout->addWidget(status);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Cancel);
    auto *submit = buttons->addButton(tr("Sign in"), QDialogButtonBox::AcceptRole);
    submit->setObjectName("submitToken");
    submit->setEnabled(false);
    submit->setDefault(true);
    layout->addWidget(buttons);
    connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
    connect(this, &Accounts::changed, &dialog, &QDialog::reject);
    connect(&store, &Store::profileAboutToChange, &dialog, &QDialog::reject);
    connect(&store, &Store::settingChanged, &dialog, [&](const QString &name) {
        if (name == "incognito" && store.setting(name).toBool())
            dialog.reject();
    });
    connect(entry, &QLineEdit::textChanged, &dialog, [=](const QString &value) {
        const bool valid = AccountClient::validToken(value.trimmed().toUtf8());
        submit->setEnabled(valid && entry->isEnabled());
        status->setText(valid || value.isEmpty() ? QString() : tr("Enter the complete Invidious account token."));
    });
    const auto busy = [=](bool waiting) {
        browser->setEnabled(!waiting);
        entry->setEnabled(!waiting);
        remember->setEnabled(!waiting);
        submit->setEnabled(false);
        entry->clear();
    };
    QPointer<AccountClient> client;
    const auto failed = [&](const QString &message) {
        retire(client);
        client.clear();
        busy(false);
        status->setText(message);
    };
    const auto verify = [&](const QByteArray &token) {
        if (!current())
            return dialog.reject();
        busy(true);
        status->setText(tr("Verifying sign-in…"));
        client = saved.createClient(instance, &dialog);
        client->setProxy(connection);
        client->signInWithToken(token, sessions.value(instance.id).headers, [&](const QString &error) {
            if (error.isEmpty())
                dialog.accept();
            else
                failed(error);
        });
    };
    connect(submit, &QPushButton::clicked, &dialog, [&] { verify(entry->text().trimmed().toUtf8()); });
    connect(browser, &QPushButton::clicked, &dialog, [&] {
        if (!direct || !current())
            return;
        busy(true);
        status->setText(tr("Complete sign-in in your browser."));
        auto *attempt = new BrowserSignIn(&dialog);
        connect(attempt, &BrowserSignIn::granted, &dialog, [&, attempt](const QByteArray &token) {
            attempt->deleteLater();
            verify(token);
        });
        connect(attempt, &BrowserSignIn::failed, &dialog, [&, attempt](const QString &message) {
            attempt->deleteLater();
            failed(message);
        });
        if (!attempt->start(instance)) {
            attempt->deleteLater();
            failed(tr("Could not open your browser. Paste an account token to continue."));
        }
    });
    if (dialog.exec() != QDialog::Accepted || !client || !current())
        return;
    if (remember->isChecked())
        saved.remember(instance, client->savedSession());
    else
        saved.forget(instance.id);
    activate(instance, client);
    if (provider)
        emit changed();
}

void Accounts::edit(QWidget *parent, Transport *transport, const QString &presetKey) {
    QDialog dialog(parent);
    dialog.setWindowTitle(tr("Instances and accounts"));
    dialog.resize(660, 550);
    auto *layout = new QVBoxLayout(&dialog);
    auto *tabs = new QTabWidget;
    layout->addWidget(tabs);
    auto *accounts = new QWidget;
    auto *listLayout = new QVBoxLayout(accounts);
    auto *shortcuts = new QHBoxLayout;
    shortcuts->addWidget(new QLabel(tr("Quick add")));
    listLayout->addLayout(shortcuts);
    auto *list = new QListWidget;
    list->setObjectName("accountList");
    list->setAlternatingRowColors(true);
    listLayout->addWidget(list, 1);
    auto *actions = new QHBoxLayout;
    auto *makeDefault = new QPushButton(tr("Make default"));
    auto *remove = new QPushButton(tr("Remove"));
    remove->setObjectName("removeInstance");
    auto *companions = new QPushButton(tr("Media hosts…"));
    companions->setObjectName("mediaHosts");
    auto *authenticate = new QPushButton(tr("Sign in"));
    authenticate->setObjectName("signIn");
    actions->addWidget(makeDefault);
    actions->addWidget(remove);
    actions->addStretch();
    actions->addWidget(companions);
    auto *forget = new QPushButton(tr("Forget sign-in"));
    forget->setObjectName("forgetSignIn");
    actions->addWidget(forget);
    actions->addWidget(authenticate);
    listLayout->addLayout(actions);
    auto *hint = new QLabel;
    hint->setTextFormat(Qt::PlainText);
    hint->setWordWrap(true);
    auto *access = new QHBoxLayout;
    auto *tokenSignIn = new QPushButton(tr("Sign in with token…"));
    tokenSignIn->setObjectName("tokenSignIn");
    access->addWidget(hint, 1);
    access->addWidget(tokenSignIn);
    listLayout->addLayout(access);

    auto *headerRow = new QHBoxLayout;
    auto *headerName = new QComboBox;
    headerName->addItems({"Accept-Language", "User-Agent", "X-Client-Name", "X-Client-Version"});
    auto *header = new QLineEdit;
    header->setObjectName("sessionHeader");
    header->setPlaceholderText(tr("Optional header for this session"));
    header->setValidator(new QRegularExpressionValidator(QRegularExpression("[ -~]{0,512}"), header));
    headerRow->addWidget(headerName);
    headerRow->addWidget(header);
    listLayout->addLayout(headerRow);
    auto *addGroup = new QGroupBox(tr("Add an instance"));
    auto *newForm = new QFormLayout(addGroup);
    auto *address = new NewAccountField;
    address->setObjectName("instanceAddress");
    address->setPlaceholderText("https://invidious.example");
    auto *name = new NewAccountField;
    name->setMaxLength(80);
    name->setPlaceholderText(tr("Optional name for this account"));
    auto *add = new QPushButton(tr("Add"));
    add->setObjectName("addInstance");
    auto *directory = new QPushButton(tr("Open public directory in browser…"));
    directory->setObjectName("instanceDirectory");
    directory->setAutoDefault(false);
    directory->setToolTip(
        tr("Your browser uses its own proxy and privacy settings to open docs.invidious.io."));
    auto *addressRow = new QHBoxLayout;
    addressRow->addWidget(address);
    addressRow->addWidget(directory);
    auto *addressLabel = new QLabel(tr("&Address"));
    addressLabel->setBuddy(address);
    newForm->addRow(addressLabel, addressRow);
    auto *nameRow = new QHBoxLayout;
    nameRow->addWidget(name);
    nameRow->addWidget(add);
    auto *nameLabel = new QLabel(tr("&Name"));
    nameLabel->setBuddy(name);
    newForm->addRow(nameLabel, nameRow);
    listLayout->addWidget(addGroup);
    tabs->addTab(accounts, tr("Accounts"));

    auto *routing = new QWidget;
    auto *grid = new QGridLayout(routing);
    auto *explanation = new QLabel(tr("Optional backups can handle known public recordings and the "
                                      "Popular, Trending and Music Home feeds. Direct links stay on the "
                                      "primary until listing status is confirmed."));
    explanation->setWordWrap(true);
    grid->addWidget(explanation, 0, 0, 1, 4);
    grid->addWidget(new QLabel(tr("First choice")), 1, 1);
    grid->addWidget(new QLabel(tr("Backup 1")), 1, 2);
    grid->addWidget(new QLabel(tr("Backup 2")), 1, 3);
    const QStringList keys{"watch", "music", "download"};
    const QStringList labels{tr("Watch"), tr("Music"), tr("Downloads")};
    QComboBox *choices[3][3];
    for (int i = 0; i < 3; ++i) {
        grid->addWidget(new QLabel(labels[i]), i + 2, 0);
        for (int j = 0; j < 3; ++j) {
            auto *selector = choices[i][j] = new QComboBox;
            selector->setObjectName(keys[i] + (j ? "Backup" + QString::number(j) : "Primary"));
            selector->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
            selector->setPlaceholderText(tr("Choose…"));
            selector->setMinimumContentsLength(8);
            selector->setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Preferred);
            grid->addWidget(selector, i + 2, j + 1);
        }
    }
    auto *watchPriority = new QCheckBox(tr("Prefer recently reliable Watch backups"));
    auto *musicPriority = new QCheckBox(tr("Prefer recently reliable Music backups"));
    watchPriority->setChecked(rankWatch);
    musicPriority->setChecked(rankMusic);
    grid->addWidget(watchPriority, 5, 0, 1, 4);
    grid->addWidget(musicPriority, 6, 0, 1, 4);
    QPushButton *check = nullptr;
    if (transport) {
        check = new QPushButton(tr("Check saved backups…"));
        check->setObjectName("checkBackups");
        check->setAutoDefault(false);
        auto *scope = new QLabel(tr("Checks use saved routes and the active proxy settings. "
                                    "Apply any changes first."));
        scope->setWordWrap(true);
        auto *checks = new QHBoxLayout;
        checks->addWidget(check);
        checks->addWidget(scope, 1);
        grid->addLayout(checks, 7, 0, 1, 4);
    }
    const auto addQuality = [&](int row, const QString &label, const QString &setting,
                                const QList<int> &values, const QString &unit, int selected) {
        auto *selector = new QComboBox;
        selector->setObjectName(setting);
        selector->addItem(tr("Best available"), 0);
        selector->addItem(tr("Data saver (lowest available)"), PlaybackQuality::dataSaver);
        for (const auto value : values)
            selector->addItem(QString::number(value) + unit, value);
        selector->setCurrentIndex(selector->findData(selected));
        auto *caption = new QLabel(label);
        caption->setBuddy(selector);
        grid->addWidget(caption, row, 0);
        grid->addWidget(selector, row, 1, 1, 3);
        return selector;
    };
    auto *video =
        addQuality(8, tr("Initial video"), videoPreference, videoHeights, tr("p"), quality.videoHeight);
    auto *audio =
        addQuality(9, tr("Initial audio"), audioPreference, audioRates, tr(" kb/s"), quality.audioKbps);
    auto *qualityInfo = new QLabel(tr("These preferences apply when playback starts. You can switch quality "
                                      "in the player. Live playlists and downloads use their own settings."));
    qualityInfo->setWordWrap(true);
    grid->addWidget(qualityInfo, 10, 0, 1, 4);
    grid->setRowStretch(11, 1);
    tabs->addTab(routing, tr("Playback routes"));

    auto *network = new QWidget;
    auto *options = new QFormLayout(network);
    auto *country = new QLineEdit(selectedRegion);
    country->setMaxLength(2);
    auto *locale = new QLineEdit(selectedLanguage);
    locale->setMaxLength(21);
    options->addRow(tr("Region (e.g. US)"), country);
    options->addRow(tr("Language (e.g. en)"), locale);
    auto *enableProxy = new QCheckBox(tr("Use a SOCKS5 proxy for instance connections"));
    enableProxy->setObjectName("proxyEnabled");
    const auto proxyChoice = profileProxyChoice(store);
    if (proxyChoice.isBool())
        enableProxy->setChecked(proxyChoice.toBool());
    else
        enableProxy->setCheckState(Qt::PartiallyChecked);
    auto *host = new QLineEdit(profileProxyHost(store));
    host->setObjectName("proxyHost");
    const auto savedPort = profileProxyPort(store);
    auto *port = new QSpinBox;
    port->setRange(savedPort ? 1 : 0, 65535);
    if (!savedPort)
        port->setSpecialValueText(tr("Choose a port"));
    port->setValue(savedPort);
    options->addRow(enableProxy);
    options->addRow(tr("Proxy host"), host);
    options->addRow(tr("Port"), port);
    host->setEnabled(enableProxy->isChecked());
    port->setEnabled(enableProxy->isChecked());
    if (!proxyChoice.isBool())
        connect(enableProxy, &QCheckBox::clicked, enableProxy,
                [enableProxy] { enableProxy->setTristate(false); });
    connect(enableProxy, &QCheckBox::toggled, host, &QWidget::setEnabled);
    connect(enableProxy, &QCheckBox::toggled, port, &QWidget::setEnabled);
    auto *proxyInfo = new QLabel(tr("Changing the proxy signs out accounts, clears existing session headers "
                                    "and forgets saved sign-ins. Onion addresses require a Tor SOCKS5 proxy."));
    proxyInfo->setWordWrap(true);
    options->addRow(proxyInfo);
    tabs->addTab(network, tr("Network"));

    auto *offline = new QWidget;
    auto *offlineLayout = new QVBoxLayout(offline);
    auto *savePages = new QCheckBox(tr("Save public discovery pages on this device"));
    savePages->setObjectName("discoveryCache");
    savePages->setChecked(discoveryCacheEnabled(store));
    auto *retention =
        new QLabel(tr("Show recent titles from Home, Trending, Music and on-device subscriptions "
                      "for up to 24 hours. Videre refreshes them when you browse. "
                      "Private browsing skips saved pages. Searches, account feeds, images and "
                      "media files are excluded."));
    retention->setWordWrap(true);
    auto *clearPages = new QPushButton(tr("Clear saved pages now"));
    clearPages->setObjectName("clearDiscovery");
    clearPages->setAutoDefault(false);
    offlineLayout->addWidget(savePages);
    offlineLayout->addWidget(retention);
    offlineLayout->addWidget(clearPages, 0, Qt::AlignLeft);
    offlineLayout->addStretch();
    tabs->addTab(offline, tr("Offline browsing"));

    auto *status = new QLabel;
    status->setTextFormat(Qt::PlainText);
    status->setWordWrap(true);
    layout->addWidget(status);
    connect(directory, &QPushButton::clicked, &dialog, [status] {
        const QUrl url(QStringLiteral("https://docs.invidious.io/instances/"), QUrl::StrictMode);
        if (!QDesktopServices::openUrl(url))
            status->setText(
                tr("Could not open the directory. Visit %1 in your browser.").arg(url.toString()));
    });
    connect(clearPages, &QPushButton::clicked, &dialog, [this, status] {
        status->setText(clearDiscovery()
                            ? tr("Saved discovery pages cleared.")
                            : tr("Could not remove all saved discovery pages. Check your profile folder."));
    });
    auto *buttons =
        new QDialogButtonBox(QDialogButtonBox::Save | QDialogButtonBox::Apply | QDialogButtonBox::Cancel);
    layout->addWidget(buttons);
    QList<Instance> draft = instances;
    QSet<QString> invalidIds;
    QHash<QString, Headers> headerEdits;
    const auto proxyEdited = [&] {
        return !validProxy ||
               enableProxy->isChecked() != (currentProxy.type() == QNetworkProxy::Socks5Proxy) ||
               (enableProxy->isChecked() &&
                (host->text().trimmed() != currentProxy.hostName() || port->value() != currentProxy.port()));
    };
    const auto refreshHeader = [&] {
        const auto id = draft.value(list->currentRow()).id;
        const auto key = headerName->currentText().toLatin1();
        const auto current = proxyEdited() ? QByteArray{} : sessions.value(id).headers.value(key);
        header->setText(QString::fromLatin1(headerEdits.value(id).value(key, current)));
    };
    if (check) {
        connect(check, &QPushButton::clicked, &dialog, [this, transport, &dialog, &proxyEdited] {
            if (!proxyEdited())
                showBackupChecks(*this, store, *transport, &dialog);
        });
    }
    const auto refreshSelection = [&] {
        if (check)
            check->setEnabled(!proxyEdited());
        const int index = list->currentRow();
        const auto selected = draft.value(index);
        const bool validAccount = index >= 0 && !invalidIds.contains(selected.id);
        const bool savedAccount =
            validAccount && std::any_of(instances.cbegin(), instances.cend(), [&](const Instance &account) {
                return account.id == selected.id && account.url == selected.url;
            });
        const bool loggedIn = authenticatedClient(selected) != nullptr;
        makeDefault->setEnabled(validAccount && index > 0);
        remove->setEnabled(index >= 0);
        companions->setEnabled(validAccount && !companionFrontend(selected).isEmpty());
        const bool remembered = saved.remembered(selected.id);
        const bool privateMode = store.setting("incognito").toBool();
        const bool provider = providerInstance(selected);
        const bool configured = provider && !needsProviderKey(selected);
        forget->setVisible(!loggedIn && (remembered || configured));
        forget->setText(provider ? tr("Forget key") : tr("Forget sign-in"));
        authenticate->setText(loggedIn                                  ? tr("Sign out")
                              : provider && (configured || !remembered) ? tr("API key…")
                              : remembered                              ? tr("Try again")
                                                                        : tr("Sign in"));
        const bool admitted =
            savedAccount && instance(selected.id).url == selected.url && !selected.url.isEmpty();
        const bool canSignIn = admitted && !privateMode && !saved.pending(selected.id) && !proxyEdited();
        tokenSignIn->setVisible(!loggedIn && selected.url.scheme() == "https");
        tokenSignIn->setEnabled(canSignIn && !loggedIn);
        authenticate->setEnabled(loggedIn || (canSignIn && (provider || selected.url.scheme() == "https")));
        headerName->setEnabled(validAccount);
        header->setEnabled(validAccount);
        refreshHeader();
        if (index < 0)
            hint->setText(tr("Choose an instance above or enter your own address."));
        else if (!validAccount)
            hint->setText(tr("Remove the account with a missing or duplicate ID and add it again."));
        else if (privateMode)
            hint->setText(tr("Account sign-ins are paused in incognito mode."));
        else if (!savedAccount && provider && selected.url.scheme() != "https")
            hint->setText(tr("Choose Apply, then enter your NerdVPN API key."));
        else if (!savedAccount && provider)
            hint->setText(tr("Choose Apply, then sign in with a token or enter your NerdVPN API key."));
        else if (!savedAccount)
            hint->setText(tr("Choose Apply to save this account before signing in."));
        else if (!loggedIn && proxyEdited())
            hint->setText(tr("Apply your proxy changes before signing in."));
        else if (!admitted)
            hint->setText(tr("Check this instance and its proxy settings before signing in."));
        else if (!provider && selected.url.scheme() != "https")
            hint->setText(tr("Sign-in requires an HTTPS instance."));
        else if (!saved.status(selected.id).isEmpty())
            hint->setText(saved.status(selected.id));
        else if (provider && selected.url.scheme() != "https")
            hint->setText(configured
                              ? tr("NerdVPN API key configured for this address.")
                              : tr("Enter the API key from NerdVPN preferences to browse and play media."));
        else if (provider && !loggedIn)
            hint->setText(configured
                              ? tr("NerdVPN API key configured. Sign in with a token for your library.")
                              : tr("Sign in with a token or enter the API key from NerdVPN preferences."));
        else if (loggedIn)
            hint->setText(remembered ? tr("Signed in using the desktop keyring.")
                                     : tr("Signed in for this session."));
        else
            hint->setText(tr("Sign in to use your Invidious subscriptions and feed."));
        if (validAccount && !suggestedCompanions(selected.url).isEmpty() &&
            approvedCompanions(selected).isEmpty())
            hint->setText(hint->text() + '\n' +
                          tr("Choose Media hosts… to allow Choco playback servers, then Save."));
    };
    const auto refresh = [&](int index, bool initial = false) {
        {
            QSignalBlocker blocker(list);
            invalidIds.clear();
            QSet<QString> seen;
            for (const auto &account : std::as_const(draft)) {
                if (account.id.trimmed().isEmpty() || seen.contains(account.id))
                    invalidIds.insert(account.id);
                seen.insert(account.id);
            }
            list->clear();
            for (const auto &account : std::as_const(draft)) {
                auto label = account.name.isEmpty() ? account.url.toDisplayString()
                                                    : account.name + "  ·  " + account.url.toDisplayString();
                if (label.isEmpty())
                    label = tr("Invalid instance address");
                if (invalidIds.contains(account.id))
                    label += tr("  ·  Invalid account ID");
                else if (list->count() == 0)
                    label += tr("  ·  Default");
                if (authenticatedClient(account))
                    label += tr("  ·  Signed in");
                list->addItem(label);
            }
            list->setCurrentRow(index);
        }
        for (int i = 0; i < 3; ++i) {
            bool invalidBackup = false;
            for (int j = 0; j < 3; ++j) {
                auto *selector = choices[i][j];
                selector->setEnabled(invalidIds.isEmpty());
                auto selected = selector->currentData().toString();
                bool conflict = !initial && !draft.isEmpty() && selector->currentIndex() < 0;
                selector->clear();
                selector->addItem(j ? tr("None") : tr("Default"), QString());
                for (const auto &account : std::as_const(draft)) {
                    const auto label = account.name.isEmpty() ? account.url.toDisplayString() : account.name;
                    selector->addItem(label, account.id);
                    selector->setItemData(selector->count() - 1, account.url.toDisplayString(),
                                          Qt::ToolTipRole);
                    if (!initial)
                        continue;
                    const auto value = account.options.value(keys[i] + (j ? "Backup" : "Primary"));
                    if (value.isUndefined())
                        continue;
                    if (!j && !value.isBool())
                        conflict = true;
                    if (j && value.toInt() != 1 && value.toInt() != 2)
                        invalidBackup = true;
                    if (j ? value.toInt() == j : value.toBool()) {
                        if (selected.isEmpty() && !invalidIds.contains(account.id))
                            selected = account.id;
                        else
                            conflict = true;
                    }
                }
                selector->setCurrentIndex(conflict ? -1 : qMax(0, selector->findData(selected)));
            }
            if (invalidBackup) {
                auto *slot = choices[i][1]->currentIndex() == 0 ? choices[i][1] : choices[i][2];
                slot->setCurrentIndex(-1);
            }
        }
        refreshSelection();
    };
    refresh(draft.isEmpty() ? -1 : 0, true);
    const auto addPreset = [&](const InstancePreset &preset) {
        const auto existing = std::find_if(draft.cbegin(), draft.cend(), [&](const Instance &account) {
            return normalizedInstance(account.url.toString(QUrl::FullyEncoded)) == preset.url;
        });
        if (existing != draft.cend()) {
            list->setCurrentRow(int(existing - draft.cbegin()));
            status->setText(tr("This instance is already in the list."));
            return;
        }
        draft.append({QUuid::createUuid().toString(QUuid::WithoutBraces), preset.name, preset.url, {}});
        refresh(int(draft.size()) - 1);
        status->clear();
    };
    for (const auto &preset : instancePresets()) {
        auto *pick = new QPushButton(preset.name);
        pick->setObjectName("addPreset-" + preset.key);
        pick->setToolTip(preset.url.toDisplayString());
        pick->setAccessibleDescription(preset.url.toDisplayString());
        pick->setAutoDefault(false);
        shortcuts->addWidget(pick);
        connect(pick, &QPushButton::clicked, &dialog, [&, preset] { addPreset(preset); });
        if (presetKey == preset.key)
            addPreset(preset);
    }
    shortcuts->addStretch();
    connect(list, &QListWidget::currentRowChanged, &dialog, refreshSelection);
    connect(enableProxy, &QCheckBox::toggled, &dialog, refreshSelection);
    connect(host, &QLineEdit::textChanged, &dialog, refreshSelection);
    connect(port, &QSpinBox::valueChanged, &dialog, refreshSelection);
    connect(headerName, &QComboBox::currentIndexChanged, &dialog, refreshHeader);
    connect(header, &QLineEdit::textEdited, &dialog, [&](const QString &text) {
        auto &edits = headerEdits[draft.value(list->currentRow()).id];
        edits[headerName->currentText().toLatin1()] = text.trimmed().toLatin1();
    });
    connect(add, &QPushButton::clicked, &dialog, [&] {
        const auto url = normalizedInstance(address->text());
        if (url.isEmpty()) {
            status->setText(tr("Enter an Invidious address without a login, query or fragment."));
            address->setFocus();
            return;
        }
        auto label = name->text().trimmed();
        if (std::any_of(draft.cbegin(), draft.cend(), [&](const Instance &other) {
                return other.url == url && (label.isEmpty() || other.name == label);
            })) {
            status->setText(tr("Use a different name to add another account on this instance."));
            name->setFocus();
            return;
        }
        draft.append(Instance{QUuid::createUuid().toString(QUuid::WithoutBraces), label, url, {}});
        refresh(draft.size() - 1);
        name->clear();
        address->clear();
        status->clear();
    });
    connect(address, &QLineEdit::returnPressed, add, &QPushButton::click);
    connect(name, &QLineEdit::returnPressed, add, &QPushButton::click);
    connect(makeDefault, &QPushButton::clicked, &dialog, [&] {
        draft.move(list->currentRow(), 0);
        refresh(0);
    });
    connect(remove, &QPushButton::clicked, &dialog, [&] {
        const int row = list->currentRow();
        headerEdits.remove(draft.at(row).id);
        draft.removeAt(row);
        refresh(qMin(row, int(draft.size()) - 1));
    });
    connect(companions, &QPushButton::clicked, &dialog, [&] {
        const int row = list->currentRow();
        if (row >= 0 && editCompanions(draft[row], &dialog)) {
            refreshSelection();
            status->setText(tr("Choose Apply or Save to keep your media host changes."));
        }
    });
    const auto profile = store.profileId();
    const auto activeEditor = [&] { return dialog.isVisible() && store.profileId() == profile; };
    connect(&store, &Store::profileAboutToChange, &dialog, &QDialog::reject);
    bool ownChange = false;
    connect(this, &Accounts::changed, &dialog, [&] {
        if (!ownChange || store.profileId() != profile)
            dialog.reject();
    });
    connect(&saved, &RememberedSessions::statusChanged, &dialog, refreshSelection);
    connect(this, &Accounts::sessionChanged, &dialog, [&] { refresh(list->currentRow()); });
    connect(forget, &QPushButton::clicked, &dialog, [&] {
        QScopedValueRollback<bool> action(ownChange, true);
        signOut(draft.value(list->currentRow()).id);
        refreshSelection();
    });
    connect(tokenSignIn, &QPushButton::clicked, &dialog, [&] {
        if (proxyEdited())
            return;
        const auto selected = draft.value(list->currentRow());
        QScopedValueRollback<bool> action(ownChange, true);
        signInWithToken(selected, &dialog);
        refreshSelection();
    });
    connect(authenticate, &QPushButton::clicked, &dialog, [&] {
        const int row = list->currentRow();
        const auto selected = draft.value(row);
        QScopedValueRollback<bool> action(ownChange, true);
        if (authenticatedClient(selected))
            signOut(selected.id);
        else if (!proxyEdited() && providerInstance(selected) &&
                 (!needsProviderKey(selected) || !saved.remembered(selected.id))) {
            const auto currentProxy = proxy();
            const auto choice = editProvider(selected, !needsProviderKey(selected), &dialog);
            if (!choice || !dialog.isVisible() || store.profileId() != profile ||
                instance(selected.id).url != selected.url || proxy() != currentProxy ||
                store.setting("incognito").toBool())
                return;
            if (choice->key.isEmpty()) {
                signOut(selected.id);
            } else {
                if (choice->remember)
                    saved.remember(selected, choice->key);
                else
                    saved.forget(selected.id);
                applyProvider(selected, choice->key);
                emit changed();
            }
        } else if (!proxyEdited() && saved.remembered(selected.id))
            saved.retry(selected.id);
        else if (!proxyEdited())
            signIn(selected, &dialog);
        refresh(row);
    });
    const auto save = [&] {
        if (!address->text().isEmpty() || !name->text().isEmpty()) {
            add->click();
            if (!address->text().isEmpty() || !name->text().isEmpty()) {
                tabs->setCurrentWidget(accounts);
                return false;
            }
        }
        if (!invalidIds.isEmpty()) {
            tabs->setCurrentWidget(accounts);
            status->setText(tr("Remove accounts with missing or duplicate IDs before saving."));
            return false;
        }
        if (enableProxy->checkState() == Qt::PartiallyChecked) {
            tabs->setCurrentWidget(network);
            enableProxy->setFocus();
            status->setText(tr("Choose whether to use a SOCKS5 proxy before saving."));
            return false;
        }
        if (enableProxy->isChecked() && !port->value()) {
            tabs->setCurrentWidget(network);
            port->setFocus();
            status->setText(tr("Choose a proxy port from 1 to 65535 before saving."));
            return false;
        }
        const auto regionValue = country->text().trimmed().toUpper();
        const auto languageValue = locale->text().trimmed();
        const auto proxyHost = host->text().trimmed();
        if (!validRegion(regionValue) || !validLanguage(languageValue) ||
            (enableProxy->isChecked() && !proxyHostValid(proxyHost))) {
            tabs->setCurrentWidget(network);
            status->setText(tr("Check the two-letter region, language and proxy hostname."));
            return false;
        }
        for (const auto &account : std::as_const(draft)) {
            if (account.url.isEmpty()) {
                tabs->setCurrentWidget(accounts);
                status->setText(tr("Remove invalid addresses before saving."));
                return false;
            }
            if (account.url.host().endsWith(".onion") && !enableProxy->isChecked()) {
                tabs->setCurrentWidget(network);
                status->setText(tr("Enable a Tor SOCKS5 proxy before using onion instances."));
                return false;
            }
        }
        auto updated = draft;
        for (int i = 0; i < 3; ++i) {
            for (auto &account : updated) {
                account.options.remove(keys[i] + "Primary");
                account.options.remove(keys[i] + "Backup");
            }
            QList<QUrl> origins;
            for (int j = 0; j < 3 && !updated.isEmpty(); ++j) {
                if (choices[i][j]->currentIndex() < 0) {
                    tabs->setCurrentWidget(routing);
                    choices[i][j]->setFocus();
                    status->setText(tr("Choose a valid %1 route before saving.").arg(labels[i]));
                    return false;
                }
                const int row = choices[i][j]->currentIndex() - 1;
                if (j && row < 0)
                    continue;
                auto &selected = updated[row < 0 ? 0 : row];
                if (std::any_of(origins.cbegin(), origins.cend(),
                                [&](const QUrl &other) { return sameOrigin(other, selected.url); })) {
                    tabs->setCurrentWidget(routing);
                    choices[i][j]->setFocus();
                    status->setText(
                        tr("Choose separate instances for the primary and backups in %1.").arg(labels[i]));
                    return false;
                }
                origins.append(selected.url);
                if (row >= 0) {
                    if (j == 0)
                        selected.options[keys[i] + "Primary"] = true;
                    else
                        selected.options[keys[i] + "Backup"] = j;
                }
            }
        }
        QScopedValueRollback<bool> action(ownChange, true);
        try {
            QScopedValueRollback<bool> batch(saving, true);
            const auto saveSetting = [&](const QString &key, const QVariant &value) {
                if (activeEditor())
                    store.setSetting(key, value);
            };
            saveSetting("country", regionValue);
            saveSetting("network/language", languageValue);
            saveSetting("network/rankWatch", watchPriority->isChecked());
            saveSetting("network/rankMusic", musicPriority->isChecked());
            if (savePages->isChecked() != discoveryCacheEnabled(store))
                saveSetting("discoveryCache", savePages->isChecked());
            saveSetting(videoPreference, video->currentData());
            saveSetting(audioPreference, audio->currentData());
            if (proxyHostValid(proxyHost))
                saveSetting("network/proxyHost", proxyHost);
            if (port->value())
                saveSetting("network/proxyPort", port->value());
            saveSetting("network/proxyEnabled", enableProxy->isChecked());
            if (activeEditor() && !sameInstances(updated, instances))
                store.setInstances(updated);
        } catch (const std::exception &) {
            reload();
            status->setText(tr("Could not save all settings. Check the profile and try again."));
            return false;
        }
        if (!activeEditor()) {
            reload();
            return false;
        }
        bool modified = refreshSettings();
        if (!activeEditor())
            return false;
        for (const auto &account : std::as_const(instances)) {
            const auto edits = headerEdits.value(account.id);
            if (edits.isEmpty())
                continue;
            auto values = sessions.value(account.id).headers;
            for (auto it = edits.cbegin(); it != edits.cend(); ++it) {
                if (it.value().isEmpty())
                    values.remove(it.key());
                else
                    values[it.key()] = it.value();
            }
            if (values == sessions.value(account.id).headers)
                continue;
            auto &session = sessions[account.id];
            session.base = account.url;
            session.headers = values;
            modified = true;
        }
        headerEdits.clear();
        if (modified)
            emit changed();
        draft = instances;
        refresh(list->currentRow());
        status->setText(tr("Saved for this profile."));
        return true;
    };
    connect(buttons->button(QDialogButtonBox::Apply), &QPushButton::clicked, &dialog, save);
    connect(buttons, &QDialogButtonBox::accepted, &dialog, [&] {
        if (save())
            dialog.accept();
    });
    connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
    dialog.exec();
}

}
