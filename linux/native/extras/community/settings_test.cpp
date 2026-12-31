#include "community.h"
#include "core/app.h"
#include "settings.h"

#include <QComboBox>
#include <QDialog>
#include <QLabel>
#include <QListWidget>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QPointer>
#include <QPushButton>
#include <QTabWidget>
#include <QTemporaryDir>
#include <QTest>

using namespace videre;
using namespace videre::community;

namespace {

class Reply final : public QNetworkReply {
public:
    Reply(QObject *parent, QNetworkAccessManager::Operation op, const QNetworkRequest &request)
        : QNetworkReply(parent) {
        setOperation(op);
        setRequest(request);
        setUrl(request.url());
        open(ReadOnly | Unbuffered);
    }

    void fail() {
        setAttribute(QNetworkRequest::HttpStatusCodeAttribute, 503);
        finish(ServiceUnavailableError);
    }

    void abort() override { finish(OperationCanceledError); }

private:
    qint64 readData(char *, qint64) override { return -1; }

    void finish(NetworkError error) {
        if (isFinished())
            return;
        setError(error, "Fixture");
        setFinished(true);
        emit finished();
    }
};

class Network final : public QNetworkAccessManager {
public:
    QList<QPointer<Reply>> replies;

private:
    QNetworkReply *createRequest(Operation op, const QNetworkRequest &request, QIODevice *) override {
        auto *reply = new Reply(this, op, request);
        replies.append(reply);
        return reply;
    }
};

struct Fixture {
    QTemporaryDir root;
    Store store{root.path()};
    App app{store};
    Network network;
    Community service{store, nullptr, &network};
    QPointer<QDialog> dialog = openSettings(app, service);

    ~Fixture() { delete dialog.data(); }
};

}

class CommunitySettingsTest final : public QObject {
    Q_OBJECT

private slots:
    void defaultsAndRecommendedChoice() {
        Fixture f;
        QVERIFY(f.dialog && f.dialog->isVisible());
        QVERIFY(f.dialog->testAttribute(Qt::WA_DeleteOnClose));
        auto *block = f.dialog->findChild<QComboBox *>("communityYoutubeBlock");
        auto *warning = f.dialog->findChild<QComboBox *>("communityYoutubeWarn");
        auto *music = f.dialog->findChild<QComboBox *>("communityMusic");
        auto *recommended = f.dialog->findChild<QPushButton *>("communityRecommended");
        auto *refresh = f.dialog->findChild<QPushButton *>("aislistRefresh");
        QVERIFY(block && warning && music && recommended && refresh);
        for (const auto *box : {block, warning, music}) {
            QCOMPARE(box->count(), 3);
            QCOMPARE(box->currentData().toInt(), int(Action::Off));
            QVERIFY(!box->accessibleName().isEmpty());
        }
        QVERIFY(!refresh->isVisible());
        QVERIFY(!recommended->autoDefault());
        block->setCurrentIndex(block->findData(int(Action::Hide)));
        QCOMPARE(f.service.action(Rule::YoutubeBlock), Action::Off);
        QVERIFY(f.network.replies.isEmpty());
        recommended->click();
        QCOMPARE(f.service.action(Rule::YoutubeBlock), Action::Hide);
        QCOMPARE(f.service.action(Rule::YoutubeWarn), Action::Label);
        QCOMPARE(f.service.action(Rule::Music), Action::Off);
        QCOMPARE(warning->currentData().toInt(), int(Action::Label));
        QVERIFY(!recommended->isEnabled());
        QVERIFY(refresh->isVisible());
        QTRY_COMPARE(f.network.replies.size(), 1);
    }

    void keyboardAndRefreshFailure() {
        Fixture f;
        auto *tabs = f.dialog->findChild<QTabWidget *>("communityLists");
        auto *music = f.dialog->findChild<QComboBox *>("communityMusic");
        auto *refresh = f.dialog->findChild<QPushButton *>("aimusicRefresh");
        auto *status = f.dialog->findChild<QLabel *>("aimusicStatus");
        QVERIFY(tabs && music && refresh && status);
        tabs->setCurrentIndex(1);
        QVERIFY(music->isVisible());
        music->setFocus();
        QTest::keyClick(music, Qt::Key_Down);
        QCOMPARE(f.service.action(Rule::Music), Action::Label);
        QVERIFY(!f.service.enabled(List::Aislist));
        QTRY_COMPARE(f.network.replies.size(), 1);
        QVERIFY(refresh->isVisible() && !refresh->isEnabled());
        QVERIFY(!status->text().isEmpty());
        const auto loading = status->text();
        refresh->click();
        QCOMPARE(f.network.replies.size(), 1);
        auto reply = f.network.replies.first();
        QVERIFY(reply && reply->isRunning());
        QCOMPARE(reply->operation(), QNetworkAccessManager::GetOperation);
        QCOMPARE(reply->url().host(), "ailist.flow-tube.org");
        reply->fail();
        QTRY_VERIFY(f.service.status(List::Aimusic).failed);
        QVERIFY(refresh->isEnabled());
        QVERIFY(!status->text().isEmpty() && status->text() != loading);
        refresh->click();
        QTRY_COMPARE(f.network.replies.size(), 2);
        QTest::keyClick(music, Qt::Key_Up);
        QCOMPARE(f.service.action(Rule::Music), Action::Off);
        QVERIFY(!refresh->isVisible());
        QVERIFY(!f.network.replies.last() || f.network.replies.last()->isFinished());
    }

    void exceptionsAreIndependentAndSorted() {
        Fixture f;
        const QString first = "UC" + QString(22, 'a');
        const QString second = "UC" + QString(22, 'b');
        QVERIFY(f.service.addException(List::Aislist, second));
        QVERIFY(f.service.addException(List::Aislist, first));
        QVERIFY(f.service.addException(List::Aimusic, first));
        auto *channels = f.dialog->findChild<QListWidget *>("aislistAllowed");
        auto *music = f.dialog->findChild<QListWidget *>("aimusicAllowed");
        auto *remove = f.dialog->findChild<QPushButton *>("aislistRemove");
        auto *count = f.dialog->findChild<QLabel *>("aislistCount");
        QVERIFY(channels && music && remove && count);
        QCOMPARE(channels->count(), 2);
        QCOMPARE(channels->item(0)->text(), first);
        QCOMPARE(channels->item(1)->text(), second);
        QVERIFY(!remove->isEnabled());
        const auto initial = count->text();
        channels->setCurrentRow(0);
        QVERIFY(remove->isEnabled());
        remove->click();
        QCOMPARE(channels->count(), 1);
        QCOMPARE(channels->item(0)->text(), second);
        QVERIFY(initial != count->text());
        QVERIFY(!f.service.exceptions(List::Aislist).contains(first));
        QVERIFY(f.service.exceptions(List::Aimusic).contains(first));
        QCOMPARE(music->count(), 1);
        channels->setCurrentRow(0);
        remove->click();
        QVERIFY(!channels->isVisible());
        QVERIFY(!remove->isVisible());
        QVERIFY(f.network.replies.isEmpty());
    }

    void privateBrowsingAndProfileChange() {
        Fixture f;
        const auto original = f.store.profileId();
        const auto other = f.store.addProfile("Other");
        f.store.setSetting("incognito", true);
        auto *block = f.dialog->findChild<QComboBox *>("communityYoutubeBlock");
        auto *refresh = f.dialog->findChild<QPushButton *>("aislistRefresh");
        auto *status = f.dialog->findChild<QLabel *>("aislistStatus");
        QVERIFY(block && refresh && status);
        QTest::keyClick(block, Qt::Key_Down);
        QCOMPARE(f.service.action(Rule::YoutubeBlock), Action::Label);
        QVERIFY(refresh->isVisible() && !refresh->isEnabled());
        QVERIFY(status->text().contains("incognito"));
        refresh->click();
        QVERIFY(f.network.replies.isEmpty());
        QVERIFY(f.store.switchProfile(other));
        QVERIFY(!f.dialog || !f.dialog->isVisible());
        QTRY_VERIFY(f.dialog.isNull());
        QCOMPARE(f.service.action(Rule::YoutubeBlock), Action::Off);
        QVERIFY(f.store.switchProfile(original));
        QCOMPARE(f.service.action(Rule::YoutubeBlock), Action::Label);
        QVERIFY(f.network.replies.isEmpty());
    }
};

QTEST_MAIN(CommunitySettingsTest)
#include "settings_test.moc"
