#pragma once

#include "core/community_rules.h"
#include "core/models.h"

#include <QDateTime>
#include <QHash>
#include <QMap>
#include <QSet>

namespace videre::community {

enum class List { Aislist, Aimusic };
enum class Action { Off, Label, Hide };
enum class Rule { YoutubeBlock, YoutubeWarn, Music };

struct Snapshot {
    qint64 version = 0;
    QDateTime generatedAt;
    QDateTime checkedAt;
    QSet<QString> blockIds, blockHandles, warnIds, warnHandles;
};

struct Match {
    List source;
    Action action;
    bool warning;
    QString identity;
};

struct Rules {
    Action youtubeBlock = Action::Off;
    Action youtubeWarn = Action::Off;
    Action music = Action::Off;
    QSet<QString> youtubeExceptions, musicExceptions;

    bool enabled(List source) const;
};

class Matcher {
  public:
    Rules rules;

    void setSnapshot(List source, Snapshot snapshot);
    void clearAliases();
    QList<Match> match(const MediaItem &item, bool music = false);
    QList<Match> match(const QString &authorId, const QString &authorUrl, bool music = false);

  private:
    struct Alias {
        QString handle;
        quint64 order;
    };

    void remember(const QString &id, const QString &handle);
    void forget(const QString &id);

    Snapshot youtubeList, musicList;
    QHash<QString, Alias> handlesById;
    QHash<QString, QString> idsByHandle;
    QMap<quint64, QString> insertionOrder;
    quint64 nextOrder = 0;
};

}
