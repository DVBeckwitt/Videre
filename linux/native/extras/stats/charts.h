// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#pragma once

#include "listening.h"
#include <QAbstractTableModel>
#include <QCoreApplication>
#include <QWidget>

namespace videre::listening {

enum class View { Timeline, Songs, Artists, Albums, Playlists, Recap };

QString duration(qint64 microseconds);

class ChartModel final : public QAbstractTableModel {
    Q_DECLARE_TR_FUNCTIONS(ChartModel)
public:
    explicit ChartModel(const History &history, QObject *parent);
    int rowCount(const QModelIndex &parent = {}) const override;
    int columnCount(const QModelIndex &parent = {}) const override;
    QVariant data(const QModelIndex &index, int role) const override;
    QVariant headerData(int section, Qt::Orientation orientation, int role) const override;
    void reset(View view, const Summary &stats, const QMap<QString, int> &ratings);
    QList<int> indices(int row) const;
    void updateElapsed(const Summary &stats);

private:
    QString stars(const QString &trackId) const;
    const History &history;
    View view = View::Timeline;
    QMap<QString, int> ratings;
    QList<Entry> rows;
    QList<int> timeline;
    QStringList headings;
};

class Activity final : public QWidget {
    Q_DECLARE_TR_FUNCTIONS(Activity)
public:
    explicit Activity(QWidget *parent);
    void updateCounts(const QMap<QDate, int> &calendar, int year, int month);

protected:
    void paintEvent(QPaintEvent *) override;
    bool event(QEvent *event) override;

private:
    QRect graph() const;
    QStringList labels;
    QList<int> values;
    int maximum = 0;
};

}
