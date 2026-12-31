#pragma once

#include "core/models.h"
#include <optional>

class QWidget;

namespace videre {

bool providerInstance(const Instance &instance);
bool providerKeyValid(const QByteArray &key);
Headers providerHeaders(const Instance &instance, const QByteArray &key);

struct ProviderChoice {
    QByteArray key;
    bool remember = false;
};

std::optional<ProviderChoice> editProvider(const Instance &instance, bool configured, QWidget *parent);

}
