#pragma once

#include "core/app.h"

class QDialog;

namespace videre::watch {

inline constexpr auto preferenceKey = "watch/optionalServices";
inline constexpr auto defaultServer = "https://returnyoutubedislikeapi.com/";

struct Preferences {
    bool titles = false;
    bool thumbnails = false;
    bool estimates = false;
    QUrl server;
};

QUrl serverBase(const QString &input);
Preferences preferences(const Store &store);
QDialog *openSettings(App &app);

}
