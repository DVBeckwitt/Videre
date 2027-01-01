#pragma once

#include <QByteArray>
#include <QImage>

namespace videre::render {

inline QImage *rasterTarget(QPaintDevice *device, QSize pixels)
{
    auto *image = dynamic_cast<QImage *>(device);
    if (!image || image->isNull() || !image->isDetached() || image->paintingActive() ||
        image->size() != pixels || image->bytesPerLine() != pixels.width() * qsizetype(sizeof(QRgb)) ||
        reinterpret_cast<quintptr>(image->constBits()) % alignof(QRgb) != 0)
        return nullptr;
    switch (image->format()) {
    case QImage::Format_RGB32:
    case QImage::Format_ARGB32:
    case QImage::Format_ARGB32_Premultiplied:
        return image;
    default:
        return nullptr;
    }
}

inline bool softwareRequested(const QByteArray &setting)
{
    const auto value = setting.trimmed().toLower();
    return value == "1" || value == "true" || value == "yes" || value == "on";
}

inline bool softwareRenderer(const QByteArray &name)
{
    const auto renderer = name.toLower();
    return renderer.contains("llvmpipe") || renderer.contains("softpipe") ||
           renderer.contains("swrast") || renderer.contains("software rasterizer") ||
           renderer.contains("swiftshader") || renderer.contains("lavapipe");
}

}
