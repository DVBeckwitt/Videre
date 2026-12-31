#pragma once

#include <QtGlobal>

class QByteArray;
class QNetworkReply;

namespace videre {

qint64 httpDateMs(const QByteArray &header);
qint64 discoveryExpiryMs(const QNetworkReply &reply, qint64 nowMs);

}
