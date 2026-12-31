#pragma once

#include "core/store.h"
#include "verify.h"
#include <functional>
#include <memory>

class QNetworkAccessManager;

namespace videre::community {

class Feeds final : public QObject {
    Q_OBJECT

  public:
    using Verifier = std::function<std::optional<Manifest>(const QByteArray &, List)>;
    explicit Feeds(Store &store, QObject *parent = nullptr, QNetworkAccessManager *manager = nullptr,
                   Verifier verifier = verifyManifest);
    ~Feeds() override;

    void setEnabled(List list, bool enabled);
    void refresh(List list, bool force = false);
    bool busy(List list) const;
    std::optional<Snapshot> snapshot(List list) const;

  signals:
    void changed(List list);
    void failed(List list);

  private:
    struct Impl;
    std::unique_ptr<Impl> d;
};

}
