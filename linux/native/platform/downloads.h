#pragma once

#include "core/app.h"
#include "download_transfer.h"
#include "download_mux.h"
#include <QAbstractTableModel>
#include <QDir>
#include <QSet>
#include <QQueue>
#include <atomic>
#include <memory>
#include <functional>

namespace videre {

class DownloadPolicy;

class Downloads final : public QAbstractTableModel {
    Q_OBJECT

public:
    explicit Downloads(App &app, QObject *parent = nullptr, DownloadPolicy *policy = nullptr);
    ~Downloads() override;

    enum Column { Title, Status, Size, Speed, ColumnCount };
    enum class VideoMode { Best, Smaller, AudioOnly };
    static VideoMode videoMode(int value);
    enum class State { Queued, Resolving, Downloading, Muxing, Paused, Failed, Ready };

    int rowCount(const QModelIndex &parent = {}) const override;
    int columnCount(const QModelIndex &parent = {}) const override;
    QVariant headerData(int section, Qt::Orientation orientation, int role) const override;
    QVariant data(const QModelIndex &index, int role) const override;
    State state(int row) const;
    bool canToggle(int row) const;
    MediaItem media(int row) const;

    void enqueue(const MediaItem &item);
    void enqueueBatch(const QString &profileId, const Items &items);
    bool enqueuePlaylist(const QString &profileId, const Items &songs, const QString &format);
    void pausePlaylist(const QSet<QString> &keys);
    void pauseAutomaticEpisodes(const QString &showId);
    QString waitingReason() const { return waitingReason_; }
    void togglePaused(int row);
    void remove(int row);
    void importMedia(const QString &path);
    void exportMedia(int row, const QString &path);

signals:
    void waitingReasonChanged();

private:
    struct Job {
        MediaItem item;
        VideoMode mode = VideoMode::Best;
        DownloadFormat format = DownloadFormat::Original;
        MusicQuality quality = MusicQuality::Highest;
        DownloadProgress progress;
        QByteArray resourceKey;
        QByteArray trackPair;
        qint64 videoBytes = 0;
        qint64 audioBytes = 0;
        State state = State::Queued;
        bool resumeBlocked = false;
        QString error;
        QString automaticOwner;

        bool hasInputs() const {
            return trackPair.isEmpty() ? videoBytes > 0 || audioBytes > 0 : videoBytes > 0 && audioBytes > 0;
        }
        QString part() const { return !trackPair.isEmpty() && videoBytes ? "audio.part" : "part"; }
    };

    bool eventFilter(QObject *watched, QEvent *event) override;
    void resetProfile();
    void pauseAll();
    void resumeInterrupted();
    bool addRequests(QString profileId, const Items &items, bool batch, const QString &playlistFormat = {});
    void pauseOwned(const std::function<bool(const Job &)> &matches);
    void persistPauses(const QSet<QString> &keys = {});
    void configurePolicy();
    void applyPolicy(bool sizeChanged);
    qint64 remainingBytes(const Job *exclude = nullptr) const;
    void updateReason();
    MediaItem queueRecord(const Job &job, bool resume) const;
    void appendJob(const Job &job);
    void loadProfile();
    void validateSavedFile(int row);
    void resolveNext();
    void resolved(quint64 id, const Source &source);
    void startRequest(const QUrl &url, QSet<QUrl> visited = {});
    void transferFinished(const QString &error);
    void stopTransfer();
    void reportProgress();
    void clearProgress();
    void clearFailure(int row);
    void stopActive();
    void startMux();
    bool removeParts(const MediaItem &item);
    void cleanCompleted(const Job &job);
    void finish(QString error, const QString &output = {});
    void updateRow(int row);
    QString pathFor(const MediaItem &item, const QString &suffix) const;
    bool savePending(const Job &job, bool finalizing = false);
    bool saveReady(Job &job);
    void copyMedia(const QString &from, const QString &to, const MediaItem &import);

    App &app_;
    DownloadPolicy *policy_;
    QString waitingReason_;
    qint64 quotaBytes_ = 0;
    QDir directory_;
    bool loaded_ = false;
    QList<Job> jobs_;
    QHash<QString, int> rows_;
    QQueue<QString> queue_;
    QPersistentModelIndex active_;
    QPersistentModelIndex failedAlert_;
    int progressMilestone_ = -1;
    bool transferAlerts_ = false;
    quint64 resolveId_ = 0;
    QNetworkAccessManager *network_ = nullptr;
    DownloadTransfer *transfer_ = nullptr;
    Source source_;
    std::shared_ptr<std::atomic_bool> muxCancellation_;
};

QWidget *createDownloadsPage(App &app, QWidget *parent = nullptr);

}
