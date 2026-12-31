// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#include "charts.h"

#include <QDateTime>
#include <QHelpEvent>
#include <QPainter>
#include <QToolTip>
#include <QTextDocument>

namespace videre::listening {
namespace {
QString sourceName(Origin origin) {
    switch (origin) {
    case Origin::Catalog:
        return QCoreApplication::translate("Listening", "Catalog");
    case Origin::Device:
        return QCoreApplication::translate("Listening", "Device");
    case Origin::Download:
        return QCoreApplication::translate("Listening", "Download");
    case Origin::All:
        return {};
    }
    return {};
}
}

QString duration(qint64 microseconds) {
    if (microseconds < 0)
        return QStringLiteral("—");
    const auto seconds = microseconds / 1'000'000;
    const auto minutes = seconds / 60;
    if (minutes >= 60)
        return QCoreApplication::translate("Listening", "%1 h %2 min").arg(minutes / 60).arg(minutes % 60);
    return QCoreApplication::translate("Listening", "%1 min %2 s").arg(minutes).arg(seconds % 60);
}

ChartModel::ChartModel(const History &history, QObject *parent)
    : QAbstractTableModel(parent), history(history) {}

void ChartModel::reset(View selected, const Summary &stats, const QMap<QString, int> &currentRatings) {
    beginResetModel();
    view = selected;
    ratings = currentRatings;
    timeline.clear();
    rows.clear();
    switch (view) {
    case View::Timeline:
        timeline = stats.timeline;
        headings = {tr("Recording"), tr("Artist"), tr("Played"), tr("Source"), tr("Listened"), tr("Rating")};
        break;
    case View::Songs:
        rows = stats.songs;
        headings = {tr("Recording"), tr("Artist"), tr("Plays"), tr("Listened"), tr("Rating")};
        break;
    case View::Artists:
        rows = stats.artists;
        headings = {tr("Artist"), tr("Plays"), tr("Listened")};
        break;
    case View::Albums:
        rows = stats.albums;
        headings = {tr("Album"), tr("Artist"), tr("Plays"), tr("Listened")};
        break;
    case View::Playlists:
        rows = stats.playlists;
        headings = {tr("Playlist"), tr("Plays"), tr("Listened")};
        break;
    case View::Recap:
        headings.clear();
        break;
    }
    endResetModel();
}

void ChartModel::updateElapsed(const Summary &stats) {
    switch (view) {
    case View::Recap:
        return;
    case View::Timeline:
        emit dataChanged(index(0, 4), index(0, 4));
        return;
    case View::Songs:
        rows = stats.songs;
        break;
    case View::Artists:
        rows = stats.artists;
        break;
    case View::Albums:
        rows = stats.albums;
        break;
    case View::Playlists:
        rows = stats.playlists;
        break;
    }
    const int column = view == View::Albums || view == View::Songs ? 3 : 2;
    for (int i = 0; i < rows.size(); ++i)
        if (rows.at(i).indices.contains(0))
            emit dataChanged(index(i, column), index(i, column));
}

int ChartModel::rowCount(const QModelIndex &parent) const {
    return parent.isValid() ? 0 : static_cast<int>(view == View::Timeline ? timeline.size() : rows.size());
}

int ChartModel::columnCount(const QModelIndex &parent) const {
    return parent.isValid() ? 0 : static_cast<int>(headings.size());
}

QVariant ChartModel::headerData(int section, Qt::Orientation orientation, int role) const {
    if (role == Qt::DisplayRole && orientation == Qt::Horizontal)
        return headings.value(section);
    return QAbstractTableModel::headerData(section, orientation, role);
}

QString ChartModel::stars(const QString &id) const {
    const int rating = ratings.value(id);
    return rating ? QString(rating, QChar(0x2605)) : QStringLiteral("—");
}

QVariant ChartModel::data(const QModelIndex &index, int role) const {
    if (!index.isValid() || index.row() >= rowCount() || index.column() >= columnCount() ||
        (role != Qt::DisplayRole && role != Qt::AccessibleTextRole && role != Qt::ToolTipRole))
        return {};
    if (role == Qt::ToolTipRole)
        return Qt::convertFromPlainText(data(index, Qt::DisplayRole).toString());
    const auto col = index.column();
    if (view == View::Timeline) {
        const auto &event = history.events.at(timeline.at(index.row()));
        switch (col) {
        case 0:
            return event.title.isEmpty() ? tr("Unknown recording") : event.title;
        case 1:
            return event.artist;
        case 2:
            return QLocale().toString(QDateTime::fromMSecsSinceEpoch(event.startedMs), QLocale::ShortFormat);
        case 3:
            return event.legacy ? tr("%1 · previous history").arg(sourceName(event.origin)) : sourceName(event.origin);
        case 4:
            return duration(event.heardUs);
        case 5:
            return stars(event.trackId);
        }
    }
    const auto &entry = rows.at(index.row());
    const int countColumn = view == View::Songs || view == View::Albums ? 2 : 1;
    if (!col)
        return entry.title.isEmpty() ? tr("Unknown") : entry.title;
    if (col == countColumn)
        return entry.indices.size();
    if (col == countColumn + 1)
        return duration(entry.heardUs);
    if (col == countColumn + 2)
        return stars(entry.key);
    return entry.subtitle;
}

QList<int> ChartModel::indices(int row) const {
    if (row < 0 || row >= rowCount())
        return {};
    if (view == View::Timeline)
        return {timeline.at(row)};
    return rows.at(row).indices;
}

Activity::Activity(QWidget *parent) : QWidget(parent) {
    setMinimumHeight(fontMetrics().height() * 6);
    setAccessibleName(tr("Recorded plays by date"));
}

void Activity::updateCounts(const QMap<QDate, int> &calendar, int year, int month) {
    const int count = month ? QDate(year, month, 1).daysInMonth() : 12;
    values.fill(0, count);
    labels.clear();
    maximum = 0;
    for (int i = 1; i <= count; ++i)
        labels.append(month ? locale().toString(i) : locale().standaloneMonthName(i, QLocale::ShortFormat));
    for (auto it = calendar.cbegin(); it != calendar.cend(); ++it) {
        const auto at = month ? it.key().day() : it.key().month();
        maximum = std::max(maximum, values[at - 1] += it.value());
    }
    QStringList counts;
    for (int i = 0; i < count; ++i)
        counts.append(tr("%1 · %2 plays").arg(labels.at(i)).arg(values.at(i)));
    setAccessibleDescription(counts.join(", "));
    update();
}

QRect Activity::graph() const {
    const int line = fontMetrics().height();
    return rect().adjusted(0, line, 0, -line - 2);
}

void Activity::paintEvent(QPaintEvent *) {
    if (values.isEmpty())
        return;
    QPainter painter(this);
    const auto area = graph();
    const auto line = fontMetrics().height();
    const double step = area.width() / double(values.size());
    int labelWidth = 0;
    for (const auto &label : std::as_const(labels))
        labelWidth = std::max(labelWidth, fontMetrics().horizontalAdvance(label) + 4);
    const int interval = qMax(1, qCeil(labelWidth / qMax(step, 1.0)));
    for (int i = 0; i < values.size(); ++i) {
        const int left = qRound(i * step);
        const int width = qMax(1, qRound((i + 1) * step) - left);
        const int height = maximum ? qRound(area.height() * (values.at(i) / double(maximum))) : 0;
        const int gap = qMax(1, width / 8);
        const int top = area.bottom() + 1 - height;
        painter.fillRect(left + gap, top, qMax(1, width - 2 * gap), height, palette().highlight());
        painter.setPen(palette().text().color());
        if (i % interval == 0) {
            const int size = fontMetrics().horizontalAdvance(labels.at(i));
            const int x = qBound(0, left + (width - size) / 2, qMax(0, area.width() - size));
            painter.drawText(QRect(x, area.bottom() + 2, size, line), Qt::AlignCenter, labels.at(i));
        }
        const auto count = locale().toString(values.at(i));
        if (height && fontMetrics().horizontalAdvance(count) < width)
            painter.drawText(QRect(left, top - line, width, line), Qt::AlignCenter, count);
    }
    painter.setPen(palette().mid().color());
    painter.drawLine(area.bottomLeft(), area.bottomRight());
}

bool Activity::event(QEvent *event) {
    if (event->type() == QEvent::ToolTip && !values.isEmpty() && width() > 0) {
        const auto *help = static_cast<QHelpEvent *>(event);
        const int index = static_cast<int>(help->pos().x() * values.size() / width());
        if (index >= 0 && index < values.size()) {
            QToolTip::showText(help->globalPos(), tr("%1 · %2 plays").arg(labels.at(index)).arg(values.at(index)), this);
            return true;
        }
    }
    return QWidget::event(event);
}

}
