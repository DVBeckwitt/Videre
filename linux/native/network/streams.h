#pragma once

#include "core/models.h"
#include <QObject>
#include <QPointer>
#include <memory>

class QNetworkAccessManager;

namespace videre {

class StreamAudio;

struct PlaybackQuality {
    static constexpr int dataSaver = -1;
    int videoHeight = 0;
    int audioKbps = 0;
    int downloadAudioKbps = 0;
};

class Streams final : public QObject {
  public:
    using QObject::QObject;
    ~Streams() override;
    Source resolve(const QJsonObject &metadata, const MediaItem &item, const Instance &instance,
                   QNetworkAccessManager *manager, const Headers &headers, bool audioOnly, bool download,
                   PlaybackQuality quality = {});
    Source episode(const MediaItem &item, QNetworkAccessManager *manager);
    QString takePlaybackError(const Source &source, QUrl *requestedHost = nullptr);
    void setAudioObserver(StreamAudio *observer);
    void invalidate();

  private:
    class Lease;
    std::shared_ptr<Lease> start(std::unique_ptr<Lease> pending, Source &result);
    QList<std::weak_ptr<Lease>> leases;
    QPointer<StreamAudio> audioObserver;
};

}
