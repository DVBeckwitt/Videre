#pragma once

#include <QList>
#include <QString>
#include <QUrl>

namespace videre {

struct InstancePreset {
    QString key;
    QString name;
    QUrl url;
};

inline const QList<InstancePreset> &instancePresets() {
    static const QList<InstancePreset> sites{
        {"nerdvpn", "NerdVPN", QUrl("https://invidious.nerdvpn.de")},
        {"choco", "Choco", QUrl("https://yt.chocolatemoo53.com")}};
    return sites;
}

}
