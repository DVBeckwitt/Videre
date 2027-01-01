#pragma once

#include <QAbstractScrollArea>
#include <QApplication>
#include <QScrollBar>
#include <QWheelEvent>

namespace videre {

inline QAbstractScrollArea *enclosingScrollArea(QWidget *widget)
{
    for (auto *parent = widget->parentWidget(); parent; parent = parent->parentWidget()) {
        if (auto *area = qobject_cast<QAbstractScrollArea *>(parent))
            return area;
    }
    return nullptr;
}

inline bool scrollWatchPage(QWidget *widget, QWheelEvent *event)
{
    auto *area = enclosingScrollArea(widget);
    if (!area)
        return false;
    auto *bar = area->verticalScrollBar();
    if (bar->maximum() == bar->minimum())
        return false;
    if (event->angleDelta().y())
        QApplication::sendEvent(area->viewport(), event);
    else if (const int pixels = event->pixelDelta().y())
        bar->setValue(bar->value() - pixels);
    event->accept();
    return true;
}

}
