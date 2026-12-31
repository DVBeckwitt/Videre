#pragma once

#include "core/models.h"
#include "localhttp.h"
#include <QNetworkAccessManager>

namespace videre::cast {

struct Media {
    QMap<QByteArray, Stream> tracks;
    QByteArray manifest;
    Source owner;
    QString mime() const;
};

std::optional<Media> progressiveMedia(const Source &source);
bool leasedTrack(const Stream &track, const Source &source);

class Relay final : public LocalServer {
public:
    explicit Relay(QObject *parent = nullptr);
    ~Relay() override;
    QUrl open(const QHostAddress &local, const QHostAddress &peer, Media media);
    void stop();
    bool servedMedia() const { return served_; }

private:
    bool accepts(const QHostAddress &peer) const override;
    void received(QTcpSocket *socket, const LocalRequest &request) override;
    QNetworkAccessManager client_;
    Media media_;
    QHostAddress peer_;
    QByteArray prefix_;
    bool served_ = false;
};

}
