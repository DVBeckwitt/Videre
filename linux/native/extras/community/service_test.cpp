#include "community.h"
#include "core/community.h"

#include <QApplication>
#include <QCryptographicHash>
#include <QDialog>
#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QNetworkAccessManager>
#include <QPointer>
#include <QPushButton>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <QtEndian>

using namespace videre;
using namespace videre::community;

namespace {

const QString channel = "UC" + QString(22, 'a');

class Offline final : public QNetworkAccessManager {
    QNetworkReply *createRequest(Operation, const QNetworkRequest &, QIODevice *) override {
        qFatal("Unexpected network request");
    }
};

QByteArray body(List source) {
    const bool video = source == List::Aislist;
    const QJsonObject block{{"ids", QJsonArray{channel}}, {"handles", QJsonArray{}}};
    const QJsonObject warn{{"ids", QJsonArray{}}, {"handles", video ? QJsonArray{"fixture"} : QJsonArray{}}};
    return QJsonDocument(QJsonObject{{"schema", 1},
                                     {"version", 1},
                                     {"list", video ? "aislist" : "aimusic"},
                                     {"block", block},
                                     {"warn", warn}})
        .toJson(QJsonDocument::Compact);
}

std::optional<Manifest> manifest(const QByteArray &data, List source) {
    if (data != "fixture")
        return {};
    const auto bytes = body(source);
    Manifest result;
    result.version = 1;
    result.generatedAt = QDateTime::fromMSecsSinceEpoch(1700000000000).toUTC();
    result.size = bytes.size();
    result.hash = QCryptographicHash::hash(bytes, QCryptographicHash::Sha256).toHex();
    result.blockIds = 1;
    result.warnHandles = source == List::Aislist;
    return result;
}

bool seed(Store &store, List source) {
    const auto folder = store.profileDir() + "/community-lists/";
    if (!QDir().mkpath(folder))
        return false;
    QFile file(folder + (source == List::Aislist ? "aislist.bin" : "aimusic.bin"));
    QByteArray record(8, 0);
    const QByteArray envelope = "fixture";
    qToBigEndian<quint32>(envelope.size(), record.data());
    record.append(envelope).append(qCompress(body(source)).mid(4));
    return file.open(QIODevice::WriteOnly) && file.write(record) == record.size();
}

QDialog *dialog(const QString &name) {
    for (auto *window : QApplication::topLevelWidgets())
        if (window->isVisible() && window->objectName() == name)
            return qobject_cast<QDialog *>(window);
    return nullptr;
}

struct Fixture {
    QTemporaryDir folder;
    Store store{folder.path()};
    App app{store};
    Offline offline;
    Community service{store, nullptr, &offline, manifest};
    CommunityServices &services = CommunityServices::forApp(app);
    Fixture() { service.attach(app); }
};

}

class CommunityServiceTest final : public QObject {
    Q_OBJECT
private slots:
    void defaultAndProfileConsent() {
        Fixture f;
        QVERIFY(!f.services.lookup);
        emit f.services.settingsRequested();
        QPointer<QDialog> first = dialog("communitySettings");
        QVERIFY(first);
        emit f.services.settingsRequested();
        QCOMPARE(dialog("communitySettings"), first.data());
        f.store.setSetting("incognito", true);
        QSignalSpy saved(&f.store, &Store::settingChanged);
        QVERIFY(f.service.useRecommended());
        QCOMPARE(saved.count(), 1);
        QVERIFY(f.services.lookup);
        QVERIFY(!f.store.exportProfile().value("settings").toObject().contains("community-actions"));
        const auto original = f.store.profileId();
        QVERIFY(f.store.switchProfile(f.store.addProfile("New")));
        QVERIFY(!first || !first->isVisible());
        QVERIFY(!f.services.lookup);
        QVERIFY(f.store.switchProfile(original));
        QCOMPARE(f.service.action(Rule::YoutubeBlock), Action::Hide);
        QCOMPARE(f.service.action(Rule::YoutubeWarn), Action::Label);
        QCOMPARE(f.service.action(Rule::Music), Action::Off);
        QVERIFY(f.service.setAction(Rule::YoutubeBlock, Action::Off));
        QVERIFY(f.service.setAction(Rule::YoutubeWarn, Action::Off));
        QVERIFY(!f.services.lookup);
    }

    void localListsAndItemControls() {
        Fixture f;
        f.store.setSetting("incognito", true);
        QVERIFY(seed(f.store, List::Aislist));
        QVERIFY(seed(f.store, List::Aimusic));
        QVERIFY(f.service.useRecommended());
        QVERIFY(f.service.setAction(Rule::Music, Action::Label));
        QTRY_VERIFY(f.service.status(List::Aislist).available && f.service.status(List::Aimusic).available);
        MediaItem item;
        item.kind = Kind::Video;
        item.authorId = channel;
        QVERIFY(f.services.view(item).hidden);
        QCOMPARE(f.services.view(item).labels.size(), 1);
        QCOMPARE(f.services.view(item, true).labels.size(), 2);
        emit f.services.itemSettingsRequested(item, true);
        QPointer<QDialog> details = dialog("communityMatches");
        QVERIFY(details);
        auto *allow = details->findChild<QPushButton *>("aislistAllow");
        QVERIFY(allow);
        allow->click();
        QVERIFY(!details || !details->isVisible());
        QVERIFY(!f.services.view(item, true).hidden);
        QCOMPARE(f.services.view(item, true).labels.size(), 1);
        QVERIFY(f.services.view(item).labels.isEmpty());
        QVERIFY(f.service.removeException(List::Aislist, channel));
        QVERIFY(f.services.view(item).hidden);

        item.authorId.clear();
        item.extra.insert("authorUrl", "/@FIXTURE");
        QVERIFY(!f.services.view(item).hidden);
        QCOMPARE(f.services.view(item).labels.size(), 1);
        emit f.services.itemSettingsRequested(item, false);
        details = dialog("communityMatches");
        QVERIFY(details);
        QVERIFY(f.store.switchProfile(f.store.addProfile("Unrelated")));
        QVERIFY(!details || !details->isVisible());
        QVERIFY(f.services.view(item).labels.isEmpty());
        QVERIFY(!f.service.status(List::Aislist).available);
    }

    void exceptionsBoundedAndProfileScoped() {
        Fixture f;
        const auto original = f.store.profileId();
        QVERIFY(!f.service.addException(List::Aislist, "@NotCanonical"));
        QVERIFY(!f.service.addException(List::Aimusic, ""));
        QStringList ids;
        for (int i = 0; i < maxExceptions; ++i)
            ids.append("@channel" + QString::number(i));
        f.store.setSetting("community-exceptions-aislist", ids);
        QCOMPARE(f.service.exceptions(List::Aislist).size(), maxExceptions);
        QVERIFY(f.service.addException(List::Aislist, ids.first()));
        QVERIFY(!f.service.addException(List::Aislist, "@other"));
        QVERIFY(f.service.addException(List::Aimusic, "@other"));
        QVERIFY(f.store.switchProfile(f.store.addProfile("Other")));
        QVERIFY(f.service.exceptions(List::Aimusic).isEmpty());
        QVERIFY(f.service.exceptions(List::Aislist).isEmpty());
        QVERIFY(f.store.switchProfile(original));
        QCOMPARE(f.service.exceptions(List::Aimusic), QStringList{"@other"});
        QCOMPARE(f.service.exceptions(List::Aislist).size(), maxExceptions);
    }
};

QTEST_MAIN(CommunityServiceTest)
#include "service_test.moc"
