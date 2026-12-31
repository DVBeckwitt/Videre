#pragma once

#include <QTcpServer>
#include <QTcpSocket>

namespace videre::test {

inline bool serveMedia(QTcpServer &server, const QByteArray &body, const QByteArray &mime,
                       qsizetype cutoff) {
    if (cutoff <= 0 || cutoff > body.size() || !server.listen(QHostAddress::LocalHost))
        return false;
    QObject::connect(&server, &QTcpServer::newConnection, &server, [&server, body, mime, cutoff] {
        auto *socket = server.nextPendingConnection();
        QObject::connect(socket, &QTcpSocket::disconnected, socket, &QObject::deleteLater);
        QObject::connect(socket, &QTcpSocket::readyRead, socket, [socket, body, mime, cutoff] {
            if (!socket->peek(socket->bytesAvailable()).contains("\r\n\r\n"))
                return;
            qsizetype offset = 0;
            const QByteArray range = "range: bytes=";
            for (const auto &line : socket->readAll().toLower().split('\n')) {
                if (line.startsWith(range))
                    offset = line.mid(range.size()).split('-').first().toLongLong();
            }
            if (offset < 0 || offset >= cutoff) {
                socket->write(
                    "HTTP/1.1 503 Unavailable\r\nConnection: close\r\nContent-Length: 0\r\n\r\n");
            } else {
                QByteArray response = "HTTP/1.1 200 OK\r\n";
                if (offset) {
                    response = "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes " +
                               QByteArray::number(offset) + '-' + QByteArray::number(body.size() - 1) +
                               '/' + QByteArray::number(body.size()) + "\r\n";
                }
                response += "Connection: close\r\nAccept-Ranges: bytes\r\nContent-Type: " + mime +
                            "\r\nContent-Length: " + QByteArray::number(body.size() - offset) + "\r\n\r\n";
                socket->write(response + body.mid(offset, cutoff - offset));
            }
            socket->disconnectFromHost();
        });
    });
    return true;
}

}
