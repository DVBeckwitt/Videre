#include "AccountPlaylists.h"
#include "Catalog.h"
#include "network/actions.h"

#include <QComboBox>
#include <QDialog>
#include <QLineEdit>
#include <QListView>
#include <QMenu>
#include <QPushButton>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <utility>

using namespace videre;

namespace {

MediaItem video() {
    MediaItem item;
    item.id = "abcdefghijk";
    item.title = "Song";
    item.instanceId = "fixture";
    item.kind = Kind::Song;
    return item;
}

MediaItem playlist(const QString &id) {
    MediaItem item;
    item.id = id;
    item.title = "Playlist";
    item.instanceId = "fixture";
    item.kind = Kind::Playlist;
    item.extra["authenticated"] = true;
    return item;
}

struct Fixture {
    QTemporaryDir dir;
    Store store{dir.path()};
    App app{store};
    Catalog catalog{app};
    AccountPlaylists playlists{app, &catalog};
    AccountTarget target{"fixture", 1, store.profileId(), QUrl("https://fixture.invalid")};
    QList<AccountAction> submitted;
    AccountActions::Done complete;

    Fixture() {
        store.setInstances({{target.instanceId, "Fixture", target.url, {}}});
        auto &service = AccountActions::forApp(app);
        service.capture = [this](const QString &id) -> std::optional<AccountTarget> {
            if (id != target.instanceId || store.profileId() != target.profileId)
                return std::nullopt;
            return target;
        };
        service.submit = [this](const AccountTarget &account, const AccountAction &action, QObject *context,
                                AccountActions::Done done) {
            QVERIFY(account == target);
            QVERIFY(context);
            submitted.append(action);
            complete = std::move(done);
        };
        catalog.resize(800, 500);
        catalog.show();
    }

    QDialog *dialog() const {
        for (auto *dialog : catalog.findChildren<QDialog *>("accountPlaylistDialog"))
            if (dialog->isVisible())
                return dialog;
        return nullptr;
    }

    QPushButton *confirm() const {
        return dialog() ? dialog()->findChild<QPushButton *>("confirmPlaylistAction") : nullptr;
    }
};

}

class AccountPlaylistsTest final : public QObject {
    Q_OBJECT
private slots:
    void explicitCreationAndDeletion() {
        Fixture f;
        QSignalSpy changed(&f.playlists, &AccountPlaylists::changed);
        QVERIFY(!f.playlists.handle("create-playlist"));
        QVERIFY(f.playlists.handle("account-playlist-create"));
        QVERIFY(f.confirm());
        auto *name = f.dialog()->findChild<QLineEdit *>("accountPlaylistTitle");
        QVERIFY(name);
        name->setText("   ");
        QVERIFY(!f.confirm()->isEnabled());
        name->setText("  New playlist  ");
        QVERIFY(f.submitted.isEmpty());
        f.confirm()->click();
        QCOMPARE(f.submitted.size(), 1);
        QCOMPARE(f.submitted.first().operation, AccountOperation::CreatePlaylist);
        QVERIFY(f.submitted.first().id.isEmpty());
        QCOMPARE(f.submitted.first().value, "New playlist");
        QVERIFY(changed.isEmpty());
        f.complete({});
        QCOMPARE(changed.size(), 1);
        QCOMPARE(changed.takeFirst(), QVariantList({"fixture", ""}));
        QCOMPARE(f.store.count("playlists"), 0);

        const auto list = playlist("IVP-test");
        QVERIFY(f.playlists.handle("account-playlist-delete", list));
        QVERIFY(f.dialog());
        QTest::keyClick(f.dialog(), Qt::Key_Escape);
        QCOMPARE(f.submitted.size(), 1);
        QVERIFY(f.playlists.handle("account-playlist-delete", list));
        QVERIFY(f.confirm());
        f.confirm()->click();
        QCOMPARE(f.submitted.size(), 2);
        QCOMPARE(f.submitted.last().operation, AccountOperation::DeletePlaylist);
        QCOMPARE(f.submitted.last().id, list.id);
        QSignalSpy notices(&f.app, &App::notification);
        f.complete("Denied");
        QCOMPARE(notices.size(), 1);
        QCOMPARE(notices.takeFirst().first().toString(), "Denied");
        QVERIFY(changed.isEmpty());
    }

    void addByPlaylistIdAndRemoveByOccurrence() {
        Fixture f;
        QSignalSpy queries(&f.app, &App::queryRequested);
        QSignalSpy changed(&f.playlists, &AccountPlaylists::changed);
        auto track = video();
        QVERIFY(f.playlists.handle("account-playlist-add", track));
        QVERIFY(f.confirm() && !f.confirm()->isEnabled());
        QTRY_COMPARE(queries.size(), 1);
        const auto request = queries.takeFirst();
        const auto query = request.last().value<Query>();
        QCOMPARE(query.type, QueryType::Playlist);
        QVERIFY(query.id.isEmpty() && query.options.value("authenticated").toBool());
        QCOMPARE(query.instanceId, "fixture");
        const auto selected = playlist("IVP-second");
        auto foreign = playlist("IVP-other");
        foreign.instanceId = "different";
        Result result;
        result.instanceId = query.instanceId;
        result.items = {playlist("IVP-first"), foreign, selected};
        emit f.app.queryFinished(request.first().toULongLong(), result);
        auto *choices = f.dialog()->findChild<QComboBox *>("accountPlaylistSelection");
        QVERIFY(choices);
        QCOMPARE(choices->count(), 2);
        choices->setCurrentIndex(1);
        QVERIFY(f.submitted.isEmpty());
        f.confirm()->click();
        QCOMPARE(f.submitted.size(), 1);
        QCOMPARE(f.submitted.first().operation, AccountOperation::AddToPlaylist);
        QCOMPARE(f.submitted.first().id, selected.id);
        QCOMPARE(f.submitted.first().value, track.id);
        f.complete({});
        QCOMPARE(changed.size(), 1);
        QCOMPARE(changed.takeFirst(), QVariantList({"fixture", selected.id}));
        QVERIFY(f.playlists.handle("account-playlist-remove", track, selected));
        QVERIFY(!f.dialog());
        track.extra["indexId"] = "occurrence_2";
        QVERIFY(f.playlists.handle("account-playlist-remove", track, selected));
        QVERIFY(f.confirm());
        f.confirm()->click();
        QCOMPARE(f.submitted.size(), 2);
        QCOMPARE(f.submitted.last().operation, AccountOperation::RemoveFromPlaylist);
        QCOMPARE(f.submitted.last().id, selected.id);
        QCOMPARE(f.submitted.last().value, "occurrence_2");
        ++f.target.revision;
        f.complete({});
        QVERIFY(changed.isEmpty());
    }

    void restrictedTracksCannotUseAnotherInstanceEvenWhenMarkedPublic() {
        Fixture f;
        QSignalSpy queries(&f.app, &App::queryRequested);
        auto track = video();
        track.isPublic = true;
        for (const QJsonObject &origin : {QJsonObject{{"authenticated", true}}, QJsonObject{{"isListed", false}}}) {
            track.extra = origin;
            track.instanceId = "foreign";
            QVERIFY(f.playlists.handle("account-playlist-add", track));
            QCoreApplication::processEvents();
            QVERIFY(!f.dialog());
            QVERIFY(queries.isEmpty());

            track.instanceId = f.target.instanceId;
            QVERIFY(f.playlists.handle("account-playlist-add", track));
            QVERIFY(f.dialog());
            QTRY_COMPARE(queries.size(), 1);
            QCOMPARE(queries.takeFirst().last().value<Query>().instanceId, f.target.instanceId);
            f.dialog()->reject();
        }
        track.extra = {};
        track.instanceId = "foreign";
        QVERIFY(f.playlists.handle("account-playlist-add", track));
        QVERIFY(f.dialog());
        QTRY_COMPARE(queries.size(), 1);
        QCOMPARE(queries.first().last().value<Query>().instanceId, f.target.instanceId);
        f.dialog()->reject();
        QVERIFY(f.submitted.isEmpty());
    }

    void rejectForeignLocalAndStaleSelections() {
        Fixture f;
        auto item = video();
        item.instanceId = "foreign";
        QVERIFY(f.playlists.handle("account-playlist-add", item));
        QVERIFY(!f.dialog());
        item.instanceId = "fixture";
        item.url = QUrl("file:///fixture");
        QVERIFY(f.playlists.handle("account-playlist-add", item));
        QVERIFY(!f.dialog());
        QSignalSpy queries(&f.app, &App::queryRequested);
        QSignalSpy cancelled(&f.app, &App::cancelRequested);
        QVERIFY(f.playlists.handle("account-playlist-add", video()));
        QTRY_COMPARE(queries.size(), 1);
        const auto pending = queries.first().first().toULongLong();
        emit f.app.accountSessionChanged("fixture", false);
        QVERIFY(!f.dialog());
        QCOMPARE(cancelled.size(), 1);
        QCOMPARE(cancelled.first().first().toULongLong(), pending);
        Result late;
        late.instanceId = "fixture";
        late.items = {playlist("IVP-expired")};
        emit f.app.queryFinished(pending, late);
        QVERIFY(!f.dialog());
        QVERIFY(f.playlists.handle("account-playlist-delete", late.items.first()));
        QVERIFY(f.dialog());
        QVERIFY(f.store.switchProfile(f.store.addProfile("Other")));
        QVERIFY(!f.dialog());
        QVERIFY(f.playlists.handle("account-playlist-create"));
        QVERIFY(!f.dialog());
        QVERIFY(f.submitted.isEmpty());
    }

    void accountMenuIsSeparateFromLocalActions() {
        Fixture f;
        auto item = video();
        item.extra["indexId"] = "occurrence";
        auto *view = f.catalog.findChild<QListView *>("catalogResults");
        QVERIFY(view);
        for (const QString route : {"playlist", "account-playlist", "playlist:Local"}) {
            f.catalog.setRoute(route);
            f.catalog.setPage("Playlist", {}, {item});
            f.catalog.focusResults();
            QTest::keyClick(view, Qt::Key_Menu);
            auto *menu = qobject_cast<QMenu *>(QApplication::activePopupWidget());
            QVERIFY(menu);
            QStringList actions;
            for (const auto *action : menu->actions())
                actions.append(action->text());
            menu->close();
            QVERIFY(actions.contains("Add to local playlist"));
            QVERIFY(actions.contains("Add to account playlist…"));
            QCOMPARE(actions.contains("Remove from account playlist…"), route == "account-playlist");
            QCOMPARE(actions.contains("Remove"), route == "playlist:Local");
        }
    }
};

QTEST_MAIN(AccountPlaylistsTest)
#include "AccountPlaylistsTest.moc"
