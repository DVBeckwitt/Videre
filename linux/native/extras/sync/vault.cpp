#include <libsecret/secret.h>

#include "vault.h"
#include <QFutureWatcher>
#include <QJsonDocument>
#include <QThreadPool>
#include <QtConcurrentRun>

namespace videre::sync {
namespace {

const auto schema = [] {
    SecretSchema value{};
    value.name = "com.github.dvbeckwitt.videre.PlaybackSync";
    value.flags = SECRET_SCHEMA_NONE;
    value.attributes[0] = {"profile", SECRET_SCHEMA_ATTRIBUTE_STRING};
    return value;
}();

struct Result {
    bool ok = false;
    std::optional<Config> config;
};

Result access(Vault::Action action, const QByteArray &key, const std::optional<Config> &config) {
    Result result;
    GError *error = nullptr;
    if (action == Vault::Action::Remove) {
        secret_password_clear_sync(&schema, nullptr, &error, "profile", key.constData(), nullptr);
        result.ok = !error;
    } else if (action == Vault::Action::Save && config) {
        const auto serialized = QJsonDocument(config->encode()).toJson(QJsonDocument::Compact);
        result.ok = secret_password_store_sync(&schema, SECRET_COLLECTION_DEFAULT, "Videre playback sync",
                                              serialized.constData(), nullptr, &error,
                                              "profile", key.constData(), nullptr);
    } else if (action == Vault::Action::Read) {
        auto *text = secret_password_lookup_sync(&schema, nullptr, &error, "profile", key.constData(), nullptr);
        if (text) {
            result.config = Config::parse(QJsonDocument::fromJson(text).object());
            result.ok = result.config.has_value();
            secret_password_free(text);
        }
    }
    if (error)
        g_error_free(error);
    return result;
}

QThreadPool &queue() {
    static QThreadPool pool;
    static const auto initialized = [] {
        pool.setMaxThreadCount(1);
        return true;
    }();
    Q_UNUSED(initialized)
    return pool;
}

}

void Vault::request(Action action, const QString &profileKey, std::optional<Config> config,
                    Callback callback) {
    auto *watcher = new QFutureWatcher<Result>(this);
    connect(watcher, &QFutureWatcher<Result>::finished, this,
            [watcher, callback = std::move(callback)] {
        const auto result = watcher->result();
        watcher->deleteLater();
        callback(result.ok, result.config);
    });
    watcher->setFuture(QtConcurrent::run(&queue(), [action, key = profileKey.toLatin1(),
                                                    value = std::move(config)] {
        return access(action, key, value);
    }));
}

}
