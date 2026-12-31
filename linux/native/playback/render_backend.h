#pragma once

#include <QByteArray>

namespace videre::render {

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
