#pragma once

#include <QGuiApplication>
#include <QLocalSocket>
#include <QStandardPaths>
#include <QTimer>
#include <QToolButton>
#include <QToolTip>
#include <chrono>

namespace videre {

inline bool hyprlandPip()
{
    return QGuiApplication::platformName().startsWith(QStringLiteral("wayland"))
        && !qEnvironmentVariableIsEmpty("HYPRLAND_INSTANCE_SIGNATURE");
}

namespace pip {

enum class Action { Pin, Resize };

inline void request(QToolButton *button, bool checked, Action action, QSize size = {})
{
    constexpr auto replyTimeout = std::chrono::seconds(2);
    auto *socket = new QLocalSocket(button);
    QObject::connect(button, &QObject::destroyed, socket, [socket] { socket->disconnect(); });
    auto *timeout = new QTimer(socket);
    timeout->setSingleShot(true);
    button->setEnabled(false);
    const auto finish = [button, socket, timeout, checked, action](bool success) {
        timeout->stop();
        socket->disconnect();
        socket->deleteLater();
        button->setEnabled(true);
        if (success || button->isChecked() != checked)
            return;
        button->setChecked(!checked);
        if (button->isVisible()) {
            const auto message = action == Action::Pin
                ? QCoreApplication::translate("VideoSurface", "Hyprland could not change the pin.")
                : QCoreApplication::translate("VideoSurface", "Hyprland could not resize the video.");
            QToolTip::showText(button->mapToGlobal(button->rect().center()), message, button);
        }
    };
    const auto instance = qEnvironmentVariable("HYPRLAND_INSTANCE_SIGNATURE");
    if (!hyprlandPip() || instance.contains('/') || instance == "." || instance == ".."
        || (action == Action::Resize && size.isEmpty())) {
        finish(false);
        return;
    }

    QObject::connect(socket, &QLocalSocket::connected, socket, [socket, checked, action, size] {
        auto command = QStringLiteral(
            "/eval local title='Videre — Picture in Picture'; "
            "local w=hl.get_window('title:^'..title..'$'); "
            "assert(w and w.xwayland==false and w.pid==%1 and w.class=='com.github.dvbeckwitt.videre' "
            "and w.initial_title==title and w.mapped and w.floating); ")
            .arg(QCoreApplication::applicationPid());
        if (action == Action::Pin) {
            command += QStringLiteral("local pin=%1; "
                "hl.dispatch(hl.dsp.window.pin({window=w,action=pin and 'enable' or 'disable'})); "
                "assert(w.pinned==pin)").arg(checked ? QStringLiteral("true") : QStringLiteral("false"));
        } else {
            command += QStringLiteral("hl.dispatch(hl.dsp.window.resize({window=w,x=%1,y=%2,relative=false})); ")
                .arg(size.width()).arg(size.height());
            if (checked)
                command += QStringLiteral("hl.dispatch(hl.dsp.window.center({window=w}))");
        }
        socket->write(command.toUtf8());
    });
    QObject::connect(socket, &QLocalSocket::disconnected, socket, [socket, finish] {
        finish(socket->readAll().trimmed() == "ok");
    });
    QObject::connect(socket, &QLocalSocket::errorOccurred, socket, [finish](QLocalSocket::LocalSocketError error) {
        if (error != QLocalSocket::PeerClosedError)
            finish(false);
    });
    QObject::connect(timeout, &QTimer::timeout, socket, [finish] { finish(false); });
    timeout->start(replyTimeout);
    socket->connectToServer(QStandardPaths::writableLocation(QStandardPaths::RuntimeLocation)
                            + "/hypr/" + instance + "/.socket.sock");
}

}

inline void setHyprlandPipPinned(QToolButton *button, bool pinned)
{
    pip::request(button, pinned, pip::Action::Pin);
}

inline void setHyprlandPipSize(QToolButton *button, bool maximize, QSize size)
{
    pip::request(button, maximize, pip::Action::Resize, size);
}

}
