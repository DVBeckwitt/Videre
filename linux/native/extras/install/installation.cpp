#include "installation.h"

#include <QCoreApplication>
#include <QCryptographicHash>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLockFile>
#include <QRegularExpression>
#include <QStandardPaths>
#include <QTemporaryFile>
#include <QUuid>

#include <fcntl.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>

namespace videre::installation {
namespace {

const QString marker = QStringLiteral("videre-linux-user-install");
constexpr qint64 manifestLimit = 16 * 1024;
constexpr auto privateFile = QFileDevice::ReadOwner | QFileDevice::WriteOwner;
constexpr auto sharedFile = privateFile | QFileDevice::ReadGroup | QFileDevice::ReadOther;
constexpr auto program = sharedFile | QFileDevice::ExeOwner | QFileDevice::ExeGroup | QFileDevice::ExeOther;

QString tr(const char *text) {
    return QCoreApplication::translate("Installer", text);
}

struct Target {
    QString key;
    QString path;
    QString source;
    QFileDevice::Permissions mode = sharedFile;
    QByteArray previous;
};

struct Plan {
    Status status;
    QList<Target> files;
    Target manifest;
};

QByteArray digest(QFile &file) {
    QCryptographicHash hash(QCryptographicHash::Sha256);
    if (!file.open(QIODevice::ReadOnly) || !hash.addData(&file) || file.error() != QFile::NoError)
        return {};
    return hash.result().toHex();
}

bool regular(const QFileInfo &file) {
    return file.isFile() && !file.isSymLink() && file.ownerId() == geteuid();
}

bool safeLocation(const QString &path) {
    return QDir::isAbsolutePath(path) && !path.contains('\n') && !path.contains('\r') && !path.contains('\t');
}

QString runningImage() {
    const auto path = QCoreApplication::applicationFilePath();
    struct stat active{}, candidate{};
    if (::stat("/proc/self/exe", &active) == 0 &&
        (::stat(QFile::encodeName(path).constData(), &candidate) != 0 || active.st_dev != candidate.st_dev ||
         active.st_ino != candidate.st_ino))
        return QStringLiteral("/proc/self/exe");
    return path;
}

Plan plan() {
    Plan result;
    auto &status = result.status;
    const auto home = QDir::homePath();
    const auto data = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation);
    if (geteuid() == 0 || !safeLocation(home) || !safeLocation(data)) {
        status.error = tr("Run the installer from your regular Linux account with a home folder.");
        return result;
    }
    status.executable = home + "/.local/bin/videre";
    status.launcher = data + "/applications/com.github.dvbeckwitt.videre.desktop";
    const auto licenses = data + "/licenses/videre/";
    const auto ranking = licenses + "recommendations/";
    const auto package = QStringLiteral(":/packages/videre_recommendations/");
    result.files = {
        {"bin", status.executable, runningImage(), program, {}},
        {"icon",
         data + "/icons/hicolor/512x512/apps/com.github.dvbeckwitt.videre.png",
         ":/assets/icon-with-background.png",
         sharedFile,
         {}},
        {"license", licenses + "LICENSE", ":/LICENSE", sharedFile, {}},
        {"upstream", licenses + "upstream-ui.txt", ":/assets/licenses/upstream-ui.txt", sharedFile, {}},
        {"gpl", licenses + "GPL-3.0.txt", ":/assets/licenses/GPL-3.0.txt", sharedFile, {}},
        {"ranking", ranking + "LICENSE", package + "LICENSE", sharedFile, {}},
        {"apache",
         ranking + "LICENSE-APACHE-2.0.txt",
         package + "linux/licenses/LICENSE-APACHE-2.0.txt",
         sharedFile,
         {}},
        {"thirdParty",
         ranking + "THIRD_PARTY_NOTICES.txt",
         package + "THIRD_PARTY_NOTICES.txt",
         sharedFile,
         {}},
        {"desktop", status.launcher, ":/linux/native/com.github.dvbeckwitt.videre.desktop", sharedFile, {}}};
    result.manifest = {
        "manifest", data + "/com.github.dvbeckwitt.videre/installation.json", {}, privateFile, {}};
    const QFileInfo receipt(result.manifest.path);
    status.installed = receipt.exists() || receipt.isSymLink();
    QJsonObject hashes;
    if (status.installed) {
        status.error = tr("Videre could not verify the installation record. No files were changed.\n%1")
                           .arg(receipt.filePath());
        QFile file(receipt.filePath());
        if (!regular(receipt) || receipt.size() > manifestLimit || !file.open(QIODevice::ReadOnly))
            return result;
        const auto bytes = file.read(manifestLimit + 1);
        const auto record = QJsonDocument::fromJson(bytes).object();
        hashes = record.value("sha256").toObject();
        if (bytes.size() > manifestLimit || record.value("format") != marker ||
            record.value("version") != 1 || hashes.size() != result.files.size())
            return result;
        static const QRegularExpression validHash(R"(\A[0-9a-f]{64}\z)");
        for (const auto &target : std::as_const(result.files))
            if (!validHash.match(hashes.value(target.key).toString()).hasMatch())
                return result;
        result.manifest.previous = QCryptographicHash::hash(bytes, QCryptographicHash::Sha256).toHex();
        status.error.clear();
    }
    for (auto &target : result.files) {
        const QFileInfo info(target.path);
        if (!info.exists() && !info.isSymLink()) {
            status.incomplete = status.installed;
            continue;
        }
        QFile existing(target.path);
        if (!status.installed || !regular(info) ||
            (target.previous = digest(existing)) != hashes.value(target.key).toString().toLatin1()) {
            status.error = tr("An existing file was changed or belongs to another installation. Move it "
                              "aside before continuing.\n%1")
                               .arg(target.path);
            return result;
        }
        if (target.mode.testFlag(QFileDevice::ExeOwner) && !info.permission(QFileDevice::ExeOwner))
            status.incomplete = true;
    }
    return result;
}

QByteArray launcher(QFile &file, QString executable) {
    // GIO checks the first word before expanding a desktop entry's %% field code.
    const auto prefix = executable.contains('%') ? "Exec=/usr/bin/env -- \"" : "Exec=\"";
    executable.replace('%', "%%");
    executable.replace('\\', "\\\\");
    for (auto reserved : {'"', '`', '$'})
        executable.replace(QChar(reserved), QString("\\") + QChar(reserved));
    executable.replace('\\', "\\\\");
    const auto command = prefix + executable.toUtf8() + "\"";
    auto lines = file.readAll().split('\n');
    bool hasLaunch = false;
    for (auto &line : lines) {
        if (!line.startsWith("Exec="))
            continue;
        if (!line.startsWith("Exec=videre "))
            return {};
        hasLaunch |= line == "Exec=videre %u";
        line.replace(0, 11, command);
    }
    return hasLaunch && lines.contains("Terminal=false") ? lines.join('\n') : QByteArray{};
}

struct Change {
    const Target *target;
    QString staged;
    bool removal;
};

bool move(const QString &from, const QString &to, bool exchange) {
    return ::renameat2(AT_FDCWD, QFile::encodeName(from).constData(), AT_FDCWD,
                       QFile::encodeName(to).constData(), exchange ? RENAME_EXCHANGE : RENAME_NOREPLACE) == 0;
}

class Transaction {
public:
    ~Transaction() {
        for (const auto &change : std::as_const(changes))
            if (!change.staged.isEmpty())
                QFile::remove(change.staged);
    }

    QByteArray prepare(const Target &target, const QByteArray &contents, const QString &executable) {
        if (!QDir().mkpath(QFileInfo(target.path).absolutePath()))
            return {};
        QTemporaryFile temporary(target.path + ".videre-XXXXXX");
        if (!temporary.open())
            return {};
        QCryptographicHash hash(QCryptographicHash::Sha256);
        auto write = [&](const QByteArray &bytes) {
            if (bytes.isEmpty() || temporary.write(bytes) != bytes.size())
                return false;
            hash.addData(bytes);
            return true;
        };
        if (!contents.isEmpty()) {
            if (!write(contents))
                return {};
        } else {
            QFile source(target.source);
            if (!source.open(QIODevice::ReadOnly) || !source.size())
                return {};
            if (target.key == "desktop") {
                if (!write(launcher(source, executable)))
                    return {};
            } else {
                constexpr auto blockSize = 128 * 1024;
                while (!source.atEnd())
                    if (!write(source.read(blockSize)))
                        return {};
            }
            if (source.error() != QFile::NoError)
                return {};
        }
        if (!temporary.flush() || !temporary.setPermissions(target.mode) || ::fsync(temporary.handle()) != 0)
            return {};
        const auto staged = temporary.fileName();
        temporary.close();
        if (staged.isEmpty() || temporary.error() != QFile::NoError)
            return {};
        changes.append({&target, staged, false});
        temporary.setAutoRemove(false);
        return hash.result().toHex();
    }

    void remove(const Target &target) {
        if (!target.previous.isEmpty())
            changes.append({&target, {}, true});
    }

    QString commit() {
        qsizetype done = 0;
        for (auto &change : changes) {
            const auto &target = *change.target;
            if (change.removal) {
                const auto backup =
                    target.path + ".videre-" + QUuid::createUuid().toString(QUuid::WithoutBraces);
                if (!move(target.path, backup, false))
                    return rollback(done, target.path);
                change.staged = backup;
            } else if (!move(change.staged, target.path, !target.previous.isEmpty())) {
                return rollback(done, target.path);
            }
            ++done;
            if (!target.previous.isEmpty()) {
                QFile original(change.staged);
                if (!regular(QFileInfo(original)) || digest(original) != target.previous)
                    return rollback(done, target.path);
            }
        }
        return {};
    }

private:
    QList<Change> changes;

    QString rollback(qsizetype done, const QString &path) {
        QStringList kept;
        while (done > 0) {
            auto &change = changes[--done];
            const auto &target = *change.target;
            const bool restored = change.removal
                                      ? move(change.staged, target.path, false)
                                      : move(target.path, change.staged, !target.previous.isEmpty());
            if (!restored) {
                kept.append(change.staged);
                change.staged.clear();
            }
        }
        if (!kept.isEmpty())
            return tr("The operation stopped. Some files could not be restored. Check these paths before "
                      "trying again.\n%1")
                .arg(kept.join('\n'));
        return tr("Could not change this file. The installation was left as it was.\n%1").arg(path);
    }
};

}

Status inspect() {
    return plan().status;
}

QString apply(bool remove) {
    const auto current = plan();
    if (!current.status.error.isEmpty())
        return current.status.error;
    if (!remove && current.status.executable.contains('%')) {
        if (current.status.executable.contains('='))
            return tr("The desktop launcher cannot use a home folder containing both % and =.");
        if (!QFileInfo("/usr/bin/env").isExecutable())
            return tr("The desktop launcher needs /usr/bin/env for a home folder containing %.");
    }
    const auto folder = QFileInfo(current.manifest.path).absolutePath();
    if (!QDir().mkpath(folder))
        return tr("Could not create the installation folder.\n%1").arg(folder);
    QLockFile lock(current.manifest.path + ".lock");
    lock.setStaleLockTime(0);
    if (!lock.tryLock(0))
        return tr("Could not lock the installation. Close any other installer and check folder permissions.");
    Transaction transaction;
    if (remove) {
        if (!current.status.installed)
            return tr("There is no user installation to remove.");
        for (const auto &target : current.files)
            transaction.remove(target);
        transaction.remove(current.manifest);
    } else {
        QJsonObject hashes;
        for (const auto &target : current.files) {
            const auto hash = transaction.prepare(target, {}, current.status.executable);
            if (hash.isEmpty())
                return tr("Could not prepare this file. Check permissions and free space.\n%1")
                    .arg(target.path);
            hashes.insert(target.key, QString::fromLatin1(hash));
        }
        const QJsonObject record{{"format", marker}, {"version", 1}, {"sha256", hashes}};
        if (transaction.prepare(current.manifest, QJsonDocument(record).toJson(QJsonDocument::Compact), {})
                .isEmpty())
            return tr("Could not save the installation record. Check permissions and free space.");
    }
    return transaction.commit();
}
}
