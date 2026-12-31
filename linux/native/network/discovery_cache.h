#pragma once

#include "core/store.h"

namespace videre {

inline bool discoveryCacheEnabled(const Store &store) {
    return QJsonValue::fromVariant(store.setting("discoveryCache")).toBool();
}

class DiscoveryCache final {
  public:
    explicit DiscoveryCache(Store &store);
    Result read(const Query &query, const Instance &instance, const QUrl &relative) const;
    void save(const Query &query, const Instance &instance, const QUrl &relative, const Result &result,
              qint64 expiresAtMs);
    void discard(const Query &query, const Instance &instance, const QUrl &relative);
    bool clear();
    bool clearChannels();

  private:
    Store &store;
};

}
