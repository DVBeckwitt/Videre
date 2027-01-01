#pragma once

#include "core/app.h"
#include <QJsonArray>
#include <QPointer>
#include <QVariantMap>
#include <QWidget>

class QComboBox;
class QDialog;
class QLabel;
class QLineEdit;
class QPushButton;
class QScrollArea;
class QTabWidget;
class QTextBrowser;
class QToolButton;

namespace videre {

class Artwork;
class Catalog;
class ChapterList;
class CommentCover;
class Discussion;
class WatchActions;
class WatchSection;

class Details final : public QWidget {
    Q_OBJECT
public:
    explicit Details(App &app, QWidget *parent = nullptr);
    void showVideo(const MediaItem &item, bool inPlayer = false);
    void showChannel(const MediaItem &item, const QVariantMap &state = {});
    QVariantMap channelState() const;
    QWidget *watchBody() const;
    QWidget *relatedPane() const;
    void setRelatedDocked(bool docked);
    void clear();

signals:
    void relatedAvailable();
    void activated(const videre::MediaItem &item);
    void actionRequested(const QString &action, const videre::MediaItem &item);
    void playAllRequested(const videre::Items &items, bool shuffle);
    void subscribe(const videre::MediaItem &channel, bool enabled);

private:
    void open(const MediaItem &item, bool channel, bool inPlayer);
    void displayWatchVideo(const MediaItem &item);
    void setChannelLayout(bool channel);
    void updatePlayback(const PlayerState &state);
    void updateComments();
    void loadComments(const PlayerState &state);
    void updateDescriptionHeight();
    void updateHeader();
    void updatePresentation();
    void updateStats();
    QStringList communityLabels() const;
    void showEvent(QShowEvent *event) override;
    void updateSubscription();
    void requestMedia();
    void clearTranscript();
    void requestTranscript();
    void closeTranscript();
    enum class TranscriptAction { Details, Player, Copy };
    void createTranscriptDialog();
    void openTranscript(TranscriptAction action);
    void updateTranscriptLanguages(const MediaItem &item);
    void displayNotes();
    void editNote(const MediaItem &existing = {});
    void browseChannel(const QString &tab, const QString &text = {});
    void receive(quint64 id, const Result &result);
    Items playingRelated() const;
    void displayMedia(const Result &result, bool profileOnly = false);
    void displayTranscript(const QJsonArray &lines, const QString &error = {});
    void resizeEvent(QResizeEvent *event) override;
    void updateLayout();

    App &app_;
    MediaItem item_;
    MediaItem creator_;
    bool channel_ = false;
    bool inPlayer_ = false;
    bool awaitingVideoSource_ = false;
    bool relatedDocked_ = false;
    bool commentsAvailable_ = false;
    bool commentsPending_ = false;
    bool showThumbnails_ = true;
    Query mediaQuery_;
    quint64 mediaId_ = 0;
    quint64 channelProfileId_ = 0;
    quint64 transcriptId_ = 0;
    MediaItem transcriptItem_;
    bool playerTranscript_ = false;
    bool copyAfterLoad_ = false;
    quint64 imageId_ = 0;
    Artwork *artwork_;
    QLabel *title_;
    QLabel *stats_;
    QStringList statsFields_;
    QPushButton *creatorButton_;
    QPushButton *playButton_;
    QPushButton *subscribeButton_;
    QToolButton *moreButton_;
    WatchActions *watchActions_;
    QScrollArea *scroll_;
    QTabWidget *tabs_;
    QWidget *overview_;
    QToolButton *descriptionToggle_;
    QTextBrowser *description_;
    QPushButton *retryDescription_;
    ChapterList *chapters_;
    WatchSection *related_;
    QWidget *mediaTab_;
    Catalog *catalog_;
    QWidget *channelTools_;
    QComboBox *category_;
    QComboBox *sort_;
    QLineEdit *search_;
    Discussion *discussion_;
    CommentCover *commentCover_;
    WatchSection *comments_;
    QDialog *transcriptDialog_ = nullptr;
    QPushButton *copyTranscript_;
    QComboBox *language_;
    QTextBrowser *transcript_;
    QPushButton *retryTranscript_;
    QPushButton *exportTranscript_;
    QJsonArray transcriptLines_;
    WatchSection *notebook_;
    QTextBrowser *notes_;
    QPointer<QDialog> noteEditor_;
    Items noteRows_;
};

QDialog *showProfiles(App &app, QWidget *parent);

}
