#include "Theme.h"

#include <QAbstractItemView>
#include <QApplication>
#include <QComboBox>
#include <QDialog>
#include <QEvent>
#include <QHBoxLayout>
#include <QLabel>
#include <QMenu>
#include <QPalette>
#include <QProgressDialog>
#include <QPushButton>
#include <QScreen>
#include <QStyle>
#include <QStyleFactory>
#include <QStyleHints>
#include <QToolButton>
#include <QWidget>
#if QT_VERSION >= QT_VERSION_CHECK(6, 12, 0)
#include <QAccessibilityHints>
#endif

namespace videre {
namespace {

bool reducedMotion = false;
bool purpleTheme = true;

class PopupControls final : public QObject {
public:
    using QObject::QObject;

private:
    static void prepareDialog(QDialog *dialog) {
        if (auto *progress = qobject_cast<QProgressDialog *>(dialog)) {
            if (auto *cancel = progress->findChild<QPushButton *>(QString(), Qt::FindDirectChildrenOnly))
                cancel->setIcon(dialog->style()->standardIcon(QStyle::SP_TitleBarCloseButton));
            return;
        }
        auto *layout = dialog->layout();
        if (!layout || layout->menuBar())
            return;
        auto *header = new QWidget(dialog);
        auto *row = new QHBoxLayout(header);
        row->setContentsMargins(12, 4, 6, 0);
        auto *title = dialog->findChild<QLabel *>("title", Qt::FindDirectChildrenOnly);
        if (title && layout->indexOf(title) == 0 && title->text() == dialog->windowTitle()) {
            layout->removeWidget(title);
        } else {
            title = new QLabel(header);
            title->setTextFormat(Qt::PlainText);
            title->setText(dialog->windowTitle());
            title->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
            auto font = title->font();
            font.setBold(true);
            title->setFont(font);
            connect(dialog, &QWidget::windowTitleChanged, title, &QLabel::setText);
        }
        row->addWidget(title, 1);
        auto *close = popupCloseButton(header);
        connect(close, &QToolButton::clicked, dialog, &QWidget::close);
        row->addWidget(close);
        layout->setMenuBar(header);
    }

    static void preparePopup(QWidget *popup, QEvent *event) {
        auto *combo = qobject_cast<QComboBox *>(popup->parentWidget());
        if (qobject_cast<QMenu *>(popup))
            combo = nullptr;
        if (event->type() == QEvent::Hide) {
            if (combo && !event->spontaneous())
                popup->setContentsMargins(0, 0, 0, 0);
            return;
        }
        auto *close = popup->findChild<QToolButton *>("popupClose", Qt::FindDirectChildrenOnly);
        if (!close) {
            close = popupCloseButton(popup);
            close->setFocusPolicy(Qt::NoFocus);
            if (combo)
                connect(close, &QToolButton::clicked, combo, &QComboBox::hidePopup);
            else
                connect(close, &QToolButton::clicked, popup, &QWidget::close);
            if (qobject_cast<QAbstractItemView *>(popup)) {
                popup->setStyleSheet(popup->styleSheet() + QStringLiteral(
                    "QAbstractItemView { padding-%1: %2px; } QAbstractItemView::item { min-height: %3px; }")
                    .arg(popup->isRightToLeft() ? "left" : "right")
                    .arg(close->width() + 8).arg(close->height() + 4));
            } else if (!combo) {
                popup->setContentsMargins(0, close->height(), 0, 0);
            }
        }
        if (combo && event->type() == QEvent::Show && !event->spontaneous()) {
            // Reserve space after Qt measures the choices so it keeps the last row visible.
            const auto screen = popup->screen()->availableGeometry();
            auto rect = popup->geometry();
            rect.setHeight(qMin(screen.height(), rect.height() + close->height()));
            rect.moveTop(qMax(screen.top(), rect.top() - close->height()));
            popup->setGeometry(rect);
            popup->setContentsMargins(0, close->height(), 0, 0);
        }
        close->move(popup->isRightToLeft() ? 4 : popup->width() - close->width() - 4, 3);
    }

    bool eventFilter(QObject *target, QEvent *event) override {
        if (event->type() == QEvent::Polish || event->type() == QEvent::Show) {
            if (auto *dialog = qobject_cast<QDialog *>(target); dialog && dialog->isWindow())
                prepareDialog(dialog);
        }
        if (event->type() == QEvent::Polish || event->type() == QEvent::Show ||
            event->type() == QEvent::Resize || event->type() == QEvent::Hide) {
            if (auto *popup = qobject_cast<QWidget *>(target); popup && popup->windowType() == Qt::Popup)
                preparePopup(popup, event);
        }
        return false;
    }
};

struct Colors {
    QRgb window, surface, field, button, outline, text, muted, accent, onAccent, link;
};

constexpr Colors purpleDark{
    0x15131b, 0x1f1c27, 0x262330, 0x34303f, 0x474252,
    0xf1edf8, 0xbab4c8, 0xc5a8ff, 0x281343, 0xceb5ff};
constexpr Colors purpleLight{
    0xfbf9ff, 0xf3eff9, 0xffffff, 0xeae5f2, 0xd7d0e1,
    0x201b2a, 0x645c72, 0x6735aa, 0xffffff, 0x54279a};
constexpr Colors neutralDark{
    0x161616, 0x202020, 0x282828, 0x363636, 0x494949,
    0xf4f4f4, 0xb9b9b9, 0xe0e0e0, 0x181818, 0xe0e0e0};
constexpr Colors neutralLight{
    0xfafafa, 0xf1f1f1, 0xffffff, 0xe6e6e6, 0xd1d1d1,
    0x202020, 0x5d5d5d, 0x383838, 0xffffff, 0x202020};
constexpr Colors gruvboxDark{
    0x282828, 0x32302f, 0x3c3836, 0x504945, 0x665c54,
    0xfbf1c7, 0xd5c4a1, 0xffa756, 0x282828, 0x9ac989};
constexpr Colors gruvboxLight{
    0xfbf1c7, 0xf6ebbf, 0xf9f5d7, 0xebdbb2, 0xd5c4a1,
    0x282828, 0x5d5046, 0x8e3100, 0xfbf1c7, 0x30574c};

Colors colorsFor(bool dark, const QString &name) {
    if (name == "gruvbox")
        return dark ? gruvboxDark : gruvboxLight;
    if (name == "neutral")
        return dark ? neutralDark : neutralLight;
    return dark ? purpleDark : purpleLight;
}

QPalette makePalette(const Colors &colors) {
    QPalette palette;
    palette.setColor(QPalette::Window, colors.window);
    palette.setColor(QPalette::AlternateBase, colors.surface);
    palette.setColor(QPalette::Base, colors.field);
    palette.setColor(QPalette::ToolTipBase, colors.field);
    palette.setColor(QPalette::Button, colors.button);
    palette.setColor(QPalette::Light, QColor(colors.button).lighter(125));
    palette.setColor(QPalette::Midlight, QColor(colors.button).lighter(110));
    palette.setColor(QPalette::Mid, colors.outline);
    palette.setColor(QPalette::Dark, QColor(colors.outline).darker(120));
    palette.setColor(QPalette::Shadow, QColor(colors.window).darker(145));
    for (const auto role : {QPalette::WindowText, QPalette::Text, QPalette::ButtonText,
                            QPalette::ToolTipText, QPalette::BrightText}) {
        palette.setColor(role, colors.text);
        palette.setColor(QPalette::Disabled, role, colors.muted);
    }
    palette.setColor(QPalette::PlaceholderText, colors.muted);
    palette.setColor(QPalette::Highlight, colors.accent);
    palette.setColor(QPalette::HighlightedText, colors.onAccent);
    palette.setColor(QPalette::Link, colors.link);
    palette.setColor(QPalette::LinkVisited, colors.muted);
#if QT_VERSION >= QT_VERSION_CHECK(6, 6, 0)
    palette.setColor(QPalette::Accent, colors.accent);
#endif
    return palette;
}

QString styleSheet(const Colors &colors) {
    const auto tint = [](QRgb base, QRgb overlay, double strength) {
        const auto channel = [strength](int a, int b) { return qRound(a + (b - a) * strength); };
        return QColor(channel(qRed(base), qRed(overlay)), channel(qGreen(base), qGreen(overlay)),
                      channel(qBlue(base), qBlue(overlay))).name();
    };
    auto css = QStringLiteral(R"(
        QLabel#title { font-size: 18pt; font-weight: 700; }
        QLabel#muted, QLabel#sidebarSection { color: %1; }
        QToolTip { border: 1px solid palette(mid); padding: 4px 8px; }
        QToolButton[popupClose="true"] { color: palette(window-text); border: none; border-radius: 14px; font-size: 21px; }
        QToolButton[popupClose="true"]:hover, QToolButton[popupClose="true"]:focus { background: %2; }
        QToolButton[popupClose="true"]:pressed { background: %3; }
        QScrollBar:vertical { width: 0; }
        QScrollBar:horizontal { height: 0; }
        QSplitter::handle { background: transparent; border: none; }
        QPushButton {
            background: palette(button);
            color: palette(button-text);
            border: 1px solid transparent;
            border-radius: 13px;
            padding: 6px 12px;
        }
        QPushButton:flat { background: transparent; }
        QPushButton:disabled {
            background: palette(alternate-base);
            color: %1;
            border-color: palette(mid);
        }
        QPushButton:hover:enabled, QTabBar::tab:!selected:hover:enabled { background: %2; }
        QPushButton:pressed:enabled, QTabBar::tab:!selected:pressed:enabled { background: %3; }
        QPushButton:focus { border-color: palette(highlight); }
        QTabWidget::pane { border: none; }
        QTabBar::tab {
            background: transparent;
            color: palette(button-text);
            border: 1px solid transparent;
            border-radius: 13px;
            margin: 2px 2px 5px;
            padding: 6px 12px;
        }
        QTabBar::tab:disabled { color: %1; }
        QPushButton#primary:enabled, QPushButton:checked:enabled, QTabBar::tab:selected:enabled {
            background: palette(highlight);
            color: palette(highlighted-text);
        }
        QPushButton#primary:enabled { font-weight: 600; }
        QPushButton#primary:focus, QPushButton:checked:focus,
        QTabBar::tab:selected:focus { border-color: palette(highlighted-text); }
        QPushButton#primary:hover:enabled, QPushButton:checked:hover:enabled,
        QTabBar::tab:selected:hover:enabled { background: %4; }
        QPushButton#primary:pressed:enabled, QPushButton:checked:pressed:enabled,
        QTabBar::tab:selected:pressed:enabled { background: %5; }
        QLineEdit, QTextEdit, QPlainTextEdit {
            background: palette(base);
            border: 1px solid palette(mid);
            border-radius: 12px;
            padding: 6px 10px;
        }
        QComboBox {
            background: palette(button);
            border: 1px solid transparent;
            border-radius: 12px;
            padding: 5px 10px;
        }
        QComboBox:hover:enabled { background: %2; }
        QComboBox:focus { border-color: palette(highlight); }
        QComboBox::drop-down { border: none; width: 25px; }
        QComboBox::down-arrow { image: url(:/videre/icons/chevron-%6.xpm); width: 12px; height: 7px; }
        QComboBox QAbstractItemView { padding: 4px; border: 1px solid palette(mid); }
        QComboBox QAbstractItemView::item { padding: 5px 8px; border-radius: 6px; }
        QComboBox::item:selected, QComboBox QAbstractItemView::item:selected, QMenu::item:selected {
            background: palette(highlight);
            color: palette(highlighted-text);
        }
        QLineEdit:focus, QTextEdit:focus, QPlainTextEdit:focus { border-color: palette(highlight); }
        QComboBox QLineEdit, QAbstractSpinBox QLineEdit, QAbstractItemView QLineEdit {
            border: none;
            padding: 0;
        }
        QLineEdit#search {
            border-radius: 16px;
            padding: 7px 10px;
        }
        QMenu { background: palette(base); border: 1px solid palette(mid); padding: 5px; }
        QMenu::item { border-radius: 8px; padding: 6px 24px; }
        QMenu::separator { height: 1px; margin: 4px; background: palette(mid); }
    )").arg(QColor(colors.muted).name(),
            tint(colors.button, colors.accent, 0.12), tint(colors.button, colors.accent, 0.24),
            tint(colors.accent, colors.onAccent, 0.07), tint(colors.accent, colors.onAccent, 0.14),
            QColor(colors.button).lightness() < 128 ? QStringLiteral("dark") : QStringLiteral("light"));
    if (purpleTheme) {
        const bool dark = colors.accent == purpleDark.accent;
        css += QStringLiteral(R"(
            QPushButton#primary:enabled {
                background: qlineargradient(x1:0, y1:0, x2:1, y2:0, stop:0 %1, stop:1 %2);
            }
            QPushButton#primary:hover:enabled { background: palette(highlight); }
            QPushButton#primary:pressed:enabled { background: %3; }
            QLineEdit#search:focus {
                background: qlineargradient(x1:0, y1:0, x2:1, y2:0, stop:0 %4, stop:1 palette(base));
            }
        )").arg(dark ? "#b5b2ff" : "#563cba", dark ? "#dba5fa" : "#832fa1",
                tint(colors.accent, colors.onAccent, 0.14), tint(colors.field, colors.accent, 0.11));
    }
    return css;
}

}

void installPopupControls(QApplication &application) {
    application.installEventFilter(new PopupControls(&application));
}

QToolButton *popupCloseButton(QWidget *parent) {
    auto *button = new QToolButton(parent);
    button->setObjectName("popupClose");
    button->setProperty("popupClose", true);
    button->setText(QStringLiteral("×"));
    button->setAccessibleName(QObject::tr("Close"));
    button->setToolTip(button->accessibleName());
    button->setCursor(Qt::PointingHandCursor);
    button->setFixedSize(28, 28);
    return button;
}

bool isPurpleTheme() {
    return purpleTheme;
}

int feedbackDuration(const QWidget *widget) {
    if (reducedMotion)
        return 0;
#if QT_VERSION >= QT_VERSION_CHECK(6, 12, 0)
    if (qApp->styleHints()->accessibility()->motionPreference() == Qt::MotionPreference::ReducedMotion)
        return 0;
#endif
    constexpr int maxFeedbackMs = 140;
    return qBound(0, widget->style()->styleHint(QStyle::SH_Widget_Animation_Duration, nullptr, widget), maxFeedbackMs);
}

void applyTheme(const QString &name, const QString &palette, bool blackBackground, bool reduceMotion) {
    reducedMotion = reduceMotion;
    purpleTheme = palette == "purple";
    qApp->setProperty("reduceMotion", reduceMotion);
    static const bool systemDark = qApp->palette().window().color().lightness() < 128;
    bool dark = name != "light";
#if QT_VERSION >= QT_VERSION_CHECK(6, 5, 0)
    static QMetaObject::Connection schemeObserver;
    QObject::disconnect(schemeObserver);
    if (name == "system") {
        auto *hints = qApp->styleHints();
        dark = hints->colorScheme() == Qt::ColorScheme::Unknown
            ? systemDark : hints->colorScheme() == Qt::ColorScheme::Dark;
        schemeObserver = QObject::connect(hints, &QStyleHints::colorSchemeChanged, qApp,
            [palette, blackBackground, reduceMotion] {
                applyTheme(QStringLiteral("system"), palette, blackBackground, reduceMotion);
            });
    }
#else
    if (name == "system")
        dark = systemDark;
#endif
    if (qApp->styleSheet().isEmpty())
        QApplication::setStyle(QStyleFactory::create(QStringLiteral("Fusion")));
    auto colors = colorsFor(dark, palette);
    if (dark && blackBackground)
        colors.window = 0x000000;
    QApplication::setPalette(makePalette(colors));
    const auto css = styleSheet(colors);
    if (qApp->styleSheet() != css)
        qApp->setStyleSheet(css);
}

}
