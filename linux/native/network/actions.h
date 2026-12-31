#pragma once

#include "core/app.h"
#include <functional>
#include <optional>

namespace videre {

class Accounts;

enum class AccountOperation {
    Subscribe,
    Unsubscribe,
    CreatePlaylist,
    DeletePlaylist,
    AddToPlaylist,
    RemoveFromPlaylist,
    AddHistory,
    RemoveHistory,
    ClearHistory
};

struct AccountAction {
    AccountOperation operation;
    QString id;
    QString value;
};

struct AccountTarget {
    QString instanceId;
    quint64 revision = 0;
    QString profileId{};
    QUrl url{};
    bool operator==(const AccountTarget &) const = default;
};

class AccountActions final : public QObject {
public:
    using Done = std::function<void(const QString &error)>;

    static AccountActions &forApp(App &app) {
        for (auto *child : app.children())
            if (auto *actions = dynamic_cast<AccountActions *>(child))
                return *actions;
        return *new AccountActions(&app);
    }

    std::function<std::optional<AccountTarget>(const QString &instanceId)> capture = [](const QString &) {
        return std::nullopt;
    };
    std::function<void(const AccountTarget &, const AccountAction &, QObject *context, Done done)> submit =
        [](const AccountTarget &, const AccountAction &, QObject *context, Done done) {
            if (context && done)
                done(tr("Sign in to this account first."));
        };

private:
    explicit AccountActions(App *app) : QObject(app) {}
};

void installAccountActions(App &app, Accounts &accounts);

}
