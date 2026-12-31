#pragma once

#include <QJsonDocument>
#include <QJsonObject>
#include <QTcpSocket>
#include <QtEndian>

namespace videre::cast::test {

inline QByteArray frame(quint8 opcode, const QJsonObject &body = {}) {
    QByteArray packet(4, '\0');
    packet.append(static_cast<char>(opcode));
    if (!body.isEmpty())
        packet += QJsonDocument(body).toJson(QJsonDocument::Compact);
    qToLittleEndian<quint32>(packet.size() - 4, packet.data());
    return packet;
}

inline bool hasFrame(QTcpSocket *socket) {
    if (socket->bytesAvailable() < 4)
        return false;
    const auto size = qFromLittleEndian<quint32>(socket->peek(4).data());
    return socket->bytesAvailable() >= size + 4;
}

inline QByteArray readFrame(QTcpSocket *socket) {
    const auto size = qFromLittleEndian<quint32>(socket->peek(4).data());
    return socket->read(size + 4);
}

}
