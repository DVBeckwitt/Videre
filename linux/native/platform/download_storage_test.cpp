#include "background_window.h"
#include "download_storage.h"
#include "downloads.h"

#include <QCheckBox>
#include <QComboBox>
#include <QCryptographicHash>
#include <QDialogButtonBox>
#include <QListWidget>
#include <QMainWindow>
#include <QMessageBox>
#include <QPushButton>
#include <QScopeGuard>
#include <QSpinBox>
#include <QSystemTrayIcon>
#include <QTemporaryDir>
#include <QtTest>
#include <memory>

using namespace videre;

namespace {

MediaItem saveCopy(Store &store, Kind kind, const QString &name, int age) {
    MediaItem item;
    item.kind = kind;
    item.id = item.title = name;
    const auto digest = QCryptographicHash::hash(item.key().toUtf8(), QCryptographicHash::Sha256).toHex();
    const auto directory = store.profileDir() + "/downloads";
    const auto path = directory + "/" + digest + (item.isAudio() ? ".m4a" : ".mp4");
    QFile file(path);
    constexpr qint64 bytes = 1024 * 1024;
    if (!QDir().mkpath(directory) || !file.open(QFile::WriteOnly) || !file.resize(bytes) ||
        !file.setFileTime(QDateTime::currentDateTimeUtc().addDays(-age), QFileDevice::FileModificationTime))
        return {};
    file.close();
    item.url = QUrl::fromLocalFile(path);
    item.extra = {{"downloaded", true}, {"downloadBytes", bytes}};
    store.save("downloads", item);
    return item;
}

}

class DownloadStorageTest : public QObject {
    Q_OBJECT

private slots:
    void cleanupRespectsProfileScopeQueueAndConfirmation() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Store store(temp.path());
        const auto first = store.profileId();
        const auto other = store.addProfile("Other");
        const auto oldest = saveCopy(store, Kind::Video, "Oldest", 2);
        const auto latest = saveCopy(store, Kind::Video, "Newest", 1);
        const auto playing = saveCopy(store, Kind::Video, "In queue", 3);
        const auto song = saveCopy(store, Kind::Song, "Music", 4);
        const auto imported = saveCopy(store, Kind::LocalAudio, "Imported", 5);
        App app(store);
        app.enqueue(playing);
        Downloads model(app);
        QCOMPARE(model.rowCount(), 5);
        QWidget parent;
        const auto choose = [&](bool confirm, bool modify) {
            QTimer::singleShot(0, &parent, [&] {
                auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
                QVERIFY(dialog);
                auto *scope = dialog->findChild<QComboBox *>("cleanupScope");
                auto *target = dialog->findChild<QSpinBox *>("cleanupTarget");
                auto *remove = dialog->findChild<QPushButton *>("cleanupRemove");
                auto *list = dialog->findChild<QListWidget *>();
                const auto close = qScopeGuard([dialog] {
                    if (dialog->isVisible())
                        dialog->reject();
                });
                QVERIFY(scope && target && remove && list);
                QVERIFY(!remove->isEnabled());
                QCOMPARE(target->maximum(), 3);
                scope->setCurrentIndex(scope->findData(int(Kind::Video)));
                QCOMPARE(target->maximum(), 2);
                target->setValue(1);
                QCOMPARE(list->count(), 1);
                QVERIFY(list->item(0)->text().contains(oldest.title));
                QTimer::singleShot(0, &parent, [&] {
                    auto *prompt = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
                    QVERIFY(prompt);
                    prompt->done(confirm ? QMessageBox::Yes : QMessageBox::No);
                    if (modify)
                        QVERIFY(QFile::resize(oldest.url.toLocalFile(), 123));
                });
                remove->click();
            });
            manageDownloads(app, model, &parent);
        };
        choose(false, false);
        QCOMPARE(model.rowCount(), 5);
        QSignalSpy notices(&app, &App::notification);
        choose(true, true);
        QTRY_VERIFY(!notices.isEmpty());
        QCOMPARE(model.rowCount(), 5);
        QVERIFY(QFile::resize(oldest.url.toLocalFile(), 1024 * 1024));
        QFile file(oldest.url.toLocalFile());
        QVERIFY(file.open(QFile::ReadWrite));
        QVERIFY(
            file.setFileTime(QDateTime::currentDateTimeUtc().addDays(-2), QFileDevice::FileModificationTime));
        file.close();
        choose(true, false);
        QTRY_COMPARE(model.rowCount(), 4);
        QVERIFY(!QFileInfo::exists(oldest.url.toLocalFile()));
        QVERIFY(!store.contains("downloads", oldest));
        for (const auto &copy : {latest, playing, song, imported}) {
            QVERIFY(store.contains("downloads", copy));
            QVERIFY(QFileInfo::exists(copy.url.toLocalFile()));
        }

        QTimer::singleShot(0, &parent, [&] { QVERIFY(store.switchProfile(other)); });
        manageDownloads(app, model, &parent);
        QCOMPARE(store.profileId(), other);
        QVERIFY(store.switchProfile(first));
        QCOMPARE(model.rowCount(), 4);
    }

    void optionsAndQueueAreExplicitAndScoped() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Store store(temp.path());
        const auto other = store.addProfile("Other");
        App app(store);
        std::unique_ptr<QWidget> page(createDownloadsPage(app));
        auto *options = page->findChild<QAction *>("downloadOptions");
        auto *batch = page->findChild<QAction *>("downloadQueue");
        auto *model = page->findChild<Downloads *>();
        QVERIFY(options && batch && model);
        QVERIFY(!batch->isEnabled());
        QTimer::singleShot(0, page.get(), [&] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            QVERIFY(dialog);
            const auto close = qScopeGuard([dialog] {
                if (dialog->isVisible())
                    dialog->reject();
            });
            auto *music = dialog->findChild<QComboBox *>("downloadMusicFormat");
            auto *container = dialog->findChild<QComboBox *>("downloadVideoContainer");
            auto *resume = dialog->findChild<QCheckBox *>("resumeDownloads");
            QVERIFY(music && container && resume);
            QCOMPARE(music->currentData().toString(), "original");
            QCOMPARE(container->currentData().toString(), "mkv");
            music->setCurrentIndex(music->findData("opus"));
            container->setCurrentIndex(container->findData("mp4"));
            resume->setChecked(false);
            dialog->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Save)->click();
        });
        options->trigger();
        QCOMPARE(store.setting("downloadMusicFormat").toString(), "opus");
        QCOMPARE(store.setting("downloadVideoContainer").toString(), "mp4");
        QVERIFY(!store.setting("resumeDownloads", true).toBool());
        MediaItem item;
        item.id = "abcdefghijk";
        app.enqueue(item);
        QVERIFY(batch->isEnabled());
        for (bool accept : {false, true}) {
            QTimer::singleShot(0, page.get(), [&] {
                auto *prompt = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
                QVERIFY(prompt);
                prompt->done(accept ? QMessageBox::Yes : QMessageBox::No);
            });
            batch->trigger();
            QCOMPARE(model->rowCount(), accept ? 1 : 0);
        }
        QTimer::singleShot(0, page.get(), [&] { QVERIFY(store.switchProfile(other)); });
        options->trigger();
        QCOMPARE(store.profileId(), other);
        QVERIFY(!store.setting("downloadMusicFormat").isValid());
        QVERIFY(!batch->isEnabled());
    }

    void trayRequiresOptInAndAvailability() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Store store(temp.path());
        App app(store);
        QMainWindow window;
        auto *page = new QWidget;
        window.setCentralWidget(page);
        installBackgroundWindow(app, *page);
        window.show();
        QCoreApplication::processEvents();
        QVERIFY(window.testAttribute(Qt::WA_QuitOnClose));
        QVERIFY(!window.findChild<QSystemTrayIcon *>());
        store.setSetting("closeToTray", true);
        QCOMPARE(window.testAttribute(Qt::WA_QuitOnClose), !QSystemTrayIcon::isSystemTrayAvailable());
        store.setSetting("closeToTray", false);
        QVERIFY(window.testAttribute(Qt::WA_QuitOnClose));
    }
};

QTEST_MAIN(DownloadStorageTest)
#include "download_storage_test.moc"
