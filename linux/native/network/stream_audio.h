#pragma once

#include "core/durable.h"
#include <QObject>
#include <QPointer>
#include <utility>

namespace videre {

class StreamAudio final : public QObject {
  public:
    using QObject::QObject;
    static constexpr qsizetype limit = 8 * 1024 * 1024;

    static StreamAudio *find(QObject &app) {
        for (auto *child : app.children()) {
            if (auto *observer = dynamic_cast<StreamAudio *>(child))
                return observer;
        }
        return nullptr;
    }

    void watch(const Source &source, QObject *owner, std::function<void(QByteArray)> complete) {
        reset();
        if (!owner || !complete || !source.lease || !source.item.isPublic || source.item.live ||
            restrictedPlaybackOrigin(source.item) || !source.headers.isEmpty() ||
            source.extra.value("leasedHls").toBool() ||
            (source.item.kind != Kind::Video && source.item.kind != Kind::Song))
            return;
        const auto &url = source.audioUrl.isEmpty() ? source.url : source.audioUrl;
        if (url.scheme() != "http" || url.host() != "127.0.0.1" || url.port() < 1 ||
            url.authority().contains('@') || url.hasQuery() || url.hasFragment())
            return;
        lease = source.lease;
        target = url.toEncoded();
        context = owner;
        ownerDestroyed = connect(owner, &QObject::destroyed, this, &StreamAudio::reset);
        deliver = std::move(complete);
    }

    void clear(QObject *owner) {
        if (owner == context)
            reset();
    }

    void reset() {
        disconnect(ownerDestroyed);
        context.clear();
        target.clear();
        lease.reset();
        deliver = {};
        discard();
    }

    void retire(const std::weak_ptr<void> &source) {
        if (owns(source))
            reset();
    }

    quint64 begin(const std::weak_ptr<void> &source, const QByteArray &authority, const QByteArray &path) {
        if (!context || lease.expired() || !owns(source) || target != "http://" + authority + path)
            return 0;
        discard();
        return generation;
    }

    void cancel(quint64 request) {
        if (request == generation)
            discard();
    }

    void append(quint64 request, qsizetype expected, const QByteArray &chunk) {
        if (request != generation || lease.expired())
            return;
        if (expected <= 0 || expected > limit || chunk.size() > expected - bytes.size())
            return discard();
        if (bytes.isEmpty())
            bytes.reserve(expected);
        bytes.append(chunk);
    }

    void finish(quint64 request, qsizetype expected) {
        if (request != generation)
            return;
        if (!expected || bytes.size() != expected)
            return discard();
        QMetaObject::invokeMethod(this, [this, request] {
            if (request != generation || !context || lease.expired())
                return;
            auto callback = std::move(deliver);
            auto data = std::move(bytes);
            reset();
            callback(std::move(data));
        }, Qt::QueuedConnection);
    }

  private:
    bool owns(const std::weak_ptr<void> &source) const {
        return !source.owner_before(lease) && !lease.owner_before(source);
    }

    void discard() {
        ++generation;
        bytes.clear();
    }

    QPointer<QObject> context;
    QMetaObject::Connection ownerDestroyed;
    std::weak_ptr<void> lease;
    QByteArray target;
    std::function<void(QByteArray)> deliver;
    quint64 generation = 0;
    QByteArray bytes;
};

}
