#pragma once

#include "core/watch.h"
#include <memory>

class QNetworkAccessManager;

namespace videre::watch {

void attach(App &app, std::unique_ptr<QNetworkAccessManager> manager);

}
