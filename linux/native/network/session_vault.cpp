#include <libsecret/secret.h>

#include "session_vault.h"
#include <QCoreApplication>
#include <QFutureWatcher>
#include <QPointer>
#include <QThreadPool>
#include <QTimer>
#include <QtConcurrentRun>
#include <chrono>
#include <memory>

namespace videre {
namespace {

using Action = SessionVault::Action;
constexpr auto keyringDeadline = std::chrono::seconds(15);

const auto schema = [] {
    SecretSchema value{};
    value.name = "com.github.dvbeckwitt.videre.InvidiousSession";
    value.flags = SECRET_SCHEMA_NONE;
    value.attributes[0] = {"profile", SECRET_SCHEMA_ATTRIBUTE_STRING};
    value.attributes[1] = {"entry", SECRET_SCHEMA_ATTRIBUTE_STRING};
    return value;
}();

struct Reply {
    bool ok = false;
    QByteArray payload;
};

Reply readSession(GHashTable *attributes, GCancellable *cancel, GError **error) {
    const auto flags = static_cast<SecretSearchFlags>(SECRET_SEARCH_ALL | SECRET_SEARCH_LOAD_SECRETS);
    auto *matches = secret_service_search_sync(nullptr, &schema, attributes, flags, cancel, error);
    if (!matches)
        return {!*error, {}};

    Reply result;
    if (!matches->next) {
        if (auto *value = secret_item_get_secret(SECRET_ITEM(matches->data))) {
            gsize length = 0;
            const auto *bytes = secret_value_get(value, &length);
            if (bytes && length > 0)
                result = {true, QByteArray(bytes, static_cast<qsizetype>(length))};
            secret_value_unref(value);
        }
    }
    g_list_free_full(matches, g_object_unref);
    return result;
}

Reply removeSessions(GHashTable *attributes, GCancellable *cancel, GError **error) {
    secret_service_clear_sync(nullptr, &schema, attributes, cancel, error);
    if (*error)
        return {};

    // Clear skips locked entries, even when it removes other matches.
    auto *remaining =
        secret_service_search_sync(nullptr, &schema, attributes, SECRET_SEARCH_NONE, cancel, error);
    const bool removed = !*error && !remaining;
    g_list_free_full(remaining, g_object_unref);
    return {removed, {}};
}

Reply access(Action action, const QByteArray &profile, const QByteArray &entry, const QByteArray &payload,
             GCancellable *cancel) {
    const bool wholeProfile = action == Action::RemoveProfile;
    if (profile.isEmpty() || profile.contains('\0') || entry.contains('\0') ||
        entry.isEmpty() != wholeProfile || (action == Action::Save && payload.isEmpty()) ||
        g_cancellable_is_cancelled(cancel))
        return {};

    auto *attributes = wholeProfile
                           ? secret_attributes_build(&schema, "profile", profile.constData(), nullptr)
                           : secret_attributes_build(&schema, "profile", profile.constData(), "entry",
                                                     entry.constData(), nullptr);
    if (!attributes)
        return {};

    GError *error = nullptr;
    Reply result;
    switch (action) {
    case Action::Read:
        result = readSession(attributes, cancel, &error);
        break;
    case Action::Save: {
        auto *value = secret_value_new(payload.constData(), payload.size(), "application/json");
        result.ok = secret_service_store_sync(nullptr, &schema, attributes, SECRET_COLLECTION_DEFAULT,
                                              "Videre Invidious session", value, cancel, &error);
        secret_value_unref(value);
        break;
    }
    case Action::Remove:
    case Action::RemoveProfile:
        result = removeSessions(attributes, cancel, &error);
        break;
    }
    g_hash_table_unref(attributes);
    if (error) {
        g_error_free(error);
        return {};
    }
    return result;
}

class DesktopSessionVault final : public SessionVault {
  public:
    DesktopSessionVault() { queue.setMaxThreadCount(1); }

    void request(Action action, const QString &profileKey, const QString &entryKey, const QByteArray &payload,
                 QObject *context, Completion done) override {
        auto *watcher = new QFutureWatcher<Reply>(QCoreApplication::instance());
        const auto cancel = std::shared_ptr<GCancellable>(g_cancellable_new(), g_object_unref);
        const auto abort = [cancel] { g_cancellable_cancel(cancel.get()); };
        auto *timer = new QTimer(watcher);
        timer->setSingleShot(true);
        QObject::connect(timer, &QTimer::timeout, watcher, abort);
        QObject::connect(watcher, &QFutureWatcher<Reply>::finished, timer, &QTimer::stop);
        timer->setInterval(keyringDeadline);
        if (tail && !tail->isFinished())
            QObject::connect(tail.data(), &QFutureWatcher<Reply>::finished, timer,
                             qOverload<>(&QTimer::start));
        else
            timer->start();
        tail = watcher;
        QObject::connect(watcher, &QObject::destroyed, abort);
        const auto future = QtConcurrent::run(
            &queue, [action, profile = profileKey.toUtf8(), entry = entryKey.toUtf8(), payload, cancel] {
                return access(action, profile, entry, payload, cancel.get());
            });
        if (context && done) {
            QObject::connect(watcher, &QFutureWatcher<Reply>::finished, context,
                             [future, done = std::move(done)] {
                                 const auto result = future.result();
                                 done(result.ok, result.payload);
                             });
        }
        QObject::connect(watcher, &QFutureWatcher<Reply>::finished, watcher, &QObject::deleteLater);
        watcher->setFuture(future);
    }

  private:
    QThreadPool queue;
    QPointer<QFutureWatcher<Reply>> tail;
};

}

SessionVault &desktopSessionVault() {
    static DesktopSessionVault vault;
    return vault;
}

}
