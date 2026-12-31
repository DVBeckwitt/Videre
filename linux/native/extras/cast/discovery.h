#pragma once

#include <QDBusConnection>
#include <QMap>
#include <QTimer>

namespace videre::cast {

class Discovery final : public QObject {
    Q_OBJECT
public:
    explicit Discovery(QDBusConnection bus, QObject *parent = nullptr);
    ~Discovery() override;
    void start();
    void stop();
    QMap<QString, QString> devices() const;

signals:
    void complete(bool available);

private slots:
    void serviceFound(int link, int protocol, const QString &name, const QString &type, const QString &domain,
                      uint flags);
    void serviceLost(int link, int protocol, const QString &name, const QString &type, const QString &domain,
                     uint flags);
    void allForNow();
    void failure();

private:
    void finish(bool available);
    void ready();

    struct Service {
        quint64 revision;
        QString name;
        QString address;
    };

    QDBusConnection bus_;
    QString path_;
    QTimer timeout_;
    QMap<QString, Service> services_;
    quint64 serial_ = 0;
    int resolving_ = 0;
    bool started_ = false;
    bool active_ = false;
    bool listed_ = false;
};

}
