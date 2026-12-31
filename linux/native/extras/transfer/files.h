#pragma once

#include <QByteArray>
#include <QString>
#include <functional>

class QImage;
class QWidget;

namespace videre::transfer {

inline constexpr qsizetype documentLimit = 10 * 1024 * 1024;
using IsCurrent = std::function<bool()>;

void chooseDestination(QWidget *parent, const QString &suggestion, const QString &filter,
                       std::function<void(const QString &)> selected);
QByteArray readDocument(const QString &path, QString &error);
bool saveDocument(const QString &path, const QByteArray &data, const IsCurrent &current, QString &error);
bool savePng(const QString &path, const QImage &image, const IsCurrent &current, QString &error);

}
