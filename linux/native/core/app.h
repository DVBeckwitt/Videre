#pragma once

#include "core/store.h"
#include <QImage>
#include <functional>
#include <memory>
#include <optional>

namespace videre {

class App : public QObject {
    Q_OBJECT
public:
    explicit App(Store &store, QObject *parent = nullptr);
    ~App() override;
    Store &store() const;
    const PlayerState &state() const;
    const Source &source() const;
    bool canSupplyRelated() const;
    void supplyRelated(const Source &source, const Items &items);
    const Items &queue() const;
    int currentIndex() const;
    bool shuffled() const;
    Repeat repeat() const;
    quint64 query(const Query &query);
    quint64 resolve(const MediaItem &item, bool audioOnly, bool download = false);
    void cancel(quint64 id);
    void play(const MediaItem &item, qint64 startMs = -1);
    void playQueue(const Items &items, int index = 0);
    void resumeQueue(const Items &items, int index, qint64 startMs);
    bool canSaveQueue() const;
    void enqueue(const MediaItem &item, bool next = false);
    void enqueue(const Items &items, bool next = false);
    void setLocalValidator(std::function<bool(const MediaItem &)> validator);
    void replaceLocalFile(const QUrl &previous, const MediaItem &replacement,
                          const std::function<bool(const MediaItem &)> &matchesOriginal = {});
    void setEpisodeResolver(std::function<std::optional<MediaItem>(const QString &)> resolver);
    void removeAt(int index);
    bool editQueue(const Items &items, int currentIndex);
    void move(int from, int to);
    void playIndex(int index);
    void clearQueue();
    void stop();
    bool canGoNext() const;
    bool canGoPrevious() const;
    void next();
    void previous();
    void setRepeat(Repeat mode);
    void setShuffle(bool enabled);
    void toggle();
    void open(const QUrl &url);
    Items recommend(const Items &candidates, int limit = 30) const;
    void updateState(const PlayerState &state);
    void finished();
    void finished(bool advance);
    void navigate(Page page, const MediaItem &item = {});
    void notice(const QString &text);
    quint64 image(const MediaItem &item, const QSize &size);
signals:
    void queryRequested(quint64 id, const videre::Query &query);
    void queryFinished(quint64 id, const videre::Result &result);
    void resolveRequested(quint64 id, const videre::MediaItem &item, bool audioOnly, bool download);
    void resolved(quint64 id, const videre::Source &source);
    void cancelRequested(quint64 id);
    void imageRequested(quint64 id, const videre::MediaItem &item, const QSize &size);
    void localImageRequested(quint64 id, const videre::MediaItem &item, const QSize &size);
    void imageReady(quint64 id, const QImage &image);
    void playRequested(const videre::Source &source, qint64 startMs);
    void pauseRequested(bool paused);
    void stopRequested();
    void seekRequested(qint64 positionMs);
    void volumeRequested(double volume);
    void muteRequested(bool muted);
    void rateRequested(double rate);
    void stateChanged(const videre::PlayerState &state);
    void relatedChanged();
    void queueChanged();
    void navigationRequested(videre::Page page, const videre::MediaItem &item);
    void notification(const QString &text);
    void openRequested(const QUrl &url);
    void downloadRequested(const videre::MediaItem &item);
    void downloadBatchRequested(const QString &profileId, const videre::Items &items);
    void accountsRequested();
    void accountSessionChanged(const QString &instanceId, bool signedIn);
    void castRequested();
    void transferRequested();
    void shareRequested(const videre::MediaItem &item);
    void playlistToolsRequested(const QString &id);
    void musicRatingRequested(const videre::MediaItem &item);
    void musicListeningRecorded(const videre::MediaItem &item);
    void windowRequested(const QString &action);
private:
    class Impl;
    std::unique_ptr<Impl> d;
};

}
