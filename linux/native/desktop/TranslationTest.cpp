#include "translation.h"
#include "translation_format.h"
#include "core/modules.h"

#include <QApplication>
#include <QComboBox>
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLabel>
#include <QMainWindow>
#include <QTemporaryDir>
#include <QTest>
#include <QToolButton>
#include <QTranslator>

using namespace videre;

class TranslationTest final : public QObject {
    Q_OBJECT
private slots:
    void placeholderSafety() {
        auto format = TranslationFormat::parse("Added {title}.");
        QCOMPARE(format.source, "Added %1.");
        QCOMPARE(format.translate("« {title} » ajouté."), "« %1 » ajouté.");
        QVERIFY(format.translate("Added {artist}.").isEmpty());
        QVERIFY(format.translate("Missing title").isEmpty());
        QVERIFY(format.translate("{title} {title}").isEmpty());
        QVERIFY(format.translate("Added {title} to %2.").isEmpty());
        QVERIFY(TranslationFormat::parse("{count, plural, other {tracks}}").source.isEmpty());
        QVERIFY(TranslationFormat::parse("{a} and {b}").source.isEmpty());
        QCOMPARE(TranslationFormat::parse("Title").translate("Titre de l''album"), "Titre de l'album");
    }

    void languagesHaveUsableCatalogs() {
        const auto available = availableLanguages();
        QVERIFY(!available.isEmpty());
        for (const auto &[code, label] : available) {
            QVERIFY(!label.trimmed().isEmpty());
            QVERIFY(QLocale(code).language() != QLocale::C);
            if (code == "en")
                continue;
            QFile file(":/videre/languages/" + code + ".json");
            QVERIFY(file.open(QIODevice::ReadOnly));
            const auto translations = QJsonDocument::fromJson(file.readAll()).object();
            QVERIFY2(!translations.isEmpty(), qPrintable(code));
            for (auto it = translations.begin(); it != translations.end(); ++it) {
                const auto text = it.value().toString();
                QVERIFY(!text.isEmpty() && text != it.key());
                QCOMPARE(text.count("%1"), it.key().count("%1"));
                QVERIFY(!text.contains('{') && !text.contains('}'));
            }
        }
    }

    void startup_data() {
        QTest::addColumn<QString>("code");
        QTest::addColumn<QString>("settings");
        QTest::addColumn<bool>("rtl");
        QTest::newRow("English") << QString("en") << QString("Settings") << false;
        QTest::newRow("German") << QString("de") << QString("Einstellungen") << false;
        QTest::newRow("French") << QString("fr") << QString("Paramètres") << false;
        QTest::newRow("Arabic") << QString("ar") << QString("الإعدادات") << true;
        QTest::newRow("Simplified Chinese") << QString("zh") << QString("设置") << false;
        QTest::newRow("Traditional Chinese") << QString("zh_Hant") << QString("設定") << false;
    }

    void startup() {
        QFETCH(QString, code);
        QFETCH(QString, settings);
        QFETCH(bool, rtl);
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Store store(root.path());
        QVERIFY(setUiLanguage(store, code));
        installTranslations(*qApp, store);
        App app(store);
        std::unique_ptr<QMainWindow> window(createWindow(app, {}));
        window->resize(1280, 800);
        window->show();
        auto *button = window->findChild<QToolButton *>("nav-settings");
        QVERIFY(button);
        QCOMPARE(button->accessibleName(), settings);
        QCOMPARE(window->isRightToLeft(), rtl);
        QCOMPARE(button->mapTo(window.get(), QPoint()).x() > window->width() / 2, rtl);
        QCOMPARE(QCoreApplication::translate("videre::Sidebar", "Untranslated test string"),
                 "Untranslated test string");
        button->click();
        auto *selector = window->findChild<QComboBox *>("uiLanguage");
        QVERIFY(selector && selector->isVisible());
        QCOMPARE(selector->currentData().toString(), code);
        auto *page = window->findChild<QWidget *>("settingsPage");
        QVERIFY(page);
        auto *heading = page->findChild<QLabel *>("title");
        QVERIFY(heading);
        QCOMPARE(heading->text(), settings);
        window->resize(640, 480);
        QTRY_COMPARE(window->size(), QSize(640, 480));
    }

    void cleanup() {
        const auto translators = qApp->findChildren<QTranslator *>(QString(), Qt::FindDirectChildrenOnly);
        for (auto *translator : translators)
            delete translator;
        qApp->setLayoutDirection(Qt::LeftToRight);
    }
};

QTEST_MAIN(TranslationTest)
#include "TranslationTest.moc"
