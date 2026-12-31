#pragma once

#include <QUrl>

class QNetworkAccessManager;

namespace videre {

class App;
class SessionVault;
class Store;
struct Query;
struct Source;

QUrl sponsorSegmentUrl(const Query &query, const Source &source, const Store &store);

void installNetworkWithVault(App &app, SessionVault &vault, int requestBudgetMs,
                             QNetworkAccessManager *sponsorManager = nullptr);
}
