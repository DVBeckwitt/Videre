#pragma once

#include <QPainter>
#include <QPainterPath>
#include <initializer_list>

namespace videre {

enum class SettingsIcon { Stable, Voice, Ambient, Audio, Captions, Sleep, Speed, Quality, More, Back, Right };

inline void drawSettingsIcon(QPainter &painter, const QRectF &rect, SettingsIcon icon, const QColor &color) {
    if (rect.isEmpty())
        return;

    const qreal side = qMin(rect.width(), rect.height());
    painter.save();
    painter.setRenderHint(QPainter::Antialiasing);
    painter.translate(rect.center() - QPointF(side / 2, side / 2));
    painter.scale(side / 22, side / 22);
    painter.setBrush(Qt::NoBrush);
    painter.setPen(QPen(color, 1.9, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
    const auto stroke = [&painter](std::initializer_list<QPointF> points) {
        painter.drawPolyline(points.begin(), int(points.size()));
    };

    switch (icon) {
    case SettingsIcon::Stable:
        painter.drawEllipse(QPointF(11, 11), 9.9, 9.9);
        painter.drawLine(5, 10, 5, 12);
        painter.drawLine(9, 8, 9, 14);
        painter.drawLine(13, 6, 13, 16);
        painter.drawLine(17, 9, 17, 13);
        break;
    case SettingsIcon::Voice: {
        static const auto speaker = [] {
            QPainterPath path;
            path.moveTo(11, 2);
            path.lineTo(3.5, 6.8);
            path.cubicTo(0.3, 8.8, 0.3, 13.2, 3.5, 15.2);
            path.lineTo(11, 20);
            path.closeSubpath();
            return path;
        }();
        painter.drawPath(speaker);
        painter.drawArc(QRectF(4, 5, 13, 12), -45 * 16, 90 * 16);
        painter.drawArc(QRectF(0, 1, 21, 20), -45 * 16, 90 * 16);
        break;
    }
    case SettingsIcon::Ambient:
        painter.drawRoundedRect(QRectF(3, 6, 16, 10), 1, 1);
        for (int x : {5, 11, 17}) {
            const int edge = x + (x - 11) / 3;
            painter.drawLine(x, 3, edge, 1);
            painter.drawLine(x, 19, edge, 21);
        }
        break;
    case SettingsIcon::Audio: {
        painter.drawEllipse(QPointF(9, 6.5), 4, 4);
        static const auto shoulders = [] {
            QPainterPath path;
            path.moveTo(2, 20);
            path.cubicTo(2, 10.7, 16, 10.7, 16, 20);
            return path;
        }();
        painter.drawPath(shoulders);
        painter.drawArc(QRectF(5.5, 0.5, 12, 12), -36 * 16, 72 * 16);
        painter.drawArc(QRectF(2.5, -2.5, 18, 18), -36 * 16, 72 * 16);
        break;
    }
    case SettingsIcon::Captions:
        painter.drawRoundedRect(QRectF(1.2, 3, 19.6, 16), 1.5, 1.5);
        for (qreal x : {5.0, 12.5})
            painter.drawArc(QRectF(x, 8, 5, 6), 45 * 16, 270 * 16);
        break;
    case SettingsIcon::Sleep: {
        static const auto moon = [] {
            QPainterPath path;
            path.moveTo(9, 2.5);
            path.cubicTo(6.5, 10, 12, 16, 19.5, 13.5);
            path.cubicTo(17, 22.5, 3, 22, 2.5, 12);
            path.cubicTo(2.2, 7.3, 5, 3.7, 9, 2.5);
            return path;
        }();
        painter.drawPath(moon);
        stroke({{13.5, 3}, {19, 3}, {13.5, 9}, {19, 9}});
        break;
    }
    case SettingsIcon::Speed: {
        painter.drawArc(QRectF(1.2, 1.2, 19.6, 19.6), 52 * 16, 310 * 16);
        painter.setPen(Qt::NoPen);
        painter.setBrush(color);
        painter.drawEllipse(QPointF(11, 11), 1.8, 1.8);
        constexpr QPointF needle[]{{10.2, 9.4}, {20, 6.5}, {11.8, 12.6}};
        painter.drawPolygon(needle, 3);
        break;
    }
    case SettingsIcon::Quality:
        for (int y : {6, 16}) {
            const int x = y == 6 ? 8 : 14;
            painter.drawLine(2, y, x - 3, y);
            painter.drawLine(x + 3, y, 20, y);
            painter.drawEllipse(QPointF(x, y), 3, 3);
        }
        break;
    case SettingsIcon::More:
        painter.setPen(Qt::NoPen);
        painter.setBrush(color);
        for (int x : {4, 11, 18})
            painter.drawEllipse(QPointF(x, 11), 1.75, 1.75);
        break;
    case SettingsIcon::Back:
    case SettingsIcon::Right:
        if (icon == SettingsIcon::Back) {
            painter.translate(22, 0);
            painter.scale(-1, 1);
        }
        stroke({{8, 5}, {14, 11}, {8, 17}});
        break;
    }
    painter.restore();
}

}
