#pragma once

#include <QDBusConnection>
#include <QObject>

#include <memory>
#include <optional>

namespace videre {

class DownloadPolicyMonitor;

class DownloadPolicy final : public QObject {
    Q_OBJECT

public:
    explicit DownloadPolicy(QObject *parent = nullptr);
    explicit DownloadPolicy(const QDBusConnection &bus, QObject *parent = nullptr);
    ~DownloadPolicy() override;

    void setRequirements(bool wifiOnly, bool chargingOnly);
    bool allowed() const { return wifiReason_.isEmpty() && powerReason_.isEmpty(); }
    QString reason() const { return wifiReason_.isEmpty() ? powerReason_ : wifiReason_; }
    QString wifiReason() const { return wifiReason_; }
    QString powerReason() const { return powerReason_; }

signals:
    void changed();

private:
    void update();

    std::optional<QDBusConnection> bus_;
    std::unique_ptr<DownloadPolicyMonitor> network_;
    std::unique_ptr<DownloadPolicyMonitor> power_;
    QString wifiReason_;
    QString powerReason_;
};

}
