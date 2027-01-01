#pragma once

#include "core/models.h"
#include <QHash>
#include <QJsonArray>
#include <QObject>
#include <QSqlDatabase>
#include <QVariant>

namespace videre {

class Store : public QObject {
    Q_OBJECT
public:
    explicit Store(const QString &root, QObject *parent = nullptr);
    ~Store() override;
    QString root() const;
    QString profileDir() const;
    QString profileId() const;
    QMap<QString, QString> profiles() const;
    QString addProfile(const QString &name);
    bool renameProfile(const QString &id, const QString &name);
    bool removeProfile(const QString &id);
    bool switchProfile(const QString &id);
    QVariant setting(const QString &key, const QVariant &fallback = {}) const;
    void setSetting(const QString &key, const QVariant &value);
    QList<Instance> instances() const;
    void setInstances(const QList<Instance> &instances);
    Items items(const QString &collection, int limit = -1, int offset = 0) const;
    Items discoveryItems(const QString &collection, bool music, int limit = 500) const;
    Items itemsByKeys(const QString &collection, const QStringList &mediaKeys) const;
    QHash<QString, qint64> progress(const Items &items) const;
    QStringList collections() const;
    int count(const QString &collection) const;
    bool contains(const QString &collection, const MediaItem &item) const;
    void save(const QString &collection, const MediaItem &item);
    void remove(const QString &collection, const MediaItem &item);
    void replace(const QString &collection, const Items &items);
    enum class PlaylistMove { Up, Down };
    void movePlaylistItem(const QString &bucket, const MediaItem &item, PlaylistMove direction);
    qsizetype savePlaybackQueue(const Items &items, int selected, qsizetype unchangedPrefix,
                                qsizetype changedEnd = -1);
    bool replaceCollections(const QString &expectedProfile, const QMap<QString, Items> &collections,
                            QString *error, const QString &moveFrom = {}, const QString &moveTo = {});
    void clear(const QString &collection);
    void removeMusicHistory(const QString &trackId = {}, qint64 playedAt = -1, const QString &eventId = {});
    qint64 progress(const MediaItem &item) const;
    void setProgress(const MediaItem &item, qint64 ms);
    QJsonObject exportProfile() const;
    QJsonArray exportProfiles() const;
    bool importProfile(const QJsonObject &data, bool replace, QString *error);
    bool restoreProfiles(const QJsonArray &records, QString *error);
signals:
    void profileAboutToChange();
    void profileChanged();
    void profileRemoved(const QString &profile, const QStringList &enabledSettings);
    void historyErased(const QString &videoId, bool portable = true);
    void musicHistoryErased(const QString &trackId, qint64 playedAt);
    void instancesChanged();
    void settingChanged(const QString &key);
    void collectionChanged(const QString &collection);
private:
    QString root_;
    QString profile_;
    QSqlDatabase db_;
};

}
