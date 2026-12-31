#pragma once

#include "feeds.h"

namespace videre {

class App;
void installCommunity(App &app);

namespace community {

struct Status {
    bool refreshing = false;
    bool failed = false;
    bool available = false;
    qint64 updatedMs = 0;
    qint64 version = 0;
};

class Community final : public QObject {
    Q_OBJECT
public:
    explicit Community(Store &store, QObject *parent = nullptr, QNetworkAccessManager *manager = nullptr,
                       Feeds::Verifier verifier = verifyManifest);
    void attach(App &app);
    Action action(Rule rule) const;
    bool setAction(Rule rule, Action action);
    bool useRecommended();
    bool enabled(List source) const;
    Status status(List source) const;
    QStringList exceptions(List source) const;
    bool addException(List source, const QString &identity);
    bool removeException(List source, const QString &identity);
    void refresh(List source);
    QList<Match> matches(const MediaItem &item, bool music = false);

signals:
    void changed();
    void filtersChanged();

private:
    void reload();
    bool saveActions(const Rules &rules);
    bool updateExceptions(List source, const QStringList &values);

    Store &store_;
    Feeds feeds_;
    Matcher matcher_;
    QString profile_;
    bool youtubeFailed_ = false;
    bool musicFailed_ = false;
    qint64 youtubeVersion_ = 0;
    qint64 musicVersion_ = 0;
    bool updating_ = false;
};

}
}
