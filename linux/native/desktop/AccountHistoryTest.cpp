#include "AccountHistory.h"
#include "Details.h"

#include <QMenu>
#include <QMessageBox>
#include <QPushButton>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <QToolButton>

using namespace videre;

namespace {

MediaItem video() {
    MediaItem item;
    item.id = "testvideo01";
    item.title = "<b>Example</b>";
    item.author = "Artist";
    item.authorId = "channel01";
    item.instanceId = "fixture";
    return item;
}

struct Fixture {
    QTemporaryDir root;
    Store store{root.path()};
    App app{store};
    QWidget owner;
    AccountHistory history{app, &owner};
    AccountActions &actions = AccountActions::forApp(app);
    AccountTarget target{"fixture", 1, store.profileId(), QUrl("https://fixture.invalid")};
    QList<AccountAction> writes;
    AccountActions::Done complete;
    QSignalSpy changed{&history, &AccountHistory::changed};
    QSignalSpy queries{&app, &App::queryRequested};
    QSignalSpy notices{&app, &App::notification};

    Fixture() {
        store.setInstances({{target.instanceId, "Fixture", target.url, {}}});
        actions.capture = [this](const QString &id) -> std::optional<AccountTarget> {
            if (id == target.instanceId)
                return target;
            return {};
        };
        actions.submit = [this](const AccountTarget &account, const AccountAction &action,
                                QObject *context, AccountActions::Done done) {
            QVERIFY(account == target);
            QVERIFY(context);
            writes.append(action);
            complete = std::move(done);
        };
        owner.show();
    }

    QMessageBox *dialog() const {
        for (auto *box : owner.findChildren<QMessageBox *>())
            if (box->isVisible())
                return box;
        return nullptr;
    }

    quint64 queryId() const { return queries.last().first().toULongLong(); }
};

}

class AccountHistoryTest : public QObject {
    Q_OBJECT
private slots:
    void historyChangesAreConfirmedAndSeparate() {
        Fixture f;
        const auto item = video();
        f.store.save("history", item);
        QVERIFY(!f.history.handle("account-playlists"));
        QVERIFY(f.history.handle("account-history-clear"));
        auto *clear = f.dialog();
        QVERIFY(clear);
        QCOMPARE(clear->defaultButton(), clear->button(QMessageBox::Cancel));
        QVERIFY(clear->text().contains("fixture.invalid"));
        clear->button(QMessageBox::Cancel)->click();
        QVERIFY(f.writes.isEmpty());
        for (const auto &[name, op] : QList<QPair<QString, AccountOperation>>{
                 {"account-history-add", AccountOperation::AddHistory},
                 {"account-history-remove", AccountOperation::RemoveHistory},
                 {"account-history-clear", AccountOperation::ClearHistory}}) {
            const auto count = f.writes.size();
            QVERIFY(f.history.handle(name, item));
            auto *box = f.dialog();
            QVERIFY(box);
            QCOMPARE(box->textFormat(), Qt::PlainText);
            if (op != AccountOperation::ClearHistory)
                QVERIFY(box->text().contains(item.title));
            QCOMPARE(f.writes.size(), count);
            box->button(QMessageBox::Ok)->click();
            QCOMPARE(f.writes.size(), count + 1);
            QCOMPARE(f.writes.last().operation, op);
            QCOMPARE(f.writes.last().id, op == AccountOperation::ClearHistory ? QString() : item.id);
            QCOMPARE(f.changed.size(), count);
            f.complete({});
            QCOMPARE(f.changed.size(), count + 1);
            QCOMPARE(f.changed.last().first().toString(), "account-history");
            QCOMPARE(f.changed.last().last().toString(), f.target.instanceId);
            QVERIFY(f.store.contains("history", item));
        }
    }

    void subscriptionsReadMembershipBeforeChanging() {
        Fixture f;
        auto item = video();
        MediaItem channel;
        channel.kind = Kind::Channel;
        channel.id = item.authorId;
        channel.instanceId = item.instanceId;
        f.store.save("subscriptions", channel);
        Result result;
        result.instanceId = f.target.instanceId;
        for (const bool subscribed : {false, true}) {
            const auto count = f.writes.size();
            QVERIFY(f.history.handle("account-subscription", item));
            QTRY_COMPARE(f.queries.size(), count + 1);
            const auto query = f.queries.last().last().value<Query>();
            QCOMPARE(query.type, QueryType::Subscriptions);
            QCOMPARE(query.instanceId, f.target.instanceId);
            if (subscribed)
                result.items.append(channel);
            emit f.app.queryFinished(f.queryId() + 1, result);
            QVERIFY(!f.dialog());
            emit f.app.queryFinished(f.queryId(), result);
            auto *box = f.dialog();
            QVERIFY(box);
            QVERIFY(box->text().contains(item.author));
            QCOMPARE(f.writes.size(), count);
            box->button(QMessageBox::Ok)->click();
            QCOMPARE(f.writes.size(), count + 1);
            QCOMPARE(f.writes.last().operation, subscribed ? AccountOperation::Unsubscribe : AccountOperation::Subscribe);
            QCOMPARE(f.writes.last().id, item.authorId);
            f.complete({});
            QCOMPARE(f.changed.last().first().toString(), "account-subscriptions");
            QVERIFY(f.store.contains("subscriptions", channel));
        }
        QVERIFY(f.history.handle("account-unsubscribe", channel));
        QVERIFY(f.dialog());
        f.dialog()->button(QMessageBox::Ok)->click();
        QCOMPARE(f.writes.size(), 3);
        f.complete("Fixture error");
        QCOMPARE(f.notices.last().first().toString(), "Fixture error");
        QCOMPARE(f.changed.size(), 2);
    }

    void sessionChangesInvalidateReadsPromptsAndWrites() {
        Fixture f;
        QSignalSpy cancelled(&f.app, &App::cancelRequested);
        QVERIFY(f.history.handle("account-subscription", video()));
        QTRY_COMPARE(f.queries.size(), 1);
        emit f.app.accountSessionChanged(f.target.instanceId, false);
        QCOMPARE(cancelled.size(), 1);
        QCOMPARE(cancelled.first().first().toULongLong(), f.queryId());
        Result result;
        result.instanceId = f.target.instanceId;
        emit f.app.queryFinished(f.queryId(), result);
        QVERIFY(!f.dialog());
        QVERIFY(f.history.handle("account-history-clear"));
        QVERIFY(f.dialog());
        ++f.target.revision;
        f.dialog()->button(QMessageBox::Ok)->click();
        QVERIFY(f.writes.isEmpty());
        QVERIFY(f.history.handle("account-history-add", video()));
        QVERIFY(f.dialog());
        f.dialog()->button(QMessageBox::Ok)->click();
        QCOMPARE(f.writes.size(), 1);
        emit f.app.accountSessionChanged(f.target.instanceId, true);
        QVERIFY(f.history.handle("account-history-clear"));
        f.complete({});
        QVERIFY(f.changed.isEmpty());
        QVERIFY(f.dialog());
        const auto other = f.store.addProfile("Other");
        QVERIFY(f.store.switchProfile(other));
        QVERIFY(!f.dialog());
        QCOMPARE(f.writes.size(), 1);
    }

    void restrictedItemsCannotUseAnotherInstanceEvenWhenMarkedPublic() {
        Fixture f;
        auto item = video();
        item.isPublic = true;
        QVERIFY(!accountOriginAllowed(item, {}));
        for (const QJsonObject &origin : {QJsonObject{{"authenticated", true}}, QJsonObject{{"isListed", false}}}) {
            item.extra = origin;
            item.instanceId = "other";
            QVERIFY(f.history.handle("account-history-add", item));
            QVERIFY(!f.dialog());
            QVERIFY(f.history.handle("account-subscription", item));
            QCoreApplication::processEvents();
            QVERIFY(f.queries.isEmpty());
            QVERIFY(!f.dialog());

            item.instanceId = f.target.instanceId;
            QVERIFY(f.history.handle("account-history-add", item));
            QVERIFY(f.dialog());
            f.dialog()->button(QMessageBox::Cancel)->click();
        }
        item.extra = {};
        item.instanceId = "other";
        QVERIFY(f.history.handle("account-history-add", item));
        QVERIFY(f.dialog());
        f.dialog()->button(QMessageBox::Cancel)->click();
        QVERIFY(f.writes.isEmpty());
    }

    void localPrivateAndSignedOutItemsStayOffAccount() {
        Fixture f;
        auto item = video();
        item.instanceId = "another";
        QVERIFY(f.history.handle("account-history-add", item));
        QVERIFY(!f.dialog());
        item = video();
        item.url = QUrl::fromLocalFile(f.root.filePath("local.mp4"));
        QVERIFY(f.history.handle("account-history-add", item));
        QVERIFY(!f.dialog());
        item = video();
        item.id = "broken";
        QVERIFY(f.history.handle("account-history-add", item));
        QVERIFY(!f.dialog());
        f.target.instanceId.clear();
        QVERIFY(f.history.handle("account-history-clear"));
        QVERIFY(!f.dialog());
        QVERIFY(f.writes.isEmpty());
    }

    void detailsAccountActionsRequireSignIn() {
        Fixture f;
        Details details(f.app);
        details.showVideo(video());
        details.show();
        QSignalSpy actions(&details, &Details::actionRequested);
        QMenu *menu = nullptr;
        for (auto *tool : details.findChildren<QToolButton *>())
            if (tool->accessibleName() == "More actions")
                menu = tool->menu();
        QVERIFY(menu);
        auto find = [menu](const QString &title) -> QAction * {
            for (auto *action : menu->actions())
                if (action->text() == title)
                    return action;
            return nullptr;
        };
        emit menu->aboutToShow();
        QVERIFY(find("Add to local playlist"));
        QVERIFY(find("Add to account playlist…"));
        QVERIFY(find("Account subscription…"));
        QVERIFY(find("Add to account history…"));
        find("Account subscription…")->trigger();
        QCOMPARE(actions.size(), 1);
        QCOMPARE(actions.first().first().toString(), "account-subscription");
        f.target.instanceId.clear();
        emit f.app.accountSessionChanged("fixture", false);
        emit menu->aboutToShow();
        QVERIFY(!find("Add to account playlist…"));
        QVERIFY(!find("Account subscription…"));
        QVERIFY(!find("Add to account history…"));
        QVERIFY(find("Add to local playlist"));
    }
};

QTEST_MAIN(AccountHistoryTest)
#include "AccountHistoryTest.moc"
