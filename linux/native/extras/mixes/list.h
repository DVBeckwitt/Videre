#pragma once

#include "mixes.h"
#include <QAbstractListModel>
#include <QListView>
#include <QSortFilterProxyModel>

namespace videre::mixes {

class Tracks final : public QAbstractListModel {
    Items rows;
public:
    explicit Tracks(QObject *parent) : QAbstractListModel(parent) {}
    int rowCount(const QModelIndex &parent) const override { return parent.isValid() ? 0 : rows.size(); }
    QVariant data(const QModelIndex &index, int role) const override;
    const Items &items() const { return rows; }
    void reset(Items items);
};

class TrackList final : public QListView {
    Tracks model;
    QSortFilterProxyModel filtered;
public:
    explicit TrackList(QWidget *parent = nullptr);
    const Items &items() const { return model.items(); }
    void reset(Items items, const QList<int> &selected = {});
    void filter(const QString &text);
    QList<int> selected() const;
    void selectRows(const QList<int> &selected);
    Items selectionOrAll() const;
};

struct Draft {
    Items items;
    QList<int> selected;
    void shift(bool upwards);
    void remove();
    QList<int> duplicates() const;
};

QString makeCover(const QString &file);
QString playlistName(Store &store, QWidget *parent, const QString &suggestion);
MediaItem playlist(const QString &name);

}
