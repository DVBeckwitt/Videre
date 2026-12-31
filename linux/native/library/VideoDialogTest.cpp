#include "VideoDialog.h"

#include <QApplication>
#include <QDialog>
#include <QDialogButtonBox>
#include <QDoubleSpinBox>
#include <QFile>
#include <QFileDialog>
#include <QLineEdit>
#include <QPushButton>
#include <QScopeGuard>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>

using namespace videre::library;

class VideoDialogTest final : public QObject {
    Q_OBJECT
public:
    static void initMain() {
        QCoreApplication::setAttribute(Qt::AA_DontUseNativeDialogs);
    }

private:
    QTemporaryDir directory;

    template<class Action>
    std::optional<VideoChoice> interact(const std::optional<VideoPairing> &current, Action action) {
        QTimer::singleShot(0, this, [action] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            QVERIFY(dialog);
            const auto close = qScopeGuard([dialog] {
                if (dialog->isVisible()) dialog->reject();
            });
            auto *buttons = dialog->findChild<QDialogButtonBox *>();
            auto *offset = dialog->findChild<QDoubleSpinBox *>();
            auto *path = dialog->findChild<QLineEdit *>("videoFile");
            auto *remove = dialog->findChild<QPushButton *>("removeVideo");
            QVERIFY(buttons && offset && path && remove);
            action(buttons, offset, path, remove);
        });
        return chooseVideo(nullptr, "Song <1> & friends", current);
    }

private slots:
    void initTestCase() {
        QVERIFY(directory.isValid());
    }

    void offsetOnly_data() {
        QTest::addColumn<qint64>("milliseconds");
        QTest::newRow("delay") << qint64(-1234);
        QTest::newRow("advance") << qint64(1234);
        QTest::newRow("one millisecond") << qint64(1);
        QTest::newRow("zero") << qint64(0);
        QTest::newRow("minimum") << -maxVideoOffsetMs;
        QTest::newRow("maximum") << maxVideoOffsetMs;
    }

    void offsetOnly() {
        QFETCH(qint64, milliseconds);
        const VideoPairing current{directory.filePath("夜 #1.mp4"), {}, -375};
        const auto result = interact(current, [&](auto *buttons, auto *offset, auto *file, auto *) {
            QCOMPARE(file->text(), current.path);
            QVERIFY(file->isReadOnly());
            QCOMPARE(offset->decimals(), 3);
            QCOMPARE(offset->minimum(), -86400.0);
            QCOMPARE(offset->maximum(), 86400.0);
            QCOMPARE(offset->value(), -0.375);
            auto *save = buttons->button(QDialogButtonBox::Save);
            QVERIFY(!save->isEnabled());
            offset->setValue(milliseconds / 1000.0);
            QVERIFY(save->isEnabled());
            save->click();
        });
        QVERIFY(result);
        QCOMPARE(result->path, current.path);
        QCOMPARE(result->offsetMs, milliseconds);
        QVERIFY(!result->selectedFile);
    }

    void noVideo() {
        const auto result = interact({}, [](auto *buttons, auto *offset, auto *file, auto *remove) {
            QVERIFY(file->text().isEmpty());
            QVERIFY(!file->placeholderText().isEmpty());
            QVERIFY(!offset->isEnabled());
            QVERIFY(!remove->isEnabled());
            QVERIFY(!buttons->button(QDialogButtonBox::Save)->isEnabled());
            buttons->button(QDialogButtonBox::Cancel)->click();
        });
        QVERIFY(!result);
    }

    void cancelAndRemoveUnavailableVideo() {
        const VideoPairing current{directory.filePath("missing.webm"), {}, 425};
        const auto cancelled = interact(current, [](auto *buttons, auto *offset, auto *, auto *remove) {
            offset->setValue(-2.125);
            remove->click();
            QVERIFY(!offset->isEnabled());
            buttons->button(QDialogButtonBox::Cancel)->click();
        });
        QVERIFY(!cancelled);
        const auto removed = interact(current, [](auto *buttons, auto *offset, auto *file, auto *remove) {
            QVERIFY(remove->isEnabled());
            remove->click();
            QVERIFY(file->text().isEmpty());
            QVERIFY(!offset->isEnabled());
            buttons->button(QDialogButtonBox::Save)->click();
        });
        QVERIFY(removed);
        QVERIFY(removed->path.isEmpty());
        QCOMPARE(removed->offsetMs, 0);
        QVERIFY(!removed->selectedFile);
    }

    void undoRemovalKeepsFile() {
        const VideoPairing current{directory.filePath("original.mp4"), {}, -250};
        QFile original(current.path);
        QVERIFY(original.open(QIODevice::WriteOnly));
        QCOMPARE(original.write("fixture"), 7);
        original.close();
        const auto result = interact(current, [&](auto *buttons, auto *offset, auto *file, auto *remove) {
            remove->click();
            remove->click();
            QCOMPARE(file->text(), current.path);
            QCOMPARE(offset->value(), -0.25);
            QVERIFY(!buttons->button(QDialogButtonBox::Save)->isEnabled());
            remove->click();
            buttons->button(QDialogButtonBox::Save)->click();
        });
        QVERIFY(result && result->path.isEmpty());
        QVERIFY(original.open(QIODevice::ReadOnly));
        QCOMPARE(original.readAll(), QByteArray("fixture"));
    }

    void chooseFile_data() {
        QTest::addColumn<QString>("previous");
        QTest::newRow("new") << QString{};
        QTest::newRow("replace") << QString("earlier.webm");
        QTest::newRow("reselect") << QString("chosen #1.mp4");
    }

    void chooseFile() {
        QFETCH(QString, previous);
        const auto path = directory.filePath("chosen #1.mp4");
        QFile video(path);
        QVERIFY(video.open(QIODevice::WriteOnly));
        QCOMPARE(video.write("fixture"), 7);
        video.close();
        std::optional<VideoPairing> current;
        if (!previous.isEmpty()) current = VideoPairing{directory.filePath(previous), {}, 235};
        const auto result = interact(current, [&](auto *buttons, auto *, auto *file, QPushButton *remove) {
            auto *choose = remove->window()->findChild<QPushButton *>("chooseVideo");
            QVERIFY(choose);
            QTimer::singleShot(0, choose, [choose, path] {
                auto *picker = choose->window()->findChild<QFileDialog *>();
                QVERIFY(picker);
                const auto close = qScopeGuard([picker] {
                    if (picker->isVisible()) picker->reject();
                });
                QCOMPARE(picker->fileMode(), QFileDialog::ExistingFile);
                QCOMPARE(picker->supportedSchemes(), QStringList{"file"});
                picker->setFocus();
                picker->selectFile(path);
                static_cast<QDialog *>(picker)->accept();
            });
            choose->click();
            QCOMPARE(file->text(), path);
            auto *save = buttons->button(QDialogButtonBox::Save);
            QVERIFY(save->isEnabled());
            save->click();
        });
        QVERIFY(result && result->selectedFile);
        QCOMPARE(result->path, path);
        QCOMPARE(result->offsetMs, current && current->path == path ? 235 : 0);
    }
};

QTEST_MAIN(VideoDialogTest)
#include "VideoDialogTest.moc"
