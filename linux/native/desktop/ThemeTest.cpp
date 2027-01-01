#include "Navigation.h"
#include "Theme.h"

#include <QAbstractItemView>
#include <QApplication>
#include <QComboBox>
#include <QPushButton>
#include <QScrollArea>
#include <QScrollBar>
#include <QTabBar>
#include <QTest>
#include <QToolButton>
#include <cmath>

using namespace videre;

namespace {

double luminance(const QColor &color) {
    auto linear = [](double channel) {
        return channel <= 0.04045 ? channel / 12.92 : std::pow((channel + 0.055) / 1.055, 2.4);
    };
    return 0.2126 * linear(color.redF()) + 0.7152 * linear(color.greenF()) + 0.0722 * linear(color.blueF());
}

double contrast(const QColor &a, const QColor &b) {
    const auto first = luminance(a);
    const auto second = luminance(b);
    return (qMax(first, second) + 0.05) / (qMin(first, second) + 0.05);
}

QColor fill(QWidget &button) {
    const auto image = button.grab().toImage();
    return image.pixelColor(qRound(10 * image.devicePixelRatio()), image.height() / 2);
}

}

class ThemeTest : public QObject {
    Q_OBJECT
private slots:
    void initTestCase_data() {
        QTest::addColumn<QString>("scheme");
        QTest::addColumn<QString>("palette");
        for (const QString scheme : {"dark", "light"}) {
            for (const QString palette : {"purple", "neutral", "gruvbox"})
                QTest::newRow(qPrintable(scheme + "-" + palette)) << scheme << palette;
        }
    }

    void init() {
        QFETCH_GLOBAL(QString, scheme);
        QFETCH_GLOBAL(QString, palette);
        applyTheme(scheme, palette, false, true);
    }

    void disabledButtonsRemainDistinctAndLegible() {
        QPushButton button("Copy invitation");
        button.resize(360, 48);
        button.show();
        const auto active = fill(button);
        button.setEnabled(false);
        const auto inactive = fill(button);
        const auto text = button.palette().color(QPalette::Disabled, QPalette::ButtonText);
        QVERIFY(active != inactive);
        QCOMPARE(inactive, qApp->palette().color(QPalette::AlternateBase));
        QCOMPARE(text, qApp->palette().color(QPalette::PlaceholderText));
        QVERIFY(contrast(text, inactive) >= 4.5);
        button.setEnabled(true);
        QCOMPARE(fill(button), active);
    }

    void hiddenBarsKeepWheelAndKeyboardScrolling() {
        QScrollArea area;
        auto *content = new QWidget;
        content->resize(1200, 1000);
        area.setWidget(content);
        area.resize(360, 240);
        area.show();
        QApplication::processEvents();
        auto *vertical = area.verticalScrollBar();
        auto *horizontal = area.horizontalScrollBar();
        QVERIFY(vertical->maximum() > 0 && horizontal->maximum() > 0);
        QCOMPARE(area.viewport()->size(), area.contentsRect().size());
        QWheelEvent wheel({10, 10}, area.viewport()->mapToGlobal(QPoint(10, 10)), {}, {0, -120},
                          Qt::NoButton, Qt::NoModifier, Qt::NoScrollPhase, false);
        QApplication::sendEvent(area.viewport(), &wheel);
        QVERIFY(vertical->value() > 0);
        const auto previous = vertical->value();
        QTest::keyClick(&area, Qt::Key_PageDown);
        QVERIFY(vertical->value() > previous);
        QTest::keyClick(&area, Qt::Key_Right);
        QVERIFY(horizontal->value() > 0);
    }

    void buttonsGivePressFeedbackWithoutShifting() {
        for (const QString type : {"normal", "primary", "checked"}) {
            QPushButton button("Play video");
            button.setObjectName(type);
            button.setCheckable(type == "checked");
            button.setChecked(button.isCheckable());
            button.resize(180, 40);
            button.show();
            const auto text = type == "normal" ? QPalette::ButtonText : QPalette::HighlightedText;
            const auto resting = fill(button);
            const auto hint = button.sizeHint();
            button.setDown(true);
            const auto pressed = fill(button);
            QVERIFY2(pressed != resting, qPrintable(type));
            QVERIFY(contrast(qApp->palette().color(text), pressed) >= 4.5);
            QCOMPARE(button.sizeHint(), hint);
            button.setDown(false);
            QCOMPARE(fill(button), resting);
        }
    }

    void primaryGradientKeepsBothEndsLegible() {
        QFETCH_GLOBAL(QString, palette);
        QPushButton button("Play all");
        button.setObjectName("primary");
        button.resize(220, 44);
        button.show();
        button.setAttribute(Qt::WA_UnderMouse, false);
        const auto image = button.grab().toImage();
        const int inset = qRound(10 * image.devicePixelRatio());
        const auto left = image.pixelColor(inset, image.height() / 2);
        const auto right = image.pixelColor(image.width() - 1 - inset, image.height() / 2);
        const auto text = qApp->palette().highlightedText().color();
        QVERIFY(contrast(text, left) >= 4.5);
        QVERIFY(contrast(text, right) >= 4.5);
        if (palette == "purple") {
            QVERIFY(left != right);
        } else {
            QCOMPARE(left, qApp->palette().highlight().color());
            QCOMPARE(right, left);
        }
    }

    void comboPopupSelectionRemainsLegible() {
        QComboBox combo;
        const QString longest = "Most recently published";
        combo.addItems({"Newest", "Oldest", "Popular", longest});
        combo.resize(100, 44);
        combo.show();
        combo.showPopup();
        auto *view = combo.view();
        QTRY_VERIFY(view->isVisible());
        QVERIFY(view->viewport()->width() >= view->fontMetrics().horizontalAdvance(longest));
        for (int row = 0; row < 2; ++row) {
            if (row)
                QTest::keyClick(view, Qt::Key_Down);
            QCOMPARE(view->currentIndex().row(), row);
            const auto rect = view->visualRect(view->currentIndex()).intersected(view->viewport()->rect());
            QVERIFY(!rect.isEmpty());
            const auto image = view->viewport()->grab(rect).toImage();
            QVERIFY(!image.isNull());
            const auto background = image.pixelColor(image.width() * 3 / 4, image.height() / 2);
            QVERIFY(contrast(background, qApp->palette().base().color()) >= 3.0);
            double textContrast = 1.0;
            for (int y = image.height() / 4; y < image.height() * 3 / 4; ++y)
                for (int x = image.width() / 5; x < image.width() / 2; ++x)
                    textContrast = qMax(textContrast, contrast(image.pixelColor(x, y), background));
            QVERIFY(textContrast >= 4.5);
        }
        combo.hidePopup();
    }

    void activeSidebarLabelRemainsLegibleOnPress() {
        Sidebar sidebar;
        auto *home = sidebar.findChild<QToolButton *>("nav-home");
        QVERIFY(home && home->isChecked());
        sidebar.show();
        QTest::mousePress(home, Qt::LeftButton);
        const auto background = fill(*home);
        QTest::mouseRelease(home, Qt::LeftButton);
        QVERIFY(contrast(home->palette().color(QPalette::Highlight), background) >= 4.5);
    }

    void tabsShowSelectionAcrossKeyboardChanges() {
        QTabBar bar;
        bar.addTab("Videos");
        bar.addTab("Playlists");
        bar.resize(360, bar.sizeHint().height());
        bar.show();
        const auto first = bar.tabRect(0);
        const auto second = bar.tabRect(1);
        auto background = [&](const QRect &tab) {
            const auto image = bar.grab().toImage();
            return image.pixelColor(QPoint(tab.left() + 10, tab.center().y()) * image.devicePixelRatio());
        };
        const auto accent = qApp->palette().color(QPalette::Highlight);
        QCOMPARE(background(first), accent);
        QVERIFY(background(second) != accent);
        QTest::keyClick(&bar, Qt::Key_Right);
        QCOMPARE(bar.currentIndex(), 1);
        QCOMPARE(bar.tabRect(0), first);
        QCOMPARE(bar.tabRect(1), second);
        QVERIFY(background(first) != accent);
        QCOMPARE(background(second), accent);
        QVERIFY(contrast(accent, qApp->palette().color(QPalette::HighlightedText)) >= 4.5);
    }
};

QTEST_MAIN(ThemeTest)
#include "ThemeTest.moc"
