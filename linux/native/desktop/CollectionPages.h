#pragma once

#include "core/app.h"

#include <functional>
#include <optional>

namespace videre {

class CollectionPages final : public QObject {
public:
    using Loaded = std::function<void(Items)>;

    CollectionPages(App &app, QString bucket);
    Items next();
    bool hasMore() const { return more_; }
    void readPages(std::optional<int> minimumRows, Loaded loaded);
    void stop();

private:
    Items read(int &offset);
    void advance();

    App &app_;
    const QString bucket_;
    int offset_ = 0;
    int scanOffset_ = 0;
    bool more_ = true;
    std::optional<int> minimumRows_;
    Items pending_;
    Loaded loaded_;
};

}
