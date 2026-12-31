#pragma once

#include "core/store.h"

#include <QDateTime>
#include <QSet>
#include <QTimeZone>
#include <QUuid>
#include <algorithm>
#include <utility>

namespace videre::library {

struct DeletedPlaylist {
    QString id;
    QString title;
    int count;
    QDateTime deletedAt;
    QDateTime expiresAt;
};

namespace recovery {

inline const QString activePrefix = QStringLiteral("playlist:");
inline const QString deletedPrefix = QStringLiteral("deletedPlaylist:");
inline const QString shortcutKey = QStringLiteral("musicPlaylistShortcuts");
inline constexpr int retentionDays = 30;

inline bool reject(QString *error, const QString &text) {
    if (error)
        *error = text;
    return false;
}

inline bool validName(const QString &name) {
    return !name.trimmed().isEmpty() && name.size() <= 256 && name.isValidUtf16() &&
           std::none_of(name.cbegin(), name.cend(),
                        [](QChar c) { return c.category() == QChar::Other_Control; });
}

inline DeletedPlaylist summary(const MediaItem &row) {
    const auto date =
        QDateTime::fromMSecsSinceEpoch(row.extra.value("deletedAt").toInteger(), QTimeZone::utc());
    return {row.id, row.title, row.extra.value("count").toInt(-1), date, date.addDays(retentionDays)};
}

struct Archive {
    Items rows;
    QMap<QString, Items> updates;
    QList<int> shortcutPositions;

    qsizetype reserveShortcut(qsizetype index) const {
        for (const auto position : shortcutPositions) {
            if (position > index)
                break;
            ++index;
        }
        return index;
    }

    qsizetype releaseShortcut(int position) const {
        const auto before = std::lower_bound(shortcutPositions.cbegin(), shortcutPositions.cend(), position);
        return position - (before - shortcutPositions.cbegin());
    }

    bool read(const Store &store, const QDateTime &now, QString *error) {
        if (error)
            error->clear();
        if (!now.isValid() || now.toMSecsSinceEpoch() < 0)
            return reject(error, QObject::tr("Invalid playlist recovery date."));
        int removed = 0;
        int previous = -1;
        QSet<QString> ids;
        QList<int> removedShortcuts;
        const auto records = store.items("deletedPlaylists");
        for (auto row : records) {
            const auto id = QUuid(row.id);
            const auto slot = row.extra.value("position").toInt(-1);
            const auto shortcut = row.extra.value("shortcut").toInt(-1);
            const auto info = summary(row);
            const auto original = MediaItem::fromJson(row.extra.value("playlist").toObject());
            if (row.kind != Kind::Playlist || id.isNull() || row.id != id.toString(QUuid::WithoutBraces) ||
                ids.contains(row.id) || row.extra.value("version").toInt() != 1 || slot <= previous ||
                row.extra.value("deletedAt").toInteger(-1) < 0 || !info.expiresAt.isValid() ||
                info.expiresAt <= info.deletedAt || info.count < 0 || original.kind != Kind::Playlist ||
                original.id != activePrefix + row.title || !validName(row.title))
                return reject(
                    error, QObject::tr("Could not verify the deleted playlists. No playlist was changed."));
            previous = slot;
            ids.insert(row.id);
            if (info.expiresAt <= now) {
                if (shortcut >= 0)
                    removedShortcuts.append(shortcut);
                updates.insert(deletedPrefix + row.id, {});
                ++removed;
                continue;
            }
            if (removed)
                row.extra["position"] = slot - removed;
            rows.append(std::move(row));
        }
        std::sort(removedShortcuts.begin(), removedShortcuts.end());
        for (auto &row : rows) {
            const auto shortcut = row.extra.value("shortcut").toInt(-1);
            if (shortcut < 0)
                continue;
            const auto before =
                std::lower_bound(removedShortcuts.cbegin(), removedShortcuts.cend(), shortcut);
            const auto position = shortcut - int(before - removedShortcuts.cbegin());
            if (position != shortcut)
                row.extra["shortcut"] = position;
            shortcutPositions.append(position);
        }
        std::sort(shortcutPositions.begin(), shortcutPositions.end());
        return true;
    }

    bool save(Store &store, const QString &profile, QString *error, const QString &from = {},
              const QString &to = {}) {
        updates.insert("deletedPlaylists", rows);
        return store.replaceCollections(profile, updates, error, from, to);
    }
};

}

inline QList<DeletedPlaylist> deletedPlaylists(const Store &store,
                                               QDateTime now = QDateTime::currentDateTimeUtc()) {
    recovery::Archive archive;
    if (!archive.read(store, now, nullptr))
        return {};
    QList<DeletedPlaylist> entries;
    entries.reserve(archive.rows.size());
    for (const auto &row : std::as_const(archive.rows))
        entries.append(recovery::summary(row));
    std::stable_sort(entries.begin(), entries.end(),
                     [](const auto &a, const auto &b) { return a.deletedAt > b.deletedAt; });
    return entries;
}

inline bool purgePlaylists(Store &store, QString *error = nullptr,
                           QDateTime now = QDateTime::currentDateTimeUtc()) {
    recovery::Archive archive;
    if (!archive.read(store, now, error))
        return false;
    return archive.updates.isEmpty() || archive.save(store, store.profileId(), error);
}

inline bool deletePlaylist(Store &store, const QString &collection, QString *error = nullptr,
                           QDateTime now = QDateTime::currentDateTimeUtc()) {
    const auto profile = store.profileId();
    const auto name = collection.mid(recovery::activePrefix.size());
    if (!collection.startsWith(recovery::activePrefix) || !recovery::validName(name))
        return recovery::reject(error, QObject::tr("Choose a local playlist."));
    recovery::Archive archive;
    if (!archive.read(store, now, error))
        return false;
    const auto expiry = now.toUTC().addDays(recovery::retentionDays);
    if (!expiry.isValid() || expiry <= now)
        return recovery::reject(error, QObject::tr("Invalid playlist recovery date."));
    auto active = store.items("playlists");
    const auto count = store.count(collection);
    auto index = active.size();
    for (qsizetype i = 0; i < active.size(); ++i) {
        const auto &entry = active.at(i);
        if (entry.id != collection)
            continue;
        if (entry.kind != Kind::Playlist || index != active.size())
            return recovery::reject(error, QObject::tr("Could not identify this playlist."));
        index = i;
    }
    MediaItem header;
    if (index < active.size()) {
        header = active.takeAt(index);
    } else if (count > 0) {
        header.kind = Kind::Playlist;
        header.id = collection;
        header.title = name;
    } else {
        return recovery::reject(error, QObject::tr("This playlist is no longer available."));
    }

    qsizetype slot = 0;
    while (slot < archive.rows.size() &&
           archive.rows.at(slot).extra.value("position").toInteger() <= index + slot)
        ++slot;
    const auto shortcuts = store.setting(recovery::shortcutKey).toStringList();
    MediaItem row;
    row.kind = Kind::Playlist;
    row.id = QUuid::createUuid().toString(QUuid::WithoutBraces);
    row.title = name;
    row.extra = {{"version", 1},
                 {"playlist", header.toJson()},
                 {"count", count},
                 {"deletedAt", now.toMSecsSinceEpoch()},
                 {"position", index + slot},
                 {"shortcut", archive.reserveShortcut(shortcuts.indexOf(collection))}};
    archive.rows.insert(slot, row);
    archive.updates.insert("playlists", active);
    if (!archive.save(store, profile, error, collection, recovery::deletedPrefix + row.id))
        return false;
    if (store.profileId() == profile && shortcuts.contains(collection)) {
        auto current = store.setting(recovery::shortcutKey).toStringList();
        if (current.removeAll(collection))
            store.setSetting(recovery::shortcutKey, current);
    }
    return true;
}

inline bool restorePlaylist(Store &store, const QString &id, const QString &name, QString *error = nullptr,
                            QDateTime now = QDateTime::currentDateTimeUtc()) {
    const auto profile = store.profileId();
    const auto title = name.trimmed();
    if (!recovery::validName(title))
        return recovery::reject(error, QObject::tr("Enter a playlist name of 1 to 256 characters."));
    recovery::Archive archive;
    if (!archive.read(store, now, error))
        return false;
    const auto target = recovery::activePrefix + title;
    const auto source = recovery::deletedPrefix + id;
    const auto selected = std::find_if(archive.rows.cbegin(), archive.rows.cend(),
                                       [&](const MediaItem &row) { return row.id == id; });
    if (selected == archive.rows.cend())
        return recovery::reject(error, QObject::tr("This deleted playlist is no longer available."));
    const auto slot = selected - archive.rows.cbegin();
    const auto &data = selected->extra;
    if (store.count(source) != data.value("count").toInt())
        return recovery::reject(error, QObject::tr("This playlist is incomplete. No playlist was changed."));
    auto active = store.items("playlists");
    if (store.collections().contains(target, Qt::CaseInsensitive) ||
        std::any_of(active.cbegin(), active.cend(),
                    [&](const MediaItem &item) { return item.id.compare(target, Qt::CaseInsensitive) == 0; }))
        return recovery::reject(error, QObject::tr("This name is already in use. Choose a different name."));
    auto header = MediaItem::fromJson(data.value("playlist").toObject());
    const auto portable = header.extra.value("portablePlaylistId").toString();
    if (!portable.isEmpty() && std::any_of(active.cbegin(), active.cend(), [&](const MediaItem &item) {
            return item.extra.value("portablePlaylistId").toString() == portable;
        }))
        return recovery::reject(error, QObject::tr("This playlist is already in your library."));
    const auto index = std::clamp<qsizetype>(data.value("position").toInt() - slot, 0, active.size());
    const auto shortcut = archive.releaseShortcut(data.value("shortcut").toInt(-1));
    if (header.id != target) {
        header.id = target;
        header.title = title;
    }
    active.insert(index, header);
    archive.rows.removeAt(slot);
    archive.updates.insert("playlists", active);
    if (!archive.save(store, profile, error, source, target))
        return false;
    if (store.profileId() == profile && shortcut >= 0) {
        auto shortcuts = store.setting(recovery::shortcutKey).toStringList();
        if (!shortcuts.contains(target)) {
            shortcuts.insert(std::min<qsizetype>(shortcut, shortcuts.size()), target);
            store.setSetting(recovery::shortcutKey, shortcuts);
        }
    }
    return true;
}

}
