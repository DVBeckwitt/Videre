#include "Theme.h"

#include <QApplication>
#include <QPalette>
#include <QStyleFactory>
#include <QStyleHints>

namespace videre {
namespace {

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
    return QStringLiteral(R"(
        QLabel#title { font-size: 18pt; font-weight: 700; }
        QLabel#betaBadge {
            background: palette(highlight);
            color: palette(highlighted-text);
            font-size: 8pt;
            font-weight: 700;
            border-radius: 5px;
            padding: 2px 5px;
        }
        QLabel#muted { color: %1; }
        QToolTip { border: 1px solid palette(mid); padding: 4px 8px; }
        QScrollArea#sidebarScroll QScrollBar:vertical { background: transparent; width: 8px; }
        QScrollArea#sidebarScroll QScrollBar::handle:vertical {
            background: palette(mid);
            border-radius: 4px;
            min-height: 32px;
        }
        QScrollArea#sidebarScroll QScrollBar::handle:vertical:hover { background: palette(highlight); }
        QScrollArea#sidebarScroll QScrollBar::add-line:vertical,
        QScrollArea#sidebarScroll QScrollBar::sub-line:vertical { height: 0; }
        QScrollArea#sidebarScroll QScrollBar::add-page:vertical,
        QScrollArea#sidebarScroll QScrollBar::sub-page:vertical { background: transparent; }
        QPushButton {
            background: palette(button);
            color: palette(button-text);
            border: 1px solid transparent;
            border-radius: 8px;
            padding: 6px 12px;
        }
        QPushButton:flat { background: transparent; }
        QPushButton:disabled {
            background: palette(alternate-base);
            color: %1;
            border-color: palette(mid);
        }
        QPushButton:hover:enabled { background: palette(light); }
        QPushButton:pressed:enabled { background: palette(mid); }
        QPushButton:focus { border-color: palette(highlight); }
        QPushButton#primary:enabled, QPushButton:checked:enabled {
            background: palette(highlight);
            color: palette(highlighted-text);
            font-weight: 600;
        }
        QPushButton#primary:focus, QPushButton:checked:focus { border-color: palette(highlighted-text); }
        QPushButton#primary:hover:enabled, QPushButton:checked:hover:enabled { border-color: palette(text); }
        QLineEdit, QTextEdit, QPlainTextEdit {
            background: palette(base);
            border: 1px solid palette(mid);
            border-radius: 8px;
            padding: 6px 8px;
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
        QMenu { background: palette(base); border: 1px solid palette(mid); padding: 4px; }
        QMenu::item { border-radius: 5px; padding: 6px 24px; }
        QMenu::item:selected { background: palette(highlight); color: palette(highlighted-text); }
        QMenu::separator { height: 1px; margin: 4px; background: palette(mid); }
    )").arg(QColor(colors.muted).name());
}

}

void applyTheme(const QString &name, const QString &palette, bool blackBackground) {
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
            [palette, blackBackground] { applyTheme(QStringLiteral("system"), palette, blackBackground); });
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
