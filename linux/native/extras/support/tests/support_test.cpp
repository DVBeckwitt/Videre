#include "core/app.h"
#include "extras/support/internal.h"
#include "extras/support/models.h"
#include "extras/support/package.h"
#include "extras/support/picture.h"

#include <QApplication>
#include <QCheckBox>
#include <QClipboard>
#include <QComboBox>
#include <QCryptographicHash>
#include <QDialog>
#include <QFile>
#include <QLabel>
#include <QLineEdit>
#include <QListView>
#include <QTextBrowser>
#include <QMainWindow>
#include <QNetworkAccessManager>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QPlainTextEdit>
#include <QPushButton>
#include <QScreen>
#include <QTemporaryDir>
#include <QTemporaryFile>
#include <QtTest>

using namespace videre;
using namespace videre::support;

namespace {

const QString installed = QStringLiteral(VIDERE_VERSION);
const QString archAsset = QSysInfo::buildCpuArchitecture() == "arm64"
                              ? "videre-linux-arch-arm64.tar.gz"
                              : "videre-linux-arch-x64.tar.gz";

QJsonObject release(const QString &tag, const QString &name = linuxAsset()) {
    return {{"tag_name", tag},
            {"prerelease", tag.contains("-beta.")},
            {"draft", false},
            {"assets", QJsonArray{QJsonObject{{"name", name},
                                              {"state", "uploaded"},
                                              {"browser_download_url", "https://example.test/other"}}}}};
}

QJsonObject created(int issue) {
    return {{"status", "created"}, {"issueNumber", issue}, {"issueUrl", issueUrl(issue).toString()}};
}

const QString downloadBase = "https://github.com/DVBeckwitt/Videre/releases/download/";
const QByteArray packageBody = QByteArray::fromHex("1f8b0800000080ff");
const Package testPackage{
    "videre-linux-x64.tar.gz", QUrl(downloadBase + "v2.0.0/videre-linux-x64.tar.gz"),
    QCryptographicHash::hash(packageBody, QCryptographicHash::Sha256), int(packageBody.size())};

QJsonObject packageAsset(const QString &name, const QByteArray &payload, const QString &tag = "v2.0.0") {
    const auto hash = QCryptographicHash::hash(payload, QCryptographicHash::Sha256);
    return {{"name", name}, {"state", "uploaded"}, {"size", payload.size()},
            {"browser_download_url", downloadBase + tag + "/" + name},
            {"digest", "sha256:" + QString::fromLatin1(hash.toHex())}};
}

struct Fixture {
    int status = 200;
    int retry = 0;
    QByteArray body;
    bool hold = false;
    QList<QNetworkRequest> requests;
    QList<QByteArray> sent;
    QList<QNetworkProxy> proxies;
    QList<QUrl> redirects;
    int aborted = 0;

    Network settings();
};

class Reply final : public QNetworkReply {
public:
    Reply(Fixture &fixture, const QNetworkRequest &request, QObject *parent)
        : QNetworkReply(parent), fixture(fixture), body(fixture.body) {
        setRequest(request);
        setUrl(request.url());
        if (fixture.redirects.isEmpty()) {
            setAttribute(QNetworkRequest::HttpStatusCodeAttribute, fixture.status);
        } else {
            body.clear();
            setAttribute(QNetworkRequest::HttpStatusCodeAttribute, 302);
            setAttribute(QNetworkRequest::RedirectionTargetAttribute, fixture.redirects.takeFirst());
        }
        setRawHeader("Retry-After", QByteArray::number(fixture.retry));
        open(QIODevice::ReadOnly | QIODevice::Unbuffered);
        if (!fixture.hold)
            QTimer::singleShot(0, this, [this] {
                if (!isFinished())
                    emit readyRead();
                if (isFinished())
                    return;
                setFinished(true);
                emit finished();
            });
    }
    void abort() override {
        if (isFinished())
            return;
        ++fixture.aborted;
        setFinished(true);
        emit finished();
    }
    qint64 bytesAvailable() const override { return body.size() + QNetworkReply::bytesAvailable(); }
    qint64 readData(char *data, qint64 size) override {
        if (body.isEmpty())
            return -1;
        const auto bytes = qMin<qint64>(size, body.size());
        memcpy(data, body.constData(), size_t(bytes));
        body.remove(0, bytes);
        return bytes;
    }

private:
    Fixture &fixture;
    QByteArray body;
};

class Manager final : public QNetworkAccessManager {
public:
    Manager(Fixture &fixture, QObject *parent) : QNetworkAccessManager(parent), fixture(fixture) {}

protected:
    QNetworkReply *createRequest(Operation, const QNetworkRequest &request, QIODevice *data) override {
        fixture.requests.append(request);
        fixture.sent.append(data ? data->readAll() : QByteArray{});
        fixture.proxies.append(proxy());
        return new Reply(fixture, request, this);
    }

private:
    Fixture &fixture;
};

Network Fixture::settings() {
    Network options;
    options.createManager = [this](QObject *parent) { return new Manager(*this, parent); };
    return options;
}

}

class SupportTest : public QObject {
    Q_OBJECT
private slots:
    void offlineReleaseNotes() {
        QTemporaryDir folder;
        Store store(folder.path());
        App app(store);
        Fixture fixture;
        QMainWindow window;
        window.show();
        support::attach(app, window, fixture.settings());
        emit app.windowRequested("release-notes");
        auto *dialog = QApplication::activeModalWidget();
        QVERIFY(dialog);
        const auto available = dialog->screen()->availableGeometry().size();
        QCOMPARE(dialog->size(), dialog->size().boundedTo(available));
        auto *version = dialog->findChild<QComboBox *>("notesVersion");
        auto *body = dialog->findChild<QTextBrowser *>("notesBody");
        auto *copy = dialog->findChild<QPushButton *>("copyNotesLink");
        QVERIFY(version && body && copy);
        QCOMPARE(version->currentData().toString(), installed);
        QVERIFY(version->count() > 100);
        QVERIFY(body->toPlainText().contains(installed));
        QVERIFY(!body->openLinks() && !body->openExternalLinks());
        const auto stable = version->findData("1.22.33");
        const auto early = version->findData("1.22.33-beta.1");
        const auto late = version->findData("1.22.33-beta.5");
        QVERIFY(stable >= 0 && stable < late && late < early);
        version->setCurrentIndex(early);
        QVERIFY(body->toPlainText().contains("1.22.33 Beta 1"));
        copy->click();
        QCOMPARE(QApplication::clipboard()->text(),
                 "https://github.com/DVBeckwitt/Videre/releases/tag/v1.22.33-beta.1");
        for (int index = 0; index < version->count(); ++index) {
            version->setCurrentIndex(index);
            QVERIFY2(!body->document()->isEmpty(), qPrintable(version->currentText()));
            QVERIFY2(copy->isEnabled(), qPrintable(version->currentText()));
        }
        QVERIFY(fixture.requests.isEmpty());
        QVERIFY(store.switchProfile(store.addProfile("Other")));
        QVERIFY(!QApplication::activeModalWidget());
    }

    void diagnostics() {
        QTemporaryDir folder;
        Store store(folder.path());
        App app(store);
        Fixture fixture;
        QMainWindow window;
        window.show();
        support::attach(app, window, fixture.settings());
        Result result;
        result.instanceId = "private label";
        result.error = "https://private.invalid/private-value";
        emit app.queryFinished(42, result);
        Source source;
        source.item.title = "private title";
        source.error = "private server";
        emit app.resolved(43, source);
        emit app.windowRequested("diagnostics");
        auto *dialog = QApplication::activeModalWidget();
        QVERIFY(dialog);
        const auto available = dialog->screen()->availableGeometry().size();
        QCOMPARE(dialog->size(), dialog->size().boundedTo(available));
        auto *search = dialog->findChild<QLineEdit *>("diagnosticSearch");
        auto *entries = dialog->findChild<QListView *>("diagnosticEvents");
        auto *select = dialog->findChild<QPushButton *>("selectEvents");
        auto *copy = dialog->findChild<QPushButton *>("copyEvents");
        auto *clear = dialog->findChild<QPushButton *>("clearEvents");
        QVERIFY(search && entries && select && copy && clear);
        auto *model = entries->model();
        QCOMPARE(model->rowCount(), 2);
        QVERIFY(!copy->isEnabled());
        select->click();
        QCOMPARE(entries->selectionModel()->selectedRows().size(), 2);
        copy->click();
        const auto text = QApplication::clipboard()->text();
        QCOMPARE(text.count('\n'), 1);
        QVERIFY(!text.contains("private"));
        QVERIFY(!text.contains("https"));
        QVERIFY(text.indexOf("Catalog") >= 0 && text.indexOf("Media") > text.indexOf("Catalog"));
        QVERIFY(!copy->isEnabled());
        select->click();
        search->setText("CATALOG");
        QCOMPARE(model->rowCount(), 1);
        select->click();
        copy->click();
        QVERIFY(!QApplication::clipboard()->text().contains("Media"));
        search->setText(".*");
        QCOMPARE(model->rowCount(), 0);
        search->clear();
        for (int i = 0; i < 1001; ++i)
            emit app.queryFinished(i + 1, result);
        QCOMPARE(model->rowCount(), 1000);
        search->setText("Media");
        QCOMPARE(model->rowCount(), 0);
        search->clear();
        clear->click();
        QCOMPARE(model->rowCount(), 0);
        emit app.queryFinished(42, result);
        QCOMPARE(model->rowCount(), 1);
        store.setSetting("incognito", true);
        emit app.resolved(43, source);
        QCOMPARE(model->rowCount(), 0);
        store.setSetting("incognito", false);
        emit app.queryFinished(47, result);
        QCOMPARE(model->rowCount(), 1);
        QVERIFY(store.switchProfile(store.addProfile("Other")));
        QVERIFY(!QApplication::activeModalWidget());
        emit app.windowRequested("diagnostics");
        auto *next = QApplication::activeModalWidget();
        QVERIFY(next);
        QCOMPARE(next->findChild<QListView *>("diagnosticEvents")->model()->rowCount(), 0);
        QVERIFY(fixture.requests.isEmpty());
    }

    void filteredEvents() {
        QTemporaryDir folder;
        Store store(folder.path());
        App app(store);
        Fixture fixture;
        QMainWindow window;
        support::attach(app, window, fixture.settings());
        emit app.windowRequested("diagnostics");
        auto *dialog = QApplication::activeModalWidget();
        QVERIFY(dialog);
        auto *label = dialog->findChild<QLabel *>("diagnosticPrivacy");
        auto *search = dialog->findChild<QLineEdit *>("diagnosticSearch");
        auto *entries = dialog->findChild<QListView *>("diagnosticEvents");
        QVERIFY(label && search && entries);
        search->setText("Catalog");
        Source source;
        source.error = "private";
        emit app.resolved(1, source);
        QVERIFY2(label->text().contains("0 of 1"), qPrintable(label->text()));
        source.item.extra["authenticated"] = true;
        emit app.resolved(2, source);
        PlayerState state;
        state.status = PlaybackStatus::Error;
        state.item.extra["isListed"] = false;
        emit app.stateChanged(state);
        search->clear();
        QCOMPARE(entries->model()->rowCount(), 1);
        entries->selectAll();
        QVERIFY(entries->selectionModel()->hasSelection());
        QVERIFY(fixture.requests.isEmpty());
    }

    void musicTimings() {
        QTemporaryDir folder;
        Store store(folder.path());
        App app(store);
        Fixture fixture;
        QMainWindow window;
        window.show();
        support::attach(app, window, fixture.settings());
        emit app.windowRequested("diagnostics");
        auto *dialog = QApplication::activeModalWidget();
        QVERIFY(dialog);
        auto *enable = dialog->findChild<QCheckBox *>("measureStartup");
        auto *summary = dialog->findChild<QLabel *>("startupSummary");
        QVERIFY(enable && summary);
        QVERIFY(!enable->isChecked());
        PlayerState state;
        state.item.kind = Kind::Song;
        state.item.title = "private title";
        auto send = [&](PlaybackStatus status, qint64 ms) {
            state.status = status;
            state.positionMs = ms;
            emit app.stateChanged(state);
        };
        auto complete = [&] {
            send(PlaybackStatus::Loading, 43200);
            send(PlaybackStatus::Playing, 43200);
            send(PlaybackStatus::Playing, 43500);
        };
        complete();
        QCOMPARE(summary->text(), QString());
        enable->click();
        send(PlaybackStatus::Loading, 43200);
        send(PlaybackStatus::Playing, 43200);
        QVERIFY(!summary->text().contains("1 started"));
        send(PlaybackStatus::Playing, 43500);
        QVERIFY2(summary->text().contains("1 started"), qPrintable(summary->text()));
        send(PlaybackStatus::Loading, 0);
        send(PlaybackStatus::Error, 0);
        QVERIFY(summary->text().contains("1 failed"));
        send(PlaybackStatus::Loading, 0);
        emit app.stopRequested();
        QVERIFY(summary->text().contains("1 cancelled"));
        state.item.kind = Kind::Video;
        complete();
        QVERIFY(summary->text().contains("1 started"));
        state.item.kind = Kind::LocalAudio;
        for (int i = 0; i < 121; ++i)
            complete();
        QVERIFY(summary->text().contains("120 started"));
        QVERIFY(summary->text().contains("0 failed"));
        QVERIFY(summary->text().contains("95th percentile"));
        QVERIFY(!summary->text().contains("private"));
        store.setSetting("musicHistoryRecordingPaused", true);
        QVERIFY(!enable->isChecked() && !enable->isEnabled());
        QCOMPARE(summary->text(), QString());
        store.setSetting("musicHistoryRecordingPaused", false);
        QVERIFY(!enable->isChecked() && enable->isEnabled());
        enable->click();
        complete();
        store.setSetting("rememberHistory", false);
        QVERIFY(!enable->isEnabled());
        QCOMPARE(summary->text(), QString());
        QVERIFY(fixture.requests.isEmpty());
    }

    void bufferingIsNotStartup() {
        QTemporaryDir folder;
        Store store(folder.path());
        App app(store);
        Fixture fixture;
        QMainWindow window;
        support::attach(app, window, fixture.settings());
        emit app.windowRequested("diagnostics");
        auto *dialog = QApplication::activeModalWidget();
        QVERIFY(dialog);
        auto *enable = dialog->findChild<QCheckBox *>("measureStartup");
        auto *summary = dialog->findChild<QLabel *>("startupSummary");
        QVERIFY(enable && summary);
        enable->click();
        QTemporaryFile file(folder.filePath("test-XXXXXX.flac"));
        QVERIFY(file.open());
        MediaItem local;
        local.kind = Kind::LocalAudio;
        local.url = QUrl::fromLocalFile(file.fileName());
        local.extra["openedFile"] = true;
        app.play(local, 0);
        QTRY_COMPARE(app.source().url, local.url);
        auto state = app.state();
        auto progress = [&](qint64 position) {
            state.status = PlaybackStatus::Playing;
            state.positionMs = position;
            emit app.stateChanged(state);
            state.positionMs += 750;
            emit app.stateChanged(state);
        };
        progress(0);
        QVERIFY2(summary->text().contains("1 started"), qPrintable(summary->text()));
        state.status = PlaybackStatus::Loading;
        emit app.stateChanged(state);
        progress(1500);
        QVERIFY2(summary->text().contains("1 started"), qPrintable(summary->text()));
        QVERIFY(fixture.requests.isEmpty());
    }

    void archLinuxReleases() {
        const bool arm = QSysInfo::buildCpuArchitecture() == "arm64";
        const QString other = arm ? "videre-linux-arch-x64.tar.gz" : "videre-linux-arch-arm64.tar.gz";
        const auto published = release("v1.10.0", archAsset);
        const auto upgrade = latest(QJsonDocument(published), "1.9.9");
        QVERIFY(upgrade && upgrade->newer);
        QCOMPARE(upgrade->version, "1.10.0");
        QCOMPARE(upgrade->assets, published.value("assets").toArray());

        auto mixed = release("v1.10.0", other);
        auto assets = mixed.value("assets").toArray();
        assets.append(QJsonObject{{"name", archAsset}, {"state", "new"}});
        mixed["assets"] = assets;
        QVERIFY(!latest(QJsonDocument(mixed), "1.9.9"));
        assets.replace(assets.size() - 1, published.value("assets").toArray().first());
        mixed["assets"] = assets;
        QVERIFY(latest(QJsonDocument(mixed), "1.9.9"));
    }

    void linuxReleases() {
        const bool arm = QSysInfo::buildCpuArchitecture() == "arm64";
        QCOMPARE(linuxAsset(), arm ? "videre-linux-arm64.tar.gz" : "videre-linux-x64.tar.gz");
        const auto standard = release("v1.10.0", linuxAsset());
        const auto upgrade = latest(QJsonDocument(standard), "1.9.9");
        QVERIFY(upgrade && upgrade->newer);
        const auto legacy = release("v1.10.0", arm ? "videre-linux-arm64-beta.tar.gz" : "videre-linux-x64-beta.tar.gz");
        QVERIFY(latest(QJsonDocument(legacy), "1.9.9"));
        const auto other = release("v1.10.0", arm ? "videre-linux-x64-beta.tar.gz" : "videre-linux-arm64-beta.tar.gz");
        QVERIFY(!latest(QJsonDocument(other), "1.9.9"));
        QCOMPARE(releasesEndpoint("1.2.3+9"),
                 QUrl("https://api.github.com/repos/DVBeckwitt/Videre/releases/latest"));
        QCOMPARE(releasesEndpoint("1.2.3-beta.7"),
                 QUrl("https://api.github.com/repos/DVBeckwitt/Videre/releases?per_page=10"));
        QVERIFY(releasesEndpoint("1.2.3-nightly").isEmpty());
        QVERIFY(releasesEndpoint("1.02.3").isEmpty());
        const auto newer = latest(QJsonDocument(release("v1.10.0")), "1.9.9");
        QVERIFY(newer && newer->newer);
        QCOMPARE(newer->version, "1.10.0");
        const auto same = latest(QJsonDocument(release("v1.10.0")), "1.10.0");
        QVERIFY(same && !same->newer);
        QVERIFY(!latest(QJsonDocument(release("v2.0.0", "app-release.apk")), "1.0.0"));
        QVERIFY(!latest(QJsonDocument(release("v2.0.0-beta.3")), "1.0.0"));
        QVERIFY(!latest(QJsonDocument(release("v2.0.0/other")), "1.0.0"));
        auto hidden = release("v2.0.0");
        hidden["draft"] = true;
        QVERIFY(!latest(QJsonDocument(hidden), "1.0.0"));
        auto inconsistent = release("v4.0.0");
        inconsistent["prerelease"] = true;
        QVERIFY(!latest(QJsonDocument(inconsistent), "1.0.0"));
        auto partial = release("v5.0.0");
        partial["assets"] = QJsonArray{QJsonObject{{"name", linuxAsset()}, {"state", "new"}}};
        QVERIFY(!latest(QJsonDocument(partial), "1.0.0"));
        const QJsonArray beta{release("v2.0.0-beta.9"), release("v2.0.0-beta.10"), inconsistent, hidden};
        auto best = latest(QJsonDocument(beta), "2.0.0-beta.9");
        QVERIFY(best && best->newer);
        QCOMPARE(best->version, "2.0.0-beta.10");
        auto stable = beta;
        stable.prepend(release("v2.0.0"));
        best = latest(QJsonDocument(stable), "2.0.0-beta.10");
        QVERIFY(best && best->newer);
        QCOMPARE(best->version, "2.0.0");
    }

    void matchesExactPublishedPackage() {
        const QString arch = "videre-linux-arch-x64.tar.gz";
        const auto ubuntu = packageAsset(testPackage.name, packageBody);
        const auto alternate = packageAsset(arch, "Arch");
        const Release both{"2.0.0", true, {alternate, ubuntu}};
        const auto selected = packageFor(both, testPackage.name);
        QVERIFY(selected);
        QCOMPARE(selected->name, testPackage.name);
        QCOMPARE(selected->url, testPackage.url);
        QCOMPARE(selected->size, testPackage.size);
        QCOMPARE(selected->sha256, testPackage.sha256);
        const auto other = packageFor(both, arch);
        QVERIFY(other);
        QCOMPARE(other->name, arch);
        QCOMPARE(other->sha256, QCryptographicHash::hash("Arch", QCryptographicHash::Sha256));
        QVERIFY(!packageFor({"2.0.0", false, {ubuntu}}, testPackage.name));
        QVERIFY(!packageFor({"2.0.0", true, {ubuntu}}, arch));
        QVERIFY(!packageFor({"2.0.0", true, {ubuntu, ubuntu}}, testPackage.name));
        QVERIFY(!packageFor({"2.0.1", true, {ubuntu}}, testPackage.name));
        const QString unknown = "videre-linux-arm64.tar.gz";
        QVERIFY(!packageFor({"2.0.0", true, {packageAsset(unknown, packageBody)}}, unknown));
        auto rejects = [&](const QString &key, const QJsonValue &value) {
            auto file = ubuntu;
            file[key] = value;
            return !packageFor({"2.0.0", true, {file}}, testPackage.name);
        };
        QVERIFY(rejects("state", "new"));
        QVERIFY(rejects("browser_download_url", "https://example.test/archive"));
        QVERIFY(rejects("browser_download_url", testPackage.url.toString() + "?other=1"));
        QVERIFY(rejects("browser_download_url", downloadBase + "v2.0.0/" + arch));
        QVERIFY(rejects("digest", QJsonValue::Undefined));
        QVERIFY(rejects("digest", "sha256:abcdef"));
        QVERIFY(rejects("digest", "sha256:" + QString(64, 'x')));
        QVERIFY(rejects("digest", "sha512:" + QString(64, '0')));
        QVERIFY(rejects("size", 0));
        QVERIFY(rejects("size", archiveLimit + 1));
    }

    void downloadFollowsReleaseRedirectWithProfileProxy() {
        QTemporaryDir folder;
        Store store(folder.path());
        store.setSetting("network/proxyEnabled", true);
        store.setSetting("network/proxyPort", 9050);
        const QUrl target("https://release-assets.githubusercontent.com/download/file?signature=example");
        Fixture fixture;
        fixture.body = packageBody;
        fixture.redirects = {target};
        auto *job = new Request(store, fixture.settings(), this);
        QSignalSpy done(job, &Request::finished);
        QSignalSpy progress(job, &Request::progress);
        job->download(testPackage);
        QTRY_COMPARE(done.count(), 1);
        const auto response = done.first().first().value<Response>();
        QCOMPARE(response.failure, Failure::None);
        QCOMPARE(response.httpStatus, 200);
        QCOMPARE(response.archive, packageBody);
        QVERIFY(!progress.isEmpty());
        QCOMPARE(progress.last().first().toLongLong(), packageBody.size());
        QCOMPARE(fixture.requests.size(), 2);
        QCOMPARE(fixture.requests.first().url(), testPackage.url);
        QCOMPARE(fixture.requests.last().url(), target);
        for (int i = 0; i < fixture.requests.size(); ++i) {
            const auto &request = fixture.requests.at(i);
            QCOMPARE(fixture.proxies.at(i).type(), QNetworkProxy::Socks5Proxy);
            QCOMPARE(fixture.proxies.at(i).port(), 9050);
            QVERIFY(fixture.sent.at(i).isEmpty());
            QCOMPARE(request.rawHeader("Accept"), "application/octet-stream");
            QCOMPARE(request.rawHeader("Accept-Encoding"), "identity");
            QVERIFY(!request.hasRawHeader("Authorization"));
            QVERIFY(!request.hasRawHeader("Cookie"));
            QCOMPARE(request.attribute(QNetworkRequest::RedirectPolicyAttribute).toInt(),
                     int(QNetworkRequest::ManualRedirectPolicy));
            for (const auto attribute : {QNetworkRequest::CookieLoadControlAttribute,
                                         QNetworkRequest::CookieSaveControlAttribute,
                                         QNetworkRequest::AuthenticationReuseAttribute})
                QCOMPARE(request.attribute(attribute).toInt(), int(QNetworkRequest::Manual));
        }
    }

    void downloadRejectsUnexpectedRoutes() {
        QTemporaryDir folder;
        Store store(folder.path());
        auto rejected = [&](const Package &package, const QList<QUrl> &redirects, int requestCount) {
            Fixture fixture;
            fixture.body = packageBody;
            fixture.redirects = redirects;
            auto *job = new Request(store, fixture.settings(), this);
            QSignalSpy done(job, &Request::finished);
            job->download(package);
            QTRY_COMPARE(done.count(), 1);
            QCOMPARE(fixture.requests.size(), requestCount);
            const auto response = done.first().first().value<Response>();
            QCOMPARE(response.failure, Failure::Invalid);
            QVERIFY(response.archive.isEmpty());
        };
        auto package = testPackage;
        package.url.setUserInfo("username:password");
        rejected(package, {}, 0);
        package = testPackage;
        package.url.setPort(8443);
        rejected(package, {}, 0);
        for (const auto *url : {"https://example.test/file", "http://release-assets.githubusercontent.com/file",
                                "https://user@release-assets.githubusercontent.com/file",
                                "https://release-assets.githubusercontent.com:8443/file"})
            rejected(testPackage, {QUrl(url)}, 1);
        const QUrl allowed("https://objects.githubusercontent.com/file");
        rejected(testPackage, {allowed, allowed}, 2);
    }

    void downloadRequiresExactLengthAndCancelsOnProxyChange() {
        QTemporaryDir folder;
        Store store(folder.path());
        Fixture fixture;
        for (const auto &body : {packageBody.chopped(1), packageBody + "!"}) {
            fixture.body = body;
            auto *job = new Request(store, fixture.settings(), this);
            QSignalSpy done(job, &Request::finished);
            job->download(testPackage);
            QTRY_COMPARE(done.count(), 1);
            const auto response = done.first().first().value<Response>();
            QCOMPARE(response.failure, Failure::Invalid);
            QVERIFY(response.archive.isEmpty());
        }
        fixture.hold = true;
        const auto aborted = fixture.aborted;
        auto *job = new Request(store, fixture.settings(), this);
        QSignalSpy done(job, &Request::finished);
        job->download(testPackage);
        store.setSetting("network/proxyEnabled", true);
        QCOMPARE(done.count(), 1);
        QCOMPARE(done.first().first().value<Response>().failure, Failure::RouteChanged);
        QCOMPARE(fixture.aborted, aborted + 1);
    }

    void checkCadence() {
        const auto now = QDateTime::currentDateTimeUtc();
        Update update{now, "2.0.0", true};
        auto saved = update.toMap("1.0.0");
        const auto loaded = Update::read(saved, "1.0.0");
        QCOMPARE(loaded.link(), QUrl("https://github.com/DVBeckwitt/Videre/releases/tag/v2.0.0"));
        QVERIFY(loaded.failed);
        QCOMPARE(loaded.nextCheckMs(now), 86400000);
        QCOMPARE(loaded.nextCheckMs(now.addDays(1)), 15000);
        QCOMPARE(loaded.nextCheckMs(now.addDays(-1)), 15000);
        QVERIFY(Update::read(saved, "2.0.0").link().isEmpty());
        saved["available"] = "2.0.0-beta.12";
        QVERIFY(Update::read(saved, "1.0.0").link().isEmpty());
        saved["available"] = "https://example.test/private";
        QVERIFY(Update::read(saved, "1.0.0").link().isEmpty());
    }

    void privateReports() {
        QTemporaryDir folder;
        QVERIFY(folder.isValid());
        const auto path = folder.filePath("feedback.json");
        Reports reports;
        QVERIFY(!reports.draft.ready());
        reports.draft.title = "A sample title";
        reports.draft.description = "An example only";
        QVERIFY(reports.draft.ready());
        QCOMPARE(reports.draft.request().size(), 5);
        QImage image(1800, 900, QImage::Format_RGB32);
        image.fill(Qt::magenta);
        image.setText("Comment", "Private image metadata");
        reports.draft.picture = encodePicture(image);
        QVERIFY(!reports.draft.picture.isEmpty());
        auto decoded = QImage::fromData(reports.draft.picture);
        QCOMPARE(decoded.size(), QSize(1280, 640));
        QVERIFY(decoded.textKeys().isEmpty());
        reports.draft.diagnostics =
            QJsonObject{{"appVersion", installed}, {"proxyEnabled", true}, {"playerType", "audio"}};
        reports.draft.attempted = true;
        QVERIFY(reports.save(path));
        QVERIFY(!(QFile::permissions(path) & (QFileDevice::ReadGroup | QFileDevice::ReadOther)));
        auto loaded = Reports::load(path);
        QVERIFY(loaded && loaded->draft.attempted);
        QCOMPARE(loaded->draft.request(), reports.draft.request());
        QVERIFY(!loaded->draft.request().contains("attempted"));
        for (const QString &link : {QString("https://github.com/DVBeckwitt/Videre/issues/8?token=sample"),
                                    QString("https://github.com/DVBeckwitt/Other/issues/8"),
                                    QString("https://example.test/issues/8"), issueUrl(9).toString()}) {
            auto wrong = created(8);
            wrong["issueUrl"] = link;
            QVERIFY(!loaded->confirm(wrong));
            QVERIFY(loaded->draft.attempted);
        }
        QVERIFY(loaded->confirm(created(8)));
        QVERIFY(loaded->draft.empty());
        for (int issue = 9; issue <= 30; ++issue) {
            loaded->draft.title = "Suggestion";
            loaded->draft.description = "Example";
            loaded->draft.attempted = true;
            QVERIFY(loaded->confirm(created(issue)));
        }
        QCOMPARE(loaded->receipts.size(), 20);
        QVERIFY(loaded->save(path));
        const auto receipts = Reports::load(path);
        QVERIFY(receipts);
        QCOMPARE(receipts->receipts.first().toObject().value("issueNumber").toInt(), 30);
        auto raw = reports.draft.request();
        raw["attempted"] = true;
        raw["diagnostics"] = QJsonObject{{"instance", "private"}};
        QFile invalid(path);
        QVERIFY(invalid.open(QIODevice::WriteOnly));
        invalid.write(
            QJsonDocument(QJsonObject{{"draft", raw}, {"schemaVersion", 1}, {"receipts", QJsonArray{}}})
                .toJson());
        invalid.close();
        QVERIFY(!Reports::load(path));
    }

    void routeAndDeadline() {
        QTemporaryDir folder;
        Store store(folder.path());
        Fixture fixture;
        auto options = fixture.settings();
        options.reportTimeoutMs = 20;
        auto request = [&](bool feedback) {
            auto job = new Request(store, options, this);
            if (feedback)
                QTimer::singleShot(0, job, [job] { job->postFeedback("{}"); });
            else
                QTimer::singleShot(0, job, [job] { job->checkUpdates(installed); });
            return job;
        };
        store.setSetting("network/proxyEnabled", true);
        store.setSetting("network/proxyPort", 0);
        QSignalSpy blocked(request(true), &Request::finished);
        QTRY_COMPARE(blocked.count(), 1);
        QCOMPARE(blocked[0][0].value<Response>().failure, Failure::Proxy);
        QVERIFY(fixture.requests.isEmpty());
        store.setSetting("network/proxyPort", 9050);
        fixture.hold = true;
        QSignalSpy timeout(request(true), &Request::finished);
        QTRY_COMPARE(timeout.count(), 1);
        QCOMPARE(timeout[0][0].value<Response>().failure, Failure::Timeout);
        QCOMPARE(fixture.aborted, 1);
        QCOMPARE(fixture.proxies.first().type(), QNetworkProxy::Socks5Proxy);
        QCOMPARE(fixture.requests.first().url(), QUrl("https://feedback.dvbeckwitt.duckdns.org/v1/reports"));
        QCOMPARE(fixture.requests.first().rawHeader("User-Agent"), "Videre-Feedback");
        QCOMPARE(fixture.requests.first().attribute(QNetworkRequest::RedirectPolicyAttribute).toInt(),
                 int(QNetworkRequest::ManualRedirectPolicy));
        QVERIFY(!fixture.requests.first().hasRawHeader("Authorization"));
        QVERIFY(!fixture.requests.first().hasRawHeader("Cookie"));
        QSignalSpy changed(request(false), &Request::finished);
        QTRY_COMPARE(fixture.requests.size(), 2);
        store.setSetting("network/proxyEnabled", false);
        QCOMPARE(changed.count(), 1);
        QCOMPARE(changed[0][0].value<Response>().failure, Failure::RouteChanged);
        QCOMPARE(fixture.aborted, 2);
        fixture.hold = false;
        fixture.body = QByteArray(65537, 'x');
        QSignalSpy oversized(request(true), &Request::finished);
        QTRY_COMPARE(oversized.count(), 1);
        QCOMPARE(oversized[0][0].value<Response>().failure, Failure::Invalid);
        QCOMPARE(fixture.proxies.last().type(), QNetworkProxy::NoProxy);
    }

    void screenshotEditing() {
        QImage original(120, 90, QImage::Format_RGB32);
        original.fill(Qt::white);
        PictureReview canvas(original, true);
        canvas.show();
        QTest::mousePress(&canvas, Qt::LeftButton, {}, QPoint(40, 40));
        QTest::mouseRelease(&canvas, Qt::LeftButton, {}, QPoint(10, 10));
        const auto edited = QImage::fromData(encodePicture(canvas.result()));
        QCOMPARE(edited.pixelColor(12, 12), QColor(Qt::black));
        QCOMPARE(edited.pixelColor(80, 60), QColor(Qt::white));
        canvas.undo();
        QCOMPARE(canvas.result(), original);
        canvas.setHighlight(true);
        QTest::mousePress(&canvas, Qt::LeftButton, {}, QPoint(10, 10));
        QTest::mouseRelease(&canvas, Qt::LeftButton, {}, QPoint(60, 60));
        QCOMPARE(canvas.result().pixelColor(40, 10), QColor(Qt::red));
        QCOMPARE(canvas.result().pixelColor(40, 40), QColor(Qt::white));
        PictureReview locked(original, false);
        QTest::mousePress(&locked, Qt::LeftButton, {}, QPoint(40, 40));
        QTest::mouseRelease(&locked, Qt::LeftButton, {}, QPoint(10, 10));
        QCOMPARE(locked.result(), original);
    }

    void rejectInvalidText() {
        QTemporaryDir folder;
        Store store(folder.path());
        App app(store);
        Fixture fixture;
        QMainWindow window;
        support::attach(app, window, fixture.settings());
        emit app.windowRequested("feedback");
        auto dialog = QApplication::activeModalWidget();
        QVERIFY(dialog);
        auto description = dialog->findChild<QPlainTextEdit *>("reportDescription");
        auto title = dialog->findChild<QLineEdit *>("reportTitle");
        title->setText("A title");
        description->setPlainText("A draft");
        description->setPlainText(QString(8001, 'x'));
        QCOMPARE(description->toPlainText(), "A draft");
        description->setPlainText("control" + QString(QChar(1)));
        QCOMPARE(description->toPlainText(), "A draft");
        dialog->close();
        auto saved = Reports::load(QDir(store.profileDir()).filePath("feedback.json"));
        QVERIFY(saved);
        QCOMPARE(saved->draft.description, "A draft");
        QVERIFY(fixture.requests.isEmpty());
    }

    void draftReviewAndRetry() {
        QTemporaryDir folder;
        Store store(folder.path());
        App app(store);
        Fixture fixture;
        QMainWindow window;
        window.resize(640, 480);
        window.show();
        support::attach(app, window, fixture.settings());
        const auto file = QDir(store.profileDir()).filePath("feedback.json");
        emit app.windowRequested("feedback");
        auto *dialog = QApplication::activeModalWidget();
        QVERIFY(dialog);
        QCOMPARE(dialog->objectName(), "feedbackDialog");
        QVERIFY(dialog->height() <= dialog->screen()->availableGeometry().height());
        QVERIFY(dialog->width() <= dialog->screen()->availableGeometry().width());
        emit app.windowRequested("feedback");
        QCOMPARE(dialog, QApplication::activeModalWidget());
        auto title = dialog->findChild<QLineEdit *>("reportTitle");
        auto description = dialog->findChild<QPlainTextEdit *>("reportDescription");
        auto preview = dialog->findChild<QPushButton *>("reviewReport");
        auto send = dialog->findChild<QPushButton *>("sendReport");
        auto agree = dialog->findChild<QCheckBox *>("reportConsent");
        QVERIFY(title && description && preview && send && agree);
        QVERIFY(!preview->isEnabled());
        title->setText("Test title");
        description->setPlainText("Test description");
        dialog->findChild<QComboBox *>("reportKind")->setCurrentIndex(1);
        QVERIFY(preview->isEnabled());
        QVERIFY(!dialog->findChild<QCheckBox *>("reportDiagnostics")->isChecked());
        dialog->findChild<QCheckBox *>("reportDiagnostics")->click();
        dialog->findChild<QPushButton *>("captureApp")->click();
        auto *picture = dialog->findChild<QPushButton *>("reportPicture");
        QVERIFY(picture->isVisible());
        picture->click();
        auto *editor = QApplication::activeModalWidget();
        QVERIFY(editor && editor != dialog);
        QVERIFY(editor->height() <= editor->screen()->availableGeometry().height());
        QVERIFY(editor->width() <= editor->screen()->availableGeometry().width());
        auto *canvas = editor->findChild<QWidget *>("pictureCanvas");
        QVERIFY(canvas);
        QTest::mousePress(canvas, Qt::LeftButton, {}, QPoint(15, 15));
        QTest::mouseRelease(canvas, Qt::LeftButton, {}, QPoint(60, 60));
        editor->findChild<QPushButton *>("applyPicture")->click();
        QCOMPARE(QApplication::activeModalWidget(), dialog);
        preview->click();
        QVERIFY(title->isReadOnly() && description->isReadOnly());
        QVERIFY(!send->isEnabled() && !agree->isChecked());
        send->click();
        QVERIFY(fixture.requests.isEmpty());
        fixture.status = 202;
        fixture.retry = 5;
        fixture.body = "do-not-display";
        agree->click();
        QVERIFY(send->isEnabled());
        send->click();
        QVERIFY(!send->isEnabled());
        auto locked = Reports::load(file);
        QVERIFY(locked && locked->draft.attempted);
        QCOMPARE(locked->draft.kind, "suggestion");
        QCOMPARE(locked->draft.diagnostics.size(), 3);
        QVERIFY(!locked->draft.picture.isEmpty());
        QCOMPARE(QImage::fromData(locked->draft.picture).pixelColor(20, 20), QColor(Qt::black));
        QTRY_VERIFY(agree->isEnabled());
        QVERIFY(!agree->isChecked());
        const auto message = dialog->findChild<QLabel *>("reportStatus")->text();
        QVERIFY(message.contains("5"));
        QVERIFY(!message.contains("do-not-display"));
        QCOMPARE(fixture.sent.size(), 1);
        QCOMPARE(QJsonDocument::fromJson(fixture.sent.last()).object(), locked->draft.request());
        dialog->close();
        QApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
        emit app.windowRequested("feedback");
        dialog = QApplication::activeModalWidget();
        QVERIFY(dialog);
        title = dialog->findChild<QLineEdit *>("reportTitle");
        QCOMPARE(title->text(), "Test title");
        QVERIFY(title->isReadOnly());
        agree = dialog->findChild<QCheckBox *>("reportConsent");
        send = dialog->findChild<QPushButton *>("sendReport");
        QVERIFY(!send->isEnabled());
        QCOMPARE(fixture.sent.size(), 1);
        fixture.status = 201;
        fixture.body = QJsonDocument(created(37)).toJson();
        agree->click();
        send->click();
        QTRY_COMPARE(dialog->findChild<QComboBox *>("recentIssues")->count(), 1);
        QCOMPARE(fixture.sent.size(), 2);
        QCOMPARE(fixture.sent.first(), fixture.sent.last());
        QVERIFY(title->text().isEmpty());
        dialog->findChild<QPushButton *>("copyIssue")->click();
        QCOMPARE(QApplication::clipboard()->text(), issueUrl(37).toString());
        auto saved = Reports::load(file);
        QVERIFY(saved && saved->draft.empty());
        QCOMPARE(saved->receipts.size(), 1);
        dialog->close();
    }

    void interruptedSubmission() {
        QTemporaryDir folder;
        Fixture fixture;
        fixture.hold = true;
        {
            Store store(folder.path());
            App app(store);
            QMainWindow window;
            support::attach(app, window, fixture.settings());
            emit app.windowRequested("feedback");
            auto *dialog = QApplication::activeModalWidget();
            QVERIFY(dialog);
            dialog->findChild<QLineEdit *>("reportTitle")->setText("Interrupted");
            dialog->findChild<QPlainTextEdit *>("reportDescription")->setPlainText("Example text");
            dialog->findChild<QPushButton *>("reviewReport")->click();
            dialog->findChild<QCheckBox *>("reportConsent")->click();
            dialog->findChild<QPushButton *>("sendReport")->click();
            QCOMPARE(fixture.sent.size(), 1);
            dialog->close();
            QCOMPARE(fixture.aborted, 1);
        }
        Store store(folder.path());
        App app(store);
        QMainWindow window;
        support::attach(app, window, fixture.settings());
        emit app.windowRequested("feedback");
        auto *dialog = QApplication::activeModalWidget();
        QVERIFY(dialog);
        auto *title = dialog->findChild<QLineEdit *>("reportTitle");
        auto *consent = dialog->findChild<QCheckBox *>("reportConsent");
        auto *submit = dialog->findChild<QPushButton *>("sendReport");
        QCOMPARE(title->text(), "Interrupted");
        QVERIFY(title->isReadOnly());
        QVERIFY(!submit->isEnabled());
        QCOMPARE(fixture.sent.size(), 1);
        fixture.hold = false;
        fixture.status = 429;
        consent->click();
        submit->click();
        QTRY_VERIFY(consent->isEnabled());
        QVERIFY(title->isReadOnly());
        QVERIFY(!submit->isEnabled());
        fixture.status = 200;
        fixture.body = QJsonDocument(created(17)).toJson();
        consent->click();
        submit->click();
        QTRY_COMPARE(dialog->findChild<QComboBox *>("recentIssues")->count(), 1);
        QCOMPARE(fixture.sent.size(), 3);
        QCOMPARE(fixture.sent[0], fixture.sent[1]);
        QCOMPARE(fixture.sent[0], fixture.sent[2]);
    }

    void updateAlertOpensTheCorrectProfileAndCanBeDismissed() {
        QTemporaryDir folder;
        Store store(folder.path());
        App app(store);
        Fixture fixture;
        QMainWindow window;
        const auto original = store.profileId();
        const auto other = store.addProfile("Other");
        const Update previous{QDateTime::currentDateTimeUtc(), "999.0.0", false};
        store.setSetting(statusKey, previous.toMap(installed));
        window.show();
        support::attach(app, window, fixture.settings());
        auto *review = window.findChild<QPushButton *>("reviewUpdate");
        auto *later = window.findChild<QPushButton *>("remindLater");
        QVERIFY(review && later && review->isVisible() && later->isVisible());
        QVERIFY(store.switchProfile(other));
        QVERIFY(!review->isVisible());
        QVERIFY(store.switchProfile(original));
        QVERIFY(review->isVisible());
        review->click();
        auto *dialog = QApplication::activeModalWidget();
        QVERIFY(dialog && dialog->objectName() == "updatesDialog");
        QVERIFY(dialog->findChild<QLabel *>("updateResult")->text().contains("999.0.0"));
        dialog->close();
        QVERIFY(review->isVisible());
        later->click();
        QVERIFY(!review->isVisible());
        QVERIFY(fixture.requests.isEmpty());
    }

    void installerRequiresFreshMetadataAndValidArchive() {
        QTemporaryDir folder;
        Store store(folder.path());
        App app(store);
        Fixture fixture;
        QMainWindow window;
        const Update previous{QDateTime::currentDateTimeUtc(), "999.0.0", false};
        store.setSetting(statusKey, previous.toMap(installed));
        window.show();
        support::attach(app, window, fixture.settings());
        emit app.windowRequested("updates");
        auto *panel = QApplication::activeModalWidget();
        QVERIFY(panel);
        auto *install = panel->findChild<QPushButton *>("downloadUpdate");
        auto *check = panel->findChild<QPushButton *>("checkUpdates");
        auto *result = panel->findChild<QLabel *>("updateResult");
        QVERIFY(install && check && result);
        QCOMPARE(install->isVisible(), !systemAsset().isEmpty());
        if (systemAsset().isEmpty())
            return;
        fixture.body = QJsonDocument(release("v999.0.1")).toJson();
        install->click();
        QVERIFY(!check->isEnabled());
        QTRY_VERIFY(check->isEnabled());
        QCOMPARE(fixture.requests.size(), 1);
        QVERIFY(result->text().contains("Check for updates again"));

        auto metadata = release("v999.0.0");
        metadata["assets"] = QJsonArray{packageAsset(systemAsset(), packageBody, "v999.0.0")};
        fixture.body = QJsonDocument(metadata).toJson();
        install->click();
        fixture.body = QByteArray(packageBody.size(), 'x');
        QTRY_VERIFY(check->isEnabled());
        QCOMPARE(fixture.requests.size(), 3);
        QVERIFY(result->text().contains("unchanged"));
        fixture.hold = true;
        install->click();
        QVERIFY(!check->isEnabled());
        install->click();
        QVERIFY(check->isEnabled());
        QCOMPARE(fixture.requests.size(), 4);
    }

    void updatesAndIsolation() {
        QTemporaryDir folder;
        Store store(folder.path());
        App app(store);
        Fixture fixture;
        QMainWindow window;
        window.resize(640, 480);
        window.show();
        support::attach(app, window, fixture.settings());
        emit app.windowRequested("updates");
        auto dialog = QApplication::activeModalWidget();
        QVERIFY(dialog);
        dialog->resize(470, 300);
        QStringList labels;
        for (auto *label : dialog->findChildren<QLabel *>())
            labels << label->text();
        QVERIFY(labels.contains("Installed version " + installed));
        auto automatic = dialog->findChild<QCheckBox *>("automaticUpdates");
        auto check = dialog->findChild<QPushButton *>("checkUpdates");
        auto copy = dialog->findChild<QPushButton *>("copyRelease");
        QVERIFY(automatic && check && copy);
        QVERIFY(!automatic->isChecked());
        QVERIFY(!copy->isVisible());
        QVERIFY(fixture.requests.isEmpty());
        fixture.body = QJsonDocument(release("v999.0.0", archAsset)).toJson();
        check->click();
        check->click();
        QTRY_VERIFY(copy->isVisible());
        QCOMPARE(fixture.requests.size(), 1);
        QCOMPARE(fixture.requests.first().url(), releasesEndpoint(installed));
        QVERIFY(fixture.sent.first().isEmpty());
        QVERIFY(!fixture.requests.first().rawHeader("User-Agent").contains(installed.toUtf8()));
        copy->click();
        QCOMPARE(QApplication::clipboard()->text(),
                 "https://github.com/DVBeckwitt/Videre/releases/tag/v999.0.0");
        fixture.status = 502;
        fixture.body = "private fixture error";
        check->click();
        QTRY_VERIFY(check->isEnabled());
        const auto status = Update::read(store.setting(statusKey).toMap(), installed);
        QCOMPARE(status.available, "999.0.0");
        QVERIFY(status.failed);
        QVERIFY(!dialog->findChild<QLabel *>("updateResult")->text().contains("private fixture error"));
        automatic->click();
        QVERIFY(store.setting(automaticKey).toBool());
        fixture.hold = true;
        check->click();
        QCOMPARE(fixture.requests.size(), 3);
        const auto previous = store.profileId();
        const auto second = store.addProfile("Other");
        QVERIFY(store.switchProfile(second));
        QCOMPARE(fixture.aborted, 1);
        QVERIFY(!store.setting(automaticKey, false).toBool());
        QVERIFY(!store.setting(statusKey).isValid());
        QVERIFY(!QApplication::activeModalWidget());
        QVERIFY(store.switchProfile(previous));
        QVERIFY(store.setting(automaticKey, false).toBool());
        QCOMPARE(fixture.requests.size(), 3);
    }

    void corruptedOrUnwritableState() {
        QTemporaryDir folder;
        Store store(folder.path());
        App app(store);
        Fixture fixture;
        QMainWindow window;
        support::attach(app, window, fixture.settings());
        const auto file = QDir(store.profileDir()).filePath("feedback.json");
        QFile unreadable(file);
        QVERIFY(unreadable.open(QIODevice::WriteOnly));
        unreadable.write("unrecognized");
        unreadable.close();
        emit app.windowRequested("feedback");
        auto dialog = QApplication::activeModalWidget();
        QVERIFY(dialog);
        QVERIFY(dialog->findChild<QLineEdit *>("reportTitle")->isReadOnly());
        QVERIFY(!dialog->findChild<QPushButton *>("reviewReport")->isEnabled());
        dialog->close();
        QApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
        QVERIFY(unreadable.open(QIODevice::ReadOnly));
        QCOMPARE(unreadable.readAll(), "unrecognized");
        unreadable.close();
        QVERIFY(unreadable.remove());
        emit app.windowRequested("feedback");
        dialog = QApplication::activeModalWidget();
        QVERIFY(dialog);
        dialog->findChild<QLineEdit *>("reportTitle")->setText("Title");
        dialog->findChild<QPlainTextEdit *>("reportDescription")->setPlainText("Test description");
        QVERIFY(QDir().mkdir(file));
        dialog->findChild<QPushButton *>("reviewReport")->click();
        dialog->findChild<QCheckBox *>("reportConsent")->click();
        dialog->findChild<QPushButton *>("sendReport")->click();
        QVERIFY(fixture.requests.isEmpty());
        QVERIFY(!dialog->findChild<QLabel *>("reportStatus")->text().isEmpty());
        QVERIFY(QDir().rmdir(file));
        const auto second = store.addProfile("Other");
        QVERIFY(store.switchProfile(second));
        const auto saved = Reports::load(file);
        QVERIFY(saved && !saved->draft.attempted);
        QCOMPARE(saved->draft.title, "Title");
        QVERIFY(!QFileInfo::exists(QDir(store.profileDir()).filePath("feedback.json")));
    }
};

QTEST_MAIN(SupportTest)
#include "support_test.moc"
