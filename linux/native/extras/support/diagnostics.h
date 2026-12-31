#pragma once

#include "core/models.h"

#include <QAbstractListModel>
#include <QElapsedTimer>
#include <deque>

class QDialog;
class QMainWindow;

namespace videre {
class App;
}

namespace videre::support {

class Diagnostics final : public QAbstractListModel {
    Q_OBJECT

public:
    explicit Diagnostics(App &app);
    QDialog *dialog(QMainWindow &window);
    void updateFailed();

    int rowCount(const QModelIndex &parent = {}) const override;
    QVariant data(const QModelIndex &index, int role) const override;

signals:
    void measurementsChanged();

private:
    enum class Event { Catalog, Media, Playback, Update };
    enum class Outcome { Started, Failed, Cancelled, Ended };
    struct Entry {
        Event event;
        qint64 timestamp;
    };
    struct Sample {
        Outcome outcome;
        qint64 readyMs;
        qint64 progressMs;
    };

    static QString label(Event event);
    void record(Event event);
    void clear();
    void setPermitted(bool allowed);
    void setRecording(bool enabled);
    void observe(const PlayerState &state, bool resolving);
    void finish(Outcome outcome);
    QString summary() const;
    QWidget *eventsTab();
    QWidget *measurementsTab();

    std::deque<Entry> entries;
    std::deque<Sample> samples;
    bool permitted = false;
    bool recording = false;
    bool playbackError = false;
    QElapsedTimer clock;
    qint64 readyMs = -1;
    qint64 initialPosition = 0;
};

}
