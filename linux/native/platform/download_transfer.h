#pragma once

#include <QElapsedTimer>
#include <QFile>
#include <QNetworkReply>
#include <QPointer>
#include <limits>

namespace videre {

QString mediaExtension(const QByteArray &type);

struct DownloadProgress {
    qint64 bytes = 0;
    qint64 total = -1;
    qint64 bytesPerSecond = 0;
    QByteArray etag;
    QString extension;
    enum class Content { Media, AudioTrack, VideoTrack, AudioEpisode, VideoEpisode };
    Content content = Content::Media;
    qint64 maximumBytes = std::numeric_limits<qint64>::max();

    bool episode() const { return content == Content::AudioEpisode || content == Content::VideoEpisode; }
    bool canAppend(qint64 count) const;
};

class DownloadTransfer final : public QObject {
    Q_OBJECT

public:
    DownloadTransfer(const QString &partialPath, DownloadProgress previous, QObject *parent);
    ~DownloadTransfer() override;

    const DownloadProgress &progress() const { return progress_; }
    bool interrupted() const { return interrupted_; }
    void configureRequest(QNetworkRequest &request) const;
    void start(QNetworkReply *reply);
    void cancel();

signals:
    void redirected(const QUrl &url);
    void opened();
    void advanced();
    void finished(QString error);

private:
    QString openResponse();
    void drain();
    void complete(QString error = {});

    QFile file_;
    QPointer<QNetworkReply> reply_;
    DownloadProgress progress_;
    qint64 offset_ = 0;
    QElapsedTimer speedTimer_;
    qint64 sampledBytes_ = 0;
    bool interrupted_ = false;
};

}
