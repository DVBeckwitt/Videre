#include "Navigation.h"
#include "Theme.h"
#include "TouchScroll.h"
#include "VoiceInput.h"

#include <QAction>
#include <QEvent>
#include <QApplication>
#include <QFocusEvent>
#include <QHBoxLayout>
#include <QKeyEvent>
#include <QLabel>
#include <QLineEdit>
#include <QMouseEvent>
#include <QPainter>
#include <QPainterPath>
#include <QPointer>
#include <QScrollArea>
#include <QStyle>
#include <QTextBoundaryFinder>
#include <QTextDocument>
#include <QToolButton>
#include <QToolTip>
#include <QVariantAnimation>
#include <algorithm>
#include <iterator>
#include <utility>

namespace videre {
namespace {

enum class Symbol {
    Home, Trending, Subscriptions, Music, Library, Podcasts, Playlists, Channels, History,
    Later, Favorites, Downloads, Settings, Sidebar, MusicMenu, Back, Profile, Mic, Explore, Repeat, Video
};

struct Destination {
    const char *id;
    const char *label;
    Symbol symbol;
    const char *category = nullptr;
};

constexpr Destination routes[] = {
    {"home", QT_TRANSLATE_NOOP("videre::Sidebar", "Home"), Symbol::Home, QT_TRANSLATE_NOOP("videre::Sidebar", "Explore")},
    {"trending", QT_TRANSLATE_NOOP("videre::Sidebar", "Trending"), Symbol::Trending},
    {"feed", QT_TRANSLATE_NOOP("videre::Sidebar", "Subscriptions"), Symbol::Subscriptions},
    {"music", QT_TRANSLATE_NOOP("videre::Sidebar", "Music"), Symbol::Music, QT_TRANSLATE_NOOP("videre::Sidebar", "Listen")},
    {"library", QT_TRANSLATE_NOOP("videre::Sidebar", "Local music"), Symbol::Library},
    {"podcasts", QT_TRANSLATE_NOOP("videre::Sidebar", "Podcasts"), Symbol::Podcasts},
    {"playlists", QT_TRANSLATE_NOOP("videre::Sidebar", "Playlists"), Symbol::Playlists, QT_TRANSLATE_NOOP("videre::Sidebar", "Library")},
    {"subscriptions", QT_TRANSLATE_NOOP("videre::Sidebar", "Channels"), Symbol::Channels},
    {"history", QT_TRANSLATE_NOOP("videre::Sidebar", "History"), Symbol::History},
    {"later", QT_TRANSLATE_NOOP("videre::Sidebar", "Watch later"), Symbol::Later},
    {"favorites", QT_TRANSLATE_NOOP("videre::Sidebar", "Favorites"), Symbol::Favorites},
    {"downloads", QT_TRANSLATE_NOOP("videre::Sidebar", "Downloads"), Symbol::Downloads},
    {"settings", QT_TRANSLATE_NOOP("videre::Sidebar", "Settings"), Symbol::Settings}
};

constexpr Destination musicRoutes[] = {
    {"home", QT_TRANSLATE_NOOP("videre::Sidebar", "Music home"), Symbol::Music},
    {"explore", QT_TRANSLATE_NOOP("videre::Sidebar", "Explore"), Symbol::Explore},
    {"library", QT_TRANSLATE_NOOP("videre::Sidebar", "Library"), Symbol::Library},
    {"playlists", QT_TRANSLATE_NOOP("videre::Sidebar", "Playlists"), Symbol::Playlists},
    {"onRepeat", QT_TRANSLATE_NOOP("videre::Sidebar", "On repeat"), Symbol::Repeat}
};

void drawSymbol(QPainter &p, Symbol symbol, const QColor &color) {
    p.setPen(QPen(color, 1.8, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
    p.setBrush(Qt::NoBrush);
    switch (symbol) {
    case Symbol::Home: {
        QPainterPath house;
        house.moveTo(3, 11);
        house.quadTo(3, 9, 4.5, 8);
        house.lineTo(10, 3.8);
        house.quadTo(12, 2.3, 14, 3.8);
        house.lineTo(19.5, 8);
        house.quadTo(21, 9, 21, 11);
        house.lineTo(21, 18);
        house.quadTo(21, 21, 18, 21);
        house.lineTo(6, 21);
        house.quadTo(3, 21, 3, 18);
        house.closeSubpath();
        p.drawPath(house);
        p.drawLine(10, 16, 14, 16);
        break;
    }
    case Symbol::Explore:
        p.drawEllipse(2, 2, 20, 20);
        p.drawPolygon(QPolygonF{{16, 8}, {14, 14}, {8, 16}, {10, 10}});
        break;
    case Symbol::Repeat:
        p.drawPolyline(QPolygonF{{3, 11}, {3, 6}, {20, 6}, {17, 3}});
        p.drawLine(20, 6, 17, 9);
        p.drawPolyline(QPolygonF{{21, 13}, {21, 18}, {4, 18}, {7, 21}});
        p.drawLine(4, 18, 7, 15);
        break;
    case Symbol::Trending:
        p.drawPolyline(QPolygonF{{2, 18}, {9, 11}, {13, 15}, {22, 6}});
        p.drawPolyline(QPolygonF{{15, 6}, {22, 6}, {22, 13}});
        break;
    case Symbol::Subscriptions:
        p.drawLine(8, 3, 16, 3);
        p.drawLine(5, 6, 19, 6);
        p.drawRoundedRect(3, 9, 18, 12, 2, 2);
        p.setPen(Qt::NoPen);
        p.setBrush(color);
        p.drawPolygon(QPolygonF{{10, 12}, {15, 15}, {10, 18}});
        break;
    case Symbol::Video:
        p.drawRoundedRect(2, 5, 20, 14, 4, 4);
        p.setPen(Qt::NoPen);
        p.setBrush(color);
        p.drawPolygon(QPolygonF{{10, 8}, {16, 12}, {10, 16}});
        break;
    case Symbol::Music:
        p.drawPolyline(QPolygonF{{8, 18}, {8, 6}, {20, 3}, {20, 15}});
        p.setBrush(color);
        p.drawEllipse(QPointF(5.5, 18), 2.5, 2.5);
        p.drawEllipse(QPointF(17.5, 15), 2.5, 2.5);
        break;
    case Symbol::Library:
        p.drawRoundedRect(3, 3, 18, 18, 3, 3);
        p.drawEllipse(QPointF(12, 12), 5, 5);
        p.drawPoint(12, 12);
        break;
    case Symbol::Podcasts:
        p.drawArc(2, 2, 20, 20, -42 * 16, 264 * 16);
        p.drawArc(6, 6, 12, 12, -42 * 16, 264 * 16);
        p.drawEllipse(QPointF(12, 12), 2, 2);
        p.drawLine(12, 14, 12, 22);
        break;
    case Symbol::Playlists:
        p.drawLine(3, 6, 19, 6);
        p.drawLine(3, 12, 11, 12);
        p.drawLine(3, 18, 9, 18);
        p.drawPolygon(QPolygonF{{15, 11}, {21, 15.5}, {15, 20}});
        break;
    case Symbol::Channels:
        p.drawEllipse(QPointF(8.5, 8), 3.5, 3.5);
        p.drawArc(2, 14, 13, 12, 0, 180 * 16);
        p.drawArc(12, 5, 7, 7, -90 * 16, 180 * 16);
        p.drawArc(10, 14, 12, 12, 0, 80 * 16);
        break;
    case Symbol::History:
        p.drawArc(3, 3, 18, 18, -148 * 16, 302 * 16);
        p.drawPolyline(QPolygonF{{3, 4}, {3, 9}, {8, 9}});
        p.drawPolyline(QPolygonF{{12, 8}, {12, 12}, {15, 14}});
        break;
    case Symbol::Later:
        p.drawEllipse(3, 3, 18, 18);
        p.drawPolyline(QPolygonF{{12, 7}, {12, 12}, {16, 14}});
        break;
    case Symbol::Favorites: {
        QPainterPath heart;
        heart.moveTo(12, 20);
        heart.cubicTo(-6, 8, 7, -1, 12, 7);
        heart.cubicTo(17, -1, 30, 8, 12, 20);
        p.drawPath(heart);
        break;
    }
    case Symbol::Downloads:
        p.drawLine(12, 3, 12, 15);
        p.drawPolyline(QPolygonF{{7, 10}, {12, 15}, {17, 10}});
        p.drawPolyline(QPolygonF{{3, 16}, {3, 20}, {21, 20}, {21, 16}});
        break;
    case Symbol::Settings:
        for (int y : {5, 12, 19}) {
            const int x = y == 12 ? 15 : 9;
            p.drawLine(3, y, x - 2, y);
            p.drawEllipse(QPoint(x, y), 2, 2);
            p.drawLine(x + 2, y, 21, y);
        }
        break;
    case Symbol::Sidebar:
    case Symbol::MusicMenu:
        p.drawLine(2, 5, 21, 5);
        p.drawLine(2, 12, 11, 12);
        p.drawLine(2, 19, 9, 19);
        p.setBrush(color);
        if (symbol == Symbol::MusicMenu) {
            p.drawPolyline(QPolygonF{{18, 18}, {18, 10}, {22, 11}});
            p.drawEllipse(QPointF(16, 18.5), 2.2, 1.8);
        } else {
            p.setPen(Qt::NoPen);
            p.drawPolygon(QPolygonF{{15, 10}, {22, 15}, {15, 20}});
        }
        break;
    case Symbol::Back:
        p.drawPolyline(QPolygonF{{11, 5}, {4, 12}, {11, 19}});
        p.drawLine(4, 12, 20, 12);
        break;
    case Symbol::Profile:
        p.drawEllipse(QPoint(12, 8), 4, 4);
        p.drawArc(4, 14, 16, 12, 0, 180 * 16);
        break;
    case Symbol::Mic:
        p.drawRoundedRect(9, 2, 6, 12, 3, 3);
        p.drawArc(5, 4, 14, 14, 180 * 16, 180 * 16);
        p.drawLine(12, 18, 12, 22);
        p.drawLine(9, 22, 15, 22);
        break;
    }
}

class SectionLabel final : public QLabel {
public:
    SectionLabel(const QString &title, QWidget *parent) : QLabel(title, parent) {
        setObjectName(QStringLiteral("sidebarSection"));
        setTextFormat(Qt::PlainText);
        setWordWrap(true);
        setAlignment(QStyle::visualAlignment(layoutDirection(), Qt::AlignLeading | Qt::AlignVCenter));
        setContentsMargins(14, 13, 14, 4);
        auto type = font();
        type.setWeight(QFont::DemiBold);
        type.setLetterSpacing(QFont::AbsoluteSpacing, 0.5);
        setFont(type);
    }

protected:
    void paintEvent(QPaintEvent *event) override {
        QLabel::paintEvent(event);
        const auto area = contentsRect();
        const int start = area.left() + fontMetrics().horizontalAdvance(text()) + 12;
        if (start >= area.right())
            return;
        const auto line = QStyle::visualRect(layoutDirection(), area,
            QRect(start, area.center().y(), area.right() - start, 1));
        QPainter painter(this);
        auto color = palette().color(QPalette::PlaceholderText);
        color.setAlpha(40);
        painter.fillRect(line, color);
    }
};

class ActionButton : public QToolButton {
public:
    explicit ActionButton(QWidget *parent) : QToolButton(parent) {
        setCursor(Qt::PointingHandCursor);
        setFocusPolicy(Qt::StrongFocus);
        setSizePolicy(QSizePolicy::Preferred, QSizePolicy::Fixed);
    }

protected:
    void mouseReleaseEvent(QMouseEvent *event) override {
        const QPointer<ActionButton> guard(this);
        QToolButton::mouseReleaseEvent(event);
        if (guard && event->button() == Qt::LeftButton && hasFocus())
            clearFocus();
    }

    void keyPressEvent(QKeyEvent *event) override {
        if ((event->key() == Qt::Key_Return || event->key() == Qt::Key_Enter)
            && event->modifiers() == Qt::NoModifier) {
            if (!event->isAutoRepeat())
                click();
            return;
        }
        QToolButton::keyPressEvent(event);
    }
};

class NavButton final : public ActionButton {
public:
    NavButton(Symbol symbol, const QString &label, QWidget *parent)
        : ActionButton(parent), symbol(symbol) {
        setAccessibleName(label);
        setToolTip(label);
        setAttribute(Qt::WA_Hover);
        connect(this, &QAbstractButton::toggled, this, &NavButton::updateFill);
        connect(this, &QAbstractButton::pressed, this, &NavButton::updateFill);
        connect(this, &QAbstractButton::released, this, &NavButton::updateFill);
    }

    void setMenuMode(bool music, const QString &label) {
        symbol = music ? Symbol::MusicMenu : Symbol::Sidebar;
        setAccessibleName(label);
        setToolTip(label);
        update();
    }

    bool setPlaylist(const QString &name) {
        if (accessibleName() == name)
            return false;
        pressInvalidated = true;
        setDown(false);
        if (QToolTip::isVisible() && QToolTip::text() == toolTip())
            QToolTip::hideText();
        setAccessibleName(name);
        setToolTip(Qt::mightBeRichText(name) ? Qt::convertFromPlainText(name) : name);
        QTextBoundaryFinder boundary(QTextBoundaryFinder::Grapheme, name);
        initial = name.left(boundary.toNextBoundary()).toUpper();
        update();
        return true;
    }

    QSize sizeHint() const override {
        const int height = isCheckable() || symbol == Symbol::Sidebar || symbol == Symbol::MusicMenu
            ? qMax(40, fontMetrics().height() + 18) : qMax(36, fontMetrics().height() + 14);
        if (text().isEmpty())
            return {height, height};
        QFont label = font();
        label.setWeight(QFont::DemiBold);
        return {38 + symbolSize() + QFontMetrics(label).horizontalAdvance(text()), height};
    }

    QSize minimumSizeHint() const override {
        return {sizeHint().height(), sizeHint().height()};
    }

protected:
    void nextCheckState() override {}

    bool event(QEvent *event) override {
        if (isCheckable() && text().isEmpty()) {
            const auto type = event->type();
            if (type == QEvent::Enter || type == QEvent::FocusIn) {
                const auto reason = type == QEvent::FocusIn ? static_cast<QFocusEvent *>(event)->reason()
                                                            : Qt::NoFocusReason;
                if (type == QEvent::Enter || reason == Qt::TabFocusReason || reason == Qt::BacktabFocusReason)
                    QToolTip::showText(mapToGlobal(QPoint(isRightToLeft() ? 0 : width(), 0)), toolTip(), this, rect());
            } else if ((type == QEvent::Leave || type == QEvent::FocusOut || type == QEvent::Hide)
                       && QToolTip::text() == toolTip()) {
                QToolTip::hideText();
            }
        }
        switch (event->type()) {
        case QEvent::MouseButtonPress:
            pressInvalidated = false;
            break;
        case QEvent::Enter:
        case QEvent::Leave:
            updateFill();
            break;
        case QEvent::Show:
        case QEvent::Hide:
        case QEvent::EnabledChange:
        case QEvent::PaletteChange:
            if (fade)
                fade->stop();
            alpha = targetAlpha();
            break;
        default:
            break;
        }
        return QToolButton::event(event);
    }

    void mouseReleaseEvent(QMouseEvent *event) override {
        if (pressInvalidated)
            setDown(false);
        ActionButton::mouseReleaseEvent(event);
    }

    void paintEvent(QPaintEvent *) override {
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        const auto colors = palette();
        const bool active = isChecked();
        const auto accent = colors.highlight().color();
        const auto foreground = !isEnabled() ? colors.placeholderText().color() : colors.buttonText().color();
        const auto icon = active ? accent : isCheckable() && !underMouse() ? colors.placeholderText().color() : foreground;
        auto fill = accent;
        fill.setAlpha(alpha);
        const auto body = QRectF(rect()).adjusted(1, 1, -1, -1);
        p.setPen(hasFocus() ? QPen(accent, 1.5) : Qt::NoPen);
        if (isCheckable()) {
            QLinearGradient tint(body.topLeft(), body.topRight());
            tint.setColorAt(isRightToLeft() ? 1 : 0, fill);
            if (alpha > hoverAlpha && isPurpleTheme())
                fill = QColor::fromHsv(sectionHue(), qMax(128, accent.hsvSaturation()), accent.value(), alpha * 2 / 3);
            else
                fill.setAlpha(alpha / 2);
            tint.setColorAt(isRightToLeft() ? 0 : 1, fill);
            p.setBrush(tint);
        } else {
            p.setBrush(fill);
        }
        const qreal radius = isCheckable() ? 12 : body.height() / 2;
        p.drawRoundedRect(body, radius, radius);
        const bool iconOnly = text().isEmpty();
        if (active && iconOnly) {
            const auto mark = QStyle::visualRect(layoutDirection(), rect(), QRect(4, height() / 2 - 6, 3, 12));
            p.setPen(Qt::NoPen);
            p.setBrush(accent);
            p.drawRoundedRect(mark, 1.5, 1.5);
        }
        const int side = symbolSize();
        const int left = iconOnly ? (width() - side) / 2 : 14;
        p.save();
        p.translate(isRightToLeft() ? width() - side - left : left, (height() - side) / 2);
        p.scale(side / 24.0, side / 24.0);
        if (isRightToLeft() && symbol == Symbol::Back) {
            p.translate(24, 0);
            p.scale(-1, 1);
        }
        if (initial.isEmpty()) {
            drawSymbol(p, symbol, icon);
        } else {
            auto tint = accent;
            tint.setAlpha(40);
            p.setPen(Qt::NoPen);
            p.setBrush(tint);
            p.drawEllipse(-2, -2, 28, 28);
            auto letter = font();
            letter.setPixelSize(15);
            letter.setWeight(QFont::DemiBold);
            p.setFont(letter);
            p.setPen(active ? accent : foreground);
            p.drawText(QRect(-2, -2, 28, 28), Qt::AlignCenter, initial);
        }
        p.restore();
        if (!iconOnly) {
            const int inset = left + side + 12;
            const auto label = QStyle::visualRect(layoutDirection(), rect(), rect().adjusted(inset, 0, -8, 0));
            QFont typeface = font();
            typeface.setWeight(active ? QFont::DemiBold : QFont::Medium);
            p.setFont(typeface);
            p.setPen(foreground);
            const auto alignment = QStyle::visualAlignment(layoutDirection(), Qt::AlignVCenter | Qt::AlignLeading);
            p.drawText(label, alignment, p.fontMetrics().elidedText(text(), Qt::ElideRight, label.width()));
        }
    }

private:
    static constexpr int hoverAlpha = 22;

    int sectionHue() const {
        switch (symbol) {
        case Symbol::Home:
        case Symbol::Trending:
        case Symbol::Subscriptions:
            return 247;
        case Symbol::Music:
        case Symbol::Library:
        case Symbol::Podcasts:
            return 294;
        default:
            return 274;
        }
    }

    int targetAlpha() const {
        if (!isEnabled())
            return 0;
        if (isDown())
            return 50;
        if (isChecked())
            return underMouse() ? 45 : 38;
        return underMouse() ? hoverAlpha : 0;
    }

    void updateFill() {
        if (fade)
            fade->stop();
        const int target = targetAlpha();
        const int duration = isVisible() && !isDown() && target != alpha ? feedbackDuration(this) : 0;
        if (!duration) {
            alpha = target;
            update();
            return;
        }
        if (!fade) {
            fade = new QVariantAnimation(this);
            fade->setEasingCurve(QEasingCurve::OutQuad);
            connect(fade, &QVariantAnimation::valueChanged, this, [this](const QVariant &value) {
                alpha = value.toInt();
                update();
            });
        }
        fade->setStartValue(alpha);
        fade->setEndValue(target);
        fade->setDuration(duration);
        fade->start();
    }

    int symbolSize() const { return qMax(20, fontMetrics().height() + (isCheckable() ? 1 : 3)); }
    Symbol symbol;
    QString initial;
    bool pressInvalidated = false;
    QVariantAnimation *fade = nullptr;
    int alpha = 0;
};

void setBrandDestination(QAbstractButton *brand, bool music) {
    const auto destination = music ? Sidebar::tr("Music home") : Sidebar::tr("Home");
    brand->setAccessibleName(QStringLiteral("Videre · ") + destination);
    brand->setToolTip(destination);
}

QAbstractButton *brandButton(QWidget *parent, int size) {
    auto *brand = new ActionButton(parent);
    brand->setStyleSheet(QStringLiteral(
        "QToolButton { background: transparent; border: 1px solid transparent; border-radius: 18px; }"
        "QToolButton:hover { background: palette(button); }"
        "QToolButton:pressed { background: palette(mid); }"
        "QToolButton:focus { border-color: palette(highlight); }"));
    brand->setToolButtonStyle(Qt::ToolButtonTextBesideIcon);
    brand->setIcon(qApp->windowIcon());
    brand->setIconSize(QSize(size, size));
    brand->setText(QStringLiteral("Videre"));
    setBrandDestination(brand, false);
    auto title = parent->font();
    title.setWeight(QFont::Bold);
    if (title.pointSizeF() > 0)
        title.setPointSizeF(title.pointSizeF() * 1.4);
    else
        title.setPixelSize(qRound(title.pixelSize() * 1.4));
    brand->setFont(title);
    return brand;
}

QHBoxLayout *segmentLayout(QWidget *group, const QString &name) {
    group->setObjectName(name);
    group->setStyleSheet(QStringLiteral("QWidget#%1 { background: palette(alternate-base);"
                                        "border: 1px solid palette(mid); border-radius: 20px; }").arg(name));
    auto *row = new QHBoxLayout(group);
    row->setContentsMargins(2, 2, 2, 2);
    row->setSpacing(0);
    return row;
}

class ModeButton final : public QToolButton {
public:
    ModeButton(Symbol symbol, const QString &label, QWidget *parent)
        : QToolButton(parent), symbol(symbol) {
        setCheckable(true);
        setFocusPolicy(Qt::StrongFocus);
        setCursor(Qt::PointingHandCursor);
        setAccessibleName(label);
        setToolTip(label);
        setSizePolicy(QSizePolicy::Preferred, QSizePolicy::Fixed);
    }

    QSize minimumSizeHint() const override {
        return {sizeHint().height(), sizeHint().height()};
    }

    QSize sizeHint() const override {
        const int height = qMax(36, fontMetrics().height() + 14);
        return {height + (text().isEmpty() ? 0 : fontMetrics().horizontalAdvance(text()) + 10), height};
    }

protected:
    void nextCheckState() override {}

    void keyPressEvent(QKeyEvent *event) override {
        if ((event->key() == Qt::Key_Return || event->key() == Qt::Key_Enter)
            && event->modifiers() == Qt::NoModifier) {
            if (!event->isAutoRepeat())
                click();
            return;
        }
        QToolButton::keyPressEvent(event);
    }

    void paintEvent(QPaintEvent *) override {
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        const auto colors = palette();
        const auto foreground = isChecked() ? colors.highlightedText().color() : colors.buttonText().color();
        auto fill = colors.highlight().color();
        if (!isChecked())
            fill.setAlpha(isDown() ? 64 : underMouse() ? 30 : 0);
        const auto body = QRectF(rect()).adjusted(1, 1, -1, -1);
        p.setPen(hasFocus() ? QPen(isChecked() ? foreground : colors.highlight().color(), 1.5) : Qt::NoPen);
        p.setBrush(fill);
        p.drawRoundedRect(body, body.height() / 2, body.height() / 2);
        const int size = qMax(20, fontMetrics().height());
        const int gap = text().isEmpty() ? 0 : 6;
        const int left = (width() - size - gap - fontMetrics().horizontalAdvance(text())) / 2;
        const auto icon = QStyle::visualRect(layoutDirection(), rect(), QRect(left, (height() - size) / 2, size, size));
        p.save();
        p.translate(icon.topLeft());
        p.scale(size / 24., size / 24.);
        drawSymbol(p, symbol, foreground);
        p.restore();
        if (!text().isEmpty()) {
            p.setPen(foreground);
            const auto label = rect().adjusted(left + size + gap, 0, -left, 0);
            p.drawText(QStyle::visualRect(layoutDirection(), rect(), label), Qt::AlignCenter, text());
        }
    }

private:
    Symbol symbol;
};

class SearchField final : public QLineEdit {
public:
    explicit SearchField(QWidget *parent) : QLineEdit(parent) {
        action = addAction(searchIcon(), LeadingPosition);
        action->setObjectName(QStringLiteral("submitSearch"));
        action->setText(Header::tr("Search"));
        action->setToolTip(Header::tr("Search"));
    }

    QAction *action = nullptr;

protected:
    void changeEvent(QEvent *event) override {
        QLineEdit::changeEvent(event);
        if (action && event->type() == QEvent::PaletteChange)
            action->setIcon(searchIcon());
    }

private:
    QIcon searchIcon() const {
        QPixmap image(48, 48);
        image.setDevicePixelRatio(2);
        image.fill(Qt::transparent);
        QPainter p(&image);
        p.setRenderHint(QPainter::Antialiasing);
        p.setPen(QPen(palette().placeholderText(), 2, Qt::SolidLine, Qt::RoundCap));
        p.drawEllipse(3, 3, 14, 14);
        p.drawLine(15, 15, 21, 21);
        return QIcon(image);
    }
};

}

Sidebar::Sidebar(QWidget *parent) : QWidget(parent) {
    setObjectName(QStringLiteral("sidebar"));
    auto typeface = font();
    typeface.setFamilies({QStringLiteral("Inter"), QStringLiteral("Adwaita Sans"), typeface.family()});
    setFont(typeface);
    setAutoFillBackground(true);
    setBackgroundRole(QPalette::AlternateBase);
    const auto column = new QVBoxLayout(this);
    column->setContentsMargins(0, 0, 0, 8);
    column->setSpacing(0);
    top = new QHBoxLayout;
    top->setContentsMargins(8, 10, 8, 10);
    top->setSpacing(2);
    toggle = new NavButton(Symbol::Sidebar, tr("Hide Video menu"), this);
    toggle->setObjectName(QStringLiteral("toggleSidebar"));
    top->addWidget(toggle);
    brand = brandButton(this, 44);
    brand->setObjectName(QStringLiteral("sidebarBrand"));
    connect(brand, &QAbstractButton::clicked, this, &Sidebar::homeRequested);
    top->addWidget(brand);
    connect(toggle, &QAbstractButton::clicked, this, &Sidebar::toggleRequested);
    column->addLayout(top);

    scroll = new QScrollArea(this);
    scroll->setObjectName(QStringLiteral("sidebarScroll"));
    enableTouchScroll(scroll);
    scroll->setWidgetResizable(true);
    scroll->setFrameShape(QFrame::NoFrame);
    scroll->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    scroll->setFocusPolicy(Qt::NoFocus);
    scroll->setBackgroundRole(QPalette::AlternateBase);
    auto *content = new QWidget(scroll);
    list = new QVBoxLayout(content);
    list->setContentsMargins(8, 0, 8, 8);
    list->setSpacing(1);
    list->setSizeConstraint(QLayout::SetMinimumSize);
    scroll->setWidget(content);
    content->setAutoFillBackground(false);
    column->addWidget(scroll, 1);
    auto *bottom = new QHBoxLayout;
    bottom->setContentsMargins(8, 4, 8, 0);
    column->addLayout(bottom);

    for (const auto &item : routes) {
        if (item.category) {
            auto *heading = new SectionLabel(tr(item.category), content);
            headings.insert(destinations.size(), heading);
        }
        const bool pinned = item.symbol == Symbol::Settings;
        const auto id = QString::fromLatin1(item.id);
        const auto name = tr(item.label);
        auto *button = new NavButton(item.symbol, name, pinned ? this : content);
        button->setObjectName(QStringLiteral("nav-") + id);
        button->setCheckable(true);
        auto label = font();
        if (label.pointSizeF() > 0)
            label.setPointSizeF(label.pointSizeF() * 1.08);
        else
            label.setPixelSize(qRound(label.pixelSize() * 1.08));
        button->setFont(label);
        connect(button, &QAbstractButton::clicked, this, [this, id] {
            setCurrent(id);
            emit activated(id);
        });
        destinations.append(button);
        if (pinned)
            bottom->addWidget(button);
    }
    list->addStretch();
    setRoutes({}, {});
    setCompact(true);
    setCurrent(QStringLiteral("home"));
}

QString Sidebar::route(int index) {
    if (index < 0 || index >= static_cast<int>(std::size(routes)))
        return {};
    return QString::fromLatin1(routes[index].id);
}

QList<QPair<QString, QString>> Sidebar::routeChoices() {
    QList<QPair<QString, QString>> choices;
    for (const auto &item : routes)
        if (item.symbol != Symbol::Settings)
            choices.append(qMakePair(QString::fromLatin1(item.id), tr(item.label)));
    return choices;
}

void Sidebar::setRoutes(const QStringList &order, const QStringList &hidden) {
    QStringList defaults;
    for (int i = 0; i < destinations.size() - 1; ++i)
        defaults << route(i);
    QStringList next;
    for (const auto &id : order + defaults)
        if (defaults.contains(id) && !hidden.contains(id) && !next.contains(id))
            next << id;
    QStringList naturalOrder = defaults;
    naturalOrder.removeIf([&](const QString &id) { return hidden.contains(id); });
    const auto priority = next == naturalOrder ? QStringList{} : order;
    if (next == visible && preferred == priority)
        return;
    preferred = priority;
    visible = std::move(next);
    for (auto *heading : std::as_const(headings)) {
        list->removeWidget(heading);
        heading->hide();
    }
    for (int i = 0; i < defaults.size(); ++i) {
        auto *button = destinations.at(i);
        list->removeWidget(button);
    }
    QAbstractButton *previous = musicButtons.isEmpty() ? brand : musicButtons.last();
    int position = musicButtons.size();
    for (int i = 0; i < visible.size(); ++i) {
        const int index = defaults.indexOf(visible.at(i));
        if (visible == naturalOrder && headings.upperBound(index) != headings.begin()) {
            auto *heading = std::prev(headings.upperBound(index)).value();
            if (list->indexOf(heading) < 0) {
                list->insertWidget(position++, heading);
                heading->setVisible(!collapsed);
            }
        }
        auto *button = destinations.at(index);
        list->insertWidget(position++, button);
        setTabOrder(previous, button);
        previous = button;
    }
    setTabOrder(previous, destinations.last());
    updateMenu();
}

void Sidebar::updateMenu() {
    for (auto *heading : std::as_const(headings))
        heading->setVisible(!collapsed && !music && list->indexOf(heading) >= 0);
    for (int i = 0; i < destinations.size() - 1; ++i) {
        const auto id = route(i);
        const bool shared = id == "podcasts" || id == "downloads" || id == "favorites" || id == "history";
        destinations.at(i)->setVisible(visible.contains(id) && (!music || shared));
    }
    const bool playlists = visible.contains("playlists");
    for (int i = 0; i < musicButtons.size(); ++i) {
        auto *button = musicButtons.at(i);
        const auto id = i < int(std::size(musicRoutes)) ? QString::fromLatin1(musicRoutes[i].id) : QStringLiteral("playlists");
        const bool allowed = (id != "library" || visible.contains(id)) && (id != "playlists" || playlists)
            && (id != "onRepeat" || repeat);
        if (!collapsed) {
            button->setText(button->accessibleName());
            button->setShortcut({});
        }
        button->setVisible(music && allowed && !button->accessibleName().isEmpty());
        if (button->isHidden())
            button->setChecked(false);
    }

    shortcuts.clear();
    auto append = [this](QAbstractButton *button) {
        if (button && !button->isHidden() && !shortcuts.contains(button))
            shortcuts.append(button);
    };
    if (music) {
        for (const auto &id : std::as_const(preferred)) {
            if (id == "home" || !visible.contains(id))
                continue;
            for (int i = 0; i < destinations.size() - 1; ++i)
                if (route(i) == id)
                    append(destinations.at(i));
            for (int i = 0; i < int(std::size(musicRoutes)); ++i)
                if (id == musicRoutes[i].id || (id == "music" && i == 0))
                    append(musicButtons.at(i));
        }
    }
    for (int i = 0; i < list->count(); ++i)
        append(qobject_cast<QAbstractButton *>(list->itemAt(i)->widget()));
    for (int i = 0; i < shortcuts.size(); ++i) {
        auto *button = shortcuts.at(i);
        const auto name = button->accessibleName();
        const auto tip = i < 9 ? tr("%1  Ctrl+%2").arg(name, QString::number(i + 1)) : name;
        button->setToolTip(Qt::mightBeRichText(tip) ? Qt::convertFromPlainText(tip) : tip);
    }
}

void Sidebar::activateShortcut(int index) {
    if (index >= 0 && index < 9 && index < shortcuts.size())
        shortcuts.at(index)->click();
}

void Sidebar::setMusic(const QString &section, const QStringList &playlistNames, bool hasRepeat) {
    constexpr int routeCount = std::size(musicRoutes);
    if (section.isEmpty() && !music)
        return;
    const bool enabled = !section.isEmpty();
    bool refresh = music != enabled || repeat != hasRepeat;
    repeat = hasRepeat;
    if (music != enabled) {
        music = enabled;
        setBrandDestination(brand, music);
        static_cast<NavButton *>(toggle)->setMenuMode(music, music ? tr("Hide Music menu") : tr("Hide Video menu"));
    }
    if (musicButtons.isEmpty()) {
        QAbstractButton *previous = brand;
        for (int i = 0; i < routeCount + maxPlaylistShortcuts; ++i) {
            const auto *route = i < routeCount ? &musicRoutes[i] : nullptr;
            const auto key = route ? QString::fromLatin1(route->id) : QStringLiteral("playlist-%1").arg(i - routeCount);
            auto *button = new NavButton(route ? route->symbol : Symbol::Playlists,
                                         route ? tr(route->label) : QString(), scroll->widget());
            button->setObjectName(QStringLiteral("musicNav-") + key);
            button->setCheckable(true);
            list->insertWidget(i, button);
            musicButtons.append(button);
            setTabOrder(previous, button);
            previous = button;
            connect(button, &QAbstractButton::clicked, this, [this, button, route] {
                if (!button->isHidden())
                    emit musicActivated(route ? QString::fromLatin1(route->id)
                                              : QStringLiteral("playlist:") + button->accessibleName());
            });
        }
    }

    const auto prefix = QStringLiteral("playlist:");
    const auto playlist = section.startsWith(prefix) ? QStringView(section).sliced(prefix.size()) : QStringView{};
    QAbstractButton *selected = nullptr;
    for (int i = 0; i < musicButtons.size(); ++i) {
        auto *button = static_cast<NavButton *>(musicButtons.at(i));
        bool checked;
        if (i < routeCount) {
            checked = section == musicRoutes[i].id;
        } else {
            const auto name = music ? playlistNames.value(i - routeCount) : QString();
            refresh |= button->setPlaylist(name);
            checked = !name.isEmpty() && name == playlist;
        }
        if (button->isChecked() != checked) {
            button->setChecked(checked);
            if (checked)
                selected = button;
        }
    }
    if (refresh)
        updateMenu();
    if (selected && !selected->isHidden()) {
        for (auto *button : destinations)
            button->setChecked(false);
        list->activate();
        scroll->ensureWidgetVisible(selected);
    }
}

void Sidebar::setCurrent(const QString &id) {
    const bool musicSelected = std::any_of(musicButtons.cbegin(), musicButtons.cend(), [](const auto *button) {
        return button->isChecked() && !button->isHidden();
    });
    for (int i = 0; i < destinations.size(); ++i) {
        auto *button = destinations[i];
        button->setChecked(!musicSelected && route(i) == id);
        if (button->isChecked() && !button->isHidden() && scroll->widget()->isAncestorOf(button))
            scroll->ensureWidgetVisible(button);
    }
}

void Sidebar::setCompact(bool compact) {
    const int targetWidth = compact ? 64 : 218;
    if (collapsed == compact && minimumWidth() == targetWidth)
        return;
    collapsed = compact;
    top->setDirection(compact ? QBoxLayout::TopToBottom : QBoxLayout::LeftToRight);
    brand->setVisible(!compact);
    if (!compact) {
        brand->setIcon(qApp->windowIcon());
        if (top->sizeHint().width() > targetWidth)
            brand->setIcon({});
    }
    for (auto *heading : std::as_const(headings))
        heading->setVisible(!compact && !music && list->indexOf(heading) >= 0);
    for (auto *button : destinations)
        button->setText(compact ? QString() : button->accessibleName());
    for (auto *button : musicButtons) {
        button->setText(compact ? QString() : button->accessibleName());
        button->setShortcut({});
    }
    list->activate();
    setFixedWidth(targetWidth);
    if (isVisible()) {
        QEvent request(QEvent::LayoutRequest);
        QApplication::sendEvent(scroll, &request);
    }
}

bool Sidebar::isCompact() const {
    return collapsed;
}

MusicBar::MusicBar(QWidget *moods, QWidget *parent) : QWidget(parent) {
    setObjectName(QStringLiteral("musicBar"));
    setAccessibleName(tr("Browse music"));
    auto *row = new QHBoxLayout(this);
    row->setContentsMargins(12, 0, 12, 4);
    row->setSpacing(0);
    auto *explore = new QWidget(this);
    auto *buttons = segmentLayout(explore, QStringLiteral("musicExplore"));
    genres = new ModeButton(Symbol::Explore, tr("Genres"), explore);
    genres->setObjectName(QStringLiteral("musicGenres"));
    charts = new ModeButton(Symbol::Trending, tr("Top charts"), explore);
    charts->setObjectName(QStringLiteral("musicChartsButton"));
    for (auto *button : {genres, charts}) {
        button->setText(button->accessibleName());
        buttons->addWidget(button);
    }
    connect(genres, &QAbstractButton::clicked, this, [this] {
        if (!genres->isChecked())
            emit genresRequested();
    });
    connect(charts, &QAbstractButton::clicked, this, [this] {
        if (!charts->isChecked())
            emit chartsRequested();
    });
    row->addWidget(explore, 0, Qt::AlignLeading);
    row->addWidget(moods, 1);
}

void MusicBar::setSection(const QString &section) {
    genres->setChecked(section == "genres");
    charts->setChecked(section == "charts");
}

Header::Header(QWidget *parent) : QWidget(parent) {
    setObjectName(QStringLiteral("header"));
    auto *row = new QHBoxLayout(this);
    row->setContentsMargins(12, 12, 12, 12);
    row->setSpacing(6);
    sidebarToggle = new NavButton(Symbol::Sidebar, tr("Show Video menu"), this);
    sidebarToggle->setObjectName(QStringLiteral("headerToggleSidebar"));
    connect(sidebarToggle, &QAbstractButton::clicked, this, &Header::toggleSidebarRequested);
    row->addWidget(sidebarToggle);
    brand = brandButton(this, 36);
    brand->setObjectName(QStringLiteral("headerBrand"));
    brand->setMinimumWidth(1);
    connect(brand, &QAbstractButton::clicked, this, &Header::homeRequested);
    row->addWidget(brand);
    setSidebarHidden(false);
    back = new NavButton(Symbol::Back, tr("Back"), this);
    back->setObjectName(QStringLiteral("back"));
    back->setToolTip(tr("Back  Alt+Left"));
    back->setEnabled(false);
    connect(back, &QAbstractButton::clicked, this, &Header::backRequested);
    row->addWidget(back);

    auto *field = new SearchField(this);
    connect(field->action, &QAction::triggered, this, &Header::submit);
    query = field;
    query->setObjectName(QStringLiteral("search"));
    query->setClearButtonEnabled(true);
    query->setMinimumWidth(150);
    query->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Fixed);
    connect(query, &QLineEdit::returnPressed, this, &Header::submit);
    row->addWidget(query, 1);

    auto *modes = new QWidget(this);
    auto *segments = segmentLayout(modes, QStringLiteral("modeSwitch"));
    videoMode = new ModeButton(Symbol::Video, tr("Video"), modes);
    musicMode = new ModeButton(Symbol::Music, tr("Music"), modes);
    videoMode->setObjectName(QStringLiteral("modeVideo"));
    musicMode->setObjectName(QStringLiteral("modeMusic"));
    connect(videoMode, &QAbstractButton::clicked, this, [this] { emit modeRequested(false); });
    connect(musicMode, &QAbstractButton::clicked, this, [this] { emit modeRequested(true); });
    segments->addWidget(videoMode);
    segments->addWidget(musicMode);
    row->addWidget(modes, 0, Qt::AlignVCenter);
    setMusic(false);

    profile = new NavButton(Symbol::Profile, tr("Profiles"), this);
    profile->setObjectName(QStringLiteral("profile"));
    profile->setMaximumWidth(180);
    connect(profile, &QAbstractButton::clicked, this, &Header::profileRequested);
    row->addWidget(profile);
}

void Header::enableVoiceInput(App &app) {
    auto *mic = new NavButton(Symbol::Mic, tr("Voice search"), this);
    mic->setObjectName(QStringLiteral("voiceSearch"));
    auto *row = static_cast<QHBoxLayout *>(layout());
    row->insertWidget(row->indexOf(query) + 1, mic);
    setTabOrder(query, mic);
    installVoiceInput(app, query, mic, this);
}

void Header::setSidebarHidden(bool hidden) {
    sidebarToggle->setVisible(hidden);
    brand->setVisible(hidden && width() >= 600);
}

void Header::setBackEnabled(bool enabled) {
    back->setEnabled(enabled);
}

void Header::setQuery(const QString &text) {
    if (query->text() != text)
        query->setText(text);
}

void Header::focusSearch() {
    query->setFocus(Qt::ShortcutFocusReason);
    query->selectAll();
}

bool Header::isMusic() const {
    return music;
}

void Header::setMusic(bool enabled) {
    const bool changed = music != enabled;
    music = enabled;
    videoMode->setChecked(!enabled);
    musicMode->setChecked(enabled);
    setBrandDestination(brand, music);
    static_cast<NavButton *>(sidebarToggle)->setMenuMode(music, music ? tr("Show Music menu") : tr("Show Video menu"));
    const auto label = enabled ? tr("Search music") : tr("Search videos");
    query->setAccessibleName(label);
    query->setToolTip(tr("%1  Ctrl+L").arg(label));
    query->setPlaceholderText(width() >= 600 ? query->toolTip() : label);
    if (changed)
        emit musicChanged(enabled);
}

void Header::setProfile(const QString &name) {
    const auto label = name.isEmpty() ? tr("Profiles") : name;
    profile->setAccessibleName(label);
    profile->setToolTip(QStringLiteral("<qt>%1</qt>").arg(label.toHtmlEscaped()));
    profile->setText(width() >= 810 ? label : QString());
    profile->setShortcut({});
}

void Header::submit() {
    const auto text = query->text().trimmed();
    if (text.isEmpty()) {
        focusSearch();
        return;
    }
    query->clearFocus();
    emit searchRequested(text, isMusic());
}

void Header::resizeEvent(QResizeEvent *event) {
    QWidget::resizeEvent(event);
    const bool compact = width() < 600;
    for (auto *button : {videoMode, musicMode})
        button->setText(width() >= 810 ? button->accessibleName() : QString());
    brand->setVisible(!sidebarToggle->isHidden() && !compact);
    if (profile->text().isEmpty() == (width() >= 810))
        setProfile(profile->accessibleName());
    query->setPlaceholderText(compact ? query->accessibleName() : query->toolTip());
    layout()->activate();
}

}
