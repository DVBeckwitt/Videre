#include "Theme.h"

#include <QAbstractItemView>
#include <QComboBox>
#include <QCompleter>
#include <QFileDialog>
#include <QInputDialog>
#include <QLabel>
#include <QLineEdit>
#include <QMenu>
#include <QMessageBox>
#include <QProgressDialog>
#include <QPushButton>
#include <QSignalSpy>
#include <QTest>
#include <QToolButton>
#include <QVBoxLayout>

using namespace videre;

class PopupTest final : public QObject {
    Q_OBJECT

    static QToolButton *closeButton(QWidget &popup) {
        const auto buttons = popup.findChildren<QToolButton *>("popupClose");
        for (auto *button : buttons)
            if (button->window() == &popup)
                return button;
        return nullptr;
    }

private slots:
    void initTestCase() {
        installPopupControls(*qApp);
        applyTheme("dark");
    }

    void dialogCloseRespectsCancelAndFocus() {
        QDialog dialog;
        dialog.setWindowTitle("Account settings");
        auto *controls = new QVBoxLayout(&dialog);
        auto *name = new QLineEdit;
        controls->addWidget(name);
        QSignalSpy rejected(&dialog, &QDialog::rejected);
        for (const auto width : {320, 680}) {
            dialog.resize(width, 150);
            dialog.show();
            QApplication::processEvents();
            QCOMPARE(dialog.findChildren<QToolButton *>("popupClose").size(), 1);
            auto *close = closeButton(dialog);
            QVERIFY(close->isVisible());
            QCOMPARE(close->accessibleName(), "Close");
            QCOMPARE(dialog.focusWidget(), name);
            const auto position = close->mapTo(&dialog, close->rect().center());
            QCOMPARE(dialog.childAt(position), close);
            QVERIFY(position.x() > dialog.width() - 50 && position.y() < name->y());
            QTest::mouseClick(close, Qt::LeftButton);
            QVERIFY(!dialog.isVisible());
        }
        QCOMPARE(rejected.size(), 2);
    }

    void usesExistingDialogHeading() {
        QDialog dialog;
        dialog.setWindowTitle("Profiles");
        auto *layout = new QVBoxLayout(&dialog);
        auto *title = new QLabel(dialog.windowTitle());
        title->setObjectName("title");
        layout->addWidget(title);
        layout->addWidget(new QLineEdit);
        dialog.show();
        QApplication::processEvents();
        QCOMPARE(dialog.findChildren<QLabel *>().size(), 1);
        QVERIFY(title->isVisible());
        auto *close = closeButton(dialog);
        QVERIFY(close && close->isVisible());
        QCOMPARE(title->parentWidget(), close->parentWidget());
        QVERIFY(!title->geometry().intersects(close->geometry()));
    }

    void confirmationDoesNotAcceptDefaultAction() {
        QMessageBox box(QMessageBox::Warning, "Remove account", "Remove the selected account?",
                        QMessageBox::Yes | QMessageBox::Cancel);
        box.setDefaultButton(QMessageBox::Yes);
        box.show();
        QApplication::processEvents();
        auto *close = closeButton(box);
        QVERIFY(close && close->isVisible());
        QTest::mouseClick(close, Qt::LeftButton);
        QCOMPARE(box.result(), int(QMessageBox::Cancel));
    }

    void inputAndFileDialogsRejectWithoutSelection() {
        QInputDialog input;
        input.setLabelText("Profile name");
        QFileDialog files;
        files.setOption(QFileDialog::DontUseNativeDialog);
        for (QDialog *dialog : QList<QDialog *>{&input, &files}) {
            QSignalSpy rejected(dialog, &QDialog::rejected);
            dialog->show();
            QApplication::processEvents();
            auto *close = closeButton(*dialog);
            QVERIFY(close && close->isVisible());
            QTest::mouseClick(close, Qt::LeftButton);
            QCOMPARE(rejected.size(), 1);
        }
    }

    void progressRetainsStopAction() {
        QProgressDialog progress("Saving", "Stop", 0, 10);
        QSignalSpy canceled(&progress, &QProgressDialog::canceled);
        progress.show();
        auto *stop = progress.findChild<QPushButton *>();
        QVERIFY(stop && !stop->icon().isNull());
        QCOMPARE(stop->text(), "Stop");
        QTest::mouseClick(stop, Qt::LeftButton);
        QCOMPARE(canceled.size(), 1);
    }

    void menuDismissesWithoutSelectingAnAction() {
        QMenu menu;
        auto *first = menu.addAction("Play next");
        menu.addAction("Remove");
        QSignalSpy triggered(&menu, &QMenu::triggered);
        for (int i = 0; i < 2; ++i) {
            menu.popup({20, 20});
            QApplication::processEvents();
            auto *close = closeButton(menu);
            QVERIFY(close && close->isVisible());
            QCOMPARE(menu.actions().size(), 2);
            const auto position = close->mapTo(&menu, close->rect().center());
            QCOMPARE(menu.childAt(position), close);
            QVERIFY(position.y() + close->height() / 2 <= menu.actionGeometry(first).top());
            QTest::mouseClick(close, Qt::LeftButton);
            QVERIFY(!menu.isVisible());
        }
        QVERIFY(triggered.isEmpty());
    }

    void closeChoicesWithoutChangingSelection() {
        QComboBox combo;
        combo.addItem("English");
        combo.resize(168, 34);
        combo.show();
        QSignalSpy activated(&combo, &QComboBox::activated);
        for (int i = 0; i < 2; ++i) {
            combo.showPopup();
            QApplication::processEvents();
            auto *view = combo.view();
            auto *popup = view->window();
            auto *close = closeButton(*popup);
            QVERIFY(close && close->isVisible());
            QVERIFY(!view->geometry().intersects(close->geometry()));
            QVERIFY(view->viewport()->rect().contains(view->visualRect(view->currentIndex()).center()));
            const auto last = view->model()->index(combo.count() - 1, 0);
            QVERIFY(view->visualRect(last).bottom() < view->viewport()->height());
            QTest::mouseClick(close, Qt::LeftButton);
            QTRY_VERIFY(!popup->isVisible());
            combo.addItem("Spanish");
        }
        QCOMPARE(combo.currentIndex(), 0);
        QVERIFY(activated.isEmpty());
    }

    void closeSingleSuggestionWithoutSubmitting() {
        QLineEdit search;
        search.resize(200, 36);
        search.show();
        QCompleter suggestions(QStringList{"First song"});
        search.setCompleter(&suggestions);
        suggestions.complete();
        QApplication::processEvents();
        auto *view = suggestions.popup();
        auto *close = closeButton(*view);
        QVERIFY(close && close->isVisible());
        QVERIFY(view->rect().contains(close->geometry()));
        QVERIFY(!view->viewport()->geometry().intersects(close->geometry()));
        QVERIFY(view->viewport()->height() >= view->sizeHintForRow(0));
        QTest::mouseClick(close, Qt::LeftButton);
        QVERIFY(!view->isVisible());
        QVERIFY(search.text().isEmpty());
    }
};

QTEST_MAIN(PopupTest)
#include "PopupTest.moc"
