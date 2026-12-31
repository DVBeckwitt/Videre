#pragma once

#include "Track.h"

#include <QByteArray>
#include <QImage>

class QWidget;

namespace videre::library {

inline constexpr QStringView tagSeparatorOptions = u",;/+&";
std::optional<QString> chooseTagSeparators(QWidget *parent, const QString &current);

struct ScanReport;
void showScanReport(QWidget *parent, const ScanReport &report);

struct Cover {
    QByteArray bytes;
    QImage preview;
};

Cover loadCover(const QString &path);

struct TrackEdit {
    Track track;
    std::optional<QByteArray> artwork;
};

void showTrackInfo(QWidget *parent, const Track &track, bool showArtwork);
std::optional<TrackEdit> editTrackDialog(QWidget *parent, const Track &track);
std::optional<QString> renameTrackDialog(QWidget *parent, const Track &track);

}
