#pragma once

#include <QJsonObject>
#include <QRect>
#include <QUrl>
#include <algorithm>

namespace videre {

struct Storyboard {
    int width = 0;
    int height = 0;
    int count = 0;
    int interval = 0;
    int columns = 0;
    int rows = 0;
    int sheets = 0;

    static Storyboard fromJson(const QJsonObject &geometry) {
        Storyboard board{
            geometry.value("width").toInt(),           geometry.value("height").toInt(),
            geometry.value("count").toInt(),           geometry.value("interval").toInt(-1),
            geometry.value("storyboardWidth").toInt(), geometry.value("storyboardHeight").toInt(),
            geometry.value("storyboardCount").toInt()};
        constexpr int maxTileEdge = 1024;
        constexpr int maxSheetEdge = 8192;
        constexpr int maxSheetPixels = 4 * 1024 * 1024;
        if (board.width <= 0 || board.height <= 0 || board.count <= 0 || board.interval < 0 ||
            board.columns <= 0 || board.rows <= 0 || board.sheets <= 0 || board.width > maxTileEdge ||
            board.height > maxTileEdge || board.columns > maxSheetEdge / board.width ||
            board.rows > maxSheetEdge / board.height ||
            board.sheetSize().width() * board.sheetSize().height() > maxSheetPixels)
            return {};
        return board;
    }

    QJsonObject toJson() const {
        return {{"width", width},           {"height", height},           {"count", count},
                {"interval", interval},     {"storyboardWidth", columns}, {"storyboardHeight", rows},
                {"storyboardCount", sheets}};
    }

    int indexAt(qint64 positionMs, qint64 durationMs) const {
        if (!count || (!interval && durationMs <= 0))
            return -1;
        const auto time = durationMs > 0 ? std::clamp<qint64>(positionMs, 0, durationMs - 1)
                                         : std::max<qint64>(0, positionMs);
        const qint64 index = interval ? time / interval : qint64(__int128_t(time) * count / durationMs);
        return index < count && sheet(int(index)) >= 0 ? int(index) : -1;
    }

    int sheet(int index) const {
        if (index < 0 || index >= count)
            return -1;
        const int page = index / (columns * rows);
        return page < sheets ? page : -1;
    }

    QRect tile(int index) const {
        if (sheet(index) < 0)
            return {};
        return {index % columns * width, index / columns % rows * height, width, height};
    }

    QSize sheetSize() const { return {width * columns, height * rows}; }

    static QUrl sheetRequest(int sheet) {
        return sheet < 0 ? QUrl{} : QUrl("videre-storyboard:/" + QString::number(sheet));
    }
};

}
