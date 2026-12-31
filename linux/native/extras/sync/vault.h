#pragma once

#include "document.h"
#include <QObject>
#include <functional>

namespace videre::sync {

class Vault final : public QObject {
    Q_OBJECT
public:
    enum class Action { Read, Save, Remove };
    using Callback = std::function<void(bool, std::optional<Config>)>;
    using QObject::QObject;
    void request(Action action, const QString &profileKey, std::optional<Config> config,
                 Callback callback);
};

}
