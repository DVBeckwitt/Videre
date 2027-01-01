#include "update_job.h"
#include "core/store.h"
#include "models.h"
#include "package.h"

#include <QDir>
#include <QFutureWatcher>
#include <QProcess>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QtConcurrentRun>
#include <memory>

namespace videre::support {

UpdateJob::UpdateJob(Store &store, const Network &network, QObject *parent)
    : QObject(parent), store(store), network(network) {}

void UpdateJob::start(const QString &version) {
    emit progress(tr("Verifying the release on GitHub…"));
    auto *request = new Request(store, network, this);
    connect(request, &Request::finished, this, [this, version](const Response &response) {
        const auto release = response.httpStatus == 200 ? latest(response.json, VIDERE_VERSION) : std::nullopt;
        if (!release || !release->newer || release->version != version)
            return emit finished(tr("Could not confirm this version. Check for updates again."));
        const auto package = packageFor(*release, systemAsset());
        if (!package)
            return emit finished(tr("No verified package matches this system. See the release link for options."));
        fetch(*package, version);
    });
    request->checkUpdates(VIDERE_VERSION);
}

void UpdateJob::fetch(const Package &package, const QString &version) {
    auto *request = new Request(store, network, this);
    const auto report = [this, size = package.size](qint64 received) {
        emit progress(tr("Downloading update… %1%").arg(100 * received / size));
    };
    report(0);
    connect(request, &Request::progress, this, report);
    connect(request, &Request::finished, this, [this, package, version](const Response &response) {
        if (response.failure != Failure::None || response.archive.isEmpty())
            return emit finished(tr("The download failed. Check your connection and try again."));
        prepare(package, response.archive, version);
    });
    request->download(package);
}

void UpdateJob::prepare(const Package &package, const QByteArray &archive, const QString &version) {
    emit progress(tr("Verifying the download and preparing the installer…"));
    const auto cache = QStandardPaths::writableLocation(QStandardPaths::CacheLocation);
    if (cache.isEmpty() || !QDir().mkpath(cache))
        return emit finished(tr("Cannot create a temporary folder for the installer."));
    auto directory = std::make_shared<QTemporaryDir>(cache + "/update-XXXXXX");
    if (!directory->isValid())
        return emit finished(tr("Cannot create a temporary folder for the installer."));
    const auto executable = directory->filePath("videre");
    auto *watcher = new QFutureWatcher<bool>(this);
    connect(watcher, &QFutureWatcher<bool>::finished, this, [this, watcher, directory, executable] {
        if (!watcher->result())
            return emit finished(tr("Could not verify or run this package. Your installation is unchanged."));
        if (!QProcess::startDetached(executable, {"--install"}, QDir::homePath()))
            return emit finished(tr("Could not open the installer. Check permissions and try again."));
        emit finished(tr("Finish the update in the Videre installer, then quit and reopen Videre."));
    });
    watcher->setFuture(QtConcurrent::run([directory, executable, archive, package, version] {
        if (!stageInstaller(archive, package.sha256, package.name, executable))
            return false;
        QProcess probe;
        probe.start(executable, {"--version"});
        constexpr int probeTimeoutMs = 10000;
        return probe.waitForFinished(probeTimeoutMs) && probe.exitStatus() == QProcess::NormalExit &&
               probe.exitCode() == 0 && probe.readAllStandardOutput().trimmed() ==
                   "Videre " + version.toUtf8() + " (Linux C++)";
    }));
}

}
