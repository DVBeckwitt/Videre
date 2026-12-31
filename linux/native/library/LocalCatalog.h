#pragma once

#include "Track.h"
#include "core/store.h"
#include <QSet>

class QWidget;

namespace videre::library {

class LocalCatalog {
  public:
    explicit LocalCatalog(Store &store);
    void loadProfile();
    void reset(const Tracks &tracks);
    const Tracks &tracks() const;
    const Track *find(const QString &path) const;
    const Track *match(const MediaItem &song) const;
    bool allows(const MediaItem &item) const;
    bool allowsClip(const Track &clip) const;
    bool allowsCollection(const QString &path) const;
    bool hidesExplicit() const;
    int hiddenCount() const;
    void hide(const Tracks &tracks);
    void exclude(const QString &folder);
    void hideExplicit(bool enabled);
    bool restore(QWidget *parent);

  private:
    void save();
    bool visible(const QString &path, bool explicitContent) const;
    Store &store;
    QString privateFolder;
    QVariantMap hidden;
    QSet<QString> explicitPaths;
    QSet<QString> excluded;
    bool suppressExplicit = false;
    Tracks songs;
    QHash<QString, qsizetype> byPath;
    QMultiHash<QString, qsizetype> byTitle;
};

}
