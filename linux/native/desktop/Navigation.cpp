#include "Navigation.h"
#include "VoiceInput.h"

#include <QAction>
#include <QEvent>
#include <QApplication>
#include <QButtonGroup>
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
#include <QToolButton>
#include <iterator>
#include <utility>

namespace videre {
namespace {

enum class Symbol {
    Home, Trending, Feed, Music, Library, Podcasts, Playlists, Subscriptions, History,
    Later, Favorites, Downloads, Settings, Sidebar, Back, Watch, Profile, Keyboard, Mic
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
    {"feed", QT_TRANSLATE_NOOP("videre::Sidebar", "Feed"), Symbol::Feed},
    {"music", QT_TRANSLATE_NOOP("videre::Sidebar", "Music"), Symbol::Music, QT_TRANSLATE_NOOP("videre::Sidebar", "Listen")},
    {"library", QT_TRANSLATE_NOOP("videre::Sidebar", "Local music"), Symbol::Library},
    {"podcasts", QT_TRANSLATE_NOOP("videre::Sidebar", "Podcasts"), Symbol::Podcasts},
    {"playlists", QT_TRANSLATE_NOOP("videre::Sidebar", "Playlists"), Symbol::Playlists, QT_TRANSLATE_NOOP("videre::Sidebar", "Library")},
    {"subscriptions", QT_TRANSLATE_NOOP("videre::Sidebar", "Subscriptions"), Symbol::Subscriptions},
    {"history", QT_TRANSLATE_NOOP("videre::Sidebar", "History"), Symbol::History},
    {"later", QT_TRANSLATE_NOOP("videre::Sidebar", "Watch later"), Symbol::Later},
    {"favorites", QT_TRANSLATE_NOOP("videre::Sidebar", "Favorites"), Symbol::Favorites},
    {"downloads", QT_TRANSLATE_NOOP("videre::Sidebar", "Downloads"), Symbol::Downloads},
    {"settings", QT_TRANSLATE_NOOP("videre::Sidebar", "Settings"), Symbol::Settings}
};

void drawSymbol(QPainter &p, Symbol symbol, const QColor &color) {
    p.setPen(QPen(color, 1.8, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
    p.setBrush(Qt::NoBrush);
    switch (symbol) {
    case Symbol::Home:
        p.drawPolygon(QPolygonF{{3, 10}, {12, 3}, {21, 10}, {21, 21}, {15, 21},
                               {15, 14}, {9, 14}, {9, 21}, {3, 21}});
        break;
    case Symbol::Trending:
        p.drawPolyline(QPolygonF{{2, 18}, {9, 11}, {13, 15}, {22, 6}});
        p.drawPolyline(QPolygonF{{15, 6}, {22, 6}, {22, 13}});
        break;
    case Symbol::Feed:
        p.drawArc(-6, 4, 26, 26, 0, 90 * 16);
        p.drawArc(0, 10, 14, 14, 0, 90 * 16);
        p.setBrush(color);
        p.drawEllipse(QPointF(6, 18), 1.5, 1.5);
        break;
    case Symbol::Music:
        p.drawPolyline(QPolygonF{{8, 18}, {8, 6}, {20, 3}, {20, 15}});
        p.drawLine(8, 10, 20, 7);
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
    case Symbol::Subscriptions:
        p.drawLine(8, 3, 16, 3);
        p.drawLine(5, 6, 19, 6);
        p.drawRoundedRect(3, 9, 18, 12, 2, 2);
        p.drawPolygon(QPolygonF{{10, 13}, {14, 15}, {10, 17}});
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
        p.drawRoundedRect(2, 4, 20, 16, 3, 3);
        p.drawLine(9, 4, 9, 20);
        break;
    case Symbol::Back:
        p.drawPolyline(QPolygonF{{11, 5}, {4, 12}, {11, 19}});
        p.drawLine(4, 12, 20, 12);
        break;
    case Symbol::Watch:
        p.drawRoundedRect(2, 5, 20, 14, 3, 3);
        p.drawPolygon(QPolygonF{{10, 9}, {15, 12}, {10, 15}});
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
    case Symbol::Keyboard:
        p.drawRoundedRect(2, 5, 20, 14, 2, 2);
        for (int x = 6; x <= 18; x += 4) {
            p.drawPoint(x, 9);
            p.drawPoint(x, 12);
        }
        p.drawLine(8, 15, 16, 15);
        break;
    }
}

class NavButton final : public QToolButton {
public:
    NavButton(Symbol symbol, const QString &label, QWidget *parent)
        : QToolButton(parent), symbol(symbol) {
        setAccessibleName(label);
        setToolTip(label);
        setCursor(Qt::PointingHandCursor);
        setFocusPolicy(Qt::StrongFocus);
        setSizePolicy(QSizePolicy::Preferred, QSizePolicy::Fixed);
        setAttribute(Qt::WA_Hover);
    }

    QSize sizeHint() const override {
        const int height = qMax(36, fontMetrics().height() + 14);
        if (text().isEmpty())
            return {height, height};
        QFont label = font();
        label.setWeight(QFont::DemiBold);
        return {34 + symbolSize() + QFontMetrics(label).horizontalAdvance(text()), height};
    }

    QSize minimumSizeHint() const override {
        return {sizeHint().height(), sizeHint().height()};
    }

protected:
    void mouseReleaseEvent(QMouseEvent *event) override {
        const QPointer<NavButton> guard(this);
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

    void paintEvent(QPaintEvent *) override {
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        const auto colors = palette();
        const bool active = isChecked();
        const auto foreground = !isEnabled() ? colors.placeholderText().color()
            : active ? colors.highlight().color() : colors.buttonText().color();
        auto fill = colors.highlight().color();
        fill.setAlpha(isDown() ? 75 : active ? (underMouse() ? 62 : 44) : underMouse() && isEnabled() ? 22 : 0);
        p.setPen(hasFocus() ? QPen(colors.highlight(), 1.5) : Qt::NoPen);
        p.setBrush(fill);
        p.drawRoundedRect(rect().adjusted(1, 1, -1, -1), 10, 10);
        const bool iconOnly = text().isEmpty();
        const int side = symbolSize();
        const int left = iconOnly ? (width() - side) / 2 : 12;
        p.save();
        p.translate(isRightToLeft() ? width() - side - left : left, (height() - side) / 2);
        p.scale(side / 24.0, side / 24.0);
        if (isRightToLeft() && (symbol == Symbol::Back || symbol == Symbol::Sidebar)) {
            p.translate(24, 0);
            p.scale(-1, 1);
        }
        drawSymbol(p, symbol, foreground);
        p.restore();
        if (!iconOnly) {
            const int inset = left + side + 10;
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
    int symbolSize() const { return qMax(18, fontMetrics().height() + 3); }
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
    setAutoFillBackground(true);
    setBackgroundRole(QPalette::AlternateBase);
    const auto column = new QVBoxLayout(this);
    column->setContentsMargins(0, 0, 0, 8);
    column->setSpacing(0);
    top = new QHBoxLayout;
    top->setContentsMargins(8, 10, 8, 10);
    top->setSpacing(2);
    logo = new QLabel(this);
    logo->setPixmap(qApp->windowIcon().pixmap(44, 44));
    top->addWidget(logo);
    brand = new QLabel(QStringLiteral("Videre"), this);
    auto title = font();
    title.setWeight(QFont::Bold);
    title.setPointSizeF(title.pointSizeF() * 1.4);
    brand->setFont(title);
    auto *identity = new QVBoxLayout;
    identity->setSpacing(0);
    identity->addWidget(brand);
    auto *beta = new QLabel(QStringLiteral("BETA"), this);
    beta->setObjectName(QStringLiteral("betaBadge"));
    beta->setAlignment(Qt::AlignCenter);
    identity->addWidget(beta, 0, Qt::AlignLeading);
    top->addLayout(identity, 1);
    toggle = new NavButton(Symbol::Sidebar, tr("Collapse sidebar"), this);
    toggle->setObjectName(QStringLiteral("toggleSidebar"));
    top->addWidget(toggle);
    connect(toggle, &QAbstractButton::clicked, this, &Sidebar::toggleRequested);
    column->addLayout(top);

    scroll = new QScrollArea(this);
    scroll->setObjectName(QStringLiteral("sidebarScroll"));
    scroll->setWidgetResizable(true);
    scroll->setFrameShape(QFrame::NoFrame);
    scroll->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    scroll->setFocusPolicy(Qt::NoFocus);
    scroll->setBackgroundRole(QPalette::AlternateBase);
    auto *content = new QWidget(scroll);
    list = new QVBoxLayout(content);
    list->setContentsMargins(8, 0, 8, 8);
    list->setSpacing(2);
    list->setSizeConstraint(QLayout::SetMinimumSize);
    scroll->setWidget(content);
    content->setAutoFillBackground(false);
    column->addWidget(scroll, 1);
    auto *bottom = new QHBoxLayout;
    bottom->setContentsMargins(8, 4, 8, 0);
    column->addLayout(bottom);

    for (const auto &item : routes) {
        if (item.category) {
            auto *heading = new QLabel(tr(item.category), content);
            heading->setObjectName(QStringLiteral("muted"));
            auto label = font();
            label.setWeight(QFont::DemiBold);
            label.setPointSizeF(label.pointSizeF() * 0.9);
            heading->setFont(label);
            heading->setTextFormat(Qt::PlainText);
            heading->setWordWrap(true);
            heading->setContentsMargins(12, 9, 12, 3);
            headings.insert(destinations.size(), heading);
        }
        const bool pinned = item.symbol == Symbol::Settings;
        const auto id = QString::fromLatin1(item.id);
        const auto name = tr(item.label);
        auto *button = new NavButton(item.symbol, name, pinned ? this : content);
        button->setObjectName(QStringLiteral("nav-") + id);
        button->setCheckable(true);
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
    setCompact(false);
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
    if (next == visible)
        return;
    visible = std::move(next);
    for (auto *heading : std::as_const(headings)) {
        list->removeWidget(heading);
        heading->hide();
    }
    for (int i = 0; i < defaults.size(); ++i) {
        auto *button = destinations.at(i);
        list->removeWidget(button);
        button->setVisible(visible.contains(defaults.at(i)));
    }
    QStringList naturalOrder = defaults;
    naturalOrder.removeIf([&](const QString &id) { return hidden.contains(id); });
    QAbstractButton *previous = toggle;
    int position = 0;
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
        const auto name = button->accessibleName();
        button->setToolTip(i < 9 ? tr("%1  Ctrl+%2").arg(name).arg(i + 1) : name);
        setTabOrder(previous, button);
        previous = button;
    }
    setTabOrder(previous, destinations.last());
}

void Sidebar::setCurrent(const QString &id) {
    for (int i = 0; i < destinations.size(); ++i) {
        auto *button = destinations[i];
        button->setChecked(route(i) == id);
        if (button->isChecked() && !button->isHidden() && scroll->widget()->isAncestorOf(button))
            scroll->ensureWidgetVisible(button);
    }
}

void Sidebar::setCompact(bool compact) {
    const int targetWidth = compact ? 64 : 218;
    if (collapsed == compact && minimumWidth() == targetWidth)
        return;
    collapsed = compact;
    setFixedWidth(targetWidth);
    top->setDirection(compact ? QBoxLayout::TopToBottom : QBoxLayout::LeftToRight);
    brand->setVisible(!compact);
    logo->setVisible(!compact && !logo->pixmap().isNull());
    toggle->setAccessibleName(compact ? tr("Expand sidebar") : tr("Collapse sidebar"));
    toggle->setToolTip(toggle->accessibleName());
    for (auto *heading : std::as_const(headings))
        heading->setVisible(!compact && list->indexOf(heading) >= 0);
    for (auto *button : destinations)
        button->setText(compact ? QString() : button->accessibleName());
}

bool Sidebar::isCompact() const {
    return collapsed;
}

Header::Header(QWidget *parent) : QWidget(parent) {
    setObjectName(QStringLiteral("header"));
    auto *row = new QHBoxLayout(this);
    row->setContentsMargins(12, 12, 12, 12);
    row->setSpacing(6);
    back = new NavButton(Symbol::Back, tr("Back"), this);
    back->setObjectName(QStringLiteral("back"));
    back->setToolTip(tr("Back  Alt+Left"));
    back->setEnabled(false);
    connect(back, &QAbstractButton::clicked, this, &Header::backRequested);
    row->addWidget(back);

    auto *scope = new QButtonGroup(this);
    watch = new NavButton(Symbol::Watch, tr("Watch"), this);
    music = new NavButton(Symbol::Music, tr("Music"), this);
    watch->setObjectName(QStringLiteral("watchScope"));
    music->setObjectName(QStringLiteral("musicScope"));
    for (auto *button : {watch, music}) {
        button->setCheckable(true);
        scope->addButton(button);
        row->addWidget(button);
    }
    connect(scope, &QButtonGroup::buttonClicked, this, [this](QAbstractButton *selected) {
        setMusic(selected == music);
        if (query->text().trimmed().isEmpty())
            emit homeRequested(selected == music);
        else
            submit();
    });

    auto *field = new SearchField(this);
    connect(field->action, &QAction::triggered, this, &Header::submit);
    query = field;
    query->setObjectName(QStringLiteral("search"));
    query->setClearButtonEnabled(true);
    query->setMinimumWidth(150);
    query->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Fixed);
    connect(query, &QLineEdit::returnPressed, this, &Header::submit);
    row->addWidget(query, 1);
    setMusic(false);

    auto *shortcuts = new NavButton(Symbol::Keyboard, tr("Keyboard shortcuts"), this);
    shortcuts->setObjectName(QStringLiteral("shortcuts"));
    shortcuts->setToolTip(tr("Keyboard shortcuts  Ctrl+/"));
    connect(shortcuts, &QAbstractButton::clicked, this, &Header::shortcutsRequested);
    row->addWidget(shortcuts);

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
    installVoiceInput(app, query, mic, music);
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

void Header::setMusic(bool enabled) {
    (enabled ? music : watch)->setChecked(true);
    const auto label = enabled ? tr("Search music") : tr("Search videos");
    query->setAccessibleName(label);
    query->setToolTip(tr("%1  Ctrl+L").arg(label));
    query->setPlaceholderText(width() >= 600 ? query->toolTip() : label);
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
    emit searchRequested(text, music->isChecked());
}

void Header::resizeEvent(QResizeEvent *event) {
    QWidget::resizeEvent(event);
    const bool compact = width() < 600;
    for (auto *button : {watch, music})
        button->setText(compact ? QString() : button->accessibleName());
    if (profile->text().isEmpty() == (width() >= 810))
        setProfile(profile->accessibleName());
    query->setPlaceholderText(compact ? query->accessibleName() : query->toolTip());
    layout()->activate();
}

}
