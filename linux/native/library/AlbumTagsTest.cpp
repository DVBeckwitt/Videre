#include "AlbumTags.h"

#include <QApplication>
#include <QCheckBox>
#include <QDialog>
#include <QFile>
#include <QFileDialog>
#include <QLineEdit>
#include <QPushButton>
#include <QScopeGuard>
#include <QSpinBox>
#include <QTableView>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>

using namespace videre::library;

class AlbumTagsTest final : public QObject {
    Q_OBJECT
public:
    static void initMain() {
        QCoreApplication::setAttribute(Qt::AA_DontUseNativeDialogs);
    }

private:
    QTemporaryDir directory;
    Tracks songs;

    template<class Action>
    std::optional<AlbumChanges> edit(Action action) {
        QObject context;
        QTimer::singleShot(0, &context, [action] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            QVERIFY(dialog);
            const auto close = qScopeGuard([dialog] {
                if (dialog->isVisible()) dialog->reject();
            });
            auto *table = dialog->findChild<QTableView *>("albumRows");
            auto *review = dialog->findChild<QPushButton *>("albumReview");
            auto *apply = dialog->findChild<QPushButton *>("albumApply");
            QVERIFY(table && review && apply);
            QVERIFY(!apply->isEnabled());
            action(*dialog, table->model(), review, apply);
        });
        return editAlbumDialog(nullptr, songs);
    }

    void chooseCover(QDialog &dialog, const QString &path) {
        auto *choose = dialog.findChild<QPushButton *>("albumChooseCover");
        QVERIFY(choose);
        QTimer::singleShot(0, &dialog, [&dialog, path] {
            auto *picker = dialog.findChild<QFileDialog *>();
            QVERIFY(picker);
            const auto close = qScopeGuard([picker] {
                if (picker->isVisible()) picker->reject();
            });
            picker->setFocus();
            picker->selectFile(path);
            static_cast<QDialog *>(picker)->accept();
        });
        choose->click();
        QTRY_VERIFY(choose->isEnabled());
    }

private slots:
    void initTestCase() {
        QVERIFY(directory.isValid());
        for (int i = 1; i <= 3; ++i) {
            Track song;
            song.path = directory.filePath(QString("%1.MP3").arg(i));
            song.title = QString("Song %1").arg(i);
            song.artist = i == 1 ? "One" : "Two";
            song.album = "Old";
            song.albumArtist = "Group";
            song.genre = i == 2 ? "Folk" : "Rock";
            song.date = "1999";
            song.artistSort = "Sort";
            song.trackNumber = i;
            song.embeddedArt = i == 1;
            songs.append(song);
            QFile file(song.path);
            QVERIFY(file.open(QIODevice::WriteOnly));
            QCOMPARE(file.write("fixture"), 7);
        }
    }

    void unchangedAndCancelled() {
        const auto result = edit([](QDialog &dialog, auto *model, auto *review, auto *apply) {
            QCOMPARE(model->rowCount(), 3);
            QVERIFY(dialog.findChild<QLineEdit *>("albumArtist")->text().isEmpty());
            QCOMPARE(dialog.findChild<QLineEdit *>("albumTitle")->text(), "Old");
            review->click();
            QVERIFY(!apply->isEnabled());
            auto *title = dialog.findChild<QLineEdit *>("albumTitle");
            title->setText(QString(1025, 'A'));
            QVERIFY(!review->isEnabled());
            title->setText("New");
            review->click();
            QVERIFY(apply->isEnabled());
            QCOMPARE(model->rowCount(), 3);
            QCOMPARE(model->index(0, 2).data().toString(), "Old");
            QCOMPARE(model->index(0, 3).data().toString(), "New");
            QVERIFY(!model->setData(model->index(0, 2), 7));
            dialog.reject();
        });
        QVERIFY(!result);
    }

    void includeChangedRowsOnly() {
        const auto result = edit([](QDialog &dialog, auto *model, auto *review, auto *apply) {
            dialog.findChild<QLineEdit *>("albumArtist")->setText("Two");
            dialog.findChild<QLineEdit *>("albumDate")->setText("2024");
            dialog.findChild<QCheckBox *>("albumDateApply")->setChecked(false);
            QVERIFY(model->setData(model->index(2, 0), Qt::Unchecked, Qt::CheckStateRole));
            QVERIFY(!model->setData(model->index(2, 2), 7));
            QVERIFY(!model->setData(model->index(0, 2), -1));
            QVERIFY(!model->setData(model->index(0, 3), 65536));
            QVERIFY(model->setData(model->index(0, 2), 9));
            QVERIFY(model->setData(model->index(0, 3), 2));
            review->click();
            QCOMPARE(model->rowCount(), 3);
            dialog.findChild<QPushButton *>("albumBack")->click();
            QVERIFY(!apply->isEnabled());
            QCOMPARE(model->index(0, 2).data(Qt::EditRole).toInt(), 9);
            QCOMPARE(model->index(2, 0).data(Qt::CheckStateRole).toInt(), int(Qt::Unchecked));
            review->click();
            apply->click();
        });
        QVERIFY(result);
        QCOMPARE(result->size(), 1);
        QCOMPARE(result->first().original, songs.first());
        auto expected = songs.first();
        expected.artist = "Two";
        expected.trackNumber = 9;
        expected.discNumber = 2;
        QCOMPARE(result->first().edit.track, expected);
        QVERIFY(!result->first().edit.artwork);
    }

    void clearMixedGenreAndRemoveOnlyPresentArtwork() {
        const auto result = edit([](QDialog &dialog, auto *model, auto *review, auto *apply) {
            dialog.findChild<QCheckBox *>("albumGenreApply")->setChecked(true);
            dialog.findChild<QPushButton *>("albumRemoveCover")->click();
            review->click();
            QCOMPARE(model->rowCount(), 4);
            apply->click();
        });
        QVERIFY(result);
        QCOMPARE(result->size(), 3);
        for (const auto &change : *result) {
            QVERIFY(change.edit.track.genre.isEmpty());
            QCOMPARE(change.edit.artwork.has_value(), change.original.embeddedArt);
            if (change.edit.artwork) QVERIFY(change.edit.artwork->isEmpty());
        }
    }

    void totalsRequireTheirNumbersAndSupportRemoval() {
        const auto original = songs;
        songs[0].trackTotal = 9;
        songs[0].discNumber = 2;
        songs[0].discTotal = 3;
        const auto result = edit([](QDialog &, auto *model, auto *review, auto *apply) {
            QCOMPARE(model->columnCount(), 6);
            QCOMPARE(model->index(0, 4).data(Qt::EditRole).toInt(), 9);
            QCOMPARE(model->index(0, 5).data(Qt::EditRole).toInt(), 3);
            QVERIFY(!model->setData(model->index(0, 4), maxPosition + 1));
            QVERIFY(!model->setData(model->index(0, 5), -1));
            QVERIFY(model->setData(model->index(0, 2), 10));
            QVERIFY(!review->isEnabled());
            QVERIFY(model->setData(model->index(0, 4), maxPosition));
            QVERIFY(review->isEnabled());
            QVERIFY(model->setData(model->index(0, 3), 0));
            QVERIFY(!review->isEnabled());
            QVERIFY(model->setData(model->index(0, 5), 0));
            QVERIFY(review->isEnabled());
            QVERIFY(model->setData(model->index(1, 5), 2));
            QVERIFY(!review->isEnabled());
            QVERIFY(model->setData(model->index(1, 3), 3));
            QVERIFY(!review->isEnabled());
            QVERIFY(model->setData(model->index(1, 3), 2));
            QVERIFY(review->isEnabled());
            review->click();
            QCOMPARE(model->columnCount(), 4);
            QCOMPARE(model->rowCount(), 6);
            QCOMPARE(model->index(2, 1).data().toString(), "Track total");
            QCOMPARE(model->index(2, 2).data().toString(), "9");
            QCOMPARE(model->index(2, 3).data().toString(), QString::number(maxPosition));
            QCOMPARE(model->index(3, 1).data().toString(), "Disc total");
            QCOMPARE(model->index(3, 2).data().toString(), "3");
            QCOMPARE(model->index(3, 3).data().toString(), "Remove");
            apply->click();
        });
        songs = original;
        QVERIFY(result);
        QCOMPARE(result->size(), 2);
        QCOMPARE(result->at(0).edit.track.trackNumber, 10);
        QCOMPARE(result->at(0).edit.track.trackTotal, maxPosition);
        QCOMPARE(result->at(0).edit.track.discNumber, 0);
        QCOMPARE(result->at(0).edit.track.discTotal, 0);
        QCOMPARE(result->at(1).edit.track.discNumber, 2);
        QCOMPARE(result->at(1).edit.track.discTotal, 2);
    }

    void excludedAndUnchangedPairsDoNotBlockReview() {
        const auto original = songs;
        songs[0].discTotal = 4;
        const auto result = edit([](QDialog &dialog, auto *model, auto *review, auto *apply) {
            QVERIFY(model->setData(model->index(0, 4), 2));
            QVERIFY(review->isEnabled());
            QVERIFY(model->setData(model->index(1, 4), 1));
            QVERIFY(model->setData(model->index(2, 5), 4));
            QVERIFY(!review->isEnabled());
            QVERIFY(model->setData(model->index(1, 0), Qt::Unchecked, Qt::CheckStateRole));
            QVERIFY(!review->isEnabled());
            QVERIFY(model->setData(model->index(2, 0), Qt::Unchecked, Qt::CheckStateRole));
            QVERIFY(review->isEnabled());
            review->click();
            QCOMPARE(model->rowCount(), 1);
            dialog.findChild<QPushButton *>("albumBack")->click();
            QCOMPARE(model->columnCount(), 6);
            QVERIFY(model->setData(model->index(1, 0), Qt::Checked, Qt::CheckStateRole));
            QVERIFY(!review->isEnabled());
            QVERIFY(model->setData(model->index(1, 4), 0));
            QVERIFY(review->isEnabled());
            review->click();
            apply->click();
        });
        songs = original;
        QVERIFY(result);
        QCOMPARE(result->size(), 1);
        QCOMPARE(result->first().edit.track.trackTotal, 2);
        QCOMPARE(result->first().edit.track.discTotal, 4);
    }

    void invalidArtworkCannotEnableInvalidDate() {
        const auto path = directory.filePath("invalid.png");
        QFile invalid(path);
        QVERIFY(invalid.open(QIODevice::WriteOnly));
        QCOMPARE(invalid.write("invalid"), 7);
        invalid.close();
        const auto result = edit([&](QDialog &dialog, auto *, auto *review, auto *apply) {
            auto *date = dialog.findChild<QLineEdit *>("albumDate");
            date->setText("2023-02-29");
            QVERIFY(!review->isEnabled());
            chooseCover(dialog, path);
            QVERIFY(!review->isEnabled());
            date->setText("2024-02-29");
            QVERIFY(review->isEnabled());
            review->click();
            apply->click();
        });
        QVERIFY(result);
        QCOMPARE(result->size(), 3);
        for (const auto &change : *result) {
            QCOMPARE(change.edit.track.date, "2024-02-29");
            QVERIFY(!change.edit.artwork);
        }
    }

    void combineSharedCoverAndAlbum() {
        const auto path = directory.filePath("cover.png");
        QImage image(8, 8, QImage::Format_RGB32);
        image.fill(Qt::darkMagenta);
        QVERIFY(image.save(path));
        QFile cover(path);
        QVERIFY(cover.open(QIODevice::ReadOnly));
        const auto bytes = cover.readAll();
        const auto result = edit([&](QDialog &dialog, auto *model, auto *review, auto *apply) {
            chooseCover(dialog, path);
            dialog.findChild<QLineEdit *>("albumTitle")->setText("Today");
            QVERIFY(model->setData(model->index(1, 0), Qt::Unchecked, Qt::CheckStateRole));
            review->click();
            QCOMPARE(model->rowCount(), 4);
            apply->click();
        });
        QVERIFY(result);
        QCOMPARE(result->size(), 2);
        for (const auto &change : *result) {
            QVERIFY(change.edit.artwork);
            QCOMPARE(*change.edit.artwork, bytes);
            QCOMPARE(change.edit.track.album, "Today");
            QVERIFY(change.original != songs.at(1));
            QFile file(change.original.path);
            QVERIFY(file.open(QIODevice::ReadOnly));
            QCOMPARE(file.readAll(), QByteArray("fixture"));
        }
    }

    void largeSelectionUsesOnDemandEditors() {
        const auto original = songs;
        for (int i = 3; i < 5000; ++i) {
            Track song;
            song.path = directory.filePath(QString("track-%1.mp3").arg(i));
            songs.append(song);
        }
        const auto result = edit([](QDialog &dialog, auto *model, auto *review, auto *apply) {
            QCOMPARE(model->rowCount(), 5000);
            QVERIFY(dialog.findChildren<QSpinBox *>().isEmpty());
            dialog.findChild<QLineEdit *>("albumTitle")->setText("Collection");
            review->click();
            QCOMPARE(model->rowCount(), 5000);
            QVERIFY(dialog.findChildren<QSpinBox *>().isEmpty());
            apply->click();
        });
        songs = original;
        QVERIFY(result);
        QCOMPARE(result->size(), 5000);
    }
};

QTEST_MAIN(AlbumTagsTest)
#include "AlbumTagsTest.moc"
