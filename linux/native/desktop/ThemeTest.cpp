#include "Theme.h"

#include <QApplication>
#include <QPushButton>
#include <QTest>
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

QColor fill(QPushButton &button) {
    const auto image = button.grab().toImage();
    return image.pixelColor(qRound(10 * image.devicePixelRatio()), image.height() / 2);
}

}

class ThemeTest : public QObject {
    Q_OBJECT
private slots:
    void disabledButtonsRemainDistinctAndLegible_data() {
        QTest::addColumn<QString>("scheme");
        QTest::addColumn<QString>("palette");
        for (const QString scheme : {"dark", "light"}) {
            for (const QString palette : {"purple", "neutral", "gruvbox"})
                QTest::newRow(qPrintable(scheme + "-" + palette)) << scheme << palette;
        }
    }

    void disabledButtonsRemainDistinctAndLegible() {
        QFETCH(QString, scheme);
        QFETCH(QString, palette);
        applyTheme(scheme, palette);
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
};

QTEST_MAIN(ThemeTest)
#include "ThemeTest.moc"
