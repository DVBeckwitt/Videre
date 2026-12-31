#include "Subscriptions.h"
#include "Catalog.h"
#include "Theme.h"

#include <QComboBox>
#include <QDateTime>
#include <QDialogButtonBox>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QMenu>
#include <QMessageBox>
#include <QPushButton>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <QTextDocumentFragment>

using namespace videre;

namespace {

MediaItem channel(const QString &id) {
    MediaItem item;
    item.kind = Kind::Channel;
    item.instanceId = "source";
    item.isPublic = true;
    item.id = id;
    item.title = "Channel " + id;
    return item;
}

MediaItem video(const QString &id, int published) {
    MediaItem item;
    item.id = id;
    item.title = id;
    item.isPublic = true;
    item.extra["published"] = published;
    return item;
}

struct Fixture {
    QTemporaryDir root;
    Store store{root.path()};
    App app{store};
    Catalog view{app};
    Subscriptions feed{app, &view};
    QSignalSpy queries{&app, &App::queryRequested};
    QSignalSpy cancelled{&app, &App::cancelRequested};
    QAbstractItemModel *model = view.findChild<QListView *>()->model();

    Fixture() {
        store.setInstances({{"source", "Fixture", QUrl("https://fixture.invalid"), {}}});
        view.setRoute("local-feed");
        view.resize(680, 440);
        view.show();
        QObject::connect(&view, &Catalog::moreRequested, &feed, &Subscriptions::more);
    }

    Query query(int index) const { return queries.at(index).last().value<Query>(); }
    quint64 id(int index) const { return queries.at(index).first().toULongLong(); }
    void respond(int index, const Result &result) { emit app.queryFinished(id(index), result); }

    QPushButton *button(const QString &text) {
        for (auto *candidate : view.findChildren<QPushButton *>())
            if (candidate->isVisible() && candidate->text() == text)
                return candidate;
        return nullptr;
    }
};

}

class SubscriptionsTest : public QObject {
    Q_OBJECT
private slots:
    void initTestCase() { applyTheme("dark"); }

    void missingRestrictedSourcesNeverFallBackToThePrimaryInstance() {
        Fixture f;
        auto item = channel("private");
        item.instanceId.clear();
        item.extra["authenticated"] = true;
        f.store.save("subscriptions", item);
        item = channel("unlisted");
        item.instanceId.clear();
        item.extra["isListed"] = false;
        f.store.save("subscriptions", item);
        item.id = "malformed";
        item.extra = {{"authenticated", "false"}};
        f.store.save("subscriptions", item);
        f.feed.open();
        QCoreApplication::processEvents();
        QVERIFY(f.queries.isEmpty());
        const auto shows = [&](const QString &text) {
            for (auto *label : f.view.findChildren<QLabel *>())
                if (label->isVisible() && (label->text().contains(text) || label->toolTip().contains(text)))
                    return true;
            return false;
        };
        QVERIFY(shows("original instance"));
        item = channel("public");
        item.instanceId.clear();
        f.store.save("subscriptions", item);
        f.feed.open();
        QTRY_COMPARE(f.queries.size(), 1);
        QCOMPARE(f.query(0).id, "public");
        QCOMPARE(f.query(0).instanceId, "source");
        f.respond(0, {});
        QVERIFY(shows("original instance"));
        QCOMPARE(f.store.count("subscriptions"), 4);
    }

    void conflictingPrivateChannelAndArtistSourcesCannotBeCombined() {
        Fixture f;
        f.store.setInstances({{"source", "Fixture", QUrl("https://fixture.invalid"), {}},
                              {"other", "Other", QUrl("https://other.invalid"), {}}});
        auto item = channel("same");
        item.extra["authenticated"] = true;
        f.store.save("subscriptions", item);
        item.kind = Kind::Artist;
        item.instanceId = "other";
        item.extra = {{"isListed", false}};
        f.store.save("subscriptions", item);
        QCOMPARE(f.store.count("subscriptions"), 2);
        f.feed.open();
        QCoreApplication::processEvents();
        QVERIFY(f.queries.isEmpty());
        item.instanceId = "source";
        f.store.save("subscriptions", item);
        f.feed.open();
        QTRY_COMPARE(f.queries.size(), 1);
        QCOMPARE(f.query(0).instanceId, "source");
    }

    void groupedLocalChannelsRemainSeparateFromTheAccountFeed() {
        Fixture f;
        f.store.save("subscriptions", channel("A"));
        f.store.save("subscriptions", channel("B"));
        f.feed.manage();
        auto *dialog = f.view.findChild<QDialog *>();
        QVERIFY(dialog);
        QPointer<QDialog> guard(dialog);
        auto *members = dialog->findChild<QListWidget *>();
        auto *name = dialog->findChild<QLineEdit *>();
        auto *buttons = dialog->findChild<QDialogButtonBox *>();
        QVERIFY(members && name && buttons);
        QCOMPARE(members->count(), 2);
        name->setText("  ");
        QVERIFY(!buttons->button(QDialogButtonBox::Save)->isEnabled());
        name->setText("  News  ");
        auto *selected = members->item(0);
        const auto selectedId = selected->data(Qt::UserRole).toString();
        const auto otherId = members->item(1)->data(Qt::UserRole).toString();
        selected->setCheckState(Qt::Checked);
        buttons->button(QDialogButtonBox::Save)->click();
        QTRY_VERIFY(!guard);
        QCOMPARE(f.queries.size(), 0);
        const auto groups = Subscriptions::groups(f.store);
        QCOMPARE(groups.size(), 3);
        QCOMPARE(groups.last().second, "News");
        const auto groupId = groups.last().first;
        QVERIFY(!groupId.isEmpty());
        f.feed.open(groupId);
        QTRY_COMPARE(f.queries.size(), 1);
        QCOMPARE(f.query(0).type, QueryType::Channel);
        QCOMPARE(f.query(0).id, selectedId);
        QCOMPARE(f.query(0).instanceId, "source");
        QCOMPARE(f.query(0).options.value("tab").toString(), "videos");
        QCOMPARE(f.query(0).options.value("sort").toString(), "newest");
        QVERIFY(!f.query(0).options.contains("authenticated"));
        f.feed.open("ungrouped");
        QTRY_COMPARE(f.queries.size(), 2);
        QCOMPARE(f.query(1).id, otherId);
        QVERIFY(f.cancelled.contains({QVariant::fromValue(f.id(0))}));
        Result stale;
        stale.items = {video("stale", 100)};
        f.respond(0, stale);
        QCOMPARE(f.model->rowCount(), 0);
        f.feed.manage();
        dialog = f.view.findChild<QDialog *>();
        QVERIFY(dialog);
        guard = dialog;
        auto *groupsBox = dialog->findChild<QComboBox *>();
        QVERIFY(groupsBox);
        groupsBox->setCurrentIndex(1);
        name = dialog->findChild<QLineEdit *>();
        QCOMPARE(name->text(), "News");
        name->setText("Science");
        dialog->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Save)->click();
        QTRY_VERIFY(!guard);
        QCOMPARE(Subscriptions::groups(f.store).last().first, groupId);
        QCOMPARE(Subscriptions::groups(f.store).last().second, "Science");
        QVERIFY(f.cancelled.contains({QVariant::fromValue(f.id(1))}));
        f.feed.manage();
        dialog = f.view.findChild<QDialog *>();
        QVERIFY(dialog);
        dialog->findChild<QComboBox *>()->setCurrentIndex(1);
        auto *remove = f.button("Delete group");
        QVERIFY(remove);
        remove->click();
        auto *confirm = dialog->findChild<QMessageBox *>();
        QVERIFY(confirm);
        QCOMPARE(f.store.count("subscriptionGroups"), 1);
        confirm->button(QMessageBox::Yes)->click();
        QCOMPARE(f.store.count("subscriptionGroups"), 0);
        QCOMPARE(f.store.count("subscriptions"), 2);
        f.feed.open(groupId);
        QCoreApplication::processEvents();
        QCOMPARE(f.queries.size(), 2);
    }

    void groupedPrivateOriginsRemainLocalAndDisablePublicCaching() {
        Fixture f;
        f.store.setSetting("discoveryCache", true);
        auto privateMember = channel("member");
        privateMember.extra["isListed"] = false;
        f.store.save("subscriptions", privateMember);
        f.store.save("subscriptions", channel("public"));
        const auto createGroup = [&](const QString &id) {
            f.feed.manage();
            QPointer<QDialog> dialog = f.view.findChild<QDialog *>();
            QVERIFY(dialog);
            dialog->findChild<QLineEdit *>()->setText("Group " + id);
            auto *members = dialog->findChild<QListWidget *>();
            for (int i = 0; i < members->count(); ++i) {
                auto *row = members->item(i);
                if (row->data(Qt::UserRole).toString() == id)
                    row->setCheckState(Qt::Checked);
            }
            dialog->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Save)->click();
            QTRY_VERIFY(!dialog);
        };
        createGroup("public");
        createGroup("member");
        QCOMPARE(f.store.count("subscriptionGroups"), 2);
        const auto groups = f.store.exportProfile().value("collections").toObject().value("subscriptionGroups").toArray();
        QCOMPARE(groups.size(), 1);
        QCOMPARE(MediaItem::fromJson(groups.first().toObject()).title, "Group public");
        const auto saved = f.store.items("subscriptionGroups").first();
        f.store.save("subscriptions", channel("member"));
        f.feed.open(saved.id);
        QTRY_COMPARE(f.queries.size(), 1);
        QVERIFY(!f.query(0).options.contains("discoveryCache"));
        QVERIFY(!f.query(0).options.contains("authenticated"));
        Result response;
        response.items = {video("private", 1)};
        f.respond(0, response);
        QSignalSpy queue(&f.view, &Catalog::playAllRequested);
        auto *play = f.button("Play all");
        QVERIFY(play);
        play->click();
        QCOMPARE(queue.size(), 1);
        const auto rows = queue.first().first().value<Items>();
        QCOMPARE(rows.size(), 1);
        QVERIFY(!rows.first().isPublic);
        QVERIFY(!rows.first().extra.value("isListed").toBool(true));
    }

    void onlyExplicitlyEnabledPublicFirstPagesRequestCacheAccess() {
        Fixture f;
        f.store.save("subscriptions", channel("public"));
        f.feed.open();
        QTRY_COMPARE(f.queries.size(), 1);
        QVERIFY(!f.query(0).options.contains("discoveryCache"));
        f.store.setSetting("discoveryCache", true);
        f.store.setSetting("incognito", true);
        f.feed.open();
        QTRY_COMPARE(f.queries.size(), 2);
        QVERIFY(!f.query(1).options.contains("discoveryCache"));
        f.store.setSetting("incognito", false);
        auto restricted = channel("private");
        restricted.isPublic = false;
        f.store.save("subscriptions", restricted);
        auto unlisted = channel("unlisted");
        unlisted.extra["isListed"] = false;
        f.store.save("subscriptions", unlisted);
        auto authenticated = channel("authenticated");
        authenticated.extra["authenticated"] = true;
        f.store.save("subscriptions", authenticated);
        f.feed.open();
        QTRY_COMPARE(f.queries.size(), 6);
        for (int i = 2; i < 6; ++i) {
            const auto query = f.query(i);
            Result response;
            if (query.id == "public") {
                QVERIFY(query.options.value("discoveryCache").toBool());
                response.continuation = "second";
            } else {
                QVERIFY(!query.options.contains("discoveryCache"));
            }
            f.respond(i, response);
        }
        f.feed.more();
        QTRY_COMPARE(f.queries.size(), 7);
        QCOMPARE(f.query(6).page, 2);
        QVERIFY(!f.query(6).options.contains("discoveryCache"));
        f.store.setSetting("discoveryCache", false);
        QVERIFY(f.cancelled.contains({QVariant::fromValue(f.id(6))}));
    }

    void offlineMarkerIncludesTimestampPersistsOnAppendAndClearsOnRefresh() {
        Fixture f;
        f.store.setSetting("discoveryCache", true);
        f.store.save("subscriptions", channel("A"));
        f.store.save("subscriptions", channel("B"));
        f.feed.open();
        QTRY_COMPARE(f.queries.size(), 2);
        const auto cached = QDateTime::fromMSecsSinceEpoch(1738000000000);
        Result offline;
        offline.items = {video("Saved", 1)};
        offline.extra = {{"cachedAt", cached.toMSecsSinceEpoch()}, {"refreshError", "Fixture offline"}};
        Result live;
        live.items = {video("Fresh", 2)};
        live.continuation = "next";
        f.respond(0, live);
        f.respond(1, offline);
        const auto marker = [&] {
            for (auto *label : f.view.findChildren<QLabel *>())
                if (label->isVisible() && label->text().contains("Offline"))
                    return QTextDocumentFragment::fromHtml(label->toolTip()).toPlainText().simplified();
            return QString{};
        };
        QVERIFY(marker().contains(f.view.locale().toString(cached, QLocale::ShortFormat).simplified()));
        QVERIFY(marker().contains("Fixture offline"));
        QSignalSpy queue(&f.view, &Catalog::playAllRequested);
        auto *play = f.button("Play all");
        QVERIFY(play);
        play->click();
        QCOMPARE(queue.size(), 1);
        const auto rows = queue.first().first().value<Items>();
        QCOMPARE(rows.size(), 2);
        QVERIFY(!rows.first().extra.contains("cachedAt"));
        QCOMPARE(rows.last().extra.value("cachedAt").toInteger(), cached.toMSecsSinceEpoch());
        f.feed.more();
        QTRY_COMPARE(f.queries.size(), 3);
        f.respond(2, {});
        QVERIFY(!marker().isEmpty());
        f.feed.open();
        QTRY_COMPARE(f.queries.size(), 5);
        Result retry;
        retry.error = "Temporary";
        f.respond(3, live);
        f.respond(4, retry);
        QVERIFY(marker().isEmpty());
        f.feed.more();
        QTRY_COMPARE(f.queries.size(), 7);
        f.respond(5, {});
        f.respond(6, offline);
        QVERIFY(!marker().isEmpty());
        f.feed.open();
        QTRY_COMPARE(f.queries.size(), 9);
        f.respond(7, live);
        f.respond(8, {});
        QVERIFY(marker().isEmpty());
    }

    void boundedQueriesDeduplicateSortRetryAndStopRepeatedCursors() {
        Fixture f;
        for (int i = 0; i < 5; ++i)
            f.store.save("subscriptions", channel(QString::number(i)));
        f.feed.open();
        QTRY_COMPARE(f.queries.size(), 4);
        Result first;
        auto unrelated = video("Unrelated", 9);
        unrelated.authorId = "other";
        first.items = {video("Older", 1), unrelated};
        first.continuation = "next";
        f.respond(0, first);
        QTRY_COMPARE(f.queries.size(), 5);
        Result second;
        second.items = {video("Newer", 2), video("Older", 1)};
        f.respond(1, second);
        Result failure;
        failure.error = "Fixture failure";
        f.respond(2, failure);
        f.respond(3, {});
        f.respond(4, {});
        QCOMPARE(f.model->rowCount(), 2);
        QCOMPARE(f.model->index(0, 0).data().toString(), "Newer");
        QCOMPARE(f.model->index(1, 0).data().toString(), "Older");
        auto *retry = f.button("Try again");
        QVERIFY(retry);
        retry->click();
        QTRY_COMPARE(f.queries.size(), 7);
        QCOMPARE(f.query(5).id, f.query(0).id);
        QCOMPARE(f.query(6).id, f.query(2).id);
        QCOMPARE(f.query(5).continuation, "next");
        QCOMPARE(f.query(5).page, 2);
        f.respond(5, first);
        f.respond(6, {});
        QCOMPARE(f.model->rowCount(), 2);
        QVERIFY(!f.button("Load more"));
        QVERIFY(!f.button("Try again"));
    }

    void unavailableChannelsCannotStarveUnvisitedSubscriptions() {
        Fixture f;
        f.store.save("subscriptions", channel("available"));
        for (int i = 0; i < 4; ++i)
            f.store.save("subscriptions", channel(QString::number(i)));
        f.feed.open();
        QTRY_COMPARE(f.queries.size(), 4);
        Result failure;
        failure.error = "Unavailable";
        for (int i = 0; i < 4; ++i)
            f.respond(i, failure);
        auto *retry = f.button("Try again");
        QVERIFY(retry);
        retry->click();
        QTRY_COMPARE(f.queries.size(), 8);
        QCOMPARE(f.query(4).id, "available");
        for (int i = 5; i < 8; ++i)
            f.respond(i, failure);
        Result success;
        success.items = {video("Loaded", 1)};
        f.respond(4, success);
        QCOMPARE(f.model->rowCount(), 1);
        QCOMPARE(f.model->index(0, 0).data().toString(), "Loaded");
        QVERIFY(f.button("Try again"));
    }

    void profileAndInstanceChangesCancelRequestsAndCloseEditor() {
        Fixture f;
        f.store.save("subscriptions", channel("A"));
        f.feed.open();
        QTRY_COMPARE(f.queries.size(), 1);
        f.store.setInstances({});
        QVERIFY(f.cancelled.contains({QVariant::fromValue(f.id(0))}));
        f.feed.open();
        QCoreApplication::processEvents();
        QCOMPARE(f.queries.size(), 1);
        f.store.setInstances({{"source", "Fixture", QUrl("https://fixture.invalid"), {}}});
        f.feed.open();
        QTRY_COMPARE(f.queries.size(), 2);
        f.feed.manage();
        QPointer<QDialog> dialog = f.view.findChild<QDialog *>();
        QVERIFY(dialog);
        const auto other = f.store.addProfile("Other");
        QVERIFY(f.store.switchProfile(other));
        QVERIFY(f.cancelled.contains({QVariant::fromValue(f.id(1))}));
        QTRY_VERIFY(!dialog);
        Result stale;
        stale.items = {video("stale", 100)};
        f.respond(1, stale);
        QCOMPARE(f.model->rowCount(), 0);
        QCOMPARE(Subscriptions::groups(f.store).size(), 2);
    }

    void notificationOptInIsScopedToPublicTargetAndProfile() {
        Fixture f;
        auto item = channel("playlist");
        item.kind = Kind::Playlist;
        QMenu menu;
        const QList<QJsonObject> restrictions{
            {{"private", "unnecessary information"}}, {{"authenticated", 1}}, {{"isListed", false}}, {{"isUnlisted", true}}
        };
        for (const auto &origin : restrictions) {
            item.extra = origin;
            Subscriptions::addNotificationAction(menu, f.app, item);
            QVERIFY(menu.isEmpty());
        }
        item.extra = {{"privateNote", "unnecessary information"}};
        Subscriptions::addNotificationAction(menu, f.app, item);
        QCOMPARE(menu.actions().size(), 1);
        auto *action = menu.actions().first();
        QVERIFY(action->isCheckable() && !action->isChecked());
        action->trigger();
        QCOMPARE(f.store.count("notificationTargets"), 1);
        const auto saved = f.store.items("notificationTargets").first();
        QVERIFY(!saved.extra.contains("private"));
        QVERIFY(!saved.extra.contains("privateNote"));
        QCOMPARE(saved.extra.value("notificationEndpoint").toString(), "https://fixture.invalid");
        action->trigger();
        QCOMPARE(f.store.count("notificationTargets"), 0);
        f.store.setInstances({{"source", "Other", QUrl("https://new.invalid"), {}}});
        action->trigger();
        QCOMPARE(f.store.count("notificationTargets"), 0);
        const auto other = f.store.addProfile("Other");
        QVERIFY(f.store.switchProfile(other));
        f.store.setInstances({{"source", "Fixture", QUrl("https://fixture.invalid"), {}}});
        action->setChecked(false);
        action->trigger();
        QCOMPARE(f.store.count("notificationTargets"), 0);
        menu.clear();
        item.extra["authenticated"] = true;
        Subscriptions::addNotificationAction(menu, f.app, item);
        QVERIFY(menu.isEmpty());
        item.extra = {};
        f.store.setSetting("incognito", true);
        Subscriptions::addNotificationAction(menu, f.app, item);
        QVERIFY(menu.isEmpty());
    }
};

QTEST_MAIN(SubscriptionsTest)
#include "SubscriptionsTest.moc"
