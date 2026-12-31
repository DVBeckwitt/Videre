// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#pragma once

#include "charts.h"
#include "core/app.h"

#include <QCoreApplication>
#include <QDialog>
#include <QTimer>

class QCheckBox;
class QComboBox;
class QDateEdit;
class QLabel;
class QLineEdit;
class QStackedWidget;
class QTabBar;
class QTableView;

namespace videre::listening {

class Panel final : public QDialog {
    Q_DECLARE_TR_FUNCTIONS(Panel)
public:
    Panel(App &app, QWidget *parent);

private:
    enum class Playback { Play, Shuffle, Queue };

    QWidget *filters();
    QWidget *recapFilters();
    QWidget *recapBody();
    QWidget *actions();
    void beginLoading();
    void readNextPage();
    void updatePeriods();
    void refresh();
    void showTotals();
    void displayChart();
    void updateActions();
    void playSelection(Playback action);
    MediaItem chartTarget() const;
    void openChart();
    void confirmRemoval(bool clearAll, bool oneEvent);
    void exportRecap();
    View view() const;
    Filter selectedFilter() const;
    QList<int> selection() const;
    bool active() const;
    bool ready() const;

    App &app;
    Store &store;
    const QString profile;
    History history;
    Summary stats;
    QMap<QString, int> ratings;
    ChartModel model;
    QTimer loader;
    QTimer reload;
    int historyChanges = 0;
    int ledgerChanges = 0;
    int loaded = 0;
    quint64 revision = 0;
    bool readingEvents = false;
    bool loading = true;

    QCheckBox *pause;
    QTabBar *tabs;
    QStackedWidget *controls;
    QComboBox *period;
    QComboBox *origin;
    QComboBox *rating;
    QDateEdit *firstDay;
    QDateEdit *lastDay;
    QLineEdit *search;
    QComboBox *year;
    QComboBox *month;
    QLabel *totals;
    QLabel *coverage;
    QStackedWidget *pages;
    QTableView *table;
    Activity *activity;
    QLabel *topSongs;
    QLabel *topArtists;
    QPushButton *play;
    QPushButton *shuffle;
    QPushButton *openGroup;
    QPushButton *queue;
    QPushButton *rate;
    QPushButton *exportButton;
    QAction *removeEvent;
    QAction *forgetTrack;
    QAction *clear;
};

}
