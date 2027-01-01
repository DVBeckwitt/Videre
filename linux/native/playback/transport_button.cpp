#include "transport_button.h"

#include <QApplication>
#include <QKeyEvent>
#include <QPainter>
#include <QPainterPath>
#include <QStyle>
#include <QStyleHints>
#include <QTransform>
#include <QVariantAnimation>
#if QT_VERSION >= QT_VERSION_CHECK(6, 12, 0)
#include <QAccessibilityHints>
#endif

namespace videre {

QString playbackTime(qint64 milliseconds) {
    const auto seconds = qMax<qint64>(0, milliseconds) / 1000;
    const auto hours = seconds / 3600;
    const auto minutes = seconds / 60 % 60;
    const auto time = QStringLiteral("%1:%2")
                          .arg(minutes, hours ? 2 : 1, 10, QLatin1Char('0'))
                          .arg(seconds % 60, 2, 10, QLatin1Char('0'));
    return hours ? QString::number(hours) + QLatin1Char(':') + time : time;
}

TransportButton::TransportButton(Icon icon, const QString &description, QWidget *parent, int size)
    : QToolButton(parent), icon_(icon), regularSize_(size) {
    setFixedSize(size, size);
    setCursor(Qt::PointingHandCursor);
    setFocusPolicy(Qt::StrongFocus);
    setAutoRaise(true);
    setActionIcon(icon, description);
}

void TransportButton::setActionIcon(Icon icon, const QString &description) {
    icon_ = icon;
    setAccessibleName(description);
    setToolTip(description);
    update();
}

void TransportButton::setSeekSeconds(int seconds) {
    seekSeconds_ = seconds;
    setActionIcon(icon_, icon_ == Rewind ? tr("Back %1 seconds").arg(seconds)
                                         : tr("Forward %1 seconds").arg(seconds));
}

void TransportButton::setEmphasized(bool emphasized) {
    emphasized_ = emphasized;
    update();
}

void TransportButton::setCompact(bool compact) {
    compact_ = compact;
    const int size = compact ? qMin(regularSize_, 34) : regularSize_;
    setFixedSize(size, size);
    update();
}

void TransportButton::setOverlay(bool overlay) {
    if (overlay_ == overlay)
        return;
    overlay_ = overlay;
    update();
}

void TransportButton::keyPressEvent(QKeyEvent *event) {
    if (!(event->modifiers() & ~Qt::KeypadModifier) &&
        (event->key() == Qt::Key_Return || event->key() == Qt::Key_Enter)) {
        event->accept();
        if (!event->isAutoRepeat())
            click();
        return;
    }
    QToolButton::keyPressEvent(event);
}

void TransportButton::enterEvent(QEnterEvent *event) {
    QToolButton::enterEvent(event);
    setHover(true);
}

void TransportButton::leaveEvent(QEvent *event) {
    QToolButton::leaveEvent(event);
    setHover(false);
}

void TransportButton::setHover(bool hovered) {
    if (fade_)
        fade_->stop();
    const qreal target = hovered && isEnabled() ? 1.0 : 0.0;
    if (hover_ == target)
        return;
    bool reduced = qApp->property("reduceMotion").toBool();
#if QT_VERSION >= QT_VERSION_CHECK(6, 12, 0)
    reduced |= qApp->styleHints()->accessibility()->motionPreference() == Qt::MotionPreference::ReducedMotion;
#endif
    constexpr int maxFeedbackMs = 140;
    const int duration = qBound(0, style()->styleHint(QStyle::SH_Widget_Animation_Duration, nullptr, this), maxFeedbackMs);
    if (!duration || reduced || !isVisible()) {
        hover_ = target;
        update();
        return;
    }
    if (!fade_) {
        fade_ = new QVariantAnimation(this);
        fade_->setEasingCurve(QEasingCurve::OutQuad);
        connect(fade_, &QVariantAnimation::valueChanged, this, [this](const QVariant &value) {
            hover_ = value.toReal();
            update();
        });
    }
    fade_->setDuration(duration);
    fade_->setStartValue(hover_);
    fade_->setEndValue(target);
    fade_->start();
}

void TransportButton::paintEvent(QPaintEvent *) {
    QPainter p(this);
    p.setRenderHint(QPainter::Antialiasing);
    const auto theme = palette();
    const bool prominent = emphasized_ && !overlay_;
    const auto accent = overlay_ ? QColor(197, 168, 255) : theme.highlight().color();
    const auto ink = overlay_      ? QColor(Qt::white)
                     : prominent   ? theme.highlightedText().color()
                     : isChecked() ? accent
                                   : theme.windowText().color();
    if (!isEnabled())
        p.setOpacity(0.42);
    const qreal hover = isEnabled() ? hover_ : 0.0;
    const int side = qMin(width(), height());
    const auto drawSurface = [&](int inset) {
        const auto bounds = rect().adjusted(inset, inset, -inset, -inset);
        if (overlay_) {
            const qreal radius = side / 2.0 - inset;
            p.drawEllipse(QPointF(width() / 2.0, height() / 2.0), radius, radius);
        } else if (compact_ && !emphasized_)
            p.drawRoundedRect(bounds, 10, 10);
        else
            p.drawEllipse(bounds);
    };
    if (prominent || isChecked() || hover > 0 || isDown()) {
        auto fill = accent;
        if (prominent)
            fill = isDown() ? fill.darker(120) : fill.lighter(100 + qRound(hover * 12));
        else
            fill.setAlpha(isDown() ? 96 : (isChecked() ? 52 : 0) + qRound(hover * 38));
        p.setPen(Qt::NoPen);
        p.setBrush(fill);
        drawSurface(overlay_ ? 2 : 3);
    }
    if (hasFocus()) {
        p.setBrush(Qt::NoBrush);
        p.setPen(QPen(accent, 1.8));
        drawSurface(1);
    }
    const qreal size = overlay_ ? qMin(26.0, side * 0.68) : qBound(16.0, width() * 0.61, 30.0);
    p.translate((width() - size) / 2, (height() - size) / 2);
    p.scale(size / 24, size / 24);
    p.setPen(QPen(ink, 1.9, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
    p.setBrush(Qt::NoBrush);
    const auto triangle = [&p, ink](qreal left, qreal top, qreal right, qreal bottom) {
        p.save();
        p.setBrush(ink);
        p.setPen(QPen(ink, 1.6, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
        p.drawPolygon(QPolygonF{{left, top}, {right, (top + bottom) / 2}, {left, bottom}});
        p.restore();
    };
    const auto reverse = [&p] {
        p.translate(24, 0);
        p.scale(-1, 1);
    };
    switch (icon_) {
    case Play:
        if (overlay_)
            triangle(6, 4, 20, 20);
        else
            triangle(7, 4.5, 19, 19.5);
        break;
    case Pause:
        p.setPen(Qt::NoPen);
        p.setBrush(ink);
        p.drawRoundedRect(QRect(5, 4, 5, 16), 1, 1);
        p.drawRoundedRect(QRect(14, 4, 5, 16), 1, 1);
        break;
    case Previous:
    case Next:
        if (icon_ == Previous)
            reverse();
        triangle(5, 5, 15, 19);
        p.fillRect(QRect(17, 4, 3, 16), ink);
        break;
    case Stop:
        p.setPen(Qt::NoPen);
        p.setBrush(ink);
        p.drawRoundedRect(QRect(5, 5, 14, 14), 2, 2);
        break;
    case Mute:
    case Low:
    case High:
        if (overlay_) {
            QPainterPath speaker;
            speaker.moveTo(12, 3.5);
            speaker.lineTo(5, 7.5);
            speaker.cubicTo(1, 10, 1, 14, 5, 16.5);
            speaker.lineTo(12, 20.5);
            speaker.closeSubpath();
            p.setBrush(ink);
            p.drawPath(speaker);
        } else {
            p.drawPolygon(QPolygon{{3, 9}, {7, 9}, {12, 5}, {12, 19}, {7, 15}, {3, 15}});
        }
        if (icon_ == Mute) {
            p.drawLine(16, 10, 21, 15);
            p.drawLine(16, 15, 21, 10);
        } else {
            p.drawArc(QRect(8, 6, 10, 12), -48 * 16, 96 * 16);
            if (icon_ == High)
                p.drawArc(QRect(5, 2, 17, 20), -48 * 16, 96 * 16);
        }
        break;
    case Shuffle:
        p.drawPolyline(QPolygon{{3, 18}, {7, 18}, {16, 6}, {21, 6}});
        p.drawPolyline(QPolygon{{3, 6}, {7, 6}, {10, 10}});
        p.drawPolyline(QPolygon{{14, 14}, {17, 18}, {21, 18}});
        for (auto y : {6, 18})
            p.drawPolyline(QPolygon{{18, y - 3}, {21, y}, {18, y + 3}});
        break;
    case Repeat:
    case RepeatOne:
        p.save();
        for (int i = 0; i < 2; ++i) {
            QPainterPath loop;
            loop.moveTo(3, 12);
            loop.quadTo(3, 6, 8, 6);
            loop.lineTo(19, 6);
            p.drawPath(loop);
            p.drawPolyline(QPolygon{{16, 3}, {19, 6}, {16, 9}});
            p.translate(24, 24);
            p.rotate(180);
        }
        p.restore();
        if (icon_ == RepeatOne)
            p.drawPolyline(QPolygon{{10, 11}, {12, 10}, {12, 15}});
        break;
    case Queue:
        p.drawLine(3, 6, 21, 6);
        p.drawLine(3, 12, 12, 12);
        p.drawLine(3, 18, 12, 18);
        triangle(16, 12, 21, 18);
        break;
    case Expand:
    case Collapse:
        if (icon_ == Collapse) {
            p.translate(0, 24);
            p.scale(1, -1);
        }
        p.drawPolyline(QPolygon{{5, 15}, {12, 8}, {19, 15}});
        break;
    case Theater:
        p.drawRoundedRect(QRect(2, 6, 20, 12), 2, 2);
        if (overlay_ && isChecked()) {
            p.drawPolyline(QPolygon{{7, 9}, {10, 12}, {7, 15}});
            p.drawPolyline(QPolygon{{17, 9}, {14, 12}, {17, 15}});
        } else if (isChecked())
            p.fillRect(QRect(6, 9, 12, 6), ink);
        break;
    case Fullscreen:
    case ExitFullscreen:
        if (overlay_ || icon_ == ExitFullscreen) {
            for (int i = 0; i < 2; ++i) {
                p.drawLine(3, 3, 10, 10);
                if (icon_ == Fullscreen)
                    p.drawPolyline(QPolygon{{3, 9}, {3, 3}, {9, 3}});
                else
                    p.drawPolyline(QPolygon{{4, 10}, {10, 10}, {10, 4}});
                p.translate(24, 24);
                p.rotate(180);
            }
            break;
        }
        for (int i = 0; i < 4; ++i) {
            p.drawPolyline(QPolygon{{4, 9}, {4, 4}, {9, 4}});
            p.translate(24, 0);
            p.rotate(90);
        }
        break;
    case PictureInPicture:
        p.drawRoundedRect(QRect(2, 4, 20, 16), 2, 2);
        p.fillRect(QRect(11, 11, 8, 6), ink);
        break;
    case Captions:
        if (overlay_) {
            p.drawRoundedRect(QRectF(2, 4, 20, 16), 1.5, 1.5);
            for (int x : {6, 13})
                p.drawArc(QRectF(x, 9, 5, 6), 45 * 16, 270 * 16);
            break;
        }
        p.drawRoundedRect(QRect(2, 5, 20, 14), 2, 2);
        for (auto x : {6, 13})
            p.drawPolyline(QPolygon{{x + 4, 10}, {x, 10}, {x, 14}, {x + 4, 14}});
        break;
    case CopyTranscript:
        p.drawRoundedRect(QRect(8, 7, 13, 15), 2, 2);
        p.drawPolyline(QPolygon{{5, 17}, {3, 17}, {3, 2}, {16, 2}, {16, 4}});
        p.drawLine(11, 12, 18, 12);
        p.drawLine(11, 16, 16, 16);
        break;
    case Download:
        p.drawLine(12, 3, 12, 15);
        p.drawPolyline(QPolygon{{6, 9}, {12, 15}, {18, 9}});
        p.drawPolyline(QPolygon{{4, 16}, {4, 20}, {20, 20}, {20, 16}});
        break;
    case Sound:
        for (auto x : {5, 12, 19}) {
            auto y = x == 12 ? 8 : 15;
            p.drawLine(x, 4, x, y - 3);
            p.drawLine(x, y + 3, x, 20);
            p.drawEllipse(QPoint(x, y), 2, 2);
        }
        break;
    case Options:
        if (overlay_) {
            static const auto gear = [] {
                QPainterPath path;
                QTransform turn;
                path.moveTo(-2, -10.5);
                for (int tooth = 0; tooth < 6; ++tooth) {
                    path.lineTo(turn.map(QPointF(2, -10.5)));
                    path.lineTo(turn.map(QPointF(2.8, -7.9)));
                    path.lineTo(turn.map(QPointF(5.5, -6.4)));
                    turn.rotate(60);
                    path.lineTo(turn.map(QPointF(-2, -10.5)));
                }
                path.closeSubpath();
                path.addEllipse(QPointF(), 4, 4);
                return path;
            }();
            p.translate(12, 12);
            p.fillPath(gear, ink);
            break;
        }
        p.setPen(Qt::NoPen);
        p.setBrush(ink);
        for (auto x : {5, 12, 19})
            p.drawEllipse(QPointF(x, 12), 1.9, 1.9);
        break;
    case Clock:
        p.drawEllipse(QPoint(12, 12), 9, 9);
        p.drawPolyline(QPolygon{{12, 7}, {12, 12}, {16, 14}});
        break;
    case Rewind:
    case Forward: {
        p.save();
        if (icon_ == Forward)
            reverse();
        p.drawArc(QRect(3, 4, 18, 18), 105 * 16, -294 * 16);
        p.drawPolyline(QPolygon{{10, 1}, {7, 5}, {11, 8}});
        p.restore();
        auto f = font();
        f.setPixelSize(9);
        f.setBold(true);
        p.setFont(f);
        p.drawText(QRect(1, 9, 22, 11), Qt::AlignCenter, QString::number(seekSeconds_));
        break;
    }
    case Music:
        p.drawPolyline(QPolygon{{9, 16}, {9, 6}, {20, 4}, {20, 15}});
        p.setBrush(ink);
        p.drawEllipse(QRect(3, 15, 6, 4));
        p.drawEllipse(QRect(14, 13, 6, 4));
        break;
    case Video:
        p.drawRoundedRect(QRect(2, 5, 20, 14), 2, 2);
        triangle(10, 9, 15, 15);
        break;
    case Pin:
        p.drawLine(7, 3, 17, 3);
        p.drawPolyline(QPolygon{{9, 3}, {9, 10}, {5, 14}, {19, 14}, {15, 10}, {15, 3}});
        p.drawLine(12, 14, 12, 21);
        break;
    case Maximize:
        p.drawRoundedRect(QRect(4, 4, 16, 16), 1, 1);
        break;
    case Restore:
        p.drawPolyline(QPolygon{{8, 8}, {8, 3}, {21, 3}, {21, 16}, {16, 16}});
        p.drawRoundedRect(QRect(3, 8, 13, 13), 1, 1);
        break;
    case Close:
        p.drawLine(6, 6, 18, 18);
        p.drawLine(18, 6, 6, 18);
        break;
    }
}

}
