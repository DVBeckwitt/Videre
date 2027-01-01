#include "extras/support/package.h"

#include <archive.h>
#include <archive_entry.h>
#include <QCryptographicHash>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QTemporaryDir>
#include <QTest>
#include <memory>

using namespace videre::support;

namespace {

const QString archAsset = "videre-linux-arch-x64.tar.gz";
const QString ubuntuAsset = "videre-linux-x64.tar.gz";
const QByteArray archPath = "Videre-Linux-Arch-x64/bin/videre";
const QByteArray ubuntuPath = "Videre-Linux-x64/bin/videre";

enum class Kind { File, Symlink, Hardlink };

struct Entry {
    QByteArray path;
    QByteArray data;
    Kind kind = Kind::File;
    qint64 padding = 0;
};

QByteArray bundle(const QList<Entry> &entries, bool gzip = true) {
    std::unique_ptr<archive, decltype(&archive_write_free)> writer(archive_write_new(), archive_write_free);
    auto check = [&](bool success) {
        if (!success)
            qFatal("Cannot create test package: %s", archive_error_string(writer.get()));
    };
    QByteArray bytes(1024 * 1024, Qt::Uninitialized);
    size_t length = 0;
    check(archive_write_set_format_ustar(writer.get()) == ARCHIVE_OK);
    check(archive_write_set_bytes_in_last_block(writer.get(), 1) == ARCHIVE_OK);
    if (gzip)
        check(archive_write_add_filter_gzip(writer.get()) == ARCHIVE_OK);
    check(archive_write_open_memory(writer.get(), bytes.data(), bytes.size(), &length) == ARCHIVE_OK);
    for (const auto &item : entries) {
        std::unique_ptr<archive_entry, decltype(&archive_entry_free)> entry(archive_entry_new(),
                                                                          archive_entry_free);
        archive_entry_set_pathname(entry.get(), item.path.constData());
        archive_entry_set_filetype(entry.get(), item.kind == Kind::Symlink ? AE_IFLNK : AE_IFREG);
        archive_entry_set_perm(entry.get(), 0755);
        if (item.kind == Kind::Symlink)
            archive_entry_set_symlink(entry.get(), item.data.constData());
        else if (item.kind == Kind::Hardlink)
            archive_entry_set_hardlink(entry.get(), item.data.constData());
        else
            archive_entry_set_size(entry.get(), item.data.size() + item.padding);
        check(archive_write_header(writer.get(), entry.get()) == ARCHIVE_OK);
        if (item.kind == Kind::File)
            check(archive_write_data(writer.get(), item.data.constData(), item.data.size()) == item.data.size());
        check(archive_write_finish_entry(writer.get()) == ARCHIVE_OK);
    }
    check(archive_write_close(writer.get()) == ARCHIVE_OK);
    bytes.truncate(length);
    return bytes;
}

QByteArray digest(const QByteArray &bytes) {
    return QCryptographicHash::hash(bytes, QCryptographicHash::Sha256);
}

}

class PackageTest : public QObject {
    Q_OBJECT
private slots:
    void stagesOnlyMatchingExecutable() {
        for (const auto &asset : {archAsset, ubuntuAsset}) {
            QTemporaryDir folder;
            QVERIFY(folder.isValid());
            const auto destination = folder.filePath("installer");
            const auto expected = asset == archAsset ? archPath : ubuntuPath;
            const auto bytes = bundle({{"Install Videre", "bin/videre", Kind::Symlink},
                                       {"share/LICENSE", "License"},
                                       {expected, "installer payload"},
                                       {folder.filePath("other").toUtf8(), "ignored"}});
            QVERIFY(stageInstaller(bytes, digest(bytes), asset, destination));
            QCOMPARE(QDir(folder.path()).entryList(QDir::AllEntries | QDir::NoDotAndDotDot),
                     QStringList{"installer"});
            QFile installer(destination);
            QVERIFY(installer.open(QIODevice::ReadOnly));
            QCOMPARE(installer.readAll(), "installer payload");
            const auto mode = installer.permissions();
            QVERIFY(mode.testFlags(QFile::ReadOwner | QFile::ExeOwner));
            QVERIFY(!(mode & (QFile::ReadGroup | QFile::WriteGroup | QFile::ExeGroup |
                              QFile::ReadOther | QFile::WriteOther | QFile::ExeOther)));
        }
    }

    void requiresExactDigestAssetAndFormat() {
        QTemporaryDir folder;
        QVERIFY(folder.isValid());
        const auto destination = folder.filePath("installer");
        const auto bytes = bundle({{archPath, "payload"}});
        QVERIFY(!stageInstaller(bytes, digest("wrong"), archAsset, destination));
        QVERIFY(!stageInstaller(bytes, {}, archAsset, destination));
        QVERIFY(!stageInstaller(bytes, digest(bytes), ubuntuAsset, destination));
        QVERIFY(!stageInstaller(bytes, digest(bytes), "videre-linux-arch-arm64.tar.gz", destination));
        const auto plain = bundle({{archPath, "payload"}}, false);
        QVERIFY(!stageInstaller(plain, digest(plain), archAsset, destination));
        const auto truncated = bytes.left(bytes.size() / 2);
        QVERIFY(!stageInstaller(truncated, digest(truncated), archAsset, destination));
        QVERIFY(!QFile::exists(destination));
    }

    void requiresOneRegularInstaller() {
        QTemporaryDir folder;
        QVERIFY(folder.isValid());
        const auto destination = folder.filePath("installer");
        for (const auto &bytes : {bundle({{archPath, ""}}),
                                  bundle({{archPath, "first"}, {archPath, "second"}}),
                                  bundle({{archPath, "target", Kind::Symlink}}),
                                  bundle({{archPath, "target", Kind::Hardlink}}),
                                  bundle({{"../" + archPath, "payload"}})}) {
            QVERIFY(!stageInstaller(bytes, digest(bytes), archAsset, destination));
            QVERIFY(!QFile::exists(destination));
        }
    }

    void limitsWholeArchive() {
        QTemporaryDir folder;
        QVERIFY(folder.isValid());
        const auto destination = folder.filePath("installer");
        QList<Entry> entries{{archPath, "payload"}};
        for (int index = 0; index < 256; ++index)
            entries.append({QByteArray::number(index), "other"});
        const auto crowded = bundle(entries);
        QVERIFY(!stageInstaller(crowded, digest(crowded), archAsset, destination));
        const auto large = bundle({{archPath, "payload"}, {"extra", "", Kind::File, 128 * 1024 * 1024}});
        QVERIFY(!stageInstaller(large, digest(large), archAsset, destination));
        QVERIFY(!QFile::exists(destination));
    }

    void neverReplacesExistingFiles() {
        QTemporaryDir folder;
        QVERIFY(folder.isValid());
        QFile original(folder.filePath("original"));
        QVERIFY(original.open(QIODevice::WriteOnly));
        QCOMPARE(original.write("untouched"), 9);
        original.close();
        const auto link = folder.filePath("link");
        QVERIFY(original.link(link));
        const auto bytes = bundle({{archPath, "payload"}});
        QVERIFY(!stageInstaller(bytes, digest(bytes), archAsset, original.fileName()));
        QVERIFY(!stageInstaller(bytes, digest(bytes), archAsset, link));
        QVERIFY(QFileInfo(link).isSymLink());
        QVERIFY(original.open(QIODevice::ReadOnly));
        QCOMPARE(original.readAll(), "untouched");
    }
};

QTEST_GUILESS_MAIN(PackageTest)
#include "package_test.moc"
