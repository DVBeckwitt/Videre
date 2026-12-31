#pragma once

#include "core/app.h"

namespace videre {

class HomeDiscovery final : public QObject {
    Q_OBJECT
public:
    explicit HomeDiscovery(App &app, QObject *parent = nullptr);
    ~HomeDiscovery() override;
    void start(bool music, const Items &shown, const QString &instanceId);
    void cancel();
    bool hasMore() const;
    void more();

signals:
    void pageReady(const videre::Items &items, bool hasMore, const QString &error);

private:
    class Impl;
    std::unique_ptr<Impl> d;
};

}
