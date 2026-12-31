#pragma once

#include "relay.h"
#include <QElapsedTimer>
#include <QTimer>

namespace videre::cast {

class Fcast final : public QObject {
    Q_OBJECT
public:
    static constexpr quint16 defaultPort = 46899;
    explicit Fcast(QObject *parent = nullptr);
    ~Fcast() override;
    void start(const Endpoint &endpoint, Media media, const QString &title, qint64 positionMs,
               std::optional<Media> fallback = std::nullopt);
    bool active() const { return active_; }
    bool playing() const { return playing_; }
    qint64 positionMs() const { return positionMs_; }
    void pause(bool paused);
    void seek(qint64 ms);
    void stop();

signals:
    void activated();
    void progress(qint64 positionMs, bool playing);
    void finished(const QString &error);

private:
    void send(quint8 opcode, const QJsonObject &body = {});
    void read();
    void handle(quint8 opcode, const QByteArray &payload);
    void load();
    void retry();
    void finish(const QString &error, bool stopReceiver = false);

    QTcpSocket socket_;
    Relay relay_;
    QTimer deadline_;
    QTimer heartbeat_;
    QElapsedTimer lastPacket_;
    Media media_;
    std::optional<Media> fallback_;
    QString title_;
    QString content_;
    qint64 positionMs_ = 0;
    qint64 firstProgress_ = -1;
    bool verified_ = false;
    bool active_ = false;
    bool playing_ = false;
    bool started_ = false;
    bool closed_ = false;
};

}
