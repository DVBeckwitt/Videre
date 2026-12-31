#include "RecoveryDialog.h"
#include "core/app.h"
#include "recovery.h"

#include <QDialog>
#include <QLabel>
#include <QLineEdit>
#include <QLocale>
#include <QPointer>
#include <QPushButton>
#include <QSignalBlocker>
#include <QTableWidget>
#include <QTemporaryDir>
#include <QTest>

namespace videre::library {
namespace {

QString savePlaylist(Store &store, const QString &title, const QStringList &ids) {
    MediaItem playlist;
    playlist.id = "playlist:" + title;
    playlist.kind = Kind::Playlist;
    playlist.title = title;
    Items songs;
    for (const auto &id : ids) {
        MediaItem song;
        song.kind = Kind::Song;
        song.title = song.id = id;
        songs.append(song);
    }
    store.save("playlists", playlist);
    store.replace(playlist.id, songs);
    return playlist.id;
}

}

class RecoveryDialogTest final : public QObject {
    Q_OBJECT
    QPointer<QDialog> dialog;
    QTableWidget *table;
    QLineEdit *name;
    QPushButton *restore;
    QLabel *empty;
    QLabel *error;

    bool open(App &app, QWidget &parent) {
        showDeletedPlaylists(app, &parent);
        dialog = parent.findChild<QDialog *>("deletedPlaylistsDialog");
        if (!dialog || !dialog->isVisible() || dialog->isModal()) return false;
        table = dialog->findChild<QTableWidget *>("deletedPlaylists");
        name = dialog->findChild<QLineEdit *>("restorePlaylistName");
        restore = dialog->findChild<QPushButton *>("restorePlaylist");
        empty = dialog->findChild<QLabel *>("playlistRecoveryEmpty");
        error = dialog->findChild<QLabel *>("playlistRecoveryError");
        return table && name && restore && empty && error;
    }

private slots:
    void singleWindowTracksChangesAndKeepsDraft() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        QWidget parent;
        QVERIFY(open(app, parent));
        QVERIFY(empty->isVisible());
        QVERIFY(!restore->isEnabled());
        showDeletedPlaylists(app, &parent);
        QCOMPARE(parent.findChildren<QDialog *>("deletedPlaylistsDialog").size(), 1);
        const auto now = QDateTime::currentDateTimeUtc();
        const QString title = "<b>Jazz & Folk</b>";
        const auto recent = savePlaylist(store, title, {"A", "B", "A"});
        QVERIFY(deletePlaylist(store, recent, nullptr, now.addDays(-1)));
        QVERIFY(table->isVisible());
        QVERIFY(!empty->isVisible());
        QCOMPARE(name->text(), title);
        QCOMPARE(table->item(0, 0)->text(), title);
        QCOMPARE(table->item(0, 1)->text(), dialog->locale().toString(3));
        const auto deleted = deletedPlaylists(store);
        QCOMPARE(deleted.size(), 1);
        const auto &entry = deleted.first();
        QCOMPARE(table->item(0, 2)->text(),
                 dialog->locale().toString(entry.deletedAt.toLocalTime(), QLocale::ShortFormat));
        QCOMPARE(table->item(0, 3)->text(),
                 dialog->locale().toString(entry.expiresAt.toLocalTime(), QLocale::ShortFormat));

        name->setText("Draft");
        QVERIFY(deletePlaylist(store, savePlaylist(store, "Older", {"C"}), nullptr, now.addDays(-3)));
        QVERIFY(deletePlaylist(store, savePlaylist(store, "Newest", {"D"}), nullptr, now));
        QCOMPARE(table->rowCount(), 3);
        QCOMPARE(table->item(0, 0)->text(), QString("Newest"));
        QCOMPARE(table->item(1, 0)->data(Qt::UserRole).toString(), entry.id);
        QCOMPARE(table->item(2, 0)->text(), QString("Older"));
        QVERIFY(table->item(1, 0)->isSelected());
        QCOMPARE(name->text(), QString("Draft"));
        table->selectRow(2);
        QCOMPARE(name->text(), QString("Older"));
        dialog->reject();
        QCOMPARE(deletedPlaylists(store).size(), 3);
    }

    void conflictAllowsRestoreUnderAnotherName() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        QWidget parent;
        QVERIFY(deletePlaylist(store, savePlaylist(store, "Mix", {"A", "B", "A"})));
        const auto active = savePlaylist(store, "Mix", {"C"});
        QVERIFY(open(app, parent));
        QCOMPARE(name->text(), QString("Mix"));
        restore->click();
        QVERIFY(error->isVisible());
        QCOMPARE(error->textFormat(), Qt::PlainText);
        QVERIFY(!error->text().isEmpty());
        QCOMPARE(store.count("deletedPlaylists"), 1);
        QCOMPARE(store.count(active), 1);
        name->setText("   ");
        QVERIFY(!restore->isEnabled());
        name->setText(" Saved mix ");
        QVERIFY(restore->isEnabled());
        QVERIFY(!error->isVisible());
        restore->click();
        QVERIFY(empty->isVisible());
        QCOMPARE(store.count("deletedPlaylists"), 0);
        QCOMPARE(store.items(active).first().id, QString("C"));
        const auto tracks = store.items("playlist:Saved mix");
        QCOMPARE(tracks.size(), 3);
        QCOMPARE(tracks.at(0).id, QString("A"));
        QCOMPARE(tracks.at(1).id, QString("B"));
        QCOMPARE(tracks.at(2).id, QString("A"));
    }

    void expiredSelectionCannotRestoreAnotherEntry() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        QWidget parent;
        const auto now = QDateTime::currentDateTimeUtc();
        QVERIFY(deletePlaylist(store, savePlaylist(store, "First", {"A"}), nullptr, now.addDays(-2)));
        QVERIFY(deletePlaylist(store, savePlaylist(store, "Second", {"B"}), nullptr, now));
        QVERIFY(open(app, parent));
        QCOMPARE(table->rowCount(), 2);
        table->selectRow(1);
        QCOMPARE(name->text(), QString("First"));
        {
            QSignalBlocker stale(&store);
            QVERIFY(purgePlaylists(store, nullptr, deletedPlaylists(store).last().expiresAt));
        }
        restore->click();
        QVERIFY(error->isVisible());
        QCOMPARE(table->rowCount(), 1);
        QCOMPARE(table->item(0, 0)->text(), QString("Second"));
        QVERIFY(!restore->isEnabled());
        QVERIFY(name->text().isEmpty());
        QCOMPARE(store.count("playlists"), 0);
        QCOMPARE(store.count("deletedPlaylists"), 1);
        table->selectRow(0);
        QVERIFY(restore->isEnabled());
        QCOMPARE(name->text(), QString("Second"));
    }

    void profileSwitchClosesWindowAndDiscardsDraft() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        QWidget parent;
        const auto first = store.profileId();
        const auto second = store.addProfile("Other");
        QVERIFY(deletePlaylist(store, savePlaylist(store, "Mine", {"A"})));
        QVERIFY(open(app, parent));
        name->setText("New name");
        QVERIFY(store.switchProfile(second));
        QVERIFY(!dialog || !dialog->isVisible());
        QTRY_VERIFY(!dialog);
        QVERIFY(open(app, parent));
        QVERIFY(empty->isVisible());
        QVERIFY(name->text().isEmpty());
        QCOMPARE(store.count("playlists"), 0);
        QVERIFY(store.switchProfile(first));
        QTRY_VERIFY(!dialog);
        QVERIFY(open(app, parent));
        QCOMPARE(name->text(), QString("Mine"));
    }
};

}

QTEST_MAIN(videre::library::RecoveryDialogTest)
#include "RecoveryDialogTest.moc"
