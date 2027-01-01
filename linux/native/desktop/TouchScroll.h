#pragma once

#include <QAbstractScrollArea>
#include <QScroller>
#include <QVariant>

namespace videre {

inline void enableTouchScroll(QAbstractScrollArea *area) {
    auto *viewport = area->viewport();
    QScroller::grabGesture(viewport, QScroller::TouchGesture);
    auto *scroller = QScroller::scroller(viewport);
    auto properties = scroller->scrollerProperties();
    const auto noBounce = QVariant::fromValue(QScrollerProperties::OvershootAlwaysOff);
    properties.setScrollMetric(QScrollerProperties::HorizontalOvershootPolicy, noBounce);
    properties.setScrollMetric(QScrollerProperties::VerticalOvershootPolicy, noBounce);
    scroller->setScrollerProperties(properties);
}

}
