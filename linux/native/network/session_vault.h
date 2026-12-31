#pragma once

#include <QByteArray>
#include <QString>
#include <functional>

class QObject;

namespace videre {

class SessionVault {
  public:
    enum class Action { Read, Save, Remove, RemoveProfile };
    using Completion = std::function<void(bool, QByteArray)>;
    virtual ~SessionVault() = default;
    virtual void request(Action action, const QString &profileKey, const QString &entryKey,
                         const QByteArray &payload, QObject *context, Completion done) = 0;
};

SessionVault &desktopSessionVault();

}
