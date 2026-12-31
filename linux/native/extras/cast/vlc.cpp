#include "vlc.h"

#include <QStandardPaths>

namespace videre::cast {
namespace {
using namespace std::chrono_literals;
constexpr auto sessionLimit = 8h;
constexpr auto quitGrace = 2s;

QString executable() {
    return QStandardPaths::findExecutable("vlc");
}
}

VlcSession::VlcSession(QObject *parent) : QObject(parent) {
    timeout_.setSingleShot(true);
    connect(&timeout_, &QTimer::timeout, this, [this] {
        if (stopping_)
            process_.kill();
        else
            stop();
    });
    connect(&process_, &QProcess::started, this, [this] {
        if (stopping_) {
            process_.terminate();
            return;
        }
        timeout_.start(sessionLimit);
        emit started();
    });
    connect(&process_, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart)
            finish(tr("Could not open VLC. Check your VLC installation."));
    });
    connect(&process_, &QProcess::finished, this, [this](int code, QProcess::ExitStatus status) {
        if (!stopping_ && (code || status != QProcess::NormalExit || !relay_.servedMedia()))
            finish(tr("VLC could not play this video. Check its format and your VLC installation."));
        else
            finish({});
    });
}

VlcSession::~VlcSession() {
    if (process_.state() != QProcess::NotRunning) {
        process_.disconnect(this);
        process_.kill();
        process_.waitForFinished();
    }
}

bool VlcSession::available() {
    return !executable().isEmpty();
}

void VlcSession::start(Media media, qint64 positionMs) {
    if (process_.state() != QProcess::NotRunning || finished_ || stopping_)
        return;
    const auto program = executable();
    if (program.isEmpty())
        return finish(tr("Install the VLC desktop app to use this option."));
    const auto url = relay_.open(QHostAddress::LocalHost, QHostAddress::LocalHost, std::move(media));
    if (url.isEmpty())
        return finish(tr("Could not share this video with VLC."));
    auto environment = QProcessEnvironment::systemEnvironment();
    for (const auto *name :
         {"http_proxy", "HTTP_PROXY", "https_proxy", "HTTPS_PROXY", "all_proxy", "ALL_PROXY"})
        environment.remove(name);
    environment.insert("NO_PROXY", "127.0.0.1");
    environment.insert("no_proxy", "127.0.0.1");
    process_.setProcessEnvironment(environment);
    process_.setStandardInputFile(QProcess::nullDevice());
    process_.setStandardOutputFile(QProcess::nullDevice());
    process_.setStandardErrorFile(QProcess::nullDevice());
    const auto start = QString::number(qMax<qint64>(0, positionMs) / 1000.0, 'f', 3);
    process_.start(program, {"--ignore-config", "--intf=qt", "--no-one-instance",
                             "--no-one-instance-when-started-from-file", "--no-qt-system-tray",
                             "--no-qt-privacy-ask", "--no-qt-recentplay", "--no-media-library",
                             "--no-metadata-network-access", "--no-http-forward-cookies", "--start-paused",
                             "--start-time=" + start, url.toString(QUrl::FullyEncoded)});
}

void VlcSession::stop() {
    if (finished_ || stopping_)
        return;
    stopping_ = true;
    relay_.stop();
    if (process_.state() == QProcess::NotRunning)
        return finish({});
    timeout_.start(quitGrace);
    if (process_.state() == QProcess::Running)
        process_.terminate();
}

void VlcSession::finish(const QString &error) {
    if (finished_)
        return;
    finished_ = true;
    timeout_.stop();
    relay_.stop();
    emit finished(error);
}

}
