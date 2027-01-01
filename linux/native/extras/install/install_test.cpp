#include "install.h"
#include "installation.h"

#include <QApplication>
#include <QCryptographicHash>
#include <QDialog>
#include <QDirIterator>
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLabel>
#include <QLockFile>
#include <QMessageBox>
#include <QProcess>
#include <QPushButton>
#include <QSaveFile>
#include <QScopeGuard>
#include <QScreen>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>

using namespace videre;
using namespace videre::installation;

namespace {

QString testHome(const QString &root) {
    const auto fixture = qEnvironmentVariable("VIDERE_INSTALL_TEST_HOME");
    if (fixture == "percent")
        return root + "/Home 100%";
    if (fixture == "assignment")
        return root + "/Home=100%";
    return root + "/Home with spaces";
}

QByteArray read(const QString &path) {
    QFile file(path);
    return file.open(QIODevice::ReadOnly) ? file.readAll() : QByteArray{};
}

bool write(const QString &path, const QByteArray &bytes) {
    if (!QDir().mkpath(QFileInfo(path).absolutePath()))
        return false;
    QSaveFile file(path);
    return file.open(QIODevice::WriteOnly) && file.write(bytes) == bytes.size() && file.commit();
}

QByteArray hash(const QString &path) {
    return QCryptographicHash::hash(read(path), QCryptographicHash::Sha256).toHex();
}

int process(const QString &name, const QStringList &args) {
    QProcess child;
    child.start(name, args);
    if (!child.waitForStarted() || !child.waitForFinished() || child.exitStatus() != QProcess::NormalExit)
        return -1;
    if (child.exitCode())
        qWarning().noquote() << child.readAllStandardError();
    return child.exitCode();
}

}

class InstallTest : public QObject {
    Q_OBJECT
public:
    explicit InstallTest(const QString &root)
        : root(root), home(testHome(root)), data(root + "/Application data") {}

private:
    QString root, home, data;
    const QString bin = home + "/.local/bin/videre";
    const QString desktop = data + "/applications/com.github.dvbeckwitt.videre.desktop";
    const QString icon = data + "/icons/hicolor/512x512/apps/com.github.dvbeckwitt.videre.png";
    const QString license = data + "/licenses/videre/";
    const QString receipt = data + "/com.github.dvbeckwitt.videre/installation.json";

    QString result;

    void confirm(bool remove, bool yes) {
        const bool installed = inspect().installed;
        QVERIFY(!remove || installed);
        bool visited = false;
        QTimer::singleShot(0, this, [&] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            QVERIFY(dialog);
            const auto close = qScopeGuard([&] { dialog->reject(); });
            QCOMPARE(dialog->objectName(), "videreInstaller");
            const auto area = dialog->screen()->availableGeometry().size();
            QCOMPARE(dialog->size(), dialog->size().boundedTo(area));
            auto *button = dialog->findChild<QPushButton *>(remove ? "uninstallVidere" : "installVidere");
            QVERIFY(button && button->isEnabled() && button->isVisible());
            button->click();
            auto *box = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
            QVERIFY(box);
            QCOMPARE(box->size(), box->size().boundedTo(area));
            QCOMPARE(box->defaultButton(), box->button(QMessageBox::Cancel));
            QCOMPARE(QFileInfo::exists(bin), installed);
            auto *accept = box->findChild<QPushButton *>("confirmInstaller");
            QVERIFY(accept);
            if (yes)
                accept->click();
            else
                box->reject();
            auto *message = dialog->findChild<QLabel *>("installResult");
            QVERIFY(message);
            result = message->text();
            QCOMPARE(dialog->size(), dialog->size().boundedTo(area));
            visited = true;
        });
        QCOMPARE(showInstaller(), 0);
        QVERIFY(visited);
    }

private slots:
    void init() {
        QCOMPARE(QDir::homePath(), home);
        QCOMPARE(QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation), data);
        QVERIFY(!QFileInfo::exists(receipt));
    }

    void cleanup() {
        for (const auto &path : {data, home}) {
            QVERIFY(path.startsWith(root + "/"));
            if (QFileInfo::exists(path))
                QVERIFY(QDir(path).removeRecursively());
        }
    }

    void confirmationAndDataRetention() {
        const auto library = data + "/com.github.dvbeckwitt.videre/native/videre.sqlite";
        const auto download = home + "/Downloads/saved.flac";
        const auto associations = home + "/.config/mimeapps.list";
        const auto startup = home + "/.config/autostart/com.github.dvbeckwitt.videre.desktop";
        for (const auto &path : {library, download, associations})
            QVERIFY(write(path, "Keep"));
        confirm(false, false);
        QVERIFY(!QFileInfo::exists(bin));
        QVERIFY(!QFileInfo::exists(desktop));
        confirm(false, true);
        QVERIFY(inspect().installed);
        QVERIFY(inspect().error.isEmpty());
        QCOMPARE(hash(bin), hash(QCoreApplication::applicationFilePath()));
        QVERIFY(QFileInfo(bin).isExecutable());
        QVERIFY(!QFileInfo(desktop).isExecutable());
        const auto record = QJsonDocument::fromJson(read(receipt)).object();
        QCOMPARE(record.value("format"), QJsonValue("videre-linux-user-install"));
        QCOMPARE(record.value("version"), QJsonValue(1));
        const auto hashes = record.value("sha256").toObject();
        const QMap<QString, QString> files{
            {"bin", bin},
            {"desktop", desktop},
            {"icon", icon},
            {"license", license + "LICENSE"},
            {"upstream", license + "upstream-ui.txt"},
            {"gpl", license + "GPL-3.0.txt"},
            {"ranking", license + "recommendations/LICENSE"},
            {"apache", license + "recommendations/LICENSE-APACHE-2.0.txt"},
            {"thirdParty", license + "recommendations/THIRD_PARTY_NOTICES.txt"}};
        QCOMPARE(hashes.size(), files.size());
        for (auto it = files.begin(); it != files.end(); ++it) {
            QVERIFY2(!read(it.value()).isEmpty(), qPrintable(it.value()));
            QCOMPARE(hashes.value(it.key()).toString().toLatin1(), hash(it.value()));
        }
        confirm(true, false);
        QVERIFY(inspect().installed);
        confirm(true, true);
        for (const auto &path : files)
            QVERIFY2(!QFileInfo::exists(path), qPrintable(path));
        for (const auto &path : {library, download, associations})
            QCOMPARE(read(path), "Keep");
        QVERIFY(!QFileInfo::exists(startup));
        QVERIFY(!QFileInfo::exists(receipt));
    }

    void openWithRegistration() {
        const auto updater = QStandardPaths::findExecutable("update-desktop-database");
        if (updater.isEmpty())
            QSKIP("desktop-file-utils is not installed");
        const auto folder = QFileInfo(desktop).absolutePath();
        const auto cache = folder + "/mimeinfo.cache";
        const auto defaults = home + "/.config/mimeapps.list";
        const auto other = folder + "/other.desktop";
        const QByteArray associations = "[Default Applications]\naudio/mpeg=other.desktop;\n";
        QVERIFY(write(defaults, associations));
        QVERIFY(write(other, "[Desktop Entry]\nType=Application\nName=Other\nExec=other\nMimeType=audio/mpeg;\n"));
        QCOMPARE(process(updater, {folder}), 0);
        const auto original = read(cache);
        QVERIFY(original.contains("other.desktop"));
        confirm(false, false);
        QCOMPARE(read(cache), original);
        confirm(false, true);
        const auto handlers = [&] {
            for (const auto &line : read(cache).split('\n'))
                if (line.startsWith("audio/mpeg="))
                    return line.mid(line.indexOf('=') + 1).split(';');
            return QList<QByteArray>{};
        };
        QVERIFY(handlers().contains("com.github.dvbeckwitt.videre.desktop"));
        QVERIFY(handlers().contains("other.desktop"));
        QVERIFY(!result.contains("Open With"));
        QVERIFY(write(cache, original));
        confirm(false, true);
        QVERIFY(handlers().contains("com.github.dvbeckwitt.videre.desktop"));
        QVERIFY(QFile::remove(desktop));
        QVERIFY(write(cache, original));
        confirm(false, true);
        QVERIFY(handlers().contains("com.github.dvbeckwitt.videre.desktop"));
        confirm(true, true);
        QCOMPARE(read(cache), original);
        QCOMPARE(read(defaults), associations);
    }

    void unavailableMenuUpdater_data() {
        QTest::addColumn<bool>("failed");
        QTest::newRow("missing") << false;
        QTest::newRow("nonzero exit") << true;
    }

    void unavailableMenuUpdater() {
        QFETCH(bool, failed);
        const auto path = qgetenv("PATH");
        const auto restore = qScopeGuard([&] { qputenv("PATH", path); });
        QVERIFY(QDir().mkpath(home));
        if (failed)
            QVERIFY(QFile::link("/bin/false", home + "/update-desktop-database"));
        qputenv("PATH", QFile::encodeName(home));
        confirm(false, true);
        QVERIFY(inspect().installed);
        QVERIFY(result.startsWith("Videre is installed.") && result.contains("Open With"));
        confirm(true, true);
        QVERIFY(!inspect().installed);
        QVERIFY(result.startsWith("Videre was removed.") && result.contains("Open With"));
    }

    void launchFromMenu() {
        if (home.contains('%') && home.contains('=')) {
            QVERIFY(!apply(false).isEmpty());
            QVERIFY(!QFileInfo::exists(bin));
            QVERIFY(!QFileInfo::exists(desktop));
            QVERIFY(!QFileInfo::exists(receipt));
            return;
        }
        QCOMPARE(apply(false), QString());
        const auto menu = read(desktop);
        QVERIFY(menu.contains("Terminal=false\n"));
        const auto prefix = home.contains('%')
                                ? "Exec=/usr/bin/env -- \"" + bin.toUtf8().replace("%", "%%") + "\" "
                                : "Exec=\"" + bin.toUtf8() + "\" ";
        QCOMPARE(menu.count("Exec="), 5);
        for (const auto &arg :
             {"%u", "--music-home", "--music-search", "--music-library", "--shuffle-local-music"})
            QVERIFY(menu.contains(prefix + arg + "\n"));
        if (!QStandardPaths::findExecutable("desktop-file-validate").isEmpty())
            QCOMPARE(process("desktop-file-validate", {desktop}), 0);
        const auto opened = home + "/launch.txt";
        if (!QStandardPaths::findExecutable("gio").isEmpty()) {
            QCOMPARE(process("gio", {"launch", desktop}), 0);
            QTRY_COMPARE(read(opened), bin.toUtf8());
        }
        QCOMPARE(process(bin, {"--music-home"}), 0);
        QCOMPARE(read(opened), bin.toUtf8() + "\n--music-home");
    }

    void homeWithPercent() {
        const auto reset = qScopeGuard([] { qunsetenv("VIDERE_INSTALL_TEST_HOME"); });
        for (const auto &fixture : {"percent", "assignment"}) {
            qputenv("VIDERE_INSTALL_TEST_HOME", fixture);
            QCOMPARE(process(QCoreApplication::applicationFilePath(), {"launchFromMenu"}), 0);
        }
    }

    void repairOwnerExecutePermission() {
        QCOMPARE(apply(false), QString());
        const auto before = hash(bin);
        const auto permissions = QFile::permissions(bin) & ~(QFileDevice::ExeOwner | QFileDevice::ExeUser);
        QVERIFY(QFile::setPermissions(bin, permissions));
        QVERIFY(!QFileInfo(bin).isExecutable());
        const auto state = inspect();
        QVERIFY(state.installed);
        QVERIFY(state.error.isEmpty());
        QVERIFY(state.incomplete);
        QCOMPARE(apply(false), QString());
        QVERIFY(!inspect().incomplete);
        QCOMPARE(hash(bin), before);
        QVERIFY(QFileInfo(bin).permission(QFileDevice::ExeOwner));
        QCOMPARE(process(bin, {"--music-home"}), 0);
    }

    void repairUpdateAndRunningRemoval() {
        QCOMPARE(apply(false), QString());
        QVERIFY(QFile::remove(icon));
        QVERIFY(inspect().incomplete);
        QCOMPARE(apply(false), QString());
        QVERIFY(!inspect().incomplete);
        QVERIFY(!read(icon).isEmpty());
        QCOMPARE(process(bin, {"--uninstall-and-install"}), 0);
        QVERIFY(inspect().installed);
        QCOMPARE(hash(bin), hash(QCoreApplication::applicationFilePath()));
        QCOMPARE(apply(true), QString());
        QDirIterator files(root, QDir::Files | QDir::Hidden, QDirIterator::Subdirectories);
        QStringList remaining;
        while (files.hasNext())
            remaining.append(QDir(root).relativeFilePath(files.next()));
        QVERIFY2(remaining.isEmpty(), qPrintable(remaining.join('\n')));
    }

    void unrelatedFiles() {
        for (const auto &path : {bin, desktop, icon, receipt, license + "LICENSE"}) {
            QVERIFY(write(path, "Unrelated"));
            QVERIFY(!inspect().error.isEmpty());
            QVERIFY(!apply(false).isEmpty());
            QVERIFY(!apply(true).isEmpty());
            QCOMPARE(read(path), "Unrelated");
            QVERIFY(QFile::remove(path));
        }
        const auto destination = home + "/example";
        QVERIFY(write(destination, "keep"));
        QVERIFY(QFile::link(destination, bin));
        QVERIFY(!apply(false).isEmpty());
        QVERIFY(QFileInfo(bin).isSymLink());
        QCOMPARE(read(destination), "keep");
        QVERIFY(QFile::remove(bin));
        QCOMPARE(apply(false), QString());
        QVERIFY(write(desktop, "Modified by user"));
        QVERIFY(!apply(false).isEmpty());
        QVERIFY(!apply(true).isEmpty());
        QCOMPARE(read(desktop), "Modified by user");
        QVERIFY(QFileInfo(bin).isExecutable());
    }

    void anotherInstallerIsBusy() {
        QCOMPARE(apply(false), QString());
        QLockFile lock(receipt + ".lock");
        QVERIFY(lock.tryLock(0));
        const auto before = read(receipt);
        QVERIFY(!apply(true).isEmpty());
        QVERIFY(!apply(false).isEmpty());
        QCOMPARE(read(receipt), before);
        lock.unlock();
        QCOMPARE(apply(true), QString());
    }

    void stagingFailureRetainsOriginals() {
        QVERIFY(write(data + "/licenses/videre/recommendations", "other"));
        QVERIFY(!apply(false).isEmpty());
        QVERIFY(!QFileInfo::exists(bin));
        QVERIFY(!QFileInfo::exists(icon));
        QVERIFY(!QFileInfo::exists(desktop));
        QVERIFY(!QFileInfo::exists(receipt));
        QCOMPARE(read(data + "/licenses/videre/recommendations"), "other");
    }
};

int main(int argc, char **argv) {
    if (QFileInfo(QString::fromLocal8Bit(argv[0])).fileName() == "videre") {
        QCoreApplication app(argc, argv);
        if (!qEnvironmentVariableIsSet("VIDERE_INSTALL_TEST_ROOT") ||
            QDir::homePath() != testHome(qEnvironmentVariable("VIDERE_INSTALL_TEST_ROOT")))
            return 1;
        if (app.arguments().contains("--uninstall-and-install")) {
            if (!apply(true).isEmpty())
                return 2;
            return apply(false).isEmpty() ? 0 : 3;
        }
        return write(QDir::homePath() + "/launch.txt", app.arguments().join('\n').toUtf8()) ? 0 : 1;
    }
    QTemporaryDir root;
    QTemporaryDir cache;
    if (!root.isValid() || !cache.isValid())
        return 1;
    const auto path = root.path().toLocal8Bit();
    const auto home = testHome(root.path()).toLocal8Bit();
    qputenv("VIDERE_INSTALL_TEST_ROOT", path);
    qputenv("HOME", home);
    qputenv("XDG_DATA_HOME", path + "/Application data");
    qputenv("XDG_CONFIG_HOME", home + "/.config");
    qputenv("XDG_CACHE_HOME", cache.path().toLocal8Bit());
    QApplication app(argc, argv);
    app.setApplicationVersion("1.2.3");
    InstallTest test(root.path());
    return QTest::qExec(&test, argc, argv);
}
#include "install_test.moc"
